import Foundation

public struct TranscriptItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case user(String)
        case assistant(text: String, thinking: String, isIncomplete: Bool, receipt: String?)
        case toolCall(ToolCallEvent)
        case toolResult(ToolResultEvent)
        case permissionRequest(PermissionRequestEvent, decision: PermissionDecision?)
        case memoryConfirmation(entryID: String?, message: String, isError: Bool, undone: Bool)
        case diagnostic(String)
    }

    public enum PermissionDecision: Equatable, Sendable {
        case allowedOnce
        case denied
    }

    public let id: UUID
    public let turnID: UUID
    public var kind: Kind

    public init(id: UUID = UUID(), turnID: UUID, kind: Kind) {
        self.id = id
        self.turnID = turnID
        self.kind = kind
    }
}

public enum TurnCoordinatorState: Equatable, Sendable {
    case idle
    case running(turnID: UUID, generation: UInt64)
    case stopping(generation: UInt64)
}

public struct TurnCoordinatorSnapshot: Equatable, Sendable {
    public let sessionID: UUID
    public let generation: UInt64
    public let state: TurnCoordinatorState
    public let transcript: [TranscriptItem]
    public let statusText: String
    public let pendingPermission: PermissionRequestEvent?
    public let lastTerminal: TerminalEvent?
    public let isBusy: Bool
    public let isStopping: Bool
    public let needsUserInput: Bool
    public let usage: TaskUsageSnapshot
    public let pendingBudgetPause: UsageBudgetPause?
    public let contextUsage: ContextUsageSnapshot?
    public let pendingHandoff: HandoffRequest?

    public init(
        sessionID: UUID,
        generation: UInt64,
        state: TurnCoordinatorState,
        transcript: [TranscriptItem],
        statusText: String,
        pendingPermission: PermissionRequestEvent?,
        lastTerminal: TerminalEvent?,
        isBusy: Bool,
        isStopping: Bool,
        needsUserInput: Bool = false,
        usage: TaskUsageSnapshot = .zero,
        pendingBudgetPause: UsageBudgetPause? = nil,
        contextUsage: ContextUsageSnapshot? = nil,
        pendingHandoff: HandoffRequest? = nil
    ) {
        self.sessionID = sessionID
        self.generation = generation
        self.state = state
        self.transcript = transcript
        self.statusText = statusText
        self.pendingPermission = pendingPermission
        self.lastTerminal = lastTerminal
        self.isBusy = isBusy
        self.isStopping = isStopping
        self.needsUserInput = needsUserInput
        self.usage = usage
        self.pendingBudgetPause = pendingBudgetPause
        self.contextUsage = contextUsage
        self.pendingHandoff = pendingHandoff
    }
}

public enum TurnCoordinatorError: Error, Equatable, Sendable {
    case busy
    case stopping
    case emptyPrompt
    case promptTooLong(limit: Int)
    case incompatibleProtocol
    case invalidConfiguration(String)
}

/// Owns session and turn lifecycle independently of any CLI adapter or UI view.
/// Guarantees:
/// - Monotonic generation fencing (stale callbacks are discarded).
/// - Single terminal event per turn.
/// - Duplicate send rejection while a turn is running or stopping.
/// - Agent, profile, or workspace changes cancel in-flight work and start a new session.
/// - No persisted transcript and no automatic replay after Stop or relaunch.
public actor TurnCoordinator {
    public typealias SnapshotListener = @Sendable (TurnCoordinatorSnapshot) -> Void
    public typealias CancelHook = @Sendable () async -> Void

    public private(set) var sessionID = UUID()
    public private(set) var generation: UInt64 = 1
    public private(set) var state: TurnCoordinatorState = .idle
    public private(set) var transcript: [TranscriptItem] = []
    public private(set) var statusText = "Ready"
    public private(set) var pendingPermission: PermissionRequestEvent?
    public private(set) var lastTerminal: TerminalEvent?
    public private(set) var needsUserInput: Bool = false

    private var activeBackend: (any AgentBackend)?
    private var activeSessionConfig: AgentSessionConfig?
    private var activeEventTask: Task<Void, Never>?
    private var activePumpID: UUID?
    private var activePumpBackendID: ObjectIdentifier?
    private var activeTurnID: UUID?
    private var activeAssistantItemID: UUID?
    private var terminalSeenForTurn: Set<UUID> = []
    private var sessionStarted = false
    private var listeners: [UUID: SnapshotListener] = [:]
    private var cancelHooks: [UUID: CancelHook] = [:]
    private var pendingDeltaNotifyTask: Task<Void, Never>?
    private var lastDeltaNotifyAt: ContinuousClock.Instant?
    private var turnHasEmittedDelta = false
    private let deltaThrottleClock = ContinuousClock()
    private var presenceSink: (any AgentPresenceSink)?
    private let usageTracker: UsageTracker
    private var latestUsage: TaskUsageSnapshot = .zero
    private var latestContextUsage: ContextUsageSnapshot? = nil
    public private(set) var pendingHandoff: HandoffRequest? = nil
    public private(set) var pendingBudgetPause: UsageBudgetPause?
    private var lastSubmittedPrompt: String = ""

    public init(
        presenceSink: (any AgentPresenceSink)? = nil,
        usageConfigProvider: @escaping @Sendable () -> UsageBudgetConfig = { UserDefaultsUsageBudgetPreferences.shared.config }
    ) {
        self.presenceSink = presenceSink
        self.usageTracker = UsageTracker(configProvider: usageConfigProvider)
    }

    public func setPresenceSink(_ sink: (any AgentPresenceSink)?) {
        self.presenceSink = sink
    }

    private func emitPresence(
        phase: AgentPresencePhase,
        label: String,
        toolKind: String = "turn",
        generation eventGeneration: UInt64
    ) {
        guard let presenceSink else { return }
        let backend = activeBackend?.presenceBackend ?? .local
        presenceSink.emit(AgentPresenceEvent(
            generation: eventGeneration,
            phase: phase,
            label: PresenceLabelSanitiser.sanitizeRaw(label),
            toolKind: toolKind,
            backend: backend
        ))
    }

    public func addListener(_ listener: @escaping SnapshotListener) -> UUID {
        let id = UUID()
        listeners[id] = listener
        listener(snapshot())
        return id
    }

    public func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    public func addCancelHook(_ hook: @escaping CancelHook) -> UUID {
        let id = UUID()
        cancelHooks[id] = hook
        return id
    }

    public func removeCancelHook(_ id: UUID) {
        cancelHooks.removeValue(forKey: id)
    }

    public func snapshot() -> TurnCoordinatorSnapshot {
        let isBusy: Bool
        let isStopping: Bool
        switch state {
        case .idle: isBusy = false; isStopping = false
        case .running: isBusy = true; isStopping = false
        case .stopping: isBusy = false; isStopping = true
        }
        return TurnCoordinatorSnapshot(
            sessionID: sessionID,
            generation: generation,
            state: state,
            transcript: transcript,
            statusText: statusText,
            pendingPermission: pendingPermission,
            lastTerminal: lastTerminal,
            isBusy: isBusy,
            isStopping: isStopping,
            needsUserInput: needsUserInput,
            usage: latestUsage,
            pendingBudgetPause: pendingBudgetPause,
            contextUsage: latestContextUsage,
            pendingHandoff: pendingHandoff
        )
    }

    private func notify() {
        pendingDeltaNotifyTask?.cancel()
        pendingDeltaNotifyTask = nil
        lastDeltaNotifyAt = deltaThrottleClock.now
        let snap = snapshot()
        for listener in listeners.values {
            listener(snap)
        }
    }

    private func notifyDeltaThrottled() {
        if !turnHasEmittedDelta {
            turnHasEmittedDelta = true
            notify()
            return
        }
        let now = deltaThrottleClock.now
        if let last = lastDeltaNotifyAt, last.duration(to: now) >= .milliseconds(33) {
            notify()
            return
        }
        guard pendingDeltaNotifyTask == nil else { return }
        pendingDeltaNotifyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard !Task.isCancelled else { return }
            await self?.flushPendingDeltaNotify()
        }
    }

    private func flushPendingDeltaNotify() {
        guard pendingDeltaNotifyTask != nil else { return }
        pendingDeltaNotifyTask = nil
        lastDeltaNotifyAt = deltaThrottleClock.now
        let snap = snapshot()
        for listener in listeners.values {
            listener(snap)
        }
    }

    /// Reconfigures agent/profile/workspace. If anything changed, fences old work and starts a fresh session.
    public func configureSession(
        backend: any AgentBackend,
        executablePath: String,
        profile: RouterProfileV2,
        secret: String,
        workspaceURL: URL,
        mcpServer: MCPServerConfig? = nil
    ) async {
        let changed: Bool
        if let existing = activeSessionConfig {
            changed = existing.profile != profile
                || existing.workspaceURL != workspaceURL
                || existing.executablePath != executablePath
                || existing.secret != secret
                || activeBackend?.kind != backend.kind
                || existing.mcpServer != mcpServer
        } else {
            changed = true
        }

        if changed {
            await fenceAndReset(clearTranscript: false, reason: "Session reset")
            sessionID = UUID()
            sessionStarted = false
            activeBackend = backend
            activeSessionConfig = AgentSessionConfig(
                sessionID: sessionID,
                generation: generation,
                executablePath: executablePath,
                profile: profile,
                secret: secret,
                workspaceURL: workspaceURL,
                mcpServer: mcpServer
            )
            statusText = "Ready"
            notify()
        }
    }

    public func send(prompt: String) async throws -> UUID {
        switch state {
        case .running: throw TurnCoordinatorError.busy
        case .stopping: throw TurnCoordinatorError.stopping
        case .idle: break
        }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TurnCoordinatorError.emptyPrompt }
        guard let config = activeSessionConfig, let backend = activeBackend else {
            throw TurnCoordinatorError.invalidConfiguration("No agent session configured.")
        }
        guard prompt.utf8.count <= config.profile.limits.maxPromptBytes else {
            throw TurnCoordinatorError.promptTooLong(limit: config.profile.limits.maxPromptBytes)
        }
        guard config.profile.isCLIDefault || backend.capabilities.supportedProtocols.contains(config.profile.protocolKind) else {
            throw TurnCoordinatorError.incompatibleProtocol
        }

        let turnID = UUID()
        let turnGeneration = generation
        activeTurnID = turnID
        turnHasEmittedDelta = false
        lastSubmittedPrompt = prompt
        pendingBudgetPause = nil
        needsUserInput = false
        await usageTracker.beginTask(model: config.profile.model)
        latestUsage = await usageTracker.snapshot()
        state = .running(turnID: turnID, generation: turnGeneration)
        pendingPermission = nil
        statusText = "Connecting to router..."

        transcript.append(TranscriptItem(turnID: turnID, kind: .user(prompt)))
        let assistantItem = TranscriptItem(
            turnID: turnID,
            kind: .assistant(text: "", thinking: "", isIncomplete: false, receipt: nil)
        )
        transcript.append(assistantItem)
        activeAssistantItemID = assistantItem.id
        emitPresence(phase: .thinking, label: "Thinking", toolKind: "turn", generation: turnGeneration)
        notify()

        if !sessionStarted {
            let refreshedConfig = AgentSessionConfig(
                sessionID: sessionID,
                generation: turnGeneration,
                executablePath: config.executablePath,
                profile: config.profile,
                secret: config.secret,
                workspaceURL: config.workspaceURL,
                mcpServer: backend.capabilities.mcp ? config.mcpServer : nil
            )
            activeSessionConfig = refreshedConfig
            startEventPump(for: backend, generation: turnGeneration)
            do {
                try await backend.start(session: refreshedConfig)
                guard generation == turnGeneration, activeTurnID == turnID else {
                    return turnID
                }
                sessionStarted = true
            } catch {
                handleEvent(
                    .terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .launchFailed, message: "Failed to start agent session."))),
                    generation: turnGeneration
                )
                throw error
            }
        }

        let request = AgentTurnRequest(turnID: turnID, generation: turnGeneration, prompt: prompt)
        do {
            try await backend.send(turn: request)
        } catch {
            handleEvent(
                .terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .transportFailed, message: "Failed to send prompt."))),
                generation: turnGeneration
            )
            throw error
        }
        return turnID
    }

    /// Sends a follow-up steering instruction while a turn is running.
    /// Uses native in-session steering when supported (`backend.steer(instruction:)` returns `true`).
    /// Otherwise fences the current generation cleanly, restarts with combined context, and preserves
    /// the single-terminal-event guarantee.
    public func steer(prompt: String) async throws -> UUID {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TurnCoordinatorError.emptyPrompt }
        guard case .running(let activeID, _) = state,
              let backend = activeBackend,
              let config = activeSessionConfig else {
            return try await send(prompt: prompt)
        }
        guard prompt.utf8.count <= config.profile.limits.maxPromptBytes else {
            throw TurnCoordinatorError.promptTooLong(limit: config.profile.limits.maxPromptBytes)
        }

        if (try? await backend.steer(instruction: trimmed)) == true {
            transcript.append(TranscriptItem(turnID: activeID, kind: .user("↳ Steering: \(trimmed)")))
            statusText = "Steering current task..."
            notify()
            return activeID
        }

        // Backend does not support live in-session steering: cancel cleanly without emitting
        // a duplicate terminal event, then restart with combined instructions.
        let priorPrompt = lastSubmittedPrompt
        let combined = priorPrompt.isEmpty
            ? trimmed
            : "Original request:\n\(priorPrompt)\n\nUpdated steering instruction (takes priority):\n\(trimmed)"
        generation &+= 1
        let restartGen = generation
        sessionStarted = false
        pendingPermission = nil
        needsUserInput = false
        terminalSeenForTurn.insert(activeID)
        await backend.cancel()
        guard generation == restartGen else {
            return activeID
        }

        transcript.append(TranscriptItem(turnID: activeID, kind: .diagnostic("Restarted task with steering update.")))
        transcript.append(TranscriptItem(turnID: activeID, kind: .user("↳ Steering: \(trimmed)")))
        let newTurnID = UUID()
        activeTurnID = newTurnID
        lastSubmittedPrompt = combined
        turnHasEmittedDelta = false
        state = .running(turnID: newTurnID, generation: restartGen)
        let assistantItem = TranscriptItem(
            turnID: newTurnID,
            kind: .assistant(text: "", thinking: "", isIncomplete: false, receipt: nil)
        )
        transcript.append(assistantItem)
        activeAssistantItemID = assistantItem.id
        statusText = "Restarting with steering..."
        notify()

        let refreshedConfig = AgentSessionConfig(
            sessionID: sessionID,
            generation: restartGen,
            executablePath: config.executablePath,
            profile: config.profile,
            secret: config.secret,
            workspaceURL: config.workspaceURL,
            mcpServer: backend.capabilities.mcp ? config.mcpServer : nil
        )
        activeSessionConfig = refreshedConfig
        // Keep the existing single-consumer AsyncStream pump alive when restarting on the same backend.
        if activeEventTask == nil {
            startEventPump(for: backend, generation: restartGen)
        }
        try await backend.start(session: refreshedConfig)
        guard generation == restartGen, activeTurnID == newTurnID else {
            return newTurnID
        }
        sessionStarted = true
        try await backend.send(turn: AgentTurnRequest(turnID: newTurnID, generation: restartGen, prompt: combined))
        return newTurnID
    }

    public func continueAfterBudgetPause() async {
        guard pendingBudgetPause != nil else { return }
        pendingBudgetPause = nil
        await usageTracker.allowContinuation()
        latestUsage = await usageTracker.snapshot()
        statusText = "Continuing..."
        notify()
    }

    public func stopAfterBudgetPause() async {
        pendingBudgetPause = nil
        await stop()
    }

    public func respondToPermission(requestID: String, allow: Bool) async {
        guard let current = pendingPermission, current.requestID == requestID,
              let backend = activeBackend else { return }
        pendingPermission = nil
        let decision: TranscriptItem.PermissionDecision = allow ? .allowedOnce : .denied
        if let idx = transcript.lastIndex(where: {
            if case .permissionRequest(let ev, _) = $0.kind, ev.requestID == requestID { return true }
            return false
        }) {
            transcript[idx].kind = .permissionRequest(current, decision: decision)
        }
        statusText = allow ? "Permission granted once." : "Permission denied."
        if allow {
            emitPresence(phase: .thinking, label: "Continuing", toolKind: "permission", generation: generation)
        } else {
            emitPresence(phase: .failed, label: "Permission denied", toolKind: "permission", generation: generation)
        }
        notify()
        try? await backend.respondToPermission(requestID: requestID, allow: allow)
    }

    /// Restores the single persistent personal-bot transcript when idle without starting a new agent turn.
    public func restoreTranscript(_ items: [TranscriptItem]) {
        guard state == .idle else { return }
        transcript = items
        statusText = "Ready"
        notify()
    }

    /// Appends a zero-latency local/memory command exchange directly to the live session transcript
    /// so subsequent follow-up turns and relaunches preserve it.
    public func appendSyntheticTurn(turnID: UUID = UUID(), prompt: String, response: String, isError: Bool = false) {
        transcript.append(TranscriptItem(turnID: turnID, kind: .user(prompt)))
        transcript.append(TranscriptItem(turnID: turnID, kind: .assistant(text: response, thinking: "", isIncomplete: isError, receipt: nil)))
        statusText = isError ? response : "Completed."
        notify()
    }

    public func stop(clearTranscript: Bool = false) async {
        await fenceAndReset(clearTranscript: clearTranscript, reason: clearTranscript ? "New session" : "Stopped")
    }

    private func fenceAndReset(clearTranscript: Bool, reason: String) async {
        let wasRunningTurnID = activeTurnID
        let wasAssistantID = activeAssistantItemID
        generation &+= 1
        state = .stopping(generation: generation)
        pendingPermission = nil
        needsUserInput = false
        activeTurnID = nil
        activeAssistantItemID = nil
        sessionStarted = false

        if let wasAssistantID, wasRunningTurnID != nil,
           let idx = transcript.firstIndex(where: { $0.id == wasAssistantID }),
           case .assistant(let text, let thinking, _, _) = transcript[idx].kind {
            transcript[idx].kind = .assistant(
                text: text,
                thinking: thinking,
                isIncomplete: true,
                receipt: "Stopped before completion."
            )
        }

        if let wasRunningTurnID, !terminalSeenForTurn.contains(wasRunningTurnID) {
            terminalSeenForTurn.insert(wasRunningTurnID)
            lastTerminal = TerminalEvent(turnID: wasRunningTurnID, outcome: .cancelled)
            emitPresence(phase: .failed, label: "Stopped", toolKind: "turn", generation: generation)
        }

        statusText = "Stopping..."
        notify()

        for hook in cancelHooks.values {
            await hook()
        }
        if let backend = activeBackend {
            await backend.cancel()
        }
        if clearTranscript {
            await usageTracker.resetSession()
            latestUsage = await usageTracker.snapshot()
        }
        pendingBudgetPause = nil

        if clearTranscript {
            transcript = []
            terminalSeenForTurn = []
            lastTerminal = nil
            sessionID = UUID()
            if let existing = activeSessionConfig {
                activeSessionConfig = AgentSessionConfig(
                    sessionID: sessionID,
                    generation: generation,
                    executablePath: existing.executablePath,
                    profile: existing.profile,
                    secret: existing.secret,
                    workspaceURL: existing.workspaceURL,
                    mcpServer: existing.mcpServer
                )
            }
        }

        state = .idle
        statusText = reason
        notify()
    }

    private func startEventPump(for backend: any AgentBackend, generation pumpGeneration: UInt64) {
        let backendID = ObjectIdentifier(backend as AnyObject)
        if activeEventTask != nil, activePumpBackendID == backendID {
            return
        }
        activeEventTask?.cancel()
        let pumpID = UUID()
        activePumpID = pumpID
        activePumpBackendID = backendID
        let stream = backend.events
        activeEventTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled else { break }
                await self?.handlePumpEvent(event, pumpID: pumpID)
            }
        }
    }

    private func handlePumpEvent(_ event: AgentEvent, pumpID: UUID) {
        guard pumpID == activePumpID else { return }
        handleEvent(event, generation: generation)
    }

    /// Exposed internally/for deterministic tests to simulate out-of-order or stale callbacks.
    public func handleEvent(_ event: AgentEvent, generation eventGeneration: UInt64) {
        guard eventGeneration == generation else { return }
        guard let turnID = activeTurnID else { return }

        switch event {
        case .textDelta(let delta):
            updateActiveAssistant { text, thinking, incomplete, receipt in
                (text + delta, thinking, incomplete, receipt)
            }
            statusText = "Streaming response..."
            notifyDeltaThrottled()

        case .thinkingDelta(let delta):
            updateActiveAssistant { text, thinking, incomplete, receipt in
                (text, thinking + delta, incomplete, receipt)
            }
            statusText = "Thinking..."
            notifyDeltaThrottled()

        case .toolCall(let call):
            transcript.append(TranscriptItem(turnID: turnID, kind: .toolCall(call)))
            statusText = "Running tool: \(call.name)"
            notify()

        case .toolResult(let result):
            transcript.append(TranscriptItem(turnID: turnID, kind: .toolResult(result)))
            notify()

        case .permissionRequest(let request):
            pendingPermission = request
            transcript.append(TranscriptItem(turnID: turnID, kind: .permissionRequest(request, decision: nil)))
            statusText = "Waiting for permission: \(request.toolName)"
            let label = PresenceLabelSanitiser.label(actionVerb: "Approve", title: request.toolName)
            emitPresence(phase: .awaitingApproval, label: label, toolKind: request.toolName, generation: eventGeneration)
            notify()

        case .usage(let usageEvent):
            let modelName = activeSessionConfig?.profile.model
            Task { [weak self] in
                await self?.recordUsageAsync(usageEvent, model: modelName, generation: eventGeneration)
            }

        case .contextUsage(let ctx):
            latestContextUsage = ctx
            notify()

        case .handoffRequested(let req):
            pendingHandoff = req
            statusText = req.appName.map { "Waiting for you in \($0)" } ?? "Waiting for you..."
            emitPresence(phase: .awaitingApproval, label: "Waiting for you", toolKind: "handoff", generation: eventGeneration)
            notify()

        case .diagnostic(let message):
            transcript.append(TranscriptItem(turnID: turnID, kind: .diagnostic(message)))
            notify()

        case .terminal(let terminal):
            guard terminal.turnID == turnID else { return }
            guard !terminalSeenForTurn.contains(turnID) else { return }
            terminalSeenForTurn.insert(turnID)
            lastTerminal = terminal
            pendingPermission = nil
            pendingHandoff = nil

            switch terminal.outcome {
            case .success(let finalText):
                if let finalText, !finalText.isEmpty {
                    updateActiveAssistant { currentText, thinking, _, _ in
                        let resolved = currentText.isEmpty ? finalText : (finalText.count >= currentText.count ? finalText : currentText)
                        return (resolved, thinking, false, nil)
                    }
                }
                if terminal.needsInput {
                    needsUserInput = true
                    statusText = "Needs your reply"
                    emitPresence(phase: .awaitingApproval, label: "Waiting for your reply", toolKind: "ask", generation: eventGeneration)
                } else {
                    needsUserInput = false
                    statusText = "Completed."
                    emitPresence(phase: .done, label: "Done", toolKind: "turn", generation: eventGeneration)
                }
            case .failure(_, let message):
                needsUserInput = false
                updateActiveAssistant { text, thinking, _, _ in
                    (text, thinking, true, "Incomplete: \(message)")
                }
                statusText = message
                emitPresence(phase: .failed, label: "Failed", toolKind: "turn", generation: eventGeneration)
            case .cancelled:
                needsUserInput = false
                updateActiveAssistant { text, thinking, _, _ in
                    (text, thinking, true, "Stopped before completion.")
                }
                statusText = "Stopped."
                emitPresence(phase: .failed, label: "Stopped", toolKind: "turn", generation: eventGeneration)
            case .uncertain(let message):
                needsUserInput = false
                updateActiveAssistant { text, thinking, _, _ in
                    (text, thinking, true, "Uncertain: \(message)")
                }
                statusText = message
                emitPresence(phase: .failed, label: "Uncertain", toolKind: "turn", generation: eventGeneration)
            }

            activeTurnID = nil
            activeAssistantItemID = nil
            state = .idle
            notify()
        }
    }

    private func recordUsageAsync(_ event: UsageEvent, model: String?, generation eventGeneration: UInt64) async {
        guard eventGeneration == generation else { return }
        let pause = await usageTracker.recordUsage(event, model: model)
        latestUsage = await usageTracker.snapshot()
        if let pause, pendingBudgetPause == nil {
            pendingBudgetPause = pause
            statusText = "Paused at usage limit."
            if let turnID = activeTurnID {
                transcript.append(TranscriptItem(turnID: turnID, kind: .diagnostic(pause.reason)))
            }
        }
        notify()
    }

    private func updateActiveAssistant(
        _ transform: (String, String, Bool, String?) -> (String, String, Bool, String?)
    ) {
        guard let assistantID = activeAssistantItemID,
              let idx = transcript.firstIndex(where: { $0.id == assistantID }),
              case .assistant(let text, let thinking, let incomplete, let receipt) = transcript[idx].kind
        else { return }
        let updated = transform(text, thinking, incomplete, receipt)
        transcript[idx].kind = .assistant(
            text: updated.0,
            thinking: updated.1,
            isIncomplete: updated.2,
            receipt: updated.3
        )
    }
}
