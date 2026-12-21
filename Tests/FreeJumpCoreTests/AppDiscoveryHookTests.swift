import Foundation
import Testing
@testable import FreeJumpCore

private final class ClockBox: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@Suite("AppDiscoveryHook")
struct AppDiscoveryHookTests {
    @Test("Nudges once per unknown app in a session, respects global cooldown, session cap, and 7-day per-app cooldown")
    func sessionAndCooldownGates() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-disc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true, isDiscoveryHookEnabled: true)
        let clock = ClockBox(Date(timeIntervalSince1970: 1_000_000))
        let hook = AppDiscoveryHook(store: store, preferences: prefs, policy: .default, nowProvider: { clock.now })

        // First unknown app -> nudge.
        let n1 = await hook.noteAppSeen(appName: "AlphaApp", bundleIdentifier: "com.example.alpha")
        #expect(n1 != nil)
        #expect(n1?.sanitisedAppName == "AlphaApp")

        // Same app in same session -> nil.
        #expect(await hook.noteAppSeen(appName: "AlphaApp", bundleIdentifier: "com.example.alpha") == nil)

        // Second app within 60s global cooldown -> nil.
        clock.now = clock.now.addingTimeInterval(30)
        #expect(await hook.noteAppSeen(appName: "BetaApp", bundleIdentifier: "com.example.beta") == nil)

        // After global cooldown -> nudges #2 and #3, then hits session cap (3).
        clock.now = clock.now.addingTimeInterval(61)
        #expect(await hook.noteAppSeen(appName: "BetaApp", bundleIdentifier: "com.example.beta") != nil)
        clock.now = clock.now.addingTimeInterval(61)
        #expect(await hook.noteAppSeen(appName: "GammaApp", bundleIdentifier: "com.example.gamma") != nil)
        clock.now = clock.now.addingTimeInterval(61)
        #expect(await hook.noteAppSeen(appName: "DeltaApp", bundleIdentifier: "com.example.delta") == nil)

        // New session: AlphaApp still inside 7-day per-app cooldown -> nil.
        await hook.resetSession()
        clock.now = clock.now.addingTimeInterval(3600)
        #expect(await hook.noteAppSeen(appName: "AlphaApp", bundleIdentifier: "com.example.alpha") == nil)

        // After 7 days -> AlphaApp nudges again.
        clock.now = clock.now.addingTimeInterval(7 * 24 * 3600 + 10)
        #expect(await hook.noteAppSeen(appName: "AlphaApp", bundleIdentifier: "com.example.alpha") != nil)
    }

    @Test("Suppresses nudges for built-in skills, apps with >=2 tips, blocked apps, disabled settings, and suppressed apps")
    func suppressionAndSafety() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-disc-sup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true, isDiscoveryHookEnabled: true)
        let clock = ClockBox(Date(timeIntervalSince1970: 2_000_000))
        let hook = AppDiscoveryHook(store: store, preferences: prefs, nowProvider: { clock.now })

        // Built-in skill (Slack).
        #expect(await hook.noteAppSeen(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap") == nil)
        // Blocked app (1Password).
        #expect(await hook.noteAppSeen(appName: "1Password", bundleIdentifier: "com.1password.1password") == nil)

        // App with >= 2 tips.
        _ = try await store.insertOrDeduplicate(scope: .app, appName: "TwoTipApp", bundleIdentifier: "com.ex.twotip", kind: .tip, text: "Tip 1", sourceBackend: "user", source: .user)
        _ = try await store.insertOrDeduplicate(scope: .app, appName: "TwoTipApp", bundleIdentifier: "com.ex.twotip", kind: .tip, text: "Tip 2", sourceBackend: "user", source: .user)
        #expect(await hook.noteAppSeen(appName: "TwoTipApp", bundleIdentifier: "com.ex.twotip") == nil)

        // Suppressed state.
        try await store.setAppHintState(appKey: "com.ex.muted", state: .suppressed, appName: "MutedApp")
        #expect(await hook.noteAppSeen(appName: "MutedApp", bundleIdentifier: "com.ex.muted") == nil)

        // Disabled hook or disabled memory -> zero nudges.
        prefs.isDiscoveryHookEnabled = false
        #expect(await hook.noteAppSeen(appName: "FreshApp", bundleIdentifier: "com.ex.fresh") == nil)
        prefs.isDiscoveryHookEnabled = true
        prefs.isMemoryEnabled = false
        #expect(await hook.noteAppSeen(appName: "FreshApp2", bundleIdentifier: "com.ex.fresh2") == nil)

        // Hostile app name is sanitised and capped; never leaks control chars or quotes.
        prefs.isMemoryEnabled = true
        let nudge = try #require(await hook.noteAppSeen(appName: "My\"App\n<script>\u{202E}" + String(repeating: "x", count: 80), bundleIdentifier: "com.ex.hostile"))
        #expect(!nudge.fastGUIPromptText.contains("\"My"))
        #expect(!nudge.fastGUIPromptText.contains("\n"))
        #expect(!nudge.fastGUIPromptText.contains("<script>"))
        #expect(!nudge.fastGUIPromptText.contains("\u{202E}"))
        #expect(nudge.sanitisedAppName.count <= 48)
    }
}
