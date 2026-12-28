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
        } else if name.lowercased() == "notion" {
            return .refused(reason: "Application '\(name)' was not found on this Mac.")
        }
        return .verified(detail: "Opened \(name)")
    }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome {
        actions.append("open_url:\(url.absoluteString)|app=\(appName ?? "default")")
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

    @Test("Background pre-router refuses foreground commands throughout the turn")
    func backgroundPreRouterRefusesForegroundMutation() async throws {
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
                } else if stepNum.value == 2 {
                    await onDelta("open \"Slack\"\n")
                } else {
                    await onDelta("done \"Read Slack in the background\"\n")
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
        #expect(terminal?.outcome == .success(finalText: "Read Slack in the background"))
        #expect(driver.actions.isEmpty)
    }

    @Test("An explicit background turn reads and writes only the addressed window element")
    func backgroundScopedWrite() async throws {
        let driver = AutoFakeGUIDriver()
        driver.text = "unrelated foreground document"
        let ax = MockWindowScopeDriver()
        let a = UUID(), b = UUID()
        let fieldA = UUID(), fieldB = UUID()
        let launch = Date()
        ax.windows = [
            (a, NativeWindowIdentity(pid: 42, launchDate: launch, appName: "Fixture", title: "A")),
            (b, NativeWindowIdentity(pid: 42, launchDate: launch, appName: "Fixture", title: "B"))
        ]
        ax.validTokens = [a, b]
        ax.nodesByToken[a] = [
            RawAXElementEntry(localHandle: fieldA, role: "AXTextField", label: "Draft", value: "", isSettable: true),
            RawAXElementEntry(role: "AXTextField", label: "Password", value: nil, isSecure: true, isSettable: true)
        ]
        ax.nodesByToken[b] = [
            RawAXElementEntry(localHandle: fieldB, role: "AXTextField", label: "Draft", value: "", isSettable: true)
        ]
        let scope = WindowScopeManager(driver: ax)
        let executor = VerifiedActionExecutor(
            scope: scope, approvalGate: ApprovalGate(), guiDriver: driver,
            generationProvider: { 1 }, autoApproveSafeActionsProvider: { true }
        )
        let backend = FastGUIBackend(
            executor: executor, guiDriver: driver, provider: dummyProvider, maxSteps: 4,
            actionSettleOverride: { _ in 0 }, enableAppPreRouter: true, perceptionMode: .axFirstVisionOnDemand,
            streamTransport: { req, onDelta in
                let prompt = req.messages.last?.text ?? ""
                #expect(!prompt.contains("unrelated foreground document"))
                if prompt.contains("set_value: set") {
                    await onDelta("done \"Draft updated\"\n")
                } else if let range = prompt.range(of: #"writable_ref=el_[a-zA-Z0-9_-]+"#, options: .regularExpression) {
                    let ref = prompt[range].dropFirst("writable_ref=".count)
                    #expect(prompt.components(separatedBy: "writable_ref=").count == 2)
                    await onDelta("set_value \"\(ref)\" \"Hello from the background\"\n")
                } else if let range = prompt.range(of: #"win_[a-zA-Z0-9_-]+ \| Fixture \| A"#, options: .regularExpression),
                          let ref = prompt[range].split(separator: " ").first {
                    await onDelta("read_window \"\(ref)\"\n")
                } else {
                    await onDelta("windows\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto), secret: "",
            workspaceURL: FileManager.default.temporaryDirectory
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "Replace the draft in window A in the background"))
        for await event in backend.events {
            if case .terminal(let terminal) = event {
                #expect(terminal.outcome == .success(finalText: "Draft updated"))
                break
            }
        }
        #expect(ax.setValueCalls.map(\.0) == [fieldA])
        #expect(ax.setValueCalls.map(\.1) == ["Hello from the background"])
        #expect(ax.focusCalls == 0)
        #expect(driver.actions.isEmpty)
        #expect(driver.captureCalls == 0)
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

    @Test("FastGUICommandParser strips <think> blocks and detects leaked DSML/XML tool markup")
    func parserStripsThinkBlocksAndDetectsLeakedMarkup() {
        var parser = FastGUICommandParser()
        let raw = """
        <think>
        open "ShouldNotRun"
        click 10 20
        </think>
        <think>inline note</think> say "Thinking done"
        done "Ready"
        """
        let cmds = parser.consume(raw + "\n") + parser.flush().commands
        #expect(cmds == [
            .say("Thinking done"),
            .done("Ready")
        ])

        #expect(FastGUICommandParser.containsLeakedToolMarkup(#"<｜DSML｜ calls><｜DSML｜ invoke name="open_url">"#))
        #expect(FastGUICommandParser.containsLeakedToolMarkup(#"<|DSML| invoke>"#))
        #expect(FastGUICommandParser.containsLeakedToolMarkup(#"<function_calls><invoke name="click">"#))
        #expect(FastGUICommandParser.containsLeakedToolMarkup(#"<tool_call>{}</tool_call>"#))
        #expect(FastGUICommandParser.containsLeakedToolMarkup(#"<rfl:parameter name="command">click 370 100 right</rfl:parameter>"#))
        #expect(!FastGUICommandParser.containsLeakedToolMarkup(#"done "Bitcoin is $90k""#))
        #expect(FastGUICommandParser.looksLikeMalformedCommand(#"press #8 "AXPick""#))
        #expect(!FastGUICommandParser.looksLikeMalformedCommand("Đã hoàn tất kiểm tra."))
        var p = FastGUICommandParser()
        let axCmds = p.consume("press #8 \"AXPick\"\npress #9 \"AXDelete\"\n")
        #expect(axCmds == [
            .elementAction(id: 8, actionName: "AXPick"),
            .elementAction(id: 9, actionName: "AXDelete")
        ])
    }

    @Test("FastGUIBackend retries leaked DSML markup and empty fastTextModel responses on primary model")
    func retriesLeakedMarkupAndEmptyFastResponse() async throws {
        // 1. Leaked DSML markup triggers retry with primary model and format reminder.
        let driver1 = AutoFakeGUIDriver()
        driver1.text = String(repeating: "Readable Chrome search text for fast model routing. ", count: 4)
        let exec1 = makeExecutor(driver: driver1)
        let attempts1 = AutoLockedBox<[(model: String?, lastPrompt: String)]>([])
        let backend1 = FastGUIBackend(
            executor: exec1,
            guiDriver: driver1,
            provider: dummyProvider,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            streamTransport: { req, onDelta in
                attempts1.value.append((req.modelOverride, req.messages.last?.text ?? ""))
                if attempts1.value.count == 1 {
                    await onDelta(#"<｜DSML｜ calls><｜DSML｜ invoke name="open_url">https://example.com</｜DSML｜ invoke>"#)
                } else {
                    await onDelta("done \"Clean answer\"\n")
                }
            }
        )
        try await backend1.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend1.send(turn: AgentTurnRequest(generation: 1, prompt: "search btc"))
        var term1: TerminalEvent?
        for await ev in backend1.events {
            if case .terminal(let t) = ev { term1 = t; break }
        }
        #expect(attempts1.value.count == 2)
        #expect(attempts1.value[0].model == "claude-haiku-4-5")
        #expect(attempts1.value[1].model == nil)
        #expect(attempts1.value[1].lastPrompt.contains("raw XML/DSML tool markup"))
        #expect(term1?.outcome == .success(finalText: "Clean answer"))

        // 2. Empty fastTextModel response escalates to primary model; if still empty, avoids jargon.
        let driver2 = AutoFakeGUIDriver()
        driver2.text = String(repeating: "Readable window text for fast model routing. ", count: 4)
        let exec2 = makeExecutor(driver: driver2)
        let models2 = AutoLockedBox<[String?]>([])
        let backend2 = FastGUIBackend(
            executor: exec2,
            guiDriver: driver2,
            provider: dummyProvider,
            maxSteps: 2,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            streamTransport: { req, _ in
                models2.value.append(req.modelOverride)
            }
        )
        try await backend2.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend2.send(turn: AgentTurnRequest(generation: 1, prompt: "hi"))
        var term2: TerminalEvent?
        for await ev in backend2.events {
            if case .terminal(let t) = ev { term2 = t; break }
        }
        #expect(models2.value == ["claude-haiku-4-5", nil])
        if case .success(let text) = term2?.outcome {
            #expect(text?.contains("Settings → Agents") == false)
            #expect(text?.contains("Please try again") == true)
        } else {
            Issue.record("Expected non-jargon fallback text")
        }
    }

    @Test("FastGUIBackend remembers browser for open_url and falls back to web URL for uninstalled web apps")
    func browserMemoryAndWebFallback() async throws {
        let driver = AutoFakeGUIDriver()
        let executor = makeExecutor(driver: driver)
        let step = AutoLockedBox(0)
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 4,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            streamTransport: { _, onDelta in
                step.value += 1
                if step.value == 1 {
                    await onDelta("open \"Safari\"\nopen_url \"https://example.com\"\nopen \"Notion\"\n")
                } else {
                    await onDelta("done \"Opened web apps\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "open safari and notion"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(terminal?.outcome == .success(finalText: "Opened web apps"))
        #expect(driver.actions.contains("open:Safari"))
        #expect(driver.actions.contains("open_url:https://example.com|app=Safari"))
        #expect(driver.actions.contains("open_url:https://www.notion.so|app=Safari"))
    }

    @Test("Explicit open with read-only clause opens non-running app in foreground instead of blocking")
    func explicitOpenReadOnlyUsesForeground() async throws {
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Finder", "com.apple.finder", "Desktop")
        // System Settings is NOT in driver.runningPIDs.
        let executor = makeExecutor(driver: driver)
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: true,
            perceptionMode: .axOnly,
            streamTransport: { _, onDelta in
                await onDelta("done \"Opened settings\"\n")
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(
            generation: 1,
            prompt: "Mở Cài đặt hệ thống, tìm mục Màn hình rồi cho biết độ phân giải. Chỉ đọc."
        ))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(driver.actions.contains("open:System Settings"))
        #expect(terminal?.outcome == .success(finalText: "Opened settings"))
    }

    @Test("ask command emits needsInput and TurnCoordinator surfaces then clears needsUserInput", .timeLimit(.minutes(1)))
    func askSetsAndClearsNeedsUserInput() async throws {
        let driver = AutoFakeGUIDriver()
        let executor = makeExecutor(driver: driver)
        let call = AutoLockedBox(0)
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            streamTransport: { _, onDelta in
                call.value += 1
                if call.value == 1 {
                    await onDelta("ask \"Bạn muốn gửi cho ai?\"\n")
                } else {
                    await onDelta("done \"Xong rồi.\"\n")
                }
            }
        )
        let coordinator = TurnCoordinator()
        await coordinator.configureSession(
            backend: backend,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        let (snapshots, continuation) = AsyncStream<TurnCoordinatorSnapshot>.makeStream()
        let listener = await coordinator.addListener { continuation.yield($0) }
        defer {
            continuation.finish()
            Task { await coordinator.removeListener(listener) }
        }
        var updates = snapshots.makeAsyncIterator()

        func terminalSnapshot(for turnID: UUID) async -> TurnCoordinatorSnapshot? {
            while let snapshot = await updates.next() {
                if !snapshot.isBusy, snapshot.lastTerminal?.turnID == turnID { return snapshot }
            }
            return nil
        }

        let first = try await coordinator.send(prompt: "nhắn tin giúp tôi")
        let snap1 = try #require(await terminalSnapshot(for: first))
        #expect(snap1.needsUserInput == true)
        #expect(snap1.statusText == "Needs your reply")
        #expect(snap1.lastTerminal?.needsInput == true)

        let second = try await coordinator.send(prompt: "Gửi cho An")
        let snap2 = try #require(await terminalSnapshot(for: second))
        #expect(snap2.needsUserInput == false)
        #expect(snap2.statusText == "Completed.")
        #expect(snap2.lastTerminal?.needsInput == false)
    }

    @Test("Bare delete/backspace keys require confirmation outside editable text inputs")
    func bareDeleteKeyRequiresConfirmationOutsideTextInputs() {
        let inList = IrreversibleActionClassifier.classify(
            call: .pressKey(combo: "delete"),
            appName: "Notes",
            focusedRole: "AXOutline"
        )
        #expect(inList?.category == .delete)

        let unknownFocus = IrreversibleActionClassifier.classify(
            call: .pressKey(combo: "backspace"),
            appName: "Notes",
            focusedRole: nil
        )
        #expect(unknownFocus?.category == .delete)

        let inEditor = IrreversibleActionClassifier.classify(
            call: .pressKey(combo: "backspace"),
            appName: "Notes",
            focusedRole: "AXTextArea"
        )
        #expect(inEditor == nil)
    }

    @Test("Secondary AXDelete element action requires delete confirmation")
    func secondaryAXDeleteActionRequiresConfirmation() {
        let hit = IrreversibleActionClassifier.classify(
            call: .press(elementRef: "el_table_3"),
            elementRole: "AXRow",
            elementLabel: "FJE2E-1234",
            secondaryActionName: "AXDelete"
        )
        #expect(hit?.category == .delete)
    }

    @Test("Messaging Return key and paste-submit are context-aware")
    func messagingReturnKeyAndPasteSubmitContextAware() {
        let sendReturn = IrreversibleActionClassifier.classify(
            call: .pressKey(combo: "return"),
            appName: "Slack",
            focusedRole: "AXTextArea",
            focusedLabel: "Message"
        )
        #expect(sendReturn?.category == .send)

        let searchReturn = IrreversibleActionClassifier.classify(
            call: .pressKey(combo: "return"),
            appName: "Slack",
            focusedRole: "AXSearchField",
            focusedLabel: "Search Slack"
        )
        #expect(searchReturn == nil)

        let pasteSend = IrreversibleActionClassifier.classify(
            call: .pasteText(text: "hi", submit: true),
            elementLabel: "iMessage",
            appName: "Messages"
        )
        #expect(pasteSend?.category == .send)
    }

    @Test("Duplicate-send guard blocks second identical submit in same turn")
    func duplicateSendGuardBlocksSecondIdenticalSubmit() async {
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#general")
        let scope = WindowScopeManager(driver: MockWindowScopeDriver())
        let gate = ApprovalGate(timeoutSeconds: 0.05)
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let first = await executor.executeTool(
            name: "type_text",
            arguments: ["text": "hello world", "submit": true]
        )
        #expect(first.isError == false)

        let second = await executor.executeTool(
            name: "type_text",
            arguments: ["text": "hello world", "submit": true]
        )
        #expect(second.isError == true)
        #expect((second.payload["error"] as? String) == "approval_denied")
    }

    @Test("Fast GUI drops commands from a superseded model stream and applies steering")
    func steeredStreamCannotDispatchOldCommands() async throws {
        let driver = AutoFakeGUIDriver()
        let (firstRequest, started) = AsyncStream<Void>.makeStream()
        let sawUpdate = AutoLockedBox(false)
        let backend = FastGUIBackend(
            executor: makeExecutor(driver: driver), guiDriver: driver, provider: dummyProvider, maxSteps: 4,
            perceptionMode: .axOnly, streamTransport: { request, onDelta in
                if request.messages.contains(where: { $0.text.contains("Use the right window") }) {
                    sawUpdate.value = true
                    await onDelta("done \"Used the updated direction.\"\n")
                } else {
                    started.yield(())
                    try? await Task.sleep(for: .seconds(2))
                    await onDelta("open \"Notes\"\ndone \"Original direction.\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "", workspaceURL: FileManager.default.homeDirectoryForCurrentUser
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "Inspect the window"))
        for await _ in firstRequest { break }
        #expect(try await backend.steer(instruction: "Use the right window"))
        for await event in backend.events {
            if case .terminal(let terminal) = event {
                #expect(terminal.outcome == .success(finalText: "Used the updated direction."))
                break
            }
        }
        #expect(sawUpdate.value)
        #expect(!driver.actions.contains("open:Notes"))
    }

    @Test("Scoped external executor requires approval and rejects tools outside its allow-list")
    func externalExecutorCannotAutoApproveOrExpandScope() async {
        let driver = AutoFakeGUIDriver()
        let gate = ApprovalGate(timeoutSeconds: 0.05)
        let executor = VerifiedActionExecutor(
            scope: WindowScopeManager(driver: MockWindowScopeDriver()),
            approvalGate: gate, guiDriver: driver, generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }, allowedToolNames: [.typeText],
            requireApprovalForMutations: true
        )
        let disallowed = await executor.executeTool(name: "open_app", arguments: ["app_name": "Notes"])
        #expect((disallowed.payload["error"] as? String) == "tool_not_allowed_for_worker")
        let unapproved = await executor.executeTool(name: "type_text", arguments: ["text": "fixture", "submit": false])
        #expect((unapproved.payload["error"] as? String) == "approval_denied")
        #expect(driver.actions.isEmpty)
    }

    @Test("Smart undo refocuses last mutated app before sending cmd+z")
    func smartUndoRefocusesLastMutatedApp() async {
        let driver = AutoFakeGUIDriver()
        driver.frontApp = ("Notes", "com.apple.Notes", "Notes")
        let executor = makeExecutor(driver: driver)
        let typed = await executor.executeTool(name: "type_text", arguments: ["text": "abc", "submit": false])
        #expect(typed.isError == false)
        #expect(executor.lastMutatedApp == "Notes")

        driver.frontApp = ("Safari", "com.apple.Safari", "Example")
        let undo = await executor.executeSmartUndo()
        #expect(undo.isError == false)
        guard let openIdx = driver.actions.firstIndex(of: "open:Notes"),
              let keyIdx = driver.actions.firstIndex(of: "key:cmd+z") else {
            Issue.record("Expected open:Notes before key:cmd+z, got \(driver.actions)")
            return
        }
        #expect(openIdx < keyIdx)
    }

    @Test("Retry-After parser handles delta seconds, clamping, HTTP-date, and invalid input")
    func retryAfterParserHandlesDeltaSecondsAndHTTPDate() {
        #expect(FastGUIBackend.parseRetryAfter("3") == 3.0)
        #expect(FastGUIBackend.parseRetryAfter("120") == 5.0)
        #expect(FastGUIBackend.parseRetryAfter("0") == 0.2)
        #expect(FastGUIBackend.parseRetryAfter("invalid") == nil)

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = 2026
        comps.month = 12
        comps.day = 27
        comps.hour = 8
        comps.minute = 0
        comps.second = 0
        let now = comps.date!
        #expect(FastGUIBackend.parseRetryAfter("Sun, 27 Dec 2026 08:00:02 GMT", now: now) == 2.0)
        #expect(FastGUIBackend.parseRetryAfter("Sun, 27 Dec 2026 07:59:58 GMT", now: now) == nil)
    }

    @Test("LocalInstantCommandRouter matches undo-that phrases")
    func localInstantCommandRouterMatchesUndoThatPhrases() {
        for phrase in ["undo that", "take that back", "hoàn tác cái vừa rồi", "quay lại cái vừa rồi"] {
            let match = LocalInstantCommandRouter.match(phrase)
            #expect(match?.toolName == "press_key")
            #expect(match?.arguments["combo"] == "cmd+z")
        }
    }
}
