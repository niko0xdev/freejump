import Foundation

/// Pure classifier deciding whether a pointer event represents human takeover
/// rather than FreeJump's own injected CGEvent or micro-jitter.
public enum PointerTakeoverClassifier {
    public static func isUserPointerTakeover(
        isMouseDown: Bool,
        isInjectedEvent: Bool,
        isTrackerPosting: Bool,
        movementDistance: Double,
        threshold: Double = 6.0
    ) -> Bool {
        if isInjectedEvent || isTrackerPosting {
            return false
        }
        if isMouseDown {
            return true
        }
        return movementDistance.isFinite && movementDistance >= threshold
    }
}
