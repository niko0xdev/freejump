import Foundation
import Testing
@testable import FreeJumpCore

@Suite("Composer")
struct ComposerTests {
    @Test("Vietnamese IME marked text never submits on Return")
    func imeGuardBlocksMarkedText() {
        #expect(!ComposerSubmitPolicy.sendsForReturn(isInsertNewline: true, isKeyDown: true, hadMarkedText: true, hasMarkedText: false, hasLineBreakModifier: false))
        #expect(!ComposerSubmitPolicy.sendsForReturn(isInsertNewline: true, isKeyDown: true, hadMarkedText: false, hasMarkedText: true, hasLineBreakModifier: false))
        #expect(!ComposerSubmitPolicy.sendsForReturn(isInsertNewline: true, isKeyDown: true, hadMarkedText: false, hasMarkedText: false, hasLineBreakModifier: true))
        #expect(ComposerSubmitPolicy.sendsForReturn(isInsertNewline: true, isKeyDown: true, hadMarkedText: false, hasMarkedText: false, hasLineBreakModifier: false))
    }

    @Test("Late events after Stop do not change the transcript")
    func lateEventsAfterStopIgnored() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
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
        let gen = await coordinator.generation
        _ = try await coordinator.send(prompt: "hi")
        await coordinator.handleEvent(.textDelta("Before stop"), generation: gen)
        await coordinator.stop()
        let afterStop = await coordinator.snapshot().transcript

        await coordinator.handleEvent(.textDelta("LATE-TEXT"), generation: gen)
        await coordinator.handleEvent(.toolCall(ToolCallEvent(callID: "late", name: "Bash", inputSummary: "rm")), generation: gen)
        let afterLate = await coordinator.snapshot().transcript
        #expect(afterStop == afterLate)
    }

    @Test("Doctor inspection returns plain-language fixes for missing CLIs and Accessibility off")
    func doctorChecks() async {
        let registry = AgentRegistry(searchDirectories: ["/nonexistent/dir"])
        let report = await DoctorChecker.inspect(registry: registry, accessibilityTrusted: false)
        #expect(report.accessibilityCheck.status == .warning)
        #expect(report.accessibilityCheck.remediationHint?.contains("System Settings") == true)
        #expect(report.agentChecks.allSatisfy { $0.remediationHint?.isEmpty == false })
    }
}
