import CoreGraphics
import Foundation

/// Unique tag attached to every CGEvent posted by FreeJump (`"FJUM"`).
/// Lets FreeJump's own panels drop injected events and lets the physical
/// takeover monitor distinguish human input from agent actions.
public enum FreeJumpEventTag {
    public static let userData: Int64 = 0x464A554D
}

/// Tracks when FreeJump is actively posting synthetic CGEvents, plus a short
/// grace window for events still in flight, so the human-takeover monitor never
/// cancels the agent's own clicks or keystrokes.
public final class InjectedInputTracker: @unchecked Sendable {
    public static let shared = InjectedInputTracker()
    public static let graceSeconds: TimeInterval = 0.35

    private let lock = NSLock()
    private var activeCount = 0
    private var lastEndUptime: TimeInterval = -.infinity
    private let clock: () -> TimeInterval

    public init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    public func begin() {
        lock.lock()
        activeCount += 1
        lock.unlock()
    }

    public func end() {
        lock.lock()
        activeCount = max(0, activeCount - 1)
        lastEndUptime = clock()
        lock.unlock()
    }

    public var isPosting: Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeCount > 0 || (clock() - lastEndUptime) < Self.graceSeconds
    }

    public static func tag(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: FreeJumpEventTag.userData)
    }

    public static func isInjected(_ event: CGEvent?) -> Bool {
        event?.getIntegerValueField(.eventSourceUserData) == FreeJumpEventTag.userData
    }
}

/// Bidirectional coordinate mapping between a scaled screenshot (`shotWidth × shotHeight`)
/// and Quartz global logical screen points (`displayWidthPt × displayHeightPt` at `displayOrigin`).
/// Prevents click offsets on HiDPI / ultrawide displays (e.g. 2560×1050 scaled to 1280×525).
public struct ScreenMapping: Equatable, Sendable {
    public let shotWidth: Int
    public let shotHeight: Int
    public let displayOriginX: Double
    public let displayOriginY: Double
    public let displayWidthPt: Double
    public let displayHeightPt: Double

    public init(
        shotWidth: Int,
        shotHeight: Int,
        displayOriginX: Double = 0,
        displayOriginY: Double = 0,
        displayWidthPt: Double,
        displayHeightPt: Double
    ) {
        self.shotWidth = shotWidth
        self.shotHeight = shotHeight
        self.displayOriginX = displayOriginX
        self.displayOriginY = displayOriginY
        self.displayWidthPt = displayWidthPt
        self.displayHeightPt = displayHeightPt
    }

    /// Converts screenshot pixel coordinates to Quartz global logical points.
    public func toGlobal(shotX: Double, shotY: Double) -> (x: Double, y: Double) {
        guard shotWidth > 0, shotHeight > 0, displayWidthPt > 0, displayHeightPt > 0 else {
            return (shotX, shotY)
        }
        let cx = min(max(shotX, 0), Double(shotWidth - 1))
        let cy = min(max(shotY, 0), Double(shotHeight - 1))
        let gx = displayOriginX + (cx + 0.5) * displayWidthPt / Double(shotWidth)
        let gy = displayOriginY + (cy + 0.5) * displayHeightPt / Double(shotHeight)
        return ((gx * 10).rounded() / 10, (gy * 10).rounded() / 10)
    }

    /// Converts Quartz global logical points back to screenshot pixel coordinates.
    /// Returns `nil` when the point falls outside this mapped display.
    public func toShot(globalX: Double, globalY: Double) -> (x: Int, y: Int)? {
        guard shotWidth > 0, shotHeight > 0, displayWidthPt > 0, displayHeightPt > 0 else {
            return nil
        }
        let lx = globalX - displayOriginX
        let ly = globalY - displayOriginY
        guard lx >= 0, lx < displayWidthPt, ly >= 0, ly < displayHeightPt else {
            return nil
        }
        return (
            Int((lx * Double(shotWidth) / displayWidthPt).rounded(.down)),
            Int((ly * Double(shotHeight) / displayHeightPt).rounded(.down))
        )
    }

    /// Scales a scroll/drag pixel delta from screenshot space into logical points.
    public func scaleDelta(dx: Double, dy: Double) -> (dx: Double, dy: Double) {
        guard shotWidth > 0, shotHeight > 0, displayWidthPt > 0, displayHeightPt > 0 else {
            return (dx, dy)
        }
        return (dx * displayWidthPt / Double(shotWidth), dy * displayHeightPt / Double(shotHeight))
    }
}
