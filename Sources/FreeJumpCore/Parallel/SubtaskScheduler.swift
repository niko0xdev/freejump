import Foundation

public struct SubtaskTimeline: Equatable, Sendable {
    public let subtaskID: String
    public let title: String
    public let resourceClass: ToolResourceClass
    public let startedAt: Date
    public let endedAt: Date
    public let leaseWaitMs: Double
    public let durationMs: Double
    public let status: WorkerResultStatus
    public let retriesUsed: Int
    public let tokensUsed: Int?

    public init(
        subtaskID: String,
        title: String,
        resourceClass: ToolResourceClass,
        startedAt: Date,
        endedAt: Date,
        leaseWaitMs: Double,
        durationMs: Double,
        status: WorkerResultStatus,
        retriesUsed: Int,
        tokensUsed: Int?
    ) {
        self.subtaskID = subtaskID
        self.title = title
        self.resourceClass = resourceClass
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.leaseWaitMs = leaseWaitMs
        self.durationMs = durationMs
        self.status = status
        self.retriesUsed = retriesUsed
        self.tokensUsed = tokensUsed
    }
}

public struct ScheduleExecutionReport: Equatable, Sendable {
    public let planID: String
    public let results: [WorkerResult]
    public let timelines: [SubtaskTimeline]
    public let totalWallMs: Double
    public let abortedEarly: Bool

    public init(
        planID: String,
        results: [WorkerResult],
        timelines: [SubtaskTimeline],
        totalWallMs: Double,
        abortedEarly: Bool
    ) {
        self.planID = planID
        self.results = results
        self.timelines = timelines
        self.totalWallMs = totalWallMs
        self.abortedEarly = abortedEarly
    }
}

public enum SubtaskRunnerError: Error, Sendable {
    case transient(String)
    case fatal(String)
    case budgetExceeded(String)
}

/// Deterministic DAG scheduler running approved `SubtaskPlan`s in topological order,
/// honouring `ResourceBroker` caps, foreground/window leases, timeouts, transient retries,
/// partial-failure vs abort-all policies, and parent Stop fencing.
public actor SubtaskScheduler {
    public typealias SubtaskExecutor = @Sendable (_ spec: SubtaskSpec, _ workerID: String, _ generation: UInt64) async throws -> WorkerResult

    private let broker: ResourceBroker
    private let maxTransientRetries: Int
    private let clock = ContinuousClock()
    private var cancelled = false
    private var cancelledWorkers: Set<String> = []
    private var activeTasks: [String: Task<(WorkerResult, SubtaskTimeline), Never>] = [:]

    public init(broker: ResourceBroker, maxTransientRetries: Int = 1) {
        self.broker = broker
        self.maxTransientRetries = max(0, min(maxTransientRetries, 2))
    }

    public func cancel() async {
        cancelled = true
        let running = activeTasks
        for task in running.values { task.cancel() }
        for id in running.keys {
            await broker.cancelPendingAcquisitions(forWorker: "worker_\(id)")
        }
    }

    public func cancelWorker(_ workerID: String) async {
        cancelledWorkers.insert(workerID)
        guard workerID.hasPrefix("worker_") else { return }
        activeTasks[String(workerID.dropFirst("worker_".count))]?.cancel()
        await broker.cancelPendingAcquisitions(forWorker: workerID)
    }

    public func run(
        plan: SubtaskPlan,
        generation: UInt64,
        maxWorkersOverride: Int? = nil,
        executor: @escaping SubtaskExecutor
    ) async -> ScheduleExecutionReport {
        let overallStart = clock.now
        let ordered: [SubtaskSpec]
        do {
            ordered = try SubtaskPlanValidator.topologicalOrder(subtasks: plan.subtasks)
        } catch {
            return ScheduleExecutionReport(
                planID: plan.planID,
                results: [],
                timelines: [],
                totalWallMs: 0,
                abortedEarly: true
            )
        }

        let effectiveMaxParallel = min(
            maxWorkersOverride ?? plan.maxParallelWorkers ?? 3,
            4
        )

        var pending = ordered
        var completedIDs: Set<String> = []
        var failedIDs: Set<String> = []
        var resultsByID: [String: WorkerResult] = [:]
        var timelinesByID: [String: SubtaskTimeline] = [:]
        var abortedEarly = false

        var completionCont: AsyncStream<(String, WorkerResult, SubtaskTimeline)>.Continuation!
        let completionStream = AsyncStream<(String, WorkerResult, SubtaskTimeline)> { cont in
            completionCont = cont
        }
        var completionIterator = completionStream.makeAsyncIterator()

        func ms(from a: ContinuousClock.Instant, to b: ContinuousClock.Instant) -> Double {
            let d = a.duration(to: b)
            return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }

        while !pending.isEmpty || !activeTasks.isEmpty {
            if Task.isCancelled || cancelled || abortedEarly {
                await cancel()
                for (id, task) in activeTasks {
                    let (res, tl) = await task.value
                    resultsByID[id] = res
                    timelinesByID[id] = tl
                }
                activeTasks.removeAll()
                for spec in pending {
                    let now = Date()
                    resultsByID[spec.id] = WorkerResult(
                        workerID: "worker_\(spec.id)",
                        subtaskID: spec.id,
                        title: spec.title,
                        status: .cancelled,
                        assignedApps: spec.assignedApps,
                        summary: "",
                        errorMessage: abortedEarly ? "Aborted due to earlier failure." : "Cancelled before start."
                    )
                    timelinesByID[spec.id] = SubtaskTimeline(
                        subtaskID: spec.id,
                        title: spec.title,
                        resourceClass: spec.resourceClass,
                        startedAt: now,
                        endedAt: now,
                        leaseWaitMs: 0,
                        durationMs: 0,
                        status: .cancelled,
                        retriesUsed: 0,
                        tokensUsed: nil
                    )
                }
                pending.removeAll()
                break
            }

            // Fail subtasks whose dependencies failed.
            var nextPending: [SubtaskSpec] = []
            for spec in pending {
                let workerCancelled = cancelledWorkers.contains("worker_\(spec.id)")
                if workerCancelled || spec.dependencies.contains(where: { failedIDs.contains($0) }) {
                    failedIDs.insert(spec.id)
                    let now = Date()
                    resultsByID[spec.id] = WorkerResult(
                        workerID: "worker_\(spec.id)",
                        subtaskID: spec.id,
                        title: spec.title,
                        status: .cancelled,
                        assignedApps: spec.assignedApps,
                        summary: "",
                        errorMessage: workerCancelled ? "Cancelled before start." : "Skipped because a dependency failed."
                    )
                    timelinesByID[spec.id] = SubtaskTimeline(
                        subtaskID: spec.id,
                        title: spec.title,
                        resourceClass: spec.resourceClass,
                        startedAt: now,
                        endedAt: now,
                        leaseWaitMs: 0,
                        durationMs: 0,
                        status: .cancelled,
                        retriesUsed: 0,
                        tokensUsed: nil
                    )
                    if plan.failurePolicy == .abortAll {
                        abortedEarly = true
                    }
                } else {
                    nextPending.append(spec)
                }
            }
            pending = nextPending
            if abortedEarly { continue }

            // Launch ready subtasks deterministically up to effectiveMaxParallel.
            var remainingPending: [SubtaskSpec] = []
            for spec in pending {
                let depsMet = spec.dependencies.allSatisfy { completedIDs.contains($0) }
                if depsMet && activeTasks.count < effectiveMaxParallel && !cancelled && !Task.isCancelled {
                    let workerID = "worker_\(spec.id)"
                    let brokerRef = self.broker
                    let maxRetries = self.maxTransientRetries
                    let cont = completionCont!
                    let subtaskID = spec.id
                    let task = Task<(WorkerResult, SubtaskTimeline), Never> {
                        let outcome = await Self.runSingleSubtask(
                            spec: spec,
                            workerID: workerID,
                            generation: generation,
                            broker: brokerRef,
                            maxRetries: maxRetries,
                            executor: executor
                        )
                        cont.yield((subtaskID, outcome.0, outcome.1))
                        return outcome
                    }
                    activeTasks[spec.id] = task
                } else {
                    remainingPending.append(spec)
                }
            }
            pending = remainingPending

            if activeTasks.isEmpty {
                break
            }

            // Immediately wake on the first finishing subtask (no batch blocking).
            guard let done = await completionIterator.next() else {
                continue
            }
            activeTasks.removeValue(forKey: done.0)
            resultsByID[done.0] = done.1
            timelinesByID[done.0] = done.2
            if done.1.status == .completed {
                completedIDs.insert(done.0)
            } else {
                failedIDs.insert(done.0)
                if plan.failurePolicy == .abortAll {
                    abortedEarly = true
                }
            }
        }
        completionCont.finish()

        let orderedResults = ordered.compactMap { resultsByID[$0.id] }
        let orderedTimelines = ordered.compactMap { timelinesByID[$0.id] }
        return ScheduleExecutionReport(
            planID: plan.planID,
            results: orderedResults,
            timelines: orderedTimelines,
            totalWallMs: ms(from: overallStart, to: clock.now),
            abortedEarly: abortedEarly
        )
    }

    private static func runSingleSubtask(
        spec: SubtaskSpec,
        workerID: String,
        generation: UInt64,
        broker: ResourceBroker,
        maxRetries: Int,
        executor: @escaping SubtaskExecutor
    ) async -> (WorkerResult, SubtaskTimeline) {
        let clock = ContinuousClock()
        let wallStart = clock.now
        let startDate = Date()
        var leaseWaitMs: Double = 0
        var retriesUsed = 0

        func elapsedMs(from a: ContinuousClock.Instant, to b: ContinuousClock.Instant) -> Double {
            let d = a.duration(to: b)
            return Double(d.components.seconds) * 1000.0 + Double(d.components.attoseconds) / 1e15
        }

        // Acquire worker slot + appropriate resource lease (foreground before window — deadlock-free).
        let leaseStart = clock.now
        do {
            try await broker.acquireWorkerSlot(workerID: workerID)
            let windowKey = spec.assignedApps.first?.lowercased()
            switch spec.resourceClass {
            case .compute:
                break
            case .backgroundRead:
                if let windowKey {
                    try await broker.acquireWindowRead(windowKey: windowKey, workerID: workerID)
                }
            case .backgroundWrite:
                if let windowKey {
                    try await broker.acquireWindowWrite(windowKey: windowKey, workerID: workerID)
                }
            case .foreground:
                if let windowKey {
                    try await broker.acquireForegroundAndWindow(windowKey: windowKey, workerID: workerID, exclusiveWrite: true)
                } else {
                    try await broker.acquireForeground(workerID: workerID)
                }
            }
        } catch let err as ResourceBrokerError {
            leaseWaitMs = elapsedMs(from: leaseStart, to: clock.now)
            let status: WorkerResultStatus = (err == .cancelled) ? .cancelled : .failed
            let endDate = Date()
            let res = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: status, assignedApps: spec.assignedApps, summary: "", errorMessage: err.rawValue, durationMs: elapsedMs(from: wallStart, to: clock.now))
            let tl = SubtaskTimeline(subtaskID: spec.id, title: spec.title, resourceClass: spec.resourceClass, startedAt: startDate, endedAt: endDate, leaseWaitMs: leaseWaitMs, durationMs: res.durationMs, status: status, retriesUsed: 0, tokensUsed: nil)
            await broker.releaseAll(forWorker: workerID)
            return (res, tl)
        } catch {
            leaseWaitMs = elapsedMs(from: leaseStart, to: clock.now)
            let endDate = Date()
            let res = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .failed, assignedApps: spec.assignedApps, summary: "", errorMessage: error.localizedDescription, durationMs: elapsedMs(from: wallStart, to: clock.now))
            let tl = SubtaskTimeline(subtaskID: spec.id, title: spec.title, resourceClass: spec.resourceClass, startedAt: startDate, endedAt: endDate, leaseWaitMs: leaseWaitMs, durationMs: res.durationMs, status: .failed, retriesUsed: 0, tokensUsed: nil)
            await broker.releaseAll(forWorker: workerID)
            return (res, tl)
        }
        leaseWaitMs = elapsedMs(from: leaseStart, to: clock.now)

        let allowRetry = spec.isReadOnly
        var finalResult: WorkerResult? = nil

        while finalResult == nil {
            if Task.isCancelled {
                finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .cancelled, assignedApps: spec.assignedApps, summary: "", errorMessage: "Cancelled.", durationMs: elapsedMs(from: wallStart, to: clock.now))
                break
            }
            do {
                let outcome = try await withTimeout(seconds: spec.timeoutSeconds) {
                    try Task.checkCancellation()
                    return try await executor(spec, workerID, generation)
                }
                try Task.checkCancellation()
                if let maxTok = spec.maxTokens, let used = outcome.tokensUsed, used > maxTok {
                    finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .failed, assignedApps: spec.assignedApps, summary: outcome.summary, errorMessage: "token_budget_exceeded", durationMs: elapsedMs(from: wallStart, to: clock.now), tokensUsed: used)
                } else {
                    finalResult = WorkerResultSanitiser.sanitize(WorkerResult(
                        workerID: workerID,
                        subtaskID: spec.id,
                        title: spec.title,
                        status: outcome.status,
                        assignedApps: spec.assignedApps,
                        summary: outcome.summary,
                        evidence: outcome.evidence,
                        errorMessage: outcome.errorMessage,
                        durationMs: elapsedMs(from: wallStart, to: clock.now),
                        tokensUsed: outcome.tokensUsed
                    ))
                }
            } catch is SubtaskTimeoutError {
                finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .timedOut, assignedApps: spec.assignedApps, summary: "", errorMessage: "Timed out after \(Int(spec.timeoutSeconds))s.", durationMs: elapsedMs(from: wallStart, to: clock.now))
            } catch SubtaskRunnerError.transient(let reason) where allowRetry && retriesUsed < maxRetries {
                retriesUsed += 1
                try? await Task.sleep(for: .milliseconds(150 * retriesUsed))
                _ = reason
            } catch SubtaskRunnerError.transient(let reason) {
                finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .failed, assignedApps: spec.assignedApps, summary: "", errorMessage: reason, durationMs: elapsedMs(from: wallStart, to: clock.now))
            } catch SubtaskRunnerError.budgetExceeded(let reason) {
                finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .failed, assignedApps: spec.assignedApps, summary: "", errorMessage: reason, durationMs: elapsedMs(from: wallStart, to: clock.now))
            } catch is CancellationError {
                finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .cancelled, assignedApps: spec.assignedApps, summary: "", errorMessage: "Cancelled.", durationMs: elapsedMs(from: wallStart, to: clock.now))
            } catch {
                finalResult = WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .failed, assignedApps: spec.assignedApps, summary: "", errorMessage: error.localizedDescription, durationMs: elapsedMs(from: wallStart, to: clock.now))
            }
        }

        await broker.releaseAll(forWorker: workerID)
        let resolved = finalResult!
        let endDate = Date()
        let tl = SubtaskTimeline(
            subtaskID: spec.id,
            title: spec.title,
            resourceClass: spec.resourceClass,
            startedAt: startDate,
            endedAt: endDate,
            leaseWaitMs: leaseWaitMs,
            durationMs: resolved.durationMs,
            status: resolved.status,
            retriesUsed: retriesUsed,
            tokensUsed: resolved.tokensUsed
        )
        return (resolved, tl)
    }

    private struct SubtaskTimeoutError: Error {}

    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.05, seconds) * 1_000_000_000))
                throw SubtaskTimeoutError()
            }
            guard let first = try await group.next() else {
                throw SubtaskTimeoutError()
            }
            group.cancelAll()
            return first
        }
    }
}
