import Foundation
import Testing
@testable import FreeJumpCore

private final class MultiExecFakeWindowDriver: WindowScopeDriver, @unchecked Sendable {
    private let lock = NSLock()
    var isTrusted = true
    var windows: [(token: UUID, identity: NativeWindowIdentity)] = []

    init(windows: [(token: UUID, identity: NativeWindowIdentity)] = []) {
        self.windows = windows
    }

    func setWindows(_ newWindows: [(token: UUID, identity: NativeWindowIdentity)]) {
        lock.withLock { windows = newWindows }
    }

    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] {
        lock.withLock { windows }
    }

    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool {
        lock.withLock { windows.contains { $0.token == token } }
    }

    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        ([RawAXElementEntry(role: "AXStaticText", label: "Window \(identity.appName) - \(identity.title)", value: "OK", actions: [], depth: 1)], false)
    }

    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome { .verified(detail: "pressed") }
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome { .verified(detail: "set") }
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome { .verified(detail: "focused") }

    func workerDriver(retaining token: UUID) -> (any WindowScopeDriver)? {
        let kept = lock.withLock { windows.filter { $0.token == token } }
        return kept.isEmpty ? nil : MultiExecFakeWindowDriver(windows: kept)
    }
}

private final class MultiExecFakeGUIDriver: MacGUIDriver, @unchecked Sendable {
    private let lock = NSLock()
    var isAccessibilityTrusted = true
    var isScreenCaptureGranted = false
    var openedApps: [String] = []
    var onOpenApp: ((String) -> Void)?

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Finder", "com.apple.finder", "Desktop")
    }
    func windowAppInfo(pid: pid_t, windowTitleHint: String?) -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("App-\(pid)", nil, windowTitleHint ?? "Main")
    }
    func windowText(pid: pid_t, windowTitleHint: String?, maxChars: Int) -> String { "text-\(pid)" }
    func windowElementTable(pid: pid_t, windowTitleHint: String?, limit: Int) -> ActionableElementSnapshot {
        ActionableElementSnapshot(appName: "App-\(pid)", windowTitle: windowTitleHint ?? "Main", elements: [])
    }
    func frontmostWindowText(maxChars: Int) -> String { "Finder desktop" }
    func openApp(name: String) -> VerifiedActionOutcome {
        lock.withLock { openedApps.append(name) }
        onOpenApp?(name)
        return .verified(detail: "opened \(name)")
    }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "opened url") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        .failure(.screenRecordingDenied)
    }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "clicked") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "typed") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "key") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "scrolled") }

    func recordedOpenedApps() -> [String] {
        lock.withLock { openedApps }
    }
}

private final class MultiExecOverlapTracker: @unchecked Sendable {
    private let lock = NSLock()
    var active = 0
    var maxConcurrent = 0
    var seenPrompts: [String] = []

    func enter(prompt: String) {
        lock.withLock {
            active += 1
            maxConcurrent = max(maxConcurrent, active)
            seenPrompts.append(prompt)
        }
    }

    func exit() {
        lock.withLock { active = max(0, active - 1) }
    }

    func snapshot() -> (maxConcurrent: Int, prompts: [String]) {
        lock.withLock { (maxConcurrent, seenPrompts) }
    }
}

private func makeDummyProvider() -> DiscoveredAPIProvider {
    DiscoveredAPIProvider(
        sourceLabel: "test",
        protocolKind: .openAIChatCompletions,
        baseURLString: "https://example.invalid/v1",
        model: "test-model",
        authMode: .bearer,
        secret: "test-secret"
    )
}

@Suite("Parallel Multi-Agent Execution")
struct ParallelMultiAgentExecutionTests {
    @Test("Mode-aware approval matrix preserves legacy 1-arg security and respects .auto mode")
    func modeAwareApprovalMatrix() {
        let readOnlyPlan = SubtaskPlan(subtasks: [
            SubtaskSpec(id: "mail", title: "Mail", instruction: "Read mail", resourceClass: .backgroundRead, assignedApps: ["Mail"])
        ])
        let writePlan = SubtaskPlan(subtasks: [
            SubtaskSpec(id: "slack", title: "Slack", instruction: "Send message", resourceClass: .backgroundWrite, assignedApps: ["Slack"])
        ])
        let fgPlan = SubtaskPlan(subtasks: [
            SubtaskSpec(id: "click", title: "Click", instruction: "Click button", resourceClass: .foreground, assignedApps: ["Slack"])
        ])

        // Legacy 1-arg always requires approval for non-read-only plans
        #expect(writePlan.requiresUserApproval(autoRunReadOnlyEnabled: true) == true)
        #expect(fgPlan.requiresUserApproval(autoRunReadOnlyEnabled: true) == true)

        // New mode-aware overload
        #expect(readOnlyPlan.requiresUserApproval(autoRunReadOnlyEnabled: true, parentPermissionMode: .ask) == false)
        #expect(readOnlyPlan.requiresUserApproval(autoRunReadOnlyEnabled: false, parentPermissionMode: .auto) == true)
        #expect(writePlan.requiresUserApproval(autoRunReadOnlyEnabled: true, parentPermissionMode: .ask) == true)
        #expect(writePlan.requiresUserApproval(autoRunReadOnlyEnabled: true, parentPermissionMode: .auto) == false)
        #expect(fgPlan.requiresUserApproval(autoRunReadOnlyEnabled: true, parentPermissionMode: .ask) == true)
        #expect(fgPlan.requiresUserApproval(autoRunReadOnlyEnabled: true, parentPermissionMode: .auto) == false)
    }

    @Test("FastGUIBackend injects delegate prompt only when parallel is enabled, non-guide, and non-worker")
    func delegatePromptInjectionAndRecursionGuard() async throws {
        let captured = MultiExecOverlapTracker()
        let transport: FastGUIBackend.StreamTransport = { req, onDelta in
            captured.enter(prompt: req.systemPrompt)
            defer { captured.exit() }
            await onDelta("done \"ok\"\n")
        }

        let scope = WindowScopeManager(driver: MultiExecFakeWindowDriver())
        let gate = ApprovalGate()
        let exec = VerifiedActionExecutor(scope: scope, approvalGate: gate, guiDriver: MultiExecFakeGUIDriver(), generationProvider: { 1 })

        func runAndCapturePrompt(mode: PermissionMode, parallelEnabled: Bool, workerID: String? = nil) async throws -> String {
            let backend = FastGUIBackend(
                executor: exec,
                guiDriver: MultiExecFakeGUIDriver(),
                provider: makeDummyProvider(),
                maxSteps: 1,
                workerID: workerID,
                parallelEnabledProvider: { parallelEnabled },
                streamTransport: transport
            )
            let before = captured.snapshot().prompts.count
            try await backend.start(session: AgentSessionConfig(
                sessionID: UUID(),
                generation: 1,
                executablePath: FastGUIBackend.sentinelExecutablePath,
                profile: RouterProfileV2.cliDefault(permissionMode: mode),
                secret: "",
                workspaceURL: FileManager.default.temporaryDirectory
            ))
            try await backend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "Check Mail and Slack"))
            for await ev in backend.events {
                if case .terminal = ev { break }
            }
            let all = captured.snapshot().prompts
            #expect(all.count > before)
            return all.last ?? ""
        }

        let enabledPrompt = try await runAndCapturePrompt(mode: .ask, parallelEnabled: true)
        #expect(enabledPrompt.contains("Parallel Multi-Agent Delegation:"))

        let disabledPrompt = try await runAndCapturePrompt(mode: .ask, parallelEnabled: false)
        #expect(!disabledPrompt.contains("Parallel Multi-Agent Delegation:"))

        let guidePrompt = try await runAndCapturePrompt(mode: .readOnly, parallelEnabled: true)
        #expect(!guidePrompt.contains("Parallel Multi-Agent Delegation:"))

        let workerPrompt = try await runAndCapturePrompt(mode: .ask, parallelEnabled: true, workerID: "worker_mail")
        #expect(!workerPrompt.contains("Parallel Multi-Agent Delegation:"))
    }

    @Test("End-to-end delegate executes 3 workers concurrently (.compute + Mail + Slack) and preserves result for Turn 2 follow-up")
    func endToEndParallelDelegateAndFollowUp() async throws {
        let now = Date(timeIntervalSince1970: 100)
        let mailToken = UUID()
        let slackToken = UUID()
        let fakeWindowDriver = MultiExecFakeWindowDriver(windows: [
            (mailToken, NativeWindowIdentity(pid: 201, launchDate: now, appName: "Mail", title: "Inbox", bundleIdentifier: "com.apple.mail")),
            (slackToken, NativeWindowIdentity(pid: 202, launchDate: now, appName: "Slack", title: "Tech Leads", bundleIdentifier: "com.tinyspeck.slackmacgap")),
        ])
        let parentScope = WindowScopeManager(driver: fakeWindowDriver)
        let gate = ApprovalGate()
        let broker = ResourceBroker(maxWorkers: 3, minFreeMemoryMB: 0)
        let orch = Orchestrator(broker: broker, approvalGate: gate)
        let memURL = FileManager.default.temporaryDirectory.appendingPathComponent("fj-par-e2e-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: memURL) }
        let memStore = SharedMemoryStore(databaseURL: memURL)
        let memPrefs = InMemoryMemoryPreferences(isMemoryEnabled: false, isDiscoveryHookEnabled: false)
        let memBuilder = MemoryContextBuilder(store: memStore, preferences: memPrefs)
        let workerOverlap = MultiExecOverlapTracker()
        let turn2HistorySeen = MultiExecOverlapTracker()

        let workerTransport: FastGUIBackend.StreamTransport = { req, onDelta in
            let userMsg = req.messages.last?.text ?? ""
            workerOverlap.enter(prompt: userMsg)
            try? await Task.sleep(for: .milliseconds(160))
            workerOverlap.exit()
            if userMsg.localizedCaseInsensitiveContains("Mail") {
                await onDelta("done \"Mail: 2 unread emails from Alice\"\n")
            } else if userMsg.localizedCaseInsensitiveContains("Slack") {
                await onDelta("done \"Slack: Deployment approved in #tech-leads\"\n")
            } else {
                await onDelta("done \"News: Swift 6.1 released\"\n")
            }
        }

        let parentExec = VerifiedActionExecutor(
            scope: parentScope,
            approvalGate: gate,
            guiDriver: MultiExecFakeGUIDriver(),
            generationProvider: { await orch.parentGeneration },
            autoApproveSafeActionsProvider: { true },
            resourceBroker: broker,
            onPlanRequested: { plan in
                let runnerCfg = ParallelWorkerRunnerConfig(
                    provider: makeDummyProvider(),
                    profile: RouterProfileV2.cliDefault(permissionMode: .auto),
                    workspaceURL: FileManager.default.temporaryDirectory,
                    perceptionMode: .axOnly,
                    autoApproveSafeActions: true,
                    autoLaunchMissingApps: false,
                    enableLLMSynthesis: false,
                    streamTransport: workerTransport,
                    windowDriverFactory: { fakeWindowDriver },
                    guiDriverFactory: { MultiExecFakeGUIDriver() }
                )
                let (_, synth) = await ParallelWorkerRunner.executePlan(
                    plan,
                    userPrompt: "Check Mail, Slack, and top news",
                    config: ParallelConfig(isParallelEnabled: true, maxWorkers: 3, autoRunReadOnlyPlans: true, minFreeMemoryMB: 256),
                    runnerConfig: runnerCfg,
                    orchestrator: orch,
                    parentScope: parentScope,
                    approvalGate: gate,
                    parentGUIDriver: MultiExecFakeGUIDriver(),
                    presenceSink: nil,
                    memoryStore: memStore,
                    memoryBuilder: memBuilder,
                    memoryPreferences: memPrefs
                )
                return .completed(synth)
            }
        )

        let planJSON = #"{"subtasks":[{"id":"mail","title":"Check Mail","instruction":"Check latest Mail inbox","resourceClass":"background_read","assignedApps":["Mail"],"dependencies":[],"maxSteps":2,"timeoutSeconds":10},{"id":"slack","title":"Check Slack","instruction":"Check latest Slack messages","resourceClass":"background_read","assignedApps":["Slack"],"dependencies":[],"maxSteps":2,"timeoutSeconds":10},{"id":"news","title":"Top News","instruction":"Search top tech news","resourceClass":"compute","assignedApps":[],"dependencies":[],"maxSteps":2,"timeoutSeconds":10}],"failurePolicy":"partial_results"}"#

        let parentTransport: FastGUIBackend.StreamTransport = { req, onDelta in
            let combinedHistory = req.messages.map(\.text).joined(separator: "\n")
            turn2HistorySeen.enter(prompt: combinedHistory)
            turn2HistorySeen.exit()
            if combinedHistory.contains("Which item is most urgent") {
                await onDelta("done \"The deployment approval from Slack and Alice's email are most urgent.\"\n")
            } else {
                // Intentionally emit a trailing `done` to confirm it is suppressed after `delegate`.
                await onDelta("delegate \(planJSON)\ndone \"SHOULD_BE_SUPPRESSED\"\n")
            }
        }

        let parentBackend = FastGUIBackend(
            executor: parentExec,
            guiDriver: MultiExecFakeGUIDriver(),
            provider: makeDummyProvider(),
            maxSteps: 3,
            memoryStore: memStore,
            memoryPreferences: memPrefs,
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            parallelEnabledProvider: { true },
            streamTransport: parentTransport
        )
        let sessionCfg = AgentSessionConfig(
            sessionID: UUID(),
            generation: 1,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: FileManager.default.temporaryDirectory
        )
        try await parentBackend.start(session: sessionCfg)

        let start = ContinuousClock().now
        try await parentBackend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "Check Mail, Slack, and top news"))
        var turn1Result = ""
        for await ev in parentBackend.events {
            if case .terminal(let t) = ev {
                if case .success(let final) = t.outcome { turn1Result = final ?? "" }
                break
            }
        }
        let elapsed = start.duration(to: ContinuousClock().now)
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15

        // All 3 workers ran truly concurrently (< 480ms sequential sum, maxConcurrent >= 2).
        #expect(workerOverlap.snapshot().maxConcurrent >= 2)
        #expect(elapsedMs < 430.0)
        #expect(!turn1Result.contains("SHOULD_BE_SUPPRESSED"))
        #expect(turn1Result.contains("Mail: 2 unread emails from Alice"))
        #expect(turn1Result.contains("Slack: Deployment approved"))
        #expect(turn1Result.contains("News: Swift 6.1 released"))

        // Turn 2 follow-up should see the synthesized parallel output in history!
        try await parentBackend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "Which item is most urgent?"))
        for await ev in parentBackend.events {
            if case .terminal = ev { break }
        }
        let turn2Prompt = turn2HistorySeen.snapshot().prompts.last ?? ""
        #expect(turn2Prompt.contains("Mail: 2 unread emails from Alice"))
        #expect(turn2Prompt.contains("Slack: Deployment approved"))
    }

    @Test("Multi-window disambiguation picks title-matching window and missing app auto-launches cleanly")
    func multiWindowSelectionAndAutoLaunch() async {
        let windows = [
            ScopedWindowInfo(windowRef: "win_00000001", appName: "Slack", title: "Random Chat", displayLabel: "Slack — Random Chat"),
            ScopedWindowInfo(windowRef: "win_00000002", appName: "Slack", title: "Tech Leads Release", displayLabel: "Slack — Tech Leads Release"),
        ]
        let chosen = ParallelWorkerRunner.selectBestWindow(
            from: windows,
            title: "Check Tech Leads",
            instruction: "Read latest messages in Tech Leads release channel"
        )
        #expect(chosen?.windowRef == "win_00000002")

        let winDriver = MultiExecFakeWindowDriver(windows: [])
        let guiDriver = MultiExecFakeGUIDriver()
        guiDriver.onOpenApp = { appName in
            if appName == "Notes" {
                winDriver.setWindows([
                    (UUID(), NativeWindowIdentity(pid: 301, launchDate: Date(), appName: "Notes", title: "Work Notes", bundleIdentifier: "com.apple.Notes"))
                ])
            }
        }
        let scope = WindowScopeManager(driver: winDriver)
        let gate = ApprovalGate()
        let orch = Orchestrator(broker: ResourceBroker(maxWorkers: 2, minFreeMemoryMB: 0), approvalGate: gate)
        let memURL = FileManager.default.temporaryDirectory.appendingPathComponent("fj-par-launch-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: memURL) }
        let memStore = SharedMemoryStore(databaseURL: memURL)
        let memPrefs = InMemoryMemoryPreferences(isMemoryEnabled: false, isDiscoveryHookEnabled: false)
        let plan = SubtaskPlan(subtasks: [
            SubtaskSpec(id: "notes", title: "Read Notes", instruction: "Read Work Notes", resourceClass: .backgroundRead, assignedApps: ["Notes"], maxSteps: 2, timeoutSeconds: 10)
        ])
        let runnerCfg = ParallelWorkerRunnerConfig(
            provider: makeDummyProvider(),
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            workspaceURL: FileManager.default.temporaryDirectory,
            perceptionMode: .axOnly,
            autoApproveSafeActions: true,
            autoLaunchMissingApps: true,
            enableLLMSynthesis: false,
            streamTransport: { _, onDelta in
                await onDelta("done \"Found Work Notes content\"\n")
            },
            windowDriverFactory: { winDriver },
            guiDriverFactory: { guiDriver }
        )
        let (report, synth) = await ParallelWorkerRunner.executePlan(
            plan,
            userPrompt: "Read Notes",
            config: ParallelConfig(isParallelEnabled: true, maxWorkers: 2, autoRunReadOnlyPlans: true, minFreeMemoryMB: 256),
            runnerConfig: runnerCfg,
            orchestrator: orch,
            parentScope: scope,
            approvalGate: gate,
            parentGUIDriver: guiDriver,
            presenceSink: nil,
            memoryStore: memStore,
            memoryBuilder: MemoryContextBuilder(store: memStore, preferences: memPrefs),
            memoryPreferences: memPrefs
        )
        #expect(guiDriver.recordedOpenedApps() == ["Notes"])
        #expect(report.results.first?.status == .completed)
        #expect(synth.text.contains("Found Work Notes content"))
    }

    @Test("Approval-required plan in .ask mode proposes on Orchestrator and finishes with needsInput == true")
    func approvalRequiredPath() async throws {
        let now = Date(timeIntervalSince1970: 100)
        let scope = WindowScopeManager(driver: MultiExecFakeWindowDriver(windows: [
            (UUID(), NativeWindowIdentity(pid: 401, launchDate: now, appName: "Slack", title: "General", bundleIdentifier: "com.tinyspeck.slackmacgap"))
        ]))
        let gate = ApprovalGate()
        let orch = Orchestrator(broker: ResourceBroker(maxWorkers: 2, minFreeMemoryMB: 0), approvalGate: gate)
        let exec = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: MultiExecFakeGUIDriver(),
            generationProvider: { await orch.parentGeneration },
            onPlanRequested: { plan in
                if plan.requiresUserApproval(autoRunReadOnlyEnabled: true, parentPermissionMode: .ask) {
                    await orch.proposePlan(plan)
                    return .awaitingApproval(planID: plan.planID, subtaskCount: plan.subtasks.count)
                }
                return .disabled
            },
            permissionModeProvider: { .ask }
        )
        let writePlanJSON = #"{"subtasks":[{"id":"s1","title":"Update Slack","instruction":"Post status update","resourceClass":"background_write","assignedApps":["Slack"],"dependencies":[],"maxSteps":2,"timeoutSeconds":10}],"failurePolicy":"partial_results"}"#
        let backend = FastGUIBackend(
            executor: exec,
            guiDriver: MultiExecFakeGUIDriver(),
            provider: makeDummyProvider(),
            maxSteps: 2,
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            parallelEnabledProvider: { true },
            streamTransport: { _, onDelta in
                await onDelta("delegate \(writePlanJSON)\n")
            }
        )
        try await backend.start(session: AgentSessionConfig(
            sessionID: UUID(),
            generation: 1,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: FileManager.default.temporaryDirectory
        ))
        try await backend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "Post update on Slack"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev {
                terminal = t
                break
            }
        }
        #expect(terminal?.needsInput == true)
        #expect(await orch.pendingPlan?.subtasks.count == 1)
    }

    @Test("Different-app backgroundWrite workers overlap while foreground workers serialize")
    func writeOverlapAndForegroundSerialization() async {
        let broker = ResourceBroker(maxWorkers: 3, minFreeMemoryMB: 0)
        let scheduler = SubtaskScheduler(broker: broker, maxTransientRetries: 0)

        let writeTracker = MultiExecOverlapTracker()
        let writePlan = SubtaskPlan(subtasks: [
            SubtaskSpec(id: "w1", title: "Mail Write", instruction: "Draft", resourceClass: .backgroundWrite, assignedApps: ["Mail"]),
            SubtaskSpec(id: "w2", title: "Slack Write", instruction: "Draft", resourceClass: .backgroundWrite, assignedApps: ["Slack"]),
        ])
        _ = await scheduler.run(plan: writePlan, generation: 1) { spec, workerID, _ in
            writeTracker.enter(prompt: spec.id)
            try? await Task.sleep(for: .milliseconds(80))
            writeTracker.exit()
            return WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .completed, assignedApps: spec.assignedApps, summary: "ok")
        }
        #expect(writeTracker.snapshot().maxConcurrent == 2)

        let fgTracker = MultiExecOverlapTracker()
        let fgPlan = SubtaskPlan(subtasks: [
            SubtaskSpec(id: "f1", title: "FG Mail", instruction: "Click", resourceClass: .foreground, assignedApps: ["Mail"]),
            SubtaskSpec(id: "f2", title: "FG Slack", instruction: "Click", resourceClass: .foreground, assignedApps: ["Slack"]),
        ])
        _ = await scheduler.run(plan: fgPlan, generation: 1) { spec, workerID, _ in
            fgTracker.enter(prompt: spec.id)
            try? await Task.sleep(for: .milliseconds(50))
            fgTracker.exit()
            return WorkerResult(workerID: workerID, subtaskID: spec.id, title: spec.title, status: .completed, assignedApps: spec.assignedApps, summary: "ok")
        }
        #expect(fgTracker.snapshot().maxConcurrent == 1)
    }
}
