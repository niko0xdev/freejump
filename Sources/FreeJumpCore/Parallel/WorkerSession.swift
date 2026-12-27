import Foundation

public enum WorkerLifecycleState: String, Codable, Equatable, Sendable {
    case queued
    case running
    case waitingForApproval = "waiting_for_approval"
    case completed
    case failed
    case cancelled
    case timedOut = "timed_out"

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .timedOut: return true
        case .queued, .running, .waitingForApproval: return false
        }
    }
}

public struct WorkerSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let assignedApps: [String]
    public let state: WorkerLifecycleState
    public let startedAt: Date
    public let endedAt: Date?
    public let lastStatus: String
    public let colorIndex: Int
    public let parentGeneration: UInt64
    public let transcript: [TranscriptItem]

    public init(
        id: String,
        title: String,
        assignedApps: [String],
        state: WorkerLifecycleState,
        startedAt: Date,
        endedAt: Date? = nil,
        lastStatus: String,
        colorIndex: Int,
        parentGeneration: UInt64,
        transcript: [TranscriptItem] = []
    ) {
        self.id = id
        self.title = title
        self.assignedApps = assignedApps
        self.state = state
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lastStatus = lastStatus
        self.colorIndex = colorIndex
        self.parentGeneration = parentGeneration
        self.transcript = transcript
    }
}

/// Scoped lifecycle holder for one parallel worker, wrapping a `TurnCoordinator`
/// and fenced by both its own generation and the parent orchestrator generation.
public actor WorkerSession {
    public let id: String
    public let title: String
    public let assignedApps: [String]
    public let colorIndex: Int
    public let parentGeneration: UInt64
    public let coordinator: TurnCoordinator

    public private(set) var state: WorkerLifecycleState = .queued
    public private(set) var startedAt: Date = Date()
    public private(set) var endedAt: Date? = nil
    public private(set) var lastStatus: String = "Queued"
    private var terminalRecorded = false
    private var localTranscript: [TranscriptItem] = []

    public init(
        id: String,
        title: String,
        assignedApps: [String],
        colorIndex: Int,
        parentGeneration: UInt64,
        presenceSink: (any AgentPresenceSink)? = nil
    ) {
        self.id = id
        self.title = title
        self.assignedApps = assignedApps
        self.colorIndex = colorIndex
        self.parentGeneration = parentGeneration
        self.coordinator = TurnCoordinator(presenceSink: presenceSink)
    }

    public func markRunning(status: String = "Working...") {
        guard !terminalRecorded else { return }
        if state == .queued { startedAt = Date() }
        state = .running
        lastStatus = status
    }

    public func markWaitingForApproval(status: String = "Waiting for approval...") {
        guard !terminalRecorded else { return }
        state = .waitingForApproval
        lastStatus = status
    }

    public func updateStatus(_ status: String, expectedParentGeneration: UInt64) {
        guard expectedParentGeneration == parentGeneration, !terminalRecorded else { return }
        lastStatus = status
    }

    public func appendTranscriptItem(_ item: TranscriptItem, status: String? = nil, expectedParentGeneration: UInt64) {
        guard expectedParentGeneration == parentGeneration else { return }
        localTranscript.append(item)
        if localTranscript.count > 40 {
            localTranscript.removeFirst(localTranscript.count - 40)
        }
        if let status, !terminalRecorded {
            lastStatus = status
        }
    }

    public func markTerminal(_ newState: WorkerLifecycleState, status: String) {
        guard !terminalRecorded, newState.isTerminal else { return }
        terminalRecorded = true
        state = newState
        endedAt = Date()
        lastStatus = status
    }

    public func cancel() async {
        await coordinator.stop(clearTranscript: false)
        markTerminal(.cancelled, status: "Cancelled")
    }

    public func snapshot() async -> WorkerSnapshot {
        let coordSnap = await coordinator.snapshot()
        let merged = coordSnap.transcript.isEmpty ? localTranscript : (coordSnap.transcript + localTranscript)
        return WorkerSnapshot(
            id: id,
            title: title,
            assignedApps: assignedApps,
            state: state,
            startedAt: startedAt,
            endedAt: endedAt,
            lastStatus: lastStatus,
            colorIndex: colorIndex,
            parentGeneration: parentGeneration,
            transcript: merged
        )
    }
}
