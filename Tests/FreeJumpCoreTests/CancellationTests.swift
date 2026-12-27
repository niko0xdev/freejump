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

    @Test("Stop fences a scoped action after approval and rejects queued input until teardown")
    func stopAfterApproval() async throws {
        struct StopOnActing: AgentPresenceSink {
            let fence: InputDispatchFence
            func emit(_ event: AgentPresenceEvent) {
                if event.phase == .acting { fence.invalidate() }
            }
        }
        let ax = MockWindowScopeDriver()
        let token = UUID()
        ax.windows = [(token, NativeWindowIdentity(pid: 88, launchDate: Date(), appName: "Fixture", title: "Cancel"))]
        ax.validTokens = [token]
        ax.nodesByToken[token] = [RawAXElementEntry(role: "AXButton", label: "Go", value: nil, actions: ["AXPress"])]
        let scope = WindowScopeManager(driver: ax)
        let ref = try #require(scope.ensureAutoScopeIfEmpty().first).windowRef
        let element = try #require(scope.readWindow(windowRef: ref).nodes.first).elementRef
        let gui = LiveMacGUIDriver()
        let fence = gui.liveInputFence
        let initial = try #require(fence.permit())
        let executor = VerifiedActionExecutor(scope: scope, approvalGate: ApprovalGate(), guiDriver: gui,
            generationProvider: { 1 }, autoApproveSafeActionsProvider: { true }, presenceSink: StopOnActing(fence: fence))

        let result = await executor.executeTool(name: "press", arguments: ["element_ref": element])
        #expect(result.isError)
        #expect(ax.pressCalls == 0)
        #expect(!fence.allows(initial))

        let firstStop = fence.suspend()
        let secondStop = fence.suspend()
        fence.invalidate()
        fence.resume(after: secondStop)
        let queued = await executor.executeTool(name: "press", arguments: ["element_ref": element])
        #expect(queued.payload["error"] as? String == "input_stopped")
        fence.resume(after: firstStop)
        let resumed = try #require(fence.permit())
        #expect(fence.allows(resumed))
        #expect(!fence.allows(initial))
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
