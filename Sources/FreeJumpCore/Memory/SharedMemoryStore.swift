import Darwin
import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum MemoryScope: String, Codable, CaseIterable, Sendable {
    case global
    case app
    case workspace
}

public enum MemoryKind: String, Codable, CaseIterable, Sendable {
    case tip
    case shortcut
    case fact
    case customInstruction = "custom_instruction"
}

public enum MemorySource: String, Codable, CaseIterable, Sendable {
    case user
    case agent
    case learned
}

public enum MemoryApprovalStatus: String, Codable, CaseIterable, Sendable {
    case active
    case pending
}

public enum AppHintState: String, Codable, CaseIterable, Sendable {
    case none
    case offered
    case suppressed
}

public struct MemoryEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let scope: MemoryScope
    public let scopeKey: String
    public let appName: String?
    public let kind: MemoryKind
    public var text: String
    public let sourceBackend: String
    public let source: MemorySource
    public var status: MemoryApprovalStatus
    public let createdAt: Date
    public var updatedAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int
    public var pinned: Bool
    public var deletedAt: Date?

    public init(
        id: String = UUID().uuidString.lowercased(),
        scope: MemoryScope,
        scopeKey: String,
        appName: String? = nil,
        kind: MemoryKind,
        text: String,
        sourceBackend: String,
        source: MemorySource,
        status: MemoryApprovalStatus = .active,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil,
        useCount: Int = 0,
        pinned: Bool = false,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.scope = scope
        self.scopeKey = scopeKey
        self.appName = appName
        self.kind = kind
        self.text = text
        self.sourceBackend = sourceBackend
        self.source = source
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
        self.pinned = pinned
        self.deletedAt = deletedAt
    }
}

public struct AppSeenRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String { appKey }
    public let appKey: String
    public var appName: String
    public var bundleID: String?
    public let firstSeenAt: Date
    public var lastSeenAt: Date
    public var seenCount: Int
    public var tipCount: Int
    public var hintState: AppHintState
    public var lastHintAt: Date?

    public init(
        appKey: String,
        appName: String,
        bundleID: String?,
        firstSeenAt: Date,
        lastSeenAt: Date,
        seenCount: Int,
        tipCount: Int,
        hintState: AppHintState,
        lastHintAt: Date?
    ) {
        self.appKey = appKey
        self.appName = appName
        self.bundleID = bundleID
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.seenCount = seenCount
        self.tipCount = tipCount
        self.hintState = hintState
        self.lastHintAt = lastHintAt
    }
}

public struct MemorySearchResult: Equatable, Sendable {
    public let entry: MemoryEntry
    public let score: Double

    public init(entry: MemoryEntry, score: Double) {
        self.entry = entry
        self.score = score
    }
}

public enum TimeOfDayBucket: String, Codable, CaseIterable, Sendable {
    case morning
    case afternoon
    case evening
    case night

    public static func from(date: Date, calendar: Calendar = .current) -> TimeOfDayBucket {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5..<12: return .morning
        case 12..<18: return .afternoon
        case 18..<23: return .evening
        default: return .night
        }
    }

    public var displayName: String {
        switch self {
        case .morning: return "Morning"
        case .afternoon: return "Afternoon"
        case .evening: return "Evening"
        case .night: return "Night"
        }
    }
}

public struct SessionEpisode: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let sessionID: String
    public let prompt: String
    public let outcomeSummary: String
    public let apps: [String]
    public let tools: [String]
    public let stepCount: Int
    public let succeeded: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        sessionID: String,
        prompt: String,
        outcomeSummary: String,
        apps: [String] = [],
        tools: [String] = [],
        stepCount: Int = 1,
        succeeded: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sessionID = sessionID
        self.prompt = prompt
        self.outcomeSummary = outcomeSummary
        self.apps = apps
        self.tools = tools
        self.stepCount = max(1, stepCount)
        self.succeeded = succeeded
        self.createdAt = createdAt
    }
}

public struct EpisodicSearchResult: Equatable, Sendable {
    public let episode: SessionEpisode
    public let score: Double

    public init(episode: SessionEpisode, score: Double) {
        self.episode = episode
        self.score = score
    }
}

public struct AppRoutineStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(appKey)|\(bucket.rawValue)" }
    public let appKey: String
    public let appName: String
    public let bundleID: String?
    public let bucket: TimeOfDayBucket
    public let count: Int
    public let lastAt: Date

    public init(appKey: String, appName: String, bundleID: String?, bucket: TimeOfDayBucket, count: Int, lastAt: Date) {
        self.appKey = appKey
        self.appName = appName
        self.bundleID = bundleID
        self.bucket = bucket
        self.count = count
        self.lastAt = lastAt
    }
}

public struct AppTransitionStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(fromAppKey)->\(toAppKey)" }
    public let fromAppKey: String
    public let fromAppName: String
    public let toAppKey: String
    public let toAppName: String
    public let count: Int
    public let lastAt: Date

    public init(fromAppKey: String, fromAppName: String, toAppKey: String, toAppName: String, count: Int, lastAt: Date) {
        self.fromAppKey = fromAppKey
        self.fromAppName = fromAppName
        self.toAppKey = toAppKey
        self.toAppName = toAppName
        self.count = count
        self.lastAt = lastAt
    }
}

public struct SharedMemoryInsertOutcome: Equatable, Sendable {
    public let entry: MemoryEntry
    public let isDuplicate: Bool
}

public enum SharedMemoryStoreError: Error, Equatable, Sendable {
    case openFailed(Int32, String)
    case queryFailed(Int32, String)
    case busy
    case notFound
}

private struct LegacyAppMemoryRecord: Codable {
    let appKey: String
    let appName: String
    let tips: [String]?
    let successfulShortcuts: [String]?
    let updatedAt: Date?
}

/// Shared SQLite memory store using system `libsqlite3` (zero third-party dependencies).
/// Supports WAL journaling, FTS5 with LIKE fallback, forward-only `user_version` migrations,
/// canonical app-key aliasing, corruption quarantine, 0600 file permissions, and idempotent v1 JSON import.
public actor SharedMemoryStore {
    public static let shared = SharedMemoryStore()

    public let databaseURL: URL
    public let legacyJSONURL: URL

    private var db: OpaquePointer?
    private var opened = false
    public private(set) var fts5Available = false
    public private(set) var corruptionWarning: String?
    public private(set) var migratedLegacyCount = 0
    public private(set) var dbTouchCounter = 0

    public init(databaseURL: URL? = nil, legacyJSONURL: URL? = nil) {
        let baseDir: URL = {
            if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                return appSupport.appendingPathComponent("FreeJump", isDirectory: true)
            }
            return URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/FreeJump", isDirectory: true)
        }()
        let dbURL = databaseURL ?? baseDir.appendingPathComponent("memory.sqlite")
        self.databaseURL = dbURL
        self.legacyJSONURL = legacyJSONURL ?? dbURL.deletingLastPathComponent().appendingPathComponent("app-memory.json")
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    public static func normalizeNameKey(_ appName: String) -> String {
        appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func normalizeBundleKey(_ bundleIdentifier: String?) -> String? {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public static func canonicalKeySync(appName: String, bundleIdentifier: String?) -> String {
        if let bid = normalizeBundleKey(bundleIdentifier) {
            return bid
        }
        if let skill = BuiltInAppSkillRegistry.skill(forAppName: appName, bundleIdentifier: nil),
           let skillBid = skill.bundleIdentifiers.first?.lowercased(), !skillBid.isEmpty {
            return skillBid
        }
        return normalizeNameKey(appName)
    }

    // MARK: - Open, Quarantine, Migrate

    public func ensureOpen() throws {
        if opened, db != nil { return }
        try openAndPrepare()
    }

    public func resetTouchCounterForTesting() {
        dbTouchCounter = 0
    }

    private func openAndPrepare() throws {
        let fm = FileManager.default
        let dir = databaseURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(dir.path, 0o700)

        var handle = try openRawConnection()

        // Verify database integrity on open; quarantine corrupt files rather than silently deleting.
        let integrityOK = checkIntegrity(handle)
        if !integrityOK {
            sqlite3_close_v2(handle)
            quarantineCorruptFiles()
            handle = try openRawConnection()
        }

        self.db = handle
        self.opened = true

        _ = execSimple(handle, "PRAGMA busy_timeout=5000;")
        _ = execSimple(handle, "PRAGMA foreign_keys=ON;")
        _ = execSimple(handle, "PRAGMA journal_mode=WAL;")
        _ = execSimple(handle, "PRAGMA synchronous=NORMAL;")
        enforceFilePermissions()

        self.fts5Available = probeFTS5(handle)
        try migrateSchemaIfNeeded(handle)
        try migrateLegacyJSONIfNeeded(handle)
        enforceFilePermissions()
    }

    private func openRawConnection() throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let openedHandle = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let handle { sqlite3_close_v2(handle) }
            if rc == SQLITE_CORRUPT || rc == SQLITE_NOTADB {
                quarantineCorruptFiles()
                var retryHandle: OpaquePointer?
                let rc2 = sqlite3_open_v2(databaseURL.path, &retryHandle, flags, nil)
                guard rc2 == SQLITE_OK, let valid = retryHandle else {
                    let msg2 = retryHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "retry failed"
                    if let retryHandle { sqlite3_close_v2(retryHandle) }
                    throw SharedMemoryStoreError.openFailed(rc2, msg2)
                }
                _ = chmod(databaseURL.path, 0o600)
                return valid
            }
            throw SharedMemoryStoreError.openFailed(rc, msg)
        }
        _ = chmod(databaseURL.path, 0o600)
        return openedHandle
    }

    private func checkIntegrity(_ handle: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, "PRAGMA quick_check(1);", -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        let stepRC = sqlite3_step(stmt)
        guard stepRC == SQLITE_ROW else { return false }
        guard let cStr = sqlite3_column_text(stmt, 0) else { return false }
        return String(cString: cStr).lowercased() == "ok"
    }

    private func quarantineCorruptFiles() {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = "\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6).lowercased())"
        let baseName = databaseURL.lastPathComponent
        let quarantineURL = databaseURL.deletingLastPathComponent().appendingPathComponent("\(baseName).corrupt-\(stamp)")
        if fm.fileExists(atPath: databaseURL.path) {
            try? fm.moveItem(at: databaseURL, to: quarantineURL)
        }
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: databaseURL.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.moveItem(at: sidecar, to: URL(fileURLWithPath: quarantineURL.path + suffix))
            }
        }
        corruptionWarning = "Corrupt memory database moved to \(quarantineURL.lastPathComponent). A fresh database was created."
    }

    private func probeFTS5(_ handle: OpaquePointer) -> Bool {
        let okCreate = execSimple(handle, "CREATE VIRTUAL TABLE IF NOT EXISTS _fj_fts5_probe USING fts5(x);")
        if okCreate {
            _ = execSimple(handle, "DROP TABLE IF EXISTS _fj_fts5_probe;")
            return true
        }
        return false
    }

    private func migrateSchemaIfNeeded(_ handle: OpaquePointer) throws {
        var currentVersion = queryUserVersion(handle)
        if currentVersion < 1 {
            try runInTransaction(handle) {
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS memory_entry (
                        id TEXT PRIMARY KEY,
                        scope TEXT NOT NULL,
                        scope_key TEXT NOT NULL,
                        app_name TEXT,
                        kind TEXT NOT NULL,
                        text TEXT NOT NULL,
                        source_backend TEXT NOT NULL,
                        source TEXT NOT NULL,
                        status TEXT NOT NULL DEFAULT 'active',
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL,
                        last_used_at REAL,
                        use_count INTEGER NOT NULL DEFAULT 0,
                        pinned INTEGER NOT NULL DEFAULT 0,
                        deleted_at REAL
                    );
                    """)
                try execChecked(handle, """
                    CREATE INDEX IF NOT EXISTS idx_memory_entry_scope_key
                    ON memory_entry(scope, scope_key, status, deleted_at);
                    """)
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS app_alias (
                        alias_key TEXT PRIMARY KEY,
                        canonical_key TEXT NOT NULL,
                        updated_at REAL NOT NULL
                    );
                    """)
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS app_seen (
                        app_key TEXT PRIMARY KEY,
                        app_name TEXT NOT NULL,
                        bundle_id TEXT,
                        first_seen_at REAL NOT NULL,
                        last_seen_at REAL NOT NULL,
                        seen_count INTEGER NOT NULL DEFAULT 0,
                        tip_count INTEGER NOT NULL DEFAULT 0,
                        hint_state TEXT NOT NULL DEFAULT 'none',
                        last_hint_at REAL
                    );
                    """)
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS memory_meta (
                        key TEXT PRIMARY KEY,
                        value TEXT NOT NULL
                    );
                    """)
                if fts5Available {
                    try execChecked(handle, """
                        CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts
                        USING fts5(text, entry_id UNINDEXED, tokenize='unicode61 remove_diacritics 2');
                        """)
                }
                try execChecked(handle, "PRAGMA user_version = 1;")
            }
            currentVersion = 1
        }
        if currentVersion < 2 {
            try runInTransaction(handle) {
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS session_episode (
                        id TEXT PRIMARY KEY,
                        session_id TEXT NOT NULL,
                        prompt TEXT NOT NULL,
                        outcome_summary TEXT NOT NULL,
                        apps_csv TEXT NOT NULL DEFAULT '',
                        tools_csv TEXT NOT NULL DEFAULT '',
                        step_count INTEGER NOT NULL DEFAULT 1,
                        succeeded INTEGER NOT NULL DEFAULT 1,
                        created_at REAL NOT NULL
                    );
                    """)
                try execChecked(handle, """
                    CREATE INDEX IF NOT EXISTS idx_session_episode_created
                    ON session_episode(created_at DESC);
                    """)
                if fts5Available {
                    try execChecked(handle, """
                        CREATE VIRTUAL TABLE IF NOT EXISTS session_episode_fts
                        USING fts5(prompt, outcome_summary, apps_csv, episode_id UNINDEXED, tokenize='unicode61 remove_diacritics 2');
                        """)
                }
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS app_routine_bucket (
                        app_key TEXT NOT NULL,
                        bucket TEXT NOT NULL,
                        app_name TEXT NOT NULL,
                        bundle_id TEXT,
                        count INTEGER NOT NULL DEFAULT 1,
                        last_at REAL NOT NULL,
                        PRIMARY KEY (app_key, bucket)
                    );
                    """)
                try execChecked(handle, """
                    CREATE TABLE IF NOT EXISTS app_transition (
                        from_app_key TEXT NOT NULL,
                        to_app_key TEXT NOT NULL,
                        from_app_name TEXT NOT NULL,
                        to_app_name TEXT NOT NULL,
                        count INTEGER NOT NULL DEFAULT 1,
                        last_at REAL NOT NULL,
                        PRIMARY KEY (from_app_key, to_app_key)
                    );
                    """)
                try execChecked(handle, "PRAGMA user_version = 2;")
            }
        }
    }

    private func migrateLegacyJSONIfNeeded(_ handle: OpaquePointer) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyJSONURL.path) else { return }
        if readMeta(handle, key: "v1_migrated") == "1" {
            return
        }
        guard let data = try? Data(contentsOf: legacyJSONURL) else { return }
        let decoder = JSONDecoder()
        guard let legacyRecords = try? decoder.decode([String: LegacyAppMemoryRecord].self, from: data) else {
            return
        }

        var imported = 0
        try runInTransaction(handle) {
            for (_, rec) in legacyRecords.sorted(by: { $0.key < $1.key }) {
                let rawKey = rec.appKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isBundle = rawKey.contains(".")
                let canonical = resolveCanonicalKeyLocked(
                    handle,
                    appName: rec.appName,
                    bundleIdentifier: isBundle ? rawKey : nil
                )
                guard !canonical.isEmpty else { continue }
                let ts = rec.updatedAt ?? Date()

                for tip in rec.tips ?? [] {
                    let clean = tip.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { continue }
                    let outcome = try insertOrDeduplicateLocked(
                        handle,
                        scope: .app,
                        scopeKey: canonical,
                        appName: rec.appName,
                        kind: .tip,
                        text: clean,
                        sourceBackend: "fast-gui",
                        source: .learned,
                        status: .active,
                        pinned: false,
                        now: ts
                    )
                    if !outcome.isDuplicate { imported += 1 }
                }
                for sc in rec.successfulShortcuts ?? [] {
                    let clean = sc.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !clean.isEmpty else { continue }
                    let outcome = try insertOrDeduplicateLocked(
                        handle,
                        scope: .app,
                        scopeKey: canonical,
                        appName: rec.appName,
                        kind: .shortcut,
                        text: clean,
                        sourceBackend: "fast-gui",
                        source: .learned,
                        status: .active,
                        pinned: false,
                        now: ts
                    )
                    if !outcome.isDuplicate { imported += 1 }
                }
                try refreshAppTipCountLocked(handle, appKey: canonical)
            }
            try setMetaLocked(handle, key: "v1_migrated", value: "1")
        }

        migratedLegacyCount = imported
        let migratedURL = legacyJSONURL.appendingPathExtension("migrated")
        if fm.fileExists(atPath: migratedURL.path) {
            try? fm.removeItem(at: migratedURL)
        }
        try? fm.moveItem(at: legacyJSONURL, to: migratedURL)
    }

    public func enforceFilePermissions() {
        for suffix in ["", "-wal", "-shm"] {
            let path = databaseURL.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                _ = chmod(path, 0o600)
            }
        }
    }

    // MARK: - Public Store APIs

    public func resolveCanonicalAppKey(appName: String, bundleIdentifier: String?) throws -> String {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let key = try runInTransaction(db) {
            resolveCanonicalKeyLocked(db, appName: appName, bundleIdentifier: bundleIdentifier)
        }
        enforceFilePermissions()
        return key
    }

    @discardableResult
    public func insertOrDeduplicate(
        scope: MemoryScope,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        scopeKeyOverride: String? = nil,
        kind: MemoryKind,
        text: String,
        sourceBackend: String,
        source: MemorySource,
        status: MemoryApprovalStatus = .active,
        pinned: Bool = false,
        now: Date = Date()
    ) throws -> SharedMemoryInsertOutcome {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let result = try runInTransaction(db) {
            let key: String
            switch scope {
            case .global:
                key = "global"
            case .workspace:
                key = scopeKeyOverride ?? "workspace"
            case .app:
                if let scopeKeyOverride, !scopeKeyOverride.isEmpty {
                    key = resolveCanonicalKeyLocked(db, appName: appName ?? scopeKeyOverride, bundleIdentifier: bundleIdentifier ?? (scopeKeyOverride.contains(".") ? scopeKeyOverride : nil))
                } else {
                    key = resolveCanonicalKeyLocked(db, appName: appName ?? "", bundleIdentifier: bundleIdentifier)
                }
            }
            let outcome = try insertOrDeduplicateLocked(
                db,
                scope: scope,
                scopeKey: key,
                appName: scope == .app ? appName : nil,
                kind: kind,
                text: text,
                sourceBackend: sourceBackend,
                source: source,
                status: status,
                pinned: pinned,
                now: now
            )
            if scope == .app && status == .active {
                try refreshAppTipCountLocked(db, appKey: key)
            }
            return outcome
        }
        enforceFilePermissions()
        return result
    }

    @discardableResult
    public func updateEntryText(id: String, text: String, now: Date = Date()) throws -> MemoryEntry {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let updated = try runInTransaction(db) {
            guard var entry = try fetchEntryByIDLocked(db, id: id) else {
                throw SharedMemoryStoreError.notFound
            }
            entry.text = text
            entry.updatedAt = now
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE memory_entry SET text = ?, updated_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, text)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
            bindText(stmt, 3, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
            try syncFTSLocked(db, entryID: id, text: entry.deletedAt == nil && entry.status == .active ? text : nil)
            return entry
        }
        enforceFilePermissions()
        return updated
    }

    @discardableResult
    public func setPinned(id: String, pinned: Bool, now: Date = Date()) throws -> MemoryEntry {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let updated = try runInTransaction(db) {
            guard var entry = try fetchEntryByIDLocked(db, id: id) else {
                throw SharedMemoryStoreError.notFound
            }
            entry.pinned = pinned
            entry.updatedAt = now
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE memory_entry SET pinned = ?, updated_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
            bindText(stmt, 3, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
            return entry
        }
        enforceFilePermissions()
        return updated
    }

    @discardableResult
    public func approvePendingEntry(id: String, now: Date = Date()) throws -> MemoryEntry {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let updated = try runInTransaction(db) {
            guard var entry = try fetchEntryByIDLocked(db, id: id) else {
                throw SharedMemoryStoreError.notFound
            }
            entry.status = .active
            entry.updatedAt = now
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE memory_entry SET status = 'active', updated_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
            bindText(stmt, 2, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
            try syncFTSLocked(db, entryID: id, text: entry.deletedAt == nil ? entry.text : nil)
            if entry.scope == .app {
                try refreshAppTipCountLocked(db, appKey: entry.scopeKey)
            }
            return entry
        }
        enforceFilePermissions()
        return updated
    }

    public func softDeleteEntry(id: String, now: Date = Date()) throws {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            let existing = try fetchEntryByIDLocked(db, id: id)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE memory_entry SET deleted_at = ?, updated_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
            bindText(stmt, 3, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
            try syncFTSLocked(db, entryID: id, text: nil)
            if let existing, existing.scope == .app {
                try refreshAppTipCountLocked(db, appKey: existing.scopeKey)
            }
        }
        enforceFilePermissions()
    }

    public func softDeleteAllForApp(appKey: String, now: Date = Date()) throws {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            let ids = try fetchIDsForAppLocked(db, appKey: appKey)
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE memory_entry SET deleted_at = ?, updated_at = ? WHERE scope = 'app' AND scope_key = ? AND deleted_at IS NULL;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
            bindText(stmt, 3, appKey)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
            for id in ids {
                try syncFTSLocked(db, entryID: id, text: nil)
            }
            try refreshAppTipCountLocked(db, appKey: appKey)
        }
        enforceFilePermissions()
    }

    public func forgetEverything() throws {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            try execChecked(db, "DELETE FROM memory_entry;")
            if fts5Available {
                try execChecked(db, "DELETE FROM memory_fts;")
            }
            try execChecked(db, "DELETE FROM app_seen;")
            try execChecked(db, "DELETE FROM app_alias;")
            try execChecked(db, "DELETE FROM session_episode;")
            if fts5Available {
                try execChecked(db, "DELETE FROM session_episode_fts;")
            }
            try execChecked(db, "DELETE FROM app_routine_bucket;")
            try execChecked(db, "DELETE FROM app_transition;")
        }
        enforceFilePermissions()
    }

    public func entry(id: String) throws -> MemoryEntry? {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        return try fetchEntryByIDLocked(db, id: id)
    }

    public func listEntries(
        scope: MemoryScope? = nil,
        scopeKey: String? = nil,
        status: MemoryApprovalStatus? = .active,
        includeDeleted: Bool = false
    ) throws -> [MemoryEntry] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }

        var clauses: [String] = []
        var bindings: [String] = []
        if !includeDeleted {
            clauses.append("deleted_at IS NULL")
        }
        if let scope {
            clauses.append("scope = ?")
            bindings.append(scope.rawValue)
        }
        if let scopeKey {
            clauses.append("scope_key = ?")
            bindings.append(scopeKey)
        }
        if let status {
            clauses.append("status = ?")
            bindings.append(status.rawValue)
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT id, scope, scope_key, app_name, kind, text, source_backend, source, status,
                   created_at, updated_at, last_used_at, use_count, pinned, deleted_at
            FROM memory_entry
            \(whereSQL)
            ORDER BY pinned DESC, COALESCE(last_used_at, updated_at) DESC, use_count DESC, created_at DESC, id ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }
        for (idx, value) in bindings.enumerated() {
            bindText(stmt, Int32(idx + 1), value)
        }
        var out: [MemoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(decodeEntry(stmt))
        }
        return out
    }

    public func lastUserSavedEntry() throws -> MemoryEntry? {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let sql = """
            SELECT id, scope, scope_key, app_name, kind, text, source_backend, source, status,
                   created_at, updated_at, last_used_at, use_count, pinned, deleted_at
            FROM memory_entry
            WHERE source = 'user' AND deleted_at IS NULL AND status = 'active'
            ORDER BY created_at DESC, id DESC
            LIMIT 1;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeEntry(stmt)
    }

    public func searchEntries(
        query: String,
        scopes: [MemoryScope] = [.global, .app],
        appKey: String? = nil,
        status: MemoryApprovalStatus = .active,
        limit: Int = 50
    ) throws -> [MemorySearchResult] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let allowedScopes = scopes.filter { $0 != .workspace }
        guard !allowedScopes.isEmpty else { return [] }

        let allCandidates = try fetchScopedCandidatesLocked(db, scopes: allowedScopes, appKey: appKey, status: status)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return allCandidates.prefix(limit).map { MemorySearchResult(entry: $0, score: 0) }
        }

        var scores: [String: Double] = [:]
        if fts5Available, let ftsQuery = Self.buildFTSQuery(from: trimmed) {
            let sql = "SELECT entry_id, -bm25(memory_fts) AS rank FROM memory_fts WHERE memory_fts MATCH ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, ftsQuery)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cID = sqlite3_column_text(stmt, 0) {
                        let id = String(cString: cID)
                        let rank = sqlite3_column_double(stmt, 1)
                        scores[id] = max(0.01, rank)
                    }
                }
            }
        }

        // LIKE / token overlap fallback (handles substrings, diacritics, and non-FTS builds).
        if scores.isEmpty {
            let loweredTokens = Self.searchTokens(from: trimmed)
            for entry in allCandidates {
                let hay = entry.text.lowercased()
                let appHay = (entry.appName ?? entry.scopeKey).lowercased()
                var hits = 0.0
                for tok in loweredTokens where hay.contains(tok) || appHay.contains(tok) {
                    hits += 1.0
                }
                if hits > 0 {
                    scores[entry.id] = hits
                }
            }
        }

        let matched = allCandidates.compactMap { entry -> MemorySearchResult? in
            guard let score = scores[entry.id] else { return nil }
            return MemorySearchResult(entry: entry, score: score)
        }
        return Array(matched.sorted { lhs, rhs in
            if lhs.entry.pinned != rhs.entry.pinned { return lhs.entry.pinned }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lTime = max(lhs.entry.lastUsedAt ?? .distantPast, lhs.entry.updatedAt)
            let rTime = max(rhs.entry.lastUsedAt ?? .distantPast, rhs.entry.updatedAt)
            if lTime != rTime { return lTime > rTime }
            if lhs.entry.useCount != rhs.entry.useCount { return lhs.entry.useCount > rhs.entry.useCount }
            if lhs.entry.createdAt != rhs.entry.createdAt { return lhs.entry.createdAt > rhs.entry.createdAt }
            return lhs.entry.id < rhs.entry.id
        }.prefix(limit))
    }

    public func markEntriesUsed(ids: [String], at now: Date = Date()) throws {
        guard !ids.isEmpty else { return }
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE memory_entry SET last_used_at = ?, use_count = use_count + 1 WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            for id in ids {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
                bindText(stmt, 2, id)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
            }
        }
        enforceFilePermissions()
    }

    // MARK: - app_seen

    @discardableResult
    public func upsertAppSeen(appName: String, bundleIdentifier: String?, at now: Date = Date()) throws -> AppSeenRecord {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let record = try runInTransaction(db) {
            let key = resolveCanonicalKeyLocked(db, appName: appName, bundleIdentifier: bundleIdentifier)
            let normalizedBundle = Self.normalizeBundleKey(bundleIdentifier) ?? (key.contains(".") ? key : nil)
            let existing = try fetchAppSeenLocked(db, appKey: key)
            let displayName = appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (existing?.appName ?? key)
                : appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, """
                    UPDATE app_seen
                    SET app_name = ?, bundle_id = COALESCE(?, bundle_id), last_seen_at = ?, seen_count = seen_count + 1
                    WHERE app_key = ?;
                    """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw lastError(db)
                }
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, displayName)
                bindOptionalText(stmt, 2, normalizedBundle)
                sqlite3_bind_double(stmt, 3, now.timeIntervalSince1970)
                bindText(stmt, 4, key)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
                try refreshAppTipCountLocked(db, appKey: key)
                return try fetchAppSeenLocked(db, appKey: key) ?? existing
            } else {
                let tipCount = try countActiveAppTipsLocked(db, appKey: key)
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, """
                    INSERT INTO app_seen(app_key, app_name, bundle_id, first_seen_at, last_seen_at, seen_count, tip_count, hint_state, last_hint_at)
                    VALUES (?, ?, ?, ?, ?, 1, ?, 'none', NULL);
                    """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw lastError(db)
                }
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, key)
                bindText(stmt, 2, displayName)
                bindOptionalText(stmt, 3, normalizedBundle)
                sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 5, now.timeIntervalSince1970)
                sqlite3_bind_int(stmt, 6, Int32(tipCount))
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
                return AppSeenRecord(
                    appKey: key,
                    appName: displayName,
                    bundleID: normalizedBundle,
                    firstSeenAt: now,
                    lastSeenAt: now,
                    seenCount: 1,
                    tipCount: tipCount,
                    hintState: .none,
                    lastHintAt: nil
                )
            }
        }
        enforceFilePermissions()
        return record
    }

    public func setAppHintState(appKey: String, state: AppHintState, appName: String? = nil, at now: Date = Date()) throws {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            if try fetchAppSeenLocked(db, appKey: appKey) == nil {
                var ins: OpaquePointer?
                guard sqlite3_prepare_v2(db, """
                    INSERT INTO app_seen(app_key, app_name, bundle_id, first_seen_at, last_seen_at, seen_count, tip_count, hint_state, last_hint_at)
                    VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?);
                    """, -1, &ins, nil) == SQLITE_OK, let ins else {
                    throw lastError(db)
                }
                defer { sqlite3_finalize(ins) }
                bindText(ins, 1, appKey)
                bindText(ins, 2, appName ?? appKey)
                bindOptionalText(ins, 3, appKey.contains(".") ? appKey : nil)
                sqlite3_bind_double(ins, 4, now.timeIntervalSince1970)
                sqlite3_bind_double(ins, 5, now.timeIntervalSince1970)
                bindText(ins, 6, state.rawValue)
                if state == .offered {
                    sqlite3_bind_double(ins, 7, now.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(ins, 7)
                }
                guard sqlite3_step(ins) == SQLITE_DONE else { throw lastError(db) }
                return
            }
            var stmt: OpaquePointer?
            let sql = state == .offered
                ? "UPDATE app_seen SET hint_state = ?, last_hint_at = ? WHERE app_key = ?;"
                : "UPDATE app_seen SET hint_state = ? WHERE app_key = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, state.rawValue)
            if state == .offered {
                sqlite3_bind_double(stmt, 2, now.timeIntervalSince1970)
                bindText(stmt, 3, appKey)
            } else {
                bindText(stmt, 2, appKey)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
        }
        enforceFilePermissions()
    }

    public static let excludedFrequentAppKeys: Set<String> = [
        "agent desktop", "fixture", "freejump", "freejumpfixture",
        "io.github.niko0xdev.freejump", "loginwindow", "spotlight",
        "windowserver", "dock", "systemuiserver", "usernotificationcenter"
    ]

    public func listAppSeen() throws -> [AppSeenRecord] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let sql = """
            SELECT app_key, app_name, bundle_id, first_seen_at, last_seen_at, seen_count, tip_count, hint_state, last_hint_at
            FROM app_seen
            ORDER BY last_seen_at DESC, app_key ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }
        var out: [AppSeenRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(decodeAppSeen(stmt))
        }
        return out
    }

    /// Returns the user's most frequently used non-blocked, non-internal workspace apps
    /// ranked deterministically by usage count, recency, and canonical key.
    public func topFrequentApps(limit: Int = 6, minSeenCount: Int = 2) throws -> [AppSeenRecord] {
        let all = try listAppSeen()
        let filtered = all.filter { rec in
            guard rec.seenCount >= minSeenCount else { return false }
            let keyLower = rec.appKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let nameLower = rec.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !keyLower.isEmpty, !nameLower.isEmpty else { return false }
            if Self.excludedFrequentAppKeys.contains(keyLower) || Self.excludedFrequentAppKeys.contains(nameLower) {
                return false
            }
            if let bid = rec.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               Self.excludedFrequentAppKeys.contains(bid) {
                return false
            }
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: rec.bundleID, appName: rec.appName) {
                return false
            }
            return true
        }
        let sorted = filtered.sorted { lhs, rhs in
            if lhs.seenCount != rhs.seenCount { return lhs.seenCount > rhs.seenCount }
            if lhs.lastSeenAt != rhs.lastSeenAt { return lhs.lastSeenAt > rhs.lastSeenAt }
            return lhs.appKey < rhs.appKey
        }
        return Array(sorted.prefix(max(1, limit)))
    }

    public func importAppSeenRecord(_ record: AppSeenRecord) throws {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                INSERT OR IGNORE INTO app_seen(app_key, app_name, bundle_id, first_seen_at, last_seen_at, seen_count, tip_count, hint_state, last_hint_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, record.appKey)
            bindText(stmt, 2, record.appName)
            bindOptionalText(stmt, 3, record.bundleID)
            sqlite3_bind_double(stmt, 4, record.firstSeenAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, record.lastSeenAt.timeIntervalSince1970)
            sqlite3_bind_int(stmt, 6, Int32(record.seenCount))
            sqlite3_bind_int(stmt, 7, Int32(record.tipCount))
            bindText(stmt, 8, record.hintState.rawValue)
            if let lastHint = record.lastHintAt {
                sqlite3_bind_double(stmt, 9, lastHint.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 9)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }
        }
        enforceFilePermissions()
    }

    // MARK: - Episodic Memory (Schema v2)

    @discardableResult
    public func recordEpisode(
        sessionID: String,
        prompt: String,
        outcomeSummary: String,
        apps: [String] = [],
        tools: [String] = [],
        stepCount: Int = 1,
        succeeded: Bool = true,
        activeSecret: String = "",
        at: Date = Date()
    ) throws -> SessionEpisode {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }

        let (piiRedactedPrompt, _) = MemoryWriteGuard.redactSensitive(prompt, activeSecret: activeSecret)
        let safePrompt = String(
            MemoryWriteGuard.stripControlAndBidi(
                VaultValueRedactor.shared.redact(
                    SecretRedactor.redact(SecretRedactor.redactPatterns(piiRedactedPrompt), secret: activeSecret)
                )
            ).prefix(240)
        )
        let (piiRedactedOutcome, _) = MemoryWriteGuard.redactSensitive(outcomeSummary, activeSecret: activeSecret)
        let safeOutcome = String(
            MemoryWriteGuard.stripControlAndBidi(
                VaultValueRedactor.shared.redact(
                    SecretRedactor.redact(SecretRedactor.redactPatterns(piiRedactedOutcome), secret: activeSecret)
                )
            ).prefix(480)
        )
        let cleanApps = Array(Set(
            apps
                .map { MemoryWriteGuard.stripControlAndBidi($0) }
                .filter { !$0.isEmpty && !Self.excludedFrequentAppKeys.contains($0.lowercased()) && !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: $0) }
        )).sorted()
        let cleanTools = Array(Set(
            tools
                .map { MemoryWriteGuard.stripControlAndBidi($0) }
                .filter { !$0.isEmpty }
        )).sorted()
        let episode = SessionEpisode(
            id: UUID().uuidString.lowercased(),
            sessionID: String(MemoryWriteGuard.stripControlAndBidi(sessionID).prefix(80)),
            prompt: safePrompt,
            outcomeSummary: safeOutcome,
            apps: cleanApps,
            tools: cleanTools,
            stepCount: max(1, stepCount),
            succeeded: succeeded,
            createdAt: at
        )
        let appsCSV = cleanApps.joined(separator: ", ")
        let toolsCSV = cleanTools.joined(separator: ", ")

        try runInTransaction(db) {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                INSERT INTO session_episode(id, session_id, prompt, outcome_summary, apps_csv, tools_csv, step_count, succeeded, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, episode.id)
            bindText(stmt, 2, episode.sessionID)
            bindText(stmt, 3, episode.prompt)
            bindText(stmt, 4, episode.outcomeSummary)
            bindText(stmt, 5, appsCSV)
            bindText(stmt, 6, toolsCSV)
            sqlite3_bind_int(stmt, 7, Int32(episode.stepCount))
            sqlite3_bind_int(stmt, 8, episode.succeeded ? 1 : 0)
            sqlite3_bind_double(stmt, 9, episode.createdAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }

            if fts5Available {
                var ftsStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, """
                    INSERT INTO session_episode_fts(prompt, outcome_summary, apps_csv, episode_id)
                    VALUES (?, ?, ?, ?);
                    """, -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt else {
                    throw lastError(db)
                }
                defer { sqlite3_finalize(ftsStmt) }
                bindText(ftsStmt, 1, episode.prompt)
                bindText(ftsStmt, 2, episode.outcomeSummary)
                bindText(ftsStmt, 3, appsCSV)
                bindText(ftsStmt, 4, episode.id)
                guard sqlite3_step(ftsStmt) == SQLITE_DONE else { throw lastError(db) }
            }

            // Retain only latest 500 episodes.
            var oldIDs: [String] = []
            var oldStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT id FROM session_episode ORDER BY created_at DESC LIMIT -1 OFFSET 500;", -1, &oldStmt, nil) == SQLITE_OK, let oldStmt {
                defer { sqlite3_finalize(oldStmt) }
                while sqlite3_step(oldStmt) == SQLITE_ROW {
                    if let cID = sqlite3_column_text(oldStmt, 0) {
                        oldIDs.append(String(cString: cID))
                    }
                }
            }
            for oldID in oldIDs {
                try deleteEpisodeLocked(db, id: oldID)
            }
        }
        enforceFilePermissions()
        return episode
    }

    public func listRecentEpisodes(limit: Int = 20) throws -> [SessionEpisode] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let safeLimit = max(1, min(limit, 200))
        let sql = """
            SELECT id, session_id, prompt, outcome_summary, apps_csv, tools_csv, step_count, succeeded, created_at
            FROM session_episode
            ORDER BY created_at DESC, id ASC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(safeLimit))
        var out: [SessionEpisode] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(decodeEpisode(stmt))
        }
        return out
    }

    public func deleteEpisode(id: String) throws {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        try runInTransaction(db) {
            try deleteEpisodeLocked(db, id: id)
        }
        enforceFilePermissions()
    }

    public func searchEpisodes(query: String, limit: Int = 5) throws -> [EpisodicSearchResult] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let safeLimit = max(1, min(limit, 50))
        let candidates = try listRecentEpisodes(limit: 200)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !candidates.isEmpty else {
            return candidates.prefix(safeLimit).map { EpisodicSearchResult(episode: $0, score: 0) }
        }

        var scores: [String: Double] = [:]
        if fts5Available, let ftsQuery = Self.buildFTSQuery(from: trimmed) {
            let sql = "SELECT episode_id, -bm25(session_episode_fts) AS rank FROM session_episode_fts WHERE session_episode_fts MATCH ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, ftsQuery)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cID = sqlite3_column_text(stmt, 0) {
                        scores[String(cString: cID)] = max(0.01, sqlite3_column_double(stmt, 1))
                    }
                }
            }
        }
        if scores.isEmpty {
            let tokens = Self.searchTokens(from: trimmed)
            for ep in candidates {
                let hay = (ep.prompt + " " + ep.outcomeSummary + " " + ep.apps.joined(separator: " ")).lowercased()
                var hits = 0.0
                for tok in tokens where hay.contains(tok) { hits += 1.0 }
                if hits > 0 { scores[ep.id] = hits }
            }
        }
        return candidates
            .compactMap { ep -> EpisodicSearchResult? in
                guard let score = scores[ep.id] else { return nil }
                return EpisodicSearchResult(episode: ep, score: score)
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.episode.createdAt > rhs.episode.createdAt
            }
            .prefix(safeLimit)
            .map { $0 }
    }

    // MARK: - Behavioral Modeling (Schema v2)

    public func recordAppBehaviorEvent(
        appName: String,
        bundleIdentifier: String?,
        previousAppName: String? = nil,
        previousBundleIdentifier: String? = nil,
        at: Date = Date(),
        calendar: Calendar = .current
    ) throws {
        let cleanName = MemoryWriteGuard.stripControlAndBidi(appName)
        guard !cleanName.isEmpty else { return }
        let lowerName = cleanName.lowercased()
        let lowerBid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if Self.excludedFrequentAppKeys.contains(lowerName)
            || (lowerBid.map { Self.excludedFrequentAppKeys.contains($0) } ?? false)
            || WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleIdentifier, appName: cleanName) {
            return
        }

        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let bucket = TimeOfDayBucket.from(date: at, calendar: calendar)
        let ts = at.timeIntervalSince1970

        try runInTransaction(db) {
            let appKey = resolveCanonicalKeyLocked(db, appName: cleanName, bundleIdentifier: bundleIdentifier)
            guard !appKey.isEmpty, !Self.excludedFrequentAppKeys.contains(appKey) else { return }

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                INSERT INTO app_routine_bucket(app_key, bucket, app_name, bundle_id, count, last_at)
                VALUES (?, ?, ?, ?, 1, ?)
                ON CONFLICT(app_key, bucket) DO UPDATE SET
                    app_name = excluded.app_name,
                    bundle_id = COALESCE(excluded.bundle_id, app_routine_bucket.bundle_id),
                    count = app_routine_bucket.count + 1,
                    last_at = excluded.last_at;
                """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastError(db)
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, appKey)
            bindText(stmt, 2, bucket.rawValue)
            bindText(stmt, 3, cleanName)
            bindOptionalText(stmt, 4, lowerBid)
            sqlite3_bind_double(stmt, 5, ts)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(db) }

            if let prevRaw = previousAppName.map({ MemoryWriteGuard.stripControlAndBidi($0) }),
               !prevRaw.isEmpty,
               !Self.excludedFrequentAppKeys.contains(prevRaw.lowercased()),
               !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: previousBundleIdentifier, appName: prevRaw) {
                let prevKey = resolveCanonicalKeyLocked(db, appName: prevRaw, bundleIdentifier: previousBundleIdentifier)
                if !prevKey.isEmpty && prevKey != appKey && !Self.excludedFrequentAppKeys.contains(prevKey) {
                    var trStmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, """
                        INSERT INTO app_transition(from_app_key, to_app_key, from_app_name, to_app_name, count, last_at)
                        VALUES (?, ?, ?, ?, 1, ?)
                        ON CONFLICT(from_app_key, to_app_key) DO UPDATE SET
                            from_app_name = excluded.from_app_name,
                            to_app_name = excluded.to_app_name,
                            count = app_transition.count + 1,
                            last_at = excluded.last_at;
                        """, -1, &trStmt, nil) == SQLITE_OK, let trStmt else {
                        throw lastError(db)
                    }
                    defer { sqlite3_finalize(trStmt) }
                    bindText(trStmt, 1, prevKey)
                    bindText(trStmt, 2, appKey)
                    bindText(trStmt, 3, prevRaw)
                    bindText(trStmt, 4, cleanName)
                    sqlite3_bind_double(trStmt, 5, ts)
                    guard sqlite3_step(trStmt) == SQLITE_DONE else { throw lastError(db) }
                }
            }
        }
        enforceFilePermissions()
    }

    public func topAppsForTimeBucket(_ bucket: TimeOfDayBucket, limit: Int = 5, minCount: Int = 2) throws -> [AppRoutineStat] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let sql = """
            SELECT app_key, app_name, bundle_id, bucket, count, last_at
            FROM app_routine_bucket
            WHERE bucket = ? AND count >= ?
            ORDER BY count DESC, last_at DESC, app_key ASC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, bucket.rawValue)
        sqlite3_bind_int(stmt, 2, Int32(max(1, minCount)))
        sqlite3_bind_int(stmt, 3, Int32(max(1, limit * 2)))
        var out: [AppRoutineStat] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let key = String(cString: sqlite3_column_text(stmt, 0))
            let name = String(cString: sqlite3_column_text(stmt, 1))
            let bid = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
            let count = Int(sqlite3_column_int(stmt, 4))
            let lastAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
            guard !Self.excludedFrequentAppKeys.contains(key.lowercased()),
                  !Self.excludedFrequentAppKeys.contains(name.lowercased()),
                  !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bid, appName: name) else {
                continue
            }
            out.append(AppRoutineStat(appKey: key, appName: name, bundleID: bid, bucket: bucket, count: count, lastAt: lastAt))
            if out.count >= max(1, limit) { break }
        }
        return out
    }

    public func topAppTransitions(limit: Int = 5, minCount: Int = 2) throws -> [AppTransitionStat] {
        try ensureOpen()
        dbTouchCounter += 1
        guard let db else { throw SharedMemoryStoreError.openFailed(-1, "Database closed") }
        let sql = """
            SELECT from_app_key, from_app_name, to_app_key, to_app_name, count, last_at
            FROM app_transition
            WHERE count >= ?
            ORDER BY count DESC, last_at DESC, from_app_key ASC, to_app_key ASC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(db)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(max(1, minCount)))
        sqlite3_bind_int(stmt, 2, Int32(max(1, limit * 2)))
        var out: [AppTransitionStat] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let fromKey = String(cString: sqlite3_column_text(stmt, 0))
            let fromName = String(cString: sqlite3_column_text(stmt, 1))
            let toKey = String(cString: sqlite3_column_text(stmt, 2))
            let toName = String(cString: sqlite3_column_text(stmt, 3))
            let count = Int(sqlite3_column_int(stmt, 4))
            let lastAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
            guard !Self.excludedFrequentAppKeys.contains(fromKey.lowercased()),
                  !Self.excludedFrequentAppKeys.contains(toKey.lowercased()),
                  !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: fromName),
                  !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: toName) else {
                continue
            }
            out.append(AppTransitionStat(fromAppKey: fromKey, fromAppName: fromName, toAppKey: toKey, toAppName: toName, count: count, lastAt: lastAt))
            if out.count >= max(1, limit) { break }
        }
        return out
    }

    private func deleteEpisodeLocked(_ handle: OpaquePointer, id: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "DELETE FROM session_episode WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(handle) }
        if fts5Available {
            var ftsStmt: OpaquePointer?
            if sqlite3_prepare_v2(handle, "DELETE FROM session_episode_fts WHERE episode_id = ?;", -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
                defer { sqlite3_finalize(ftsStmt) }
                bindText(ftsStmt, 1, id)
                _ = sqlite3_step(ftsStmt)
            }
        }
    }

    private func decodeEpisode(_ stmt: OpaquePointer) -> SessionEpisode {
        let id = String(cString: sqlite3_column_text(stmt, 0))
        let sessionID = String(cString: sqlite3_column_text(stmt, 1))
        let prompt = String(cString: sqlite3_column_text(stmt, 2))
        let outcome = String(cString: sqlite3_column_text(stmt, 3))
        let appsCSV = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
        let toolsCSV = sqlite3_column_text(stmt, 5).map { String(cString: $0) } ?? ""
        let steps = Int(sqlite3_column_int(stmt, 6))
        let succeeded = sqlite3_column_int(stmt, 7) != 0
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
        let apps = appsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let tools = toolsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return SessionEpisode(
            id: id,
            sessionID: sessionID,
            prompt: prompt,
            outcomeSummary: outcome,
            apps: apps,
            tools: tools,
            stepCount: steps,
            succeeded: succeeded,
            createdAt: createdAt
        )
    }

    // MARK: - Internal Locked Helpers

    private func resolveCanonicalKeyLocked(_ handle: OpaquePointer, appName: String, bundleIdentifier: String?) -> String {
        let nameKey = Self.normalizeNameKey(appName)
        let bidKey = Self.normalizeBundleKey(bundleIdentifier)

        if let bidKey {
            if !nameKey.isEmpty && nameKey != bidKey {
                rekeyAliasIfNeededLocked(handle, aliasKey: nameKey, canonicalKey: bidKey, appName: appName)
            }
            return bidKey
        }

        if !nameKey.isEmpty, let mapped = lookupAliasLocked(handle, aliasKey: nameKey) {
            return mapped
        }

        if let skill = BuiltInAppSkillRegistry.skill(forAppName: appName, bundleIdentifier: nil),
           let skillBid = skill.bundleIdentifiers.first?.lowercased(), !skillBid.isEmpty {
            if !nameKey.isEmpty && nameKey != skillBid {
                rekeyAliasIfNeededLocked(handle, aliasKey: nameKey, canonicalKey: skillBid, appName: skill.appName)
            }
            return skillBid
        }

        return nameKey
    }

    private func lookupAliasLocked(_ handle: OpaquePointer, aliasKey: String) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT canonical_key FROM app_alias WHERE alias_key = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, aliasKey)
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: c)
    }

    private func rekeyAliasIfNeededLocked(_ handle: OpaquePointer, aliasKey: String, canonicalKey: String, appName: String) {
        let now = Date().timeIntervalSince1970
        var up: OpaquePointer?
        if sqlite3_prepare_v2(handle, """
            INSERT INTO app_alias(alias_key, canonical_key, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(alias_key) DO UPDATE SET canonical_key = excluded.canonical_key, updated_at = excluded.updated_at;
            """, -1, &up, nil) == SQLITE_OK, let up {
            bindText(up, 1, aliasKey)
            bindText(up, 2, canonicalKey)
            sqlite3_bind_double(up, 3, now)
            _ = sqlite3_step(up)
            sqlite3_finalize(up)
        }

        // Re-key existing memory entries stored under aliasKey into canonicalKey.
        var updMem: OpaquePointer?
        if sqlite3_prepare_v2(handle, """
            UPDATE memory_entry SET scope_key = ?, app_name = COALESCE(app_name, ?)
            WHERE scope = 'app' AND scope_key = ?;
            """, -1, &updMem, nil) == SQLITE_OK, let updMem {
            bindText(updMem, 1, canonicalKey)
            bindText(updMem, 2, appName)
            bindText(updMem, 3, aliasKey)
            _ = sqlite3_step(updMem)
            sqlite3_finalize(updMem)
        }

        // Merge existing app_seen row if stored under aliasKey.
        if let oldSeen = try? fetchAppSeenLocked(handle, appKey: aliasKey) {
            if let existing = try? fetchAppSeenLocked(handle, appKey: canonicalKey) {
                var merge: OpaquePointer?
                if sqlite3_prepare_v2(handle, """
                    UPDATE app_seen
                    SET seen_count = ?, first_seen_at = ?, last_seen_at = ?,
                        hint_state = ?, last_hint_at = ?
                    WHERE app_key = ?;
                    """, -1, &merge, nil) == SQLITE_OK, let merge {
                    let mergedState: AppHintState = (existing.hintState == .suppressed || oldSeen.hintState == .suppressed) ? .suppressed
                        : ((existing.hintState == .offered || oldSeen.hintState == .offered) ? .offered : .none)
                    let mergedHintAt = [existing.lastHintAt, oldSeen.lastHintAt].compactMap { $0 }.max()
                    sqlite3_bind_int(merge, 1, Int32(existing.seenCount + oldSeen.seenCount))
                    sqlite3_bind_double(merge, 2, min(existing.firstSeenAt, oldSeen.firstSeenAt).timeIntervalSince1970)
                    sqlite3_bind_double(merge, 3, max(existing.lastSeenAt, oldSeen.lastSeenAt).timeIntervalSince1970)
                    bindText(merge, 4, mergedState.rawValue)
                    if let mergedHintAt { sqlite3_bind_double(merge, 5, mergedHintAt.timeIntervalSince1970) } else { sqlite3_bind_null(merge, 5) }
                    bindText(merge, 6, canonicalKey)
                    _ = sqlite3_step(merge)
                    sqlite3_finalize(merge)
                }
                var del: OpaquePointer?
                if sqlite3_prepare_v2(handle, "DELETE FROM app_seen WHERE app_key = ?;", -1, &del, nil) == SQLITE_OK, let del {
                    bindText(del, 1, aliasKey)
                    _ = sqlite3_step(del)
                    sqlite3_finalize(del)
                }
            } else {
                var move: OpaquePointer?
                if sqlite3_prepare_v2(handle, "UPDATE app_seen SET app_key = ?, bundle_id = ? WHERE app_key = ?;", -1, &move, nil) == SQLITE_OK, let move {
                    bindText(move, 1, canonicalKey)
                    bindOptionalText(move, 2, canonicalKey.contains(".") ? canonicalKey : nil)
                    bindText(move, 3, aliasKey)
                    _ = sqlite3_step(move)
                    sqlite3_finalize(move)
                }
            }
        }
    }

    private func insertOrDeduplicateLocked(
        _ handle: OpaquePointer,
        scope: MemoryScope,
        scopeKey: String,
        appName: String?,
        kind: MemoryKind,
        text: String,
        sourceBackend: String,
        source: MemorySource,
        status: MemoryApprovalStatus,
        pinned: Bool,
        now: Date
    ) throws -> SharedMemoryInsertOutcome {
        // Case-insensitive deduplication among non-deleted entries with same (scope, scope_key, kind).
        var findStmt: OpaquePointer?
        let findSQL = """
            SELECT id, scope, scope_key, app_name, kind, text, source_backend, source, status,
                   created_at, updated_at, last_used_at, use_count, pinned, deleted_at
            FROM memory_entry
            WHERE scope = ? AND scope_key = ? AND kind = ? AND LOWER(text) = LOWER(?) AND deleted_at IS NULL
            LIMIT 1;
            """
        guard sqlite3_prepare_v2(handle, findSQL, -1, &findStmt, nil) == SQLITE_OK, let findStmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(findStmt) }
        bindText(findStmt, 1, scope.rawValue)
        bindText(findStmt, 2, scopeKey)
        bindText(findStmt, 3, kind.rawValue)
        bindText(findStmt, 4, text)
        if sqlite3_step(findStmt) == SQLITE_ROW {
            let existing = decodeEntry(findStmt)
            return SharedMemoryInsertOutcome(entry: existing, isDuplicate: true)
        }

        let entry = MemoryEntry(
            id: UUID().uuidString.lowercased(),
            scope: scope,
            scopeKey: scopeKey,
            appName: appName,
            kind: kind,
            text: text,
            sourceBackend: sourceBackend,
            source: source,
            status: status,
            createdAt: now,
            updatedAt: now,
            lastUsedAt: nil,
            useCount: 0,
            pinned: pinned,
            deletedAt: nil
        )
        var ins: OpaquePointer?
        let insSQL = """
            INSERT INTO memory_entry(id, scope, scope_key, app_name, kind, text, source_backend, source, status,
                                     created_at, updated_at, last_used_at, use_count, pinned, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, 0, ?, NULL);
            """
        guard sqlite3_prepare_v2(handle, insSQL, -1, &ins, nil) == SQLITE_OK, let ins else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(ins) }
        bindText(ins, 1, entry.id)
        bindText(ins, 2, entry.scope.rawValue)
        bindText(ins, 3, entry.scopeKey)
        bindOptionalText(ins, 4, entry.appName)
        bindText(ins, 5, entry.kind.rawValue)
        bindText(ins, 6, entry.text)
        bindText(ins, 7, entry.sourceBackend)
        bindText(ins, 8, entry.source.rawValue)
        bindText(ins, 9, entry.status.rawValue)
        sqlite3_bind_double(ins, 10, entry.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(ins, 11, entry.updatedAt.timeIntervalSince1970)
        sqlite3_bind_int(ins, 12, entry.pinned ? 1 : 0)
        guard sqlite3_step(ins) == SQLITE_DONE else { throw lastError(handle) }

        if entry.status == .active {
            try syncFTSLocked(handle, entryID: entry.id, text: entry.text)
        }
        return SharedMemoryInsertOutcome(entry: entry, isDuplicate: false)
    }

    private func fetchScopedCandidatesLocked(
        _ handle: OpaquePointer,
        scopes: [MemoryScope],
        appKey: String?,
        status: MemoryApprovalStatus
    ) throws -> [MemoryEntry] {
        var clauses: [String] = ["deleted_at IS NULL", "status = ?"]
        var binds: [String] = [status.rawValue]
        var scopeOrParts: [String] = []
        if scopes.contains(.global) {
            scopeOrParts.append("scope = 'global'")
        }
        if scopes.contains(.app) {
            if let appKey, !appKey.isEmpty {
                scopeOrParts.append("(scope = 'app' AND scope_key = ?)")
                binds.append(appKey)
            } else {
                scopeOrParts.append("scope = 'app'")
            }
        }
        guard !scopeOrParts.isEmpty else { return [] }
        clauses.append("(" + scopeOrParts.joined(separator: " OR ") + ")")

        let sql = """
            SELECT id, scope, scope_key, app_name, kind, text, source_backend, source, status,
                   created_at, updated_at, last_used_at, use_count, pinned, deleted_at
            FROM memory_entry
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY pinned DESC, COALESCE(last_used_at, updated_at) DESC, use_count DESC, created_at DESC, id ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        for (i, b) in binds.enumerated() {
            bindText(stmt, Int32(i + 1), b)
        }
        var out: [MemoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(decodeEntry(stmt))
        }
        return out
    }

    private func fetchEntryByIDLocked(_ handle: OpaquePointer, id: String) throws -> MemoryEntry? {
        let sql = """
            SELECT id, scope, scope_key, app_name, kind, text, source_backend, source, status,
                   created_at, updated_at, last_used_at, use_count, pinned, deleted_at
            FROM memory_entry WHERE id = ? LIMIT 1;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeEntry(stmt)
    }

    private func fetchIDsForAppLocked(_ handle: OpaquePointer, appKey: String) throws -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT id FROM memory_entry WHERE scope = 'app' AND scope_key = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, appKey)
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
            ids.append(String(cString: c))
        }
        return ids
    }

    private func fetchAppSeenLocked(_ handle: OpaquePointer, appKey: String) throws -> AppSeenRecord? {
        let sql = """
            SELECT app_key, app_name, bundle_id, first_seen_at, last_seen_at, seen_count, tip_count, hint_state, last_hint_at
            FROM app_seen WHERE app_key = ? LIMIT 1;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, appKey)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeAppSeen(stmt)
    }

    private func countActiveAppTipsLocked(_ handle: OpaquePointer, appKey: String) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, """
            SELECT COUNT(*) FROM memory_entry
            WHERE scope = 'app' AND scope_key = ? AND kind IN ('tip', 'shortcut') AND status = 'active' AND deleted_at IS NULL;
            """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, appKey)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func refreshAppTipCountLocked(_ handle: OpaquePointer, appKey: String) throws {
        let count = try countActiveAppTipsLocked(handle, appKey: appKey)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "UPDATE app_seen SET tip_count = ? WHERE app_key = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(count))
        bindText(stmt, 2, appKey)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(handle) }
    }

    private func syncFTSLocked(_ handle: OpaquePointer, entryID: String, text: String?) throws {
        guard fts5Available else { return }
        var del: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "DELETE FROM memory_fts WHERE entry_id = ?;", -1, &del, nil) == SQLITE_OK, let del else {
            throw lastError(handle)
        }
        bindText(del, 1, entryID)
        _ = sqlite3_step(del)
        sqlite3_finalize(del)

        if let text, !text.isEmpty {
            var ins: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "INSERT INTO memory_fts(text, entry_id) VALUES (?, ?);", -1, &ins, nil) == SQLITE_OK, let ins else {
                throw lastError(handle)
            }
            bindText(ins, 1, text)
            bindText(ins, 2, entryID)
            guard sqlite3_step(ins) == SQLITE_DONE else {
                sqlite3_finalize(ins)
                throw lastError(handle)
            }
            sqlite3_finalize(ins)
        }
    }

    private func readMeta(_ handle: OpaquePointer, key: String) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT value FROM memory_meta WHERE key = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: c)
    }

    private func setMetaLocked(_ handle: OpaquePointer, key: String, value: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, """
            INSERT INTO memory_meta(key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastError(handle)
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        bindText(stmt, 2, value)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError(handle) }
    }

    private func queryUserVersion(_ handle: OpaquePointer) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func runInTransaction<T>(_ handle: OpaquePointer, body: () throws -> T) throws -> T {
        let deadline = Date().addingTimeInterval(5.0)
        while true {
            let beginRC = sqlite3_exec(handle, "BEGIN IMMEDIATE;", nil, nil, nil)
            if beginRC == SQLITE_OK {
                break
            }
            if (beginRC == SQLITE_BUSY || beginRC == SQLITE_LOCKED) && Date() < deadline {
                usleep(20_000)
                continue
            }
            throw SharedMemoryStoreError.busy
        }
        do {
            let value = try body()
            try execChecked(handle, "COMMIT;")
            return value
        } catch {
            _ = execSimple(handle, "ROLLBACK;")
            throw error
        }
    }

    private func execSimple(_ handle: OpaquePointer, _ sql: String) -> Bool {
        sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
    }

    private func execChecked(_ handle: OpaquePointer, _ sql: String) throws {
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        if rc != SQLITE_OK {
            throw lastError(handle, code: rc)
        }
    }

    private func lastError(_ handle: OpaquePointer, code: Int32? = nil) -> SharedMemoryStoreError {
        let rc = code ?? sqlite3_errcode(handle)
        if rc == SQLITE_BUSY || rc == SQLITE_LOCKED {
            return .busy
        }
        return .queryFailed(rc, String(cString: sqlite3_errmsg(handle)))
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func decodeEntry(_ stmt: OpaquePointer) -> MemoryEntry {
        let id = columnString(stmt, 0) ?? ""
        let scope = MemoryScope(rawValue: columnString(stmt, 1) ?? "app") ?? .app
        let scopeKey = columnString(stmt, 2) ?? ""
        let appName = columnString(stmt, 3)
        let kind = MemoryKind(rawValue: columnString(stmt, 4) ?? "tip") ?? .tip
        let text = columnString(stmt, 5) ?? ""
        let sourceBackend = columnString(stmt, 6) ?? "unknown"
        let source = MemorySource(rawValue: columnString(stmt, 7) ?? "agent") ?? .agent
        let status = MemoryApprovalStatus(rawValue: columnString(stmt, 8) ?? "active") ?? .active
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))
        let lastUsedAt: Date? = sqlite3_column_type(stmt, 11) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11))
        let useCount = Int(sqlite3_column_int(stmt, 12))
        let pinned = sqlite3_column_int(stmt, 13) != 0
        let deletedAt: Date? = sqlite3_column_type(stmt, 14) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
        return MemoryEntry(
            id: id,
            scope: scope,
            scopeKey: scopeKey,
            appName: appName,
            kind: kind,
            text: text,
            sourceBackend: sourceBackend,
            source: source,
            status: status,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastUsedAt: lastUsedAt,
            useCount: useCount,
            pinned: pinned,
            deletedAt: deletedAt
        )
    }

    private func decodeAppSeen(_ stmt: OpaquePointer) -> AppSeenRecord {
        let appKey = columnString(stmt, 0) ?? ""
        let appName = columnString(stmt, 1) ?? appKey
        let bundleID = columnString(stmt, 2)
        let firstSeen = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
        let lastSeen = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
        let seenCount = Int(sqlite3_column_int(stmt, 5))
        let tipCount = Int(sqlite3_column_int(stmt, 6))
        let hintState = AppHintState(rawValue: columnString(stmt, 7) ?? "none") ?? .none
        let lastHint: Date? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
        return AppSeenRecord(
            appKey: appKey,
            appName: appName,
            bundleID: bundleID,
            firstSeenAt: firstSeen,
            lastSeenAt: lastSeen,
            seenCount: seenCount,
            tipCount: tipCount,
            hintState: hintState,
            lastHintAt: lastHint
        )
    }

    private func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    static func searchTokens(from query: String) -> [String] {
        query
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
    }

    static func buildFTSQuery(from query: String) -> String? {
        let tokens = searchTokens(from: query)
        guard !tokens.isEmpty else { return nil }
        return tokens.prefix(12).map { "\"\($0)\"*" }.joined(separator: " OR ")
    }
}
