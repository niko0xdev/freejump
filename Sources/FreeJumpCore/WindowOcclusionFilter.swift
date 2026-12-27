import CoreGraphics
import Foundation

/// A single on-screen window in front-to-back z-order from WindowServer.
public struct WindowStackEntry: Equatable, Sendable {
    public let pid: pid_t
    public let windowID: CGWindowID
    public let frame: CGRect

    public init(pid: pid_t, windowID: CGWindowID, frame: CGRect) {
        self.pid = pid
        self.windowID = windowID
        self.frame = frame
    }
}

/// Filters Accessibility elements against the real front-to-back on-screen window stack
/// using a 20×20 grid sample (400 points), matching AutoCua's occlusion algorithm.
/// Drops elements with `< 1%` visible area and records integer visibility percentages for partial ones.
public enum WindowOcclusionFilter {
    public static let defaultSamples = 20
    public static let hiddenThreshold = 0.01
    public static let fullThreshold = 0.99

    /// Computes the uncovered fraction (`0.0...1.0`) of `rect` given rectangles painted above it.
    public static func visibleFraction(
        of rect: CGRect,
        occludedBy occluders: [CGRect],
        samples: Int = defaultSamples
    ) -> Double {
        guard rect.width > 0, rect.height > 0 else { return 0.0 }
        let relevant = occluders.filter { $0.intersects(rect) }
        guard !relevant.isEmpty else { return 1.0 }

        let grid = max(1, samples)
        let stepX = rect.width / CGFloat(grid)
        let stepY = rect.height / CGFloat(grid)
        var covered = 0
        let total = grid * grid

        for i in 0..<grid {
            let px = rect.minX + (CGFloat(i) + 0.5) * stepX
            for j in 0..<grid {
                let py = rect.minY + (CGFloat(j) + 0.5) * stepY
                let point = CGPoint(x: px, y: py)
                if relevant.contains(where: { $0.contains(point) }) {
                    covered += 1
                }
            }
        }
        return Double(total - covered) / Double(total)
    }

    /// Filters elements owned by `(owningPID, owningWindowFrame)` against `windowStack`.
    /// Returns visible elements paired with their integer visibility percent (`1...100`).
    /// Elements whose owning window is not found in the stack are left intact at `100%`.
    public static func filter(
        elements: [ActionableElement],
        owningWindowFrame: CGRect,
        owningPID: pid_t,
        windowStack: [WindowStackEntry],
        samples: Int = defaultSamples
    ) -> [(element: ActionableElement, visibilityPercent: Int)] {
        guard !elements.isEmpty else { return [] }
        guard !windowStack.isEmpty,
              let ownerIndex = owningIndex(pid: owningPID, windowFrame: owningWindowFrame, in: windowStack) else {
            return elements.map { ($0, 100) }
        }

        let ownerWindowID = windowStack[ownerIndex].windowID
        let occluders = windowStack[..<ownerIndex]
            .filter { ($0.windowID == 0 || $0.windowID != ownerWindowID) && $0.frame.intersects(owningWindowFrame) }
            .map(\.frame)

        guard !occluders.isEmpty else {
            return elements.map { ($0, 100) }
        }

        var output: [(element: ActionableElement, visibilityPercent: Int)] = []
        output.reserveCapacity(elements.count)
        for el in elements {
            let rect = CGRect(
                x: el.centerX - el.width / 2.0,
                y: el.centerY - el.height / 2.0,
                width: el.width,
                height: el.height
            )
            let frac = visibleFraction(of: rect, occludedBy: occluders, samples: samples)
            if frac < hiddenThreshold {
                continue
            }
            let pct = frac >= fullThreshold ? 100 : max(1, min(99, Int((frac * 100.0).rounded())))
            output.append((el, pct))
        }
        return output
    }

    /// Queries the live WindowServer stack (front-to-back), excluding FreeJump's own windows
    /// and non-layer-0 overlays (menu extras, cursor effects, HUDs).
    public static func liveWindowStack(excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> [WindowStackEntry] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        var entries: [WindowStackEntry] = []
        entries.reserveCapacity(list.count)
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            let pid = pid_t((info[kCGWindowOwnerPID as String] as? Int32) ?? 0)
            guard pid > 0, pid != excludingPID else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  rect.width >= 2, rect.height >= 2 else {
                continue
            }
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? UInt32) ?? 0)
            entries.append(WindowStackEntry(pid: pid, windowID: windowID, frame: rect))
        }
        return entries
    }

    private static func owningIndex(
        pid: pid_t,
        windowFrame: CGRect,
        in stack: [WindowStackEntry],
        tolerance: CGFloat = 20
    ) -> Int? {
        stack.firstIndex { entry in
            entry.pid == pid
                && abs(entry.frame.origin.x - windowFrame.origin.x) <= tolerance
                && abs(entry.frame.origin.y - windowFrame.origin.y) <= tolerance
                && abs(entry.frame.size.width - windowFrame.size.width) <= tolerance
                && abs(entry.frame.size.height - windowFrame.size.height) <= tolerance
        }
    }
}
