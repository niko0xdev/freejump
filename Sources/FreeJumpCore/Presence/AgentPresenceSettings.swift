import Foundation

public enum AgentPresenceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case highlightOnly
    case cursorAndHighlight

    public var id: Self { self }
}

public final class AgentPresencePreferences: @unchecked Sendable {
    public static let shared = AgentPresencePreferences()

    public static let modeKey = "io.github.niko0xdev.freejump.presence-mode"
    public static let migratedKey = "io.github.niko0xdev.freejump.presence-migrated-v1"
    public static let legacyOutlineKey = "io.github.niko0xdev.freejump.show-target-outline"
    public static let voiceOverKey = "io.github.niko0xdev.freejump.presence-voiceover-announcements"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateIfNeeded()
    }

    /// Idempotent one-time migration from legacy `show-target-outline` boolean key:
    /// `false` becomes `.off`, anything else (`true` or unset) becomes `.cursorAndHighlight`.
    public func migrateIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        if defaults.bool(forKey: Self.migratedKey) {
            return
        }
        if let raw = defaults.string(forKey: Self.modeKey), AgentPresenceMode(rawValue: raw) != nil {
            defaults.set(true, forKey: Self.migratedKey)
            return
        }
        let target: AgentPresenceMode
        if defaults.object(forKey: Self.legacyOutlineKey) != nil && !defaults.bool(forKey: Self.legacyOutlineKey) {
            target = .off
        } else {
            target = .cursorAndHighlight
        }
        defaults.set(target.rawValue, forKey: Self.modeKey)
        defaults.set(true, forKey: Self.migratedKey)
    }

    public var mode: AgentPresenceMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            if let raw = defaults.string(forKey: Self.modeKey),
               let parsed = AgentPresenceMode(rawValue: raw) {
                return parsed
            }
            return .cursorAndHighlight
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: Self.modeKey)
            defaults.set(true, forKey: Self.migratedKey)
        }
    }

    public var voiceOverAnnouncementsEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            if defaults.object(forKey: Self.voiceOverKey) == nil {
                return true
            }
            return defaults.bool(forKey: Self.voiceOverKey)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.voiceOverKey)
        }
    }
}
