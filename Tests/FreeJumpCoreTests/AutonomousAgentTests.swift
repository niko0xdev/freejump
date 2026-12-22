import Foundation
import Testing
@testable import FreeJumpCore

private final class AutoLockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T
    init(_ value: T) { self.storage = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); defer { lock.unlock() }; storage = newValue }
    }
}

private final class AutoFakeGUIDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted: Bool = true
    var isScreenCaptureGranted: Bool = true
    var frontApp: (appName: String, bundleIdentifier: String?, windowTitle: String) = ("Finder", "com.apple.finder", "Desktop")
    var backgroundTextByPID: [pid_t: String] = [:]
    var runningPIDs: [String: pid_t] = [:]
    var text: String = ""
    var table = ActionableElementSnapshot(appName: "Finder", windowTitle: "Desktop", elements: [])
    var actions: [String] = []
    var captureCalls = 0
    var refuseElementID: Int? = nil

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) { frontApp }
    func frontmostWindowText(maxChars: Int) -> String { String(text.prefix(maxChars)) }
    func windowAppInfo(pid: pid_t, windowTitleHint: String?) -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Slack", "com.tinyspeck.slackmacgap", "#general")
    }
    func windowText(pid: pid_t, windowTitleHint: String?, maxChars: Int) -> String {
        String((backgroundTextByPID[pid] ?? text).prefix(maxChars))
    }
    func windowElementTable(pid: pid_t, windowTitleHint: String?, limit: Int) -> ActionableElementSnapshot {
        ActionableElementSnapshot(
            appName: "Slack",
            windowTitle: "#general",
            elements: [
                ActionableElement(id: 1, role: "AXButton", label: "Activity", centerX: 50, centerY: 50, width: 40, height: 30)
            ]
        )
    }
    func runningAppPID(bundleIdentifiers: [String], appName: String) -> pid_t? {
        for bid in bundleIdentifiers {
            if let pid = runningPIDs[bid] { return pid }
        }
        return runningPIDs[appName]
    }
    func openApp(name: String) -> VerifiedActionOutcome {
        actions.append("open:\(name)")
        if name.lowercased() == "slack" {
            frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#general")
        }
        return .verified(detail: "Opened \(name)")
    }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome {
        actions.append("open_url:\(url.absoluteString)")
        return .verified(detail: "Opened \(url.absoluteString)")
    }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        captureCalls += 1
        return .success(ScreenCaptureResult(
            jpegBase64: "AAAA",
            width: 960,
            height: 600,
            screenWidth: 1440,
            screenHeight: 900,
            frontmostApp: frontApp.appName,
            frontmostTitle: frontApp.windowTitle,
            imagePath: "/tmp/auto-mock.jpg"
        ))
    }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome {
        actions.append("click:\(Int(x)),\(Int(y))")
        return .verified(detail: "Clicked")
    }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        actions.append("type:\(text):\(submit)")
        return .verified(detail: "Typed")
    }
    func pressKey(combo: String) -> VerifiedActionOutcome {
        actions.append("key:\(combo)")
        return .verified(detail: "Pressed \(combo)")
    }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome {
        actions.append("scroll:\(dx),\(dy)")
        return .verified(detail: "Scrolled")
    }
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome {
        .verified(detail: "Dragged")
    }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome {
        .verified(detail: "Moved")
    }
    func frontmostElementTable(limit: Int) -> ActionableElementSnapshot { table }
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        if refuseElementID == id {
            return .refused(reason: "stale_target")
        }
        actions.append("el:\(id)")
        return .verified(detail: "Acted on #\(id)")
    }
}

private final class AutoTestMemoryPrefs: MemoryPreferencesProvider, @unchecked Sendable {
    var isMemoryEnabled: Bool = true
    var isDiscoveryHookEnabled: Bool = false
    var hasShownFirstRunNotice: Bool = true
    var discoveryNudgesEnabled: Bool = false
    var discoveryThreshold: Int = 3
    var suppressedAppKeys: Set<String> = []
    func isBackendEnabled(_ backend: MemoryBackendID) -> Bool { true }
}

@Suite("AutonomousAgent")
struct AutonomousAgentTests {
    private let dummyProvider = DiscoveredAPIProvider(
        sourceLabel: "Test",
        protocolKind: .anthropicMessages,
        baseURLString: "https://example.invalid/v1",
        model: "claude-sonnet-4-6",
        authMode: .bearer,
        secret: "sk-test-autonomous-123",
        fastTextModel: "claude-haiku-4-5"
    )

    private func makeExecutor(
        driver: AutoFakeGUIDriver,
        scopeDriver: MockWindowScopeDriver = MockWindowScopeDriver(),
        memoryStore: SharedMemoryStore? = nil,
        memoryPrefs: AutoTestMemoryPrefs = AutoTestMemoryPrefs()
    ) -> VerifiedActionExecutor {
        let scope = WindowScopeManager(driver: scopeDriver)
        let gate = ApprovalGate(timeoutSeconds: 0.5)
        let memBuilder = memoryStore.map { MemoryContextBuilder(store: $0, preferences: memoryPrefs) }
        return VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            memoryStore: memoryStore,
            memoryBuilder: memBuilder,
            memoryPreferences: memoryPrefs
        )
    }

    @Test("AgentTaskPlan tracks creation, stepDone by index and label, progress summary, and completion")
    func taskPlanLifecycle() {
        var plan = AgentTaskPlan(goal: "Check Slack and reply")
        #expect(!plan.hasPlan)
        #expect(!plan.hasIncompleteSteps)

        plan.setSteps(["Open Slack", "Search Minh", "Read latest message", "Draft reply"])
        #expect(plan.hasPlan)
        #expect(plan.hasIncompleteSteps)
        #expect(plan.currentActiveStep?.index == 1)
        #expect(plan.humanStatusLine() == "Step 1/4: Open Slack")
        #expect(plan.promptSummary().contains("Current plan (0/4 done):"))
        #expect(plan.promptSummary().contains("[>] 1. Open Slack"))

        let done1 = plan.markStepDone(index: 1)
        #expect(done1?.status == .done)
        #expect(plan.currentActiveStep?.index == 2)
        #expect(plan.completedCount == 1)

        let done2 = plan.markStepDone(matching: "minh")
        #expect(done2?.index == 2)
        #expect(plan.currentActiveStep?.index == 3)

        let done3 = plan.markStepDone(matching: "")
        #expect(done3?.index == 3)
        #expect(plan.hasIncompleteSteps)
        #expect(plan.incompleteStepDescriptions == ["#4 Draft reply"])

        plan.markStepDone(index: 4)
        #expect(!plan.hasIncompleteSteps)
        #expect(plan.promptSummary().contains("Current plan (4/4 done):"))
        #expect(plan.humanStatusLine() == nil)
    }

    @Test("FastGUICommandParser parses autonomous planning, asking, and structured tool commands")
    func parserAutonomousCommands() {
        var parser = FastGUICommandParser()
        let raw = [
            #"plan "Open Slack | Find Minh | Reply""#,
            #"step_done 1"#,
            #"step_done "Find Minh""#,
            #"windows"#,
            #"focus_window "win_slack_123456""#,
            #"read_window "win_slack_123456""#,
            #"applescript "notes_read_note" "Todo""#,
            #"safari_read "list_tabs""#,
            #"safari_nav "https://example.com""#,
            #"browser_read 9222"#,
            #"browser_nav "https://example.com" 9223"#,
            #"recall "meeting notes" "Notes""#,
            ""
        ].joined(separator: "\n")

        let cmds = parser.consume(raw) + parser.flush().commands
        #expect(cmds == [
            .plan(["Open Slack", "Find Minh", "Reply"]),
            .stepDone(index: 1, label: nil),
            .stepDone(index: nil, label: "Find Minh"),
            .listWindows,
            .focusWindow(ref: "win_slack_123456"),
            .readWindow(ref: "win_slack_123456"),
            .runAppleScript(templateID: "notes_read_note", path: "Todo"),
            .safariRead(action: "list_tabs", tabHandle: nil),
            .safariNavigate(url: "https://example.com"),
            .browserRead(port: 9222),
            .browserNavigate(url: "https://example.com", port: 9223),
            .recall(query: "meeting notes", app: "Notes")
        ])

        // Multiline ask "..." stays intact.
        var askParser = FastGUICommandParser()
        #expect(askParser.consume("ask \"Which account should I use?\nPersonal or Work?\"\n") == [
            .ask("Which account should I use?\nPersonal or Work?")
        ])

        // Loop continuation semantics.
        #expect(FastGUICommand.wait(milliseconds: 50).continuesAutonomousLoop(isAXOnly: true))
        #expect(FastGUICommand.listWindows.continuesAutonomousLoop(isAXOnly: true))
        #expect(FastGUICommand.readWindow(ref: "win_12345678").continuesAutonomousLoop(isAXOnly: true))
        #expect(FastGUICommand.recall(query: "q", app: nil).continuesAutonomousLoop(isAXOnly: true))
        #expect(FastGUICommand.safariRead(action: "list_tabs", tabHandle: nil).continuesAutonomousLoop(isAXOnly: true))
        #expect(FastGUICommand.browserRead(port: nil).continuesAutonomousLoop(isAXOnly: true))
        #expect(!FastGUICommand.plan(["A"]).continuesAutonomousLoop(isAXOnly: false))
        #expect(!FastGUICommand.ask("?").continuesAutonomousLoop(isAXOnly: false))
        #expect(!FastGUICommand.done("ok").continuesAutonomousLoop(isAXOnly: false))
        #expect(FastGUICommand.focusWindow(ref: "win_12345678").isMutating)
        #expect(FastGUICommand.runAppleScript(templateID: "mail_unread_count", path: nil).isMutating)
        #expect(FastGUICommand.safariNavigate(url: "https://example.com").isMutating)
        #expect(FastGUICommand.browserNavigate(url: "https://example.com", port: nil).isMutating)
        #expect(!FastGUICommand.listWindows.isMutating)
        #expect(!FastGUICommand.recall(query: "q", app: nil).isMutating)
    }

    @Test("FastGUIBackend continues autonomously across plan, windows, recall, and wait turns")
    func continuesAcrossNonMutatingToolsAndPlan() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-auto-mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let memStore = SharedMemoryStore(databaseURL: dir.appendingPathComponent("mem.sqlite"))
        let memPrefs = AutoTestMemoryPrefs()
        _ = try await memStore.insertOrDeduplicate(
            scope: .global,
            kind: .fact,
            text: "Prefer bullet summaries",
            sourceBackend: "user",
            source: .user
        )

        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#general")
        let scopeDriver = MockWindowScopeDriver()
        let winToken = UUID()
        scopeDriver.windows = [
            (winToken, NativeWindowIdentity(pid: 42, launchDate: Date(timeIntervalSince1970: 100), appName: "Slack", title: "#general"))
        ]
        scopeDriver.validTokens = [winToken]
        let executor = makeExecutor(driver: driver, scopeDriver: scopeDriver, memoryStore: memStore, memoryPrefs: memPrefs)
        let stepNum = AutoLockedBox(0)
        let seenPrompts = AutoLockedBox<[String]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 8,
            actionSettleOverride: { _ in 0 },
            memoryStore: memStore,
            memoryPreferences: memPrefs,
            enableAppPreRouter: false,
            streamTransport: { req, onDelta in
                stepNum.value += 1
                seenPrompts.value.append(req.messages.last?.text ?? "")
                switch stepNum.value {
                case 1:
                    await onDelta("plan \"Inspect windows | Check memory | Wait and finish\"\n")
                case 2:
                    await onDelta("windows\n")
                case 3:
                    await onDelta("recall \"summaries\"\n")
                case 4:
                    await onDelta("wait 50\n")
                default:
                    await onDelta("step_done 1\nstep_done 2\nstep_done 3\ndone \"All checks done.\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check open windows and my preference"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(stepNum.value == 5)
        #expect(seenPrompts.value[1].contains("Plan/notes recorded"))
        #expect(seenPrompts.value[2].contains("Slack | #general"))
        #expect(seenPrompts.value[2].contains("win_"))
        #expect(seenPrompts.value[3].contains("Prefer bullet summaries"))
        #expect(terminal?.outcome == .success(finalText: "All checks done."))
    }

    @Test("FastGUIBackend suppresses premature done once when plan has incomplete steps")
    func suppressesPrematureDoneForIncompletePlan() async throws {
        let driver = AutoFakeGUIDriver()
        let executor = makeExecutor(driver: driver)
        let stepNum = AutoLockedBox(0)
        let seenPrompts = AutoLockedBox<[String]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 6,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            streamTransport: { req, onDelta in
                stepNum.value += 1
                seenPrompts.value.append(req.messages.last?.text ?? "")
                switch stepNum.value {
                case 1:
                    await onDelta("plan \"Open app | Verify result\"\nopen \"Slack\"\n")
                case 2:
                    await onDelta("step_done 1\ndone \"Early exit\"\n")
                default:
                    await onDelta("step_done 2\ndone \"Verified complete\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "open slack and verify"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(stepNum.value == 3)
        #expect(seenPrompts.value[2].contains("Suppressed premature done"))
        #expect(seenPrompts.value[2].contains("#2 Verify result"))
        #expect(terminal?.outcome == .success(finalText: "Verified complete"))
    }

    @Test("FastGUIBackend ask pauses cleanly and compacts multi-turn history without stale AX dumps")
    func askAndCompactedMultiTurnHistory() async throws {
        let driver = AutoFakeGUIDriver()
        driver.text = "STALE_AX_DUMP_TOKEN_XYZ_999 " + String(repeating: "Content line ", count: 20)
        driver.table = ActionableElementSnapshot(
            appName: "Finder",
            windowTitle: "Desktop",
            elements: [
                ActionableElement(id: 7, role: "AXButton", label: "STALE_BUTTON_LABEL", centerX: 100, centerY: 100, width: 80, height: 30)
            ]
        )
        let executor = makeExecutor(driver: driver)
        let callCount = AutoLockedBox(0)
        let turn2History = AutoLockedBox<[FastGUIMessage]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 6,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            streamTransport: { req, onDelta in
                callCount.value += 1
                if callCount.value == 1 {
                    await onDelta("note \"Found two folders: Work and Personal\"\nask \"Bạn muốn mở thư mục nào?\"\n")
                } else {
                    turn2History.value = req.messages
                    await onDelta("done \"Đã mở thư mục Work.\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))

        // Turn 1: agent asks user for clarification.
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "mở thư mục của tôi"))
        var term1: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { term1 = t; break }
        }
        #expect(term1?.outcome == .success(finalText: "Bạn muốn mở thư mục nào?"))

        // Turn 2: user answers — wait until backend is idle, then send follow-up on same session.
        driver.text = "FRESH_TEXT_TURN_2 " + String(repeating: "ok ", count: 50)
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "Mở Work"))
        var term2: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { term2 = t; break }
        }
        #expect(term2?.outcome == .success(finalText: "Đã mở thư mục Work."))

        // Verify turn 2 sees compacted summary + question + notes, and NO stale AX dump/element IDs from turn 1.
        #expect(turn2History.value.count == 3) // prev user, prev assistant summary, new user
        let prevUser = turn2History.value[0].text
        let prevAssistant = turn2History.value[1].text
        #expect(prevUser.contains("mở thư mục của tôi"))
        #expect(!prevUser.contains("STALE_AX_DUMP_TOKEN_XYZ_999"))
        #expect(!prevUser.contains("STALE_BUTTON_LABEL"))
        #expect(prevAssistant.contains("Asked user: Bạn muốn mở thư mục nào?"))
        #expect(prevAssistant.contains("Found two folders: Work and Personal"))
    }

    @Test("FastGUIBackend self-recovers on error with full AX table, screenshot, primary model, and guidance")
    func selfRecoveryEscalationOnError() async throws {
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#dev")
        driver.text = String(repeating: "Welcome to #dev channel with plenty of readable text. ", count: 5)
        driver.table = ActionableElementSnapshot(
            appName: "Slack",
            windowTitle: "#dev",
            elements: [
                ActionableElement(id: 1, role: "AXButton", label: "Search", centerX: 100, centerY: 100, width: 80, height: 30),
                ActionableElement(id: 2, role: "AXButton", label: "Activity", centerX: 200, centerY: 100, width: 80, height: 30)
            ]
        )
        driver.refuseElementID = 1
        let executor = makeExecutor(driver: driver)
        let stepNum = AutoLockedBox(0)
        let seenModels = AutoLockedBox<[String?]>([])
        let seenPrompts = AutoLockedBox<[String]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 4,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            perceptionMode: .axFirstVisionOnDemand,
            streamTransport: { req, onDelta in
                stepNum.value += 1
                seenModels.value.append(req.modelOverride)
                seenPrompts.value.append(req.messages.last?.text ?? "")
                if stepNum.value == 1 {
                    await onDelta("click #1\n")
                } else {
                    await onDelta("click #2\ndone \"Recovered via Activity\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check dev updates"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }

        #expect(stepNum.value == 2)
        #expect(seenModels.value == ["claude-haiku-4-5", nil])
        #expect(driver.captureCalls == 1) // forced screenshot on recovery step 2
        #expect(seenPrompts.value[1].contains("RECOVERY NEEDED"))
        #expect(!seenPrompts.value[1].contains("AX diff"))
        #expect(seenPrompts.value[1].contains("#1 button \"Search\""))
        #expect(seenPrompts.value[1].contains("#2 button \"Activity\""))
        #expect(terminal?.outcome == .success(finalText: "Recovered via Activity"))
    }

    @Test("Background pre-router auto-focuses target app before firing foreground keystrokes")
    func backgroundPreRouterAutoFocusesBeforeMutation() async throws {
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Finder", "com.apple.finder", "Desktop")
        driver.runningPIDs["com.tinyspeck.slackmacgap"] = 4242
        driver.backgroundTextByPID[4242] = "Unread message from Alice in #general: Can you review the slide deck?"
        let executor = makeExecutor(driver: driver)
        let stepNum = AutoLockedBox(0)

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 4,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: true,
            perceptionMode: .axOnly,
            streamTransport: { _, onDelta in
                stepNum.value += 1
                if stepNum.value == 1 {
                    await onDelta("press cmd+k\n")
                } else {
                    await onDelta("done \"Opened switcher in Slack\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check slack unreads"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(terminal?.outcome == .success(finalText: "Opened switcher in Slack"))
        // Must open/focus Slack BEFORE pressing cmd+k.
        #expect(driver.actions.count >= 2)
        if driver.actions.count >= 2 {
            #expect(driver.actions[0] == "open:Slack")
            #expect(driver.actions[1] == "key:cmd+k")
        }
    }

    @Test("LocalInstantCommandRouter delegates intentful EN/VI prompts to the autonomous agent")
    func instantRouterDelegatesIntentfulPrompts() {
        let delegated = [
            "mở slack nhắn Minh",
            "mở mail gửi thư",
            "open chrome login",
            "mở notes tạo ghi chú",
            "open safari download pdf",
            "mở spotify play jazz"
        ]
        for prompt in delegated {
            #expect(LocalInstantCommandRouter.match(prompt) == nil, "Expected AI delegation for '\(prompt)'")
        }
        // Simple single-step app launch still uses 0ms path.
        #expect(LocalInstantCommandRouter.match("mở slack")?.toolName == "open_app")
    }

    @Test("FastGUIBackend defaults to low reasoning effort and only escalates to medium on recovery")
    func defaultsToLowReasoningEffortAndEscalatesOnRecovery() async throws {
        let primaryOnlyProvider = DiscoveredAPIProvider(
            sourceLabel: "TestPrimaryOnly",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.invalid/v1",
            model: "claude-sonnet-4-6",
            authMode: .bearer,
            secret: "sk-test-effort-123",
            fastTextModel: nil
        )
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#dev")
        driver.text = String(repeating: "Readable channel content. ", count: 10)
        driver.table = ActionableElementSnapshot(
            appName: "Slack",
            windowTitle: "#dev",
            elements: [
                ActionableElement(id: 1, role: "AXButton", label: "Broken", centerX: 100, centerY: 100, width: 80, height: 30),
                ActionableElement(id: 2, role: "AXButton", label: "Activity", centerX: 200, centerY: 100, width: 80, height: 30)
            ]
        )
        driver.refuseElementID = 1
        let executor = makeExecutor(driver: driver)
        let stepNum = AutoLockedBox(0)
        let seenEfforts = AutoLockedBox<[String]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: primaryOnlyProvider,
            maxSteps: 5,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            perceptionMode: .axFirstVisionOnDemand,
            streamTransport: { req, onDelta in
                stepNum.value += 1
                seenEfforts.value.append(req.reasoningEffort)
                switch stepNum.value {
                case 1:
                    await onDelta("plan \"Open Activity | Summarize\"\nclick #2\n")
                case 2:
                    await onDelta("click #1\n")
                default:
                    await onDelta("click #2\ndone \"Recovered\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check dev activity"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(seenEfforts.value == ["low", "low", "medium"])
        #expect(terminal?.outcome == .success(finalText: "Recovered"))
    }

    @Test("FastGUIBackend does not stall on done after executed actions if model omitted step_done")
    func doesNotStallOnDoneAfterActionsWithoutStepDone() async throws {
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#general")
        driver.text = String(repeating: "Plenty of text so no screenshot is required. ", count: 8)
        let executor = makeExecutor(driver: driver)
        let stepNum = AutoLockedBox(0)
        let seenModels = AutoLockedBox<[String?]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 6,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            perceptionMode: .axFirstVisionOnDemand,
            streamTransport: { req, onDelta in
                stepNum.value += 1
                seenModels.value.append(req.modelOverride)
                if stepNum.value == 1 {
                    await onDelta("plan \"Open Slack | Check messages\"\nopen \"Slack\"\n")
                } else {
                    await onDelta("done \"Finished without step_done\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "open slack and check"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(stepNum.value == 2)
        #expect(seenModels.value == ["claude-haiku-4-5", "claude-haiku-4-5"])
        #expect(terminal?.outcome == .success(finalText: "Finished without step_done"))
    }

    @Test("AppIntentPreRouter matches Gemini app and dynamic running apps while skipping Gemini CLI and blocked apps")
    func preRouterMatchesGeminiAndDynamicRunningApps() {
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "check xem gemini app đang dùng model nào")?.id == "gemini")
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "check gemini cli version") == nil)

        let running: [(appName: String, bundleIdentifier: String?)] = [
            ("Linear", "com.linear"),
            ("1Password", "com.1password.1password")
        ]
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "xem task trên Linear", runningApps: running)?.appName == "Linear")
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "check 1Password vault", runningApps: running) == nil)
    }

    @Test("FastGUIBackend disables thinking on normal low-effort steps and enables it on recovery")
    func disablesThinkingOnLowEffortAndEnablesOnRecovery() async throws {
        let primaryOnly = DiscoveredAPIProvider(
            sourceLabel: "TestPrimary",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.invalid/v1",
            model: "claude-sonnet-4-6",
            authMode: .bearer,
            secret: "sk-test-think-123",
            fastTextModel: nil
        )
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Gemini", "com.google.GeminiMacOS", "Gemini")
        driver.text = String(repeating: "Gemini 2.5 Pro active. ", count: 10)
        driver.table = ActionableElementSnapshot(
            appName: "Gemini",
            windowTitle: "Gemini",
            elements: [
                ActionableElement(id: 1, role: "AXButton", label: "Broken", centerX: 100, centerY: 100, width: 80, height: 30),
                ActionableElement(id: 2, role: "AXButton", label: "Model", centerX: 200, centerY: 100, width: 80, height: 30)
            ]
        )
        driver.refuseElementID = 1
        let executor = makeExecutor(driver: driver)
        let stepNum = AutoLockedBox(0)
        let seenDisableThinking = AutoLockedBox<[Bool]>([])
        let seenEfforts = AutoLockedBox<[String]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: primaryOnly,
            maxSteps: 4,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            perceptionMode: .axFirstVisionOnDemand,
            streamTransport: { req, onDelta in
                stepNum.value += 1
                seenDisableThinking.value.append(req.disableThinking)
                seenEfforts.value.append(req.reasoningEffort)
                if stepNum.value == 1 {
                    await onDelta("click #1\n")
                } else {
                    await onDelta("done \"Recovered\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check gemini model"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(seenDisableThinking.value == [true, false])
        #expect(seenEfforts.value == ["low", "medium"])
        #expect(terminal?.outcome == .success(finalText: "Recovered"))
    }

    @Test("FastGUIBackend retries HTTP 400 with disableThinking=false while keeping fast Anthropic options")
    func retriesHTTP400DisablingOnlyThinkingDisable() async throws {
        let primaryOnly = DiscoveredAPIProvider(
            sourceLabel: "TestProxy",
            protocolKind: .anthropicMessages,
            baseURLString: "https://example.invalid/v1",
            model: "claude-sonnet-4-6",
            authMode: .bearer,
            secret: "sk-test-proxy-123",
            fastTextModel: nil
        )
        let driver = AutoFakeGUIDriver()
        driver.text = String(repeating: "Readable Gemini window text. ", count: 10)
        let executor = makeExecutor(driver: driver)
        let attempts = AutoLockedBox<[(fast: Bool, disableThinking: Bool)]>([])

        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: primaryOnly,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            streamTransport: { req, onDelta in
                attempts.value.append((req.useFastAnthropicOptions, req.disableThinking))
                if req.disableThinking {
                    throw FastGUIStreamError.httpStatus(400, "thinking.type=disabled unsupported")
                }
                await onDelta("done \"Fallback succeeded\"\n")
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "check gemini model"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(attempts.value.count == 2)
        #expect(attempts.value[0].fast == true && attempts.value[0].disableThinking == true)
        #expect(attempts.value[1].fast == true && attempts.value[1].disableThinking == false)
        #expect(terminal?.outcome == .success(finalText: "Fallback succeeded"))
    }
}
