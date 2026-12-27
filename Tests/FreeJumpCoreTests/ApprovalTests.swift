import Foundation
import Testing
@testable import FreeJumpCore

@Suite("Approval")
struct ApprovalTests {
    @Test("Deny, mismatch, duplicate confirm, and timeout perform zero actions")
    func approvalGuards() async throws {
        let gate = ApprovalGate(timeoutSeconds: 2.0)
        let call = ValidatedMacToolCall.press(elementRef: "el_abcd1234efgh")

        // Deny
        let denyTask = Task {
            await gate.requestApproval(generation: 1, call: call, appName: "Fixture", windowTitle: "Main", operationLabel: "Press")
        }
        try await Task.sleep(for: .milliseconds(20))
        let req1 = try #require(await gate.currentRequest())
        let accepted = await gate.decide(requestID: req1.id, expectedGeneration: 1, expectedCall: call, approve: false)
        #expect(accepted)
        let duplicate = await gate.decide(requestID: req1.id, expectedGeneration: 1, expectedCall: call, approve: true)
        #expect(!duplicate)
        if case .denied = await denyTask.value {} else { Issue.record("Expected denied") }

        // Timeout (dedicated short-timeout gate so loaded CI runners never flake other checks)
        let timeoutGate = ApprovalGate(timeoutSeconds: 0.15)
        let timeoutDecision = await timeoutGate.requestApproval(generation: 1, call: call, appName: "Fixture", windowTitle: "Main", operationLabel: "Press")
        #expect(timeoutDecision == .timedOut)

        // Argument mismatch
        let mismatchTask = Task {
            await gate.requestApproval(generation: 2, call: call, appName: "Fixture", windowTitle: "Main", operationLabel: "Press")
        }
        try await Task.sleep(for: .milliseconds(20))
        let req2 = try #require(await gate.currentRequest())
        let wrongCall = ValidatedMacToolCall.press(elementRef: "el_other123456")
        let acceptedMismatch = await gate.decide(requestID: req2.id, expectedGeneration: 2, expectedCall: wrongCall, approve: true)
        #expect(!acceptedMismatch)
        if case .denied = await mismatchTask.value {} else { Issue.record("Expected denied on mismatch") }

        // Stale generation
        let staleTask = Task {
            await gate.requestApproval(generation: 3, call: call, appName: "Fixture", windowTitle: "Main", operationLabel: "Press")
        }
        try await Task.sleep(for: .milliseconds(20))
        let req3 = try #require(await gate.currentRequest())
        let acceptedStale = await gate.decide(requestID: req3.id, expectedGeneration: 99, expectedCall: call, approve: true)
        #expect(!acceptedStale)
        if case .denied = await staleTask.value {} else { Issue.record("Expected denied on stale generation") }
    }
}
