import Foundation

public struct MacApprovalRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let generation: UInt64
    public let call: ValidatedMacToolCall
    public let appName: String
    public let windowTitle: String
    public let elementRole: String?
    public let elementLabel: String?
    public let operationLabel: String
    public let exactText: String?
    public let expiry: Date
    public let workerID: String?
    public let workerName: String?
    public let isReadOnly: Bool
    public let queuedCount: Int
    public let irreversibleCategory: IrreversibleActionCategory?
    public let countdownSeconds: TimeInterval

    public init(
        id: UUID = UUID(),
        generation: UInt64,
        call: ValidatedMacToolCall,
        appName: String,
        windowTitle: String,
        elementRole: String? = nil,
        elementLabel: String? = nil,
        operationLabel: String,
        exactText: String? = nil,
        expiry: Date,
        workerID: String? = nil,
        workerName: String? = nil,
        isReadOnly: Bool = false,
        queuedCount: Int = 0,
        irreversibleCategory: IrreversibleActionCategory? = nil,
        countdownSeconds: TimeInterval = 0
    ) {
        self.id = id
        self.generation = generation
        self.call = call
        self.appName = appName
        self.windowTitle = windowTitle
        self.elementRole = elementRole
        self.elementLabel = elementLabel
        self.operationLabel = operationLabel
        self.exactText = exactText
        self.expiry = expiry
        self.workerID = workerID
        self.workerName = workerName
        self.isReadOnly = isReadOnly
        self.queuedCount = queuedCount
        self.irreversibleCategory = irreversibleCategory
        self.countdownSeconds = max(0, countdownSeconds)
    }
}

public enum MacApprovalDecision: Equatable, Sendable {
    case approved
    case denied(reason: String)
    case timedOut
    case invalidated
}

/// Manages native, one-use, short-lived confirmations for Mac tool calls in a FIFO queue.
/// - Per-request expiry starts ONLY when the request is shown (never while queued unseen).
/// - Default is always Deny. Model output can never call `decide(..., approve: true)`.
/// - Optional batch approval is strictly limited to read-only requests of the same worker
///   and is impossible for mutating, write, or foreground actions.
public actor ApprovalGate {
    public typealias RequestObserver = @Sendable (MacApprovalRequest?) -> Void

    private struct PendingEntry {
        let id: UUID
        let generation: UInt64
        let call: ValidatedMacToolCall
        let appName: String
        let windowTitle: String
        let elementRole: String?
        let elementLabel: String?
        let operationLabel: String
        let exactText: String?
        let workerID: String?
        let workerName: String?
        let isReadOnly: Bool
        let irreversibleCategory: IrreversibleActionCategory?
        let countdownSeconds: TimeInterval
        let continuation: CheckedContinuation<MacApprovalDecision, Never>
        var shownExpiry: Date? = nil
        var timeoutTask: Task<Void, Never>? = nil
        var consumed: Bool = false
    }

    private let timeoutSeconds: TimeInterval
    private var active: PendingEntry?
    private var queue: [PendingEntry] = []
    private var observers: [UUID: RequestObserver] = [:]

    public init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = max(0.05, min(timeoutSeconds, 120))
    }

    public func addObserver(_ observer: @escaping RequestObserver) -> UUID {
        let id = UUID()
        observers[id] = observer
        observer(currentRequest())
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    public func currentRequest() -> MacApprovalRequest? {
        guard let active else { return nil }
        return makePublicRequest(from: active, queuedCount: queue.count)
    }

    public func queuedRequestCount() -> Int {
        queue.count
    }

    private func makePublicRequest(from entry: PendingEntry, queuedCount: Int) -> MacApprovalRequest {
        MacApprovalRequest(
            id: entry.id,
            generation: entry.generation,
            call: entry.call,
            appName: entry.appName,
            windowTitle: entry.windowTitle,
            elementRole: entry.elementRole,
            elementLabel: entry.elementLabel,
            operationLabel: entry.operationLabel,
            exactText: entry.exactText,
            expiry: entry.shownExpiry ?? Date().addingTimeInterval(timeoutSeconds),
            workerID: entry.workerID,
            workerName: entry.workerName,
            isReadOnly: entry.isReadOnly,
            queuedCount: queuedCount,
            irreversibleCategory: entry.irreversibleCategory,
            countdownSeconds: entry.countdownSeconds
        )
    }

    private func notify() {
        let req = currentRequest()
        for observer in observers.values {
            observer(req)
        }
    }

    private func activateNextIfNeeded() {
        guard active == nil, !queue.isEmpty else { return }
        var next = queue.removeFirst()
        let expiry = Date().addingTimeInterval(timeoutSeconds)
        next.shownExpiry = expiry
        let reqID = next.id
        let timeout = timeoutSeconds
        next.timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.resolveTimeout(id: reqID)
        }
        active = next
    }

    /// Blocks until the native user explicitly confirms, denies, times out, or Stop/worker-cancel invalidates.
    public func requestApproval(
        generation: UInt64,
        call: ValidatedMacToolCall,
        appName: String,
        windowTitle: String,
        elementRole: String? = nil,
        elementLabel: String? = nil,
        operationLabel: String,
        exactText: String? = nil,
        workerID: String? = nil,
        workerName: String? = nil,
        isReadOnly: Bool = false,
        irreversibleCategory: IrreversibleActionCategory? = nil,
        countdownSeconds: TimeInterval = 0
    ) async -> MacApprovalDecision {
        guard !Task.isCancelled else { return .invalidated }
        // Legacy single-agent callers (no workerID) replace an existing unowned active prompt
        // to preserve original single-session behaviour; worker-attributed calls queue FIFO.
        if workerID == nil, let existing = active, existing.workerID == nil {
            var old = existing
            old.consumed = true
            old.timeoutTask?.cancel()
            active = nil
            old.continuation.resume(returning: .invalidated)
        }

        let effectiveReadOnly = isReadOnly && !call.name.isMutating && call.name.resourceClass != .foreground
        let requestID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let entry = PendingEntry(
                    id: requestID,
                    generation: generation,
                    call: call,
                    appName: appName,
                    windowTitle: windowTitle,
                    elementRole: elementRole,
                    elementLabel: elementLabel,
                    operationLabel: operationLabel,
                    exactText: exactText,
                    workerID: workerID,
                    workerName: workerName,
                    isReadOnly: effectiveReadOnly,
                    irreversibleCategory: irreversibleCategory,
                    countdownSeconds: max(0, countdownSeconds),
                    continuation: continuation
                )
                queue.append(entry)
                activateNextIfNeeded()
                notify()
            }
        } onCancel: {
            Task { await self.invalidateRequest(requestID) }
        }
    }

    private func invalidateRequest(_ requestID: UUID) {
        if let entry = active, entry.id == requestID {
            entry.timeoutTask?.cancel()
            active = nil
            entry.continuation.resume(returning: .invalidated)
            activateNextIfNeeded()
        } else if let index = queue.firstIndex(where: { $0.id == requestID }) {
            queue.remove(at: index).continuation.resume(returning: .invalidated)
        } else {
            return
        }
        notify()
    }

    /// Call only from the explicit native confirmation/deny UI button.
    /// Returns true if the decision matched and consumed the active one-use ticket.
    @discardableResult
    public func decide(
        requestID: UUID,
        expectedGeneration: UInt64,
        expectedCall: ValidatedMacToolCall,
        approve: Bool
    ) -> Bool {
        guard var entry = active,
              !entry.consumed,
              entry.id == requestID else {
            return false
        }
        entry.consumed = true
        entry.timeoutTask?.cancel()
        active = nil
        activateNextIfNeeded()
        notify()

        let expiry = entry.shownExpiry ?? Date.distantPast
        guard Date() < expiry else {
            entry.continuation.resume(returning: .timedOut)
            return false
        }
        guard entry.generation == expectedGeneration,
              entry.call == expectedCall else {
            entry.continuation.resume(returning: .denied(reason: "Approval did not match the pending call or session generation."))
            return false
        }
        entry.continuation.resume(returning: approve ? .approved : .denied(reason: "User denied the Mac action."))
        return true
    }

    /// Approves all currently active/queued READ-ONLY requests for the given worker.
    /// Impossible for mutating, write, or foreground actions.
    @discardableResult
    public func approveReadOnlyBatch(forWorker workerID: String) -> Int {
        var approvedCount = 0

        if var current = active,
           !current.consumed,
           current.workerID == workerID,
           current.isReadOnly,
           !current.call.name.isMutating,
           current.call.name.resourceClass != .foreground {
            let validTime = current.shownExpiry.map { Date() < $0 } ?? false
            current.consumed = true
            current.timeoutTask?.cancel()
            active = nil
            current.continuation.resume(returning: validTime ? .approved : .timedOut)
            if validTime { approvedCount += 1 }
        }

        var remaining: [PendingEntry] = []
        for var entry in queue {
            if !entry.consumed,
               entry.workerID == workerID,
               entry.isReadOnly,
               !entry.call.name.isMutating,
               entry.call.name.resourceClass != .foreground {
                entry.consumed = true
                entry.timeoutTask?.cancel()
                entry.continuation.resume(returning: .approved)
                approvedCount += 1
            } else {
                remaining.append(entry)
            }
        }
        queue = remaining
        activateNextIfNeeded()
        notify()
        return approvedCount
    }

    /// Removes and invalidates every pending/queued request belonging to a cancelled worker.
    public func invalidateWorker(_ workerID: String) {
        if var current = active, current.workerID == workerID {
            current.consumed = true
            current.timeoutTask?.cancel()
            active = nil
            current.continuation.resume(returning: .invalidated)
        }
        var kept: [PendingEntry] = []
        for var entry in queue {
            if entry.workerID == workerID {
                entry.consumed = true
                entry.timeoutTask?.cancel()
                entry.continuation.resume(returning: .invalidated)
            } else {
                kept.append(entry)
            }
        }
        queue = kept
        activateNextIfNeeded()
        notify()
    }

    public func invalidateAll() {
        let currentActive = active
        let currentQueue = queue
        active = nil
        queue = []
        notify()

        if var entry = currentActive, !entry.consumed {
            entry.consumed = true
            entry.timeoutTask?.cancel()
            entry.continuation.resume(returning: .invalidated)
        }
        for var entry in currentQueue where !entry.consumed {
            entry.consumed = true
            entry.timeoutTask?.cancel()
            entry.continuation.resume(returning: .invalidated)
        }
    }

    private func resolveTimeout(id: UUID) {
        guard var entry = active, !entry.consumed, entry.id == id else { return }
        entry.consumed = true
        active = nil
        activateNextIfNeeded()
        notify()
        entry.continuation.resume(returning: .timedOut)
    }
}
