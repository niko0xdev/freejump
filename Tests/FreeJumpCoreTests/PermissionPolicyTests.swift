import Foundation
import Testing
@testable import FreeJumpCore

@Suite("PermissionPolicy")
struct PermissionPolicyTests {
    @Test("Ask mode surfaces permission request and forwards Deny decision")
    func askModePermissionDeny() async throws {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend { _, _, _ in }
        let profile = RouterProfileV2(
            name: "AskProfile",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:8080",
            model: "test-model",
            authMode: .none,
            permissionMode: .ask
        )
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp")
        )
        let gen = await coordinator.generation
        _ = try await coordinator.send(prompt: "edit file")
        await coordinator.handleEvent(
            .permissionRequest(PermissionRequestEvent(requestID: "req-1", toolName: "Write", summary: "Write foo.txt", isWriteOperation: true)),
            generation: gen
        )
        let pending = await coordinator.pendingPermission
        #expect(pending?.requestID == "req-1")

        await coordinator.respondToPermission(requestID: "req-1", allow: false)
        #expect(await coordinator.pendingPermission == nil)
        let responses = await backend.permissionResponses
        #expect(responses.count == 1)
        #expect(responses[0].requestID == "req-1")
        #expect(responses[0].allow == false)
        await coordinator.stop()
    }

    @Test("Workspace change starts a brand new session")
    func workspaceChangeStartsNewSession() async {
        let coordinator = TurnCoordinator()
        let backend = FakeAgentBackend()
        let profile = RouterProfileV2(
            name: "P",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:8080",
            model: "m",
            authMode: .none,
            permissionMode: .readOnly
        )
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/one")
        )
        let s1 = await coordinator.sessionID
        await coordinator.configureSession(
            backend: backend,
            executablePath: "/usr/bin/fake",
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/two")
        )
        let s2 = await coordinator.sessionID
        #expect(s1 != s2)
    }

    @Test("Child PATH preserves executable dir and Bun/Homebrew dirs")
    func childPathIncludesInterpreters() {
        let path = ChildEnvironmentBuilder.buildPATH(
            executablePath: "/custom/tools/opencode",
            homeDirectory: "/Users/testuser"
        )
        #expect(path.contains("/custom/tools"))
        #expect(path.contains("/opt/homebrew/bin"))
        #expect(path.contains("/Users/testuser/.bun/bin"))
    }
}
