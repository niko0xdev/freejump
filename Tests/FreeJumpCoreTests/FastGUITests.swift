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

        // Multiline done "..." must preserve the entire Markdown body without truncating at line 1.
        var mlParser = FastGUICommandParser()
        #expect(mlParser.consume("done \"Đã mở Chrome và check giá BTC:\n- **Giá**: 1,215,216,427 VND\n").isEmpty)
        let doneCmds = mlParser.consume("- **24h**: -0.83%\"\n")
        #expect(doneCmds == [.done("Đã mở Chrome và check giá BTC:\n- **Giá**: 1,215,216,427 VND\n- **24h**: -0.83%")])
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
            config: CustomFastGUIConfig(baseURLString: "https://api.zrouter.space/v1", model: "claude-coding[1m]"),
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
        #expect(loaded.redactedLabel == "api.zrouter.space · claude-coding[1m]")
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
