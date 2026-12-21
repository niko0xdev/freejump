import Foundation
import Darwin

/// AgentBackend adapter for Google Gemini CLI (`gemini -p --output-format stream-json`).
/// Uses an isolated POSIX process group for hard Stop cancellation, redacts secrets,
/// and supports memory context injection.
public actor GeminiCLIAdapter: AgentBackend {
    public nonisolated let kind: AgentKind = .geminiCLI
    public nonisolated let capabilities: AgentCapabilities = AgentKind.geminiCLI.defaultCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private let memoryBuilder: MemoryContextBuilder?
    private var session: AgentSessionConfig?
    private var sessionMemoryBlock: String?
    private var processGroup: OwnedProcessGroup?
    private var busy = false
    private var cancelled = false

    public init(memoryBuilder: MemoryContextBuilder? = nil) {
        self.memoryBuilder = memoryBuilder
        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { captured = $0 }
        self.continuation = captured
    }

    public func probe() async -> AgentProbeResult {
        let registry = AgentRegistry()
        let desc = await registry.discover(.geminiCLI)
        return AgentProbeResult(status: desc.status, executablePath: desc.executablePath, version: desc.version)
    }

    public static func buildArguments(for session: AgentSessionConfig, prompt: String, memoryBlock: String? = nil) -> [String] {
        var args: [String] = []
        if !session.profile.model.isEmpty {
            args += ["-m", session.profile.model]
        }
        switch session.profile.permissionMode {
        case .readOnly, .dryRun:
            args += ["--approval-mode", "plan"]
        case .ask:
            args += ["--approval-mode", "default"]
        case .auto:
            args += ["--approval-mode", "auto_edit"]
        }
        args += ["--output-format", "stream-json"]
        let fullPrompt: String
        if let memoryBlock = memoryBlock?.trimmingCharacters(in: .whitespacesAndNewlines), !memoryBlock.isEmpty {
            fullPrompt = "\(memoryBlock)\n\n\(prompt)"
        } else {
            fullPrompt = prompt
        }
        args += ["-p", fullPrompt]
        return args
    }

    public func start(session: AgentSessionConfig) async throws {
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
                    backendID: .geminiCLI,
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
        guard let session else { throw AgentBackendError.notStarted }
        let trimmed = turn.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, turn.prompt.utf8.count <= session.profile.limits.maxPromptBytes else {
            throw AgentBackendError.code(.invalidPrompt, "Prompt is empty or exceeds size limit.")
        }

        busy = true
        cancelled = false
        let args = Self.buildArguments(for: session, prompt: turn.prompt, memoryBlock: sessionMemoryBlock)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ChildEnvironmentBuilder.buildPATH(executablePath: session.executablePath)
        env["NO_COLOR"] = "1"
        if !session.secret.isEmpty {
            env["GEMINI_API_KEY"] = session.secret
        }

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
            throw AgentBackendError.code(.launchFailed, "Failed to launch Gemini CLI.")
        }
        proc.closeStdin()

        let cont = continuation
        let turnID = turn.turnID
        let secret = session.secret
        let limits = session.profile.limits

        Task.detached { [weak self] in
            var buffer = NDJSONLineBuffer(maxLineBytes: limits.maxLineBytes, maxTotalBytes: limits.maxOutputBytes)
            var chunk = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(limits.timeoutSeconds)
            var terminalEmitted = false

            while !terminalEmitted {
                if Date() >= deadline {
                    proc.terminateGroup(graceMilliseconds: 250)
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .timedOut, message: "Gemini CLI turn timed out."))))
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
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                if let lines = try? buffer.consume(Data(chunk.prefix(n))) {
                    for line in lines {
                        if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                            let type = (obj["type"] as? String) ?? ""
                            if type == "message", let role = obj["role"] as? String, role == "assistant",
                               let content = obj["content"] as? String, !content.isEmpty {
                                cont.yield(.textDelta(SecretRedactor.redactPatterns(content, activeSecret: secret)))
                            } else if type == "error", let message = obj["message"] as? String {
                                cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: SecretRedactor.redactPatterns(message, activeSecret: secret)))))
                                terminalEmitted = true
                            } else if type == "result" {
                                cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: nil))))
                                terminalEmitted = true
                            }
                        } else if let text = String(data: line, encoding: .utf8), !text.isEmpty {
                            cont.yield(.textDelta(SecretRedactor.redactPatterns(text + "\n", activeSecret: secret)))
                        }
                    }
                }
            }
            let rawStatus = proc.waitForExit()
            let exit = proc.normalizedExitCode(rawStatus: rawStatus)
            if !terminalEmitted {
                if await self?.isCancelledState() == true {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .cancelled)))
                } else if exit == 0 {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: nil))))
                } else {
                    cont.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: "Gemini CLI exited with code \(exit)."))))
                }
            }
            await self?.markFinished()
        }
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {}

    public func cancel() async {
        cancelled = true
        if let proc = processGroup {
            proc.terminateGroup(graceMilliseconds: 250)
            processGroup = nil
        }
        busy = false
    }

    private func isCancelledState() -> Bool { cancelled }

    private func markFinished() {
        busy = false
        processGroup = nil
    }
}
