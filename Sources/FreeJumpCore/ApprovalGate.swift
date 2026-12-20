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
        expiry: Date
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
    }
}

public enum MacApprovalDecision: Equatable, Sendable {
    case approved
    case denied(reason: String)
    case timedOut
    case invalidated
}

/// Manages native, one-use, short-lived confirmations for mutating Mac tool calls.
/// Default is always Deny. Model output can never call `decide(id:approve:true)`.
public actor ApprovalGate {
    public typealias RequestObserver = @Sendable (MacApprovalRequest?) -> Void

    private struct PendingEntry {
        let request: MacApprovalRequest
        let continuation: CheckedContinuation<MacApprovalDecision, Never>
        let timeoutTask: Task<Void, Never>
        var consumed: Bool = false
    }

    private let timeoutSeconds: TimeInterval
    private var pending: PendingEntry?
    private var observers: [UUID: RequestObserver] = [:]

    public init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = max(0.05, min(timeoutSeconds, 120))
    }

    public func addObserver(_ observer: @escaping RequestObserver) -> UUID {
        let id = UUID()
        observers[id] = observer
        observer(pending?.request)
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    public func currentRequest() -> MacApprovalRequest? {
        pending?.request
    }

    private func notify() {
        let req = pending?.request
        for observer in observers.values {
            observer(req)
        }
    }

    /// Blocks until the native user explicitly confirms, denies, times out, or Stop invalidates.
    public func requestApproval(
        generation: UInt64,
        call: ValidatedMacToolCall,
        appName: String,
        windowTitle: String,
        elementRole: String? = nil,
        elementLabel: String? = nil,
        operationLabel: String,
        exactText: String? = nil
    ) async -> MacApprovalDecision {
        // Invalidate any previous pending prompt so only one approval card is active.
        if pending != nil {
            invalidateAll()
        }

        let requestID = UUID()
        let request = MacApprovalRequest(
            id: requestID,
            generation: generation,
            call: call,
            appName: appName,
            windowTitle: windowTitle,
            elementRole: elementRole,
            elementLabel: elementLabel,
            operationLabel: operationLabel,
            exactText: exactText,
            expiry: Date().addingTimeInterval(timeoutSeconds)
        )

        return await withCheckedContinuation { continuation in
            let timeout = timeoutSeconds
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.resolveTimeout(id: requestID)
            }
            pending = PendingEntry(
                request: request,
                continuation: continuation,
                timeoutTask: timeoutTask
            )
            notify()
        }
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
        guard var entry = pending,
              !entry.consumed,
              entry.request.id == requestID else {
            return false
        }
        entry.consumed = true
        entry.timeoutTask.cancel()
        pending = nil
        notify()

        guard Date() < entry.request.expiry else {
            entry.continuation.resume(returning: .timedOut)
            return false
        }
        guard entry.request.generation == expectedGeneration,
              entry.request.call == expectedCall else {
            entry.continuation.resume(returning: .denied(reason: "Approval did not match the pending call or session generation."))
            return false
        }
        entry.continuation.resume(returning: approve ? .approved : .denied(reason: "User denied the Mac action."))
        return true
    }

    public func invalidateAll() {
        guard var entry = pending else { return }
        entry.consumed = true
        entry.timeoutTask.cancel()
        pending = nil
        notify()
        entry.continuation.resume(returning: .invalidated)
    }

    private func resolveTimeout(id: UUID) {
        guard var entry = pending, !entry.consumed, entry.request.id == id else { return }
        entry.consumed = true
        pending = nil
        notify()
        entry.continuation.resume(returning: .timedOut)
    }
}
