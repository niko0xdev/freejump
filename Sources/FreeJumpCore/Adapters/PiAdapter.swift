import Foundation
import Darwin

/// AgentBackend adapter for Pi coding agent (`pi-coding-agent` / pi-mono) in `--mode json`.
/// NOTE: Pi is not installed on the development Mac; protocol is based on pi-coding-agent's
/// headless JSON mode. `capabilities.mcp` is `false` so Mac control is disabled for Pi
/// sessions and the UI explains why.
public actor PiAdapter: AgentBackend {
    public nonisolated let kind: AgentKind = .pi
    public nonisolated let capabilities: AgentCapabilities = AgentKind.pi.defaultCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private let memoryBuilder: MemoryContextBuilder?
    private let frontmostAppProvider: (@Sendable () -> (appName: String, bundleIdentifier: String?))?
    private var session: AgentSessionConfig?
    private var isolatedDir: IsolatedTempDirectory?
    private var processGroup: OwnedProcessGroup?
    private var sessionFilePath: String?
    private var hasInjectedSessionMemory = false
    private var lastInjectedAppKey: String?
    private var busy = false
    private var cancelled = false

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

    public static func composePrompt(userPrompt: String, memoryBlock: String?) -> String {
        guard let memoryBlock = memoryBlock?.trimmingCharacters(in: .whitespacesAndNewlines), !memoryBlock.isEmpty else {
            return userPrompt
        }
        return "\(memoryBlock)\n\nUser request:\n\(userPrompt)"
    }

    public func probe() async -> AgentProbeResult {
        let registry = AgentRegistry()
        let desc = await registry.discover(.pi)
        return AgentProbeResult(status: desc.status, executablePath: desc.executablePath, version: desc.version)
    }

    public static func buildModelsJSON(for session: AgentSessionConfig) throws -> String {
        let api: String
        switch session.profile.protocolKind {
        case .anthropicMessages: api = "anthropic-messages"
        case .openAIChatCompletions: api = "openai-completions"
        case .openAIResponses: api = "openai-responses"
        }
        var provider: [String: Any] = [
            "baseUrl": session.profile.baseURLString,
            "api": api,
            "models": [
                [
                    "id": session.profile.model,
                    "name": session.profile.model,
                    "reasoning": false,
                    "input": ["text"],
                    "cost": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0],
                    "contextWindow": 128000,
                    "maxTokens": 8192
                ] as [String: Any]
            ]
        ]
        if session.profile.authMode.requiresSecret {
            provider["apiKey"] = "FREEJUMP_ROUTER_KEY"
        }
        let payload: [String: Any] = ["providers": ["freejump": provider]]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    public static func buildArguments(
        for session: AgentSessionConfig,
        sessionFilePath: String? = nil,
        prompt: String
    ) -> [String] {
        var args = [
            "--mode", "json",
            "--print"
        ]
        if !session.profile.isCLIDefault {
            args += [
                "--provider", "freejump",
                "--model", session.profile.model,
                "--no-extensions",
                "--no-skills",
                "--no-prompt-templates",
                "--no-themes",
                "--no-context-files",
                "--offline"
            ]
        } else if !session.profile.model.isEmpty {
            args += ["--model", session.profile.model]
        }
        if let sessionFilePath, !sessionFilePath.isEmpty {
            args += ["--session", sessionFilePath]
        }
        switch session.profile.permissionMode {
        case .readOnly, .dryRun:
            args += ["--tools", "read,grep,find,ls"]
        case .ask, .auto:
            break
        }
        args.append(prompt)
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
            "PI_CODING_AGENT_DIR": isolatedDir.path,
            "PI_OFFLINE": "1",
            "PATH": ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath),
            "NO_COLOR": "1"
        ]
        if session.profile.authMode.requiresSecret {
            env["FREEJUMP_ROUTER_KEY"] = session.secret
        }
        return env
    }

    public func start(session: AgentSessionConfig) async throws {
        try session.profile.validate(secret: session.secret, for: .pi)
        await cancel()
        self.session = session
        self.cancelled = false
        let dir = try IsolatedTempDirectory(prefix: "freejump-pi")
        self.isolatedDir = dir
        self.sessionFilePath = dir.url.appendingPathComponent("session.jsonl").path
        if !session.profile.isCLIDefault {
            let modelsJSON = try Self.buildModelsJSON(for: session)
            try modelsJSON.write(to: dir.url.appendingPathComponent("models.json"), atomically: true, encoding: .utf8)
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

        let front = frontmostAppProvider?()
        let currentAppKey = front.map { SharedMemoryStore.canonicalKeySync(appName: $0.appName, bundleIdentifier: $0.bundleIdentifier) }
        let isFirstTurn = !hasInjectedSessionMemory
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
                        backendID: .pi,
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
                        backendID: .pi,
                        maxBytes: MemoryContextBuilder.defaultStepAppMaxBytes,
                        includeBuiltInSkill: true
                    )
                )?.text
            }
            lastInjectedAppKey = currentAppKey
        }
        let effectivePrompt = Self.composePrompt(userPrompt: turn.prompt, memoryBlock: memoryBlock)
        let args = Self.buildArguments(for: session, sessionFilePath: sessionFilePath, prompt: effectivePrompt)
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
            proc.closeStdin()
            self.processGroup = proc
        } catch {
            busy = false
            throw AgentBackendError.code(.launchFailed, "Failed to launch Pi CLI.")
        }

        let cont = continuation
        let secret = session.secret
        let limits = session.profile.limits
        let turnID = turn.turnID

        Task.detached { [weak self] in
            var normalizer = PiStreamNormalizer(secret: secret, turnID: turnID)
            var buffer = NDJSONLineBuffer(maxLineBytes: limits.maxLineBytes, maxTotalBytes: limits.maxOutputBytes)
            var chunk = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(limits.timeoutSeconds)
            var terminalEmitted = false

            while !terminalEmitted {
                if Date() >= deadline {
                    proc.terminateGroup(graceMilliseconds: 250)
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .timedOut, message: "Pi turn timed out."))))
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
                    else { (code, msg) = (.malformedEvent, "Invalid Pi stream event.") }
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: code, message: msg))))
                    terminalEmitted = true
                    proc.terminateGroup(graceMilliseconds: 200)
                } catch {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .malformedEvent, message: "Malformed Pi event."))))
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
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: "Pi exited with code \(exitCode)."))))
                }
            }

            await self?.finishTurn()
        }
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {
        continuation.yield(.diagnostic("pi.permission_response.\(allow ? "allow" : "deny").\(requestID)"))
    }

    public func cancel() async {
        cancelled = true
        busy = false
        sessionFilePath = nil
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
        if let dir = isolatedDir {
            isolatedDir = nil
            dir.cleanup()
        }
    }

    private func wasCancelled() -> Bool { cancelled }
    private func finishTurn() {
        busy = false
        processGroup = nil
    }
}

/// Normalises Pi (`pi-coding-agent --mode json`) JSONL events into typed `AgentEvent` values.
public struct PiStreamNormalizer: Sendable {
    private let secret: String
    private let turnID: UUID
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
            return [.diagnostic("pi: event missing 'type' field")]
        }

        switch type {
        case "message_update":
            guard let delta = obj["assistantMessageEvent"] as? [String: Any],
                  let deltaType = delta["type"] as? String else {
                return [.diagnostic("pi.message_update")]
            }
            if deltaType == "text_delta", let text = delta["delta"] as? String, !text.isEmpty {
                let safe = SecretRedactor.redact(text, secret: secret)
                accumulatedText += safe
                return [.textDelta(safe)]
            }
            if deltaType == "thinking_delta", let text = delta["delta"] as? String, !text.isEmpty {
                let safe = SecretRedactor.redact(text, secret: secret)
                return [.thinkingDelta(safe)]
            }
            return []

        case "tool_execution_start":
            let id = obj["toolCallId"] as? String ?? UUID().uuidString
            let name = obj["toolName"] as? String ?? "tool"
            let argsSummary = SecretRedactor.redact(String(describing: obj["args"] ?? "").prefix(500).description, secret: secret)
            return [.toolCall(ToolCallEvent(callID: id, name: name, inputSummary: argsSummary))]

        case "tool_execution_end":
            let id = obj["toolCallId"] as? String ?? UUID().uuidString
            let name = obj["toolName"] as? String
            let isError = obj["isError"] as? Bool ?? false
            let resultSummary = SecretRedactor.redact(String(describing: obj["result"] ?? "").prefix(1000).description, secret: secret)
            return [.toolResult(ToolResultEvent(callID: id, name: name, outputSummary: resultSummary, isError: isError))]

        case "message_end":
            if let message = obj["message"] as? [String: Any],
               message["stopReason"] as? String == "error" {
                let err = SecretRedactor.redact((message["errorMessage"] as? String) ?? "Pi model error", secret: secret)
                emittedTerminal = true
                return [.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: err)))]
            }
            return []

        case "agent_end":
            emittedTerminal = true
            if let messages = obj["messages"] as? [[String: Any]],
               let last = messages.last,
               last["stopReason"] as? String == "error" {
                let err = SecretRedactor.redact((last["errorMessage"] as? String) ?? "Pi model error", secret: secret)
                return [.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: err)))]
            }
            return [.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: accumulatedText)))]

        case "error":
            emittedTerminal = true
            let msg = SecretRedactor.redact((obj["message"] as? String) ?? "Pi error", secret: secret)
            return [.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg)))]

        default:
            return [.diagnostic("pi.unknown.\(type)")]
        }
    }
}
