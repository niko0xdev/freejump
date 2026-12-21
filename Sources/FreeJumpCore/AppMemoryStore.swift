import Foundation

public struct AppMemoryRecord: Codable, Equatable, Sendable {
    public let appKey: String
    public let appName: String
    public var tips: [String]
    public var successfulShortcuts: [String]
    public var updatedAt: Date

    public init(
        appKey: String,
        appName: String,
        tips: [String] = [],
        successfulShortcuts: [String] = [],
        updatedAt: Date = Date()
    ) {
        self.appKey = appKey
        self.appName = appName
        self.tips = tips
        self.successfulShortcuts = successfulShortcuts
        self.updatedAt = updatedAt
    }
}

/// Lightweight persistent per-app UI memory (navigation shortcuts and short reusable tips).
/// Never stores raw messages, document bodies, or API secrets.
public final class AppMemoryStore: @unchecked Sendable {
    public static let shared = AppMemoryStore()

    private static let maxTipsPerApp = 6
    private static let maxShortcutsPerApp = 4
    private static let maxTipLength = 140
    private static let secretMarkers = ["sk_", "sk-", "ghp_", "bearer ", "password", "passwd", "api_key", "apikey"]
    private static let blockedShortcutPrefixes = ["cmd+q", "cmd+w", "cmd+shift+q", "ctrl+cmd+q", "cmd+opt+w", "cmd+delete", "shift+delete"]

    private let fileURL: URL
    private let lock = NSLock()
    private var records: [String: AppMemoryRecord] = [:]

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("FreeJump", isDirectory: true)
                .appendingPathComponent("app-memory.json")
        }
        loadLocked()
    }

    public static func normalizedKey(appName: String, bundleIdentifier: String?) -> String {
        if let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !bid.isEmpty {
            return bid
        }
        return appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func record(forAppName appName: String, bundleIdentifier: String?) -> AppMemoryRecord? {
        let key = Self.normalizedKey(appName: appName, bundleIdentifier: bundleIdentifier)
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return records[key]
    }

    @discardableResult
    public func recordTip(appName: String, bundleIdentifier: String?, tip: String, secret: String = "") -> Bool {
        let key = Self.normalizedKey(appName: appName, bundleIdentifier: bundleIdentifier)
        guard !key.isEmpty else { return false }

        let redacted = SecretRedactor.redact(tip, secret: secret)
        let flattened = redacted
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !flattened.isEmpty else { return false }
        let lowered = flattened.lowercased()
        if Self.secretMarkers.contains(where: { lowered.contains($0) }) {
            return false
        }
        let capped = String(flattened.prefix(Self.maxTipLength))

        lock.lock()
        var rec = records[key] ?? AppMemoryRecord(appKey: key, appName: appName)
        rec.tips.removeAll { $0.lowercased() == capped.lowercased() }
        rec.tips.append(capped)
        if rec.tips.count > Self.maxTipsPerApp {
            rec.tips.removeFirst(rec.tips.count - Self.maxTipsPerApp)
        }
        rec.updatedAt = Date()
        records[key] = rec
        saveLocked()
        lock.unlock()
        return true
    }

    @discardableResult
    public func recordShortcut(appName: String, bundleIdentifier: String?, shortcut: String) -> Bool {
        let key = Self.normalizedKey(appName: appName, bundleIdentifier: bundleIdentifier)
        let cleaned = shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty,
              cleaned.hasPrefix("cmd+") || cleaned.hasPrefix("command+") || cleaned.hasPrefix("ctrl+cmd+"),
              !Self.blockedShortcutPrefixes.contains(where: { cleaned == $0 || cleaned.hasPrefix($0 + "+") }) else {
            return false
        }

        lock.lock()
        var rec = records[key] ?? AppMemoryRecord(appKey: key, appName: appName)
        rec.successfulShortcuts.removeAll { $0.lowercased() == cleaned }
        rec.successfulShortcuts.append(cleaned)
        if rec.successfulShortcuts.count > Self.maxShortcutsPerApp {
            rec.successfulShortcuts.removeFirst(rec.successfulShortcuts.count - Self.maxShortcutsPerApp)
        }
        rec.updatedAt = Date()
        records[key] = rec
        saveLocked()
        lock.unlock()
        return true
    }

    public func promptBlock(forAppName appName: String, bundleIdentifier: String?) -> String? {
        let skill = BuiltInAppSkillRegistry.skill(forAppName: appName, bundleIdentifier: bundleIdentifier)
        let mem = record(forAppName: appName, bundleIdentifier: bundleIdentifier)
        guard skill != nil || (mem != nil && (!(mem!.tips.isEmpty) || !(mem!.successfulShortcuts.isEmpty))) else {
            return nil
        }

        let displayName = skill?.appName ?? mem?.appName ?? appName
        var lines = ["[App Skill & Memory — \(displayName)]"]
        if let skill {
            lines.append(skill.formattedPromptSection())
        }
        if let mem {
            if !mem.successfulShortcuts.isEmpty {
                lines.append("Learned shortcuts: \(mem.successfulShortcuts.joined(separator: ", "))")
            }
            if !mem.tips.isEmpty {
                lines.append("Learned tips: " + mem.tips.joined(separator: " | "))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func loadLocked() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: AppMemoryRecord].self, from: data) else {
            return
        }
        records = decoded
    }

    private func saveLocked() {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: .atomic)
            _ = chmod(fileURL.path, 0o600)
        } catch {
            // Memory persistence is best-effort and must never break task execution.
        }
    }
}
