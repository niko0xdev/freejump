import Foundation
import Testing
@testable import FreeJumpCore

final class MockMacGUIDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted = true
    var isScreenCaptureGranted = true
    var frontmost: (appName: String, bundleIdentifier: String?, windowTitle: String) = ("Finder", "com.apple.finder", "")
    var windowText = ""
    var openedApps: [String] = []
    var openedURLs: [(URL, String?)] = []
    var clicks: [(Double, Double, String, Int)] = []
    var typedTexts: [(String, Bool)] = []
    var pressedKeys: [String] = []
    var scrolls: [(Double, Double, Int, Int)] = []
    var drags: [(Double, Double, Double, Double)] = []
    var moves: [(Double, Double)] = []
    var elementTable = ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
    var elementActions: [(Int, ElementActionKind)] = []
    var captureResult: Result<ScreenCaptureResult, MacGUIError> = .success(
        ScreenCaptureResult(
            jpegBase64: "AAAA",
            width: 1280,
            height: 720,
            screenWidth: 1440,
            screenHeight: 900,
            frontmostApp: "Google Chrome",
            frontmostTitle: "BTC price - Google Search",
            imagePath: "/tmp/mock.jpg"
        )
    )

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) { frontmost }
    func frontmostWindowText(maxChars: Int) -> String { String(windowText.prefix(maxChars)) }
    func openApp(name: String) -> VerifiedActionOutcome {
        openedApps.append(name)
        return .verified(detail: "Opened \(name)")
    }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome {
        openedURLs.append((url, appName))
        return .verified(detail: "Opened \(url.absoluteString) in \(appName ?? "default")")
    }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        captureResult
    }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        self.clicks.append((x, y, button, clicks))
        return .verified(detail: "Clicked")
    }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        typedTexts.append((text, submit))
        return .verified(detail: "Typed")
    }
    func pressKey(combo: String) -> VerifiedActionOutcome {
        pressedKeys.append(combo)
        return .verified(detail: "Pressed \(combo)")
    }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome {
        scrolls.append((x, y, dx, dy))
        return .verified(detail: "Scrolled")
    }
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome {
        drags.append((x1, y1, x2, y2))
        return .verified(detail: "Dragged")
    }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome {
        moves.append((x, y))
        return .verified(detail: "Moved")
    }
    func frontmostElementTable(limit: Int) -> ActionableElementSnapshot {
        elementTable
    }
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        elementActions.append((id, action))
        return .verified(detail: "Acted on #\(id)")
    }
}

@Suite("FastGUI")
struct FastGUITests {
    @Test("LocalInstantCommandRouter handles single-step EN/VI commands and delegates multi-step prompts")
    func instantRouter() {
        let chrome = LocalInstantCommandRouter.match("mở chrome")
        #expect(chrome?.toolName == "open_app")
        #expect(chrome?.arguments["app_name"] == "chrome")

        let safari = LocalInstantCommandRouter.match("please open Safari")
        #expect(safari?.toolName == "open_app")
        #expect(safari?.arguments["app_name"] == "Safari")

        let url = LocalInstantCommandRouter.match("mở google.com")
        #expect(url?.toolName == "open_url")
        #expect(url?.arguments["url"] == "https://google.com")

        let scroll = LocalInstantCommandRouter.match("cuộn xuống", pointerLocation: { (400, 300) })
        #expect(scroll?.toolName == "scroll")
        #expect(scroll?.intArguments["dy"] == 360)

        let tab = LocalInstantCommandRouter.match("new tab")
        #expect(tab?.toolName == "press_key")
        #expect(tab?.arguments["combo"] == "cmd+t")

        // Multi-step prompt MUST return nil so AI handles the full workflow.
        #expect(LocalInstantCommandRouter.match("mở chrome và check giá BTC") == nil)
        #expect(LocalInstantCommandRouter.match("open Chrome and search BTC price") == nil)
        #expect(LocalInstantCommandRouter.match("check bitcoin price") == nil)
    }

    @Test("FastGUICommandParser streams commands incrementally across arbitrary chunk boundaries")
    func commandParser() {
        var parser = FastGUICommandParser()
        let c1 = parser.consume("open_url \"https://www.google.com/search?q=BTC\" \"Google ")
        #expect(c1.isEmpty)
        let c2 = parser.consume("Chrome\"\n- press cmd+l\ntype \"hello\\n\"\nSome plain prose")
        #expect(c2 == [
            .openURL(url: "https://www.google.com/search?q=BTC", appName: "Google Chrome"),
            .pressKey("cmd+l"),
            .typeText(text: "hello", submit: true)
        ])
        let flushed = parser.flush()
        #expect(flushed.commands.isEmpty)
        #expect(flushed.prose == "Some plain prose")

        var scoped = FastGUICommandParser()
        #expect(scoped.consume("press_ref \"el_abcdefgh\" \"Saved\"\n") ==
            [.pressScopedElement(ref: "el_abcdefgh", expectedText: "Saved")])
        #expect(scoped.consume("press_at view_fixture 17 23 \"Saved\"\n") ==
            [.pressWindowPoint(view: "view_fixture", x: 17, y: 23, expectedText: "Saved")])
        #expect(scoped.consume("press_ref \"el_abcdefgh\" \"Saved\n").isEmpty)

        // Multiline done "..." must preserve the entire Markdown body without truncating at line 1.
        var mlParser = FastGUICommandParser()
        #expect(mlParser.consume("done \"Đã mở Chrome và check giá BTC:\n- **Giá**: 1,215,216,427 VND\n").isEmpty)
        let doneCmds = mlParser.consume("- **24h**: -0.83%\"\n")
        #expect(doneCmds == [.done("Đã mở Chrome và check giá BTC:\n- **Giá**: 1,215,216,427 VND\n- **24h**: -0.83%")])

        // Element commands, hover, drag, and inspect zoom.
        var adv = FastGUICommandParser()
        let advCmds = adv.consume("click #3\npress #2\nfocus #1\ntype #4 \"hello\\n\"\nmove 100 200\ndrag 10 20 300 400\ninspect 100 100 400 300\n")
        #expect(advCmds == [
            .elementPress(id: 3),
            .elementPress(id: 2),
            .elementFocus(id: 1),
            .elementType(id: 4, text: "hello", submit: true),
            .move(x: 100, y: 200),
            .drag(x1: 10, y1: 20, x2: 300, y2: 400),
            .inspect(x: 100, y: 100, w: 400, h: 300)
        ])
    }

    @Test("ScreenMapping accurately maps ultrawide screenshot pixels to logical points and back")
    func screenMappingAccuracy() throws {
        let mapping = ScreenMapping(
            shotWidth: 1280,
            shotHeight: 525,
            displayOriginX: 0,
            displayOriginY: 0,
            displayWidthPt: 2560,
            displayHeightPt: 1050
        )
        let global = mapping.toGlobal(shotX: 640, shotY: 262)
        #expect(global.x == 1281.0)
        #expect(global.y == 525.0)
        let shot = try #require(mapping.toShot(globalX: 1280, globalY: 525))
        #expect(shot.x == 640)
        #expect(shot.y == 262)
        let delta = mapping.scaleDelta(dx: 100, dy: 50)
        #expect(delta.dx == 200)
        #expect(delta.dy == 100)
        // Zero dimensions fall through safely without crashing.
        let zero = ScreenMapping(shotWidth: 0, shotHeight: 0, displayWidthPt: 1440, displayHeightPt: 900)
        #expect(zero.toGlobal(shotX: 12, shotY: 34) == (12, 34))
    }

    @Test("ActionableElementSnapshot formats numbered table with mapped coordinates")
    func elementTableFormatting() {
        let snap = ActionableElementSnapshot(
            appName: "Slack",
            windowTitle: "#general",
            elements: [
                ActionableElement(id: 1, role: "AXSearchField", label: "Search Slack", centerX: 500, centerY: 100, width: 300, height: 32),
                ActionableElement(id: 2, role: "AXButton", label: "Delete", centerX: 1000, centerY: 200, width: 80, height: 28)
            ]
        )
        let mapping = ScreenMapping(shotWidth: 1280, shotHeight: 525, displayWidthPt: 2560, displayHeightPt: 1050)
        let table = snap.promptTable(mapping: mapping)
        #expect(table.contains("#1 search \"Search Slack\" [250, 50]"))
        #expect(table.contains("#2 button \"Delete\" [500, 100]"))
        #expect(snap.element(id: 2)?.label == "Delete")
    }

    @Test("FastGUIBackend maps screenshot clicks, executes #N element actions, and guards sensitive labels")
    func elementAndMappedClickExecution() async throws {
        let gui = MockMacGUIDriver()
        gui.captureResult = .success(
            ScreenCaptureResult(
                jpegBase64: "AAAA",
                width: 1280,
                height: 525,
                screenWidth: 2560,
                screenHeight: 1050,
                frontmostApp: "Slack",
                frontmostTitle: "#general",
                imagePath: "/tmp/mock.jpg"
            )
        )
        gui.elementTable = ActionableElementSnapshot(
            appName: "Slack",
            windowTitle: "#general",
            elements: [
                ActionableElement(id: 2, role: "AXTextField", label: "Message", centerX: 900, centerY: 800, width: 500, height: 40),
                ActionableElement(id: 5, role: "AXButton", label: "Delete", centerX: 1200, centerY: 400, width: 80, height: 28)
            ]
        )
        let scope = WindowScopeManager(driver: MockWindowScopeDriver())
        let gate = ApprovalGate(timeoutSeconds: 0.25)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.com/v1",
            model: "test-model",
            authMode: .bearer,
            secret: "sk-test"
        )
        actor Counter {
            var n = 0
            func next() -> Int { n += 1; return n }
        }
        let counter = Counter()
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: gui,
            provider: provider,
            maxSteps: 3,
            actionSettleOverride: { _ in 5 },
            streamTransport: { _, onDelta in
                let step = await counter.next()
                if step == 1 {
                    // Scaled shot click (640, 262) on 1280x525 -> global (1281, 525), plus safe #2 type.
                    await onDelta("click 640 262\ntype #2 \"BTC\\n\"\n")
                } else {
                    await onDelta("press #5\ndone \"checked\"\n")
                }
            }
        )
        var collected: [AgentEvent] = []
        let stream = backend.events
        let reader = Task {
            for await ev in stream {
                collected.append(ev)
                if case .terminal = ev { break }
            }
        }
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "test"))
        await reader.value

        #expect(gui.clicks.count == 1)
        #expect(gui.clicks[0].0 == 1281.0)
        #expect(gui.clicks[0].1 == 525.0)
        #expect(gui.elementActions.count == 1)
        #expect(gui.elementActions[0].0 == 2)
        // Sensitive #5 ("Delete") timed out without auto-executing!
        #expect(!gui.elementActions.contains { $0.0 == 5 })
    }

    @Test("FastGUIBackend stops cleanly after 3 consecutive all-refused steps")
    func stuckRefusalGuard() async throws {
        let gui = MockMacGUIDriver()
        gui.isAccessibilityTrusted = false
        let scope = WindowScopeManager(driver: MockWindowScopeDriver())
        let gate = ApprovalGate(timeoutSeconds: 1)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.com/v1",
            model: "test-model",
            authMode: .bearer,
            secret: "sk-test"
        )
        actor StepCounter {
            var count = 0
            func inc() { count += 1 }
        }
        let steps = StepCounter()
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: gui,
            provider: provider,
            maxSteps: 8,
            actionSettleOverride: { _ in 1 },
            streamTransport: { _, onDelta in
                await steps.inc()
                await onDelta("click 100 100\n")
            }
        )
        var finalText = ""
        let stream = backend.events
        let reader = Task {
            for await ev in stream {
                if case .terminal(let t) = ev {
                    if case .success(let txt) = t.outcome { finalText = txt ?? "" }
                    break
                }
            }
        }
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "click button"))
        await reader.value
        #expect(await steps.count == 3)
        #expect(finalText.contains("Stopped after 3 refused steps"))
    }

    @Test("InjectedInputTracker tracks active window and grace period")
    func injectedInputTracker() {
        var now: TimeInterval = 100.0
        let tracker = InjectedInputTracker(clock: { now })
        #expect(tracker.isPosting == false)
        tracker.begin()
        #expect(tracker.isPosting == true)
        tracker.end()
        #expect(tracker.isPosting == true) // within 0.35s grace
        now = 100.5
        #expect(tracker.isPosting == false)
    }

    @Test("Smart Auto-Approval runs safe actions in .auto mode but still prompts for sensitive actions and .ask mode")
    func smartAutoApproval() async throws {
        let gui = MockMacGUIDriver()
        let scope = WindowScopeManager(driver: MockWindowScopeDriver())
        let gate = ApprovalGate(timeoutSeconds: 1)

        // .ask mode must wait for confirmation even on open_app.
        let askExec = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { false }
        )
        let askTask = Task {
            await askExec.executeTool(name: "open_app", arguments: ["app_name": "Google Chrome"])
        }
        try await Task.sleep(for: .milliseconds(25))
        let pendingReq = try #require(await gate.currentRequest())
        _ = await gate.decide(requestID: pendingReq.id, expectedGeneration: 1, expectedCall: pendingReq.call, approve: true)
        let askRes = await askTask.value
        #expect(askRes.isError == false)
        #expect(gui.openedApps == ["Google Chrome"])

        // .auto mode runs safe open_url & press_key("cmd+l") immediately without prompting.
        let autoExec = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let urlRes = await autoExec.executeTool(name: "open_url", arguments: ["url": "https://example.com", "app_name": "Google Chrome"])
        #expect(urlRes.isError == false)
        #expect(await gate.currentRequest() == nil)
        #expect(gui.openedURLs.count == 1)

        let keyRes = await autoExec.executeTool(name: "press_key", arguments: ["combo": "cmd+l"])
        #expect(keyRes.isError == false)

        // .auto mode MUST STILL prompt for destructive combos like cmd+q.
        let quitTask = Task {
            await autoExec.executeTool(name: "press_key", arguments: ["combo": "cmd+q"])
        }
        try await Task.sleep(for: .milliseconds(25))
        let quitReq = try #require(await gate.currentRequest())
        _ = await gate.decide(requestID: quitReq.id, expectedGeneration: 1, expectedCall: quitReq.call, approve: false)
        let quitRes = await quitTask.value
        #expect(quitRes.isError == true)
        #expect(!gui.pressedKeys.contains("cmd+q"))

        // Blocked password manager is always refused regardless of mode.
        let blockedRes = await autoExec.executeTool(name: "open_app", arguments: ["app_name": "1Password"])
        #expect(blockedRes.isError == true)
        #expect(blockedRes.payload["error"] as? String == "blocked_app")
    }

    @Test("FastGUIBackend executes streamed open_url then reads screenshot and finishes with redacted done")
    func fastGUIMultiStepLoop() async throws {
        let gui = MockMacGUIDriver()
        let scope = WindowScopeManager(driver: MockWindowScopeDriver())
        let gate = ApprovalGate(timeoutSeconds: 1)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.com/v1",
            model: "test-model",
            authMode: .bearer,
            secret: "sk-super-secret-xyz"
        )
        actor StepCounter {
            var value = 0
            func next() -> Int { value += 1; return value }
        }
        let counter = StepCounter()

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: gui,
            provider: provider,
            maxSteps: 4,
            actionSettleOverride: { _ in 10 },
            streamTransport: { req, onDelta in
                let step = await counter.next()
                if step == 1 {
                    await onDelta("open_url \"https://www.google.com/search?q=BTC+price\" \"Google Chrome\"\n")
                } else {
                    #expect(req.messages.last?.imageBase64JPEG == "AAAA")
                    await onDelta("done \"BTC is ~$98,000 (token sk-super-secret-xyz)\"\n")
                }
            }
        )

        var collected: [AgentEvent] = []
        let stream = backend.events
        let reader = Task {
            for await ev in stream {
                collected.append(ev)
                if case .terminal = ev { break }
            }
        }
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "mở chrome và check giá BTC"))
        await reader.value

        #expect(gui.openedURLs.count == 1)
        #expect(gui.openedURLs[0].0.absoluteString == "https://www.google.com/search?q=BTC+price")
        #expect(gui.openedURLs[0].1 == "Google Chrome")
        let finalEvent = collected.compactMap { if case .terminal(let t) = $0 { return t }; return nil }.first
        if case .success(let finalText) = finalEvent?.outcome {
            #expect(finalText?.contains("$98,000") == true)
            #expect(finalText?.contains("sk-super-secret-xyz") == false)
            #expect(finalText?.contains("[REDACTED]") == true)
        } else {
            Issue.record("Expected success terminal outcome, got \(String(describing: finalEvent))")
        }
    }

    @Test("LocalProviderDiscovery reads Claude settings, OpenCode config, and avoids /v1/v1 endpoints")
    func providerDiscovery() throws {
        let tmp = try IsolatedTempDirectory(prefix: "fj-provider-test")
        defer { tmp.cleanup() }

        let claudeDir = tmp.url.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let settingsJSON = """
        {
          "env": {
            "ANTHROPIC_BASE_URL": "https://router.example.com/v1",
            "ANTHROPIC_AUTH_TOKEN": "sk-test-token",
            "ANTHROPIC_DEFAULT_SONNET_MODEL": "claude-coding"
          }
        }
        """
        try settingsJSON.write(to: claudeDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        let discovered = try #require(LocalProviderDiscovery.discover(homeDirectory: tmp.url.path, environment: [:]))
        #expect(discovered.protocolKind == .anthropicMessages)
        #expect(discovered.model == "claude-coding")
        #expect(discovered.authMode == .bearer)
        #expect(discovered.endpointURL()?.absoluteString == "https://router.example.com/v1/messages")
        #expect(!discovered.description.contains("sk-test-token"))

        // Also check OpenCode fallback with {env:VAR}
        let tmp2 = try IsolatedTempDirectory(prefix: "fj-opencode-test")
        defer { tmp2.cleanup() }
        let ocDir = tmp2.url.appendingPathComponent(".config/opencode")
        try FileManager.default.createDirectory(at: ocDir, withIntermediateDirectories: true)
        let ocJSON = """
        {
          "model": "myprov/fast-model",
          "provider": {
            "myprov": {
              "npm": "@ai-sdk/openai-compatible",
              "options": {
                "baseURL": "https://api.example.com",
                "apiKey": "{env:MY_KEY}"
              }
            }
          }
        }
        """
        try ocJSON.write(to: ocDir.appendingPathComponent("opencode.json"), atomically: true, encoding: .utf8)
        let ocDiscovered = try #require(LocalProviderDiscovery.discover(homeDirectory: tmp2.url.path, environment: ["MY_KEY": "secret-123"]))
        #expect(ocDiscovered.protocolKind == .openAIChatCompletions)
        #expect(ocDiscovered.endpointURL()?.absoluteString == "https://api.example.com/v1/chat/completions")
    }

    @Test("FastGUIBackend reads live AX window text when Screen Recording is off")
    func axWindowTextFallback() async throws {
        let gui = MockMacGUIDriver()
        gui.isScreenCaptureGranted = false
        gui.frontmost = ("Google Chrome", "com.google.Chrome", "BTC price - Google Search")
        gui.windowText = "Bitcoin | 1,215,216,427.00 | VND | today"
        let scope = WindowScopeManager(driver: MockWindowScopeDriver())
        let gate = ApprovalGate(timeoutSeconds: 1)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.com/v1",
            model: "test-model",
            authMode: .bearer,
            secret: "sk-test"
        )
        actor BoolBox {
            var value = false
            func setTrue() { value = true }
        }
        let sawWindowText = BoolBox()
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: gui,
            provider: provider,
            maxSteps: 2,
            actionSettleOverride: { _ in 5 },
            streamTransport: { req, onDelta in
                #expect(req.maxTokens >= 2048)
                if req.messages.last?.text.contains("1,215,216,427.00") == true {
                    await sawWindowText.setTrue()
                    await onDelta("done \"BTC: 1,215,216,427 VND\"\n")
                }
            }
        )
        var collected: [AgentEvent] = []
        let stream = backend.events
        let reader = Task {
            for await ev in stream {
                collected.append(ev)
                if case .terminal = ev { break }
            }
        }
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check giá BTC"))
        await reader.value
        #expect(await sawWindowText.value == true)
        let term = collected.compactMap { if case .terminal(let t) = $0 { return t }; return nil }.first
        if case .success(let text) = term?.outcome {
            #expect(text?.contains("1,215,216,427") == true)
        } else {
            Issue.record("Expected success outcome")
        }
    }

    @Test("CustomFastGUIConfigStore saves, overrides discovery, and clears cleanly")
    func customFastGUIConfigStore() throws {
        let suiteName = "freejump.test.fastgui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = InMemoryCredentialStore()

        try CustomFastGUIConfigStore.save(
            config: CustomFastGUIConfig(baseURLString: "https://api.example.com/v1", model: "claude-sonnet-4-5"),
            apiKey: "sk_test_custom_key",
            defaults: defaults,
            credentials: store
        )
        let loaded = try #require(LocalProviderDiscovery.discover(
            homeDirectory: "/nonexistent",
            environment: [:],
            defaults: defaults,
            credentials: store
        ))
        #expect(loaded.sourceLabel == "Custom Keychain")
        #expect(loaded.redactedLabel == "api.example.com · claude-sonnet-4-5")
        #expect(!loaded.description.contains("sk_test_custom_key"))

        CustomFastGUIConfigStore.clear(defaults: defaults, credentials: store)
        #expect(CustomFastGUIConfigStore.loadProvider(defaults: defaults, credentials: store) == nil)
    }

    @Test("Live E2E Chrome BTC price check (gated by FREEJUMP_LIVE_E2E=1)")
    func liveE2EChromeBTC() async throws {
        guard ProcessInfo.processInfo.environment["FREEJUMP_LIVE_E2E"] == "1" else { return }
        let provider = try #require(LocalProviderDiscovery.discover())
        let gui = LiveMacGUIDriver()
        let scope = WindowScopeManager()
        let gate = ApprovalGate(timeoutSeconds: 10)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let backend = FastGUIBackend(executor: executor, guiDriver: gui, provider: provider, maxSteps: 5)
        let t0 = Date()
        var finalText = ""
        let stream = backend.events
        let reader = Task {
            for await ev in stream {
                switch ev {
                case .toolCall(let c):
                    print("[LIVE TOOL] \(c.name) \(c.inputSummary)")
                case .toolResult(let r):
                    print("[LIVE RESULT] \(r.name ?? "") err=\(r.isError) \(r.outputSummary)")
                case .terminal(let t):
                    if case .success(let txt) = t.outcome { finalText = txt ?? "" }
                    print("[LIVE TERMINAL] \(t.outcome)")
                    return
                default:
                    break
                }
            }
        }
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "mở chrome và check giá BTC"))
        await reader.value
        let elapsed = Date().timeIntervalSince(t0)
        print(String(format: "[LIVE DONE] elapsed=%.2fs answer=%@", elapsed, finalText))
        #expect(!finalText.isEmpty)
    }
}
