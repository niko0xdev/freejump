import Foundation
import Darwin
import Security

/// AgentBackend adapter for OpenCode CLI (`opencode run --format json --standalone`).
/// Generates an isolated temporary `OPENCODE_CONFIG` with custom provider & MCP settings
/// so the user's global OpenCode config is never modified.
public actor OpenCodeAdapter: AgentBackend {
    public nonisolated let kind: AgentKind = .openCode
    public nonisolated let capabilities: AgentCapabilities = AgentKind.openCode.defaultCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private let memoryBuilder: MemoryContextBuilder?
    private let frontmostAppProvider: (@Sendable () -> (appName: String, bundleIdentifier: String?))?
    private var session: AgentSessionConfig?
    private var isolatedDir: IsolatedTempDirectory?
    private var processGroup: OwnedProcessGroup?
    private var serveProcess: OwnedProcessGroup?
    private var servePort: UInt16?
    private var servePassword: String?
    private var remoteSessionID: String?
    private var hasInjectedSessionMemory = false
    private var lastInjectedAppKey: String?
    private var busy = false
    private var cancelled = false

    private static let desktopGUIInstruction = """
    [FreeJump Desktop GUI] When asked to open an app or browser (e.g. Chrome, Safari, Notes) or check a website visually, ALWAYS use the attached `freejump` MCP GUI tools (open_app, open_url, capture_screen, click, type_text, press_key, scroll, list_scoped_windows, read_window, focus_window, press, set_value) visibly on screen. NEVER substitute headless curl, WebFetch, or Playwright unless explicitly asked.
    """

    public init(
        memoryBuilder: MemoryContextBuilder? = nil,
        frontmostAppProvider: (@Sendable () -> (appName: String, bundleIdentifier: String?))? = nil
    ) {
        self.memoryBuilder = memoryBuilder
        self.frontmostAppProvider = frontmostAppProvider
        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    public static func composePrompt(
        userPrompt: String,
        includeDesktopInstruction: Bool,
        memoryBlock: String?
    ) -> String {
        var prefixes: [String] = []
        if includeDesktopInstruction {
            prefixes.append(desktopGUIInstruction)
        }
        if let memoryBlock = memoryBlock?.trimmingCharacters(in: .whitespacesAndNewlines), !memoryBlock.isEmpty {
            prefixes.append(memoryBlock)
        }
        guard !prefixes.isEmpty else {
            return userPrompt
        }
        return prefixes.joined(separator: "\n\n") + "\n\nUser request:\n\(userPrompt)"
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
        case .readOnly, .dryRun:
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

    public static func buildMCPConfigContentJSON(server: MCPServerConfig) throws -> String {
        let payload: [String: Any] = [
            "mcp": [
                server.name: [
                    "type": "local",
                    "command": [server.executablePath] + server.arguments,
                    "enabled": true,
                    "environment": server.environment
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    public static func buildArguments(
        for session: AgentSessionConfig,
        remoteSessionID: String? = nil,
        serverURL: String? = nil,
        prompt: String
    ) -> [String] {
        var args = [
            "run",
            "--format", "json"
        ]
        if let serverURL, !serverURL.isEmpty {
            args += ["--server", serverURL]
        } else {
            args.append("--standalone")
        }
        args.append("--archived")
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
        configPath: URL,
        serverPassword: String? = nil
    ) -> [String: String] {
        if session.profile.isCLIDefault {
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath)
            env["NO_COLOR"] = "1"
            if let mcp = session.mcpServer,
               let contentJSON = try? buildMCPConfigContentJSON(server: mcp) {
                env["OPENCODE_CONFIG_CONTENT"] = contentJSON
            }
            if let serverPassword, !serverPassword.isEmpty {
                env["OPENCODE_PASSWORD"] = serverPassword
                env["OPENCODE_SERVER_PASSWORD"] = serverPassword
            }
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
        } else if URL(fileURLWithPath: session.executablePath).lastPathComponent == "opencode" {
            startWarmServerIfPossible(for: session, isolatedDir: dir.url)
        }
    }

    private func startWarmServerIfPossible(for session: AgentSessionConfig, isolatedDir: URL) {
        guard let port = Self.findFreeLocalPort() else { return }
        var pwBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, pwBytes.count, &pwBytes)
        let password = pwBytes.map { String(format: "%02x", $0) }.joined()
        let configPath = isolatedDir.appendingPathComponent("opencode.json")
        let env = Self.buildEnvironment(
            for: session,
            isolatedDir: isolatedDir,
            configPath: configPath,
            serverPassword: password
        )
        guard let proc = try? OwnedProcessGroup.spawn(
            executablePath: session.executablePath,
            arguments: ["serve", "--hostname", "127.0.0.1", "--port", String(port)],
            currentDirectory: session.workspaceURL,
            environment: env,
            captureStderr: true
        ) else {
            return
        }
        proc.closeStdin()

        let deadline = Date().addingTimeInterval(2.0)
        var ready = false
        while Date() < deadline {
            if !proc.isRunning() { break }
            if Self.canConnectTCP(port: port) {
                ready = true
                break
            }
            usleep(40_000)
        }
        if ready {
            self.serveProcess = proc
            self.servePort = port
            self.servePassword = password
        } else {
            proc.terminateGroup(graceMilliseconds: 200)
            proc.closeStdout()
            proc.closeStderr()
        }
    }

    private static func findFreeLocalPort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return nil }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let rc = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &len)
            }
        }
        guard rc == 0 else { return nil }
        let port = UInt16(bigEndian: actual.sin_port)
        return port > 0 ? port : nil
    }

    private static func canConnectTCP(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return rc == 0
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
        let serverURL: String? = (serveProcess?.isRunning() == true && servePort != nil)
            ? "http://127.0.0.1:\(servePort!)"
            : nil
        let front = frontmostAppProvider?()
        let currentAppKey = front.map { SharedMemoryStore.canonicalKeySync(appName: $0.appName, bundleIdentifier: $0.bundleIdentifier) }
        let isFirstTurn = !hasInjectedSessionMemory && remoteSessionID == nil
        let appChanged = !isFirstTurn && currentAppKey != nil && !currentAppKey!.isEmpty && currentAppKey != lastInjectedAppKey
        var memoryBlock: String? = nil
        if isFirstTurn {
            if let explicit = session.memoryContext, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                memoryBlock = explicit
            } else if let builder = memoryBuilder {
                memoryBlock = await builder.build(
                    MemoryContextRequest(
                        scopes: (front != nil) ? [.global, .app] : [.global],
                        appName: front?.appName,
                        bundleIdentifier: front?.bundleIdentifier,
                        userPrompt: turn.prompt,
                        backendID: .openCode,
                        maxBytes: MemoryContextBuilder.defaultSessionMaxBytes,
                        includeBuiltInSkill: front != nil
                    )
                )?.text
            }
            hasInjectedSessionMemory = true
            lastInjectedAppKey = currentAppKey
        } else if appChanged, let front {
            if let builder = memoryBuilder {
                memoryBlock = await builder.build(
                    MemoryContextRequest(
                        scopes: [.app],
                        appName: front.appName,
                        bundleIdentifier: front.bundleIdentifier,
                        userPrompt: turn.prompt,
                        backendID: .openCode,
                        maxBytes: MemoryContextBuilder.defaultStepAppMaxBytes,
                        includeBuiltInSkill: true
                    )
                )?.text
            }
            lastInjectedAppKey = currentAppKey
        }
        let effectivePrompt = Self.composePrompt(
            userPrompt: turn.prompt,
            includeDesktopInstruction: session.mcpServer != nil && remoteSessionID == nil,
            memoryBlock: memoryBlock
        )
        let args = Self.buildArguments(for: session, remoteSessionID: remoteSessionID, serverURL: serverURL, prompt: effectivePrompt)
        let env = Self.buildEnvironment(
            for: session,
            isolatedDir: isolatedDir.url,
            configPath: configPath,
            serverPassword: serverURL != nil ? servePassword : nil
        )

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
        hasInjectedSessionMemory = false
        lastInjectedAppKey = nil
        if let proc = processGroup {
            processGroup = nil
            await Task.detached {
                proc.terminateGroup(graceMilliseconds: 300)
                proc.closeStdin()
                proc.closeStdout()
                proc.closeStderr()
            }.value
        }
        if let srv = serveProcess {
            serveProcess = nil
            servePort = nil
            servePassword = nil
            await Task.detached {
                srv.terminateGroup(graceMilliseconds: 300)
                srv.closeStdout()
                srv.closeStderr()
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
