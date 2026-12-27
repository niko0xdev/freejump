import CoreGraphics
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("Workspace Smoothness & Morning Briefing")
struct WorkspaceSmoothnessTests {
    @Test("SharedMemoryStore.topFrequentApps excludes internal/blocked apps and sorts by usage")
    func topFrequentAppsFilteringAndSorting() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))

        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        let t3 = Date(timeIntervalSince1970: 3000)

        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.apple.mail", appName: "Mail", bundleID: "com.apple.mail",
            firstSeenAt: t1, lastSeenAt: t1, seenCount: 15, tipCount: 0, hintState: .none, lastHintAt: nil
        ))
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.tinyspeck.slackmacgap", appName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
            firstSeenAt: t1, lastSeenAt: t2, seenCount: 15, tipCount: 1, hintState: .none, lastHintAt: nil
        ))
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.google.chrome", appName: "Google Chrome", bundleID: "com.google.chrome",
            firstSeenAt: t1, lastSeenAt: t3, seenCount: 30, tipCount: 0, hintState: .none, lastHintAt: nil
        ))
        // Should be filtered out: internal/test/blocked/low-count.
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "agent desktop", appName: "Agent Desktop", bundleID: nil,
            firstSeenAt: t1, lastSeenAt: t3, seenCount: 100, tipCount: 0, hintState: .none, lastHintAt: nil
        ))
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "fixture", appName: "fixture", bundleID: nil,
            firstSeenAt: t1, lastSeenAt: t3, seenCount: 100, tipCount: 0, hintState: .none, lastHintAt: nil
        ))
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.1password.1password", appName: "1Password", bundleID: "com.1password.1password",
            firstSeenAt: t1, lastSeenAt: t3, seenCount: 99, tipCount: 0, hintState: .none, lastHintAt: nil
        ))
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.example.rare", appName: "RareApp", bundleID: "com.example.rare",
            firstSeenAt: t1, lastSeenAt: t3, seenCount: 1, tipCount: 0, hintState: .none, lastHintAt: nil
        ))

        let top = try await store.topFrequentApps(limit: 5, minSeenCount: 2)
        #expect(top.map(\.appName) == ["Google Chrome", "Slack", "Mail"])
    }

    @Test("AppDiscoveryHook ignores Agent Desktop and fixture")
    func discoveryHookIgnoresInternalApps() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-hook-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true, isDiscoveryHookEnabled: true)
        let hook = AppDiscoveryHook(store: store, preferences: prefs)

        #expect(await hook.noteAppSeen(appName: "Agent Desktop", bundleIdentifier: nil) == nil)
        #expect(await hook.noteAppSeen(appName: "fixture", bundleIdentifier: nil) == nil)
        #expect(await hook.noteAppSeen(appName: "FreeJumpFixture", bundleIdentifier: nil) == nil)
        #expect(try await store.listAppSeen().isEmpty)
    }

    @Test("MemoryContextBuilder injects learned frequent workspace apps within budget")
    func memoryContextIncludesWorkspaceApps() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-ctx-ws-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true)
        let builder = MemoryContextBuilder(store: store, preferences: prefs)

        let now = Date(timeIntervalSince1970: 5000)
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.apple.mail", appName: "Mail", bundleID: "com.apple.mail",
            firstSeenAt: now, lastSeenAt: now, seenCount: 40, tipCount: 0, hintState: .none, lastHintAt: nil
        ))
        try await store.importAppSeenRecord(AppSeenRecord(
            appKey: "com.tinyspeck.slackmacgap", appName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
            firstSeenAt: now, lastSeenAt: now, seenCount: 25, tipCount: 0, hintState: .none, lastHintAt: nil
        ))

        let res = try #require(await builder.build(MemoryContextRequest(
            scopes: [.global],
            userPrompt: "mở workspace",
            backendID: .fastGUI,
            maxBytes: 1024
        )))
        #expect(res.text.contains("[global/workspace_apps]"))
        #expect(res.text.contains("Mail, Slack"))
        #expect(res.usedEntryIDs.isEmpty)
        #expect(res.byteCount <= 1024)

        let tiny = await builder.build(MemoryContextRequest(
            scopes: [.global],
            userPrompt: "mở workspace",
            backendID: .fastGUI,
            maxBytes: 140
        ))
        #expect(tiny == nil)
    }

    @Test("AgentScreenManager.workspaceTileFrame tiles cleanly side-by-side and cascades slot 2+")
    func workspaceTileGeometry() {
        let bounds = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let s0 = AgentScreenManager.workspaceTileFrame(slotIndex: 0, bounds: bounds)
        let s1 = AgentScreenManager.workspaceTileFrame(slotIndex: 1, bounds: bounds)
        let s2 = AgentScreenManager.workspaceTileFrame(slotIndex: 2, bounds: bounds)
        let s3 = AgentScreenManager.workspaceTileFrame(slotIndex: 3, bounds: bounds)

        #expect(bounds.contains(s0))
        #expect(bounds.contains(s1))
        #expect(bounds.contains(s2))
        #expect(bounds.contains(s3))
        #expect(!s0.intersects(s1))
        #expect(s2.origin.x != s3.origin.x || s2.origin.y != s3.origin.y)
    }

    @Test("VettedAppleScriptTemplate.mailRecentMessages uses valid AppleScript syntax")
    func mailRecentMessagesScript() throws {
        let script = try VettedAppleScriptTemplate.mailRecentMessages.render(path: nil)
        #expect(!script.contains("min of {"))
        #expect(script.contains("if totalCount is 0"))
        #expect(script.contains("[UNREAD] "))
        #expect(script.contains("set cap to 10"))
    }

    @Test("LiveWebSearchDriver detects news queries and parses Google News RSS safely")
    func googleNewsRSSParsing() {
        #expect(LiveWebSearchDriver.isNewsQuery("đọc báo hôm nay"))
        #expect(LiveWebSearchDriver.isNewsQuery("tin tức mới nhất"))
        #expect(LiveWebSearchDriver.isNewsQuery("today tech news"))
        #expect(!LiveWebSearchDriver.isNewsQuery("BTC price USD"))

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Google News</title>
          <item>
            <title>Kinh tế Việt Nam tăng trưởng mạnh - VnExpress</title>
            <link>https://news.google.com/rss/articles/vn1</link>
            <pubDate>Mon, 28 Dec 2026 03:00:00 GMT</pubDate>
            <source url="https://vnexpress.net">VnExpress</source>
            <description><![CDATA[<a href="https://example.com">Kinh tế Việt Nam</a> tăng trưởng tích cực.]]></description>
          </item>
          <item>
            <title>Unsafe Link Item</title>
            <link>javascript:alert(1)</link>
            <pubDate>Mon, 28 Dec 2026 03:05:00 GMT</pubDate>
          </item>
          <item>
            <title>Apple ships faster macOS update</title>
            <link>https://news.google.com/rss/articles/en1</link>
            <pubDate>Mon, 28 Dec 2026 02:30:00 GMT</pubDate>
            <source url="https://macrumors.com">MacRumors</source>
          </item>
        </channel></rss>
        """
        let parsed = LiveWebSearchDriver.parseGoogleNewsRSS(Data(xml.utf8), maxResults: 5)
        #expect(parsed.count == 2)
        #expect(parsed[0].title.contains("Kinh tế Việt Nam"))
        #expect(parsed[0].url == "https://news.google.com/rss/articles/vn1")
        #expect(parsed[0].snippet.contains("VnExpress"))
        #expect(parsed[1].url == "https://news.google.com/rss/articles/en1")
    }

    @Test("LiveWebSearchDriver.isGenericTopNewsQuery strips dates and distinguishes general vs topic queries")
    func genericTopNewsDetection() {
        #expect(LiveWebSearchDriver.isGenericTopNewsQuery("tin tức nổi bật hôm nay"))
        #expect(LiveWebSearchDriver.isGenericTopNewsQuery("đọc báo tin tức hôm nay"))
        #expect(LiveWebSearchDriver.isGenericTopNewsQuery("tin tức Việt Nam hôm nay 28/12/2026"))
        #expect(LiveWebSearchDriver.isGenericTopNewsQuery("top news today"))
        #expect(!LiveWebSearchDriver.isGenericTopNewsQuery("tin công nghệ AI"))
        #expect(!LiveWebSearchDriver.isGenericTopNewsQuery("Apple stock news"))
    }

    @Test("VerifiedActionExecutor.readWindow attaches scoped visible_text from WindowScopeDriver without cross-window calls")
    func readWindowAttachesVisibleText() async throws {
        let winDriver = StubSingleWindowDriver()
        winDriver.stubVisibleText = "Slack #general: Hello team, standup at 10am!"
        let scope = WindowScopeManager(driver: winDriver)
        let listed = scope.refreshAvailableWindows()
        #expect(listed.count == 1)
        scope.setScopedWindows([listed[0].windowRef])

        let gui = StubBatchGUIDriver()
        gui.stubWindowText = "WRONG-CROSS-WINDOW-TEXT"
        let gate = ApprovalGate(timeoutSeconds: 5)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let res = await executor.executeTool(name: "read_window", arguments: ["window_ref": listed[0].windowRef])
        #expect(!res.isError)
        #expect((res.payload["visible_text"] as? String) == "Slack #general: Hello team, standup at 10am!")
    }

    @Test("Digest-only classification includes window read commands and preserves runAppleScript isMutating")
    func commandClassification() {
        #expect(FastGUICommand.listWindows.isNonVisualDigestOnly == true)
        #expect(FastGUICommand.readWindow(ref: "win_1").isNonVisualDigestOnly == true)
        #expect(FastGUICommand.verifyState(windowRef: "win_1", expectContains: "ok").isNonVisualDigestOnly == true)
        #expect(FastGUICommand.runAppleScript(templateID: "mail_unread_count", path: nil).isMutating == true)
    }

    @Test("Multi-app batch does not abort when one open_app reports already open on main display")
    func batchContinuesAfterAlreadyOpenMainDisplay() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-batch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: false)

        let driver = StubBatchGUIDriver()
        let scope = WindowScopeManager()
        let gate = ApprovalGate(timeoutSeconds: 5)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            memoryStore: store,
            memoryPreferences: prefs
        )

        let stepCounter = BatchCounter()
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:1",
            model: "test",
            authMode: .none,
            secret: ""
        )
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: provider,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            memoryStore: store,
            memoryPreferences: prefs,
            enableAppPreRouter: false,
            streamTransport: { _, onDelta in
                let idx = await stepCounter.next()
                if idx == 1 {
                    await onDelta("open \"Mail\"\nopen \"Slack\"\ndone \"batch_finished\"\n")
                } else {
                    await onDelta("done \"batch_finished\"\n")
                }
            }
        )
        let profile = RouterProfileV2.cliDefault(permissionMode: .auto)
        try await backend.start(session: AgentSessionConfig(
            sessionID: UUID(),
            generation: 1,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: profile,
            secret: "",
            workspaceURL: dir
        ))
        try await backend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "open workspace"))

        var terminalOK = false
        for await event in backend.events {
            if case .terminal(let term) = event {
                if case .success(let text) = term.outcome {
                    terminalOK = (text == "batch_finished")
                }
                break
            }
        }
        #expect(terminalOK)
        #expect(driver.openedApps == ["Mail", "Slack"])
    }
}

private actor BatchCounter {
    private var n = 0
    func next() -> Int {
        n += 1
        return n
    }
}

private final class StubSingleWindowDriver: WindowScopeDriver {
    private let token = UUID()
    var stubVisibleText: String = ""
    private let identity = NativeWindowIdentity(
        pid: 4242,
        launchDate: Date(timeIntervalSince1970: 1000),
        appName: "Slack",
        title: "general - CHONGSTER - Slack",
        bundleIdentifier: "com.tinyspeck.slackmacgap"
    )
    var isTrusted: Bool { true }
    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] {
        [(token, identity)]
    }
    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool {
        token == self.token
    }
    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        guard token == self.token else { return nil }
        return ([
            RawAXElementEntry(role: "AXWindow", label: identity.title, value: nil, depth: 0)
        ], false)
    }
    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func extractVisibleText(windowToken: UUID, bundleIdentifier: String?, maxChars: Int) -> String {
        windowToken == token ? stubVisibleText : ""
    }
}

private final class StubBatchGUIDriver: MacGUIDriver, @unchecked Sendable {
    private let lock = NSLock()
    var openedApps: [String] = []
    var stubWindowText: String = ""

    var isAccessibilityTrusted: Bool { true }
    var isScreenCaptureGranted: Bool { false }

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Finder", "com.apple.finder", "")
    }
    func windowText(pid: pid_t, windowTitleHint: String?, maxChars: Int) -> String {
        stubWindowText
    }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        .failure(.captureFailed)
    }
    func openApp(name: String) -> VerifiedActionOutcome {
        lock.withLock { openedApps.append(name) }
        if name == "Mail" {
            return .refused(reason: "Mail is already open on your main display and did not open a separate Agent Desktop window.")
        }
        return .verified(detail: "Opened \(name) on Agent Desktop.")
    }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func pasteText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
}
