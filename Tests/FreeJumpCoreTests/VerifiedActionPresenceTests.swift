import AppKit
import Foundation
import Testing
@testable import FreeJumpCore

private final class PresenceFakeAPITierDriver: APITierDriver, @unchecked Sendable {
    func runShortcut(name: String, input: String?) async -> Result<String, APITierError> { .success("ok") }
    func runAppleScript(template: VettedAppleScriptTemplate, path: String?) async -> Result<String, APITierError> { .success("ok") }
    func callSafariMCP(toolName: String, arguments: [String: Any]) async -> Result<String, APITierError> { .success("ok") }
}

private final class PresenceFakeWindowDriver: WindowScopeDriver, @unchecked Sendable {
    var isTrusted = true
    let winToken = UUID()
    let btnHandle = UUID()
    let fieldHandle = UUID()
    let winFrame = AgentPresenceRect(x: 100, y: 120, width: 800, height: 600)
    let btnFrame = AgentPresenceRect(x: 200, y: 300, width: 120, height: 36)
    let fieldFrame = AgentPresenceRect(x: 200, y: 200, width: 300, height: 32)
    lazy var identity = NativeWindowIdentity(pid: 9999, launchDate: Date(timeIntervalSince1970: 100), appName: "Slack", title: "General", bundleIdentifier: "com.tinyspeck.slackmacgap")

    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] {
        [(winToken, identity)]
    }
    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool {
        token == winToken
    }
    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        ([
            RawAXElementEntry(localHandle: btnHandle, role: "AXButton", label: "Open Channel", value: nil, actions: ["AXPress"], depth: 1, frame: btnFrame),
            RawAXElementEntry(localHandle: fieldHandle, role: "AXTextField", label: "Search", value: "old-value", isSettable: true, depth: 1, frame: fieldFrame),
        ], false)
    }
    func windowFrame(_ token: UUID, matching identity: NativeWindowIdentity) -> AgentPresenceRect? { winFrame }
    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome { .verified(detail: "pressed") }
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome { .verified(detail: "set") }
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome { .verified(detail: "focused") }
}

private final class PresenceFakeGUIDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted = true
    var isScreenCaptureGranted = true
    var failNext = false

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Slack", "com.tinyspeck.slackmacgap", "General")
    }
    func frontmostWindowFrame() -> CGRect? {
        CGRect(x: 100, y: 120, width: 800, height: 600)
    }
    func openApp(name: String) -> VerifiedActionOutcome { failNext ? .refused(reason: "nope") : .verified(detail: "opened") }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "url") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        if failNext { return .failure(.captureFailed) }
        return .success(ScreenCaptureResult(jpegBase64: "AA==", width: 800, height: 600, screenWidth: 1440, screenHeight: 900, frontmostApp: "Slack", frontmostTitle: "General", imagePath: "/tmp/x.jpg"))
    }
    func captureWindow(_ target: WindowScopeManager.ResolvedWindowTarget, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        if failNext { return .failure(.captureFailed) }
        return .success(ScreenCaptureResult(jpegBase64: "AA==", width: 800, height: 600,
            screenWidth: 800, screenHeight: 600, frontmostApp: target.info.appName,
            frontmostTitle: target.info.title, imagePath: ""))
    }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { failNext ? .refused(reason: "err") : .verified(detail: "clicked") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "typed") }
    func pasteText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "pasted") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "key") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "scrolled") }
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome { .verified(detail: "dragged") }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome { .verified(detail: "moved") }
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome { failNext ? .refused(reason: "err") : .verified(detail: "acted") }
    func frontmostWindowText(maxChars: Int) -> String { "Hello from Slack channel" }
    func frontmostElementTable(limit: Int) -> ActionableElementSnapshot {
        ActionableElementSnapshot(appName: "Slack", windowTitle: "General", elements: [
            ActionableElement(id: 1, role: "AXButton", label: "Open Channel", centerX: 260, centerY: 318, width: 120, height: 36)
        ])
    }
}

private final class GenBox: @unchecked Sendable {
    var value: UInt64 = 1
}

private struct PresenceFakeWebSearchDriver: WebSearchDriver {
    func search(query: String, maxResults: Int) async -> Result<String, WebSearchError> {
        .success("fake search result for \(query)")
    }
}

private struct PresenceFakeMobileDriver: MobileDeviceDriver {
    func execute(_ request: MobileDeviceRequest) async -> Result<String, MobileControlError> {
        .success("fake mobile ok")
    }
}

@Suite("VerifiedActionExecutor, TurnCoordinator, and FastGUI presence")
struct VerifiedActionPresenceTests {
    private func makeIsolatedMemory() -> (SharedMemoryStore, InMemoryMemoryPreferences) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fj-presence-mem-\(UUID().uuidString).sqlite")
        let store = SharedMemoryStore(databaseURL: url)
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: true)
        return (store, prefs)
    }

    @Test("All 22 MacToolName tools emit expected phase sequences and never leak typed text")
    func all22ToolsEmitPhases() async {
        let sink = RecordingAgentPresenceSink()
        let winDriver = PresenceFakeWindowDriver()
        let scope = WindowScopeManager(driver: winDriver)
        let windows = scope.refreshAvailableWindows()
        scope.setScopedWindows(windows.map(\.windowRef))
        let winRef = windows[0].windowRef

        let gui = PresenceFakeGUIDriver()
        let gate = ApprovalGate(timeoutSeconds: 5)
        let gen = GenBox()
        let (memStore, memPrefs) = makeIsolatedMemory()

        let apiFake = PresenceFakeAPITierDriver()
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { gen.value },
            autoApproveSafeActionsProvider: { true },
            presenceSink: sink,
            backendProvider: { .claudeCode },
            memoryStore: memStore,
            memoryPreferences: memPrefs,
            apiTierDriver: apiFake,
            webSearchDriver: PresenceFakeWebSearchDriver(),
            mobileDriver: PresenceFakeMobileDriver()
        )

        let sentinel = "SUPER_SECRET_SENTINEL_98765"

        let cases: [(MacToolName, () -> [String: Any], [AgentPresencePhase])] = [
            (.listScopedWindows, { [:] }, [.looking, .done]),
            (.readWindow, { ["window_ref": winRef] }, [.looking, .done]),
            (.captureScreen, { ["window_ref": winRef] }, [.looking, .done]),
            (.memoryRecall, { ["query": "slack"] }, [.looking, .done]),
            (.focusWindow, { ["window_ref": winRef] }, [.acting, .done]),
            (.press, {
                let s = try! scope.readWindow(windowRef: winRef)
                return ["element_ref": s.nodes[0].elementRef]
            }, [.acting, .done]),
            (.setValue, {
                let s = try! scope.readWindow(windowRef: winRef)
                return ["element_ref": s.nodes[1].elementRef, "text": sentinel]
            }, [.acting, .done]),
            (.openApp, { ["app_name": "Slack"] }, [.acting, .done]),
            (.openURL, { ["url": "https://example.com"] }, [.acting, .done]),
            (.click, { ["x": 150, "y": 250, "button": "left", "clicks": 1] }, [.acting, .done]),
            (.typeText, { ["text": sentinel, "submit": false] }, [.acting, .done]),
            (.pasteText, { ["text": sentinel, "submit": false] }, [.acting, .done]),
            (.pressKey, { ["combo": "cmd+k"] }, [.acting, .done]),
            (.scroll, { ["x": 150, "y": 250, "dx": 0, "dy": -120] }, [.acting, .done]),
            (.drag, { ["x1": 100, "y1": 100, "x2": 200, "y2": 200] }, [.acting, .done]),
            (.moveMouse, { ["x": 150, "y": 250] }, [.acting, .done]),
            (.memoryRemember, { ["scope": "app", "kind": "tip", "text": "Use Cmd+K for quick switch", "app": "Slack"] }, [.acting, .done]),
            (.spawnSubtask, { ["plan_json": #"{"subtasks":[{"id":"s1","title":"Check","instruction":"Read Slack","resourceClass":"background_read","assignedApps":["Slack"],"dependencies":[],"maxSteps":3,"timeoutSeconds":20,"backendHint":"fast_gui"}]}"#] }, [.thinking, .done]),
            (.runShortcut, { ["name": "Morning Check"] }, []),
            (.runAppleScript, { ["template_id": "mail_unread_count"] }, [.awaitingApproval, .failed]),
            (.safariRead, { ["action": "list_tabs"] }, [.looking]),
            (.safariNavigate, { ["action": "navigate_to_url", "url": "https://example.com"] }, []),
            (.chromiumRead, { ["port": 9222] }, [.looking]),
            (.chromiumNavigate, { ["url": "https://example.com"] }, []),
            (.chromiumWebMCP, { ["action": "list"] }, []),
            (.vaultFill, { ["entry_id": "missing", "field": "password"] }, []),
            (.chromiumTabs, { ["action": "list"] }, []),
            (.chromiumAct, { ["action": "click", "x": 10, "y": 20] }, []),
            (.chromiumScrape, { ["mode": "records"] }, []),
            (.webSearch, { ["query": "swift"] }, []),
            (.mobileControl, { ["platform": "android", "action": "list_devices"] }, []),
            (.invokeMenu, { ["window_ref": winRef, "menu_path": ["File", "Save"]] }, []),
            (.verifyState, { ["window_ref": winRef, "expect_contains": "Save"] }, []),
        ]

        // Ensure table covers EVERY case in MacToolName.
        #expect(Set(cases.map(\.0)) == Set(MacToolName.allCases))

        for (tool, makeArgs, expectedPhases) in cases {
            let args = makeArgs()
            sink.reset()
            if tool == .runAppleScript {
                let denyTask = Task {
                    for _ in 0..<20 {
                        if let req = await gate.currentRequest() {
                            _ = await gate.decide(requestID: req.id, expectedGeneration: req.generation, expectedCall: req.call, approve: false)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                }
                _ = await executor.executeTool(name: tool.rawValue, arguments: args)
                await denyTask.value
            } else {
                _ = await executor.executeTool(name: tool.rawValue, arguments: args)
            }
            let phases = sink.events.map(\.phase)
            #expect(phases == expectedPhases, "Tool \(tool.rawValue) emitted \(phases), expected \(expectedPhases)")
            for ev in sink.events {
                #expect(!ev.label.contains(sentinel), "Sentinel leaked in label for \(tool.rawValue): \(ev.label)")
                #expect(ev.backend == .claudeCode)
                #expect(ev.generation == gen.value)
            }
        }
    }

    @Test("Approval awaitingApproval clears with failed on deny, and stale generation emits nothing")
    func approvalAndStaleGeneration() async {
        let sink = RecordingAgentPresenceSink()
        let scope = WindowScopeManager(driver: PresenceFakeWindowDriver())
        let gui = PresenceFakeGUIDriver()
        let gate = ApprovalGate(timeoutSeconds: 5)
        let gen = GenBox()

        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { gen.value },
            autoApproveSafeActionsProvider: { false },
            presenceSink: sink,
            backendProvider: { .fastGUI }
        )

        let task = Task {
            await executor.executeTool(name: "click", arguments: ["x": 100, "y": 100, "button": "left", "clicks": 1])
        }
        // Wait for approval request to appear
        var req: MacApprovalRequest? = nil
        for _ in 0..<40 {
            if let r = await gate.currentRequest() {
                req = r
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(req != nil)
        #expect(sink.events.last?.phase == .awaitingApproval)

        // Deny
        let denied = await gate.decide(requestID: req!.id, expectedGeneration: req!.generation, expectedCall: req!.call, approve: false)
        #expect(denied == true)
        _ = await task.value
        #expect(sink.events.map(\.phase) == [.awaitingApproval, .failed])

        // Stale generation emits nothing after bump
        sink.reset()
        let staleTask = Task {
            await executor.executeTool(name: "list_scoped_windows", arguments: [:])
        }
        try? await Task.sleep(for: .milliseconds(5))
        _ = await staleTask.value
        #expect(sink.events.allSatisfy { $0.generation == gen.value })

        sink.reset()
        let approvalTask2 = Task {
            await executor.executeTool(name: "click", arguments: ["x": 100, "y": 100, "button": "left", "clicks": 1])
        }
        var req2: MacApprovalRequest? = nil
        for _ in 0..<40 {
            if let r = await gate.currentRequest() {
                req2 = r
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(req2 != nil)
        let preBumpCount = sink.count
        gen.value = 99
        _ = await gate.decide(requestID: req2!.id, expectedGeneration: req2!.generation, expectedCall: req2!.call, approve: true)
        _ = await approvalTask2.value
        // No acting/done emitted for the invalidated generation 1
        #expect(sink.count == preBumpCount)

        // Fast GUI element action never leaks sentinel text
        sink.reset()
        let elem = ActionableElement(id: 1, role: "AXTextField", label: "Message", value: "HIDDEN_VAL", centerX: 200, centerY: 200, width: 120, height: 30)
        let elemTask = Task {
            await executor.executeElementAction(id: 1, action: .type(text: "SECRET_TYPED_999", submit: false), element: elem)
        }
        for _ in 0..<40 {
            if let r = await gate.currentRequest() {
                _ = await gate.decide(requestID: r.id, expectedGeneration: r.generation, expectedCall: r.call, approve: true)
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        _ = await elemTask.value
        for ev in sink.events {
            #expect(!ev.label.contains("SECRET_TYPED_999"))
            #expect(!ev.label.contains("HIDDEN_VAL"))
        }
    }

    @Test("TurnCoordinator emits one thinking and one terminal presence event per turn")
    func coordinatorLifecyclePresence() async {
        let sink = RecordingAgentPresenceSink()
        let coordinator = TurnCoordinator(presenceSink: sink)
        let fake = FakeAgentBackend(kind: .claudeCode) { turn, _, cont in
            cont.yield(.permissionRequest(PermissionRequestEvent(requestID: "p1", toolName: "bash", summary: "ls")))
            cont.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .success(finalText: "ok"))))
        }
        let profile = RouterProfileV2.cliDefault(permissionMode: .ask)
        await coordinator.configureSession(backend: fake, executablePath: "/bin/fake", profile: profile, secret: "", workspaceURL: URL(fileURLWithPath: "/tmp"))
        _ = try? await coordinator.send(prompt: "hello")
        for _ in 0..<30 {
            if await coordinator.snapshot().isBusy == false { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        let phases = sink.events.map(\.phase)
        #expect(phases.filter { $0 == .thinking }.count == 1)
        #expect(phases.contains(.awaitingApproval))
        #expect(phases.last == .done)

        // Cancellation emits failed
        sink.reset()
        let slowFake = FakeAgentBackend(kind: .codex) { _, _, _ in
            try? await Task.sleep(for: .seconds(10))
        }
        await coordinator.configureSession(backend: slowFake, executablePath: "/bin/fake", profile: profile, secret: "", workspaceURL: URL(fileURLWithPath: "/tmp"))
        _ = try? await coordinator.send(prompt: "wait")
        try? await Task.sleep(for: .milliseconds(30))
        await coordinator.stop()
        #expect(sink.events.contains { $0.phase == .thinking })
        #expect(sink.events.last?.phase == .failed)
    }

    @Test("FastGUIBackend emits presence events across steps with fake driver")
    func fastGUIPresence() async {
        let sink = RecordingAgentPresenceSink()
        let scope = WindowScopeManager(driver: PresenceFakeWindowDriver())
        let gui = PresenceFakeGUIDriver()
        let gate = ApprovalGate(timeoutSeconds: 5)
        let (memStore, memPrefs) = makeIsolatedMemory()
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            presenceSink: sink,
            backendProvider: { .fastGUI },
            memoryStore: memStore,
            memoryPreferences: memPrefs
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "test",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.com/v1",
            model: "test",
            authMode: .bearer,
            secret: "sk-test-secret"
        )
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: gui,
            provider: provider,
            presenceSink: sink,
            memoryStore: memStore,
            memoryPreferences: memPrefs,
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            streamTransport: { _, onDelta in
                await onDelta("say \"Checking Slack\"\n")
                await onDelta("click #1\n")
                await onDelta("done \"All clear\"\n")
            }
        )
        let profile = RouterProfileV2.cliDefault(permissionMode: .auto)
        try? await backend.start(session: AgentSessionConfig(
            sessionID: UUID(),
            generation: 1,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try? await backend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "check slack"))
        for await ev in backend.events {
            if case .terminal = ev { break }
        }
        let phases = sink.events.map(\.phase)
        #expect(phases.contains(.looking))
        #expect(phases.contains(.thinking))
        #expect(phases.contains(.acting))
        #expect(phases.contains(.done))
    }
}
