import Foundation
import Testing
@testable import FreeJumpCore

@Suite("TurnCoordinator")
struct TurnCoordinatorTests {
    private func makeProfile(_ proto: RouterProtocol = .anthropicMessages) -> RouterProfileV2 {
        RouterProfileV2(
            name: "Fixture",
            protocolKind: proto,
            baseURLString: "http://127.0.0.1:8080",
            model: "test-model",
            authMode: .none
        )
    }

    @Test("Rejects duplicate send while a turn is running")
    func duplicateSendRejected() async throws {
        let coordinator = TurnCoordinator()
        let gate = AsyncStream<Void>.makeStream()
        let backend = FakeAgentBackend { turn, _, cont in
            for await _ in gate.stream { break }
            cont.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .success(finalText: "done"))))
        }
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        _ = try await coordinator.send(prompt: "first")
        do {
            _ = try await coordinator.send(prompt: "second")
            Issue.record("Expected TurnCoordinatorError.busy")
        } catch let error as TurnCoordinatorError {
            #expect(error == .busy)
        }
        gate.continuation.finish()
        await coordinator.stop()
    }

    @Test("Stale generation callbacks are ignored")
    func staleCallbackIgnored() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        let currentGen = await coordinator.generation
        _ = try await coordinator.send(prompt: "hello")
        await coordinator.handleEvent(.textDelta("STALE"), generation: currentGen - 1)
        let snap = await coordinator.snapshot()
        let text = snap.transcript.compactMap { item -> String? in
            if case .assistant(let t, _, _, _) = item.kind { return t }
            return nil
        }.joined()
        #expect(!text.contains("STALE"))
        await coordinator.stop()
    }

    @Test("Exactly one terminal event is accepted per turn")
    func singleTerminalPerTurn() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        let gen = await coordinator.generation
        let turnID = try await coordinator.send(prompt: "test")
        await coordinator.handleEvent(.terminal(TerminalEvent(turnID: turnID, outcome: .success(finalText: "first"))), generation: gen)
        await coordinator.handleEvent(.terminal(TerminalEvent(turnID: turnID, outcome: .failure(code: .modelFailure, message: "late error"))), generation: gen)
        let snap = await coordinator.snapshot()
        #expect(snap.lastTerminal?.outcome == .success(finalText: "first"))
        #expect(snap.statusText == "Completed.")
    }

    @Test("Changing workspace fences old turn and starts a new session")
    func changeDuringTurnStartsNewSession() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws-a")
        )
        let firstSession = await coordinator.sessionID
        let firstGen = await coordinator.generation
        _ = try await coordinator.send(prompt: "in flight")

        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws-b")
        )
        let secondSession = await coordinator.sessionID
        let secondGen = await coordinator.generation
        #expect(secondSession != firstSession)
        #expect(secondGen > firstGen)
        #expect(await backend.cancelCount >= 1)

        await coordinator.handleEvent(.textDelta("OLD-GEN"), generation: firstGen)
        let snap = await coordinator.snapshot()
        let combined = snap.transcript.compactMap { item -> String? in
            if case .assistant(let t, _, _, _) = item.kind { return t }
            return nil
        }.joined()
        #expect(!combined.contains("OLD-GEN"))
    }

    @Test("Cancel in flight labels partial output incomplete")
    func cancelInFlightMarksIncomplete() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        let gen = await coordinator.generation
        _ = try await coordinator.send(prompt: "partial")
        await coordinator.handleEvent(.textDelta("Half answer"), generation: gen)
        await coordinator.stop()
        let snap = await coordinator.snapshot()
        #expect(!snap.isBusy)
        let assistant = snap.transcript.compactMap { item -> (String, Bool)? in
            if case .assistant(let t, _, let inc, _) = item.kind { return (t, inc) }
            return nil
        }.last
        #expect(assistant?.0 == "Half answer")
        #expect(assistant?.1 == true)
    }

    @Test("Uncertain completion stays flagged as uncertain")
    func uncertainCompletion() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: makeProfile(),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        let gen = await coordinator.generation
        let turnID = try await coordinator.send(prompt: "check")
        await coordinator.handleEvent(
            .terminal(TerminalEvent(turnID: turnID, outcome: .uncertain(message: "Connection dropped after dispatch"))),
            generation: gen
        )
        let snap = await coordinator.snapshot()
        #expect(snap.lastTerminal?.outcome == .uncertain(message: "Connection dropped after dispatch"))
        let assistant = snap.transcript.compactMap { item -> (Bool, String?)? in
            if case .assistant(_, _, let inc, let rec) = item.kind { return (inc, rec) }
            return nil
        }.last
        #expect(assistant?.0 == true)
        #expect(assistant?.1?.contains("Uncertain") == true)
    }
}
