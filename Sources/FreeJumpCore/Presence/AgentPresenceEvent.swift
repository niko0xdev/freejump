import Foundation

public enum AgentPresencePhase: String, Codable, Equatable, Sendable {
    case thinking
    case looking
    case acting
    case awaitingApproval
    case done
    case failed
}

public enum AgentPresenceBackend: String, Codable, Equatable, Sendable {
    case fastGUI = "fast_gui"
    case claudeCode = "claude_code"
    case codex = "codex"
    case openCode = "opencode"
    case pi = "pi"
    case geminiCLI = "gemini_cli"
    case local = "local"

    public var displayName: String {
        switch self {
        case .fastGUI: return "Fast GUI"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .openCode: return "OpenCode"
        case .pi: return "Pi"
        case .geminiCLI: return "Gemini CLI"
        case .local: return "FreeJump"
        }
    }

    public init(agentKind: AgentKind) {
        switch agentKind {
        case .claudeCode: self = .claudeCode
        case .codex: self = .codex
        case .openCode: self = .openCode
        case .pi: self = .pi
        case .geminiCLI: self = .geminiCLI
        }
    }
}

public struct AgentPresencePoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isFinite: Bool {
        x.isFinite && y.isFinite
    }
}

/// Quartz global logical-point rectangle (top-left origin on the primary display).
public struct AgentPresenceRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var midX: Double { x + width / 2.0 }
    public var midY: Double { y + height / 2.0 }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public var center: AgentPresencePoint {
        AgentPresencePoint(x: midX, y: midY)
    }

    public var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
    }

    public func contains(_ point: AgentPresencePoint) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    public func intersection(with other: AgentPresenceRect) -> AgentPresenceRect? {
        let ix1 = max(x, other.x)
        let iy1 = max(y, other.y)
        let ix2 = min(maxX, other.maxX)
        let iy2 = min(maxY, other.maxY)
        let iw = ix2 - ix1
        let ih = iy2 - iy1
        guard iw > 0, ih > 0 else { return nil }
        return AgentPresenceRect(x: ix1, y: iy1, width: iw, height: ih)
    }

    /// Clamps coordinates and dimensions to sensible display bounds to prevent
    /// malformed AX geometry from blowing up overlay layout.
    public func clamped(minCoord: Double = -16384, maxCoord: Double = 32768) -> AgentPresenceRect? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              width > 0, height > 0 else {
            return nil
        }
        let cx = max(minCoord, min(x, maxCoord))
        let cy = max(minCoord, min(y, maxCoord))
        let cw = min(width, maxCoord - minCoord)
        let ch = min(height, maxCoord - minCoord)
        let rect = AgentPresenceRect(x: cx, y: cy, width: cw, height: ch)
        return rect.isValid ? rect : nil
    }
}

public final class AgentPresenceSequencer: @unchecked Sendable {
    public static let shared = AgentPresenceSequencer()
    private let lock = NSLock()
    private var counter: UInt64 = 0

    public init() {}

    public func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        counter &+= 1
        return counter
    }
}

public struct AgentPresenceEvent: Equatable, Sendable {
    public let sequence: UInt64
    public let generation: UInt64
    public let phase: AgentPresencePhase
    public let point: AgentPresencePoint?
    public let targetRect: AgentPresenceRect?
    public let label: String
    public let toolKind: String?
    public let backend: AgentPresenceBackend
    public let appName: String?
    public let workerID: String?
    public let workerName: String?
    public let workerColorIndex: Int?
    public let holdsForegroundLease: Bool
    public let timestamp: Date

    public init(
        sequence: UInt64? = nil,
        generation: UInt64,
        phase: AgentPresencePhase,
        point: AgentPresencePoint? = nil,
        targetRect: AgentPresenceRect? = nil,
        label: String,
        toolKind: String? = nil,
        backend: AgentPresenceBackend = .local,
        appName: String? = nil,
        workerID: String? = nil,
        workerName: String? = nil,
        workerColorIndex: Int? = nil,
        holdsForegroundLease: Bool = true,
        timestamp: Date = Date()
    ) {
        self.sequence = sequence ?? AgentPresenceSequencer.shared.next()
        self.generation = generation
        self.phase = phase
        self.point = point
        self.targetRect = targetRect
        self.label = label
        self.toolKind = toolKind
        self.backend = backend
        self.appName = appName
        self.workerID = workerID
        self.workerName = workerName
        self.workerColorIndex = workerColorIndex
        self.holdsForegroundLease = holdsForegroundLease
        self.timestamp = timestamp
    }
}

public protocol AgentPresenceSink: Sendable {
    func emit(_ event: AgentPresenceEvent)
}

public struct NoOpAgentPresenceSink: AgentPresenceSink {
    public init() {}
    public func emit(_ event: AgentPresenceEvent) {}
}

public final class RecordingAgentPresenceSink: AgentPresenceSink, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [AgentPresenceEvent] = []

    public init() {}

    public func emit(_ event: AgentPresenceEvent) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    public var events: [AgentPresenceEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    public func reset() {
        lock.lock()
        storage.removeAll()
        lock.unlock()
    }
}

public final class CompositeAgentPresenceSink: AgentPresenceSink, @unchecked Sendable {
    private let sinks: [any AgentPresenceSink]

    public init(_ sinks: [any AgentPresenceSink]) {
        self.sinks = sinks
    }

    public func emit(_ event: AgentPresenceEvent) {
        for sink in sinks {
            sink.emit(event)
        }
    }
}

/// Drops events from older generations and out-of-order sequences within the current generation.
public struct AgentPresenceGenerationFence: Equatable, Sendable {
    public private(set) var highestGeneration: UInt64 = 0
    public private(set) var lastSequence: UInt64 = 0
    private var hasSeenEvent = false

    public init() {}

    public mutating func shouldAccept(_ event: AgentPresenceEvent) -> Bool {
        if !hasSeenEvent {
            hasSeenEvent = true
            highestGeneration = event.generation
            lastSequence = event.sequence
            return true
        }
        if event.generation < highestGeneration {
            return false
        }
        if event.generation > highestGeneration {
            highestGeneration = event.generation
            lastSequence = event.sequence
            return true
        }
        guard event.sequence > lastSequence else {
            return false
        }
        lastSequence = event.sequence
        return true
    }

    public mutating func reset() {
        highestGeneration = 0
        lastSequence = 0
        hasSeenEvent = false
    }
}
