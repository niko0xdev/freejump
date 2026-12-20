import Foundation
import Darwin

public struct RouterProfile: Sendable, Equatable {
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
    private var session: Execution?
    private var retiring = false
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 75) { self.timeout = max(0.1, min(timeout, 75)) }

    public func run(
        prompt: String, profile: RouterProfile, secret: String,
        onDelta: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        guard active == nil, !retiring else { throw ClaudeRuntimeError.busy }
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

        if let session, !session.matches(profile, secret: secret) {
            throw ClaudeRuntimeError.invalidProfile
        }
        let execution = session ?? Execution(profile, secret: secret)
        session = execution
        active = execution
        defer { active = nil }
        let duration = timeout
        let turn = UUID()
        let worker = Task.detached {
            try execution.execute(turn: turn, prompt: prompt, timeout: duration, onDelta: onDelta)
        }
        do {
            return try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                execution.stop(.stopped)
            }
        } catch {
            if session === execution { session = nil }
            throw error
        }
    }

    public func stop() async {
        guard let prior = session else { return }
        retiring = true
        session = nil
        prior.stop(.stopped)
        await Task.detached { prior.waitForExit() }.value
        retiring = false
    }

    public func reset() async { await stop() }

    deinit { session?.stop(.stopped) }
}

private final class Execution: @unchecked Sendable {
    private let lock = NSLock()
    private let profile: RouterProfile
    private let secret: String
    private var process: Process?
    private var directory: URL?
    private var input: Pipe?
    private var output: Pipe?
    private var reason: ClaudeRuntimeError?
    private var activeTurn: UUID?

    init(_ profile: RouterProfile, secret: String) {
        self.profile = profile
        self.secret = secret
    }

    func matches(_ profile: RouterProfile, secret: String) -> Bool {
        self.profile == profile && self.secret == secret
    }

    func stop(_ reason: ClaudeRuntimeError, onlyFor turn: UUID? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let turn, activeTurn != turn { return }
        if self.reason == nil { self.reason = reason }
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    func waitForExit() {
        lock.lock()
        let child = process
        lock.unlock()
        child?.waitUntilExit()
    }

    private func begin(_ turn: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        if let reason { throw reason }
        activeTurn = turn
    }

    private func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if let reason { throw reason }
    }

    private func launch() throws {
        lock.lock()
        defer { lock.unlock() }
        if let reason { throw reason }
        if let process {
            guard process.isRunning else { throw ClaudeRuntimeError.noTerminal }
            return
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freejump-" + UUID().uuidString)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: profile.executablePath)
        p.currentDirectoryURL = dir
        p.arguments = [
            "--bare", "--print", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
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
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            directory = dir
            guard fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0
            else { throw ClaudeRuntimeError.transportFailed }
            try p.run()
            process = p
            input = stdin
            output = stdout
        } catch {
            throw (error as? ClaudeRuntimeError) ?? .launchFailed
        }
    }

    func execute(
        turn: UUID, prompt: String, timeout: TimeInterval,
        onDelta: @escaping @Sendable (String) -> Void
    ) throws -> String {
        try begin(turn)
        let watchdog = DispatchWorkItem { self.stop(.timedOut, onlyFor: turn) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer {
            lock.lock()
            activeTurn = nil
            lock.unlock()
            watchdog.cancel()
        }
        var decoder = Decoder(secret: secret, onDelta: onDelta)
        do {
            try launch()
            guard let input = input?.fileHandleForWriting,
                  let output = output?.fileHandleForReading else { throw ClaudeRuntimeError.transportFailed }
            let event: [String: Any] = [
                "type": "user", "message": ["role": "user", "content": [["type": "text", "text": prompt]]],
                "parent_tool_use_id": NSNull(), "session_id": ""
            ]
            var request = try JSONSerialization.data(withJSONObject: event)
            request.append(10)
            try input.write(contentsOf: request)
            var chunk = [UInt8](repeating: 0, count: 8192)
            while decoder.result == nil {
                try check()
                let count = chunk.withUnsafeMutableBytes {
                    Darwin.read(output.fileDescriptor, $0.baseAddress, $0.count)
                }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    try check()
                    throw count == 0 ? ClaudeRuntimeError.noTerminal : .transportFailed
                }
                try check()
                try decoder.consume(Data(chunk.prefix(count)))
            }
            try check()
            guard decoder.buffered.isEmpty else { throw ClaudeRuntimeError.malformedEvent }
            return try decoder.finish()
        } catch {
            stop(.transportFailed)
            // Use the known error unless a user stop or watchdog won beforehand.
            lock.lock()
            let stopped = reason == .stopped || reason == .timedOut ? reason : nil
            lock.unlock()
            throw stopped ?? (error as? ClaudeRuntimeError) ?? .transportFailed
        }
    }

    deinit {
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? input?.fileHandleForWriting.close()
        try? output?.fileHandleForReading.close()
        process?.waitUntilExit()
        if let directory { try? FileManager.default.removeItem(at: directory) }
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
        if kind == "system", ["ui_invalidate", "status"].contains(event["subtype"] as? String ?? "") {
            return
        }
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
