import Foundation
import Testing
@testable import FreeJumpCore

@MainActor private final class FixtureDriver: MacTargetDriver {
    var trusted = true
    let target = MacTarget(id: UUID(), label: "Fixture")
    let token = UUID()
    var stale = false
    var focusedTarget: UUID?
    var didApply = 0
    var outcome = MacResult.verified
    func windows() -> [MacTarget] { focusedTarget = target.id; return [target] }
    func prepare(_ target: UUID) -> UUID? { target == self.target.id ? token : nil }
    func apply(_ ticket: UUID, to target: UUID, text: String) -> MacResult {
        guard !stale, focusedTarget == target, target == self.target.id, ticket == token, text == "fixture" else { return .refused }
        didApply += 1
        return outcome
    }
    func invalidate() {}
}

@MainActor struct MacControlTests {
    @Test func nativeApprovalTokenIsBoundAndSingleUse() throws {
        let fixture = FixtureDriver(), control = MacControl(driver: fixture)
        let target = try #require(control.windows().first)
        try control.select(target.id)
        let action = try control.prepare(text: "fixture")
        #expect(control.approve(UUID()) == .refused)
        #expect(control.approve(action.id) == .verified)
        #expect(control.approve(action.id) == .refused)
        #expect(fixture.didApply == 1)
    }
    @Test(arguments: ["stop", "stale", "trust", "focus", "focus-missing"]) func guardChangesDeny(reason: String) throws {
        let fixture = FixtureDriver(), control = MacControl(driver: fixture)
        let target = try #require(control.windows().first)
        try control.select(target.id)
        let action = try control.prepare(text: "fixture")
        if reason == "stop" { control.stop() }
        if reason == "stale" { fixture.stale = true }
        if reason == "trust" { fixture.trusted = false }
        if reason == "focus" { fixture.focusedTarget = UUID() }
        if reason == "focus-missing" { fixture.focusedTarget = nil }
        #expect(control.approve(action.id) == .refused)
        #expect(fixture.didApply == 0)
    }
    @Test func uncertainIsNeverRetried() throws {
        let fixture = FixtureDriver(), control = MacControl(driver: fixture)
        let target = try #require(control.windows().first)
        try control.select(target.id)
        let action = try control.prepare(text: "fixture")
        fixture.outcome = .uncertain
        #expect(control.approve(action.id) == .uncertain)
        #expect(control.approve(action.id) == .refused)
        #expect(fixture.didApply == 1)
    }
}

@MainActor struct MacModelProposalTests {
    private func prepared() throws -> (FixtureDriver, MacControl, MacModelScope) {
        let fixture = FixtureDriver(), control = MacControl(driver: fixture)
        let target = try #require(control.windows().first)
        try control.select(target.id)
        return (fixture, control, try control.beginModelProposal())
    }

    private func json(_ scope: MacModelScope, with changes: [String: String] = [:]) throws -> String {
        let obj = ["kind": "fill_blank_text", "text": "fixture", "target_ref": scope.targetRef,
                   "snapshot_id": scope.snapshotID, "turn_id": scope.turnID, "reason": "Fill the field"]
            .merging(changes) { _, new in new }
        return String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    @Test func proposalRequiresNativeApprovalAndCannotReplay() throws {
        let (fixture, control, scope) = try prepared()
        let body = try json(scope)
        let proposal = try control.prepare(modelJSON: body, for: scope)
        #expect(proposal.text == "fixture")
        #expect(fixture.didApply == 0)
        #expect(throws: MacControlError.self) { try control.prepare(modelJSON: body, for: scope) }
        #expect(control.approve(proposal.id) == .verified)
        #expect(control.approve(proposal.id) == .refused)
        #expect(fixture.didApply == 1)
    }

    @Test(arguments: ["kind", "target_ref", "snapshot_id", "turn_id", "extra", "duplicate", "bidi"])
    func rejectsInvalidModelProposal(_ test: String) throws {
        let (fixture, control, scope) = try prepared()
        let body: String
        if test == "duplicate" {
            body = try json(scope).dropLast() + #","text":"fixture"}"#
        } else {
            let key = test == "bidi" ? "text" : test
            body = try json(scope, with: [key: test == "bidi" ? "\u{202E}d" : "other"])
        }
        #expect(throws: MacControlError.self) { try control.prepare(modelJSON: body, for: scope) }
        #expect(fixture.didApply == 0)
    }

    @Test func stoppedScopeIsRefused() throws {
        let (fixture, control, scope) = try prepared()
        control.stop()
        let body = try json(scope)
        #expect(throws: MacControlError.self) { try control.prepare(modelJSON: body, for: scope) }
        #expect(fixture.didApply == 0)
    }
}
