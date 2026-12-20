import Foundation
import Darwin

public struct RouterProfile: Sendable {
    public enum AuthMode: String, Sendable, CaseIterable { case bearer, apiKey }
    public let executablePath: String
    public let baseURL: URL
    public let model: String
    public let authMode: AuthMode

    public init(executablePath: String, baseURL: URL, model: String, authMode: AuthMode) {
        self.executablePath = executablePath
        self.baseURL = baseURL
        self.model = model
        self.authMode = authMode
    }
}

public enum ClaudeRuntimeError: String, Error, LocalizedError, Sendable {
    case busy, invalidProfile, invalidPrompt, launchFailed, transportFailed
    case malformedEvent, unexpectedTool, outputLimit, noTerminal, modelFailure
    case stopped, timedOut
    public var errorDescription: String? { rawValue }
}

public actor ClaudeRuntime {
    private var active: Execution?
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 75) { self.timeout = max(0.1, min(timeout, 75)) }

    public func run(
        prompt: String, profile: RouterProfile, secret: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard active == nil else { throw ClaudeRuntimeError.busy }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prompt.utf8.count <= 8192 else { throw ClaudeRuntimeError.invalidPrompt }
        guard profile.executablePath.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: profile.executablePath),
              let url = URLComponents(url: profile.baseURL, resolvingAgainstBaseURL: false),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              profile.model.range(of: #"^[A-Za-z0-9._:-]{1,128}$"#, options: .regularExpression) != nil,
              (1...4096).contains(secret.utf8.count),
              secret.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw ClaudeRuntimeError.invalidProfile }

        let execution = Execution()
        active = execution
        defer { active = nil }
        let duration = timeout
        let worker = Task.detached {
            let watchdog = DispatchWorkItem { execution.stop(.timedOut) }
            DispatchQueue.global().asyncAfter(deadline: .now() + duration, execute: watchdog)
            defer { watchdog.cancel() }
            return try execution.execute(prompt: prompt, profile: profile, secret: secret, onDelta: onDelta)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            execution.stop(.stopped)
        }
    }

    public func stop() { active?.stop(.stopped) }
    public func reset() { stop() }
}

private final class Execution: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var reason: ClaudeRuntimeError?

    func stop(_ reason: ClaudeRuntimeError) {
        lock.lock()
        defer { lock.unlock() }
        if self.reason == nil { self.reason = reason }
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if let reason { throw reason }
    }

    func execute(
        prompt: String, profile: RouterProfile, secret: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freejump-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch { throw ClaudeRuntimeError.launchFailed }
        defer { try? FileManager.default.removeItem(at: dir) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: profile.executablePath)
        p.currentDirectoryURL = dir
        p.arguments = [
            "--bare", "--print", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--tools", "", "--strict-mcp-config", "--mcp-config",
            #"{"mcpServers":{}}"#, "--setting-sources", "", "--no-chrome",
            "--no-session-persistence", "--permission-mode", "dontAsk",
            "--max-turns", "1", "--model", profile.model
        ]
        p.environment = [
            "HOME": dir.path,
            "PATH": "/usr/bin:/bin",
            "CLAUDE_CONFIG_DIR": dir.path,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "ANTHROPIC_BASE_URL": profile.baseURL.absoluteString,
            profile.authMode == .bearer ? "ANTHROPIC_AUTH_TOKEN" : "ANTHROPIC_API_KEY": secret
        ]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        lock.lock()
        if let reason {
            lock.unlock()
            throw reason
        }
        do {
            try p.run()
            process = p
            lock.unlock()
        } catch {
            lock.unlock()
            throw ClaudeRuntimeError.launchFailed
        }
        defer {
            lock.lock()
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            process = nil
            lock.unlock()
            p.waitUntilExit()
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        var decoder = Decoder(secret: secret, onDelta: onDelta)
        do {
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0
            else { throw ClaudeRuntimeError.transportFailed }
            try input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try input.fileHandleForWriting.close()
            while let chunk = try output.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
                try check()
                try decoder.consume(chunk)
            }
            p.waitUntilExit()
            try check()
            guard p.terminationStatus == 0 else { throw ClaudeRuntimeError.modelFailure }
            return try decoder.finish()
        } catch {
            try check()
            throw (error as? ClaudeRuntimeError) ?? .transportFailed
        }
    }
}

private struct Decoder {
    let secret: String
    let onDelta: @Sendable (String) -> Void
    var buffered = Data()
    var total = 0
    var initialized = false
    var transcript = ""
    var emitted = ""
    var result: String?

    mutating func consume(_ chunk: Data) throws {
        total += chunk.count
        guard total <= 4_194_304 else { throw ClaudeRuntimeError.outputLimit }
        buffered.append(chunk)
        while let newline = buffered.firstIndex(of: 10) {
            let line = buffered.prefix(upTo: newline)
            guard line.count <= 1_048_576 else { throw ClaudeRuntimeError.outputLimit }
            try consumeLine(Data(line))
            buffered.removeSubrange(...newline)
        }
        guard buffered.count <= 1_048_576 else { throw ClaudeRuntimeError.outputLimit }
    }

    mutating func consumeLine(_ line: Data) throws {
        guard result == nil,
              let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let kind = event["type"] as? String else { throw ClaudeRuntimeError.malformedEvent }
        if kind == "system", event["subtype"] as? String == "init" {
            guard !initialized, let tools = event["tools"] as? [Any], tools.isEmpty,
                  let servers = event["mcp_servers"] as? [Any], servers.isEmpty else {
                throw ClaudeRuntimeError.unexpectedTool
            }
            initialized = true
            return
        }
        guard initialized else { throw ClaudeRuntimeError.malformedEvent }
        switch kind {
        case "stream_event":
            guard let event = event["event"] as? [String: Any],
                  let sub = event["type"] as? String else { throw ClaudeRuntimeError.malformedEvent }
            switch sub {
            case "content_block_start":
                guard let block = event["content_block"] as? [String: Any],
                      block["type"] as? String == "text",
                      let initial = block["text"] as? String else { throw ClaudeRuntimeError.unexpectedTool }
                try append(initial)
            case "content_block_delta":
                guard let delta = event["delta"] as? [String: Any],
                      delta["type"] as? String == "text_delta",
                      let text = delta["text"] as? String else { throw ClaudeRuntimeError.unexpectedTool }
                try append(text)
            case "message_start", "message_delta", "message_stop", "content_block_stop": break
            default: throw ClaudeRuntimeError.malformedEvent
            }
        case "assistant":
            guard let message = event["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]],
                  content.allSatisfy({ $0["type"] as? String == "text" }) else {
                throw ClaudeRuntimeError.unexpectedTool
            }
        case "result":
            guard event["subtype"] as? String == "success", event["is_error"] as? Bool == false,
                  let text = event["result"] as? String, !text.isEmpty else { throw ClaudeRuntimeError.modelFailure }
            guard text.utf8.count <= 32_768 else { throw ClaudeRuntimeError.outputLimit }
            guard !text.contains(secret), transcript.isEmpty || text.utf8.starts(with: transcript.utf8) else {
                throw ClaudeRuntimeError.malformedEvent
            }
            result = text
        default: throw ClaudeRuntimeError.malformedEvent
        }
    }

    mutating func append(_ text: String) throws {
        transcript += text
        guard transcript.utf8.count <= 32_768 else { throw ClaudeRuntimeError.outputLimit }
        guard !transcript.contains(secret) else { throw ClaudeRuntimeError.malformedEvent }
        // Hold a possible credential prefix across event boundaries.
        let bytes = Array(transcript.utf8), key = Array(secret.utf8)
        let maxPrefix = min(bytes.count, key.count - 1)
        var held = maxPrefix
        while held > 0 && !bytes.suffix(held).elementsEqual(key.prefix(held)) { held -= 1 }
        guard let safe = String(bytes: bytes.dropLast(held), encoding: .utf8),
              safe.utf8.starts(with: emitted.utf8) else { throw ClaudeRuntimeError.malformedEvent }
        let suffix = String(decoding: safe.utf8.dropFirst(emitted.utf8.count), as: UTF8.self)
        emitted = safe
        if !suffix.isEmpty { onDelta(suffix) }
    }

    mutating func finish() throws -> String {
        if !buffered.isEmpty { try consumeLine(buffered) }
        guard let result, result.utf8.starts(with: emitted.utf8) else { throw ClaudeRuntimeError.noTerminal }
        let rest = String(decoding: result.utf8.dropFirst(emitted.utf8.count), as: UTF8.self)
        if !rest.isEmpty { onDelta(rest) }
        return result
    }
}
