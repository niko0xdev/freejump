import AppKit
import CoreGraphics
import Foundation
import ObjectiveC.runtime

/// Preferences for the opt-in virtual Agent Display (Beta, Off by default).
public final class AgentScreenPreferences: @unchecked Sendable {
    public static let shared = AgentScreenPreferences()
    public static let enabledKey = "io.github.niko0xdev.freejump.agent-screen.enabled"
    public static let widthKey = "io.github.niko0xdev.freejump.agent-screen.width"
    public static let heightKey = "io.github.niko0xdev.freejump.agent-screen.height"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isEnabled: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return defaults.bool(forKey: Self.enabledKey)
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.enabledKey)
        }
    }

    public var width: Int {
        get {
            lock.lock(); defer { lock.unlock() }
            let val = defaults.integer(forKey: Self.widthKey)
            return val >= 800 ? min(val, 2560) : 1440
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(max(800, min(newValue, 2560)), forKey: Self.widthKey)
        }
    }

    public var height: Int {
        get {
            lock.lock(); defer { lock.unlock() }
            let val = defaults.integer(forKey: Self.heightKey)
            return val >= 600 ? min(val, 1600) : 900
        }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(max(600, min(newValue, 1600)), forKey: Self.heightKey)
        }
    }
}

public enum AgentScreenStatus: Equatable, Sendable {
    case stopped
    case running(displayID: CGDirectDisplayID, width: Int, height: Int)
    case unavailable(reason: String)
}

/// Pure geometry math keeping the user's real pointer off the virtual Agent Display.
public enum AgentScreenPointerFence {
    /// Returns a clamped point inside the nearest user display if `cursor` lies inside
    /// `virtualBounds` (and not inside any real user screen), or `nil` if the cursor is already free.
    public static func clampedPoint(
        cursor: CGPoint,
        virtualBounds: CGRect,
        userScreenBounds: [CGRect]
    ) -> CGPoint? {
        guard !userScreenBounds.isEmpty else { return nil }
        guard virtualBounds.contains(cursor) else { return nil }
        if userScreenBounds.contains(where: { $0.contains(cursor) }) {
            return nil
        }

        // Pick the closest point along any real user display (inset 2pt from edges).
        var bestPoint = CGPoint(x: userScreenBounds[0].midX, y: userScreenBounds[0].midY)
        var bestDistSq = CGFloat.greatestFiniteMagnitude
        for screen in userScreenBounds {
            let safe = screen.insetBy(dx: 2, dy: 2)
            let target = safe.width > 0 && safe.height > 0 ? safe : screen
            let cx = max(target.minX, min(cursor.x, target.maxX))
            let cy = max(target.minY, min(cursor.y, target.maxY))
            let dx = cursor.x - cx
            let dy = cursor.y - cy
            let dSq = dx * dx + dy * dy
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestPoint = CGPoint(x: cx, y: cy)
            }
        }
        return bestPoint
    }
}

/// Opt-in dedicated virtual display for the agent (Beta).
/// Uses runtime Objective-C class lookup (`NSClassFromString`) with ZERO private framework
/// link flags so builds and Developer ID notarization stay clean. Degrades gracefully to
/// `.unavailable(reason:)` if the host macOS version does not expose `CGVirtualDisplay`.
public actor AgentScreenManager {
    public static let shared = AgentScreenManager()

    private var virtualDisplayObject: AnyObject?
    private var activeDisplayID: CGDirectDisplayID = kCGNullDirectDisplay
    private var activeSize: (width: Int, height: Int) = (1440, 900)
    private var savedWindowOrigins: [pid_t: CGPoint] = [:]

    public init() {}

    public func status() -> AgentScreenStatus {
        guard virtualDisplayObject != nil, activeDisplayID != kCGNullDirectDisplay else {
            if !Self.runtimeAPIAvailable() {
                return .unavailable(reason: "CGVirtualDisplay is unavailable on this macOS version.")
            }
            return .stopped
        }
        return .running(displayID: activeDisplayID, width: activeSize.width, height: activeSize.height)
    }

    public static func runtimeAPIAvailable() -> Bool {
        NSClassFromString("CGVirtualDisplay") != nil
            && NSClassFromString("CGVirtualDisplayDescriptor") != nil
            && NSClassFromString("CGVirtualDisplaySettings") != nil
            && NSClassFromString("CGVirtualDisplayMode") != nil
    }

    public func start(width: Int = 1440, height: Int = 900) -> AgentScreenStatus {
        if virtualDisplayObject != nil, activeDisplayID != kCGNullDirectDisplay {
            return .running(displayID: activeDisplayID, width: activeSize.width, height: activeSize.height)
        }
        guard Self.runtimeAPIAvailable(),
              let descClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
              let displayClass = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
              let modeClass = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type else {
            return .unavailable(reason: "CGVirtualDisplay runtime classes not found; using scoped desktop mode.")
        }

        let safeW = max(800, min(width, 2560))
        let safeH = max(600, min(height, 1600))

        let descriptor = descClass.init()
        descriptor.setValue("FreeJump Agent Screen", forKey: "name")
        descriptor.setValue(NSNumber(value: safeW), forKey: "maxPixelsWide")
        descriptor.setValue(NSNumber(value: safeH), forKey: "maxPixelsHigh")
        descriptor.setValue(NSValue(size: NSSize(width: 320, height: 200)), forKey: "sizeInMillimeters")
        descriptor.setValue(NSNumber(value: UInt32(0xF00D)), forKey: "vendorID")
        descriptor.setValue(NSNumber(value: UInt32(0x0001)), forKey: "productID")
        descriptor.setValue(NSNumber(value: UInt32(0x0001)), forKey: "serialNum")
        descriptor.setValue(DispatchQueue.main, forKey: "queue")

        let initSel = NSSelectorFromString("initWithDescriptor:")
        guard let allocated = (displayClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              allocated.responds(to: initSel),
              let displayObj = allocated.perform(initSel, with: descriptor)?.takeRetainedValue() as? NSObject else {
            return .unavailable(reason: "Failed to initialize CGVirtualDisplay.")
        }

        let modeSel = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard let modeAlloc = (modeClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
              modeAlloc.responds(to: modeSel) else {
            return .unavailable(reason: "Failed to initialize CGVirtualDisplayMode.")
        }
        // Safe typed objc_msgSend call for (UInt32, UInt32, Double) -> id
        typealias ModeInitFn = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> Unmanaged<AnyObject>?
        let modeIMP = modeAlloc.method(for: modeSel)
        let modeInit = unsafeBitCast(modeIMP, to: ModeInitFn.self)
        guard let modeObj = modeInit(modeAlloc, modeSel, UInt32(safeW), UInt32(safeH), 60.0)?.takeRetainedValue() else {
            return .unavailable(reason: "CGVirtualDisplayMode returned nil.")
        }

        let settings = settingsClass.init()
        settings.setValue(NSNumber(value: UInt32(0)), forKey: "hiDPI")
        settings.setValue([modeObj], forKey: "modes")

        let applySel = NSSelectorFromString("applySettings:")
        guard displayObj.responds(to: applySel) else {
            return .unavailable(reason: "CGVirtualDisplay.applySettings: unavailable.")
        }
        _ = displayObj.perform(applySel, with: settings)

        let idValue = (displayObj.value(forKey: "displayID") as? NSNumber)?.uint32Value ?? kCGNullDirectDisplay
        guard idValue != kCGNullDirectDisplay else {
            return .unavailable(reason: "CGVirtualDisplay returned null displayID.")
        }

        virtualDisplayObject = displayObj
        activeDisplayID = idValue
        activeSize = (safeW, safeH)
        return .running(displayID: idValue, width: safeW, height: safeH)
    }

    public func stop() {
        savedWindowOrigins.removeAll()
        virtualDisplayObject = nil
        activeDisplayID = kCGNullDirectDisplay
    }

    public func virtualBounds() -> CGRect? {
        guard activeDisplayID != kCGNullDirectDisplay else { return nil }
        return CGDisplayBounds(activeDisplayID)
    }

    /// Launches an app hidden and moves its first AX window onto the virtual Agent Display.
    public func launchAppOnAgentScreen(appName: String) -> Bool {
        guard let bounds = virtualBounds(),
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appName)
                ?? NSWorkspace.shared.fullPath(forApplication: appName).map({ URL(fileURLWithPath: $0) }) else {
            return false
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.createsNewApplicationInstance = true
        let sem = DispatchSemaphore(value: 0)
        var launchedPID: pid_t = 0
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, _ in
            launchedPID = app?.processIdentifier ?? 0
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 3.0)
        guard launchedPID > 0 else { return false }
        return movePrimaryWindow(pid: launchedPID, to: CGPoint(x: bounds.minX + 40, y: bounds.minY + 40))
    }

    /// Moves an app's window from the Agent Display onto the user's main display for manual handoff.
    public func moveWindowToUserScreenForHandoff(pid: pid_t) -> Bool {
        guard let mainScreen = NSScreen.main else { return false }
        let root = AXUIElementCreateApplication(pid)
        guard let win = primaryWindow(for: root) else { return false }
        if let current = windowOrigin(win) {
            savedWindowOrigins[pid] = current
        }
        let target = CGPoint(x: mainScreen.frame.minX + 80, y: mainScreen.frame.minY + 80)
        return setWindowOrigin(win, point: target)
    }

    /// Returns a handed-off app window back to the virtual Agent Display after user clicks Done.
    public func returnWindowToAgentScreen(pid: pid_t) -> Bool {
        guard let bounds = virtualBounds() else { return false }
        let root = AXUIElementCreateApplication(pid)
        guard let win = primaryWindow(for: root) else { return false }
        let target = savedWindowOrigins.removeValue(forKey: pid) ?? CGPoint(x: bounds.minX + 40, y: bounds.minY + 40)
        return setWindowOrigin(win, point: target)
    }

    private func movePrimaryWindow(pid: pid_t, to origin: CGPoint) -> Bool {
        let root = AXUIElementCreateApplication(pid)
        guard let win = primaryWindow(for: root) else { return false }
        return setWindowOrigin(win, point: origin)
    }

    private func primaryWindow(for root: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else {
            return nil
        }
        return wins.first
    }

    private func windowOrigin(_ window: AXUIElement) -> CGPoint? {
        var posRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              let val = posRef else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(val as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    private func setWindowOrigin(_ window: AXUIElement, point: CGPoint) -> Bool {
        var pt = point
        guard let axVal = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axVal) == .success
    }
}
