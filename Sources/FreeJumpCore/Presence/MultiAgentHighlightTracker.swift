import Foundation

/// Pure state tracker enforcing multi-agent presence rules (#76):
/// - Caps simultaneous worker highlights (default 3 most recent).
/// - Shows the virtual pointer ONLY for the foreground lease holder (or single-agent events).
/// - Leaves single-agent presence (`workerID == nil`) completely unchanged.
public struct MultiAgentHighlightTracker: Equatable, Sendable {
    public let maxSimultaneousHighlights: Int
    public private(set) var activeWorkerHighlights: [AgentPresenceEvent] = []
    public private(set) var singleAgentEvent: AgentPresenceEvent? = nil

    public init(maxSimultaneousHighlights: Int = 3) {
        self.maxSimultaneousHighlights = max(1, maxSimultaneousHighlights)
    }

    public mutating func ingest(_ event: AgentPresenceEvent) {
        guard let workerID = event.workerID else {
            singleAgentEvent = event
            return
        }
        activeWorkerHighlights.removeAll { $0.workerID == workerID }
        if event.phase == .done || event.phase == .failed {
            return
        }
        activeWorkerHighlights.append(event)
        if activeWorkerHighlights.count > maxSimultaneousHighlights {
            activeWorkerHighlights.removeFirst(activeWorkerHighlights.count - maxSimultaneousHighlights)
        }
    }

    public mutating func clearWorker(_ workerID: String) {
        activeWorkerHighlights.removeAll { $0.workerID == workerID }
    }

    public mutating func clearAll() {
        activeWorkerHighlights.removeAll()
        singleAgentEvent = nil
    }

    /// Returns the single event allowed to render the virtual pointer, or `nil`.
    public func pointerEvent() -> AgentPresenceEvent? {
        if let holder = activeWorkerHighlights.last(where: { $0.holdsForegroundLease }) {
            return holder
        }
        return singleAgentEvent
    }

    public func visibleHighlights() -> [AgentPresenceEvent] {
        var list = activeWorkerHighlights
        if let single = singleAgentEvent, single.targetRect?.isValid == true {
            list.append(single)
        }
        return Array(list.suffix(maxSimultaneousHighlights))
    }
}
