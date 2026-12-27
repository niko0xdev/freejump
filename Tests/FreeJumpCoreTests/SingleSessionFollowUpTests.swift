import Foundation
import Testing
@testable import FreeJumpCore

@Suite("Single Personal Session & Follow-Up Continuity")
struct SingleSessionFollowUpTests {
    private actor RequestHistoryBox {
        var histories: [[String]] = []
        func append(_ h: [String]) { histories.append(h) }
    }

    @Test("FastGUIBackend preserves restoredHistorySeed across start(session:) and clears only on clearSessionHistory()")
    func restoredHistorySurvivesStartAndClearsExplicitly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-single-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedMemoryStore(databaseURL: dir.appendingPathComponent("memory.sqlite"))
        let prefs = InMemoryMemoryPreferences(isMemoryEnabled: false)
        let box = RequestHistoryBox()

        let driver = FollowUpStubDriver()
        let executor = VerifiedActionExecutor(
            scope: WindowScopeManager(),
            approvalGate: ApprovalGate(timeoutSeconds: 5),
            guiDriver: driver,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true },
            memoryStore: store,
            memoryPreferences: prefs
        )
        let provider = DiscoveredAPIProvider(
            sourceLabel: "Test",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:1",
            model: "test",
            authMode: .none,
            secret: ""
        )
        let backend = FastGUIBackend(
            executor: executor,
            guiDriver: driver,
            provider: provider,
            maxSteps: 2,
            actionSettleOverride: { _ in 0 },
            memoryStore: store,
            memoryPreferences: prefs,
            enableAppPreRouter: false,
            streamTransport: { req, onDelta in
                await box.append(req.messages.map { "\($0.role):\($0.text)" })
                await onDelta("done \"ok\"\n")
            }
        )

        // Seed history BEFORE start(session:) — simulates app relaunch / mode switch.
        await backend.restoreCompactedHistory([
            SavedHistoryPair(role: "user", text: "Previous request: Mac Mini M4 15tr + LG 8tr"),
            SavedHistoryPair(role: "assistant", text: "Result: Tổng cộng 23 triệu."),
            SavedHistoryPair(role: "user", text: "Dangling user msg that must be dropped")
        ])
        await backend.appendExternalTurn(prompt: "mở Slack", outcome: "Opened Slack")

        try await backend.start(session: AgentSessionConfig(
            sessionID: UUID(),
            generation: 1,
            executablePath: FastGUIBackend.sentinelExecutablePath,
            profile: RouterProfileV2.cliDefault(permissionMode: .auto),
            secret: "",
            workspaceURL: dir
        ))
        try await backend.send(turn: AgentTurnRequest(turnID: UUID(), generation: 1, prompt: "Bỏ màn hình đi"))
        for await ev in backend.events {
            if case .terminal = ev { break }
        }

        let captured = await box.histories
        #expect(captured.count == 1)
        let joined = captured[0].joined(separator: "\n")
        #expect(joined.contains("Mac Mini M4 15tr + LG 8tr"))
        #expect(joined.contains("mở Slack"))
        #expect(!joined.contains("Dangling user msg"))

        await backend.clearSessionHistory()
        #expect(await backend.exportCompactedHistory().isEmpty)
    }

    @Test("AgentTurnMemoryCompactor keeps 1400-char outcomes, strips raw web XML, and sanitizes alternation")
    func compactorAndAlternation() {
        let longOutcome = String(repeating: "A", count: 1200)
        let pair = AgentTurnMemoryCompactor.compactTurn(
            prompt: "check news",
            actions: [
                "Done.",
                "web_search: <untrusted_web_result query=\"news\">\n1. headline\n2. more noise"
            ],
            notes: ["Prefers 3 bullets"],
            outcome: longOutcome,
            wasQuestion: false
        )
        #expect(pair.count == 2)
        #expect(pair[1].text.contains(longOutcome))
        #expect(!pair[1].text.contains("<untrusted_web_result"))
        #expect(!pair[1].text.contains("Done."))

        let messy = [
            FastGUIMessage(role: "assistant", text: "leading assistant"),
            FastGUIMessage(role: "user", text: "u1"),
            FastGUIMessage(role: "user", text: "u2"),
            FastGUIMessage(role: "assistant", text: "a1"),
            FastGUIMessage(role: "user", text: "trailing dangling user")
        ]
        let clean = AgentTurnMemoryCompactor.sanitizeAlternatingHistory(messy)
        #expect(clean.count == 2)
        #expect(clean[0].role == "user")
        #expect(clean[0].text == "u1\nu2")
        #expect(clean[1].role == "assistant")
        #expect(clean[1].text == "a1")
    }

    @Test("TurnCoordinator.restoreTranscript and appendSyntheticTurn keep continuity across turns")
    func coordinatorRestoreAndSynthetic() async {
        let coord = TurnCoordinator()
        await coord.restoreTranscript([
            TranscriptItem(turnID: UUID(), kind: .user("Turn 1")),
            TranscriptItem(turnID: UUID(), kind: .assistant(text: "Answer 1", thinking: "", isIncomplete: false, receipt: nil))
        ])
        await coord.appendSyntheticTurn(prompt: "mở Mail", response: "✅ Opened Mail")
        let snap = await coord.snapshot()
        #expect(snap.transcript.count == 4)
        #expect(snap.statusText == "Completed.")
    }

    @Test("ChatSessionStore primaryPersonalSessionID migrates legacy latest chat and clears cleanly")
    func primaryPersonalSessionLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fj-chats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ChatSessionStore(directoryURL: dir)

        let legacy = SavedChatSession(
            id: UUID(),
            title: "Legacy chat",
            messages: [
                SavedChatMessage(role: "user", text: "Hi"),
                SavedChatMessage(role: "assistant", text: "Hello")
            ]
        )
        _ = try await store.save(legacy)

        let migrated = await store.loadPrimaryPersonalSession()
        #expect(migrated?.id == legacy.id)

        let primary = SavedChatSession(
            id: ChatSessionStore.primaryPersonalSessionID,
            title: "Personal",
            messages: [
                SavedChatMessage(role: "user", text: "Buy Mac Mini"),
                SavedChatMessage(role: "assistant", text: "15M VND")
            ]
        )
        _ = try await store.save(primary)
        let loaded = await store.loadPrimaryPersonalSession()
        #expect(loaded?.id == ChatSessionStore.primaryPersonalSessionID)

        let fallbackHist = ChatSessionStore.buildCompactedHistory(from: primary.messages)
        #expect(fallbackHist.count == 2)

        await store.clearPrimaryPersonalSession()
        #expect(await store.load(id: ChatSessionStore.primaryPersonalSessionID) == nil)
    }
}

private final class FollowUpStubDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted: Bool { true }
    var isScreenCaptureGranted: Bool { false }
    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        ("Finder", "com.apple.finder", "")
    }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        .failure(.captureFailed)
    }
    func openApp(name: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func pasteText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "ok") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "ok") }
}
