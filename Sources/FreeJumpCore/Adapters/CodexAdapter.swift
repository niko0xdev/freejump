import Foundation
import Darwin

/// AgentBackend adapter for OpenAI Codex CLI (`codex exec --json`).
/// Isolates `CODEX_HOME` in a per-session temp directory so `~/.codex/config.toml`
/// and user history are never modified.
public actor CodexAdapter: AgentBackend {
    public nonisolated let kind: AgentKind = .codex
    public nonisolated let capabilities: AgentCapabilities = AgentKind.codex.defaultCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private let memoryBuilder: MemoryContextBuilder?
    private var session: AgentSessionConfig?
    private var sessionMemoryBlock: String?
    private var isolatedDir: IsolatedTempDirectory?
    private var processGroup: OwnedProcessGroup?
    private var threadID: String?
    private var busy = false
    private var cancelled = false

    public init(memoryBuilder: MemoryContextBuilder? = nil) {
        self.memoryBuilder = memoryBuilder
        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    public func probe() async -> AgentProbeResult {
        let registry = AgentRegistry()
        let desc = await registry.discover(.codex)
        return AgentProbeResult(status: desc.status, executablePath: desc.executablePath, version: desc.version)
    }

    public static func buildArguments(
        for session: AgentSessionConfig,
        resumeThreadID: String? = nil,
        memoryBlock: String? = nil
    ) -> [String] {
        var args: [String] = ["exec"]
        let isResume = (resumeThreadID?.isEmpty == false)
        if isResume {
            args += ["resume"]
        }
        args += [
            "--json",
            "--skip-git-repo-check"
        ]
        if !session.profile.isCLIDefault {
            args += [
                "--ignore-user-config",
                "--ignore-rules"
            ]
        }
        if !session.profile.model.isEmpty {
            args += ["-m", session.profile.model]
        }
        if !isResume {
            args += ["-C", session.workspaceURL.path]
        }

        let sandbox: String
        let approvalPolicy: String
        switch session.profile.permissionMode {
        case .readOnly, .dryRun:
            sandbox = "read-only"
            approvalPolicy = "never"
        case .ask:
            sandbox = "workspace-write"
            approvalPolicy = "on-request"
        case .auto:
            sandbox = "workspace-write"
            approvalPolicy = "never"
        }
        if isResume {
            args += ["-c", "sandbox_mode=\"\(sandbox)\""]
        } else {
            args += ["-s", sandbox]
        }

        if session.profile.isCLIDefault {
            args += ["-c", #"model_reasoning_effort="low""#]
        } else {
            let wireAPI = session.profile.protocolKind == .openAIResponses ? "responses" : "chat"
            args += [
                "-c", "model_provider=\"freejump\"",
                "-c", "model_providers.freejump.name=\"FreeJump\"",
                "-c", "model_providers.freejump.base_url=\"\(tomlEscape(session.profile.baseURLString))\"",
                "-c", "model_providers.freejump.wire_api=\"\(wireAPI)\""
            ]
            if session.profile.authMode.requiresSecret {
                args += ["-c", "model_providers.freejump.env_key=\"FREEJUMP_ROUTER_KEY\""]
            }
        }
        args += ["-c", "approval_policy=\"\(approvalPolicy)\""]

        let effectiveMemory = (memoryBlock ?? session.memoryContext)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMemory = effectiveMemory.map { !$0.isEmpty } ?? false

        if let mcp = session.mcpServer {
            var instructions = "You are FreeJump on macOS. When asked to open an app/browser or interact with the screen, ALWAYS use the freejump MCP GUI tools (open_app, open_url, capture_screen, click, type_text, press_key, scroll) visibly on screen rather than headless curl/playwright."
            if !isResume, hasMemory, let effectiveMemory {
                instructions += "\n\n\(effectiveMemory)"
            }
            args += ["-c", "developer_instructions=\"\(tomlEscape(instructions))\""]
            args += ["-c", "mcp_servers.\(mcp.name).command=\"\(tomlEscape(mcp.executablePath))\""]
            let escapedArgs = mcp.arguments.map { "\"\(tomlEscape($0))\"" }.joined(separator: ",")
            args += ["-c", "mcp_servers.\(mcp.name).args=[\(escapedArgs)]"]
            for (k, v) in mcp.environment.sorted(by: { $0.key < $1.key }) {
                args += ["-c", "mcp_servers.\(mcp.name).env.\(k)=\"\(tomlEscape(v))\""]
            }
        } else if !isResume, hasMemory, let effectiveMemory {
            args += ["-c", "developer_instructions=\"\(tomlEscape(effectiveMemory))\""]
        }

        if let resumeThreadID, !resumeThreadID.isEmpty {
            args.append(resumeThreadID)
        }
        args.append("-") // read prompt from stdin
        return args
    }

    public static func buildEnvironment(
        for session: AgentSessionConfig,
        isolatedDir: URL
    ) -> [String: String] {
        if session.profile.isCLIDefault {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath)
            env["NO_COLOR"] = "1"
            return env
        }
        var env: [String: String] = [
            "HOME": isolatedDir.path,
            "CODEX_HOME": isolatedDir.path,
            "PATH": ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath),
            "NO_COLOR": "1"
        ]
        if session.profile.authMode.requiresSecret {
            env["FREEJUMP_ROUTER_KEY"] = session.secret
        }
        return env
    }

    public func start(session: AgentSessionConfig) async throws {
        try session.profile.validate(secret: session.secret, for: .codex)
        await cancel()
        self.session = session
        self.threadID = nil
        self.cancelled = false
        self.isolatedDir = try IsolatedTempDirectory(prefix: "freejump-codex")
        if let explicit = session.memoryContext {
            self.sessionMemoryBlock = explicit
        } else if let builder = memoryBuilder {
            self.sessionMemoryBlock = await builder.build(
                MemoryContextRequest(
                    scopes: [.global],
                    userPrompt: "",
                    backendID: .codex,
                    maxBytes: MemoryContextBuilder.defaultSessionMaxBytes,
                    includeBuiltInSkill: false
                )
            )?.text
        } else {
            self.sessionMemoryBlock = nil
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

        let args = Self.buildArguments(for: session, resumeThreadID: threadID, memoryBlock: sessionMemoryBlock)
        let env = Self.buildEnvironment(for: session, isolatedDir: isolatedDir.url)
        let proc: OwnedProcessGroup
        do {
            proc = try OwnedProcessGroup.spawn(
                executablePath: session.executablePath,
                arguments: args,
                currentDirectory: session.workspaceURL,
                environment: env,
                captureStderr: true
            )
            self.processGroup = proc
        } catch {
            busy = false
            throw AgentBackendError.code(.launchFailed, "Failed to launch Codex CLI.")
        }

        do {
            try proc.writeAll(Data(turn.prompt.utf8))
            proc.closeStdin()
        } catch {
            proc.terminateGroup(graceMilliseconds: 200)
            busy = false
            throw AgentBackendError.code(.transportFailed, "Failed to write prompt to Codex CLI.")
        }

        let cont = continuation
        let secret = session.secret
        let limits = session.profile.limits
        let turnID = turn.turnID

        Task.detached { [weak self] in
            var normalizer = CodexStreamNormalizer(secret: secret, turnID: turnID)
            var buffer = NDJSONLineBuffer(maxLineBytes: limits.maxLineBytes, maxTotalBytes: limits.maxOutputBytes)
            var chunk = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(limits.timeoutSeconds)
            var terminalEmitted = false

            while !terminalEmitted {
                if Date() >= deadline {
                    proc.terminateGroup(graceMilliseconds: 250)
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .timedOut, message: "Codex turn timed out."))))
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
                    else { (code, msg) = (.malformedEvent, "Invalid Codex stream event.") }
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: code, message: msg))))
                    terminalEmitted = true
                    proc.terminateGroup(graceMilliseconds: 200)
                } catch {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .malformedEvent, message: "Malformed Codex event."))))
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

            if let discoveredThread = normalizer.discoveredThreadID {
                await self?.storeThreadID(discoveredThread)
            }

            let rawExit = proc.waitForExit()
            let exitCode = proc.normalizedExitCode(rawStatus: rawExit)
            proc.closeStdout()
            proc.closeStderr()

            if !terminalEmitted {
                let wasCancelled = await self?.wasCancelled() ?? false
                if wasCancelled {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .cancelled)))
                } else if exitCode == 0 && !normalizer.accumulatedText.isEmpty {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: normalizer.accumulatedText))))
                } else {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: "Codex exited with code \(exitCode)."))))
                }
            }

            await self?.finishTurn()
        }
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {
        // Codex `exec` uses `--sandbox` and `approval_policy` flags non-interactively.
        continuation.yield(.diagnostic("codex.permission_response.\(allow ? "allow" : "deny").\(requestID)"))
    }

    public func cancel() async {
        cancelled = true
        busy = false
        threadID = nil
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
    private func storeThreadID(_ id: String) { self.threadID = id }
    private func finishTurn() {
        busy = false
        processGroup = nil
    }

    public static func tomlEscape(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: out += "\\\\"
            case 0x22: out += "\\\""
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x00..<0x20, 0x7F:
                out += String(format: "\\u%04X", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// Normalises Codex `exec --json` JSONL events into typed `AgentEvent` values.
public struct CodexStreamNormalizer: Sendable {
    private let secret: String
    private let turnID: UUID
    public private(set) var discoveredThreadID: String?
    public private(set) var accumulatedText = ""
    private var emittedTerminal = false

    public init(secret: String = "", turnID: UUID = UUID()) {
        self.secret = secret
        self.turnID = turnID
    }

    public mutating func consume(_ line: Data) throws -> [AgentEvent] {
        guard !emittedTerminal else { return [] }
        let obj = try NDJSONLineBuffer.decodeObject(line)
        guard let type = obj["type"] as? String else {
            return [.diagnostic("codex: event missing 'type' field")]
        }

        switch type {
        case "thread.started":
            if let tid = obj["thread_id"] as? String, !tid.isEmpty {
                discoveredThreadID = tid
            }
            return [.diagnostic("codex.thread.started")]

        case "turn.started":
            return [.diagnostic("codex.turn.started")]

        case "item.started":
            guard let item = obj["item"] as? [String: Any],
                  let itemType = item["type"] as? String else { return [] }
            let id = item["id"] as? String ?? UUID().uuidString
            switch itemType {
            case "command_execution":
                let cmd = SecretRedactor.redact(item["command"] as? String ?? "", secret: secret)
                return [.toolCall(ToolCallEvent(callID: id, name: "shell", inputSummary: cmd))]
            case "file_change":
                return [.toolCall(ToolCallEvent(callID: id, name: "file_change", inputSummary: "Updating workspace file"))]
            case "mcp_tool_call":
                let tool = item["tool"] as? String ?? "mcp"
                return [.toolCall(ToolCallEvent(callID: id, name: tool, inputSummary: ""))]
            default:
                return []
            }

        case "item.completed":
            guard let item = obj["item"] as? [String: Any],
                  let itemType = item["type"] as? String else { return [] }
            let id = item["id"] as? String ?? UUID().uuidString
            switch itemType {
            case "agent_message":
                let text = SecretRedactor.redact(item["text"] as? String ?? "", secret: secret)
                guard !text.isEmpty else { return [] }
                accumulatedText += text
                return [.textDelta(text)]
            case "reasoning":
                let text = SecretRedactor.redact(item["text"] as? String ?? "", secret: secret)
                return text.isEmpty ? [] : [.thinkingDelta(text)]
            case "command_execution":
                let output = SecretRedactor.redact(String((item["aggregated_output"] as? String ?? "").prefix(1000)), secret: secret)
                let exitCode = item["exit_code"] as? Int ?? 0
                return [.toolResult(ToolResultEvent(callID: id, name: "shell", outputSummary: output, isError: exitCode != 0))]
            case "file_change":
                let status = item["status"] as? String ?? "completed"
                return [.toolResult(ToolResultEvent(callID: id, name: "file_change", outputSummary: status, isError: status == "failed"))]
            case "mcp_tool_call":
                let tool = item["tool"] as? String ?? "mcp"
                let status = item["status"] as? String ?? "completed"
                let output = SecretRedactor.redact(String((item["result"] as? String ?? "").prefix(1000)), secret: secret)
                return [.toolResult(ToolResultEvent(callID: id, name: tool, outputSummary: output, isError: status == "failed"))]
            case "error":
                let msg = SecretRedactor.redact(item["message"] as? String ?? "Codex item error", secret: secret)
                return [.diagnostic("codex.error: \(msg)")]
            default:
                return [.diagnostic("codex.item.\(itemType)")]
            }

        case "turn.completed":
            emittedTerminal = true
            var out: [AgentEvent] = []
            if let usage = obj["usage"] as? [String: Any] {
                out.append(.usage(UsageEvent(
                    inputTokens: usage["input_tokens"] as? Int,
                    outputTokens: usage["output_tokens"] as? Int
                )))
            }
            out.append(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: accumulatedText))))
            return out

        case "turn.failed":
            emittedTerminal = true
            let errObj = obj["error"] as? [String: Any]
            let msg = SecretRedactor.redact(errObj?["message"] as? String ?? "Codex turn failed", secret: secret)
            return [.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg)))]

        case "error":
            let msg = SecretRedactor.redact(obj["message"] as? String ?? "Codex error", secret: secret)
            return [.diagnostic("codex.error: \(msg)")]

        default:
            return [.diagnostic("codex.unknown.\(type)")]
        }
    }
}
