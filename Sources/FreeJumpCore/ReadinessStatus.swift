import Darwin
import Foundation

/// Content-free readiness snapshot written to `~/Library/Application Support/FreeJump/readiness.json` (`0600`).
/// Never writes API keys, tokens, prompts, transcripts, or screen text.
public struct ReadinessSnapshot: Codable, Equatable, Sendable {
    public let version: String
    public let macOSVersion: String
    public let updatedAtISO8601: String
    public let activeBackend: String
    public let permissionMode: String
    public let summonShortcut: String
    public let voiceShortcut: String
    public let externalMCPEnabled: Bool
    public let permissions: [String: String]
    public let problems: [String]

    public init(
        version: String,
        macOSVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        updatedAt: Date = Date(),
        activeBackend: String,
        permissionMode: String,
        summonShortcut: String,
        voiceShortcut: String,
        externalMCPEnabled: Bool,
        permissions: [String: String],
        problems: [String]
    ) {
        self.version = version
        self.macOSVersion = macOSVersion
        self.updatedAtISO8601 = ISO8601DateFormatter().string(from: updatedAt)
        self.activeBackend = activeBackend
        self.permissionMode = permissionMode
        self.summonShortcut = summonShortcut
        self.voiceShortcut = voiceShortcut
        self.externalMCPEnabled = externalMCPEnabled
        self.permissions = permissions
        self.problems = problems
    }
}

public enum ReadinessStatusWriter {
    public static func defaultURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return support.appendingPathComponent("FreeJump", isDirectory: true)
            .appendingPathComponent("readiness.json")
    }

    @discardableResult
    public static func write(_ snapshot: ReadinessSnapshot, to url: URL? = nil) -> URL? {
        let target = url ?? defaultURL()
        let dir = target.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return nil }
        do {
            try data.write(to: target, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            return target
        } catch {
            return nil
        }
    }

    /// Reads `readiness.json` safely after verifying it is a regular file within `maxBytes`
    /// via `lstat`, preventing hangs on named pipes (FIFOs) or special files (FreeFall Issue #3453).
    public static func readSafe(from url: URL? = nil, maxBytes: Int = 65_536) -> ReadinessSnapshot? {
        let target = url ?? defaultURL()
        var st = stat()
        guard lstat(target.path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_size >= 0, st.st_size <= maxBytes else { return nil }
        guard let data = try? Data(contentsOf: target, options: .mappedIfSafe),
              data.count <= maxBytes else {
            return nil
        }
        return try? JSONDecoder().decode(ReadinessSnapshot.self, from: data)
    }
}
