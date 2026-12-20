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
