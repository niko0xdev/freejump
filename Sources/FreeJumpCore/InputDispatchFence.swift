import Foundation

/// Revokes in-flight input permits independently of asynchronous turn teardown.
public final class InputDispatchFence: @unchecked Sendable {
    public struct Permit: Sendable {
        fileprivate let owner: InputDispatchFence
        fileprivate let epoch: UInt64
    }

    @TaskLocal static var actionPermit: Permit?
    private let lock = NSLock()
    private var epoch: UInt64 = 0
    private var stops: Set<UInt64> = []

    public init() {}

    public func invalidate() {
        lock.lock()
        if stops.isEmpty { epoch &+= 1 }
        lock.unlock()
    }

    @discardableResult
    public func suspend() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        epoch &+= 1
        stops.insert(epoch)
        return epoch
    }

    public func resume(after stoppedEpoch: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        stops.remove(stoppedEpoch)
    }

    public func permit() -> Permit? {
        lock.lock()
        defer { lock.unlock() }
        guard stops.isEmpty else { return nil }
        return Permit(owner: self, epoch: epoch)
    }

    static var allowsBoundAction: Bool {
        guard !Task.isCancelled else { return false }
        guard let permit = actionPermit else { return true }
        return permit.owner.allows(permit)
    }

    func currentPermit() -> Permit? {
        Self.actionPermit ?? permit()
    }

    func allows(_ permit: Permit?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isValid(permit)
    }

    /// Keep each short event pair atomic relative to revocation. Do not put IPC or sleeps here.
    @discardableResult
    func dispatch(_ permit: Permit?, _ post: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isValid(permit) else { return false }
        post()
        return true
    }

    private func isValid(_ permit: Permit?) -> Bool {
        !Task.isCancelled && stops.isEmpty && permit?.owner === self && permit?.epoch == epoch
    }
}
