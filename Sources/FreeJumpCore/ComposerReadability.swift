import Foundation

public struct TranscriptTailPolicy {
    public private(set) var followsTail = true
    private var previousTop: CGFloat?

    public init() {}

    public mutating func update(contentTop: CGFloat, bottomGap: CGFloat) {
        guard contentTop.isFinite, bottomGap.isFinite else { return }
        // Streaming changes content height while the top stays put. It must
        // not turn a subscribed reader into a history reader.
        if let previousTop, abs(contentTop - previousTop) > 1 {
            followsTail = bottomGap <= 28
        }
        self.previousTop = contentTop
    }

    public mutating func jumpToTail() { followsTail = true }
}

public enum ComposerSubmitPolicy {
    public static func sendsForReturn(
        isInsertNewline: Bool, isKeyDown: Bool, hadMarkedText: Bool,
        hasMarkedText: Bool, hasLineBreakModifier: Bool
    ) -> Bool {
        isInsertNewline && isKeyDown && !hadMarkedText && !hasMarkedText && !hasLineBreakModifier
    }
}
