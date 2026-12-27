import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ObjectiveC.runtime

/// Preferences for the virtual Agent Display (On by default; falls back safely if unavailable).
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
            if defaults.object(forKey: Self.enabledKey) == nil {
                return true
            }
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

/// Thread-safe immutable snapshot of the active isolated virtual Agent Desktop.
public struct AgentScreenSnapshot: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let bounds: CGRect
    public let width: Int
    public let height: Int

    public init(displayID: CGDirectDisplayID, bounds: CGRect, width: Int, height: Int) {
        self.displayID = displayID
        self.bounds = bounds
        self.width = width
        self.height = height
    }
}

/// Topmost non-blocked window currently living inside the virtual Agent Desktop.
public struct AgentDesktopWindowInfo: Equatable, Sendable {
    public let pid: pid_t
    public let appName: String
    public let bundleIdentifier: String?
    public let windowTitle: String
    public let bounds: CGRect

    public init(pid: pid_t, appName: String, bundleIdentifier: String?, windowTitle: String, bounds: CGRect) {
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.bounds = bounds
    }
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

/// Thread-safe runtime state shared with synchronous `LiveMacGUIDriver` paths and event taps.
private final class AgentScreenRuntimeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var liveSnapshot: AgentScreenSnapshot?
    private var testSnapshot: AgentScreenSnapshot?
    private var trackedPIDs: Set<pid_t> = []
    private var savedOrigins: [pid_t: CGPoint] = [:]

    func setLiveSnapshot(_ snapshot: AgentScreenSnapshot?) {
        lock.lock()
        liveSnapshot = snapshot
        if snapshot == nil {
            trackedPIDs.removeAll()
            savedOrigins.removeAll()
        }
        lock.unlock()
    }

    func setTestSnapshot(_ snapshot: AgentScreenSnapshot?) {
        lock.lock()
        testSnapshot = snapshot
        lock.unlock()
    }

    func activeSnapshot() -> AgentScreenSnapshot? {
        lock.lock()
        let test = testSnapshot
        let live = liveSnapshot
        lock.unlock()
        if let test { return test }
        guard let live, live.displayID != kCGNullDirectDisplay else { return nil }
        let fresh = CGDisplayBounds(live.displayID)
        let resolvedBounds = (fresh.width > 0 && fresh.height > 0) ? fresh : live.bounds
        return AgentScreenSnapshot(
            displayID: live.displayID,
            bounds: resolvedBounds,
            width: Int(resolvedBounds.width > 0 ? resolvedBounds.width : CGFloat(live.width)),
            height: Int(resolvedBounds.height > 0 ? resolvedBounds.height : CGFloat(live.height))
        )
    }

    func registerPID(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.lock()
        trackedPIDs.insert(pid)
        lock.unlock()
    }

    func allTrackedPIDs() -> Set<pid_t> {
        lock.lock(); defer { lock.unlock() }
        return trackedPIDs
    }

    func saveOrigin(_ point: CGPoint, for pid: pid_t) {
        lock.lock()
        savedOrigins[pid] = point
        lock.unlock()
    }

    func takeSavedOrigin(for pid: pid_t) -> CGPoint? {
        lock.lock(); defer { lock.unlock() }
        return savedOrigins.removeValue(forKey: pid)
    }

    func allSavedOriginPIDs() -> [pid_t] {
        lock.lock(); defer { lock.unlock() }
        return Array(savedOrigins.keys)
    }
}

/// Optional session event tap that keeps the human user's real pointer off the virtual Agent Display.
/// Ignores events tagged or posted by `InjectedInputTracker` so the agent can click on its own screen.
private final class AgentScreenPointerFenceTap: @unchecked Sendable {
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var running = false

    func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue)

        guard let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let refcon {
                        let instance = Unmanaged<AgentScreenPointerFenceTap>.fromOpaque(refcon).takeUnretainedValue()
                        instance.reenableTap()
                    }
                    return Unmanaged.passUnretained(event)
                }
                if InjectedInputTracker.isInjected(event) || InjectedInputTracker.shared.isPosting {
                    return Unmanaged.passUnretained(event)
                }
                guard let snap = AgentScreenManager.shared.activeSnapshot() else {
                    return Unmanaged.passUnretained(event)
                }
                let userBounds = AgentScreenManager.shared.userDisplayBounds(excluding: snap.displayID)
                if let clamped = AgentScreenPointerFence.clampedPoint(
                    cursor: event.location,
                    virtualBounds: snap.bounds,
                    userScreenBounds: userBounds
                ) {
                    event.location = clamped
                    CGWarpMouseCursorPosition(clamped)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            lock.lock()
            running = false
            lock.unlock()
            return
        }

        let ready = DispatchSemaphore(value: 0)
        let worker = Thread { [weak self] in
            let rl = CFRunLoopGetCurrent()
            guard let self else {
                ready.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: createdTap, enable: true)
            self.lock.lock()
            self.tap = createdTap
            self.runLoop = rl
            self.lock.unlock()
            ready.signal()
            CFRunLoopRun()
        }
        worker.name = "io.github.niko0xdev.freejump.pointer-fence"
        worker.qualityOfService = .userInteractive
        lock.lock()
        thread = worker
        lock.unlock()
        worker.start()
        _ = ready.wait(timeout: .now() + 1.0)
    }

    func stop() {
        lock.lock()
        let activeTap = tap
        let activeRL = runLoop
        tap = nil
        runLoop = nil
        thread = nil
        running = false
        lock.unlock()

        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: false)
            CFMachPortInvalidate(activeTap)
        }
        if let activeRL {
            CFRunLoopStop(activeRL)
        }
    }

    private func reenableTap() {
        lock.lock()
        let activeTap = tap
        lock.unlock()
        if let activeTap {
            CGEvent.tapEnable(tap: activeTap, enable: true)
        }
    }
}

/// Opt-in dedicated virtual display for the agent (Beta).
/// Uses runtime Objective-C class lookup (`NSClassFromString`) with ZERO private framework
/// link flags so builds and Developer ID notarization stay clean. Degrades gracefully to
/// `.unavailable(reason:)` if the host macOS version does not expose `CGVirtualDisplay`.
public actor AgentScreenManager {
    public static let shared = AgentScreenManager()

    private nonisolated let runtimeBox = AgentScreenRuntimeBox()
    private nonisolated let pointerFenceTap = AgentScreenPointerFenceTap()

    private var virtualDisplayObject: AnyObject?
    private var activeDisplayID: CGDirectDisplayID = kCGNullDirectDisplay
    private var activeSize: (width: Int, height: Int) = (1440, 900)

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

    public nonisolated func activeSnapshot() -> AgentScreenSnapshot? {
        runtimeBox.activeSnapshot()
    }

    /// Overrides the active snapshot strictly for deterministic unit tests. Always reset to `nil` in `defer`.
    public nonisolated func _setTestSnapshotForTesting(_ snapshot: AgentScreenSnapshot?) {
        runtimeBox.setTestSnapshot(snapshot)
    }

    public nonisolated func registerAgentPID(_ pid: pid_t) {
        runtimeBox.registerPID(pid)
    }

    public nonisolated func trackedAgentPIDs() -> Set<pid_t> {
        runtimeBox.allTrackedPIDs()
    }

    public nonisolated func findTrackedPID(matching query: String) -> pid_t? {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        let tracked = runtimeBox.allTrackedPIDs()
        guard !tracked.isEmpty else { return nil }
        return NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated
                && tracked.contains($0.processIdentifier)
                && (($0.localizedName ?? "").lowercased().contains(lower)
                    || ($0.bundleIdentifier ?? "").lowercased().contains(lower))
        })?.processIdentifier
    }

    public nonisolated func handedOffPIDs() -> [pid_t] {
        runtimeBox.allSavedOriginPIDs()
    }

    public nonisolated func isPointInAgentScreen(_ point: CGPoint) -> Bool {
        guard let snap = activeSnapshot() else { return false }
        return snap.bounds.contains(point)
    }

    public nonisolated func isRectOnAgentScreen(_ rect: CGRect) -> Bool {
        guard let snap = activeSnapshot(), rect.width > 0, rect.height > 0 else { return false }
        return snap.bounds.contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    public nonisolated func userDisplayBounds(excluding virtualID: CGDirectDisplayID) -> [CGRect] {
        var displayCount: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: kCGNullDirectDisplay, count: Int(displayCount))
        guard CGGetActiveDisplayList(displayCount, &ids, &displayCount) == .success else {
            return []
        }
        return ids.prefix(Int(displayCount)).compactMap { id in
            guard id != virtualID else { return nil }
            let b = CGDisplayBounds(id)
            return (b.width > 0 && b.height > 0) ? b : nil
        }
    }

    /// Returns the front-to-back topmost non-blocked layer-0 window located on the virtual Agent Display.
    public nonisolated func topmostWindowOnAgentScreen() -> AgentDesktopWindowInfo? {
        guard let snap = activeSnapshot() else { return nil }
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for entry in rawList {
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.intValue)
            guard pid > 0, pid != ownPID else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40 else { continue }
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            guard snap.bounds.contains(center) else { continue }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: ownerName) {
                continue
            }
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            return AgentDesktopWindowInfo(
                pid: pid,
                appName: ownerName,
                bundleIdentifier: bundleID,
                windowTitle: title,
                bounds: bounds
            )
        }
        return nil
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

        let initSel = NSSelectorFromString("initWithDescriptor:")
        let baseSerial = UInt32(truncatingIfNeeded: ProcessInfo.processInfo.processIdentifier)
        var resolvedDisplay: NSObject?
        for attempt: UInt32 in 0..<8 {
            let serial = max(1, baseSerial &+ attempt)
            let descriptor = descClass.init()
            descriptor.setValue("FreeJump Agent Screen", forKey: "name")
            descriptor.setValue(NSNumber(value: safeW), forKey: "maxPixelsWide")
            descriptor.setValue(NSNumber(value: safeH), forKey: "maxPixelsHigh")
            descriptor.setValue(NSValue(size: NSSize(width: 320, height: 200)), forKey: "sizeInMillimeters")
            descriptor.setValue(NSNumber(value: UInt32(0xF00D)), forKey: "vendorID")
            descriptor.setValue(NSNumber(value: UInt32(0x0001)), forKey: "productID")
            descriptor.setValue(NSNumber(value: serial), forKey: "serialNum")
            descriptor.setValue(DispatchQueue.main, forKey: "queue")

            if let allocated = (displayClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
               allocated.responds(to: initSel),
               let disp = allocated.perform(initSel, with: descriptor)?.takeRetainedValue() as? NSObject {
                resolvedDisplay = disp
                break
            }
        }
        guard let displayObj = resolvedDisplay else {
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

        let rawBounds = CGDisplayBounds(idValue)
        let bounds = (rawBounds.width > 0 && rawBounds.height > 0)
            ? rawBounds
            : CGRect(x: -CGFloat(safeW), y: 0, width: CGFloat(safeW), height: CGFloat(safeH))
        runtimeBox.setLiveSnapshot(AgentScreenSnapshot(
            displayID: idValue,
            bounds: bounds,
            width: safeW,
            height: safeH
        ))
        // Best-effort pointer fence tap; gracefully degrades if session event tap is unavailable.
        pointerFenceTap.start()
        return .running(displayID: idValue, width: safeW, height: safeH)
    }

    public func stop() {
        pointerFenceTap.stop()
        runtimeBox.setLiveSnapshot(nil)
        virtualDisplayObject = nil
        activeDisplayID = kCGNullDirectDisplay
    }

    public nonisolated func virtualBounds() -> CGRect? {
        activeSnapshot()?.bounds
    }

    /// Captures the current AX window hashes of `pid` so newly spawned windows can be isolated cleanly.
    public nonisolated func windowHashes(pid: pid_t) -> Set<UInt> {
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        guard let wins = Self.axWindows(for: root) else { return [] }
        return Set(wins.map { CFHash($0) })
    }

    /// Pure geometry helper that tiles workspace apps side-by-side (slots 0 & 1)
    /// and cascades subsequent windows cleanly inside the virtual Agent Display.
    public static func workspaceTileFrame(slotIndex: Int, bounds: CGRect) -> CGRect {
        let safeW = max(640, bounds.width)
        let safeH = max(480, bounds.height)
        if slotIndex <= 0 {
            let leftW = max(300, floor((safeW - 44) / 2))
            return CGRect(
                x: bounds.minX + 16,
                y: bounds.minY + 28,
                width: leftW,
                height: max(300, safeH - 44)
            )
        }
        if slotIndex == 1 {
            let leftW = max(300, floor((safeW - 44) / 2))
            let rightW = max(300, safeW - 44 - leftW)
            return CGRect(
                x: bounds.minX + 28 + leftW,
                y: bounds.minY + 28,
                width: rightW,
                height: max(300, safeH - 44)
            )
        }
        let offset = CGFloat((slotIndex - 2) % 4)
        let w = min(safeW - 96, 1080)
        let h = min(safeH - 88, 780)
        let x = min(bounds.minX + 40 + offset * 32, bounds.maxX - w - 16)
        let y = min(bounds.minY + 40 + offset * 28, bounds.maxY - h - 16)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Counts visible standard layer-0 windows currently centered inside the Agent Display,
    /// ignoring FreeJump itself, `excludingPID`, blocked apps, and Finder desktop canvases.
    public nonisolated func occupiedAgentWindowCount(excludingPID: pid_t) -> Int {
        guard let snap = activeSnapshot() else { return 0 }
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return 0
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var seenPIDs = Set<pid_t>()
        for entry in rawList {
            let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNum.intValue)
            guard pid > 0, pid != ownPID, pid != excludingPID, !seenPIDs.contains(pid) else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let winBounds = CGRect(dictionaryRepresentation: boundsDict),
                  winBounds.width > 100, winBounds.height > 100 else { continue }
            let center = CGPoint(x: winBounds.midX, y: winBounds.midY)
            guard snap.bounds.contains(center) else { continue }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: ownerName) {
                continue
            }
            if bundleID == "com.apple.finder" && winBounds.width >= snap.bounds.width * 0.98 && winBounds.height >= snap.bounds.height * 0.98 {
                continue
            }
            seenPIDs.insert(pid)
        }
        return seenPIDs.count
    }

    /// Moves the first AX window of `pid` (optionally excluding pre-existing user windows) onto the Agent Display,
    /// tiling side-by-side cleanly for workspace visibility.
    public nonisolated func placeWindowOnAgentScreen(pid: pid_t, excludingWindowHashes: Set<UInt> = []) -> Bool {
        guard let bounds = virtualBounds() else { return false }
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        guard let wins = Self.axWindows(for: root), !wins.isEmpty else { return false }
        guard let win = wins.first(where: { !excludingWindowHashes.contains(CFHash($0)) }) else {
            return false
        }
        var minRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
           (minRef as? Bool) == true {
            _ = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        let slot = occupiedAgentWindowCount(excludingPID: pid)
        let tile = Self.workspaceTileFrame(slotIndex: slot, bounds: bounds)
        _ = Self.setWindowSize(win, size: tile.size)
        let moved = Self.setWindowOrigin(win, point: tile.origin)
        if moved {
            runtimeBox.registerPID(pid)
        }
        return moved
    }

    /// Returns true if `pid` already owns at least one standard AX window whose center lies on the Agent Display.
    /// Ignores Finder/desktop background canvases so `open_app("Finder")` never raises the user's main-display Finder.
    public nonisolated func raiseExistingWindowOnAgentScreen(pid: pid_t) -> Bool {
        guard let bounds = virtualBounds() else { return false }
        let isFinder = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        guard let wins = Self.axWindows(for: root) else { return false }
        for win in wins {
            var subroleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef) == .success,
               let subrole = subroleRef as? String,
               subrole != "AXStandardWindow" {
                continue
            }
            guard let origin = Self.windowOrigin(win) else { continue }
            let size = Self.windowSize(win) ?? CGSize(width: 100, height: 100)
            if isFinder && size.width >= bounds.width * 0.98 && size.height >= bounds.height * 0.98 {
                continue
            }
            let center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
            if bounds.contains(center) {
                var minRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
                   (minRef as? Bool) == true {
                    _ = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                runtimeBox.registerPID(pid)
                return true
            }
        }
        return false
    }

    /// Launches an app without stealing focus and moves its first AX window onto the virtual Agent Display.
    public func launchAppOnAgentScreen(appName: String) -> Bool {
        guard let _ = virtualBounds(),
              let appURL = Self.resolveAppURL(named: appName) else {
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
        for _ in 0..<20 {
            if placeWindowOnAgentScreen(pid: launchedPID) {
                return true
            }
            usleep(100_000)
        }
        return false
    }

    /// Moves an app's window from the Agent Display onto the user's main display (Quartz top-left coords) for manual handoff.
    public func moveWindowToUserScreenForHandoff(pid: pid_t) -> Bool {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        guard mainBounds.width > 0, mainBounds.height > 0 else { return false }
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        guard let win = Self.primaryWindow(for: root) else { return false }
        if let current = Self.windowOrigin(win) {
            runtimeBox.saveOrigin(current, for: pid)
        }
        let target = CGPoint(x: mainBounds.minX + 80, y: mainBounds.minY + 80)
        return Self.setWindowOrigin(win, point: target)
    }

    /// Returns a handed-off app window back to the virtual Agent Display after user clicks Done.
    public func returnWindowToAgentScreen(pid: pid_t) -> Bool {
        guard let bounds = virtualBounds() else { return false }
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        guard let win = Self.primaryWindow(for: root) else { return false }
        let target = runtimeBox.takeSavedOrigin(for: pid) ?? CGPoint(x: bounds.minX + 24, y: bounds.minY + 28)
        let ok = Self.setWindowOrigin(win, point: target)
        if ok {
            runtimeBox.registerPID(pid)
        }
        return ok
    }

    private static func resolveAppURL(named appName: String) -> URL? {
        if let byBundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appName) {
            return byBundle
        }
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidates = [
            "/Applications/\(trimmed).app",
            "/System/Applications/\(trimmed).app",
            "/System/Applications/Utilities/\(trimmed).app",
            NSHomeDirectory() + "/Applications/\(trimmed).app"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private static func axWindows(for root: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else {
            return nil
        }
        return wins
    }

    private static func primaryWindow(for root: AXUIElement) -> AXUIElement? {
        axWindows(for: root)?.first
    }

    private static func windowOrigin(_ window: AXUIElement) -> CGPoint? {
        var posRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              let val = posRef,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        return AXValueGetValue(val as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    private static func windowSize(_ window: AXUIElement) -> CGSize? {
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let val = sizeRef,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        return AXValueGetValue(val as! AXValue, .cgSize, &sz) ? sz : nil
    }

    private static func setWindowOrigin(_ window: AXUIElement, point: CGPoint) -> Bool {
        var pt = point
        guard let axVal = AXValueCreate(.cgPoint, &pt) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, axVal) == .success
    }

    private static func setWindowSize(_ window: AXUIElement, size: CGSize) -> Bool {
        var sz = size
        guard let axVal = AXValueCreate(.cgSize, &sz) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axVal) == .success
    }
}
