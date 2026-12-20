import Foundation
import Testing
@testable import FreeJumpCore

@Suite("SessionContinuity")
struct SessionContinuityTests {
    @Test("Two turns share history in memory and reset clears it")
    func twoTurnContinuityAndReset() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { turn, history, cont in
            let reply = history.count >= 2 ? "TURN2:\(history.joined(separator: "|"))" : "TURN1:\(turn.prompt)"
            cont.yield(.textDelta(reply))
            cont.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .success(finalText: reply))))
        }
        let profile = RouterProfileV2(
            name: "Local",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:8080",
            model: "m",
            authMode: .none
        )
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )

        _ = try await coordinator.send(prompt: "ZEBRA-ONE")
        try await Task.sleep(for: .milliseconds(40))
        _ = try await coordinator.send(prompt: "SECOND-TURN")
        try await Task.sleep(for: .milliseconds(40))

        let snap = await coordinator.snapshot()
        let lastText = snap.transcript.compactMap { item -> String? in
            if case .assistant(let text, _, _, _) = item.kind { return text }
            return nil
        }.last
        #expect(lastText == "TURN2:ZEBRA-ONE|SECOND-TURN")

        await coordinator.stop(clearTranscript: true)
        let cleared = await coordinator.snapshot()
        #expect(cleared.transcript.isEmpty)
        #expect(await backend.turnHistory.isEmpty)
    }

    @Test("IsolatedTempDirectory leaves no files after cleanup")
    func isolatedDirectoryCleanup() throws {
        let dir = try IsolatedTempDirectory(prefix: "freejump-continuity-test")
        let marker = dir.url.appendingPathComponent("session.json")
        try "{}".write(to: marker, atomically: true, encoding: .utf8)
        #expect(FileManager.default.fileExists(atPath: marker.path))
        dir.cleanup()
        #expect(!FileManager.default.fileExists(atPath: dir.url.path))
    }
}
