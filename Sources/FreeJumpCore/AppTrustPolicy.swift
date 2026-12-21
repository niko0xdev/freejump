import Foundation

/// Per-app trust policy controlling whether FreeJump inherits the global mode,
/// applies a stricter/looser override, or blocks the app entirely.
public enum AppTrustMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case inherit
    case auto
    case ask
    case dryRun = "dry-run"
    case readOnly = "read-only"
    case blocked

    public var id: String { rawValue }
}

public struct AppTrustPolicySnapshot: Codable, Equatable, Sendable {
    public var customBlockedApps: Set<String>
    public var perAppTrustOverrides: [String: AppTrustMode]
    public var lockedAppTarget: String?

    public init(
        customBlockedApps: Set<String> = [],
        perAppTrustOverrides: [String: AppTrustMode] = [:],
        lockedAppTarget: String? = nil
    ) {
        self.customBlockedApps = customBlockedApps
        self.perAppTrustOverrides = perAppTrustOverrides
        self.lockedAppTarget = lockedAppTarget
    }
}

/// Manages user-configured app blocklist, per-app trust overrides, and Single-App Lock.
///
/// Security invariant: built-in password managers and macOS authentication UI agents
/// are ALWAYS blocked regardless of user overrides or single-app lock settings.
public final class AppTrustPolicyStore: @unchecked Sendable {
    public static let shared = AppTrustPolicyStore()

    private let fileURL: URL?
    private let lock = NSLock()
    private var state: AppTrustPolicySnapshot

    public init(fileURL: URL? = nil, useDefaultPath: Bool = true) {
        if let fileURL {
            self.fileURL = fileURL
            self.state = Self.loadFromDisk(fileURL)
        } else if useDefaultPath {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let url = support.appendingPathComponent("FreeJump", isDirectory: true)
                .appendingPathComponent("app-trust.json")
            self.fileURL = url
            self.state = Self.loadFromDisk(url)
        } else {
            self.fileURL = nil
            self.state = AppTrustPolicySnapshot()
        }
    }

    public func snapshot() -> AppTrustPolicySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    public var customBlockedApps: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return state.customBlockedApps
    }

    public var perAppTrustOverrides: [String: AppTrustMode] {
        lock.lock()
        defer { lock.unlock() }
        return state.perAppTrustOverrides
    }

    public var lockedAppTarget: String? {
        lock.lock()
        defer { lock.unlock() }
        return state.lockedAppTarget
    }

    @discardableResult
    public func addBlockedApp(_ identifierOrName: String) -> Bool {
        let key = Self.normalizeKey(identifierOrName)
        guard !key.isEmpty else { return false }
        lock.lock()
        state.customBlockedApps.insert(key)
        state.perAppTrustOverrides[key] = .blocked
        if let locked = state.lockedAppTarget, Self.normalizeKey(locked) == key {
            state.lockedAppTarget = nil
        }
        saveLocked()
        lock.unlock()
        return true
    }

    public func removeBlockedApp(_ identifierOrName: String) {
        let key = Self.normalizeKey(identifierOrName)
        // Immutable security apps stay blocked even if removed from custom list.
        lock.lock()
        state.customBlockedApps.remove(key)
        if state.perAppTrustOverrides[key] == .blocked {
            state.perAppTrustOverrides.removeValue(forKey: key)
        }
        saveLocked()
        lock.unlock()
    }

    @discardableResult
    public func setTrustOverride(_ mode: AppTrustMode, forApp identifierOrName: String) -> Bool {
        let key = Self.normalizeKey(identifierOrName)
        guard !key.isEmpty else { return false }
        // Refuse attempts to override immutable security apps to anything other than blocked.
        if Self.isImmutablyBlocked(bundleIdentifier: key, appName: key), mode != .blocked {
            return false
        }
        lock.lock()
        if mode == .inherit {
            state.perAppTrustOverrides.removeValue(forKey: key)
            state.customBlockedApps.remove(key)
        } else {
            state.perAppTrustOverrides[key] = mode
            if mode == .blocked {
                state.customBlockedApps.insert(key)
            } else {
                state.customBlockedApps.remove(key)
            }
        }
        saveLocked()
        lock.unlock()
        return true
    }

    /// Sets Single-App Lock to a specific non-blocked app, or `nil` to unlock.
    @discardableResult
    public func setLockedApp(_ appNameOrBundleID: String?) -> Bool {
        guard let raw = appNameOrBundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            lock.lock()
            state.lockedAppTarget = nil
            saveLocked()
            lock.unlock()
            return true
        }
        let key = Self.normalizeKey(raw)
        if Self.isImmutablyBlocked(bundleIdentifier: key, appName: key) {
            return false
        }
        lock.lock()
        if state.customBlockedApps.contains(key) || state.perAppTrustOverrides[key] == .blocked {
            lock.unlock()
            return false
        }
        state.lockedAppTarget = raw
        saveLocked()
        lock.unlock()
        return true
    }

    public func isBlocked(bundleIdentifier: String?, appName: String) -> Bool {
        if Self.isImmutablyBlocked(bundleIdentifier: bundleIdentifier, appName: appName) {
            return true
        }
        let bKey = bundleIdentifier.map(Self.normalizeKey)
        let nKey = Self.normalizeKey(appName)
        lock.lock()
        let snap = state
        lock.unlock()

        if let bKey, snap.customBlockedApps.contains(bKey) || snap.perAppTrustOverrides[bKey] == .blocked {
            return true
        }
        if snap.customBlockedApps.contains(nKey) || snap.perAppTrustOverrides[nKey] == .blocked {
            return true
        }
        // Single-App Lock: any app not matching the locked target is treated as out-of-scope/blocked.
        if let locked = snap.lockedAppTarget, !locked.isEmpty {
            let lKey = Self.normalizeKey(locked)
            let matchesName = nKey == lKey || nKey.contains(lKey) || lKey.contains(nKey)
            let matchesBundle = bKey.map { $0 == lKey } ?? false
            if !matchesName && !matchesBundle {
                return true
            }
        }
        return false
    }

    /// Returns the effective `PermissionMode` for a given app, or `nil` if the app is blocked.
    public func effectivePermissionMode(
        forApp appName: String,
        bundleIdentifier: String? = nil,
        defaultMode: PermissionMode
    ) -> PermissionMode? {
        if isBlocked(bundleIdentifier: bundleIdentifier, appName: appName) {
            return nil
        }
        let bKey = bundleIdentifier.map(Self.normalizeKey)
        let nKey = Self.normalizeKey(appName)
        lock.lock()
        let override = bKey.flatMap { state.perAppTrustOverrides[$0] } ?? state.perAppTrustOverrides[nKey]
        lock.unlock()

        switch override {
        case .blocked:
            return nil
        case .auto:
            return .auto
        case .ask:
            return .ask
        case .dryRun:
            return .dryRun
        case .readOnly:
            return .readOnly
        case .inherit, .none:
            return defaultMode
        }
    }

    public static func isImmutablyBlocked(bundleIdentifier: String?, appName: String) -> Bool {
        WindowScopeManager.isBlockedApp(bundleIdentifier: bundleIdentifier, appName: appName)
    }

    public static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func saveLocked() {
        guard let fileURL else { return }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private static func loadFromDisk(_ url: URL) -> AppTrustPolicySnapshot {
        guard let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(AppTrustPolicySnapshot.self, from: data) else {
            return AppTrustPolicySnapshot()
        }
        return snap
    }
}
