import Foundation
import Testing
@testable import FreeJumpCore

private final class ResearchScopeDriver: WindowScopeDriver, @unchecked Sendable {
    let isTrusted = true
    let target = UUID()
    let neighbor = UUID()
    let delay: TimeInterval
    let expected: String
    let shouldSucceed: Bool
    private let lock = NSLock()
    private var started: TimeInterval?
    private var presses = 0
    private var wrongPresses = 0

    init(delay: TimeInterval, expected: String, shouldSucceed: Bool) {
        self.delay = delay
        self.expected = expected
        self.shouldSucceed = shouldSucceed
    }

    func timing() -> (TimeInterval?, Int, Int) {
        lock.withLock { (started, presses, wrongPresses) }
    }

    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] {
        // The neighboring window deliberately shares the PID and advertises the expected result.
        let launched = Date(timeIntervalSince1970: 0)
        return [(target, .init(pid: 999_999, launchDate: launched, appName: "Fixture", title: "Target")),
                (neighbor, .init(pid: 999_999, launchDate: launched, appName: "Fixture", title: "Neighbor"))]
    }

    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool {
        token == target || token == neighbor
    }

    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity,
                        limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        let press = timing().0
        let result: String
        if token == neighbor {
            result = expected
        } else if let press {
            let elapsed = ProcessInfo.processInfo.systemUptime - press
            result = elapsed < delay ? "Working" : (shouldSucceed ? expected : "Failed")
        } else {
            result = "Ready"
        }
        return ([.init(role: "AXButton", label: "Apply", value: nil, actions: ["AXPress"]),
                 .init(role: "AXStaticText", label: result, value: nil)], false)
    }

    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome {
        lock.withLock {
            presses += 1
            if windowToken != target { wrongPresses += 1 }
            if started == nil { started = ProcessInfo.processInfo.systemUptime }
        }
        return .verified(detail: "Pressed")
    }

    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome {
        .refused(reason: "Unused fixture operation")
    }

    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome {
        .refused(reason: "Unused fixture operation")
    }
}

@Suite("Postcondition research")
struct PostconditionResearchTests {
    private struct Sample: Codable {
        let scenario: String
        let milliseconds: Double?
        let verified: Bool
        let falseDone: Bool
        let wrongClicks: Int
        let focusSteals: Int
    }

    @Test("Scripted target states benchmark without system input or model requests",
          .enabled(if: ProcessInfo.processInfo.environment["FREEJUMP_RESEARCH_OUTPUT"] != nil))
    func benchmark() async throws {
        let environment = ProcessInfo.processInfo.environment
        let output = try #require(environment["FREEJUMP_RESEARCH_OUTPUT"])
        let count = min(100, max(1, Int(environment["FREEJUMP_RESEARCH_PAIRS"] ?? "30") ?? 30))
        var parser = FastGUICommandParser()
        let semantic = parser.parseLine(#"wait_for "win_fixture" "Saved" 150"#) != nil
        var samples: [Sample] = []
        for i in 0..<count {
            for (index, scenario) in ["Save", "Tab", "Dropdown", "Failed save"].enumerated() {
                let success = index != 3
                let expected = ["Saved", "Selected tab", "Selected option", "Saved"][index]
                let delay = Double(27 + (i * 17 + index * 11) % 77) / 1000
                let driver = ResearchScopeDriver(delay: delay, expected: expected, shouldSucceed: success)
                let scope = WindowScopeManager(driver: driver)
                let listed = scope.ensureAutoScopeIfEmpty()
                let window = try #require(listed.first(where: { $0.title == "Target" })).windowRef
                let button = try #require(scope.readWindow(windowRef: window).nodes.first).elementRef
                let gui = MockMacGUIDriver()
                let executor = VerifiedActionExecutor(scope: scope, approvalGate: ApprovalGate(), guiDriver: gui,
                    generationProvider: { 1 }, autoApproveSafeActionsProvider: { true })
                let provider = DiscoveredAPIProvider(sourceLabel: "Fixture", protocolKind: .anthropicMessages,
                    baseURLString: "https://example.invalid/v1", model: "script", authMode: .bearer, secret: "fixture")
                actor Counter {
                    var step = 0
                    func next() -> Int { step += 1; return step }
                }
                let counter = Counter()
                // The baseline gets a fixed delay covering the fixture's longest transition.
                // Both paths request the same postcondition and attempt the same completion.
                let wait = semantic && success ? "wait_for \"\(window)\" \"\(expected)\" 145" : "wait 145"
                let backend = FastGUIBackend(executor: executor, guiDriver: gui, provider: provider,
                    maxSteps: 3, actionSettleOverride: { _ in 0 },
                    streamTransport: { _, onDelta in
                        if await counter.next() == 1 {
                            await onDelta("press_ref \"\(button)\"\nread_window \"\(window)\"\n")
                        } else {
                            await onDelta("\(wait)\nverify_state \"\(window)\" \"\(expected)\"\ndone \"Applied\"\n")
                        }
                    })
                let events = backend.events
                let reader = Task {
                    var verifiedAt: TimeInterval?
                    var endedSuccessfully = false
                    for await event in events {
                        if case .toolResult(let event) = event,
                           event.name == "verify_state", !event.isError, event.outputSummary.contains("All postconditions matched") {
                            verifiedAt = verifiedAt ?? ProcessInfo.processInfo.systemUptime
                        }
                        if case .terminal(let event) = event {
                            if case .success = event.outcome { endedSuccessfully = true }
                            break
                        }
                    }
                    return (verifiedAt, endedSuccessfully)
                }
                try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "Run the fixture operation and verify the result."))
                let (verifiedAt, endedSuccessfully) = await reader.value
                let (started, presses, wrongPresses) = driver.timing()
                let elapsed = started.flatMap { begin in verifiedAt.map { ($0 - begin) * 1000 } }
                let stoleFocus = LiveMacGUIDriver.shouldRestoreUserFocus(previous: 1, current: 3, activated: 2)
                samples.append(Sample(scenario: scenario, milliseconds: elapsed, verified: elapsed != nil,
                                      falseDone: endedSuccessfully && elapsed == nil,
                                      wrongClicks: wrongPresses + max(0, presses - 1), focusSteals: stoleFocus ? 1 : 0))
            }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}

@Suite("Scoped postconditions")
struct ScopedPostconditionTests {
    @Test("Window waits require a scoped reference, exact text and a bounded timeout")
    func waitSyntax() {
        var parser = FastGUICommandParser()
        #expect(parser.parseLine(#"wait_for "win_fixture" "Saved 123" 80"#) ==
                .waitForWindowText(windowRef: "win_fixture", text: "Saved 123", present: true, milliseconds: 80))
        #expect(parser.parseLine(#"wait_gone "win_fixture" "Loading""#) ==
                .waitForWindowText(windowRef: "win_fixture", text: "Loading", present: false, milliseconds: 1500))
        #expect(parser.parseLine(#"wait_for "win_fixture" "Saved" 5001"#) == .invalidWindowWait)
        #expect(parser.parseLine(#"wait_gone "win_fixture" "Saved" press return"#) == .invalidWindowWait)
        #expect(parser.parseLine(#"wait_gone "win_fixture" "Saved"#) == .invalidWindowWait)
    }

    @Test("Waits read only the target, preserve element refs, and distinguish negative text")
    func waitScope() async throws {
        let driver = ResearchScopeDriver(delay: 0, expected: "Saved", shouldSucceed: false)
        let scope = WindowScopeManager(driver: driver)
        let window = try #require(scope.ensureAutoScopeIfEmpty().first { $0.title == "Target" }).windowRef
        let button = try #require(scope.readWindow(windowRef: window).nodes.first).elementRef
        let executor = VerifiedActionExecutor(scope: scope, approvalGate: ApprovalGate(), guiDriver: MockMacGUIDriver(),
                                              generationProvider: { 1 })
        #expect(await executor.waitForWindowText(windowRef: window, text: "Saved", present: true, milliseconds: 55) == .timedOut)
        #expect(await executor.waitForWindowText(windowRef: window, text: "Saved", present: false, milliseconds: 100) == .matched)
        #expect(try scope.resolveElement(elementRef: button).node.label == "Apply")
        #expect(await executor.waitForWindowText(windowRef: "win_unknown", text: "Saved", present: false, milliseconds: 55) == .unavailable)
    }

    @Test("Unobservable windows cannot satisfy absence, and a cancelled wait stops")
    func waitUnavailable() async throws {
        let driver = MockWindowScopeDriver()
        let token = UUID()
        driver.windows = [(token, .init(pid: 999_999, launchDate: Date(), appName: "Fixture", title: "Empty"))]
        driver.validTokens = [token]
        driver.nodesByToken[token] = []
        let scope = WindowScopeManager(driver: driver)
        let window = try #require(scope.ensureAutoScopeIfEmpty().first).windowRef
        let executor = VerifiedActionExecutor(scope: scope, approvalGate: ApprovalGate(), guiDriver: MockMacGUIDriver(),
                                              generationProvider: { 1 })
        #expect(await executor.waitForWindowText(windowRef: window, text: "Loading", present: false, milliseconds: 55) == .timedOut)
        let wait = Task { await executor.waitForWindowText(windowRef: window, text: "Loading", present: true, milliseconds: 5000) }
        wait.cancel()
        #expect(await wait.value == .cancelled)
    }

    @Test("Only the app activated by FreeJump permits restoring the previous focus")
    func focusRestoration() {
        #expect(LiveMacGUIDriver.shouldRestoreUserFocus(previous: 1, current: 2, activated: 2))
        #expect(!LiveMacGUIDriver.shouldRestoreUserFocus(previous: 1, current: 3, activated: 2))
        #expect(!LiveMacGUIDriver.shouldRestoreUserFocus(previous: 1, current: 1, activated: 2))
        #expect(!LiveMacGUIDriver.shouldRestoreUserFocus(previous: 1, current: 2, activated: nil))
        #expect(!LiveMacGUIDriver.shouldRestoreUserFocus(previous: 1, current: nil, activated: 2))
    }
}
