import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("ActionSpeed (#91)")
struct ActionSpeedTests {
    @Test func balancedPreservesExactHistoricalTimings() {
        #expect(ActionSpeed.balanced.settleMultiplier == 1.0)
        #expect(ActionSpeed.balanced.cursorGlideSeconds == 0.18)
        #expect(ActionSpeed.balanced.scaledSettleMilliseconds(350) == 350)
        #expect(ActionSpeed.balanced.scaledSettleMilliseconds(900) == 900)
        #expect(ActionSpeed.balanced.leadDelayNanoseconds(isPointerTool: true) == 180_000_000)
        #expect(ActionSpeed.balanced.leadDelayNanoseconds(isPointerTool: false) == 0)
    }

    @Test func deliberateSlowerAndFastFaster() {
        #expect(ActionSpeed.deliberate.scaledSettleMilliseconds(400) > 400)
        #expect(ActionSpeed.fast.scaledSettleMilliseconds(400) < 400)
        #expect(ActionSpeed.deliberate.cursorGlideSeconds > ActionSpeed.balanced.cursorGlideSeconds)
        #expect(ActionSpeed.fast.cursorGlideSeconds < ActionSpeed.balanced.cursorGlideSeconds)
    }

    @Test func preferencesPersistInInjectedDefaults() {
        let suite = "fj.test.speed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = UserDefaultsActionSpeedPreferences(defaults: defaults)
        #expect(prefs.speed == .fast)
        prefs.speed = .balanced
        #expect(prefs.speed == .balanced)
        let reloadedBalanced = UserDefaultsActionSpeedPreferences(defaults: defaults)
        #expect(reloadedBalanced.speed == .balanced)
        prefs.speed = .deliberate
        let reloadedDeliberate = UserDefaultsActionSpeedPreferences(defaults: defaults)
        #expect(reloadedDeliberate.speed == .deliberate)
    }
}

@Suite("IrreversibleActionClassifier (#92)")
struct IrreversibleActionClassifierTests {
    @Test func classifiesEnglishAndVietnameseIrreversibleLabels() {
        let cases: [(String, IrreversibleActionCategory)] = [
            ("Send Message", .send),
            ("Reply All", .send),
            ("Gửi tin nhắn", .send),
            ("Delete All", .delete),
            ("Empty Trash", .delete),
            ("Xóa vĩnh viễn", .delete),
            ("Xoá vĩnh viễn", .delete),
            ("Dọn thùng rác", .delete),
            ("Buy Now", .purchase),
            ("Place Order", .purchase),
            ("Thanh toán", .purchase),
            ("Chuyển khoản", .purchase),
            ("Đặt hàng", .purchase),
            ("Publish", .post),
            ("Đăng bài", .post),
            ("Sign Out", .accountOrSecurity),
            ("Đăng xuất", .accountOrSecurity)
        ]
        for (label, expectedCategory) in cases {
            let hit = IrreversibleActionClassifier.classify(
                call: .press(elementRef: "el_12345678"),
                elementRole: "AXButton",
                elementLabel: label
            )
            #expect(hit?.category == expectedCategory, "Expected \(expectedCategory) for '\(label)'")
            #expect((hit?.countdownSeconds ?? 0) > 0)
        }
    }

    @Test func filtersBenignFalsePositivesAndBackOutButtons() {
        let benign = [
            "Sent Mail", "Đã gửi", "Payment History", "Order History",
            "Purchase History", "All Posts", "Posts", "Send feedback",
            "Delete Search", "Trash", "Thùng rác", "Cancel", "Hủy", "Đóng"
        ]
        for label in benign {
            let hit = IrreversibleActionClassifier.classify(
                call: .press(elementRef: "el_12345678"),
                elementRole: "AXButton",
                elementLabel: label
            )
            #expect(hit == nil, "Expected benign label '\(label)' not to trigger guard")
        }
    }
}

@Suite("CustomInstructions & SkillPacks (#89, #93)")
struct CustomInstructionsAndSkillPacksTests {
    @Test func customInstructionPlacedFirstAndStrippedAndCapped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-ci-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("mem.sqlite"))
        let defaults = UserDefaults(suiteName: "fj.ci.\(UUID().uuidString)")!
        let prefs = UserDefaultsMemoryPreferences(defaults: defaults)
        prefs.isMemoryEnabled = true
        let guardObj = MemoryWriteGuard(store: store, preferences: prefs)
        let builder = MemoryContextBuilder(store: store, preferences: prefs, skillPackStore: AppSkillPackStore(directoryURL: dir.appendingPathComponent("skills")))

        // Agent path must refuse writing customInstruction
        let agentReject = await guardObj.write(scope: .global, kind: .customInstruction, text: "sneaky", sourceBackend: "claude", source: .agent)
        if case .rejected = agentReject {} else { Issue.record("Agent should not write customInstruction") }

        // User save strips bidi controls and enforces 600 char cap
        let tooLong = String(repeating: "a", count: 601)
        let longRes = await guardObj.saveCustomInstruction(scope: .global, text: tooLong)
        #expect(longRes == .rejected(.tooLong))

        let bidiText = "Always use \u{202E}Apple Mail for email."
        let saved = await guardObj.saveCustomInstruction(scope: .global, text: bidiText)
        guard case .saved(let entry) = saved else {
            Issue.record("Expected custom instruction save")
            return
        }
        #expect(!entry.text.contains("\u{202E}"))

        _ = await guardObj.write(scope: .global, kind: .tip, text: "General tip for context", sourceBackend: "user", source: .user)
        let built = await builder.build(MemoryContextRequest(scopes: [.global], userPrompt: "email"))
        #expect(built != nil)
        #expect(built!.text.hasPrefix(MemoryContextBuilder.customInstructionsHeader))
        let ciIdx = built!.text.range(of: "Apple Mail")!.lowerBound
        let refIdx = built!.text.range(of: MemoryContextBuilder.framingHeader)!.lowerBound
        #expect(ciIdx < refIdx)
    }

    @Test func skillPackValidationAndRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppSkillPackStore(directoryURL: dir)

        // Malformed & hostile packs rejected
        #expect(throws: AppSkillPackValidationError.self) {
            _ = try AppSkillPackValidator.validate(data: Data("not-json".utf8))
        }
        #expect(throws: AppSkillPackValidationError.self) {
            _ = try AppSkillPackValidator.validate(data: Data(repeating: 0x20, count: AppSkillPackValidator.maxPackBytes + 1))
        }
        #expect(throws: AppSkillPackValidationError.self) {
            _ = try AppSkillPackValidator.validate(AppSkillPack(id: "evil", appName: "EvilApp", playbook: "Run osascript -e 'beep'"))
        }
        #expect(throws: AppSkillPackValidationError.self) {
            _ = try AppSkillPackValidator.validate(AppSkillPack(id: "op", appName: "1Password", playbook: "Vault shortcut"))
        }

        // Unlisted app resolves from user pack; built-in wins unless overrideBuiltIn == true
        let linearPack = AppSkillPack(id: "linear", appName: "Linear", bundleIdentifiers: ["com.linear"], aliases: ["linear"], shortcuts: ["cmd+k (Quick open)"], playbook: "Read issue titles first.")
        let saved = try await store.savePack(linearPack)
        let exported = try await store.exportPack(id: saved.id)
        try await store.deletePack(id: saved.id)
        let reimported = try await store.importPack(data: exported)
        #expect(reimported == saved)

        let matchedUnlisted = BuiltInAppSkillRegistry.skill(forAppName: "Linear", userPacks: [reimported])
        #expect(matchedUnlisted?.id == "linear")

        let nonOverrideMail = AppSkillPack(id: "mail-custom", appName: "Mail", shortcuts: ["cmd+1 (Inbox)"], playbook: "Custom", overrideBuiltIn: false)
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "Mail", userPacks: [nonOverrideMail])?.id == "mail")

        let overrideMail = AppSkillPack(id: "mail-custom", appName: "Mail", shortcuts: ["cmd+1 (Inbox)"], playbook: "Override", overrideBuiltIn: true)
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "Mail", userPacks: [overrideMail])?.fastPlaybook == "Override")
    }
}

@Suite("ScreenPrivacyFilter (#86)")
struct ScreenPrivacyFilterTests {
    private func renderSyntheticImage(lines: [(String, CGFloat)]) -> CGImage {
        let width = 900
        let height = 420
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica" as CFString, 26, nil)
        for (text, y) in lines {
            let attr = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1)
            ])
            let ctLine = CTLineCreateWithAttributedString(attr)
            ctx.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(ctLine, ctx)
        }
        return ctx.makeImage()!
    }

    @Test func masksSensitivePatternsAndCachesUnchangedFrame() {
        let filter = ScreenPrivacyFilter()
        let img = renderSyntheticImage(lines: [
            ("Email: alice.example@test.org", 330),
            ("Card: 4532 1234 5678 9012", 260),
            ("Key: sk-1234567890abcdefghij", 190),
            ("Ordinary hello world meeting notes", 90)
        ])

        let first = filter.filter(cgImage: img, mode: .sensitivePatterns, useCache: true)
        #expect(first.cacheHit == false)
        #expect(first.redactedRegionCount >= 2)

        let second = filter.filter(cgImage: img, mode: .sensitivePatterns, useCache: true)
        #expect(second.cacheHit == true)
        #expect(second.redactedRegionCount == first.redactedRegionCount)

        let off = filter.filter(cgImage: img, mode: .off, useCache: false)
        #expect(off.redactedRegionCount == 0)
    }
}

@Suite("UsageBudget (#90)")
struct UsageBudgetTests {
    @Test func warnsAtThresholdAndPausesOnceAtLimit() async {
        let cfg = UsageBudgetConfig(maxModelRequests: 2, maxSteps: 0, maxCostUSD: 1.0, warningThresholdPercent: 50)
        let tracker = UsageTracker(configProvider: { cfg })
        await tracker.beginTask(model: "claude-sonnet-4")

        let p1 = await tracker.recordUsage(UsageEvent(inputTokens: 1000, outputTokens: 200))
        #expect(p1 == nil)
        let s1 = await tracker.snapshot()
        #expect(s1.activeWarning != nil)
        #expect(s1.taskInputTokens == 1000)
        #expect(s1.taskEstimatedCostUSD != nil)

        let p2 = await tracker.recordUsage(UsageEvent(inputTokens: 500, outputTokens: 100))
        #expect(p2 != nil)

        // Reaching past limit does not emit a second pause until user continues.
        let p3 = await tracker.recordUsage(UsageEvent(inputTokens: 100, outputTokens: 50))
        #expect(p3 == nil)

        await tracker.allowContinuation()
        let p4 = await tracker.recordUsage(UsageEvent(inputTokens: 100, outputTokens: 50))
        #expect(p4 == nil)
    }
}

actor MockSteeringBackend: AgentBackend {
    nonisolated let kind: AgentKind = .claudeCode
    nonisolated let capabilities = AgentKind.claudeCode.defaultCapabilities
    nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    let supportsLiveSteer: Bool
    var sentPrompts: [String] = []
    var cancelCount = 0

    init(supportsLiveSteer: Bool) {
        self.supportsLiveSteer = supportsLiveSteer
        var cont: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    func probe() async -> AgentProbeResult { AgentProbeResult(status: .available, executablePath: "/bin/true", version: "2.0.0") }
    func start(session: AgentSessionConfig) async throws {}
    func send(turn: AgentTurnRequest) async throws {
        sentPrompts.append(turn.prompt)
    }
    func steer(instruction: String) async throws -> Bool {
        if supportsLiveSteer {
            sentPrompts.append("STEER:\(instruction)")
            return true
        }
        return false
    }
    func respondToPermission(requestID: String, allow: Bool) async throws {}
    func cancel() async { cancelCount += 1 }
    func finish(turnID: UUID) {
        continuation.yield(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: "done"))))
    }
}

@Suite("TurnCoordinatorSteering (#85)")
struct TurnCoordinatorSteeringTests {
    @Test func steerFallsBackToCleanRestartWhenAdapterDoesNotSupportLiveSteer() async throws {
        let coord = TurnCoordinator()
        let backend = MockSteeringBackend(supportsLiveSteer: false)
        let profile = RouterProfileV2(
            id: UUID(), name: "Test", protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:8080",
            model: "claude-sonnet", authMode: .none, permissionMode: .ask
        )
        await coord.configureSession(backend: backend, executablePath: "/bin/true", profile: profile, secret: "", workspaceURL: FileManager.default.temporaryDirectory)
        _ = try await coord.send(prompt: "Check Mail")
        let steeredTurnID = try await coord.steer(prompt: "Actually check Slack instead")
        let prompts = await backend.sentPrompts
        #expect(prompts.count == 2)
        #expect(prompts[1].contains("Check Mail"))
        #expect(prompts[1].contains("Actually check Slack instead"))
        #expect(await backend.cancelCount == 1)

        await backend.finish(turnID: steeredTurnID)
        try? await Task.sleep(for: .milliseconds(40))
        let snap = await coord.snapshot()
        #expect(!snap.isBusy)
    }
}

@Suite("APITier & RecurringTasks (#84, #87)")
struct APITierAndScheduleTests {
    @Test func toolContractExposes25ToolsAndRejectsArbitraryAppleScript() {
        let defs = MacToolContractValidator.toolDefinitions()
        #expect(defs.count == 33)
        #expect(defs.allSatisfy { ($0["resource_class"] as? String)?.isEmpty == false })

        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["script": "do shell script \"whoami\""])
        }
        #expect(throws: MacToolContractError.invalidArguments) {
            _ = try MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["template_id": "arbitrary_code"])
        }
        let valid = try? MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["template_id": "mail_unread_count"])
        #expect(valid == .runAppleScript(templateID: "mail_unread_count", path: nil))
    }

    struct FakeClock: ScheduleClock {
        let date: Date
        let cal: Calendar
        func now() -> Date { date }
        func calendar() -> Calendar { cal }
    }

    struct FakeAwake: SystemAwakeProvider {
        let awake: Bool
        func isScreenUnlockedAndAwake() -> Bool { awake }
    }

    @Test func schedulerRespectsPauseLockEditReapprovalAndReadOnly() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let monday830 = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 35))! // Monday
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fj-sched-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        // Locked Mac skips cleanly instead of failing.
        let lockedSched = RecurringTaskScheduler(fileURL: url, clock: FakeClock(date: monday830, cal: cal), awakeProvider: FakeAwake(awake: false))
        var item = RecurringTaskSchedule(name: "Brief", prompt: "Check Mail", weekdays: [2], hour: 8, minute: 30)
        item = await lockedSched.upsertSchedule(item, approveNow: true)
        let lockedAudit = await lockedSched.tick { _, _ in .completed }
        #expect(lockedAudit.first?.outcome == .skippedLockedOrAsleep)

        // Editing clears approval until re-approved.
        item.prompt = "Check Slack"
        let edited = await lockedSched.upsertSchedule(item, approveNow: false)
        #expect(edited.approvedAt == nil)

        // Global pause stops execution.
        await lockedSched.setGlobalPaused(true)
        let pausedAudit = await lockedSched.tick { _, _ in .completed }
        #expect(pausedAudit.isEmpty)

        // Write/foreground tools are never allowed.
        #expect(RecurringTaskScheduler.isToolAllowed(.readWindow))
        #expect(RecurringTaskScheduler.isToolAllowed(.safariRead))
        #expect(!RecurringTaskScheduler.isToolAllowed(.click))
        #expect(!RecurringTaskScheduler.isToolAllowed(.setValue))
        #expect(!RecurringTaskScheduler.isToolAllowed(.runAppleScript))
    }
}

final class TestBGDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted: Bool { true }
    var isScreenCaptureGranted: Bool { true }
    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Notes", "com.apple.Notes", "Notes")
    }
    func openApp(name: String) -> VerifiedActionOutcome { .verified(detail: "Opened") }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "Opened URL") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> { .failure(.captureFailed) }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "Clicked") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "FG typed") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "FG key") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "Scrolled") }
    func backgroundTypeText(pid: pid_t, text: String, submit: Bool) -> VerifiedActionOutcome? {
        pid == 1 ? nil : .verified(detail: "BG typed to \(pid)")
    }
    func backgroundPressKey(pid: pid_t, combo: String) -> VerifiedActionOutcome? {
        pid == 1 ? nil : .verified(detail: "BG key to \(pid)")
    }
}

private final class DummyWindowDriver: WindowScopeDriver, @unchecked Sendable {
    var isTrusted: Bool { true }
    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] { [] }
    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool { false }
    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? { nil }
    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome { .refused(reason: "none") }
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome { .refused(reason: "none") }
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome { .refused(reason: "none") }
}

private actor PromptRecorder {
    var prompts: [String] = []
    func record(_ p: String) { prompts.append(p) }
    func all() -> [String] { prompts }
}

@Suite("BackgroundGUIAction & Backend Steering & CustomInstruction Adapter (#83, #85, #89)")
struct RoadmapIntegrationTests {
    @Test func backgroundKeyboardNeverFallsThroughToForeground() async {
        let scope = WindowScopeManager(driver: DummyWindowDriver())
        let gate = ApprovalGate(timeoutSeconds: 1)
        let driver = TestBGDriver()

        let bgExec = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            targetPIDProvider: { 9999 }
        )
        let bgRes = await bgExec.executeTool(name: "type_text", arguments: ["text": "hello", "submit": false])
        #expect(!bgRes.isError)
        #expect((bgRes.payload["execution_path"] as? String) == "background_pid_event")
        #expect(bgRes.payload["fallback_reason"] == nil)

        let missingTarget = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            targetPIDProvider: { nil }
        )
        let unsupported = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            targetPIDProvider: { 1 }
        )
        for executor in [missingTarget, unsupported] {
            let typed = await executor.executeTool(name: "type_text", arguments: ["text": "hello", "submit": false])
            let key = await executor.executeTool(name: "press_key", arguments: ["combo": "a"])
            #expect(typed.isError && typed.payload["error"] as? String == "background_unavailable")
            #expect(key.isError && key.payload["error"] as? String == "background_unavailable")
        }
        let foreground = VerifiedActionExecutor(
            scope: scope, approvalGate: gate, guiDriver: driver,
            generationProvider: { 1 }, autoApproveSafeActionsProvider: { true }
        )
        let result = await foreground.executeTool(name: "type_text", arguments: ["text": "hello", "submit": false])
        #expect(!result.isError && result.payload["execution_path"] as? String == "foreground")
    }

    @Test func fastGUISteeringPlacesUpdateFirstInNextStepPrompt() async throws {
        let scope = WindowScopeManager(driver: DummyWindowDriver())
        let gate = ApprovalGate(timeoutSeconds: 1)
        let driver = TestBGDriver()
        let exec = VerifiedActionExecutor(
            scope: scope,
            approvalGate: gate,
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:9999",
            model: "claude-sonnet",
            authMode: .none,
            secret: ""
        )
        let recorder = PromptRecorder()
        let backendBox = BoxBackend()
        let backend = FastGUIBackend(
            executor: exec,
            guiDriver: driver,
            provider: provider,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            streamTransport: { req, onDelta in
                let text = req.messages.last?.text ?? ""
                await recorder.record(text)
                let count = await recorder.all().count
                if count == 1 {
                    if let b = await backendBox.get() {
                        _ = try? await b.steer(instruction: "Focus on urgent messages only")
                    }
                    await onDelta("open \"Notes\"\n")
                } else {
                    await onDelta("done \"all set\"\n")
                }
            }
        )
        await backendBox.set(backend)

        let session = AgentSessionConfig(
            executablePath: "",
            profile: RouterProfileV2(
                id: UUID(), name: "Test", protocolKind: .anthropicMessages,
                baseURLString: "http://127.0.0.1:9999",
                model: "claude-sonnet", authMode: .none, permissionMode: .ask
            ),
            secret: "",
            workspaceURL: FileManager.default.temporaryDirectory
        )
        try await backend.start(session: session)
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "Check Mail"))

        for await event in backend.events {
            if case .terminal = event { break }
        }
        let seen = await recorder.all()
        #expect(seen.count == 2)
        if seen.count >= 2 {
            #expect(seen[1].hasPrefix("[USER STEERING UPDATE — HIGHEST PRIORITY]"))
            #expect(seen[1].contains("Focus on urgent messages only"))
        }
    }

    @Test func claudeCodeAdapterIncludesCustomInstructionsBeforeMemory() {
        let session = AgentSessionConfig(
            executablePath: "/usr/bin/true",
            profile: RouterProfileV2(
                id: UUID(), name: "Test", protocolKind: .anthropicMessages,
                baseURLString: "http://127.0.0.1:9999",
                model: "claude-sonnet", authMode: .none, permissionMode: .ask
            ),
            secret: "",
            workspaceURL: FileManager.default.temporaryDirectory,
            memoryContext: "\(MemoryContextBuilder.customInstructionsHeader)\n- [global] Use Vietnamese.\n\(MemoryContextBuilder.framingHeader)\n- [global/tip] \"Use cmd+k\""
        )
        let args = ClaudeCodeAdapter.buildArguments(for: session)
        guard let idx = args.firstIndex(of: "--append-system-prompt"), idx + 1 < args.count else {
            Issue.record("Missing --append-system-prompt")
            return
        }
        let appended = args[idx + 1]
        #expect(appended.hasPrefix(MemoryContextBuilder.customInstructionsHeader))
        let ciPos = appended.range(of: "Use Vietnamese")!.lowerBound
        let memPos = appended.range(of: MemoryContextBuilder.framingHeader)!.lowerBound
        #expect(ciPos < memPos)
    }
}

private actor BoxBackend {
    var value: FastGUIBackend?
    func set(_ b: FastGUIBackend) { value = b }
    func get() -> FastGUIBackend? { value }
}

private final class ChangeGateCaptureDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted: Bool { true }
    var isScreenCaptureGranted: Bool { true }
    var currentJPEG: String = "AAAA_FRAME_ONE"
    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Notes", "com.apple.Notes", "Notes")
    }
    func openApp(name: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        .success(ScreenCaptureResult(
            jpegBase64: currentJPEG,
            width: 320,
            height: 200,
            screenWidth: 1280,
            screenHeight: 800,
            frontmostApp: "Notes",
            frontmostTitle: "Notes",
            imagePath: "/tmp/fake.jpg"
        ))
    }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
}

@Suite("ChangeGatedCaptureScreen (#32)")
struct ChangeGatedCaptureScreenTests {
    @Test func omitsImageWhenFrameHashMatchesPrevious() async {
        let driver = ChangeGateCaptureDriver()
        let exec = VerifiedActionExecutor(
            scope: WindowScopeManager(driver: DummyWindowDriver()),
            approvalGate: ApprovalGate(timeoutSeconds: 1),
            guiDriver: driver,
            generationProvider: { 1 }
        )

        let first = await exec.executeTool(name: "capture_screen", arguments: [:])
        #expect(!first.isError)
        #expect((first.payload["changed"] as? Bool) == true)
        #expect((first.payload["_image_base64"] as? String) == "AAAA_FRAME_ONE")
        guard let hash1 = first.payload["frame_hash"] as? String, hash1.count == 64 else {
            Issue.record("Expected 64-char SHA-256 frame_hash")
            return
        }

        let unchanged = await exec.executeTool(name: "capture_screen", arguments: ["previous_frame_hash": hash1])
        #expect(!unchanged.isError)
        #expect((unchanged.payload["status"] as? String) == "unchanged")
        #expect((unchanged.payload["changed"] as? Bool) == false)
        #expect(unchanged.payload["_image_base64"] == nil)

        driver.currentJPEG = "BBBB_FRAME_TWO"
        let changed = await exec.executeTool(name: "capture_screen", arguments: ["previous_frame_hash": hash1])
        #expect(!changed.isError)
        #expect((changed.payload["changed"] as? Bool) == true)
        #expect((changed.payload["_image_base64"] as? String) == "BBBB_FRAME_TWO")
        #expect((changed.payload["frame_hash"] as? String) != hash1)
    }
}
