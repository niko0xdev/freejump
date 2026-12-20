import Foundation
import Darwin

/// AgentBackend adapter for OpenCode CLI (`opencode run --format json --standalone`).
/// Generates an isolated temporary `OPENCODE_CONFIG` with custom provider & MCP settings
/// so the user's global OpenCode config is never modified.
public actor OpenCodeAdapter: AgentBackend {
    public nonisolated let kind: AgentKind = .openCode
    public nonisolated let capabilities: AgentCapabilities = AgentKind.openCode.defaultCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private var session: AgentSessionConfig?
    private var isolatedDir: IsolatedTempDirectory?
    private var processGroup: OwnedProcessGroup?
    private var remoteSessionID: String?
    private var busy = false
    private var cancelled = false

    public init() {
        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    public func probe() async -> AgentProbeResult {
        let registry = AgentRegistry()
        let desc = await registry.discover(.openCode)
        return AgentProbeResult(status: desc.status, executablePath: desc.executablePath, version: desc.version)
    }

    public static func buildConfigJSON(for session: AgentSessionConfig) throws -> String {
        let npmPackage: String
        switch session.profile.protocolKind {
        case .anthropicMessages:
            npmPackage = "@ai-sdk/anthropic"
        case .openAIChatCompletions, .openAIResponses:
            npmPackage = "@ai-sdk/openai-compatible"
        }

        var options: [String: Any] = ["baseURL": session.profile.baseURLString]
        if session.profile.authMode.requiresSecret {
            options["apiKey"] = "{env:FREEJUMP_ROUTER_KEY}"
        }

        let permissions: [String: Any]
        switch session.profile.permissionMode {
        case .readOnly:
            permissions = ["edit": "deny", "bash": "deny", "webfetch": "deny"]
        case .ask:
            permissions = ["edit": "ask", "bash": "ask"]
        case .auto:
            permissions = ["edit": "allow", "bash": "allow"]
        }

        var config: [String: Any] = [
            "$schema": "https://opencode.ai/config.json",
            "provider": [
                "freejump": [
                    "npm": npmPackage,
                    "name": "FreeJump Router",
                    "options": options,
                    "models": [
                        session.profile.model: [
                            "name": session.profile.model
                        ]
                    ]
                ]
            ],
            "model": "freejump/\(session.profile.model)",
            "permission": permissions
        ]

        if let mcp = session.mcpServer {
            config["mcp"] = [
                mcp.name: [
                    "type": "local",
                    "command": [mcp.executablePath] + mcp.arguments,
                    "enabled": true,
                    "environment": mcp.environment
                ]
            ]
        }

        let data = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    public static func buildArguments(
        for session: AgentSessionConfig,
        remoteSessionID: String? = nil,
        prompt: String
    ) -> [String] {
        var args = [
            "run",
            "--format", "json",
            "--standalone",
            "--archived"
        ]
        if !session.profile.isCLIDefault {
            args += ["--model", "freejump/\(session.profile.model)"]
        }
        if let remoteSessionID, !remoteSessionID.isEmpty {
            args += ["--session", remoteSessionID]
        }
        if session.profile.permissionMode == .auto {
            args.append("--auto")
        }
        args.append(prompt)
        return args
    }

    public static func buildEnvironment(
        for session: AgentSessionConfig,
        isolatedDir: URL,
        configPath: URL
    ) -> [String: String] {
        if session.profile.isCLIDefault {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath)
            env["NO_COLOR"] = "1"
            return env
        }
        var env: [String: String] = [
            "HOME": isolatedDir.path,
            "XDG_CONFIG_HOME": isolatedDir.appendingPathComponent("config").path,
            "XDG_DATA_HOME": isolatedDir.appendingPathComponent("data").path,
            "XDG_CACHE_HOME": isolatedDir.appendingPathComponent("cache").path,
            "OPENCODE_CONFIG": configPath.path,
            "PATH": ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath),
            "NO_COLOR": "1"
        ]
        if session.profile.authMode.requiresSecret {
            env["FREEJUMP_ROUTER_KEY"] = session.secret
        }
        return env
    }

    public func start(session: AgentSessionConfig) async throws {
        try session.profile.validate(secret: session.secret, for: .openCode)
        await cancel()
        self.session = session
        self.remoteSessionID = nil
        self.cancelled = false
        let dir = try IsolatedTempDirectory(prefix: "freejump-opencode")
        self.isolatedDir = dir
        if !session.profile.isCLIDefault {
            let configJSON = try Self.buildConfigJSON(for: session)
            let configPath = dir.url.appendingPathComponent("opencode.json")
            try configJSON.write(to: configPath, atomically: true, encoding: .utf8)
        }
    }

    public func send(turn: AgentTurnRequest) async throws {
        guard !busy else { throw AgentBackendError.busy }
        guard let session, let isolatedDir else { throw AgentBackendError.notStarted }
        let trimmed = turn.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, turn.prompt.utf8.count <= session.profile.limits.maxPromptBytes else {
            throw AgentBackendError.code(.invalidPrompt, "Prompt is empty or exceeds size limit.")
        }

        busy = true
        cancelled = false

        let configPath = isolatedDir.url.appendingPathComponent("opencode.json")
        let args = Self.buildArguments(for: session, remoteSessionID: remoteSessionID, prompt: turn.prompt)
        let env = Self.buildEnvironment(for: session, isolatedDir: isolatedDir.url, configPath: configPath)

        let proc: OwnedProcessGroup
        do {
            proc = try OwnedProcessGroup.spawn(
                executablePath: session.executablePath,
                arguments: args,
                currentDirectory: session.workspaceURL,
                environment: env,
                captureStderr: true
            )
            proc.closeStdin()
            self.processGroup = proc
        } catch {
            busy = false
            throw AgentBackendError.code(.launchFailed, "Failed to launch OpenCode CLI.")
        }

        let cont = continuation
        let secret = session.secret
        let limits = session.profile.limits
        let turnID = turn.turnID

        Task.detached { [weak self] in
            var normalizer = OpenCodeStreamNormalizer(secret: secret, turnID: turnID)
            var buffer = NDJSONLineBuffer(maxLineBytes: limits.maxLineBytes, maxTotalBytes: limits.maxOutputBytes)
            var chunk = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(limits.timeoutSeconds)
            var terminalEmitted = false

            while !terminalEmitted {
                if Date() >= deadline {
                    proc.terminateGroup(graceMilliseconds: 250)
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .timedOut, message: "OpenCode turn timed out."))))
                    terminalEmitted = true
                    break
                }
                var pfd = pollfd(fd: proc.stdoutFD, events: Int16(POLLIN), revents: 0)
                let pr = poll(&pfd, 1, 100)
                if pr < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if pr == 0 {
                    if !proc.isRunning() { break }
                    continue
                }
                let n = chunk.withUnsafeMutableBytes { Darwin.read(proc.stdoutFD, $0.baseAddress, $0.count) }
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 { break }

                do {
                    let lines = try buffer.consume(Data(chunk.prefix(n)))
                    for line in lines {
                        let events = try normalizer.consume(line)
                        for event in events {
                            cont.yield(event)
                            if case .terminal = event { terminalEmitted = true }
                        }
                        if terminalEmitted { break }
                    }
                } catch let err as AgentBackendError {
                    let (code, msg): (AgentErrorCode, String)
                    if case .code(let c, let m) = err { (code, msg) = (c, m) }
                    else { (code, msg) = (.malformedEvent, "Invalid OpenCode event.") }
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: code, message: msg))))
                    terminalEmitted = true
                    proc.terminateGroup(graceMilliseconds: 200)
                } catch {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .malformedEvent, message: "Malformed OpenCode event."))))
                    terminalEmitted = true
                    proc.terminateGroup(graceMilliseconds: 200)
                }
            }

            if !terminalEmitted, let trailing = try? buffer.flush(), let events = try? normalizer.consume(trailing) {
                for event in events {
                    cont.yield(event)
                    if case .terminal = event { terminalEmitted = true }
                }
            }

            if let sid = normalizer.discoveredSessionID {
                await self?.storeSessionID(sid)
            }

            let rawExit = proc.waitForExit()
            let exitCode = proc.normalizedExitCode(rawStatus: rawExit)
            proc.closeStdout()
            proc.closeStderr()

            if !terminalEmitted {
                let wasCancelled = await self?.wasCancelled() ?? false
                if wasCancelled {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .cancelled)))
                } else if exitCode == 0 {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: normalizer.accumulatedText))))
                } else {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: "OpenCode exited with code \(exitCode)."))))
                }
            }

            await self?.finishTurn()
        }
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {
        continuation.yield(.diagnostic("opencode.permission_response.\(allow ? "allow" : "deny").\(requestID)"))
    }

    public func cancel() async {
        cancelled = true
        busy = false
        remoteSessionID = nil
        if let proc = processGroup {
            processGroup = nil
            await Task.detached {
                proc.terminateGroup(graceMilliseconds: 300)
                proc.closeStdin()
                proc.closeStdout()
                proc.closeStderr()
            }.value
        }
        if let dir = isolatedDir {
            isolatedDir = nil
            dir.cleanup()
        }
    }

    private func wasCancelled() -> Bool { cancelled }
    private func storeSessionID(_ id: String) { self.remoteSessionID = id }
    private func finishTurn() {
        busy = false
        processGroup = nil
    }
}

/// Normalises OpenCode `run --format json` events into typed `AgentEvent` values.
public struct OpenCodeStreamNormalizer: Sendable {
    private let secret: String
    private let turnID: UUID
    public private(set) var discoveredSessionID: String?
    public private(set) var accumulatedText = ""
    private var emittedTerminal = false

    public init(secret: String = "", turnID: UUID = UUID()) {
        self.secret = secret
        self.turnID = turnID
    }

    public mutating func consume(_ line: Data) throws -> [AgentEvent] {
        guard !emittedTerminal else { return [] }
        let obj = try NDJSONLineBuffer.decodeObject(line)
        if let sid = (obj["sessionID"] as? String) ?? (obj["session_id"] as? String), !sid.isEmpty {
            discoveredSessionID = sid
        }
        guard let type = obj["type"] as? String else {
            return [.diagnostic("opencode: event missing 'type' field")]
        }

        let part = obj["part"] as? [String: Any] ?? [:]

        switch type {
        case "text":
            let raw = (part["text"] as? String) ?? (obj["text"] as? String) ?? ""
            let safe = SecretRedactor.redact(raw, secret: secret)
            guard !safe.isEmpty else { return [] }
            accumulatedText += safe
            return [.textDelta(safe)]

        case "reasoning", "thinking":
            let raw = (part["text"] as? String) ?? (obj["text"] as? String) ?? ""
            let safe = SecretRedactor.redact(raw, secret: secret)
            return safe.isEmpty ? [] : [.thinkingDelta(safe)]

        case "tool_use", "tool":
            let id = (part["callID"] as? String) ?? (part["id"] as? String) ?? UUID().uuidString
            let tool = (part["tool"] as? String) ?? (obj["tool"] as? String) ?? "tool"
            let state = part["state"] as? [String: Any] ?? [:]
            let status = state["status"] as? String ?? "pending"
            var out: [AgentEvent] = []
            if status == "completed" || status == "error" {
                let output = SecretRedactor.redact(String((state["output"] as? String ?? state["error"] as? String ?? "").prefix(1000)), secret: secret)
                out.append(.toolResult(ToolResultEvent(callID: id, name: tool, outputSummary: output, isError: status == "error")))
            } else {
                let inputSummary = SecretRedactor.redact(String(describing: state["input"] ?? "").prefix(500).description, secret: secret)
                out.append(.toolCall(ToolCallEvent(callID: id, name: tool, inputSummary: inputSummary)))
            }
            return out

        case "step_finish":
            var out: [AgentEvent] = []
            if let tokens = part["tokens"] as? [String: Any] {
                out.append(.usage(UsageEvent(
                    inputTokens: tokens["input"] as? Int,
                    outputTokens: tokens["output"] as? Int
                )))
            }
            let reason = part["reason"] as? String ?? ""
            if reason == "stop" {
                emittedTerminal = true
                out.append(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: accumulatedText))))
            }
            return out

        case "step_start":
            return [.diagnostic("opencode.step_start")]

        case "error":
            emittedTerminal = true
            let errObj = obj["error"] as? [String: Any]
            let msg = SecretRedactor.redact(
                (errObj?["message"] as? String) ?? (obj["message"] as? String) ?? (obj["error"] as? String) ?? "OpenCode error",
                secret: secret
            )
            return [.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg)))]

        default:
            return [.diagnostic("opencode.unknown.\(type)")]
        }
    }
}
