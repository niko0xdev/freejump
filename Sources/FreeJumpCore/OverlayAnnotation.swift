import Foundation

/// Visual overlay instructions rendered click-through and invisible to ScreenCaptureKit
/// (`sharingType = .none`) by `TargetOverlayController` in `FreeJumpApp`.
/// Coordinates are Quartz global logical screen points.
public enum OverlayAnnotationCommand: Equatable, Sendable {
    case actionPulse(x: Double?, y: Double?, label: String)
    case box(x: Double, y: Double, width: Double, height: Double, label: String?)
    case arrow(x1: Double, y1: Double, x2: Double, y2: Double, label: String?)
    case step(number: Int, x: Double, y: Double, label: String?)
    case label(x: Double, y: Double, text: String)
    case clear
}
