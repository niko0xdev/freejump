import Foundation

public struct OrchestratorSnapshot: Equatable, Sendable {
    public let parentGeneration: UInt64
    public let workers: [WorkerSnapshot]
    public let pendingPlan: SubtaskPlan?
    public let activeWorkerCount: Int

    public init(
        parentGeneration: UInt64,
        workers: [WorkerSnapshot],
        pendingPlan: SubtaskPlan?,
        activeWorkerCount: Int
    ) {
        self.parentGeneration = parentGeneration
        self.workers = workers
        self.pendingPlan = pendingPlan
        self.activeWorkerCount = activeWorkerCount
    }
}

/// Parent coordinator owning the single-agent `TurnCoordinator` (zero-child path)
/// plus optional parallel `WorkerSession`s, shared `ResourceBroker`, `ApprovalGate`,
/// and orchestrator-level `AppDiscoveryHook` (so N workers never duplicate nudges).
public actor Orchestrator {
    public typealias SnapshotListener = @Sendable (OrchestratorSnapshot) -> Void

    public let primaryCoordinator: TurnCoordinator
    public let broker: ResourceBroker
    public let approvalGate: ApprovalGate
    public let discoveryHook: AppDiscoveryHook?

    public private(set) var parentGeneration: UInt64 = 1
    public private(set) var pendingPlan: SubtaskPlan? = nil

    private var workersByID: [String: WorkerSession] = [:]
    private var workerOrder: [String] = []
    private var activeScheduler: SubtaskScheduler? = nil
    private var listeners: [UUID: SnapshotListener] = [:]
    private var nudgedAppKeysInSession: Set<String> = []

    public init(
        primaryCoordinator: TurnCoordinator = TurnCoordinator(),
        broker: ResourceBroker = ResourceBroker(),
        approvalGate: ApprovalGate = ApprovalGate(timeoutSeconds: 30),
        discoveryHook: AppDiscoveryHook? = nil
    ) {
        self.primaryCoordinator = primaryCoordinator
        self.broker = broker
        self.approvalGate = approvalGate
        self.discoveryHook = discoveryHook
    }

    public func addListener(_ listener: @escaping SnapshotListener) async -> UUID {
        let id = UUID()
        listeners[id] = listener
        listener(await snapshot())
        return id
    }

    public func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    public func snapshot() async -> OrchestratorSnapshot {
        var list: [WorkerSnapshot] = []
        var activeCount = 0
        for id in workerOrder {
            guard let session = workersByID[id] else { continue }
            let snap = await session.snapshot()
            list.append(snap)
            if !snap.state.isTerminal { activeCount += 1 }
        }
        return OrchestratorSnapshot(
            parentGeneration: parentGeneration,
            workers: list,
            pendingPlan: pendingPlan,
            activeWorkerCount: activeCount
        )
    }

    private func notify() async {
        let snap = await snapshot()
        for listener in listeners.values {
            listener(snap)
        }
    }

    public func proposePlan(_ plan: SubtaskPlan) async {
        pendingPlan = plan
        await notify()
    }

    public func rejectPlan() async {
        pendingPlan = nil
        await notify()
    }

    /// Orchestrator-level app discovery check ensuring at most one nudge per new app across all workers.
    public func noteAppSeen(appName: String, bundleIdentifier: String?) async -> DiscoveryNudge? {
        guard let discoveryHook else { return nil }
        let key = SharedMemoryStore.canonicalKeySync(appName: appName, bundleIdentifier: bundleIdentifier)
        guard !key.isEmpty, !nudgedAppKeysInSession.contains(key) else { return nil }
        nudgedAppKeysInSession.insert(key)
        let nudge = await discoveryHook.noteAppSeen(appName: appName, bundleIdentifier: bundleIdentifier)
        if nudge == nil {
            nudgedAppKeysInSession.remove(key)
        }
        return nudge
    }

    public func registerWorker(
        id: String,
        title: String,
        assignedApps: [String],
        colorIndex: Int,
        presenceSink: (any AgentPresenceSink)? = nil
    ) async -> WorkerSession {
        let session = WorkerSession(
            id: id,
            title: title,
            assignedApps: assignedApps,
            colorIndex: colorIndex,
            parentGeneration: parentGeneration,
            presenceSink: presenceSink
        )
        workersByID[id] = session
        if !workerOrder.contains(id) {
            workerOrder.append(id)
        }
        await notify()
        return session
    }

    public func updateWorkerStatus(workerID: String, status: String, expectedParentGeneration: UInt64) async {
        guard expectedParentGeneration == parentGeneration,
              let session = workersByID[workerID] else { return }
        await session.updateStatus(status, expectedParentGeneration: expectedParentGeneration)
        await notify()
    }

    public func recordWorkerToolCall(workerID: String, toolCall: ToolCallEvent, expectedParentGeneration: UInt64) async {
        guard expectedParentGeneration == parentGeneration,
              let session = workersByID[workerID] else { return }
        let label = toolCall.inputSummary.isEmpty ? toolCall.name : "\(toolCall.name): \(toolCall.inputSummary.prefix(60))"
        await session.appendTranscriptItem(
            TranscriptItem(turnID: UUID(), kind: .toolCall(toolCall)),
            status: label,
            expectedParentGeneration: expectedParentGeneration
        )
        await notify()
    }

    public func recordWorkerSummary(workerID: String, text: String, expectedParentGeneration: UInt64) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              expectedParentGeneration == parentGeneration,
              let session = workersByID[workerID] else { return }
        await session.appendTranscriptItem(
            TranscriptItem(turnID: UUID(), kind: .assistant(text: String(trimmed.prefix(1200)), thinking: "", isIncomplete: false, receipt: nil)),
            expectedParentGeneration: expectedParentGeneration
        )
        await notify()
    }

    public func runPlan(
        _ plan: SubtaskPlan,
        config: ParallelConfig = .default,
        presenceSink: (any AgentPresenceSink)? = nil,
        executor: @escaping SubtaskScheduler.SubtaskExecutor
    ) async -> ScheduleExecutionReport {
        pendingPlan = nil
        let runGen = parentGeneration
        await broker.reconfigure(config: config)
        workersByID.removeAll()
        workerOrder.removeAll()

        for (idx, spec) in plan.subtasks.enumerated() {
            let workerID = "worker_\(spec.id)"
            let session = WorkerSession(
                id: workerID,
                title: spec.title,
                assignedApps: spec.assignedApps,
                colorIndex: idx,
                parentGeneration: runGen,
                presenceSink: presenceSink
            )
            workersByID[workerID] = session
            workerOrder.append(workerID)
        }
        let scheduler = SubtaskScheduler(broker: broker)
        activeScheduler = scheduler
        await notify()
        let report = await scheduler.run(
            plan: plan,
            generation: runGen,
            maxWorkersOverride: config.maxWorkers
        ) { [weak self] spec, workerID, gen in
            guard let self else {
                throw SubtaskRunnerError.fatal("Orchestrator deallocated")
            }
            if await self.parentGeneration != gen {
                return WorkerResult(
                    workerID: workerID,
                    subtaskID: spec.id,
                    title: spec.title,
                    status: .cancelled,
                    assignedApps: spec.assignedApps,
                    summary: "",
                    errorMessage: "Parent generation changed."
                )
            }
            if let session = await self.worker(id: workerID) {
                await session.markRunning(status: "Running...")
                await self.notify()
            }
            let result = try await executor(spec, workerID, gen)
            if let session = await self.worker(id: workerID) {
                let termState: WorkerLifecycleState
                switch result.status {
                case .completed: termState = .completed
                case .failed: termState = .failed
                case .timedOut: termState = .timedOut
                case .cancelled: termState = .cancelled
                }
                await session.markTerminal(termState, status: result.errorMessage ?? result.status.rawValue.capitalized)
                await self.notify()
            }
            return result
        }
        if activeScheduler === scheduler {
            activeScheduler = nil
            for result in report.results {
                guard let session = workersByID[result.workerID] else { continue }
                let state: WorkerLifecycleState
                switch result.status {
                case .completed: state = .completed
                case .failed: state = .failed
                case .timedOut: state = .timedOut
                case .cancelled: state = .cancelled
                }
                await session.markTerminal(state, status: result.errorMessage ?? result.status.rawValue.capitalized)
            }
            await notify()
        }
        return report
    }

    private func worker(id: String) -> WorkerSession? {
        workersByID[id]
    }

    public func cancelWorker(_ workerID: String) async {
        await activeScheduler?.cancelWorker(workerID)
        await approvalGate.invalidateWorker(workerID)
        if let session = workersByID[workerID] {
            await session.cancel()
        }
        await notify()
    }

    /// Stops the parent turn and fences every child worker, lease, and queued approval.
    public func stopAll(clearTranscript: Bool = false) async {
        parentGeneration &+= 1
        pendingPlan = nil
        if let sched = activeScheduler {
            await sched.cancel()
            activeScheduler = nil
        }
        for session in workersByID.values {
            await session.cancel()
        }
        await approvalGate.invalidateAll()
        await broker.cancelAll()
        await primaryCoordinator.stop(clearTranscript: clearTranscript)
        if clearTranscript {
            workersByID.removeAll()
            workerOrder.removeAll()
            nudgedAppKeysInSession.removeAll()
            if let discoveryHook {
                await discoveryHook.resetSession()
            }
        }
        await notify()
    }
}
