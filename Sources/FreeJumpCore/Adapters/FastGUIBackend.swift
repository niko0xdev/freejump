import Foundation

public struct FastGUIModelRequest: Sendable {
    public let provider: DiscoveredAPIProvider
    public let systemPrompt: String
    public let messages: [FastGUIMessage]
    public let maxTokens: Int

    public init(
        provider: DiscoveredAPIProvider,
        systemPrompt: String,
        messages: [FastGUIMessage],
        maxTokens: Int = 2048
    ) {
        self.provider = provider
        self.systemPrompt = systemPrompt
        self.messages = messages
        self.maxTokens = maxTokens
    }
}

public struct FastGUIMessage: Sendable {
    public let role: String // "user" or "assistant"
    public let text: String
    public let imageBase64JPEG: String?

    public init(role: String, text: String, imageBase64JPEG: String? = nil) {
        self.role = role
        self.text = text
        self.imageBase64JPEG = imageBase64JPEG
    }
}

public enum FastGUIStreamError: Error, Sendable {
    case invalidEndpoint
    case httpStatus(Int, String)
    case transport(String)
}

/// Pure-Swift FreeFall-style direct GUI engine.
/// Calls the discovered LLM API directly over HTTP SSE (zero coding-CLI cold start),
/// streams one-command-per-line GUI instructions, and executes each line immediately
/// as soon as its newline arrives.
public actor FastGUIBackend: AgentBackend {
    public typealias StreamTransport = @Sendable (
        _ request: FastGUIModelRequest,
        _ onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> Void

    public static let sentinelExecutablePath = "freejump://fast-gui"

    public nonisolated let kind: AgentKind = .claudeCode
    public nonisolated let capabilities: AgentCapabilities = AgentCapabilities(
        streaming: true,
        mcp: true,
        permissionModes: [.readOnly, .ask, .auto],
        sessionResume: true,
        supportedProtocols: [.anthropicMessages, .openAIChatCompletions]
    )
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    private let executor: VerifiedActionExecutor
    private let guiDriver: any MacGUIDriver
    private var provider: DiscoveredAPIProvider
    private let customStreamTransport: StreamTransport?
    private let maxSteps: Int
    private let actionSettleOverride: ((FastGUICommand) -> UInt64)?

    private var session: AgentSessionConfig?
    private var history: [FastGUIMessage] = []
    private var activeTask: Task<Void, Never>?
    private var busy = false
    private var cancelled = false

    // Per-turn perception state for exact coordinate mapping, #N elements, and inspect zoom.
    private var latestMapping: ScreenMapping?
    private var latestImagePath: String?
    private var latestElementTable: ActionableElementSnapshot?
    private var pendingInspectJPEG: String?

    public static let systemPrompt = """
    You are FreeJump, a fast macOS desktop agent that operates the computer directly by emitting short command lines (one command per line). Each line executes IMMEDIATELY as soon as you finish writing it.

    Commands (when a screenshot is attached, X Y are screenshot pixels and are mapped automatically to logical screen points):
    open "Google Chrome"
    open_url "https://www.google.com/search?q=BTC+price" "Google Chrome"
    click #N | press #N       (preferred: act on numbered element #N from the table)
    focus #N                  (focus element #N)
    type #N "text"            (focus & type into #N; append \\n inside quotes to press Return)
    click X Y [left|right] [x2]
    double X Y
    move X Y
    drag X1 Y1 X2 Y2
    type "text"               (types into focused field; append \\n inside quotes to press Return)
    press KEY[+KEY]           (e.g. press cmd+l, press cmd+t, press cmd+k, press return, press escape)
    scroll X Y DX DY          (DY > 0 scrolls down)
    inspect X Y W H           (zoom 2x into a screenshot region for next step)
    wait MS                   (50-10000)
    say "short status"
    done "final answer"

    Rules:
    - Prefer element commands (click #N, press #N, type #N "text") when the target is in the numbered table — they are faster and exact even without Screen Recording.
    - Emit up to 6 confident commands per turn (e.g. click #2 then type "BTC\\n"), and stop after actions that change the screen (open, open_url, submit, dialog).
    - For plain factual, math, translation, or coding questions that do NOT ask to open or interact with an app, answer immediately with: done "your answer".
    - When asked to open an app/browser (Chrome, Safari, Slack, Notes...) or check something visually, ALWAYS emit open_url / open immediately. Never simulate headless output.
    - Use the numbered element table, visible window text, and screenshot (when available) together, and ALWAYS finish with done "concise answer in the user's language".
    - Never touch password managers (1Password, Keychain Access, Passwords, Bitwarden) or type into password fields.
    - Reply with command lines only. Keep answers concise (short Markdown is allowed inside done "...").
    """

    public init(
        executor: VerifiedActionExecutor,
        guiDriver: any MacGUIDriver = LiveMacGUIDriver(),
        provider: DiscoveredAPIProvider,
        maxSteps: Int = 8,
        actionSettleOverride: ((FastGUICommand) -> UInt64)? = nil,
        streamTransport: StreamTransport? = nil
    ) {
        self.executor = executor
        self.guiDriver = guiDriver
        self.provider = provider
        self.maxSteps = max(1, min(maxSteps, 12))
        self.actionSettleOverride = actionSettleOverride
        self.customStreamTransport = streamTransport

        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { cont in
            captured = cont
        }
        self.continuation = captured
    }

    public func updateProvider(_ newProvider: DiscoveredAPIProvider) {
        self.provider = newProvider
    }

    public func probe() async -> AgentProbeResult {
        AgentProbeResult(
            status: .available,
            executablePath: Self.sentinelExecutablePath,
            version: provider.redactedLabel
        )
    }

    public func start(session: AgentSessionConfig) async throws {
        await cancel()
        self.session = session
        self.cancelled = false
        self.history = []
    }

    public func send(turn: AgentTurnRequest) async throws {
        guard !busy else { throw AgentBackendError.busy }
        let trimmed = turn.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AgentBackendError.code(.invalidPrompt, "Prompt is empty.")
        }
        busy = true
        cancelled = false

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runTurn(turn)
        }
        activeTask = task
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {
        continuation.yield(.diagnostic("fastgui.permission_response.\(allow ? "allow" : "deny").\(requestID)"))
    }

    public func cancel() async {
        cancelled = true
        busy = false
        activeTask?.cancel()
        activeTask = nil
        history = []
    }

    private func runTurn(_ turn: AgentTurnRequest) async {
        let turnID = turn.turnID
        let secret = provider.secret
        var executedAnyActionOverall = false
        var lastObservations: [String] = []
        var consecutiveAllRefusedSteps = 0
        pendingInspectJPEG = nil

        defer {
            busy = false
            activeTask = nil
        }

        for step in 1...maxSteps {
            if Task.isCancelled || cancelled {
                continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .cancelled)))
                return
            }

            let screenContext = await captureContextIfAvailable()
            let preActionSignature = uiStateSignature()
            let userContent: String
            if step == 1 {
                userContent = "\(screenContext.textSummary)\n\nUser request: \(turn.prompt)"
            } else {
                let obsText = lastObservations.isEmpty
                    ? "Previous actions ran."
                    : lastObservations.map { "- \($0)" }.joined(separator: "\n")
                userContent = "\(screenContext.textSummary)\n\nAction results from previous step:\n\(obsText)\n\nContinue until the task is complete, then emit done \"...\"."
            }

            let stepImage = pendingInspectJPEG ?? screenContext.jpegBase64
            pendingInspectJPEG = nil
            history.append(FastGUIMessage(
                role: "user",
                text: userContent,
                imageBase64JPEG: stepImage
            ))

            // Keep only the latest 2 screenshots in history to keep token cost and latency tiny.
            pruneOldImages(keepLast: 2)

            let actor = self
            var stepAssistantRaw = ""
            var stepCommands: [FastGUICommand] = []
            var stepObservations: [String] = []
            var doneText: String? = nil
            var longestWaitMS = 0

            let execQueue = CommandQueueBox()
            let currentRequest = FastGUIModelRequest(
                provider: provider,
                systemPrompt: Self.systemPrompt,
                messages: history,
                maxTokens: 2048
            )

            let cont = continuation
            let runStream: (FastGUIModelRequest) async throws -> Void = { req in
                let onDelta: @Sendable (String) async -> Void = { delta in
                    let cmds = await execQueue.ingest(delta)
                    if !cmds.isEmpty {
                        await actor.appendStepRaw(delta, into: execQueue)
                        for cmd in cmds {
                            if let result = await actor.handleCommand(cmd, turnID: turnID, secret: secret) {
                                await execQueue.record(command: cmd, observation: result.observation, done: result.doneText, waitMS: result.waitMS, isError: result.isError)
                            }
                        }
                    } else {
                        await actor.appendStepRaw(delta, into: execQueue)
                    }
                }
                if let custom = self.customStreamTransport {
                    try await custom(req, onDelta)
                } else {
                    try await Self.runLiveSSE(request: req, onDelta: onDelta, onThinking: { thinking in
                        let safeThinking = SecretRedactor.redact(thinking, secret: secret)
                        if !safeThinking.isEmpty {
                            cont.yield(.thinkingDelta(safeThinking))
                        }
                    })
                }
            }

            do {
                try await runStream(currentRequest)
            } catch let err as FastGUIStreamError {
                // Retry once without images if provider rejects multimodal content blocks.
                if case .httpStatus(400, _) = err, screenContext.jpegBase64 != nil {
                    await execQueue.reset()
                    replaceLatestImageWithNil()
                    let textOnlyReq = FastGUIModelRequest(
                        provider: provider,
                        systemPrompt: Self.systemPrompt,
                        messages: history,
                        maxTokens: 2048
                    )
                    do {
                        try await runStream(textOnlyReq)
                    } catch {
                        let msg = SecretRedactor.redact(Self.describeError(error), secret: secret)
                        continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg))))
                        return
                    }
                } else {
                    let msg = SecretRedactor.redact(Self.describeError(err), secret: secret)
                    continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg))))
                    return
                }
            } catch {
                if Task.isCancelled || cancelled {
                    continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .cancelled)))
                    return
                }
                let msg = SecretRedactor.redact(Self.describeError(error), secret: secret)
                continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: msg))))
                return
            }

            var flushed = await execQueue.flush()
            for cmd in flushed.commands {
                if let result = await handleCommand(cmd, turnID: turnID, secret: secret) {
                    await execQueue.record(command: cmd, observation: result.observation, done: result.doneText, waitMS: result.waitMS, isError: result.isError)
                }
            }

            var summary = await execQueue.snapshot()
            // Safeguard against models exhausting max_tokens inside thinking blocks before emitting text.
            if summary.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && summary.commands.isEmpty && !cancelled {
                await execQueue.reset()
                let retryReq = FastGUIModelRequest(
                    provider: provider,
                    systemPrompt: Self.systemPrompt,
                    messages: history,
                    maxTokens: 4096
                )
                try? await runStream(retryReq)
                flushed = await execQueue.flush()
                for cmd in flushed.commands {
                    if let result = await handleCommand(cmd, turnID: turnID, secret: secret) {
                        await execQueue.record(command: cmd, observation: result.observation, done: result.doneText, waitMS: result.waitMS, isError: result.isError)
                    }
                }
                summary = await execQueue.snapshot()
            }

            stepAssistantRaw = summary.rawText
            stepCommands = summary.commands
            stepObservations = summary.observations
            doneText = summary.doneText
            longestWaitMS = summary.maxWaitMS

            history.append(FastGUIMessage(role: "assistant", text: stepAssistantRaw))

            if let doneText {
                let safe = SecretRedactor.redact(doneText, secret: secret)
                continuation.yield(.textDelta(safe))
                continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: safe))))
                return
            }

            let executedActionThisStep = stepCommands.contains { cmd in
                switch cmd {
                case .openApp, .openURL, .move, .click, .drag, .typeText, .pressKey, .scroll, .inspect, .elementPress, .elementFocus, .elementType:
                    return true
                case .wait, .say, .done:
                    return false
                }
            }
            if executedActionThisStep {
                executedAnyActionOverall = true
                let allRefused = !summary.hadSuccess && summary.hadError
                if allRefused {
                    consecutiveAllRefusedSteps += 1
                    if consecutiveAllRefusedSteps >= 3 {
                        let reason = summary.observations.last ?? "Repeated action refusals."
                        let safe = SecretRedactor.redact("Stopped after 3 refused steps: \(reason)", secret: secret)
                        continuation.yield(.textDelta(safe))
                        continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: safe))))
                        return
                    }
                } else {
                    consecutiveAllRefusedSteps = 0
                }
            }

            if !executedActionThisStep {
                let fallback = !summary.prose.isEmpty
                    ? summary.prose
                    : (executedAnyActionOverall
                        ? "Đã thực hiện thao tác trên màn hình nhưng model không trả nội dung tóm tắt. Vui lòng kiểm tra cửa sổ đang mở."
                        : stepAssistantRaw.trimmingCharacters(in: .whitespacesAndNewlines))
                let safe = SecretRedactor.redact(
                    fallback.isEmpty ? "Model returned an empty response. Check your API model/key in Settings → Agents." : fallback,
                    secret: secret
                )
                continuation.yield(.textDelta(safe))
                continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: safe))))
                return
            }

            lastObservations = stepObservations
            let onlyInspect = stepCommands.allSatisfy {
                if case .inspect = $0 { return true }
                if case .say = $0 { return true }
                return false
            }
            if onlyInspect {
                continue
            }
            if actionSettleOverride == nil {
                await smartSettleAfterActions(stepCommands, previousSignature: preActionSignature)
            } else {
                let settleMS = max(longestWaitMS, defaultSettleMS(for: stepCommands))
                if settleMS > 0 {
                    try? await Task.sleep(for: .milliseconds(settleMS))
                }
            }
        }

        let summary = "Reached max steps (\(maxSteps)). Check the screen for the latest state."
        continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: summary))))
    }

    private func appendStepRaw(_ delta: String, into queue: CommandQueueBox) async {
        await queue.appendRaw(delta)
    }

    private struct CommandExecutionOutcome {
        let observation: String
        let doneText: String?
        let waitMS: Int
        let isError: Bool
    }

    private func mapPoint(x: Double, y: Double) -> (x: Double, y: Double) {
        guard let mapping = latestMapping else { return (x, y) }
        return mapping.toGlobal(shotX: x, shotY: y)
    }

    private func handleCommand(_ cmd: FastGUICommand, turnID: UUID, secret: String) async -> CommandExecutionOutcome? {
        if Task.isCancelled || cancelled { return nil }
        switch cmd {
        case .say(let text):
            let safe = SecretRedactor.redact(text, secret: secret)
            continuation.yield(.textDelta(safe + "\n"))
            return CommandExecutionOutcome(observation: "Said: \(safe)", doneText: nil, waitMS: 0, isError: false)

        case .done(let text):
            return CommandExecutionOutcome(observation: "Done.", doneText: text, waitMS: 0, isError: false)

        case .wait(let ms):
            try? await Task.sleep(for: .milliseconds(ms))
            return CommandExecutionOutcome(observation: "Waited \(ms)ms.", doneText: nil, waitMS: 0, isError: false)

        case .openApp(let name):
            return await runTool(name: "open_app", args: ["app_name": name], summary: name, secret: secret, waitMS: 600)

        case .openURL(let url, let appName):
            var args: [String: Any] = ["url": url]
            if let appName { args["app_name"] = appName }
            return await runTool(name: "open_url", args: args, summary: url, secret: secret, waitMS: 1600)

        case .move(let x, let y):
            let pt = mapPoint(x: x, y: y)
            return await runTool(name: "move_mouse", args: ["x": pt.x, "y": pt.y], summary: "(\(Int(pt.x)), \(Int(pt.y)))", secret: secret, waitMS: 150)

        case .click(let x, let y, let button, let clicks):
            let pt = mapPoint(x: x, y: y)
            return await runTool(
                name: "click",
                args: ["x": pt.x, "y": pt.y, "button": button, "clicks": clicks],
                summary: "(\(Int(pt.x)), \(Int(pt.y)))",
                secret: secret,
                waitMS: 350
            )

        case .drag(let x1, let y1, let x2, let y2):
            let p1 = mapPoint(x: x1, y: y1)
            let p2 = mapPoint(x: x2, y: y2)
            return await runTool(
                name: "drag",
                args: ["x1": p1.x, "y1": p1.y, "x2": p2.x, "y2": p2.y],
                summary: "(\(Int(p1.x)), \(Int(p1.y))) → (\(Int(p2.x)), \(Int(p2.y)))",
                secret: secret,
                waitMS: 350
            )

        case .inspect(let x, let y, let w, let h):
            guard let path = latestImagePath,
                  let cropped = guiDriver.cropInspectRegion(imagePath: path, x: x, y: y, w: w, h: h) else {
                return CommandExecutionOutcome(observation: "inspect: no screenshot available to zoom", doneText: nil, waitMS: 0, isError: true)
            }
            pendingInspectJPEG = cropped
            return CommandExecutionOutcome(observation: "inspect: zoomed region (\(x), \(y), \(w)×\(h)) attached for next step", doneText: nil, waitMS: 0, isError: false)

        case .elementPress(let id):
            let callID = UUID().uuidString
            let el = latestElementTable?.element(id: id)
            let label = el.map { "#\(id) \($0.shortRole) \"\($0.label)\"" } ?? "#\(id)"
            continuation.yield(.toolCall(ToolCallEvent(callID: callID, name: "press", inputSummary: SecretRedactor.redact(label, secret: secret))))
            let result = await executor.executeElementAction(id: id, action: .press, element: el)
            let msg = SecretRedactor.redact((result.payload["message"] as? String) ?? "ok", secret: secret)
            continuation.yield(.toolResult(ToolResultEvent(callID: callID, name: "press", outputSummary: msg, isError: result.isError)))
            return CommandExecutionOutcome(observation: "press #\(id): \(msg)", doneText: nil, waitMS: result.isError ? 0 : 350, isError: result.isError)

        case .elementFocus(let id):
            let callID = UUID().uuidString
            let el = latestElementTable?.element(id: id)
            let label = el.map { "#\(id) \($0.shortRole) \"\($0.label)\"" } ?? "#\(id)"
            continuation.yield(.toolCall(ToolCallEvent(callID: callID, name: "focus", inputSummary: SecretRedactor.redact(label, secret: secret))))
            let result = await executor.executeElementAction(id: id, action: .focus, element: el)
            let msg = SecretRedactor.redact((result.payload["message"] as? String) ?? "ok", secret: secret)
            continuation.yield(.toolResult(ToolResultEvent(callID: callID, name: "focus", outputSummary: msg, isError: result.isError)))
            return CommandExecutionOutcome(observation: "focus #\(id): \(msg)", doneText: nil, waitMS: result.isError ? 0 : 150, isError: result.isError)

        case .elementType(let id, let text, let submit):
            let callID = UUID().uuidString
            let el = latestElementTable?.element(id: id)
            let label = "#\(id) \"\(text.prefix(40))\""
            continuation.yield(.toolCall(ToolCallEvent(callID: callID, name: "type", inputSummary: SecretRedactor.redact(label, secret: secret))))
            let result = await executor.executeElementAction(id: id, action: .type(text: text, submit: submit), element: el)
            let msg = SecretRedactor.redact((result.payload["message"] as? String) ?? "ok", secret: secret)
            continuation.yield(.toolResult(ToolResultEvent(callID: callID, name: "type", outputSummary: msg, isError: result.isError)))
            return CommandExecutionOutcome(observation: "type #\(id): \(msg)", doneText: nil, waitMS: result.isError ? 0 : (submit ? 900 : 250), isError: result.isError)

        case .typeText(let text, let submit):
            return await runTool(
                name: "type_text",
                args: ["text": text, "submit": submit],
                summary: text,
                secret: secret,
                waitMS: submit ? 900 : 250
            )

        case .pressKey(let combo):
            return await runTool(name: "press_key", args: ["combo": combo], summary: combo, secret: secret, waitMS: 350)

        case .scroll(let x, let y, let dx, let dy):
            let pt = mapPoint(x: x, y: y)
            let scaled: (dx: Double, dy: Double) = latestMapping?.scaleDelta(dx: Double(dx), dy: Double(dy)) ?? (Double(dx), Double(dy))
            let sdx = max(-2000, min(2000, Int(scaled.dx.rounded())))
            let sdy = max(-2000, min(2000, Int(scaled.dy.rounded())))
            return await runTool(
                name: "scroll",
                args: ["x": pt.x, "y": pt.y, "dx": sdx, "dy": sdy],
                summary: "(\(sdx), \(sdy))",
                secret: secret,
                waitMS: 300
            )
        }
    }

    private func runTool(
        name: String,
        args: [String: Any],
        summary: String,
        secret: String,
        waitMS: Int
    ) async -> CommandExecutionOutcome {
        let callID = UUID().uuidString
        continuation.yield(.toolCall(ToolCallEvent(callID: callID, name: name, inputSummary: SecretRedactor.redact(summary, secret: secret))))
        let result = await executor.executeTool(name: name, arguments: args)
        let msg = SecretRedactor.redact((result.payload["message"] as? String) ?? (result.payload["status"] as? String) ?? "ok", secret: secret)
        continuation.yield(.toolResult(ToolResultEvent(callID: callID, name: name, outputSummary: msg, isError: result.isError)))
        return CommandExecutionOutcome(observation: "\(name): \(msg)", doneText: nil, waitMS: result.isError ? 0 : waitMS, isError: result.isError)
    }

    private func defaultSettleMS(for commands: [FastGUICommand]) -> Int {
        if let override = actionSettleOverride {
            return Int(commands.map(override).max() ?? 0)
        }
        var maxMS = 0
        for cmd in commands {
            switch cmd {
            case .openURL: maxMS = max(maxMS, 1600)
            case .openApp: maxMS = max(maxMS, 600)
            case .typeText(_, true), .elementType(_, _, true): maxMS = max(maxMS, 900)
            case .click, .drag, .pressKey, .scroll, .typeText(_, false), .elementPress, .elementType(_, _, false): maxMS = max(maxMS, 350)
            case .move, .elementFocus: maxMS = max(maxMS, 150)
            case .wait, .say, .done, .inspect: break
            }
        }
        return maxMS
    }

    private func uiStateSignature() -> String {
        let front = guiDriver.frontmostAppInfo()
        let textPreview = guiDriver.frontmostWindowText(maxChars: 300)
        return "\(front.appName)|\(front.windowTitle)|\(textPreview.hashValue)"
    }

    private func smartSettleAfterActions(_ commands: [FastGUICommand], previousSignature: String) async {
        let openedURL = commands.contains { if case .openURL = $0 { return true }; return false }
        let openedApp = commands.contains { if case .openApp = $0 { return true }; return false }
        let minMS = openedURL ? 800 : (openedApp ? 350 : 220)
        let maxMS = openedURL ? 3000 : (openedApp ? 1500 : 1000)

        try? await Task.sleep(for: .milliseconds(minMS))
        var waited = minMS
        var lastSig = uiStateSignature()
        while waited < maxMS && !Task.isCancelled && !cancelled {
            let currentText = guiDriver.frontmostWindowText(maxChars: 600)
            if lastSig != previousSignature && (!openedURL || currentText.count > 80) {
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            waited += 150
            let nextSig = uiStateSignature()
            if nextSig != lastSig {
                lastSig = nextSig
                if !openedURL || currentText.count > 80 {
                    try? await Task.sleep(for: .milliseconds(150))
                    return
                }
            }
        }
    }

    private func captureContextIfAvailable() async -> (textSummary: String, jpegBase64: String?) {
        let front = guiDriver.frontmostAppInfo()
        let windowText = guiDriver.frontmostWindowText(maxChars: 2400)
        let elements = guiDriver.frontmostElementTable(limit: 60)
        self.latestElementTable = elements

        var jpeg: String? = nil
        var screenHeader: String
        if guiDriver.isScreenCaptureGranted,
           case .success(let cap) = await guiDriver.captureScreen(windowPID: nil, maxWidth: 1280) {
            self.latestMapping = cap.mapping
            self.latestImagePath = cap.imagePath
            jpeg = cap.jpegBase64
            screenHeader = "Screenshot: \(cap.width)x\(cap.height) px (display \(Int(cap.screenWidth))x\(Int(cap.screenHeight)) pts) | Frontmost app: \(cap.frontmostApp) | Window: \(cap.frontmostTitle)"
        } else {
            self.latestMapping = nil
            self.latestImagePath = nil
            let note = guiDriver.isScreenCaptureGranted ? "screenshot unavailable" : "Screen Recording not granted"
            screenHeader = "Frontmost app: \(front.appName) | Window: \(front.windowTitle) | (\(note))"
        }

        var sections = [screenHeader]
        let tableText = elements.promptTable(mapping: latestMapping)
        if !tableText.isEmpty {
            sections.append("Elements (#id role \"label\" [x, y]):\n\(tableText)")
        }
        if !windowText.isEmpty {
            sections.append("Visible page/window text:\n\(windowText)")
        }
        return (sections.joined(separator: "\n\n"), jpeg)
    }

    private func pruneOldImages(keepLast: Int) {
        var seen = 0
        for idx in history.indices.reversed() {
            if history[idx].imageBase64JPEG != nil {
                seen += 1
                if seen > keepLast {
                    let msg = history[idx]
                    history[idx] = FastGUIMessage(role: msg.role, text: msg.text, imageBase64JPEG: nil)
                }
            }
        }
    }

    private func replaceLatestImageWithNil() {
        for idx in history.indices {
            if history[idx].imageBase64JPEG != nil {
                let msg = history[idx]
                history[idx] = FastGUIMessage(role: msg.role, text: msg.text, imageBase64JPEG: nil)
            }
        }
    }

    private static func describeError(_ error: Error) -> String {
        if let err = error as? FastGUIStreamError {
            switch err {
            case .invalidEndpoint: return "Invalid API endpoint URL."
            case .httpStatus(let code, let body): return "API HTTP \(code): \(body.prefix(160))"
            case .transport(let msg): return "API error: \(msg)"
            }
        }
        return error.localizedDescription
    }

    // MARK: - Live URLSession SSE Transport (Anthropic + OpenAI Chat Completions)
    public static let liveSSETransport: StreamTransport = { modelReq, onDelta in
        try await runLiveSSE(request: modelReq, onDelta: onDelta, onThinking: nil)
    }

    public static func runLiveSSE(
        request modelReq: FastGUIModelRequest,
        onDelta: @escaping @Sendable (String) async -> Void,
        onThinking: (@Sendable (String) async -> Void)? = nil
    ) async throws {
        guard let url = modelReq.provider.endpointURL() else {
            throw FastGUIStreamError.invalidEndpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("FreeJump/0.5.0", forHTTPHeaderField: "User-Agent")

        switch modelReq.provider.authMode {
        case .bearer:
            request.setValue("Bearer \(modelReq.provider.secret)", forHTTPHeaderField: "Authorization")
        case .apiKey:
            request.setValue(modelReq.provider.secret, forHTTPHeaderField: "x-api-key")
        case .none:
            break
        }

        let body: [String: Any]
        switch modelReq.provider.protocolKind {
        case .anthropicMessages:
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let msgs: [[String: Any]] = modelReq.messages.map { m in
                if m.role == "user", let b64 = m.imageBase64JPEG {
                    return [
                        "role": "user",
                        "content": [
                            [
                                "type": "image",
                                "source": [
                                    "type": "base64",
                                    "media_type": "image/jpeg",
                                    "data": b64
                                ]
                            ],
                            ["type": "text", "text": m.text]
                        ]
                    ]
                }
                return ["role": m.role, "content": m.text]
            }
            body = [
                "model": modelReq.provider.model,
                "max_tokens": modelReq.maxTokens,
                "stream": true,
                "system": modelReq.systemPrompt,
                "messages": msgs
            ]

        case .openAIChatCompletions, .openAIResponses:
            var msgs: [[String: Any]] = [["role": "system", "content": modelReq.systemPrompt]]
            for m in modelReq.messages {
                if m.role == "user", let b64 = m.imageBase64JPEG {
                    msgs.append([
                        "role": "user",
                        "content": [
                            ["type": "text", "text": m.text],
                            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]]
                        ]
                    ])
                } else {
                    msgs.append(["role": m.role, "content": m.text])
                }
            }
            body = [
                "model": modelReq.provider.model,
                "max_tokens": modelReq.maxTokens,
                "stream": true,
                "messages": msgs
            ]
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FastGUIStreamError.transport("No HTTP response.")
        }
        guard (200...299).contains(http.statusCode) else {
            var errData = Data()
            for try await b in bytes {
                errData.append(b)
                if errData.count > 1024 { break }
            }
            let errBody = String(decoding: errData, as: UTF8.self)
            throw FastGUIStreamError.httpStatus(http.statusCode, errBody)
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" || payload.isEmpty { continue }
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            switch modelReq.provider.protocolKind {
            case .anthropicMessages:
                if obj["type"] as? String == "content_block_delta",
                   let delta = obj["delta"] as? [String: Any] {
                    let deltaType = delta["type"] as? String
                    if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                        await onDelta(text)
                    } else if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                        await onThinking?(thinking)
                    }
                }
            case .openAIChatCompletions, .openAIResponses:
                if let choices = obj["choices"] as? [[String: Any]],
                   let first = choices.first,
                   let delta = first["delta"] as? [String: Any],
                   let content = delta["content"] as? String, !content.isEmpty {
                    await onDelta(content)
                }
            }
        }
    }
}

private actor CommandQueueBox {
    private var parser = FastGUICommandParser()
    private var rawText = ""
    private var commands: [FastGUICommand] = []
    private var observations: [String] = []
    private var flushedProse = ""
    private var doneText: String? = nil
    private var maxWaitMS = 0
    private var hadSuccess = false
    private var hadError = false

    func ingest(_ delta: String) -> [FastGUICommand] {
        parser.consume(delta)
    }

    func appendRaw(_ delta: String) {
        rawText.append(delta)
    }

    func record(command: FastGUICommand, observation: String, done: String?, waitMS: Int, isError: Bool = false) {
        commands.append(command)
        observations.append(observation)
        if isError { hadError = true } else { hadSuccess = true }
        if let done, doneText == nil {
            doneText = done
        }
        maxWaitMS = max(maxWaitMS, waitMS)
    }

    func flush() -> (commands: [FastGUICommand], prose: String) {
        let res = parser.flush()
        if !res.prose.isEmpty {
            flushedProse = res.prose
        }
        return res
    }

    func reset() {
        parser = FastGUICommandParser()
        rawText = ""
        commands = []
        observations = []
        flushedProse = ""
        doneText = nil
        maxWaitMS = 0
        hadSuccess = false
        hadError = false
    }

    func snapshot() -> (rawText: String, commands: [FastGUICommand], observations: [String], doneText: String?, maxWaitMS: Int, prose: String, hadSuccess: Bool, hadError: Bool) {
        let res = parser.flush()
        let prose = !res.prose.isEmpty ? res.prose : flushedProse
        return (rawText, commands, observations, doneText, maxWaitMS, prose, hadSuccess, hadError)
    }
}
