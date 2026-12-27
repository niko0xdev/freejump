import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("CompressionChatsRemote")
struct CompressionChatsRemoteTests {
    @Test("MidRunContextCompressor triggers at threshold, fences stale generations, and respects re-arm gap")
    func contextCompression() async {
        let compressor = MidRunContextCompressor(thresholdTokens: 500, budgetTokens: 2000, rearmStepGap: 4, keepTailMessages: 2)
        await compressor.reset(generation: 1)

        var history: [FastGUIMessage] = (0..<10).map { i in
            FastGUIMessage(role: i % 2 == 0 ? "user" : "assistant", text: String(repeating: "a", count: 400))
        }
        var plan = AgentTaskPlan(goal: "Test goal")
        plan.setSteps(["Open app", "Read state"])

        // Wrong generation must not compact.
        let skippedWrongGen = await compressor.compactInPlaceIfNeeded(
            history: &history, generation: 99, currentStep: 1, plan: plan, scratchpad: ["note 1"]
        )
        #expect(skippedWrongGen == false)
        #expect(history.count == 10)

        // Correct generation compacts in place and preserves head + tail.
        let didCompact = await compressor.compactInPlaceIfNeeded(
            history: &history, generation: 1, currentStep: 5, plan: plan, scratchpad: ["note 1"]
        )
        #expect(didCompact == true)
        #expect(history.count == 5) // head + handoff + ack + tail(2)
        #expect(history[1].text.contains("<handoff_summary"))
        #expect(history[1].text.contains("note 1"))

        // Re-arm gap prevents thrashing on step 6.
        let skippedRearm = await compressor.compactInPlaceIfNeeded(
            history: &history, generation: 1, currentStep: 6, plan: plan, scratchpad: []
        )
        #expect(skippedRearm == false)
    }

    @Test("ChatSessionStore saves with 0600, redacts secrets, resumes, and exports audit bundle")
    func chatSessionStore() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-chats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatSessionStore(directoryURL: dir)

        let id = UUID()
        let session = SavedChatSession(
            id: id,
            title: "My test chat",
            messages: [
                SavedChatMessage(role: "user", text: "Hello sk-ant-api03-1234567890abcdefghijklmno"),
                SavedChatMessage(role: "assistant", text: "Done!")
            ],
            compactedHistory: [SavedHistoryPair(role: "user", text: "prev")],
            qualityMode: .quality,
            totalTokens: 1200
        )
        _ = try await store.save(session)
        let loaded = try #require(await store.load(id: id))
        #expect(loaded.qualityMode == .quality)
        #expect(!loaded.messages[0].text.contains("1234567890abcdefghijklmno"))

        let filePath = dir.appendingPathComponent("\(id.uuidString.lowercased()).json").path
        var st = stat()
        #expect(stat(filePath, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        let bundle = try await store.exportAuditBundle(session: loaded)
        let bundleText = try #require(String(data: bundle, encoding: .utf8))
        #expect(bundleText.contains("\"schemaVersion\" : 1"))
        #expect(!bundleText.contains("1234567890abcdefghijklmno"))
    }

    @Test("TelegramRemoteBridge is fail-closed: pairs with exact code and obeys owner only")
    func telegramAuthorization() async {
        let suiteName = "fj.tg.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = TelegramRemotePreferences(defaults: defaults)
        let bridge = TelegramRemoteBridge(preferences: prefs)

        let code = await bridge.rotatePairingCode()
        // Unpaired ignores arbitrary messages and wrong codes.
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "open chrome", isBusy: false) == .ignoredUnauthorized)
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "/pair 000000", isBusy: false) == .ignoredUnauthorized)
        // Exact pairing code succeeds.
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "/pair \(code)", username: "owner", isBusy: false) == .pairSucceeded(chatID: 111))
        // Different chat ID is always ignored after pairing.
        #expect(await bridge.authorizeIncoming(chatID: 222, text: "open chrome", isBusy: false) == .ignoredUnauthorized)
        // Owner can run tasks when idle, gets busyRejected when busy, and can /stop or /status.
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "check mail", isBusy: false) == .runTask(prompt: "check mail"))
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "check mail", isBusy: true) == .busyRejected)
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "/stop", isBusy: true) == .stopRequested)
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "/status", isBusy: true) == .statusRequested)
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "/unpair", isBusy: false) == .unpaired)
        #expect(await bridge.authorizeIncoming(chatID: 111, text: "check mail", isBusy: false) == .ignoredUnauthorized)
    }

    @Test("Domain skill matching uses longest suffix and AgentScreenPointerFence clamps cleanly")
    func domainSkillsAndPointerFence() {
        #expect(BuiltInAppSkillRegistry.matchDomain(hostOrURL: "https://docs.google.com/spreadsheets/d/123")?.id == "google_sheets")
        #expect(BuiltInAppSkillRegistry.matchDomain(hostOrURL: "https://github.com/niko0xdev/freejump")?.id == "github")
        #expect(BuiltInAppSkillRegistry.matchDomain(hostOrURL: "https://mail.google.com/mail/u/0/#inbox")?.id == "gmail_web")
        #expect(BuiltInAppSkillRegistry.matchDomain(hostOrURL: "https://example.org") == nil)

        let userScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let virtualScreen = CGRect(x: 1440, y: 900, width: 1280, height: 720)
        #expect(AgentScreenPointerFence.clampedPoint(cursor: CGPoint(x: 500, y: 400), virtualBounds: virtualScreen, userScreenBounds: [userScreen]) == nil)
        let clamped = AgentScreenPointerFence.clampedPoint(cursor: CGPoint(x: 1600, y: 1000), virtualBounds: virtualScreen, userScreenBounds: [userScreen])
        #expect(clamped != nil)
        #expect(userScreen.contains(clamped!))
    }

    @Test("BuiltInSlashCommand includes new v0.7.16 commands")
    func newSlashCommands() {
        for name in ["fast", "quality", "export", "chats", "vault"] {
            #expect(BuiltInSlashCommand(rawValue: name) != nil)
        }
    }
}
