import Foundation

public struct LinkedDisplayConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var actionDisplayID: UInt32?
    public var referenceDisplayID: UInt32?

    public init(enabled: Bool = false, actionDisplayID: UInt32? = nil, referenceDisplayID: UInt32? = nil) {
        self.enabled = enabled
        self.actionDisplayID = actionDisplayID
        self.referenceDisplayID = referenceDisplayID
    }
}

public final class LinkedDisplayPreferences: @unchecked Sendable {
    public static let shared = LinkedDisplayPreferences()
    public static let storageKey = "io.github.niko0xdev.freejump.linked-displays"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var config: LinkedDisplayConfig {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: Self.storageKey),
                  let cfg = try? JSONDecoder().decode(LinkedDisplayConfig.self, from: data) else {
                return LinkedDisplayConfig()
            }
            return cfg
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

/// Validates multi-display Action Screen + Read-Only Reference Screen linking.
/// Gracefully disables linking when fewer than 2 distinct displays exist or they match.
public enum LinkedDisplayContext {
    public static let referenceBanner = "[REFERENCE DISPLAY - READ ONLY]"

    public static func resolve(
        config: LinkedDisplayConfig,
        availableDisplayIDs: [UInt32]
    ) -> (actionDisplayID: UInt32, referenceDisplayID: UInt32)? {
        guard config.enabled,
              availableDisplayIDs.count >= 2,
              let actionID = config.actionDisplayID,
              let refID = config.referenceDisplayID,
              actionID != refID,
              availableDisplayIDs.contains(actionID),
              availableDisplayIDs.contains(refID) else {
            return nil
        }
        return (actionID, refID)
    }
}
