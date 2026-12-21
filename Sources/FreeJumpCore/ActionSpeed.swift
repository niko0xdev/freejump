import Foundation

/// User-selectable pacing for agent settle delays and virtual cursor glide speed.
/// `.balanced` preserves the exact historical FreeJump timings (`1.0x`, `0.18 s`).
public enum ActionSpeed: String, Codable, CaseIterable, Identifiable, Sendable {
    case deliberate
    case balanced
    case fast

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .deliberate: return "Deliberate"
        case .balanced: return "Balanced"
        case .fast: return "Fast"
        }
    }

    public var settleMultiplier: Double {
        switch self {
        case .deliberate: return 1.75
        case .balanced: return 1.0
        case .fast: return 0.55
        }
    }

    public var cursorGlideSeconds: TimeInterval {
        switch self {
        case .deliberate: return 0.30
        case .balanced: return 0.18
        case .fast: return 0.095
        }
    }

    /// Scales a base settle delay in milliseconds. `.balanced` returns `baseMS` unchanged.
    public func scaledSettleMilliseconds(_ baseMS: Int) -> Int {
        guard baseMS > 0 else { return 0 }
        if self == .balanced { return baseMS }
        return max(15, Int((Double(baseMS) * settleMultiplier).rounded()))
    }

    /// Pre-action lead delay in nanoseconds before dispatching pointer tools so the
    /// virtual cursor glide finishes ahead of the real event.
    public func leadDelayNanoseconds(isPointerTool: Bool) -> UInt64 {
        guard isPointerTool else { return 0 }
        return UInt64((cursorGlideSeconds * 1_000_000_000).rounded())
    }
}

public protocol ActionSpeedPreferences: AnyObject, Sendable {
    var speed: ActionSpeed { get set }
}

public final class UserDefaultsActionSpeedPreferences: ActionSpeedPreferences, @unchecked Sendable {
    public static let shared = UserDefaultsActionSpeedPreferences()
    public static let storageKey = "freejump.actionSpeed"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var speed: ActionSpeed {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let raw = defaults.string(forKey: Self.storageKey),
                  let parsed = ActionSpeed(rawValue: raw) else {
                return .balanced
            }
            return parsed
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: Self.storageKey)
        }
    }
}
