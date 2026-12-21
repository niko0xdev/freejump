import Foundation
import Darwin

/// AgentBackend adapter for Claude Code CLI (`claude`).
/// Keeps isolated config dir, stdin JSONL prompt, bounded output, secret redaction,
/// permission mode mapping, and optional FreeJump MCP server injection.
public actor ClaudeCodeAdapter: AgentBackend {
    public nonisolated let kind: AgentKind = .claudeCode
    public nonisolated let capabilities: AgentCapabilities = AgentKind.claudeCode.defaultCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private let memoryBuilder: MemoryContextBuilder?
    private var session: AgentSessionConfig?
    private var sessionMemoryBlock: String?
    private var isolatedDir: IsolatedTempDirectory?
    private var processGroup: OwnedProcessGroup?
    private var activeTurnID: UUID?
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
        let desc = await registry.discover(.claudeCode)
        return AgentProbeResult(status: desc.status, executablePath: desc.executablePath, version: desc.version)
    }

    public static let fastDesktopSystemPrompt = "You are FreeJump, a fast macOS desktop assistant. Reply concisely and act directly. Prefer tools in order: Tier 1 structured APIs (run_shortcut, run_applescript with vetted template_id, safari_read, safari_navigate) first, Tier 2 Accessibility (list_scoped_windows, read_window, press, set_value) second, and Tier 3 pixels (open_app, open_url, capture_screen, click, type_text, press_key, scroll, focus_window) last. When the user asks to open an app or browser (e.g. Chrome, Safari, Notes) or check something in Chrome/an app, ALWAYS perform it visibly on screen with FreeJump MCP tools. NEVER substitute headless curl, WebFetch, or Playwright unless the user explicitly asks for headless/CLI output. Do not narrate long plans for simple requests."

    public static func buildArguments(
        for session: AgentSessionConfig,
        mcpConfigJSON: String? = nil,
        memoryBlock: String? = nil
    ) -> [String] {
        let effectiveMemory = (memoryBlock ?? session.memoryContext)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMemory = effectiveMemory.map { !$0.isEmpty } ?? false

        if session.profile.isCLIDefault {
            var args = [
                "--print",
                "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--verbose",
                "--include-partial-messages",
                "--safe-mode",
                "--disable-slash-commands",
                "--effort", "low",
                "--settings", #"{"alwaysThinkingEnabled":false}"#,
                "--no-chrome",
                "--no-session-persistence",
                "--system-prompt", Self.fastDesktopSystemPrompt
            ]
            if hasMemory, let effectiveMemory {
                args += ["--append-system-prompt", effectiveMemory]
            }
            if !session.profile.model.isEmpty {
                args += ["--model", session.profile.model]
            }
            switch session.profile.permissionMode {
            case .readOnly, .dryRun:
                args += [
                    "--tools", "Read,Glob,Grep",
                    "--permission-mode", "plan",
                    "--disallowedTools", "Edit,Write,MultiEdit,Bash"
                ]
            case .ask:
                args += [
                    "--tools", "Bash,Read,Edit,Write,Glob,Grep",
                    "--permission-mode", "default"
                ]
            case .auto:
                args += [
                    "--tools", "Bash,Read,Edit,Write,Glob,Grep",
                    "--permission-mode", "acceptEdits"
                ]
            }
            if let mcpConfigJSON {
                args += ["--strict-mcp-config", "--mcp-config", mcpConfigJSON]
            } else {
                args += ["--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
            }
            return args
        }

        var args = [
            "--bare",
            "--print",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--setting-sources", "",
            "--no-chrome",
            "--no-session-persistence",
            "--model", session.profile.model
        ]
        if hasMemory, let effectiveMemory {
            args += ["--append-system-prompt", effectiveMemory]
        }

        switch session.profile.permissionMode {
        case .readOnly, .dryRun:
            args += ["--permission-mode", "plan", "--disallowedTools", "Edit,Write,MultiEdit,Bash"]
        case .ask:
            args += ["--permission-mode", "default"]
        case .auto:
            args += ["--permission-mode", "acceptEdits"]
        }

        if let mcpConfigJSON {
            args += ["--strict-mcp-config", "--mcp-config", mcpConfigJSON]
        } else {
            args += ["--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#]
        }
        return args
    }

    public static func buildMCPConfigJSON(server: MCPServerConfig) throws -> String {
        let entry: [String: Any] = [
            "type": "stdio",
            "command": server.executablePath,
            "args": server.arguments,
            "env": server.environment
        ]
        let payload: [String: Any] = ["mcpServers": [server.name: entry]]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    public static func buildEnvironment(
        for session: AgentSessionConfig,
        isolatedDir: URL
    ) -> [String: String] {
        if session.profile.isCLIDefault {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath)
            env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
            env["MAX_THINKING_TOKENS"] = "0"
            return env
        }
        var env: [String: String] = [
            "HOME": isolatedDir.path,
            "PATH": ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath),
            "CLAUDE_CONFIG_DIR": isolatedDir.path,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "ANTHROPIC_BASE_URL": session.profile.baseURLString
        ]
        switch session.profile.authMode {
        case .none:
            break
        case .bearer:
            env["ANTHROPIC_AUTH_TOKEN"] = session.secret
        case .apiKey:
            env["ANTHROPIC_API_KEY"] = session.secret
        }
        return env
    }

    public func start(session: AgentSessionConfig) async throws {
        try session.profile.validate(secret: session.secret, for: .claudeCode)
        await cancel()
        self.session = session
        self.cancelled = false
        self.isolatedDir = try IsolatedTempDirectory(prefix: "freejump-claude")
        if let explicit = session.memoryContext {
            self.sessionMemoryBlock = explicit
        } else if let builder = memoryBuilder {
            self.sessionMemoryBlock = await builder.build(
                MemoryContextRequest(
                    scopes: [.global],
                    userPrompt: "",
                    backendID: .claudeCode,
                    maxBytes: MemoryContextBuilder.defaultSessionMaxBytes,
                    includeBuiltInSkill: false
                )
            )?.text
        } else {
            self.sessionMemoryBlock = nil
        }
    }

    /// Pre-warms the persistent Claude Code CLI process in the background so Turn 1 skips cold-start latency.
    public func warmUp(session: AgentSessionConfig) async {
        guard !busy else { return }
        if let existing = processGroup, existing.isRunning(), self.session?.mcpServer == session.mcpServer, self.session?.profile == session.profile {
            return
        }
        guard (try? session.profile.validate(secret: session.secret, for: .claudeCode)) != nil else { return }
        await cancel()
        self.session = session
        self.cancelled = false
        if let explicit = session.memoryContext {
            self.sessionMemoryBlock = explicit
        } else if let builder = memoryBuilder {
            self.sessionMemoryBlock = await builder.build(
                MemoryContextRequest(
                    scopes: [.global],
                    userPrompt: "",
                    backendID: .claudeCode,
                    maxBytes: MemoryContextBuilder.defaultSessionMaxBytes,
                    includeBuiltInSkill: false
                )
            )?.text
        } else {
            self.sessionMemoryBlock = nil
        }
        guard let dir = try? IsolatedTempDirectory(prefix: "freejump-claude") else { return }
        self.isolatedDir = dir
        let mcpJSON = session.mcpServer.flatMap { try? Self.buildMCPConfigJSON(server: $0) }
        let args = Self.buildArguments(for: session, mcpConfigJSON: mcpJSON, memoryBlock: sessionMemoryBlock)
        let env = Self.buildEnvironment(for: session, isolatedDir: dir.url)
        if let proc = try? OwnedProcessGroup.spawn(
            executablePath: session.executablePath,
            arguments: args,
            currentDirectory: session.workspaceURL,
            environment: env,
            captureStderr: true
        ) {
            self.processGroup = proc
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
        activeTurnID = turn.turnID

        let proc: OwnedProcessGroup
        if let existing = processGroup, existing.isRunning() {
            proc = existing
        } else {
            let mcpJSON: String?
            if let mcp = session.mcpServer {
                mcpJSON = try Self.buildMCPConfigJSON(server: mcp)
            } else {
                mcpJSON = nil
            }
            let args = Self.buildArguments(for: session, mcpConfigJSON: mcpJSON, memoryBlock: sessionMemoryBlock)
            let env = Self.buildEnvironment(for: session, isolatedDir: isolatedDir.url)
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
                activeTurnID = nil
                throw AgentBackendError.code(.launchFailed, "Failed to launch Claude Code CLI.")
            }
        }

        let userEvent: [String: Any] = [
            "type": "user",
            "message": [
                "role": "user",
                "content": [["type": "text", "text": turn.prompt]]
            ],
            "parent_tool_use_id": NSNull(),
            "session_id": ""
        ]
        var payload = try JSONSerialization.data(withJSONObject: userEvent)
        payload.append(10)
        do {
            try proc.writeAll(payload)
        } catch {
            busy = false
            activeTurnID = nil
            throw AgentBackendError.code(.transportFailed, "Failed to write prompt to Claude Code.")
        }

        let cont = continuation
        let secret = session.secret
        let limits = session.profile.limits
        let turnID = turn.turnID

        Task.detached { [weak self] in
            var normalizer = ClaudeStreamNormalizer(secret: secret, turnID: turnID)
            var buffer = NDJSONLineBuffer(maxLineBytes: limits.maxLineBytes, maxTotalBytes: limits.maxOutputBytes)
            var chunk = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(limits.timeoutSeconds)
            var terminalEmitted = false

            while !terminalEmitted {
                if Date() >= deadline {
                    proc.terminateGroup(graceMilliseconds: 250)
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .timedOut, message: "Claude Code turn timed out."))))
                    terminalEmitted = true
                    break
                }
                var pfd = pollfd(fd: proc.stdoutFD, events: Int16(POLLIN), revents: 0)
                let pr = poll(&pfd, 1, 100)
                if pr < 0 {
                    if errno == EINTR { continue }
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .transportFailed, message: "Read failed from Claude Code."))))
                    terminalEmitted = true
                    break
                }
                if pr == 0 {
                    if !proc.isRunning() {
                        break
                    }
                    continue
                }
                let n = chunk.withUnsafeMutableBytes { Darwin.read(proc.stdoutFD, $0.baseAddress, $0.count) }
                if n < 0 {
                    if errno == EINTR { continue }
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .transportFailed, message: "Read error from Claude Code."))))
                    terminalEmitted = true
                    break
                }
                if n == 0 { break }

                do {
                    let lines = try buffer.consume(Data(chunk.prefix(n)))
                    for line in lines {
                        let events = try normalizer.consume(line)
                        for event in events {
                            cont.yield(event)
                            if case .terminal = event {
                                terminalEmitted = true
                            }
                        }
                        if terminalEmitted { break }
                    }
                } catch let err as AgentBackendError {
                    let (code, msg): (AgentErrorCode, String)
                    if case .code(let c, let m) = err { (code, msg) = (c, m) }
                    else { (code, msg) = (.malformedEvent, "Invalid stream event.") }
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: code, message: msg))))
                    terminalEmitted = true
                    proc.terminateGroup(graceMilliseconds: 200)
                } catch {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .malformedEvent, message: "Unexpected stream error."))))
                    terminalEmitted = true
                    proc.terminateGroup(graceMilliseconds: 200)
                }
            }

            if !terminalEmitted {
                if let trailing = try? buffer.flush(), let events = try? normalizer.consume(trailing) {
                    for event in events {
                        cont.yield(event)
                        if case .terminal = event { terminalEmitted = true }
                    }
                }
            }

            if !terminalEmitted {
                let flushed = normalizer.flushRedactors()
                for ev in flushed { cont.yield(ev) }
                let wasCancelled = await self?.wasCancelled() ?? false
                if wasCancelled {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .cancelled)))
                } else {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .noTerminal, message: "Claude Code exited without a terminal result."))))
                }
            }

            await self?.markTurnFinished(turnID: turnID)
        }
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {
        guard let proc = processGroup, proc.isRunning() else {
            throw AgentBackendError.notStarted
        }
        let response: [String: Any] = [
            "type": "control_response",
            "response": [
                "subtype": "success",
                "request_id": requestID,
                "response": [
                    "behavior": allow ? "allow" : "deny"
                ]
            ]
        ]
        var data = try JSONSerialization.data(withJSONObject: response)
        data.append(10)
        try proc.writeAll(data)
    }

    public func cancel() async {
        cancelled = true
        busy = false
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
        activeTurnID = nil
    }

    private func wasCancelled() -> Bool { cancelled }

    private func markTurnFinished(turnID: UUID) {
        if activeTurnID == turnID {
            activeTurnID = nil
            busy = false
        }
    }
}

/// Normalises Claude Code stream-json events into typed `AgentEvent` values.
/// Unknown event kinds emit `.diagnostic` rather than failing the turn.
public struct ClaudeStreamNormalizer: Sendable {
    private let secret: String
    private let turnID: UUID
    private var textRedactor: SecretRedactor
    private var thinkingRedactor: SecretRedactor
    private var accumulatedText = ""
    private var emittedTerminal = false

    public init(secret: String = "", turnID: UUID = UUID()) {
        self.secret = secret
        self.turnID = turnID
        self.textRedactor = SecretRedactor(secret: secret)
        self.thinkingRedactor = SecretRedactor(secret: secret)
    }

    public mutating func consume(_ line: Data) throws -> [AgentEvent] {
        guard !emittedTerminal else { return [] }
        let obj = try NDJSONLineBuffer.decodeObject(line)
        guard let kind = obj["type"] as? String else {
            return [.diagnostic("claude: event missing 'type' field")]
        }

        switch kind {
        case "system":
            let subtype = obj["subtype"] as? String ?? "unknown"
            return [.diagnostic("claude.system.\(subtype)")]

        case "stream_event":
            guard let inner = obj["event"] as? [String: Any],
                  let sub = inner["type"] as? String else {
                return [.diagnostic("claude.stream_event: missing inner event")]
            }
            switch sub {
            case "content_block_start":
                guard let block = inner["content_block"] as? [String: Any],
                      let blockType = block["type"] as? String else { return [] }
                if blockType == "text", let text = block["text"] as? String, !text.isEmpty {
                    accumulatedText += text
                    let safe = textRedactor.ingest(text)
                    return safe.isEmpty ? [] : [.textDelta(safe)]
                } else if blockType == "thinking", let text = block["thinking"] as? String, !text.isEmpty {
                    let safe = thinkingRedactor.ingest(text)
                    return safe.isEmpty ? [] : [.thinkingDelta(safe)]
                } else if blockType == "tool_use" {
                    let id = block["id"] as? String ?? UUID().uuidString
                    let name = block["name"] as? String ?? "tool"
                    return [.toolCall(ToolCallEvent(callID: id, name: name, inputSummary: ""))]
                }
                return [.diagnostic("claude.content_block_start.\(blockType)")]

            case "content_block_delta":
                guard let delta = inner["delta"] as? [String: Any],
                      let deltaType = delta["type"] as? String else { return [] }
                if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                    accumulatedText += text
                    let safe = textRedactor.ingest(text)
                    return safe.isEmpty ? [] : [.textDelta(safe)]
                } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                    let safe = thinkingRedactor.ingest(thinking)
                    return safe.isEmpty ? [] : [.thinkingDelta(safe)]
                }
                return []

            case "message_delta":
                if let usage = inner["usage"] as? [String: Any] {
                    return [.usage(UsageEvent(
                        inputTokens: usage["input_tokens"] as? Int,
                        outputTokens: usage["output_tokens"] as? Int
                    ))]
                }
                return []

            case "message_start", "message_stop", "content_block_stop":
                return []

            default:
                return [.diagnostic("claude.stream_event.\(sub)")]
            }

        case "assistant":
            var out: [AgentEvent] = []
            if let message = obj["message"] as? [String: Any],
               let content = message["content"] as? [[String: Any]] {
                for block in content {
                    guard let bType = block["type"] as? String else { continue }
                    if bType == "tool_use" {
                        let id = block["id"] as? String ?? UUID().uuidString
                        let name = block["name"] as? String ?? "tool"
                        let summary = SecretRedactor.redact(Self.compactJSON(block["input"]), secret: secret)
                        out.append(.toolCall(ToolCallEvent(callID: id, name: name, inputSummary: summary)))
                    } else if bType == "thinking", let t = block["thinking"] as? String, !t.isEmpty {
                        out.append(.diagnostic("claude.thinking_block"))
                    }
                }
            }
            return out

        case "user":
            var out: [AgentEvent] = []
            if let message = obj["message"] as? [String: Any],
               let content = message["content"] as? [[String: Any]] {
                for block in content where block["type"] as? String == "tool_result" {
                    let id = block["tool_use_id"] as? String ?? ""
                    let isError = block["is_error"] as? Bool ?? false
                    let rawOutput: String
                    if let s = block["content"] as? String {
                        rawOutput = s
                    } else {
                        rawOutput = Self.compactJSON(block["content"])
                    }
                    let summary = SecretRedactor.redact(String(rawOutput.prefix(1000)), secret: secret)
                    out.append(.toolResult(ToolResultEvent(callID: id, outputSummary: summary, isError: isError)))
                }
            }
            return out

        case "control_request":
            let requestID = obj["request_id"] as? String ?? UUID().uuidString
            let request = obj["request"] as? [String: Any] ?? [:]
            let toolName = request["tool_name"] as? String ?? "tool"
            let summary = SecretRedactor.redact(Self.compactJSON(request["input"]), secret: secret)
            return [.permissionRequest(PermissionRequestEvent(
                requestID: requestID,
                toolName: toolName,
                summary: summary,
                isWriteOperation: !["Read", "Glob", "Grep", "LS"].contains(toolName)
            ))]

        case "result":
            emittedTerminal = true
            var out = flushRedactors()
            let subtype = obj["subtype"] as? String ?? ""
            let isError = obj["is_error"] as? Bool ?? (subtype != "success")
            if let usage = obj["usage"] as? [String: Any] {
                out.append(.usage(UsageEvent(
                    inputTokens: usage["input_tokens"] as? Int,
                    outputTokens: usage["output_tokens"] as? Int
                )))
            }
            if isError {
                let msg = SecretRedactor.redact((obj["result"] as? String) ?? (obj["error"] as? String) ?? "Claude Code error", secret: secret)
                out.append(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg))))
            } else {
                let raw = (obj["result"] as? String) ?? accumulatedText
                let safe = SecretRedactor.redact(raw, secret: secret)
                out.append(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: safe))))
            }
            return out

        case "error":
            emittedTerminal = true
            var out = flushRedactors()
            let msg = SecretRedactor.redact((obj["message"] as? String) ?? (obj["error"] as? String) ?? "Claude Code error", secret: secret)
            out.append(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg))))
            return out

        default:
            return [.diagnostic("claude.unknown.\(kind)")]
        }
    }

    public mutating func flushRedactors() -> [AgentEvent] {
        var out: [AgentEvent] = []
        let t = textRedactor.flush()
        if !t.isEmpty { out.append(.textDelta(t)) }
        let th = thinkingRedactor.flush()
        if !th.isEmpty { out.append(.thinkingDelta(th)) }
        return out
    }

    private static func compactJSON(_ value: Any?) -> String {
        guard let value, !(value is NSNull) else { return "" }
        if let s = value as? String { return String(s.prefix(500)) }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return String(String(describing: value).prefix(500))
        }
        return String(String(decoding: data, as: UTF8.self).prefix(500))
    }
}
