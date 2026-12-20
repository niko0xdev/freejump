import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct ScreenCaptureResult: Equatable, Sendable {
    public let jpegBase64: String
    public let width: Int
    public let height: Int
    public let screenWidth: Double
    public let screenHeight: Double
    public let frontmostApp: String
    public let frontmostTitle: String
    public let imagePath: String
    public let mapping: ScreenMapping

    public init(
        jpegBase64: String,
        width: Int,
        height: Int,
        screenWidth: Double,
        screenHeight: Double,
        frontmostApp: String,
        frontmostTitle: String,
        imagePath: String,
        mapping: ScreenMapping? = nil
    ) {
        self.jpegBase64 = jpegBase64
        self.width = width
        self.height = height
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.frontmostApp = frontmostApp
        self.frontmostTitle = frontmostTitle
        self.imagePath = imagePath
        self.mapping = mapping ?? ScreenMapping(
            shotWidth: width,
            shotHeight: height,
            displayOriginX: 0,
            displayOriginY: 0,
            displayWidthPt: screenWidth,
            displayHeightPt: screenHeight
        )
    }
}

public enum MacGUIError: String, Error, Equatable, Sendable {
    case screenRecordingDenied = "screen_recording_denied"
    case blockedApp = "blocked_app"
    case captureFailed = "capture_failed"
    case invalidKeyCombo = "invalid_key_combo"
}

public protocol MacGUIDriver: AnyObject, Sendable {
    var isAccessibilityTrusted: Bool { get }
    var isScreenCaptureGranted: Bool { get }
    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String)
    func openApp(name: String) -> VerifiedActionOutcome
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError>
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome
    func pressKey(combo: String) -> VerifiedActionOutcome
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome
    func frontmostWindowText(maxChars: Int) -> String
    func frontmostElementTable(limit: Int) -> ActionableElementSnapshot
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome
    func cropInspectRegion(imagePath: String, x: Int, y: Int, w: Int, h: Int) -> String?
}

public extension MacGUIDriver {
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome {
        .refused(reason: "Drag not supported by driver.")
    }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome {
        .refused(reason: "Move mouse not supported by driver.")
    }
    func frontmostWindowText(maxChars: Int = 2400) -> String { "" }
    func frontmostElementTable(limit: Int = 60) -> ActionableElementSnapshot {
        ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
    }
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        .refused(reason: "Element actions not supported by driver.")
    }
    func cropInspectRegion(imagePath: String, x: Int, y: Int, w: Int, h: Int) -> String? { nil }
}

/// Native macOS GUI driver using NSWorkspace, ScreenCaptureKit, and CGEvent.
/// Never prompts for permissions, refuses blocked password managers,
/// refuses clicking FreeJump's own floating windows, and refuses typing into secure fields.
public final class LiveMacGUIDriver: MacGUIDriver, @unchecked Sendable {
    private static let appAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "code": "Visual Studio Code",
        "vscode": "Visual Studio Code",
        "vs code": "Visual Studio Code",
        "brave": "Brave Browser",
        "safari": "Safari",
        "finder": "Finder",
        "notes": "Notes",
        "terminal": "Terminal",
        "mail": "Mail",
        "messages": "Messages",
        "slack": "Slack",
        "arc": "Arc",
        "firefox": "Firefox"
    ]

    private static let appSearchDirectories: [String] = [
        "/Applications",
        "/Applications/Utilities",
        "/System/Applications",
        "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications"
    ]

    private static let virtualKeyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "backspace": 51, "delete": 51, "escape": 53, "esc": 53,
        "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101,
        "f11": 103, "f13": 105, "f16": 106, "f14": 107, "f10": 109, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "del": 117,
        "f4": 118, "end": 119, "f2": 120, "pagedown": 121, "f1": 122,
        "left": 123, "right": 124, "down": 125, "up": 126
    ]

    private let elementLock = NSLock()
    private var cachedElements: [Int: (element: AXUIElement, snapshot: ActionableElement, appName: String, bundleID: String?)] = [:]

    public init() {}

    public var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public var isScreenCaptureGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return ("", nil, "")
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        let bundleID = app.bundleIdentifier
        var title = ""
        if isAccessibilityTrusted && !WindowScopeManager.isBlockedApp(bundleIdentifier: bundleID, appName: appName) {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            _ = AXUIElementSetMessagingTimeout(root, 0.1)
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
               let focused = focusedRef,
               CFGetTypeID(focused) == AXUIElementGetTypeID() {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let str = titleRef as? String {
                    title = str
                }
            }
        }
        return (appName, bundleID, title)
    }

    public static func resolveAppURL(named rawName: String) -> URL? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        let canonical = appAliases[lowered] ?? trimmed
        let stripped = canonical.lowercased().hasSuffix(".app")
            ? String(canonical.dropLast(4))
            : canonical
        let targetFile = "\(stripped).app".lowercased()

        // First check already-running applications.
        for app in NSWorkspace.shared.runningApplications {
            let name = app.localizedName ?? ""
            if name.lowercased() == stripped.lowercased() || name.lowercased() == lowered,
               let url = app.bundleURL {
                return url
            }
        }

        let fm = FileManager.default
        for dir in appSearchDirectories {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            if let match = entries.first(where: { $0.lowercased() == targetFile }) {
                return URL(fileURLWithPath: dir).appendingPathComponent(match)
            }
        }
        for dir in appSearchDirectories {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            if let match = entries.first(where: {
                $0.lowercased().hasSuffix(".app") &&
                $0.lowercased().contains(stripped.lowercased())
            }) {
                return URL(fileURLWithPath: dir).appendingPathComponent(match)
            }
        }
        return nil
    }

    public func openApp(name: String) -> VerifiedActionOutcome {
        let canonical = Self.appAliases[name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? name.trimmingCharacters(in: .whitespacesAndNewlines)
        if WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: canonical) {
            return .refused(reason: "Refused to open blocked password manager app: \(canonical).")
        }

        guard let appURL = Self.resolveAppURL(named: canonical) else {
            return .refused(reason: "Application '\(name)' was not found on this Mac.")
        }
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        let resolvedName = appURL.deletingPathExtension().lastPathComponent
        if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleID, appName: resolvedName) {
            return .refused(reason: "Refused to open blocked password manager app: \(resolvedName).")
        }

        // If already running, activate it immediately.
        if let bundleID,
           let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated }) {
            let activated = running.activate(options: [.activateAllWindows])
            if activated {
                return .verified(detail: "Activated \(resolvedName) visibly on screen.")
            }
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let sem = DispatchSemaphore(value: 0)
        var launchError: Error?
        var launchedName = resolvedName
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, error in
            launchError = error
            if let name = app?.localizedName, !name.isEmpty {
                launchedName = name
            }
            sem.signal()
        }
        let waited = sem.wait(timeout: .now() + 5.0)
        if waited == .timedOut {
            return .uncertain(reason: "Timed out waiting for \(resolvedName) to launch.")
        }
        if let launchError {
            return .refused(reason: "Failed to open \(resolvedName): \(launchError.localizedDescription)")
        }
        return .verified(detail: "Opened \(launchedName) visibly on screen.")
    }

    public func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            return .refused(reason: "Unsupported URL scheme.")
        }

        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let canonical = Self.appAliases[appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: canonical) {
                return .refused(reason: "Refused to open URL in blocked app: \(canonical).")
            }
            guard let appURL = Self.resolveAppURL(named: canonical) else {
                return .refused(reason: "Application '\(appName)' was not found on this Mac.")
            }
            let bundleID = Bundle(url: appURL)?.bundleIdentifier
            let resolvedName = appURL.deletingPathExtension().lastPathComponent
            if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleID, appName: resolvedName) {
                return .refused(reason: "Refused to open URL in blocked app: \(resolvedName).")
            }

            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let sem = DispatchSemaphore(value: 0)
            var openError: Error?
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config) { _, error in
                openError = error
                sem.signal()
            }
            let waited = sem.wait(timeout: .now() + 5.0)
            if waited == .timedOut {
                return .uncertain(reason: "Timed out opening URL in \(resolvedName).")
            }
            if let openError {
                return .refused(reason: "Failed to open URL in \(resolvedName): \(openError.localizedDescription)")
            }
            return .verified(detail: "Opened \(url.absoluteString) in \(resolvedName).")
        }

        let ok = NSWorkspace.shared.open(url)
        return ok
            ? .verified(detail: "Opened \(url.absoluteString) in default application.")
            : .refused(reason: "macOS refused to open URL \(url.absoluteString).")
    }

    public func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        guard isScreenCaptureGranted else {
            return .failure(.screenRecordingDenied)
        }
        let front = frontmostAppInfo()
        if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .failure(.blockedApp)
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excludedApps = content.applications.filter { app in
                app.processID == ownPID || WindowScopeManager.isBlockedApp(bundleIdentifier: app.bundleIdentifier, appName: app.applicationName)
            }
            let excludedWindows = content.windows.filter { win in
                guard let app = win.owningApplication else { return false }
                return app.processID == ownPID || WindowScopeManager.isBlockedApp(bundleIdentifier: app.bundleIdentifier, appName: app.applicationName)
            }

            let filter: SCContentFilter
            let logicalWidth: Double
            let logicalHeight: Double

            if let windowPID,
               let targetWindow = content.windows.first(where: {
                   $0.owningApplication?.processID == windowPID &&
                   $0.isOnScreen &&
                   $0.windowLayer == 0 &&
                   $0.frame.width > 50 &&
                   $0.frame.height > 50
               }) {
                filter = SCContentFilter(desktopIndependentWindow: targetWindow)
                logicalWidth = Double(targetWindow.frame.width)
                logicalHeight = Double(targetWindow.frame.height)
            } else {
                guard let display = content.displays.first else {
                    return .failure(.captureFailed)
                }
                filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
                // If excludingApplications left an empty exclusion for blocked windows, rely on SCContentFilter's exclusion list.
                _ = excludedWindows
                logicalWidth = Double(display.width)
                logicalHeight = Double(display.height)
            }

            let clampedMax = max(320, min(maxWidth, 1920))
            let scale = min(1.0, Double(clampedMax) / max(1.0, logicalWidth))
            let outWidth = max(1, Int((logicalWidth * scale).rounded()))
            let outHeight = max(1, Int((logicalHeight * scale).rounded()))

            let config = SCStreamConfiguration()
            config.width = outWidth
            config.height = outHeight
            config.showsCursor = false
            config.captureResolution = .best

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
                return .failure(.captureFailed)
            }

            let imagePath = "/tmp/fj-cap-\(UUID().uuidString.prefix(12).lowercased()).jpg"
            let url = URL(fileURLWithPath: imagePath)
            try jpegData.write(to: url, options: .atomic)
            _ = chmod(imagePath, 0o600)

            let screenSize = NSScreen.main?.frame.size ?? CGSize(width: logicalWidth, height: logicalHeight)
            let displayWidth = Double(windowPID == nil ? screenSize.width : logicalWidth)
            let displayHeight = Double(windowPID == nil ? screenSize.height : logicalHeight)
            let mapping = ScreenMapping(
                shotWidth: outWidth,
                shotHeight: outHeight,
                displayOriginX: 0,
                displayOriginY: 0,
                displayWidthPt: displayWidth,
                displayHeightPt: displayHeight
            )
            return .success(ScreenCaptureResult(
                jpegBase64: jpegData.base64EncodedString(),
                width: outWidth,
                height: outHeight,
                screenWidth: displayWidth,
                screenHeight: displayHeight,
                frontmostApp: front.appName,
                frontmostTitle: front.windowTitle,
                imagePath: imagePath,
                mapping: mapping
            ))
        } catch {
            return .failure(.captureFailed)
        }
    }

    public func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let point = CGPoint(x: x, y: y)
        if let blocker = windowOwnerBlocking(at: point) {
            return .refused(reason: blocker)
        }

        let isRight = button == "right"
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let mouseButton: CGMouseButton = isRight ? .right : .left
        let clickCount = max(1, min(clicks, 2))

        guard let source = CGEventSource(stateID: .hidSystemState),
              let moveEvent = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: mouseButton) else {
            return .refused(reason: "Could not create macOS pointer event.")
        }
        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        InjectedInputTracker.tag(moveEvent)
        moveEvent.post(tap: .cghidEventTap)
        usleep(12_000)

        for state in 1...clickCount {
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: mouseButton),
                  let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: mouseButton) else {
                return .uncertain(reason: "Failed to post mouse click event \(state).")
            }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            InjectedInputTracker.tag(down)
            InjectedInputTracker.tag(up)
            down.post(tap: .cghidEventTap)
            usleep(18_000)
            up.post(tap: .cghidEventTap)
            if state < clickCount {
                usleep(45_000)
            }
        }
        return .verified(detail: "Clicked \(button) (\(clickCount)x) at (\(Int(x)), \(Int(y))).")
    }

    public func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let front = frontmostAppInfo()
        if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .refused(reason: "Refused to type into blocked password manager app: \(front.appName).")
        }
        if isFocusedElementSecure() {
            return .refused(reason: "Refused to type into a secure password field.")
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            return .refused(reason: "Could not create macOS keyboard event source.")
        }

        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        let utf16 = Array(text.utf16)
        let chunkSize = 16
        var offset = 0
        while offset < utf16.count {
            let end = min(offset + chunkSize, utf16.count)
            var slice = Array(utf16[offset..<end])
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return .uncertain(reason: "Failed while posting Unicode typing event.")
            }
            slice.withUnsafeMutableBufferPointer { buf in
                down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
            }
            InjectedInputTracker.tag(down)
            InjectedInputTracker.tag(up)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            offset = end
            if offset < utf16.count {
                usleep(2_000)
            }
        }

        if submit {
            usleep(15_000)
            guard let enterDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
                  let enterUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) else {
                return .uncertain(reason: "Typed text, but failed to press Return.")
            }
            InjectedInputTracker.tag(enterDown)
            InjectedInputTracker.tag(enterUp)
            enterDown.post(tap: .cghidEventTap)
            enterUp.post(tap: .cghidEventTap)
        }
        return .verified(detail: "Typed \(text.count) characters\(submit ? " and pressed Return" : "").")
    }

    public func pressKey(combo: String) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let front = frontmostAppInfo()
        if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .refused(reason: "Refused to send key combo to blocked app: \(front.appName).")
        }
        guard let normalized = try? MacToolContractValidator.validateKeyCombo(combo) else {
            return .refused(reason: "Invalid key combo: \(combo).")
        }
        let parts = normalized.split(separator: "+").map(String.init)
        guard let keyName = parts.last, let keyCode = Self.virtualKeyCodes[keyName] else {
            return .refused(reason: "Unsupported key in combo: \(combo).")
        }

        var flags = CGEventFlags()
        for mod in parts.dropLast() {
            switch mod {
            case "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt": flags.insert(.maskAlternate)
            case "ctrl": flags.insert(.maskControl)
            default: break
            }
        }

        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .refused(reason: "Could not create keyboard events.")
        }
        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        down.flags = flags
        up.flags = flags
        InjectedInputTracker.tag(down)
        InjectedInputTracker.tag(up)
        down.post(tap: .cghidEventTap)
        usleep(12_000)
        up.post(tap: .cghidEventTap)
        return .verified(detail: "Pressed \(normalized).")
    }

    public func frontmostWindowText(maxChars: Int = 2400) -> String {
        guard isAccessibilityTrusted, maxChars > 0 else { return "" }
        guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        if WindowScopeManager.isBlockedApp(bundleIdentifier: app.bundleIdentifier, appName: appName) {
            return ""
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if app.processIdentifier == ownPID { return "" }

        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        // Enables Chrome / Electron web AX trees on demand.
        _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var targetWindow: AXUIElement?
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focused = focusedRef,
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            targetWindow = (focused as! AXUIElement)
        } else {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement],
               let first = wins.first {
                targetWindow = first
            }
        }
        guard let window = targetWindow else { return "" }

        // BFS up to 200 nodes to locate AXWebArea in browsers.
        var bfsQueue: [AXUIElement] = [window]
        var webArea: AXUIElement?
        var bfsSeen = 0
        while !bfsQueue.isEmpty && bfsSeen < 200 {
            let el = bfsQueue.removeFirst()
            bfsSeen += 1
            var roleRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
            if (roleRef as? String) == "AXWebArea" {
                webArea = el
                break
            }
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &chRef) == .success,
               let children = chRef as? [AXUIElement] {
                bfsQueue.append(contentsOf: children)
            }
        }

        let startNode = webArea ?? window
        let ignoredNoise: Set<String> = [
            "skip to main content",
            "accessibility help",
            "search results",
            "footer links"
        ]
        var stack: [AXUIElement] = [startNode]
        var seenNodes = 0
        var seenTexts: Set<String> = []
        var collected: [String] = []
        var totalChars = 0
        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXChildrenAttribute] as CFArray

        while !stack.isEmpty && seenNodes < 450 && totalChars < maxChars {
            let el = stack.removeLast()
            seenNodes += 1
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valuesRef) == .success,
                  let arr = valuesRef as? [AnyObject], arr.count == 5 else {
                continue
            }
            let role = (arr[0] as? String) ?? ""
            let subrole = (arr[1] as? String) ?? ""
            // Never read password / secure fields.
            if subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole {
                continue
            }
            if role == "AXStaticText" || role == "AXHeading" || role == "AXTextField" {
                let raw = (arr[2] as? String) ?? (arr[3] as? String) ?? ""
                let cleaned = raw
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !cleaned.isEmpty,
                   cleaned.count <= 200,
                   !ignoredNoise.contains(cleaned.lowercased()),
                   seenTexts.insert(cleaned).inserted {
                    let addition = collected.isEmpty ? cleaned.count : (3 + cleaned.count)
                    if totalChars + addition > maxChars {
                        let remaining = maxChars - totalChars - (collected.isEmpty ? 0 : 3)
                        if remaining > 12 {
                            collected.append(String(cleaned.prefix(remaining)))
                        }
                        break
                    }
                    collected.append(cleaned)
                    totalChars += addition
                }
            }
            if let children = arr[4] as? [AXUIElement] {
                for child in children.reversed() {
                    stack.append(child)
                }
            }
        }
        return collected.joined(separator: " | ")
    }

    public func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let point = CGPoint(x: x, y: y)
        if let blocker = windowOwnerBlocking(at: point, allowOwnWindow: true) {
            return .refused(reason: blocker)
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
              let scrollEv = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(-dy),
                wheel2: Int32(-dx),
                wheel3: 0
              ) else {
            return .refused(reason: "Could not create scroll event.")
        }
        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        InjectedInputTracker.tag(move)
        InjectedInputTracker.tag(scrollEv)
        move.post(tap: .cghidEventTap)
        scrollEv.post(tap: .cghidEventTap)
        return .verified(detail: "Scrolled (\(dx), \(dy)) at (\(Int(x)), \(Int(y))).")
    }

    public func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let start = CGPoint(x: x1, y: y1)
        let end = CGPoint(x: x2, y: y2)
        if let blocker = windowOwnerBlocking(at: start) ?? windowOwnerBlocking(at: end) {
            return .refused(reason: blocker)
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) else {
            return .refused(reason: "Could not create drag pointer events.")
        }

        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        InjectedInputTracker.tag(move)
        InjectedInputTracker.tag(down)
        move.post(tap: .cghidEventTap)
        usleep(12_000)
        down.post(tap: .cghidEventTap)
        usleep(18_000)

        let steps = 10
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let pt = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
            if let dragEv = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                InjectedInputTracker.tag(dragEv)
                dragEv.post(tap: .cghidEventTap)
            }
            usleep(8_000)
        }

        InjectedInputTracker.tag(up)
        up.post(tap: .cghidEventTap)
        return .verified(detail: "Dragged from (\(Int(x1)), \(Int(y1))) to (\(Int(x2)), \(Int(y2))).")
    }

    public func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let point = CGPoint(x: x, y: y)
        if let blocker = windowOwnerBlocking(at: point, allowOwnWindow: true) {
            return .refused(reason: blocker)
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
            return .refused(reason: "Could not create move event.")
        }
        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }
        InjectedInputTracker.tag(move)
        move.post(tap: .cghidEventTap)
        return .verified(detail: "Moved mouse to (\(Int(x)), \(Int(y))).")
    }

    public func frontmostElementTable(limit: Int = 60) -> ActionableElementSnapshot {
        guard isAccessibilityTrusted, limit > 0 else {
            clearElementCache()
            return ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
        }
        guard let app = NSWorkspace.shared.frontmostApplication else {
            clearElementCache()
            return ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        let bundleID = app.bundleIdentifier
        if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleID, appName: appName) || app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            clearElementCache()
            return ActionableElementSnapshot(appName: appName, windowTitle: "", elements: [], truncated: false)
        }

        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var targetWindow: AXUIElement?
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focused = focusedRef, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            targetWindow = (focused as! AXUIElement)
        } else {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement], let first = wins.first {
                targetWindow = first
            }
        }
        guard let window = targetWindow else {
            clearElementCache()
            return ActionableElementSnapshot(appName: appName, windowTitle: "", elements: [], truncated: false)
        }
        var titleRef: CFTypeRef?
        let windowTitle = (AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success ? (titleRef as? String) : nil) ?? ""

        let attrs = [
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXValueAttribute,
            kAXEnabledAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXChildrenAttribute
        ] as CFArray

        var queue: [AXUIElement] = [window]
        var seen = 0
        var items: [ActionableElement] = []
        var nextCache: [Int: (element: AXUIElement, snapshot: ActionableElement, appName: String, bundleID: String?)] = [:]
        var truncated = false
        let maxVisited = 650

        while !queue.isEmpty && seen < maxVisited {
            let el = queue.removeFirst()
            seen += 1
            var valsRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valsRef) == .success,
                  let arr = valsRef as? [AnyObject], arr.count == 9 else {
                continue
            }
            let role = (arr[0] as? String) ?? ""
            let subrole = (arr[1] as? String) ?? ""
            // STRICT: Never list password fields or anything beneath them.
            if subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole {
                continue
            }

            if ActionableElementSnapshot.actionableRoles.contains(role),
               let frame = extractRect(posObj: arr[6], sizeObj: arr[7]),
               frame.width >= 6, frame.height >= 6 {
                let title = (arr[2] as? String) ?? ""
                let desc = (arr[3] as? String) ?? ""
                let label = (title.isEmpty ? desc : title)
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let valStr = (arr[4] as? String)?
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let isEnabled = (arr[5] as? Bool) ?? true

                // Skip anonymous layout rows/cells with no label or value.
                if !label.isEmpty || (valStr?.isEmpty == false) || role == "AXTextField" || role == "AXSearchField" || role == "AXTextArea" {
                    let nextID = items.count + 1
                    let item = ActionableElement(
                        id: nextID,
                        role: role,
                        label: label,
                        value: valStr,
                        centerX: Double(frame.midX),
                        centerY: Double(frame.midY),
                        width: Double(frame.width),
                        height: Double(frame.height),
                        enabled: isEnabled
                    )
                    items.append(item)
                    nextCache[nextID] = (element: el, snapshot: item, appName: appName, bundleID: bundleID)
                    if items.count >= limit {
                        truncated = !queue.isEmpty
                        break
                    }
                }
            }

            if let children = arr[8] as? [AXUIElement] {
                for child in children {
                    queue.append(child)
                }
            }
        }
        if !queue.isEmpty && items.count < limit {
            truncated = true
        }

        elementLock.lock()
        cachedElements = nextCache
        elementLock.unlock()

        return ActionableElementSnapshot(appName: appName, windowTitle: windowTitle, elements: items, truncated: truncated)
    }

    public func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        elementLock.lock()
        let entry = cachedElements[id]
        elementLock.unlock()
        guard let entry else {
            return .refused(reason: "Element #\(id) is missing or expired from the latest table.")
        }
        if WindowScopeManager.isBlockedApp(bundleIdentifier: entry.bundleID, appName: entry.appName) {
            return .refused(reason: "Refused to interact with blocked password manager app: \(entry.appName).")
        }
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(entry.element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           (subroleRef as? String) == kAXSecureTextFieldSubrole {
            return .refused(reason: "Refused to interact with a secure text field.")
        }

        switch action {
        case .press:
            let err = AXUIElementPerformAction(entry.element, kAXPressAction as CFString)
            if err == .success {
                return .verified(detail: "Pressed #\(id) (\(entry.snapshot.shortRole) \"\(entry.snapshot.label)\").")
            }
            // Fallback to center click for Electron/Slack/Chrome elements that reject AXPress.
            return click(x: entry.snapshot.centerX, y: entry.snapshot.centerY, button: "left", clicks: 1)

        case .focus:
            let err = AXUIElementSetAttributeValue(entry.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            if err == .success {
                return .verified(detail: "Focused #\(id) (\(entry.snapshot.shortRole) \"\(entry.snapshot.label)\").")
            }
            return click(x: entry.snapshot.centerX, y: entry.snapshot.centerY, button: "left", clicks: 1)

        case .type(let text, let submit):
            _ = AXUIElementSetAttributeValue(entry.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let focusClick = click(x: entry.snapshot.centerX, y: entry.snapshot.centerY, button: "left", clicks: 1)
            if case .refused = focusClick {
                return focusClick
            }
            usleep(60_000)
            return typeText(text, submit: submit)
        }
    }

    public func cropInspectRegion(imagePath: String, x: Int, y: Int, w: Int, h: Int) -> String? {
        guard w > 0, h > 0,
              let data = try? Data(contentsOf: URL(fileURLWithPath: imagePath)),
              let nsImage = NSImage(data: data),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let imgW = cgImage.width
        let imgH = cgImage.height
        let cx = max(0, min(x, imgW - 1))
        let cy = max(0, min(y, imgH - 1))
        let cw = max(16, min(w, imgW - cx))
        let ch = max(16, min(h, imgH - cy))
        guard let cropped = cgImage.cropping(to: CGRect(x: cx, y: cy, width: cw, height: ch)) else {
            return nil
        }
        // Upscale up to 2× (capped at 1280px) so small UI text becomes sharp for inspection.
        let maxEdge = 1280.0
        let scale = min(2.0, maxEdge / max(Double(cw), Double(ch)))
        let outW = max(1, Int((Double(cw) * scale).rounded()))
        let outH = max(1, Int((Double(ch) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let scaled = ctx.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.78]) else {
            return nil
        }
        return jpeg.base64EncodedString()
    }

    private func clearElementCache() {
        elementLock.lock()
        cachedElements = [:]
        elementLock.unlock()
    }

    private func extractRect(posObj: AnyObject, sizeObj: AnyObject) -> CGRect? {
        guard CFGetTypeID(posObj) == AXValueGetTypeID(),
              CFGetTypeID(sizeObj) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posObj as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeObj as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private func windowOwnerBlocking(at point: CGPoint, allowOwnWindow: Bool = false) -> String? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for row in rows {
            if let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0 {
                continue
            }
            guard let boundsDict = row[kCGWindowBounds as String] as? [String: CGFloat],
                  let bx = boundsDict["X"], let by = boundsDict["Y"],
                  let bw = boundsDict["Width"], let bh = boundsDict["Height"] else {
                continue
            }
            let rect = CGRect(x: bx, y: by, width: bw, height: bh)
            guard rect.contains(point) else { continue }
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            // Ignore wallpaper/desktop layers.
            if layer < 0 { continue }

            let ownerPID = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1
            let ownerName = (row[kCGWindowOwnerName as String] as? String) ?? ""
            if ownerPID == ownPID {
                if allowOwnWindow { continue }
                return "Refused to click FreeJump's own floating window."
            }
            let bundleID = ownerPID > 0 ? NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier : nil
            if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleID, appName: ownerName) {
                return "Refused to interact with blocked password manager window: \(ownerName)."
            }
            return nil
        }
        return nil
    }

    private func isFocusedElementSecure() -> Bool {
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.1)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return false
        }
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String {
            return subrole == kAXSecureTextFieldSubrole
        }
        return false
    }
}
