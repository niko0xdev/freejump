import Foundation
import Testing
@testable import FreeJumpCore

@Suite("AgentBackend")
struct AgentBackendTests {
    @Test("NDJSONLineBuffer decodes valid lines and enforces output caps")
    func lineBufferAndLimits() throws {
        var buffer = NDJSONLineBuffer(maxLineBytes: 128, maxTotalBytes: 256)
        let lines = try buffer.consume(Data("{\"type\":\"text\"}\n\n{\"type\":\"ok\"}\r\n".utf8))
        #expect(lines.count == 2)
        let first = try NDJSONLineBuffer.decodeObject(lines[0])
        #expect(first["type"] as? String == "text")

        #expect(throws: AgentBackendError.self) {
            _ = try NDJSONLineBuffer.decodeObject(Data("{not json".utf8))
        }

        let big = Data(repeating: 65, count: 300)
        #expect(throws: AgentBackendError.self) {
            _ = try buffer.consume(big)
        }
    }

    @Test("FakeAgentBackend drives TurnCoordinator end to end")
    func fakeBackendEndToEnd() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { turn, _, cont in
            cont.yield(.thinkingDelta("reasoning..."))
            cont.yield(.toolCall(ToolCallEvent(callID: "c1", name: "read_file", inputSummary: "README.md")))
            cont.yield(.toolResult(ToolResultEvent(callID: "c1", name: "read_file", outputSummary: "ok", isError: false)))
            cont.yield(.textDelta("Hello "))
            cont.yield(.textDelta("world"))
            cont.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .success(finalText: "Hello world"))))
        }
        let profile = RouterProfileV2(
            name: "Fake",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:8080",
            model: "fake-model",
            authMode: .none
        )
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        _ = try await coordinator.send(prompt: "hi")
        try await Task.sleep(for: .milliseconds(50))
        let snap = await coordinator.snapshot()
        #expect(!snap.isBusy)
        #expect(snap.transcript.contains { if case .toolCall = $0.kind { return true }; return false })
        #expect(snap.transcript.contains { if case .toolResult = $0.kind { return true }; return false })
        let assistant = snap.transcript.compactMap { item -> (String, String, Bool)? in
            if case .assistant(let text, let thinking, let incomplete, _) = item.kind {
                return (text, thinking, incomplete)
            }
            return nil
        }.first
        #expect(assistant?.0 == "Hello world")
        #expect(assistant?.1 == "reasoning...")
        #expect(assistant?.2 == false)
    }
}
