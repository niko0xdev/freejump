import Foundation
import Testing
@testable import FreeJumpCore

@Suite("MemoryContextBuilder")
struct MemoryContextBuilderTests {
    @Test("Respects UTF-8 byte budget with Vietnamese text, keeps framing header, and is deterministic")
    func budgetDeterminismAndFraming() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-ctx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true)
        let builder = MemoryContextBuilder(store: store, preferences: prefs)

        for i in 1...20 {
            _ = try await store.insertOrDeduplicate(
                scope: .global, kind: .fact,
                text: "Ghi nhớ tiếng Việt số \(i): người dùng thích câu trả lời ngắn gọn và rõ ràng.",
                sourceBackend: "user", source: .user,
                pinned: i == 3,
                now: Date(timeIntervalSince1970: TimeInterval(1000 + i))
            )
        }

        let req = MemoryContextRequest(scopes: [.global], userPrompt: "trả lời", backendID: .claudeCode, maxBytes: 512)
        let r1 = try #require(await builder.build(req, now: Date(timeIntervalSince1970: 2000)))
        let r2 = try #require(await builder.build(req, now: Date(timeIntervalSince1970: 2000)))

        #expect(r1.byteCount <= 512)
        #expect(r1.text.utf8.count <= 512)
        #expect(r1.text.hasPrefix(MemoryContextBuilder.framingHeader))
        #expect(r1.text.contains("số 3")) // pinned ranks first
        #expect(r1.text == r2.text) // deterministic
    }

    @Test("Disabled memory or disabled backend returns nil without touching SQLite")
    func disabledReturnsNilWithoutDBTouch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-ctx-off-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: false)
        let builder = MemoryContextBuilder(store: store, preferences: prefs)

        let res1 = await builder.build(MemoryContextRequest(scopes: [.global], backendID: .fastGUI))
        #expect(res1 == nil)
        #expect(await store.dbTouchCounter == 0)

        prefs.isMemoryEnabled = true
        prefs.setBackendEnabled(.codex, enabled: false)
        let res2 = await builder.build(MemoryContextRequest(scopes: [.global], backendID: .codex))
        #expect(res2 == nil)
        #expect(await store.dbTouchCounter == 0)
    }

    @Test("Marks returned entries as used in a single update and merges built-in skills")
    func updatesUseCountAndMergesSkill() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-ctx-use-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true)
        let builder = MemoryContextBuilder(store: store, preferences: prefs)

        let ins = try await store.insertOrDeduplicate(
            scope: .app, appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap",
            kind: .tip, text: "Check #tech-leads channel first", sourceBackend: "fast-gui", source: .agent
        )
        let result = try #require(await builder.build(MemoryContextRequest(
            scopes: [.app], appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap",
            userPrompt: "slack", backendID: .fastGUI, maxBytes: 1200, includeBuiltInSkill: true
        )))
        #expect(result.includedBuiltInSkillID == "slack")
        #expect(result.usedEntryIDs == [ins.entry.id])

        let after = try await store.entry(id: ins.entry.id)
        #expect(after?.useCount == 1)
        #expect(after?.lastUsedAt != nil)
    }
}
