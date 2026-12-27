import Foundation

public enum MemoryBackendID: String, CaseIterable, Codable, Identifiable, Sendable {
    case fastGUI = "fast-gui"
    case claudeCode = "claude-code"
    case codex = "codex"
    case openCode = "opencode"
    case pi = "pi"
    case geminiCLI = "gemini-cli"

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .fastGUI: return "Fast GUI"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .openCode: return "OpenCode"
        case .pi: return "Pi"
        case .geminiCLI: return "Gemini CLI"
        }
    }
}

public protocol MemoryPreferencesProvider: Sendable {
    var isMemoryEnabled: Bool { get }
    var isDiscoveryHookEnabled: Bool { get }
    var isAutoLearningEnabled: Bool { get }
    var requireSkillApproval: Bool { get }
    var hasShownFirstRunNotice: Bool { get }
    func isBackendEnabled(_ backend: MemoryBackendID) -> Bool
}

public extension MemoryPreferencesProvider {
    var isAutoLearningEnabled: Bool { true }
    var requireSkillApproval: Bool { false }

    var isEffectiveDiscoveryHookEnabled: Bool {
        isMemoryEnabled && isDiscoveryHookEnabled
    }

    var isEffectiveAutoLearningEnabled: Bool {
        isMemoryEnabled && isAutoLearningEnabled
    }

    func isEffectiveBackendEnabled(_ backend: MemoryBackendID) -> Bool {
        isMemoryEnabled && isBackendEnabled(backend)
    }
}

/// UserDefaults-backed shared memory preferences.
/// Memory and the discovery hook are on by default once the one-time notice is shown.
public final class UserDefaultsMemoryPreferences: MemoryPreferencesProvider, @unchecked Sendable {
    public static let shared = UserDefaultsMemoryPreferences()

    public static let masterEnabledKey = "io.github.niko0xdev.freejump.memory.enabled"
    public static let discoveryHookEnabledKey = "io.github.niko0xdev.freejump.memory.discovery-hook-enabled"
    public static let autoLearningEnabledKey = "io.github.niko0xdev.freejump.memory.auto-learning-enabled"
    public static let requireSkillApprovalKey = "io.github.niko0xdev.freejump.memory.require-skill-approval"
    public static let firstRunNoticeShownKey = "io.github.niko0xdev.freejump.memory.first-run-notice-shown"
    public static let backendKeyPrefix = "io.github.niko0xdev.freejump.memory.backend."

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isMemoryEnabled: Bool {
        get {
            guard defaults.object(forKey: Self.masterEnabledKey) != nil else { return true }
            return defaults.bool(forKey: Self.masterEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: Self.masterEnabledKey)
        }
    }

    public var isDiscoveryHookEnabled: Bool {
        get {
            guard defaults.object(forKey: Self.discoveryHookEnabledKey) != nil else { return true }
            return defaults.bool(forKey: Self.discoveryHookEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: Self.discoveryHookEnabledKey)
        }
    }

    public var isAutoLearningEnabled: Bool {
        get {
            guard defaults.object(forKey: Self.autoLearningEnabledKey) != nil else { return true }
            return defaults.bool(forKey: Self.autoLearningEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: Self.autoLearningEnabledKey)
        }
    }

    public var requireSkillApproval: Bool {
        get {
            guard defaults.object(forKey: Self.requireSkillApprovalKey) != nil else { return false }
            return defaults.bool(forKey: Self.requireSkillApprovalKey)
        }
        set {
            defaults.set(newValue, forKey: Self.requireSkillApprovalKey)
        }
    }

    public var hasShownFirstRunNotice: Bool {
        get {
            defaults.bool(forKey: Self.firstRunNoticeShownKey)
        }
        set {
            defaults.set(newValue, forKey: Self.firstRunNoticeShownKey)
        }
    }

    public func isBackendEnabled(_ backend: MemoryBackendID) -> Bool {
        let key = Self.backendKeyPrefix + backend.rawValue
        guard defaults.object(forKey: key) != nil else { return true }
        return defaults.bool(forKey: key)
    }

    public func setBackendEnabled(_ backend: MemoryBackendID, enabled: Bool) {
        let key = Self.backendKeyPrefix + backend.rawValue
        defaults.set(enabled, forKey: key)
    }
}

/// Deterministic in-memory preferences used in unit tests.
public final class InMemoryMemoryPreferences: MemoryPreferencesProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _isMemoryEnabled: Bool
    private var _isDiscoveryHookEnabled: Bool
    private var _isAutoLearningEnabled: Bool
    private var _requireSkillApproval: Bool
    private var _hasShownFirstRunNotice: Bool
    private var _backendEnabled: [MemoryBackendID: Bool]

    public init(
        isMemoryEnabled: Bool = true,
        isDiscoveryHookEnabled: Bool = true,
        isAutoLearningEnabled: Bool = true,
        requireSkillApproval: Bool = false,
        hasShownFirstRunNotice: Bool = false,
        backendEnabled: [MemoryBackendID: Bool] = [:]
    ) {
        self._isMemoryEnabled = isMemoryEnabled
        self._isDiscoveryHookEnabled = isDiscoveryHookEnabled
        self._isAutoLearningEnabled = isAutoLearningEnabled
        self._requireSkillApproval = requireSkillApproval
        self._hasShownFirstRunNotice = hasShownFirstRunNotice
        self._backendEnabled = backendEnabled
    }

    public var isMemoryEnabled: Bool {
        get { lock.withLock { _isMemoryEnabled } }
        set { lock.withLock { _isMemoryEnabled = newValue } }
    }

    public var isDiscoveryHookEnabled: Bool {
        get { lock.withLock { _isDiscoveryHookEnabled } }
        set { lock.withLock { _isDiscoveryHookEnabled = newValue } }
    }

    public var isAutoLearningEnabled: Bool {
        get { lock.withLock { _isAutoLearningEnabled } }
        set { lock.withLock { _isAutoLearningEnabled = newValue } }
    }

    public var requireSkillApproval: Bool {
        get { lock.withLock { _requireSkillApproval } }
        set { lock.withLock { _requireSkillApproval = newValue } }
    }

    public var hasShownFirstRunNotice: Bool {
        get { lock.withLock { _hasShownFirstRunNotice } }
        set { lock.withLock { _hasShownFirstRunNotice = newValue } }
    }

    public func isBackendEnabled(_ backend: MemoryBackendID) -> Bool {
        lock.withLock { _backendEnabled[backend] ?? true }
    }

    public func setBackendEnabled(_ backend: MemoryBackendID, enabled: Bool) {
        lock.withLock { _backendEnabled[backend] = enabled }
    }
}
