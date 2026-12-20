import Foundation
import Testing
@testable import FreeJumpCore

@Suite("VerifiedAction")
struct VerifiedActionTests {
    @Test("Executes approved action and reports verified or uncertain with no auto-retry")
    func verifiedAndUncertainOutcomes() async throws {
        let driver = MockWindowScopeDriver()
        let token = UUID()
        driver.windows = [(token, NativeWindowIdentity(pid: 77, launchDate: Date(), appName: "Fixture", title: "Demo"))]
        driver.validTokens = [token]
        driver.nodesByToken[token] = [
            RawAXElementEntry(role: "AXTextField", label: "Query", value: "", isSettable: true),
            RawAXElementEntry(role: "AXButton", label: "Check", value: nil, actions: ["AXPress"])
        ]

        let scope = WindowScopeManager(driver: driver)
        let listed = scope.refreshAvailableWindows()
        scope.setScopedWindows([listed[0].windowRef])
        let snap = try scope.readWindow(windowRef: listed[0].windowRef)
        let fieldRef = snap.nodes[0].elementRef

        let gate = ApprovalGate(timeoutSeconds: 2)
        let executor = VerifiedActionExecutor(scope: scope, approvalGate: gate, generationProvider: { 1 })

        // Approved set_value -> verified
        let setTask = Task {
            await executor.executeTool(name: "set_value", arguments: ["element_ref": fieldRef, "text": "hello world"])
        }
        try await Task.sleep(for: .milliseconds(25))
        let req = try #require(await gate.currentRequest())
        _ = await gate.decide(requestID: req.id, expectedGeneration: 1, expectedCall: req.call, approve: true)
        let res1 = await setTask.value
        #expect(res1.isError == false)
        #expect(res1.payload["status"] as? String == "verified")
        #expect(driver.setValueCalls.count == 1)

        // Uncertain result is NOT retried automatically
        driver.nextSetValueOutcome = .uncertain(reason: "read-back missing")
        let setTask2 = Task {
            await executor.executeTool(name: "set_value", arguments: ["element_ref": fieldRef, "text": "second"])
        }
        try await Task.sleep(for: .milliseconds(25))
        let req2 = try #require(await gate.currentRequest())
        _ = await gate.decide(requestID: req2.id, expectedGeneration: 1, expectedCall: req2.call, approve: true)
        let res2 = await setTask2.value
        #expect(res2.isError == true)
        #expect(res2.payload["status"] as? String == "uncertain")
        #expect(driver.setValueCalls.count == 2)
    }
}
