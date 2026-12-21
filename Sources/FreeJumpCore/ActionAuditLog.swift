import Foundation
import SQLite3

private let SQLITE_TRANSIENT_AUDIT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public struct ActionAuditEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let timestampISO8601: String
    public let appName: String
    public let toolName: String
    public let actionCategory: String
    public let executionPath: String
    public let approvalDecision: String
    public let outcome: String
    public let sanitizedSummary: String

    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        appName: String,
        toolName: String,
        actionCategory: String,
        executionPath: String,
        approvalDecision: String,
        outcome: String,
        sanitizedSummary: String
    ) {
        self.id = id
        self.timestampISO8601 = ISO8601DateFormatter().string(from: timestamp)
        self.appName = ElementTextHygiene.clean(appName)
        self.toolName = ElementTextHygiene.clean(toolName)
        self.actionCategory = ElementTextHygiene.clean(actionCategory)
        self.executionPath = ElementTextHygiene.clean(executionPath)
        self.approvalDecision = ElementTextHygiene.clean(approvalDecision)
        self.outcome = ElementTextHygiene.clean(outcome)
        // Strict hygiene: never persist secrets, bidi overrides, or oversized text.
        self.sanitizedSummary = String(ElementTextHygiene.clean(SecretRedactor.redactPatterns(sanitizedSummary)).prefix(140))
    }
}

public final class AuditLogPreferences: @unchecked Sendable {
    public static let shared = AuditLogPreferences()
    public static let enabledKey = "io.github.niko0xdev.freejump.audit-log.enabled"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.bool(forKey: Self.enabledKey)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.enabledKey)
        }
    }
}

/// Opt-in sanitized action audit log backed by SQLite (`0600`, WAL, FIFO 1,000-entry cap).
/// Disabled by default. Never stores typed text, passwords, field values, or full prompts.
public actor ActionAuditLog {
    public static let shared = ActionAuditLog()
    public static let maxEntries = 1000

    private let dbURL: URL
    private let preferences: AuditLogPreferences
    private var db: OpaquePointer?

    public init(dbURL: URL? = nil, preferences: AuditLogPreferences = .shared) {
        self.preferences = preferences
        if let dbURL {
            self.dbURL = dbURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.dbURL = support.appendingPathComponent("FreeJump", isDirectory: true)
                .appendingPathComponent("audit.sqlite")
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func record(
        appName: String,
        toolName: String,
        actionCategory: String = "action",
        executionPath: String = "unknown",
        approvalDecision: String = "auto",
        outcome: String,
        forceIfEnabledCheckBypassed: Bool = false
    ) {
        guard forceIfEnabledCheckBypassed || preferences.isEnabled else { return }
        guard ensureOpen() else { return }

        // Content-free summary derived ONLY from tool/action metadata, never raw typed text.
        let safeSummary = "\(toolName) on \(appName.isEmpty ? "system" : appName) [\(outcome)]"
        let entry = ActionAuditEntry(
            appName: appName.isEmpty ? "system" : appName,
            toolName: toolName,
            actionCategory: actionCategory,
            executionPath: executionPath,
            approvalDecision: approvalDecision,
            outcome: outcome,
            sanitizedSummary: safeSummary
        )

        let sql = """
        INSERT INTO action_audit (id, ts, app_name, tool_name, action_category, execution_path, approval_decision, outcome, summary)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, entry.id, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 2, entry.timestampISO8601, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 3, entry.appName, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 4, entry.toolName, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 5, entry.actionCategory, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 6, entry.executionPath, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 7, entry.approvalDecision, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 8, entry.outcome, -1, SQLITE_TRANSIENT_AUDIT)
        sqlite3_bind_text(stmt, 9, entry.sanitizedSummary, -1, SQLITE_TRANSIENT_AUDIT)
        _ = sqlite3_step(stmt)

        // FIFO prune to maxEntries.
        let prune = """
        DELETE FROM action_audit WHERE rowid NOT IN (
            SELECT rowid FROM action_audit ORDER BY rowid DESC LIMIT \(Self.maxEntries)
        );
        """
        sqlite3_exec(db, prune, nil, nil, nil)
    }

    public func fetch(query: String = "", limit: Int = 200) -> [ActionAuditEntry] {
        guard ensureOpen() else { return [] }
        let safeLimit = max(1, min(limit, Self.maxEntries))
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql: String
        if trimmed.isEmpty {
            sql = "SELECT id, ts, app_name, tool_name, action_category, execution_path, approval_decision, outcome, summary FROM action_audit ORDER BY rowid DESC LIMIT ?;"
        } else {
            sql = "SELECT id, ts, app_name, tool_name, action_category, execution_path, approval_decision, outcome, summary FROM action_audit WHERE app_name LIKE ? OR tool_name LIKE ? OR outcome LIKE ? OR summary LIKE ? ORDER BY rowid DESC LIMIT ?;"
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        if trimmed.isEmpty {
            sqlite3_bind_int(stmt, 1, Int32(safeLimit))
        } else {
            let pattern = "%\(trimmed)%"
            sqlite3_bind_text(stmt, 1, pattern, -1, SQLITE_TRANSIENT_AUDIT)
            sqlite3_bind_text(stmt, 2, pattern, -1, SQLITE_TRANSIENT_AUDIT)
            sqlite3_bind_text(stmt, 3, pattern, -1, SQLITE_TRANSIENT_AUDIT)
            sqlite3_bind_text(stmt, 4, pattern, -1, SQLITE_TRANSIENT_AUDIT)
            sqlite3_bind_int(stmt, 5, Int32(safeLimit))
        }
        var results: [ActionAuditEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let col: (Int32) -> String = { idx in
                guard let c = sqlite3_column_text(stmt, idx) else { return "" }
                return String(cString: c)
            }
            results.append(ActionAuditEntry(
                id: col(0),
                timestamp: ISO8601DateFormatter().date(from: col(1)) ?? Date(),
                appName: col(2),
                toolName: col(3),
                actionCategory: col(4),
                executionPath: col(5),
                approvalDecision: col(6),
                outcome: col(7),
                sanitizedSummary: col(8)
            ))
        }
        return results
    }

    public func clear() {
        guard ensureOpen() else { return }
        sqlite3_exec(db, "DELETE FROM action_audit;", nil, nil, nil)
    }

    public func exportJSON() -> String {
        let entries = fetch(limit: Self.maxEntries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(entries),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private func ensureOpen() -> Bool {
        if db != nil { return true }
        let dir = dbURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let opened = handle else {
            if let handle { sqlite3_close(handle) }
            return false
        }
        db = opened
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path)
        sqlite3_exec(opened, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(opened, """
        CREATE TABLE IF NOT EXISTS action_audit (
            id TEXT PRIMARY KEY,
            ts TEXT NOT NULL,
            app_name TEXT NOT NULL,
            tool_name TEXT NOT NULL,
            action_category TEXT NOT NULL,
            execution_path TEXT NOT NULL,
            approval_decision TEXT NOT NULL,
            outcome TEXT NOT NULL,
            summary TEXT NOT NULL
        );
        """, nil, nil, nil)
        return true
    }
}
