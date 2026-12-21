import Darwin
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("SharedMemoryStore")
struct SharedMemoryStoreTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-sqlite-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Round-trip for global, app, and workspace scopes with pin, soft delete, and use count")
    func roundTripScopesAndLifecycle() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))

        let g = try await store.insertOrDeduplicate(
            scope: .global, kind: .fact, text: "Prefer concise Vietnamese answers", sourceBackend: "user", source: .user
        )
        #expect(!g.isDuplicate)

        let dup = try await store.insertOrDeduplicate(
            scope: .global, kind: .fact, text: "prefer concise vietnamese answers", sourceBackend: "user", source: .user
        )
        #expect(dup.isDuplicate)
        #expect(dup.entry.id == g.entry.id)

        let a = try await store.insertOrDeduplicate(
            scope: .app, appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap",
            kind: .tip, text: "Use cmd+shift+m for Activity", sourceBackend: "fast-gui", source: .agent
        )
        let w = try await store.insertOrDeduplicate(
            scope: .workspace, scopeKeyOverride: "ws_1",
            kind: .fact, text: "Workspace reserved row", sourceBackend: "user", source: .user
        )

        #expect(try await store.listEntries(scope: .global).count == 1)
        #expect(try await store.listEntries(scope: .app).count == 1)
        #expect(try await store.listEntries(scope: .workspace).count == 1)
        #expect(w.entry.scope == .workspace)

        let pinned = try await store.setPinned(id: g.entry.id, pinned: true)
        #expect(pinned.pinned == true)

        try await store.markEntriesUsed(ids: [g.entry.id, a.entry.id])
        let fetchedG = try await store.entry(id: g.entry.id)
        #expect(fetchedG?.useCount == 1)
        #expect(fetchedG?.lastUsedAt != nil)

        try await store.softDeleteEntry(id: a.entry.id)
        #expect(try await store.listEntries(scope: .app).isEmpty)
        #expect(try await store.listEntries(scope: .app, includeDeleted: true).count == 1)

        try await store.forgetEverything()
        #expect(try await store.listEntries(includeDeleted: true).isEmpty)
        #expect(try await store.listAppSeen().isEmpty)
    }

    @Test("v1 app-memory.json migration imports tips and shortcuts, renames to .migrated, and is idempotent")
    func v1MigrationIdempotent() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jsonURL = dir.appendingPathComponent("app-memory.json")
        let dbURL = dir.appendingPathComponent("memory.sqlite")

        let legacyPayload: [String: Any] = [
            "com.tinyspeck.slackmacgap": [
                "appKey": "com.tinyspeck.slackmacgap",
                "appName": "Slack",
                "tips": ["Check Activity first", "Escape closes search"],
                "successfulShortcuts": ["cmd+shift+m"],
                "updatedAt": 0
            ]
        ]
        try JSONSerialization.data(withJSONObject: legacyPayload).write(to: jsonURL)

        let store1 = SharedMemoryStore(databaseURL: dbURL, legacyJSONURL: jsonURL)
        let entries1 = try await store1.listEntries(scope: .app)
        #expect(entries1.count == 3)
        #expect(await store1.migratedLegacyCount == 3)
        #expect(!FileManager.default.fileExists(atPath: jsonURL.path))
        #expect(FileManager.default.fileExists(atPath: jsonURL.appendingPathExtension("migrated").path))

        // Re-create a file with the same name and open again — must NOT re-import.
        try JSONSerialization.data(withJSONObject: legacyPayload).write(to: jsonURL)
        let store2 = SharedMemoryStore(databaseURL: dbURL, legacyJSONURL: jsonURL)
        let entries2 = try await store2.listEntries(scope: .app)
        #expect(entries2.count == 3)
        #expect(await store2.migratedLegacyCount == 0)
    }

    @Test("Corrupt SQLite file is quarantined and replaced with a fresh database")
    func corruptDBQuarantine() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("memory.sqlite")
        try Data("not a valid sqlite database at all!".utf8).write(to: dbURL)

        let store = SharedMemoryStore(databaseURL: dbURL)
        try await store.ensureOpen()
        let warning = await store.corruptionWarning
        #expect(warning != nil)

        let items = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(items.contains { $0.hasPrefix("memory.sqlite.corrupt-") })

        _ = try await store.insertOrDeduplicate(
            scope: .global, kind: .fact, text: "Fresh DB works", sourceBackend: "user", source: .user
        )
        #expect(try await store.listEntries(scope: .global).count == 1)
    }

    @Test("Database, -wal, and -shm files all have 0600 POSIX permissions")
    func filePermissions0600() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("memory.sqlite")
        let store = SharedMemoryStore(databaseURL: dbURL)
        _ = try await store.insertOrDeduplicate(
            scope: .global, kind: .fact, text: "Permission check", sourceBackend: "user", source: .user
        )

        var checked = 0
        for suffix in ["", "-wal", "-shm"] {
            let path = dbURL.path + suffix
            guard FileManager.default.fileExists(atPath: path) else { continue }
            var st = stat()
            #expect(stat(path, &st) == 0)
            let mode = st.st_mode & 0o777
            #expect(mode == 0o600, "Expected 0600 on \(suffix.isEmpty ? "memory.sqlite" : suffix), got \(String(mode, radix: 8))")
            checked += 1
        }
        #expect(checked >= 1)
    }

    @Test("Bundle ID and app name aliases resolve to a single canonical record")
    func aliasResolution() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))

        _ = try await store.insertOrDeduplicate(
            scope: .app, appName: "AcmeNote", bundleIdentifier: nil,
            kind: .tip, text: "Cmd+K opens switcher", sourceBackend: "fast-gui", source: .agent
        )
        _ = try await store.insertOrDeduplicate(
            scope: .app, appName: "AcmeNote", bundleIdentifier: "com.acme.note",
            kind: .tip, text: "Cmd+N creates note", sourceBackend: "mcp", source: .agent
        )

        let entries = try await store.listEntries(scope: .app)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.scopeKey == "com.acme.note" })

        let resolved = try await store.resolveCanonicalAppKey(appName: "AcmeNote", bundleIdentifier: nil)
        #expect(resolved == "com.acme.note")
    }

    @Test("Two concurrent processes reading and writing do not surface SQLITE_BUSY")
    func multiProcessConcurrency() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("memory.sqlite")
        let store = SharedMemoryStore(databaseURL: dbURL)
        try await store.ensureOpen()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [
            "-c",
            """
            import sqlite3, time
            conn = sqlite3.connect(\"\(dbURL.path)\", timeout=5.0)
            conn.execute("PRAGMA journal_mode=WAL;")
            conn.execute("PRAGMA busy_timeout=5000;")
            for i in range(15):
                conn.execute("INSERT INTO memory_entry(id, scope, scope_key, kind, text, source_backend, source, status, created_at, updated_at, use_count, pinned) VALUES (?, 'global', 'global', 'fact', ?, 'py', 'agent', 'active', ?, ?, 0, 0)", (f"py-{i}", f"External fact {i}", time.time(), time.time()))
                conn.commit()
            conn.close()
            """
        ]
        try proc.run()

        for i in 0..<15 {
            _ = try await store.insertOrDeduplicate(
                scope: .global, kind: .fact, text: "Swift fact \(i)", sourceBackend: "fast-gui", source: .agent
            )
        }
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let all = try await store.listEntries(scope: .global)
        #expect(all.count == 30)
    }
}
