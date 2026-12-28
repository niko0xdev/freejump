import CoreGraphics
import Foundation
import Testing
@testable import FreeJumpCore

private final class ParityFakeGUIDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted = true
    var isScreenCaptureGranted = false
    var focusedCalls: [Int] = []
    var typedElements: [(id: Int, text: String, submit: Bool)] = []
    var typedBare: [String] = []
    var overlayEvents: [OverlayAnnotationCommand] = []

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Notes", "com.apple.Notes", "Scratch")
    }
    func frontmostWindowText(maxChars: Int) -> String { "Notes editor" }
    func frontmostElementTable(limit: Int) -> ActionableElementSnapshot {
        ActionableElementSnapshot(
            appName: "Notes",
            windowTitle: "Scratch",
            elements: [
                ActionableElement(id: 1, role: "AXTextField", label: "Search", centerX: 100, centerY: 40, width: 160, height: 24),
                ActionableElement(id: 2, role: "AXButton", label: "Save", centerX: 280, centerY: 40, width: 64, height: 24)
            ]
        )
    }
    func openApp(name: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        .failure(.screenRecordingDenied)
    }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "clicked") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        typedBare.append(text)
        return .verified(detail: "typed bare")
    }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "key") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "scrolled") }
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        switch action {
        case .focus:
            focusedCalls.append(id)
            return .verified(detail: "focused #\(id)")
        case .type(let text, let submit):
            typedElements.append((id, text, submit))
            return .verified(detail: "typed #\(id)")
        default:
            return .verified(detail: "ok")
        }
    }
}

private final class ParityOverlayBox: @unchecked Sendable {
    private let lock = NSLock()
    var commands: [OverlayAnnotationCommand] = []
    func append(_ c: OverlayAnnotationCommand) { lock.withLock { commands.append(c) } }
    func all() -> [OverlayAnnotationCommand] { lock.withLock { commands } }
}

private final class ParityObsBox: @unchecked Sendable {
    private let lock = NSLock()
    var texts: [String] = []
    func append(_ s: String) { lock.withLock { texts.append(s) } }
    func all() -> [String] { lock.withLock { texts } }
}

@Suite("FreeFall Parity & Hardening")
struct FreeFallParityTests {
    @Test("FrameGate handles idle skip, heartbeat, caret suppression, small-crop inclusive rect, and spinner detection")
    func frameGateChecks() {
        let gate = FrameGate(gridCols: 64, gridRows: 40, globalThreshold: 1.5, localCellThreshold: 6.0, heartbeatSeconds: 1.0)
        var base = [UInt8](repeating: 100, count: 64 * 40)

        // 1. First frame always kept & changed
        let r1 = gate.check(lumaGrid: base, width: 1280, height: 800, timestamp: 0.0)
        #expect(r1.keep == true && r1.changed == true && !r1.isHeartbeat)

        // 2. Identical frame within heartbeat skipped
        let r2 = gate.check(lumaGrid: base, width: 1280, height: 800, timestamp: 0.5)
        #expect(r2.keep == false && r2.changed == false && !r2.isHeartbeat)

        // 3. Identical frame past heartbeat kept as heartbeat
        let r3 = gate.check(lumaGrid: base, width: 1280, height: 800, timestamp: 1.2)
        #expect(r3.keep == true && r3.changed == false && r3.isHeartbeat)

        // 4. Tiny caret blink (<= 4x48 logical pt) suppressed on matching size with small logical scale
        gate.reset()
        _ = gate.check(lumaGrid: base, width: 1280, height: 800, timestamp: 0.0, logicalWidthPt: 128, logicalHeightPt: 80)
        var oneCell = base
        oneCell[5 * 64 + 10] = 220
        let rCaret2 = gate.check(lumaGrid: oneCell, width: 1280, height: 800, timestamp: 0.2, logicalWidthPt: 128, logicalHeightPt: 80)
        #expect(rCaret2.changed == false && rCaret2.isCaretBlinkOnly == true)

        // 5. Small-crop inclusive rect (PR #3388) covers last sampled pixel
        let rect = FrameGate.inclusiveRect(minCol: 63, maxCol: 63, minRow: 39, maxRow: 39, gridCols: 64, gridRows: 40, width: 100, height: 61)
        #expect(rect.maxX == 100)
        #expect(rect.maxY == 61)
        #expect(rect.width >= 1)
        #expect(rect.height >= 1)

        // 6. Spinner detection: 3 consecutive small square changes at the same region
        gate.reset()
        _ = gate.check(lumaGrid: base, width: 1280, height: 800, timestamp: 0.0)
        var lastSpinner = false
        for i in 1...3 {
            var spin = base
            let v: UInt8 = (i % 2 == 1) ? 200 : 120
            spin[10 * 64 + 10] = v
            spin[10 * 64 + 11] = v
            spin[11 * 64 + 10] = v
            spin[11 * 64 + 11] = v
            let rs = gate.check(lumaGrid: spin, width: 1280, height: 800, timestamp: Double(i) * 0.2)
            base = spin
            lastSpinner = rs.isSpinnerActive
        }
        #expect(lastSpinner == true)
    }

    @Test("FrameRing isPointStale ignores unrelated corner change and catches local cell change (PR #2218)")
    func frameRingCellStaleCheck() {
        let ring = FrameRing(capacity: 4)
        let mapping = ScreenMapping(shotWidth: 1280, shotHeight: 800, displayOriginX: 0, displayOriginY: 0, displayWidthPt: 1280, displayHeightPt: 800)
        let f1 = ring.push(StreamedScreenFrame(
            seq: 0, capturedAt: 1.0, width: 1280, height: 800, displayID: 1,
            mapping: mapping, changed: true, diffScore: 10, changedCells: [],
            changedRect: CGRect(x: 0, y: 0, width: 1280, height: 800)
        ))
        // Frame 2 only changed top-right clock cell (col 63, row 0)
        _ = ring.push(StreamedScreenFrame(
            seq: 0, capturedAt: 1.2, width: 1280, height: 800, displayID: 1,
            mapping: mapping, changed: true, diffScore: 0.5,
            changedCells: [FrameCell(col: 63, row: 0)],
            changedRect: CGRect(x: 1260, y: 0, width: 20, height: 20)
        ))
        // Clicking Gmail Compose at (100, 120) must NOT be stale!
        #expect(ring.isPointStale(globalX: 100, globalY: 120, since: f1.seq) == false)
        // Clicking the changed clock at (1270, 10) IS stale!
        #expect(ring.isPointStale(globalX: 1270, globalY: 10, since: f1.seq) == true)
    }

    @Test("Stale click evidence expires and window settle ignores outside motion")
    func scopedInteractionVerification() {
        let mapping = ScreenMapping(shotWidth: 640, shotHeight: 400, displayOriginX: 0, displayOriginY: 0,
                                    displayWidthPt: 640, displayHeightPt: 400)
        let ring = FrameRing(capacity: 3)
        func frame(_ time: Double, _ cells: Set<FrameCell>, spinner: Bool = false) -> StreamedScreenFrame {
            StreamedScreenFrame(seq: 0, capturedAt: time, width: 640, height: 400, displayID: 1,
                                mapping: mapping, changed: !cells.isEmpty, diffScore: 3, changedCells: cells,
                                changedRect: nil, isSpinnerActive: spinner)
        }
        let first = ring.push(frame(1, []))
        #expect(!ring.isPointStale(globalX: 105, globalY: 105, since: first.seq))
        ring.push(frame(1.25, [FrameCell(col: 56, row: 20)], spinner: true))
        var tracker = WindowSettleTracker(bounds: CGRect(x: 20, y: 60, width: 330, height: 230),
                                          baselineSignature: "before", frameSeq: first.seq, minimumReadInterval: 0.025)
        let evaluator = SmartSettleEvaluator(config: .init(quietWindowSeconds: 0.11), baselineFrameChanges: 0,
                                              baselineAXSignature: "before", startedAt: 1)
        let initial = tracker.observe(signature: "done", isBusy: false, now: 1.26, ring: ring)
        #expect(initial.frameChangesCount == 0)
        #expect(!initial.spinnerActive)
        #expect(evaluator.evaluate(initial) == .wait(reason: "awaiting_reaction"))
        let confirmed = tracker.observe(signature: "done", isBusy: false, now: 1.29, ring: ring)
        #expect(evaluator.evaluate(confirmed) == .settled(reason: "window_ax_confirmed", needsFreshFrame: false))

        let change = ring.push(frame(1.50, [FrameCell(col: 10, row: 10)]))
        let noFollowUp = tracker.observe(signature: "before", isBusy: false, now: 1.65, ring: ring)
        #expect(evaluator.evaluate(noFollowUp) == .wait(reason: "screen_still_changing"))
        ring.push(frame(1.75, []))
        #expect(ring.isPointStale(globalX: 105, globalY: 105, since: first.seq))
        ring.reset()
        #expect(ring.isPointStale(globalX: 105, globalY: 105, since: change.seq))
    }

    @Test("Click rechecks motion after the pointer lead and before dispatch")
    func clickRechecksObservationBeforeDispatch() async {
        let mapping = ScreenMapping(shotWidth: 640, shotHeight: 400, displayOriginX: 0, displayOriginY: 0,
                                    displayWidthPt: 640, displayHeightPt: 400)
        let ring = FrameRing()
        let observed = ring.push(StreamedScreenFrame(seq: 0, capturedAt: 1, width: 640, height: 400, displayID: 1,
                                                      mapping: mapping, changed: false, diffScore: 0,
                                                      changedCells: [], changedRect: nil))
        let executor = VerifiedActionExecutor(
            scope: WindowScopeManager(), approvalGate: ApprovalGate(), guiDriver: ParityFakeGUIDriver(),
            generationProvider: { 1 }, autoApproveSafeActionsProvider: { true },
            preActionLeadDelayProvider: { _ in
                ring.push(StreamedScreenFrame(seq: 0, capturedAt: 1.25, width: 640, height: 400, displayID: 1,
                                              mapping: mapping, changed: true, diffScore: 10,
                                              changedCells: [FrameCell(col: 10, row: 10)], changedRect: nil))
                return 0
            },
            frameRing: ring
        )
        let result = await executor.executeTool(name: "click",
                                                arguments: ["x": 105, "y": 105, "expected_frame_seq": observed.seq])
        #expect(result.isError)
        #expect(result.payload["error"] as? String == "stale_target")
    }

    @Test("SmartSettleEvaluator reacts to AX changes in background mode (PR #3409) and handles timeout refresh (PR #3490)")
    func smartSettleChecks() {
        let cfg = SmartSettleConfig(quietWindowSeconds: 0.25, reactCapSeconds: 1.0, extraCapSeconds: 0.5, pollIntervalSeconds: 0.05)
        let eval = SmartSettleEvaluator(config: cfg, baselineFrameChanges: 5, baselineAXSignature: "sig-old", startedAt: 10.0)

        // Still busy indicator -> wait
        let dBusy = eval.evaluate(SmartSettleObservation(frameChangesCount: 6, lastChangedAt: 10.1, spinnerActive: false, axSignature: "sig-new", axBusyIndicatorPresent: true, now: 10.4))
        #expect(dBusy == .wait(reason: "ax_busy_indicator"))

        // Pixel still, AX changed past short settle -> settled with no forced fresh frame (PR #3409)
        let dAX = eval.evaluate(SmartSettleObservation(frameChangesCount: 5, lastChangedAt: nil, spinnerActive: false, axSignature: "sig-new", axBusyIndicatorPresent: false, now: 10.25))
        #expect(dAX == .settled(reason: "ax_changed", needsFreshFrame: false))

        // Reaction timeout with no change -> settled with needsFreshFrame = true (PR #3490)
        let dTimeout = eval.evaluate(SmartSettleObservation(frameChangesCount: 5, lastChangedAt: nil, spinnerActive: false, axSignature: "sig-old", axBusyIndicatorPresent: false, now: 11.1))
        #expect(dTimeout == .settled(reason: "no_reaction_timeout", needsFreshFrame: true))

        // Confirmation churn before baseline (count stays 5) does not trigger false pixel reaction
        let dWait = eval.evaluate(SmartSettleObservation(frameChangesCount: 5, lastChangedAt: 9.95, spinnerActive: false, axSignature: "sig-old", axBusyIndicatorPresent: false, now: 10.3))
        #expect(dWait == .wait(reason: "awaiting_reaction"))
    }

    @Test("UserInputArbiter ignores injected events, kills on Esc x2, pauses main display, and isolates Agent Desktop")
    func userInputArbiterRules() {
        var arbiter = UserInputArbiter(injectedEventTag: FreeJumpEventTag.userData, doubleEscapeWindowSeconds: 0.65, pointerTolerancePt: 25)

        // Synthetic event tagged by FreeJump is ignored
        #expect(arbiter.observe(ObservedUserInput(kind: .mouseDown, userData: FreeJumpEventTag.userData, timestamp: 1.0, x: 10, y: 10, displayID: 1), agentBusy: true, agentDisplayID: 1, agentIsolatedOnVirtualDisplay: false) == .ignore)

        // Single Esc arms kill switch without killing; second Esc within 0.65s kills even when isolated!
        #expect(arbiter.observe(ObservedUserInput(kind: .keyDown, keyCode: 53, timestamp: 2.0), agentBusy: true, agentDisplayID: 99, agentIsolatedOnVirtualDisplay: true) == .ignore)
        #expect(arbiter.observe(ObservedUserInput(kind: .keyDown, keyCode: 53, timestamp: 2.4), agentBusy: true, agentDisplayID: 99, agentIsolatedOnVirtualDisplay: true) == .emergencyKillAll)

        // Isolated on virtual Agent Desktop (99): main-display click (1) does NOT pause!
        #expect(arbiter.observe(ObservedUserInput(kind: .mouseDown, timestamp: 3.0, x: 50, y: 50, displayID: 1), agentBusy: true, agentDisplayID: 99, agentIsolatedOnVirtualDisplay: true) == .ignore)
        // Clicking directly on Agent Desktop (99) pauses
        #expect(arbiter.observe(ObservedUserInput(kind: .mouseDown, timestamp: 3.2, x: 50, y: 50, displayID: 99), agentBusy: true, agentDisplayID: 99, agentIsolatedOnVirtualDisplay: true) == .pauseForUserTakeover(reason: "mouse click"))

        // Non-isolated on main display: real click/key/large mouse move pauses
        #expect(arbiter.observe(ObservedUserInput(kind: .keyDown, keyCode: 0, timestamp: 4.0, displayID: 1), agentBusy: true, agentDisplayID: 1, agentIsolatedOnVirtualDisplay: false) == .pauseForUserTakeover(reason: "keyboard input"))
        #expect(arbiter.observe(ObservedUserInput(kind: .mouseMove, timestamp: 5.0, x: 100, y: 100, displayID: 1), agentBusy: true, agentDisplayID: 1, agentIsolatedOnVirtualDisplay: false) == .ignore)
        #expect(arbiter.observe(ObservedUserInput(kind: .mouseMove, timestamp: 5.1, x: 140, y: 100, displayID: 1), agentBusy: true, agentDisplayID: 1, agentIsolatedOnVirtualDisplay: false) == .pauseForUserTakeover(reason: "mouse movement"))
    }

    @Test("SSEEventAccumulator reassembles multi-line JSON split across data lines and flushes EOF (PR #3462)")
    func sseAccumulatorMultiLine() {
        var acc = SSEEventAccumulator()
        #expect(acc.feedLine("data: {\"type\":\"content_block_delta\",").isEmpty)
        let emitted = acc.feedLine("data: \"delta\":{\"text\":\"hi\"}}")
        #expect(emitted.count == 1)
        #expect(emitted[0].contains("\"hi\""))
        #expect(acc.feedLine("data: [DONE]") == ["[DONE]"])
        #expect(acc.feedLine("data: partial").isEmpty)
        #expect(acc.flush() == "partial")
    }

    @Test("FastGUIBackend promotes bare type to type #N (PR #3477) and highlights #N in Guide mode (PR #3506)")
    func fastGUIPromotionAndGuideHighlight() async throws {
        let driver = ParityFakeGUIDriver()
        let overlays = ParityOverlayBox()
        let obsBox = ParityObsBox()
        let scope = WindowScopeManager()
        let gate = ApprovalGate()
        let exec = VerifiedActionExecutor(scope: scope, approvalGate: gate, guiDriver: driver, generationProvider: { 1 }, autoApproveSafeActionsProvider: { true })
        let provider = DiscoveredAPIProvider(sourceLabel: "test", protocolKind: .openAIChatCompletions, baseURLString: "https://example.invalid/v1", model: "m", authMode: .bearer, secret: "s")

        // 1. Auto-promote focus #1 + bare type "hello" -> type #1 "hello"
        let backend = FastGUIBackend(
            executor: exec,
            guiDriver: driver,
            provider: provider,
            maxSteps: 2,
            actionSettleOverride: { _ in 0 },
            onOverlayCommand: { overlays.append($0) },
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            parallelEnabledProvider: { false },
            streamTransport: { req, onDelta in
                let last = req.messages.last?.text ?? ""
                obsBox.append(last)
                if req.messages.count == 1 {
                    await onDelta("focus #1\ntype \"hello\"\n")
                } else {
                    await onDelta("done \"typed\"\n")
                }
            }
        )
        try await backend.start(session: AgentSessionConfig(
            sessionID: UUID(), generation: 1,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "", workspaceURL: FileManager.default.temporaryDirectory
        ))
        try await backend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "Type hello in search"))
        var toolCalls: [ToolCallEvent] = []
        for await ev in backend.events {
            if case .toolCall(let tc) = ev { toolCalls.append(tc) }
            if case .terminal = ev { break }
        }
        #expect(toolCalls.contains { $0.name == "type" && $0.inputSummary.contains("#1") && $0.inputSummary.contains("(promoted)") })
        #expect(driver.typedElements.count == 1)
        #expect(driver.typedElements.first?.id == 1)
        #expect(driver.typedElements.first?.text == "hello")
        #expect(driver.typedBare.isEmpty)

        // 2. Guide mode highlights #2 ("Save") instead of returning a hard error (PR #3506)
        let guideBackend = FastGUIBackend(
            executor: exec,
            guiDriver: driver,
            provider: provider,
            maxSteps: 2,
            onOverlayCommand: { overlays.append($0) },
            enableAppPreRouter: false,
            perceptionMode: .axOnly,
            parallelEnabledProvider: { false },
            streamTransport: { _, onDelta in
                await onDelta("press #2\nanswer \"Click Save at the top right.\"\n")
            }
        )
        try await guideBackend.start(session: AgentSessionConfig(
            sessionID: UUID(), generation: 2,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .readOnly),
            secret: "", workspaceURL: FileManager.default.temporaryDirectory
        ))
        try await guideBackend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 2, prompt: "Press Save"))
        var guideResult = ""
        for await ev in guideBackend.events {
            if case .terminal(let t) = ev {
                if case .success(let f) = t.outcome { guideResult = f ?? "" }
                break
            }
        }
        #expect(guideResult.contains("Click Save"))
        let sawBox = overlays.all().contains {
            if case .box(_, _, _, _, let label) = $0 { return label == "Save" }
            return false
        }
        #expect(sawBox == true)
    }

    @Test("Mid-loop OnDeviceFastDecider, SecretRedactor floor (Issue #3254/#3484), and VoiceEarlyClassifier (PR #3487)")
    func deciderRedactorAndVoiceEarly() async {
        let decider = OnDeviceFastDecider(allowFoundationModels: false)
        let waitDec = await decider.evaluateMidLoop(
            goal: "Open settings", actionSummary: "click #1",
            axElementsChanged: true, busyIndicatorPresent: true,
            frameStillChanging: false, spinnerActive: false,
            recentWindowAppeared: false, irreversibleCategory: .delete
        )
        #expect(waitDec.shouldWait == true)
        #expect(waitDec.pageLoading >= 0.85)
        #expect(waitDec.riskScore >= 0.90)

        let actDec = await decider.evaluateMidLoop(
            goal: "Open settings", actionSummary: "click #1",
            axElementsChanged: true, busyIndicatorPresent: false,
            frameStillChanging: false, spinnerActive: false,
            recentWindowAppeared: false
        )
        #expect(actDec.shouldWait == false)
        #expect(actDec.stepDone >= 0.70)

        // SecretRedactor catches passwd/passphrase/passcode/pwd without over-redacting normal @ links or "Basic guide"
        let sample = "Open https://github.com/@niko0xdev and read Basic guide; passwd=supersecretvalue passphrase:anothersecretvalue"
        let redacted = SecretRedactor.redactPatterns(sample)
        #expect(redacted.contains("https://github.com/@niko0xdev"))
        #expect(redacted.contains("Basic guide"))
        #expect(!redacted.contains("supersecretvalue"))
        #expect(!redacted.contains("anothersecretvalue"))

        // VoiceEarlyClassifier recognizes file/site imperatives (PR #3487) and immediate stop words
        let openFile = VoiceEarlyClassifier.evaluatePartial("Open report.pdf", handsFree: false, agentBusy: false)
        #expect(openFile.addressedToAgent == true && openFile.looksLikeActionRequest == true)
        let openSite = VoiceEarlyClassifier.evaluatePartial("Mở github.com", handsFree: false, agentBusy: false)
        #expect(openSite.addressedToAgent == true && openSite.looksLikeActionRequest == true)
        let stopBusy = VoiceEarlyClassifier.evaluatePartial("dừng lại", handsFree: true, agentBusy: true)
        #expect(stopBusy.isStopWord == true && stopBusy.addressedToAgent == true)
        let chatter = VoiceEarlyClassifier.evaluatePartial("how was lunch", handsFree: true, agentBusy: false)
        #expect(chatter.addressedToAgent == false)
    }

    @Test("Round 3 audit: non-ASCII URLs, Authorization scheme redaction, credential floor, localized address bar, FIFO-safe readiness, and MCP expected_frame_seq")
    func round3AuditRegressions() async throws {
        // 1. Non-ASCII URL support (FreeFall PR #3364)
        let viURL = try MacToolContractValidator.validateURLString("https://vi.wikipedia.org/wiki/Hà_Nội")
        #expect(viURL.hasPrefix("https://vi.wikipedia.org/wiki/"))
        #expect(URL(string: viURL) != nil)
        #expect(throws: MacToolContractError.invalidURL) {
            try MacToolContractValidator.validateURLString("javascript:alert(1)")
        }

        // 2. Unknown Authorization scheme redaction (FreeFall PR #93)
        let authHeader = "Authorization: ApiKey super-secret-xyz123; see Basic guide"
        let redactedAuth = SecretRedactor.redactPatterns(authHeader)
        #expect(!redactedAuth.contains("super-secret-xyz123"))
        #expect(redactedAuth.contains("Basic guide"))

        // 3. Credential name floor in MemoryWriteGuard & ProceduralSkillStore (FreeFall Issue #3254)
        let memURL = FileManager.default.temporaryDirectory.appendingPathComponent("fj-r3-mem-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: memURL) }
        let memStore = SharedMemoryStore(databaseURL: memURL)
        let memPrefs = InMemoryMemoryPreferences(isMemoryEnabled: true, isDiscoveryHookEnabled: false)
        let guardObj = MemoryWriteGuard(store: memStore, preferences: memPrefs)
        let passRes = await guardObj.write(scope: .global, appName: nil, bundleIdentifier: nil, kind: .fact, text: "My passphrase is alpha beta gamma", sourceBackend: "test", source: .agent)
        if case .rejected = passRes {} else { Issue.record("Expected passphrase to be rejected by MemoryWriteGuard") }

        let badSkill = ProceduralSkill(
            id: "bad-passcode-skill",
            name: "Bad Skill",
            description: "Contains passcode",
            triggers: ["login"],
            stepsMarkdown: "1. Enter passcode 123456"
        )
        #expect(throws: (any Error).self) {
            try ProceduralSkillValidator.validate(badSkill)
        }

        // 4. Localized browser address bar Return allowed (FreeFall Issues #2684 / #2048)
        let viAddressReturn = IrreversibleActionClassifier.classify(
            call: .pressKey(combo: "return"),
            elementRole: "AXTextField",
            elementLabel: "Thanh địa chỉ",
            appName: "Messages"
        )
        #expect(viAddressReturn == nil)

        // 5. FIFO-safe readiness.json reader rejects named pipes (FreeFall Issue #3453)
        let fifoURL = FileManager.default.temporaryDirectory.appendingPathComponent("fj-r3-fifo-\(UUID().uuidString)")
        defer { unlink(fifoURL.path) }
        #expect(mkfifo(fifoURL.path, 0o600) == 0)
        #expect(ReadinessStatusWriter.readSafe(from: fifoURL) == nil)

        let regularURL = FileManager.default.temporaryDirectory.appendingPathComponent("fj-r3-ok-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: regularURL) }
        let snap = ReadinessSnapshot(
            version: "0.7.26",
            activeBackend: "fast-gui",
            permissionMode: "auto",
            summonShortcut: "opt+space",
            voiceShortcut: "ctrl+space",
            externalMCPEnabled: false,
            permissions: [:],
            problems: []
        )
        ReadinessStatusWriter.write(snap, to: regularURL)
        #expect(ReadinessStatusWriter.readSafe(from: regularURL)?.version == "0.7.26")

        // 6. MCP click expected_frame_seq refuses stale clicks (FreeFall Issue #3494)
        let validatedClick = try MacToolContractValidator.validate(
            toolName: "click",
            arguments: ["x": 1270, "y": 10, "button": "left", "clicks": 1, "expected_frame_seq": 1]
        )
        guard case .click(_, _, _, _, let seq) = validatedClick else {
            Issue.record("Expected validated .click")
            return
        }
        #expect(seq == 1)

        ScreenStreamEngine.shared.ring.reset()
        defer { ScreenStreamEngine.shared.ring.reset() }
        let mapping = ScreenMapping(shotWidth: 1280, shotHeight: 800, displayOriginX: 0, displayOriginY: 0, displayWidthPt: 1280, displayHeightPt: 800)
        let f1 = ScreenStreamEngine.shared.ring.push(StreamedScreenFrame(
            seq: 0, capturedAt: 1.0, width: 1280, height: 800, displayID: 1,
            mapping: mapping, changed: true, diffScore: 10, changedCells: [],
            changedRect: CGRect(x: 0, y: 0, width: 1280, height: 800)
        ))
        _ = ScreenStreamEngine.shared.ring.push(StreamedScreenFrame(
            seq: 0, capturedAt: 1.2, width: 1280, height: 800, displayID: 1,
            mapping: mapping, changed: true, diffScore: 1.0,
            changedCells: [FrameCell(col: 63, row: 0)],
            changedRect: CGRect(x: 1260, y: 0, width: 20, height: 20)
        ))
        let exec = VerifiedActionExecutor(scope: WindowScopeManager(), approvalGate: ApprovalGate(), guiDriver: ParityFakeGUIDriver(), generationProvider: { 1 }, autoApproveSafeActionsProvider: { true })
        let staleClick = await exec.executeTool(name: "click", arguments: ["x": 1270, "y": 10, "expected_frame_seq": Int(f1.seq)])
        #expect(staleClick.isError == true)
        #expect(staleClick.payload["error"] as? String == "stale_target")
    }
}
