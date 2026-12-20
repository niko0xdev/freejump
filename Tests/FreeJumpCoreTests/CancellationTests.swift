import Foundation
import Testing
@testable import FreeJumpCore

@Suite("Cancellation")
struct CancellationTests {
    @Test("Stop invalidates pending approval and runs zero actions")
    func stopInvalidatesPendingApproval() async throws {
        let driver = MockWindowScopeDriver()
        let token = UUID()
        driver.windows = [(token, NativeWindowIdentity(pid: 88, launchDate: Date(), appName: "Fixture", title: "Cancel"))]
        driver.validTokens = [token]
        driver.nodesByToken[token] = [RawAXElementEntry(role: "AXButton", label: "Go", value: nil, actions: ["AXPress"])]

        let scope = WindowScopeManager(driver: driver)
        let listed = scope.refreshAvailableWindows()
        scope.setScopedWindows([listed[0].windowRef])
        let snap = try scope.readWindow(windowRef: listed[0].windowRef)

        let gate = ApprovalGate(timeoutSeconds: 10)
        let coordinator = TurnCoordinator()
        _ = await coordinator.addCancelHook {
            await gate.invalidateAll()
        }

        let executor = VerifiedActionExecutor(scope: scope, approvalGate: gate, generationProvider: {
            await coordinator.generation
        })
        let pressTask = Task {
            await executor.executeTool(name: "press", arguments: ["element_ref": snap.nodes[0].elementRef])
        }
        try await Task.sleep(for: .milliseconds(25))
        #expect(await gate.currentRequest() != nil)

        await coordinator.stop()
        let result = await pressTask.value
        #expect(result.isError == true)
        #expect(result.payload["status"] as? String == "refused")
        #expect(driver.pressCalls == 0)
    }

    @Test("OwnedProcessGroup terminates parent and child shell subprocesses")
    func processGroupTerminationLeavesNoOrphans() throws {
        let dir = try IsolatedTempDirectory(prefix: "freejump-pg-test")
        defer { dir.cleanup() }
        let pidFile = dir.url.appendingPathComponent("grandchild.pid")
        let script = "sleep 30 & echo $! > '\(pidFile.path)'; wait"
        let proc = try OwnedProcessGroup.spawn(
            executablePath: "/bin/sh",
            arguments: ["-c", script],
            currentDirectory: dir.url,
            environment: ["PATH": "/usr/bin:/bin"]
        )
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: pidFile.path) && Date() < deadline {
            usleep(20_000)
        }
        #expect(OwnedProcessGroup.groupHasLivingProcesses(pgid: proc.pid))
        proc.terminateGroup(graceMilliseconds: 200)
        _ = proc.waitForExit()
        proc.closeStdin()
        proc.closeStdout()
        proc.closeStderr()
        usleep(50_000)
        #expect(!OwnedProcessGroup.groupHasLivingProcesses(pgid: proc.pid))
    }
}
