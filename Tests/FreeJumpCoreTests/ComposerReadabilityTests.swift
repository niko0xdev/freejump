import XCTest
@testable import FreeJumpCore

final class ComposerReadabilityTests: XCTestCase {
    func testPreserveTailIntentOnContentGrowthAndManualScroll() {
        var policy = TranscriptTailPolicy()
        policy.update(contentTop: 0, bottomGap: 0)
        policy.update(contentTop: 0, bottomGap: 500)
        XCTAssertTrue(policy.followsTail, "A longer reply alone must not disable following")
        policy.update(contentTop: -180, bottomGap: 320)
        XCTAssertFalse(policy.followsTail, "User viewing history should not be yanked down")
        policy.update(contentTop: -180, bottomGap: 400)
        XCTAssertFalse(policy.followsTail)
        policy.jumpToTail()
        XCTAssertTrue(policy.followsTail)
        policy.update(contentTop: -570, bottomGap: 10)
        XCTAssertTrue(policy.followsTail)
    }

    func testReturnDecisionRespectsImeAndModifiers() {
        func sends(before: Bool = false, after: Bool = false, modified: Bool = false,
                   newline: Bool = true, keyDown: Bool = true) -> Bool {
            ComposerSubmitPolicy.sendsForReturn(isInsertNewline: newline, isKeyDown: keyDown,
                                                hadMarkedText: before, hasMarkedText: after,
                                                hasLineBreakModifier: modified)
        }
        XCTAssertTrue(sends())
        XCTAssertFalse(sends(before: true), "IME can clear marked text before calling doCommand")
        XCTAssertFalse(sends(after: true))
        XCTAssertFalse(sends(modified: true))
        XCTAssertFalse(sends(newline: false))
        XCTAssertFalse(sends(keyDown: false))
    }
}
