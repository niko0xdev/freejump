import CoreGraphics
import Foundation

/// Places the drag-to-grant helper right against the System Settings window,
/// the way Skydive docks its helper, instead of leaving it at a screen edge.
///
/// All rectangles here use Cocoa screen coordinates (origin bottom-left).
public enum PermissionHelperPlacement {
    /// Width of the System Settings sidebar. The helper is centred under the
    /// content pane to its right, where the app list that accepts drops lives.
    public static let settingsSidebarWidth: CGFloat = 215

    /// Returns the helper frame docked to the bottom edge of `settingsWindow`.
    ///
    /// The helper sits `gap` points below the window. When there is no room
    /// below it on screen, it overlaps the bottom of the window instead, so it
    /// always stays next to the list the user drags into.
    public static func frame(
        panelSize: CGSize,
        settingsWindow: CGRect,
        visibleFrame: CGRect,
        gap: CGFloat = 8
    ) -> CGRect {
        let sidebar = settingsWindow.width > settingsSidebarWidth * 2 ? settingsSidebarWidth : 0
        let paneMidX = settingsWindow.minX + sidebar + (settingsWindow.width - sidebar) / 2
        var x = (paneMidX - panelSize.width / 2).rounded()

        var y = settingsWindow.minY - gap - panelSize.height
        if y < visibleFrame.minY {
            y = settingsWindow.minY + gap * 2
        }

        x = min(max(x, visibleFrame.minX + gap), visibleFrame.maxX - panelSize.width - gap)
        y = min(max(y, visibleFrame.minY + gap), visibleFrame.maxY - panelSize.height - gap)
        return CGRect(x: x, y: y.rounded(), width: panelSize.width, height: panelSize.height)
    }

    /// Converts a Core Graphics window bound (origin top-left of the primary
    /// display) into Cocoa screen coordinates.
    public static func cocoaRect(fromWindowBounds bounds: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: bounds.minX,
            y: primaryScreenHeight - bounds.maxY,
            width: bounds.width,
            height: bounds.height
        )
    }
}

/// Finds the on-screen System Settings window. Reads only window bounds and
/// owner names, which macOS exposes without Screen Recording permission.
public enum SystemSettingsWindowLocator {
    public static let ownerNames: Set<String> = ["System Settings", "System Preferences"]

    /// Picks the largest normal-level System Settings window from a
    /// `CGWindowListCopyWindowInfo` result. Returned bounds are in Core
    /// Graphics coordinates.
    public static func settingsWindowBounds(in windowList: [[String: Any]]) -> CGRect? {
        var best: CGRect?
        for info in windowList {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  ownerNames.contains(owner),
                  (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 200, bounds.height >= 200
            else { continue }
            if best == nil || bounds.width * bounds.height > best!.width * best!.height {
                best = bounds
            }
        }
        return best
    }

    /// The current System Settings window bounds, in Core Graphics coordinates.
    public static func current() -> CGRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return settingsWindowBounds(in: list)
    }
}
