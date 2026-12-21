import Foundation
import Testing
@testable import FreeJumpCore

private final class SkillFakeDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted: Bool = true
    var isScreenCaptureGranted: Bool = false
    var frontApp: (appName: String, bundleIdentifier: String?, windowTitle: String) = ("Finder", "com.apple.finder", "Desktop")
    var openedApps: [String] = []
    var windowText: String = "Channel #tech-leads: Hello from JC"

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) { frontApp }
    func openApp(name: String) -> VerifiedActionOutcome {
        openedApps.append(name)
        if name == "Slack" {
            frontApp = ("Slack", "com.tinyspeck.slackmacgap", "#tech-leads")
        }
        return .verified(detail: "Opened \(name)")
    }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> { .failure(.screenRecordingDenied) }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func frontmostWindowText(maxChars: Int) -> String { windowText }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
}

private final class CounterBox: @unchecked Sendable {
    var value: Int = 0
    var seenPrompts: [String] = []
    var seenFastFlags: [Bool] = []
}

@Suite("AppSkillsAndMemory")
struct AppSkillsAndMemoryTests {
    private let dummyProvider = DiscoveredAPIProvider(
        sourceLabel: "Test",
        protocolKind: .anthropicMessages,
        baseURLString: "https://example.invalid/v1",
        model: "claude-test",
        authMode: .bearer,
        secret: "sk-test-1234567890"
    )

    private func makeExecutor(driver: SkillFakeDriver) -> VerifiedActionExecutor {
        VerifiedActionExecutor(
            scope: WindowScopeManager(),
            approvalGate: ApprovalGate(timeoutSeconds: 5),
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )
    }

    @Test("BuiltInAppSkillRegistry resolves skills by bundle ID and aliases")
    func registryLookup() {
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap")?.id == "slack")
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "Unknown", bundleIdentifier: "com.apple.mail")?.id == "mail")
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "imess")?.id == "messages")
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "chrome")?.id == "chrome")
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "ghi chú")?.id == "notes")
        #expect(BuiltInAppSkillRegistry.skill(forAppName: "SomeRandomApp") == nil)
    }

    @Test("AppIntentPreRouter detects single target app without hijacking Gmail, multi-app, or coding prompts")
    func preRouterDetection() {
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "summary slack message trong hôm nay")?.id == "slack")
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "check mail hôm nay")?.id == "mail")
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "check tin nhắn imess với Vợ")?.id == "messages")
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "check gmail hôm nay") == nil)
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "copy từ slack sang notes") == nil)
        #expect(AppIntentPreRouter.detectSingleTargetApp(from: "write a python slack bot") == nil)
    }

    @Test("AppMemoryStore persists tips/shortcuts, deduplicates, caps at 6 tips, and filters secrets")
    func memoryStorePersistenceAndSafety() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("app-memory.json")

        let store = AppMemoryStore(fileURL: file)
        #expect(store.recordTip(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", tip: "Use cmd+shift+m for Activity") == true)
        #expect(store.recordTip(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", tip: "use cmd+shift+m for activity") == true) // dedupe
        #expect(store.recordTip(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", tip: "My key is sk_live_secret123") == false)
        #expect(store.recordTip(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", tip: "password is 123") == false)
        for i in 1...8 {
            store.recordTip(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", tip: "Tip number \(i)")
        }
        #expect(store.recordShortcut(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", shortcut: "cmd+shift+m") == true)
        #expect(store.recordShortcut(appName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap", shortcut: "cmd+q") == false)

        let reloaded = AppMemoryStore(fileURL: file)
        let rec = reloaded.record(forAppName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap")
        #expect(rec?.tips.count == 6)
        #expect(rec?.tips.last == "Tip number 8")
        #expect(rec?.successfulShortcuts == ["cmd+shift+m"])
        let block = reloaded.promptBlock(forAppName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap") ?? ""
        #expect(block.contains("[App Skill & Memory — Slack]"))
        #expect(block.contains("cmd+shift+m"))
    }

    @Test("FastGUICommandParser parses remember command as non-mutating")
    func parserRememberCommand() {
        var parser = FastGUICommandParser()
        let cmds = parser.consume("remember \"Use cmd+shift+m for Slack Activity\"\n")
        #expect(cmds.count == 1)
        if case .remember(let tip) = cmds.first {
            #expect(tip == "Use cmd+shift+m for Slack Activity")
            #expect(cmds.first?.isMutating == false)
        } else {
            Issue.record("Expected .remember command")
        }
    }

    @Test("FastGUIBackend pre-activates target app before Step 1 and falls back on HTTP 400 for fast Anthropic options")
    func preRouterAndFastOptionFallback() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-mem-be-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let memory = AppMemoryStore(fileURL: dir.appendingPathComponent("app-memory.json"))
        let driver = SkillFakeDriver()
        let box = CounterBox()

        let backend = FastGUIBackend(
            executor: makeExecutor(driver: driver),
            guiDriver: driver,
            provider: dummyProvider,
            maxSteps: 3,
            actionSettleOverride: { _ in 0 },
            appMemory: memory,
            enableAppPreRouter: true,
            streamTransport: { req, onDelta in
                box.value += 1
                box.seenFastFlags.append(req.useFastAnthropicOptions)
                box.seenPrompts.append(req.messages.last?.text ?? "")
                if box.value == 1 {
                    throw FastGUIStreamError.httpStatus(400, "output_config unsupported")
                }
                await onDelta("remember \"Check #tech-leads first\"\ndone \"Summary complete\"\n")
            }
        )
        try await backend.start(session: AgentSessionConfig(
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        ))
        try await backend.send(turn: AgentTurnRequest(generation: 1, prompt: "summary slack message trong hôm nay"))
        var terminal: TerminalEvent?
        for await ev in backend.events {
            if case .terminal(let t) = ev { terminal = t; break }
        }
        #expect(driver.openedApps == ["Slack"])
        #expect(box.seenFastFlags == [true, false])
        #expect(box.seenPrompts.last?.contains("[App Skill & Memory — Slack]") == true)
        #expect(box.seenPrompts.last?.contains("Frontmost app: Slack") == true)
        #expect(memory.record(forAppName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap")?.tips == ["Check #tech-leads first"])
        #expect(terminal?.outcome == .success(finalText: "Summary complete"))
    }
}
