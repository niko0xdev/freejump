import Foundation

public struct DiscoveryPolicy: Equatable, Sendable {
    public let minTipThreshold: Int
    public let maxNudgesPerSession: Int
    public let perAppCooldownSeconds: TimeInterval
    public let globalCooldownSeconds: TimeInterval

    public static let `default` = DiscoveryPolicy(
        minTipThreshold: 2,
        maxNudgesPerSession: 3,
        perAppCooldownSeconds: 7 * 24 * 3600,
        globalCooldownSeconds: 60
    )

    public init(
        minTipThreshold: Int = 2,
        maxNudgesPerSession: Int = 3,
        perAppCooldownSeconds: TimeInterval = 7 * 24 * 3600,
        globalCooldownSeconds: TimeInterval = 60
    ) {
        self.minTipThreshold = max(1, minTipThreshold)
        self.maxNudgesPerSession = max(0, maxNudgesPerSession)
        self.perAppCooldownSeconds = max(0, perAppCooldownSeconds)
        self.globalCooldownSeconds = max(0, globalCooldownSeconds)
    }
}

public struct DiscoveryNudge: Equatable, Sendable {
    public let appKey: String
    public let sanitisedAppName: String
    public let fastGUIPromptText: String
    public let mcpHintText: String

    public init(appKey: String, sanitisedAppName: String) {
        self.appKey = appKey
        self.sanitisedAppName = sanitisedAppName
        self.fastGUIPromptText = "New app: \(sanitisedAppName). No saved tips. If you discover a reusable shortcut or layout fact, save it with remember \"tip\". Never save secrets or message content."
        self.mcpHintText = "New app: \(sanitisedAppName). No saved tips. If you discover a reusable shortcut or layout fact, save it with memory_remember (scope: \"app\", kind: \"tip\"). Never save secrets or message content."
    }
}

/// Shared new-app discovery hook used by both Fast GUI and CLI MCP sessions.
/// Never issues extra LLM requests and never embeds window titles or page content.
public actor AppDiscoveryHook {
    private static let ownBundleID = "io.github.niko0xdev.freejump"
    private static let maxAppNameLength = 48

    private let store: SharedMemoryStore
    private let preferences: any MemoryPreferencesProvider
    private let policy: DiscoveryPolicy
    private let nowProvider: @Sendable () -> Date

    private var nudgedAppsInSession: Set<String> = []
    private var sessionNudgeCount = 0
    private var lastGlobalNudgeAt: Date?

    public init(
        store: SharedMemoryStore = .shared,
        preferences: any MemoryPreferencesProvider = UserDefaultsMemoryPreferences.shared,
        policy: DiscoveryPolicy = .default,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.preferences = preferences
        self.policy = policy
        self.nowProvider = nowProvider
    }

    public func resetSession() {
        nudgedAppsInSession.removeAll()
        sessionNudgeCount = 0
        lastGlobalNudgeAt = nil
    }

    public func noteAppSeen(appName: String, bundleIdentifier: String?) async -> DiscoveryNudge? {
        guard preferences.isEffectiveDiscoveryHookEnabled else {
            return nil
        }
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedName.isEmpty || !(trimmedBundle?.isEmpty ?? true) else {
            return nil
        }
        if trimmedBundle == Self.ownBundleID || trimmedName.lowercased() == "freejump" {
            return nil
        }
        if SharedMemoryStore.excludedFrequentAppKeys.contains(trimmedName.lowercased())
            || (trimmedBundle.map { SharedMemoryStore.excludedFrequentAppKeys.contains($0) } ?? false) {
            return nil
        }
        if WindowScopeManager.isBlockedApp(bundleIdentifier: trimmedBundle, appName: trimmedName) {
            return nil
        }

        let now = nowProvider()
        guard let record = try? await store.upsertAppSeen(
            appName: trimmedName.isEmpty ? (trimmedBundle ?? "App") : trimmedName,
            bundleIdentifier: trimmedBundle,
            at: now
        ) else {
            return nil
        }

        // Skip apps with a built-in skill or enough saved tips.
        if BuiltInAppSkillRegistry.skill(forAppName: trimmedName, bundleIdentifier: trimmedBundle) != nil {
            return nil
        }
        if record.tipCount >= policy.minTipThreshold {
            return nil
        }
        // Skip suppressed apps and apps already nudged in this session.
        if record.hintState == .suppressed {
            return nil
        }
        if nudgedAppsInSession.contains(record.appKey) {
            return nil
        }
        // Enforce per-session cap.
        if sessionNudgeCount >= policy.maxNudgesPerSession {
            return nil
        }
        // Enforce global cooldown between nudges.
        if let lastGlobal = lastGlobalNudgeAt, now.timeIntervalSince(lastGlobal) < policy.globalCooldownSeconds {
            return nil
        }
        // Enforce per-app cooldown.
        if let lastHint = record.lastHintAt, now.timeIntervalSince(lastHint) < policy.perAppCooldownSeconds {
            return nil
        }

        let sanitised = Self.sanitiseAppName(trimmedName.isEmpty ? (trimmedBundle ?? "App") : trimmedName)
        guard !sanitised.isEmpty else { return nil }

        try? await store.setAppHintState(appKey: record.appKey, state: .offered, appName: sanitised, at: now)
        nudgedAppsInSession.insert(record.appKey)
        sessionNudgeCount += 1
        lastGlobalNudgeAt = now

        return DiscoveryNudge(appKey: record.appKey, sanitisedAppName: sanitised)
    }

    public static func sanitiseAppName(_ raw: String) -> String {
        let stripped = MemoryWriteGuard.stripControlAndBidi(raw)
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "<", with: "")
            .replacingOccurrences(of: ">", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(stripped.prefix(maxAppNameLength))
    }
}
