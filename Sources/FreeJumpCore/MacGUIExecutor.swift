import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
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
    public let frameHash: String

    public init(
        jpegBase64: String,
        width: Int,
        height: Int,
        screenWidth: Double,
        screenHeight: Double,
        frontmostApp: String,
        frontmostTitle: String,
        imagePath: String,
        mapping: ScreenMapping? = nil,
        frameHash: String? = nil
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
        if let frameHash, !frameHash.isEmpty {
            self.frameHash = frameHash.lowercased()
        } else {
            let digest = SHA256.hash(data: Data(jpegBase64.utf8))
            self.frameHash = digest.map { String(format: "%02x", $0) }.joined()
        }
    }
}

public enum MacGUIError: String, Error, Equatable, Sendable {
    case screenRecordingDenied = "screen_recording_denied"
    case blockedApp = "blocked_app"
    case captureFailed = "capture_failed"
    case windowCaptureUnproven = "window_capture_unproven"
    case invalidKeyCombo = "invalid_key_combo"
}

public enum ActionExecutionPath: String, Codable, Equatable, Sendable {
    case backgroundAX = "background_ax"
    case backgroundPIDEvent = "background_pid_event"
    case foreground
}

public protocol MacGUIDriver: AnyObject, Sendable {
    var isAccessibilityTrusted: Bool { get }
    var isScreenCaptureGranted: Bool { get }
    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String)
    func frontmostWindowFrame() -> CGRect?
    func windowAppInfo(pid: pid_t, windowTitleHint: String?) -> (appName: String, bundleIdentifier: String?, windowTitle: String)
    func windowFrame(pid: pid_t, windowTitleHint: String?) -> CGRect?
    func windowText(pid: pid_t, windowTitleHint: String?, maxChars: Int) -> String
    func windowElementTable(pid: pid_t, windowTitleHint: String?, limit: Int) -> ActionableElementSnapshot
    func openApp(name: String) -> VerifiedActionOutcome
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome
    var inputDispatchFence: InputDispatchFence? { get }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError>
    func captureWindow(_ target: WindowScopeManager.ResolvedWindowTarget, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError>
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
    func pasteText(_ text: String, submit: Bool) -> VerifiedActionOutcome
    func holdKey(_ key: String) -> VerifiedActionOutcome
    func releaseKey(_ key: String) -> VerifiedActionOutcome
    func releaseAllHeldInput()
    func cursorLocation() -> (x: Double, y: Double)?
    func focusedElementSummary() -> String?
    func elementSummaryAt(x: Double, y: Double) -> (role: String, label: String)?
    func openWindowSummaries(limit: Int) -> [String]
    func backgroundTypeText(pid: pid_t, text: String, submit: Bool) -> VerifiedActionOutcome?
    func backgroundPressKey(pid: pid_t, combo: String) -> VerifiedActionOutcome?
    func backgroundScroll(pid: pid_t, windowTitleHint: String?, dx: Int, dy: Int) -> VerifiedActionOutcome?
    func runningAppPID(bundleIdentifiers: [String], appName: String) -> pid_t?
    func invokeMenu(pid: pid_t, menuPath: [String]) -> VerifiedActionOutcome
    func detectBlockingConsentDialog() -> (ownerApp: String, dialogTitle: String)?
    func fuseOCRAndAnnotate(capture: ScreenCaptureResult, elements: [ActionableElement]) -> (jpegBase64: String, fusedElements: [ActionableElement])?
}

public extension MacGUIDriver {
    var inputDispatchFence: InputDispatchFence? { nil }
    func captureWindow(_ target: WindowScopeManager.ResolvedWindowTarget, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        .failure(.windowCaptureUnproven)
    }
    func frontmostWindowFrame() -> CGRect? { nil }
    func windowAppInfo(pid: pid_t, windowTitleHint: String?) -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        frontmostAppInfo()
    }
    func windowFrame(pid: pid_t, windowTitleHint: String?) -> CGRect? {
        frontmostWindowFrame()
    }
    func windowText(pid: pid_t, windowTitleHint: String?, maxChars: Int = 2400) -> String {
        frontmostWindowText(maxChars: maxChars)
    }
    func windowElementTable(pid: pid_t, windowTitleHint: String?, limit: Int = 120) -> ActionableElementSnapshot {
        frontmostElementTable(limit: limit)
    }
    func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome {
        .refused(reason: "Drag not supported by driver.")
    }
    func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome {
        .refused(reason: "Move mouse not supported by driver.")
    }
    func frontmostWindowText(maxChars: Int = 2400) -> String { "" }
    func frontmostElementTable(limit: Int = 120) -> ActionableElementSnapshot {
        ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
    }
    func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        .refused(reason: "Element actions not supported by driver.")
    }
    func cropInspectRegion(imagePath: String, x: Int, y: Int, w: Int, h: Int) -> String? { nil }
    func pasteText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        typeText(text, submit: submit)
    }
    func holdKey(_ key: String) -> VerifiedActionOutcome {
        .refused(reason: "Hold key not supported by driver.")
    }
    func releaseKey(_ key: String) -> VerifiedActionOutcome {
        .refused(reason: "Release key not supported by driver.")
    }
    func releaseAllHeldInput() {}
    func cursorLocation() -> (x: Double, y: Double)? { nil }
    func focusedElementSummary() -> String? { nil }
    func elementSummaryAt(x: Double, y: Double) -> (role: String, label: String)? { nil }
    func openWindowSummaries(limit: Int = 6) -> [String] { [] }
    func backgroundTypeText(pid: pid_t, text: String, submit: Bool) -> VerifiedActionOutcome? { nil }
    func backgroundPressKey(pid: pid_t, combo: String) -> VerifiedActionOutcome? { nil }
    func backgroundScroll(pid: pid_t, windowTitleHint: String?, dx: Int, dy: Int) -> VerifiedActionOutcome? { nil }
    func runningAppPID(bundleIdentifiers: [String], appName: String) -> pid_t? { nil }
    func invokeMenu(pid: pid_t, menuPath: [String]) -> VerifiedActionOutcome {
        .refused(reason: "Menu invocation is not supported by this driver.")
    }
    func detectBlockingConsentDialog() -> (ownerApp: String, dialogTitle: String)? { nil }
    func fuseOCRAndAnnotate(capture: ScreenCaptureResult, elements: [ActionableElement]) -> (jpegBase64: String, fusedElements: [ActionableElement])? { nil }
}

/// Native macOS GUI driver using NSWorkspace, ScreenCaptureKit, and CGEvent.
/// Never prompts for permissions, refuses blocked password managers,
/// refuses clicking FreeJump's own floating windows, and refuses typing into secure fields.
public final class LiveMacGUIDriver: MacGUIDriver, @unchecked Sendable {
    public let liveInputFence: InputDispatchFence
    public var inputDispatchFence: InputDispatchFence? { liveInputFence }

    /// Validates that a pointer coordinate stays strictly inside the active Agent Desktop.
    /// Returns a refusal reason string when blocked, or `nil` when allowed.
    public static func validateAgentScreenPoint(_ point: CGPoint, snapshot: AgentScreenSnapshot?) -> String? {
        guard let snapshot else { return nil }
        guard snapshot.bounds.contains(point) else {
            return "Refused: point (\(Int(point.x)), \(Int(point.y))) is outside the isolated Agent Desktop. Your main display is protected."
        }
        return nil
    }

    /// Validates that the currently focused window sits inside the active Agent Desktop before posting keyboard events.
    /// Returns a refusal reason string when blocked, or `nil` when allowed.
    public static func validateAgentScreenKeyboardFrame(_ frame: CGRect?, snapshot: AgentScreenSnapshot?) -> String? {
        guard let snapshot else { return nil }
        guard let frame, frame.width > 0, frame.height > 0,
              snapshot.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else {
            return "Refused: keyboard focus is on your main display, not the Agent Desktop. Use background AX (set_value/insert_text) or focus an Agent Desktop window first."
        }
        return nil
    }

    private func isKeyboardFocusOnAgentDesktop(_ agentScreen: AgentScreenSnapshot) -> Bool {
        Self.validateAgentScreenKeyboardFrame(frontmostWindowFrame(), snapshot: agentScreen) == nil
    }

    private func restoreCursorIfNeeded(saved: CGPoint?, agentScreen: AgentScreenSnapshot?) {
        guard let saved, let agentScreen, !agentScreen.bounds.contains(saved) else { return }
        CGWarpMouseCursorPosition(saved)
    }

    private func restoreUserFocusIfDrifted(_ previousFrontApp: NSRunningApplication?, shouldPreserve: Bool) {
        guard shouldPreserve, let previousFrontApp, !previousFrontApp.isTerminated else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != previousFrontApp.processIdentifier {
            previousFrontApp.activate(options: [])
        }
    }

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
        "apple mail": "Mail",
        "thư": "Mail",
        "messages": "Messages",
        "imess": "Messages",
        "imessage": "Messages",
        "tin nhắn": "Messages",
        "tin nhan": "Messages",
        "slack": "Slack",
        "arc": "Arc",
        "firefox": "Firefox",
        "calendar": "Calendar",
        "lịch": "Calendar",
        "ghi chú": "Notes",
        "ghi chu": "Notes",
        "telegram": "Telegram",
        "tele": "Telegram",
        "discord": "Discord",
        "whatsapp": "WhatsApp",
        "zalo": "Zalo",
        "notion": "Notion",
        "reminders": "Reminders",
        "nhắc nhở": "Reminders",
        "nhac nho": "Reminders",
        "system settings": "System Settings",
        "system preferences": "System Settings",
        "cài đặt": "System Settings",
        "cai dat": "System Settings",
        "cài đặt hệ thống": "System Settings",
        "cursor": "Cursor",
        "xcode": "Xcode",
        "zed": "Zed",
        "activity monitor": "Activity Monitor",
        "spotify": "Spotify",
        "claude": "Claude",
        "chatgpt": "ChatGPT"
    ]

    private static let nonWebNativeBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.mobilesms",
        "com.apple.mail",
        "com.apple.notes",
        "com.apple.ical",
        "com.apple.terminal",
        "com.apple.systempreferences",
        "com.apple.activitymonitor",
        "com.apple.reminders",
        "com.apple.textedit",
        "com.apple.dt.xcode",
        "ru.keepcoder.telegram",
        "com.google.geminimacos",
        "com.openai.codex",
        "dev.zed.zed",
        "com.apple.diskutility",
        "com.apple.preview",
        "com.apple.music",
        "com.apple.photos",
        "com.apple.maps",
        "com.apple.stocks",
        "com.apple.weather",
        "com.apple.calculator",
        "com.apple.iwork.pages",
        "com.apple.iwork.numbers",
        "com.apple.iwork.keynote"
    ]

    public static func shouldSearchForWebArea(bundleIdentifier: String?) -> Bool {
        guard let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !bid.isEmpty else {
            return true
        }
        return !nonWebNativeBundleIDs.contains(bid)
    }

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

    private static let modifierKeyCodes: [String: (code: CGKeyCode, flag: CGEventFlags)] = [
        "cmd": (55, .maskCommand),
        "command": (55, .maskCommand),
        "shift": (56, .maskShift),
        "opt": (58, .maskAlternate),
        "option": (58, .maskAlternate),
        "alt": (58, .maskAlternate),
        "ctrl": (59, .maskControl),
        "control": (59, .maskControl)
    ]

    private let elementLock = NSLock()
    private var cachedElements: [Int: (element: AXUIElement, snapshot: ActionableElement, appName: String, bundleID: String?)] = [:]

    private let heldLock = NSLock()
    private var heldKeys: [String: (code: CGKeyCode, flag: CGEventFlags)] = [:]
    private var heldMouseButton: (button: CGMouseButton, downAt: CGPoint)?

    private let webAXLock = NSLock()
    private var enabledWebAXByPID: [pid_t: Date] = [:]
    private static let webAXCacheTTL: TimeInterval = 30.0

    public init(inputFence: InputDispatchFence = InputDispatchFence()) {
        liveInputFence = inputFence
    }

    private func makeEventSource() -> CGEventSource? {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        source.localEventsSuppressionInterval = 0.0
        return source
    }

    private func currentHeldFlags() -> CGEventFlags {
        heldLock.lock()
        defer { heldLock.unlock() }
        var flags = CGEventFlags()
        for entry in heldKeys.values {
            flags.insert(entry.flag)
        }
        return flags
    }

    private func enableWebAccessibility(for root: AXUIElement, pid: pid_t) {
        let now = Date()
        webAXLock.lock()
        if let last = enabledWebAXByPID[pid], now.timeIntervalSince(last) < Self.webAXCacheTTL {
            webAXLock.unlock()
            return
        }
        enabledWebAXByPID[pid] = now
        webAXLock.unlock()
        _ = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    public func runningAppPID(bundleIdentifiers: [String], appName: String) -> pid_t? {
        let lowerBundles = Set(bundleIdentifiers.map { $0.lowercased() })
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var matches: [NSRunningApplication] = []
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.processIdentifier != ownPID {
            if let bid = app.bundleIdentifier?.lowercased(), lowerBundles.contains(bid) {
                matches.append(app)
            } else if let name = app.localizedName?.lowercased(), name == lowerName {
                matches.append(app)
            }
        }
        guard !matches.isEmpty else { return nil }
        let ordered = matches.filter { $0.activationPolicy == .regular } + matches.filter { $0.activationPolicy != .regular }
        if isAccessibilityTrusted {
            for app in ordered {
                let root = AXUIElementCreateApplication(app.processIdentifier)
                _ = AXUIElementSetMessagingTimeout(root, 0.1)
                if primaryWindow(for: root) != nil {
                    return app.processIdentifier
                }
            }
        }
        return ordered.first?.processIdentifier
    }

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
        if isAccessibilityTrusted && !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: appName) {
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

    public func frontmostWindowFrame() -> CGRect? {
        guard isAccessibilityTrusted,
              let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) {
            return nil
        }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.15)
        guard let window = primaryWindow(for: root) else { return nil }
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posObj = posRef,
              let sizeObj = sizeRef,
              let rect = extractRect(posObj: posObj as AnyObject, sizeObj: sizeObj as AnyObject),
              rect.width >= 20, rect.height >= 20 else {
            return nil
        }
        return rect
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
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: canonical) {
            return .refused(reason: "Refused to open blocked app: \(canonical).")
        }

        guard let appURL = Self.resolveAppURL(named: canonical) else {
            return .refused(reason: "Application '\(name)' was not found on this Mac.")
        }
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        let resolvedName = appURL.deletingPathExtension().lastPathComponent
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: resolvedName) {
            return .refused(reason: "Refused to open blocked app: \(resolvedName).")
        }

        let existingApp: NSRunningApplication? = bundleID.flatMap { bid in
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bid).filter { !$0.isTerminated }
            return running.first(where: { $0.activationPolicy == .regular }) ?? running.first
        }

        // Isolated Agent Desktop mode: never steal focus or yank windows from the user's main display.
        if let agentScreen = AgentScreenManager.shared.activeSnapshot() {
            let previousFrontApp = NSWorkspace.shared.frontmostApplication
            let prevFrame = frontmostWindowFrame()
            let shouldPreserveUserFocus: Bool = {
                guard let prev = previousFrontApp, prev.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                    return false
                }
                if let prevFrame, prevFrame.width > 0, prevFrame.height > 0 {
                    return !agentScreen.bounds.contains(CGPoint(x: prevFrame.midX, y: prevFrame.midY))
                }
                return true
            }()

            if let existingApp, AgentScreenManager.shared.raiseExistingWindowOnAgentScreen(pid: existingApp.processIdentifier) {
                let name = existingApp.localizedName ?? resolvedName
                restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
                return .verified(detail: "Ready in \(name) on Agent Desktop.")
            }

            let existingWindowHashes: Set<UInt> = existingApp.map {
                AgentScreenManager.shared.windowHashes(pid: $0.processIdentifier)
            } ?? []

            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = false
            config.hidesOthers = false
            config.createsNewApplicationInstance = (existingApp != nil)
            let sem = DispatchSemaphore(value: 0)
            var launchError: Error?
            var launchedApp: NSRunningApplication?
            var launchedName = resolvedName
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, error in
                launchError = error
                if let app {
                    launchedApp = app
                    if let name = app.localizedName, !name.isEmpty {
                        launchedName = name
                    }
                }
                sem.signal()
            }
            let waited = waitForSemaphore(sem, timeoutSeconds: 5.0)
            if !waited {
                restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
                return .uncertain(reason: "Timed out waiting for \(resolvedName) to launch on Agent Desktop.")
            }
            if let launchError {
                restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
                return .refused(reason: "Failed to open \(resolvedName) on Agent Desktop: \(launchError.localizedDescription)")
            }

            let candidatePIDs: [pid_t] = {
                var list: [pid_t] = []
                if let pid = launchedApp?.processIdentifier, pid > 0 { list.append(pid) }
                if let pid = existingApp?.processIdentifier, pid > 0, !list.contains(pid) { list.append(pid) }
                return list
            }()

            let maxPolls = (existingApp == nil) ? 100 : 12
            var placedPID: pid_t?
            for _ in 0..<maxPolls {
                for pid in candidatePIDs {
                    let excluded = (pid == existingApp?.processIdentifier) ? existingWindowHashes : []
                    if AgentScreenManager.shared.placeWindowOnAgentScreen(pid: pid, excludingWindowHashes: excluded) {
                        placedPID = pid
                        break
                    }
                }
                if placedPID != nil { break }
                if Thread.isMainThread {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                } else {
                    usleep(50_000)
                }
            }
            restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
            if let placedPID {
                AgentScreenManager.shared.registerAgentPID(placedPID)
                return .verified(detail: "Opened \(launchedName) on Agent Desktop without touching your main display.")
            }
            if existingApp != nil {
                return .refused(reason: "\(launchedName) is already open on your main display and did not open a separate Agent Desktop window. Use windows/read_window for background AX, chromium_* for browser tasks, or handoff.")
            }
            return .uncertain(reason: "Launched \(launchedName), but its window did not appear on Agent Desktop.")
        }

        // Never short-circuit on NSRunningApplication.activate alone: on macOS 14–27
        // cooperative activation from an LSUIElement/nonactivating panel may return true
        // while leaving background apps (like Electron/Slack) behind or minimized.
        if let existingApp {
            let hasOpenWindow: Bool
            if isAccessibilityTrusted {
                let root = AXUIElementCreateApplication(existingApp.processIdentifier)
                _ = AXUIElementSetMessagingTimeout(root, 0.1)
                hasOpenWindow = primaryWindow(for: root) != nil
            } else {
                hasOpenWindow = true
            }
            if hasOpenWindow {
                if existingApp.isHidden {
                    existingApp.unhide()
                }
                // Fast path for already-running apps: cooperative activate + AX raise before invoking openApplication.
                existingApp.activate(options: [.activateAllWindows])
                raiseAndUnminimizeWindows(pid: existingApp.processIdentifier)
                if let bundleID, waitForFrontmost(bundleID: bundleID, timeoutMs: 250) {
                    let name = existingApp.localizedName ?? resolvedName
                    return .verified(detail: "Opened \(name) visibly on screen.")
                }
            }
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.hidesOthers = false
        let sem = DispatchSemaphore(value: 0)
        var launchError: Error?
        var launchedApp: NSRunningApplication? = existingApp
        var launchedName = resolvedName
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, error in
            launchError = error
            if let app {
                launchedApp = app
                if let name = app.localizedName, !name.isEmpty {
                    launchedName = name
                }
            }
            sem.signal()
        }
        let waited = waitForSemaphore(sem, timeoutSeconds: 5.0)
        if !waited {
            return .uncertain(reason: "Timed out waiting for \(resolvedName) to launch.")
        }
        if let launchError {
            return .refused(reason: "Failed to open \(resolvedName): \(launchError.localizedDescription)")
        }

        let targetPID = launchedApp?.processIdentifier ?? existingApp?.processIdentifier
        if let targetPID {
            raiseAndUnminimizeWindows(pid: targetPID)
        }
        launchedApp?.activate(options: [.activateAllWindows])

        if let bundleID {
            if waitForFrontmost(bundleID: bundleID, timeoutMs: 600) {
                return .verified(detail: "Opened \(launchedName) visibly on screen.")
            }
            // Fallback via LaunchServices CLI `/usr/bin/open -a` when cooperative activation
            // refuses to promote an app from an LSUIElement helper.
            runOpenCLI(arguments: ["-a", appURL.path], timeoutSeconds: 4.0)
            if let targetPID {
                raiseAndUnminimizeWindows(pid: targetPID)
            }
            if waitForFrontmost(bundleID: bundleID, timeoutMs: 500) {
                return .verified(detail: "Opened \(launchedName) visibly on screen.")
            }
            return .uncertain(reason: "Launched \(launchedName), but macOS kept another app in front.")
        }
        return .verified(detail: "Opened \(launchedName) visibly on screen.")
    }

    private func waitForSemaphore(_ sem: DispatchSemaphore, timeoutSeconds: TimeInterval) -> Bool {
        if !Thread.isMainThread {
            return sem.wait(timeout: .now() + timeoutSeconds) == .success
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if sem.wait(timeout: .now()) == .success {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return sem.wait(timeout: .now()) == .success
    }

    private func waitForFrontmost(bundleID: String, timeoutMs: Int) -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while true {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID {
                return true
            }
            if Date() >= deadline {
                return false
            }
            if Thread.isMainThread {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            } else {
                usleep(50_000)
            }
        }
    }

    private func primaryWindow(for root: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, attr as CFString, &ref) == .success,
               let el = ref,
               CFGetTypeID(el) == AXUIElementGetTypeID() {
                return (el as! AXUIElement)
            }
        }
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AXUIElement],
           let first = wins.first {
            return first
        }
        return nil
    }

    private func raiseAndUnminimizeWindows(pid: pid_t) {
        guard isAccessibilityTrusted else { return }
        let appEl = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(appEl, 0.2)
        var windows: [AXUIElement] = []
        var seenHashes = Set<UInt>()
        if let listed = Self.copyArrayAttribute(appEl, attribute: kAXWindowsAttribute as CFString) {
            for win in listed where seenHashes.insert(CFHash(win)).inserted {
                windows.append(win)
            }
        }
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, attr as CFString, &ref) == .success,
               let win = ref,
               CFGetTypeID(win) == AXUIElementGetTypeID() {
                let axWin = win as! AXUIElement
                if seenHashes.insert(CFHash(axWin)).inserted {
                    windows.append(axWin)
                }
            }
        }
        guard !windows.isEmpty else { return }
        for win in windows {
            var minRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXMinimizedAttribute as CFString, &minRef) == .success,
               (minRef as? Bool) == true {
                _ = AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
        if let first = windows.first {
            _ = AXUIElementSetAttributeValue(first, kAXMainAttribute as CFString, kCFBooleanTrue)
            _ = AXUIElementPerformAction(first, kAXRaiseAction as CFString)
        }
    }

    private func runOpenCLI(arguments: [String], timeoutSeconds: TimeInterval) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        do {
            try proc.run()
        } catch {
            return
        }
        if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            proc.terminate()
        }
    }

    public func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else {
            return .refused(reason: "Unsupported URL scheme.")
        }

        // Isolated Agent Desktop mode: keep URL opening strictly in background and move any new window to Agent Desktop.
        if let agentScreen = AgentScreenManager.shared.activeSnapshot() {
            let previousFrontApp = NSWorkspace.shared.frontmostApplication
            let prevFrame = frontmostWindowFrame()
            let shouldPreserveUserFocus: Bool = {
                guard let prev = previousFrontApp, prev.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                    return false
                }
                if let prevFrame, prevFrame.width > 0, prevFrame.height > 0 {
                    return !agentScreen.bounds.contains(CGPoint(x: prevFrame.midX, y: prevFrame.midY))
                }
                return true
            }()

            let resolvedAppURL: URL?
            if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let canonical = Self.appAliases[appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? appName.trimmingCharacters(in: .whitespacesAndNewlines)
                if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: canonical) {
                    return .refused(reason: "Refused to open URL in blocked app: \(canonical).")
                }
                guard let urlMatch = Self.resolveAppURL(named: canonical) else {
                    return .refused(reason: "Application '\(appName)' was not found on this Mac.")
                }
                let bid = Bundle(url: urlMatch)?.bundleIdentifier
                let resolvedName = urlMatch.deletingPathExtension().lastPathComponent
                if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bid, appName: resolvedName) {
                    return .refused(reason: "Refused to open URL in blocked app: \(resolvedName).")
                }
                resolvedAppURL = urlMatch
            } else {
                resolvedAppURL = NSWorkspace.shared.urlForApplication(toOpen: url)
            }

            guard let targetAppURL = resolvedAppURL else {
                return .refused(reason: "No application available to open \(url.absoluteString) on Agent Desktop.")
            }
            let targetBundleID = Bundle(url: targetAppURL)?.bundleIdentifier
            let targetName = targetAppURL.deletingPathExtension().lastPathComponent
            let existingApp = targetBundleID.flatMap { bid in
                NSRunningApplication.runningApplications(withBundleIdentifier: bid).first(where: { !$0.isTerminated })
            }
            let existingHashes = existingApp.map { AgentScreenManager.shared.windowHashes(pid: $0.processIdentifier) } ?? []

            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = false
            config.hidesOthers = false
            let sem = DispatchSemaphore(value: 0)
            var openError: Error?
            var openedApp: NSRunningApplication?
            NSWorkspace.shared.open([url], withApplicationAt: targetAppURL, configuration: config) { app, error in
                openedApp = app
                openError = error
                sem.signal()
            }
            let waited = waitForSemaphore(sem, timeoutSeconds: 5.0)
            if !waited {
                restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
                return .uncertain(reason: "Timed out opening URL in \(targetName) on Agent Desktop.")
            }
            if let openError {
                restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
                return .refused(reason: "Failed to open URL in \(targetName): \(openError.localizedDescription)")
            }
            if let pid = openedApp?.processIdentifier ?? existingApp?.processIdentifier {
                for _ in 0..<15 {
                    if AgentScreenManager.shared.placeWindowOnAgentScreen(pid: pid, excludingWindowHashes: existingHashes) {
                        AgentScreenManager.shared.registerAgentPID(pid)
                        break
                    }
                    if Thread.isMainThread {
                        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                    } else {
                        usleep(100_000)
                    }
                }
            }
            restoreUserFocusIfDrifted(previousFrontApp, shouldPreserve: shouldPreserveUserFocus)
            return .verified(detail: "Opened \(url.absoluteString) in \(targetName) on Agent Desktop.")
        }

        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let canonical = Self.appAliases[appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: nil, appName: canonical) {
                return .refused(reason: "Refused to open URL in blocked app: \(canonical).")
            }
            guard let appURL = Self.resolveAppURL(named: canonical) else {
                return .refused(reason: "Application '\(appName)' was not found on this Mac.")
            }
            let bundleID = Bundle(url: appURL)?.bundleIdentifier
            let resolvedName = appURL.deletingPathExtension().lastPathComponent
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: resolvedName) {
                return .refused(reason: "Refused to open URL in blocked app: \(resolvedName).")
            }

            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.hidesOthers = false
            let sem = DispatchSemaphore(value: 0)
            var openError: Error?
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config) { _, error in
                openError = error
                sem.signal()
            }
            let waited = waitForSemaphore(sem, timeoutSeconds: 5.0)
            if !waited {
                return .uncertain(reason: "Timed out opening URL in \(resolvedName).")
            }
            if let openError {
                return .refused(reason: "Failed to open URL in \(resolvedName): \(openError.localizedDescription)")
            }
            if let bundleID, !waitForFrontmost(bundleID: bundleID, timeoutMs: 500) {
                runOpenCLI(arguments: ["-a", appURL.path], timeoutSeconds: 4.0)
                _ = waitForFrontmost(bundleID: bundleID, timeoutMs: 400)
            }
            return .verified(detail: "Opened \(url.absoluteString) in \(resolvedName).")
        }

        let ok = NSWorkspace.shared.open(url)
        return ok
            ? .verified(detail: "Opened \(url.absoluteString) in default application.")
            : .refused(reason: "macOS refused to open URL \(url.absoluteString).")
    }

    public func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        await captureScreen(windowPID: windowPID, scopedWindow: nil, maxWidth: maxWidth)
    }

    public func captureWindow(_ target: WindowScopeManager.ResolvedWindowTarget, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        guard target.windowFrame?.isValid == true else { return .failure(.windowCaptureUnproven) }
        return await captureScreen(windowPID: target.identity.pid, scopedWindow: target, maxWidth: maxWidth)
    }

    private func captureScreen(
        windowPID: pid_t?,
        scopedWindow: WindowScopeManager.ResolvedWindowTarget?,
        maxWidth: Int
    ) async -> Result<ScreenCaptureResult, MacGUIError> {
        guard isScreenCaptureGranted else { return .failure(.screenRecordingDenied) }
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        let front = frontmostAppInfo()
        if windowPID == nil, agentScreen == nil,
           WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .failure(.blockedApp)
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let filter: SCContentFilter
            let bounds: CGRect
            let observedApp: String
            let observedTitle: String
            let matchingAXWindow: AXUIElement?

            if let windowPID {
                guard isAccessibilityTrusted, windowPID != ownPID,
                      let app = NSRunningApplication(processIdentifier: windowPID), !app.isTerminated else {
                    return .failure(.windowCaptureUnproven)
                }
                let appName = app.localizedName ?? app.bundleIdentifier ?? ""
                guard !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) else {
                    return .failure(.blockedApp)
                }
                if let scopedWindow, let launchDate = app.launchDate, launchDate != scopedWindow.identity.launchDate {
                    return .failure(.windowCaptureUnproven)
                }

                var windows = content.windows.filter {
                    $0.owningApplication?.processID == windowPID && $0.isOnScreen && $0.windowLayer == 0
                }
                if let scopedWindow, let expectedFrame = scopedWindow.windowFrame {
                    windows = windows.filter { candidate in
                        Self.captureFramesMatch(candidate.frame, expectedFrame) &&
                            (candidate.title?.isEmpty != false || candidate.title == scopedWindow.identity.title)
                    }
                }
                guard windows.count == 1, let window = windows.first,
                      window.frame.width > 0, window.frame.height > 0,
                      let axWindow = Self.captureAXWindow(pid: windowPID, frame: window.frame,
                                                          title: scopedWindow?.identity.title ?? window.title) else {
                    return .failure(.windowCaptureUnproven)
                }
                filter = SCContentFilter(desktopIndependentWindow: window)
                bounds = window.frame
                observedApp = appName
                observedTitle = scopedWindow?.identity.title ?? window.title ?? ""
                matchingAXWindow = axWindow
            } else {
                let display: SCDisplay
                if let agentScreen {
                    guard let virtualDisplay = content.displays.first(where: { $0.displayID == agentScreen.displayID }) else {
                        return .failure(.captureFailed)
                    }
                    display = virtualDisplay
                } else {
                    guard let selected = Self.selectDisplay(from: content.displays, windows: content.windows,
                        frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, cursor: cursorLocation()) else {
                        return .failure(.captureFailed)
                    }
                    display = selected
                }
                let excludedApps = content.applications.filter { app in
                    app.processID == ownPID || WindowScopeManager.isBlockedByPolicyOrDefault(
                        bundleIdentifier: app.bundleIdentifier, appName: app.applicationName
                    )
                }
                filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
                let displayBounds = CGDisplayBounds(display.displayID)
                bounds = CGRect(x: displayBounds.minX, y: displayBounds.minY,
                                width: displayBounds.width > 0 ? displayBounds.width : CGFloat(display.width),
                                height: displayBounds.height > 0 ? displayBounds.height : CGFloat(display.height))
                if agentScreen != nil {
                    let topWin = AgentScreenManager.shared.topmostWindowOnAgentScreen()
                    observedApp = topWin?.appName ?? "Agent Desktop"
                    observedTitle = topWin?.windowTitle ?? ""
                } else {
                    observedApp = front.appName
                    observedTitle = front.windowTitle
                }
                matchingAXWindow = nil
            }

            let originX = Double(bounds.minX)
            let originY = Double(bounds.minY)
            let logicalWidth = Double(bounds.width)
            let logicalHeight = Double(bounds.height)
            let beforeMasks: [CGRect]
            if let matchingAXWindow {
                guard let masks = Self.secureFieldRects(in: matchingAXWindow, requireComplete: true) else {
                    return .failure(.windowCaptureUnproven)
                }
                beforeMasks = masks
            } else {
                beforeMasks = []
            }

            let clampedMax = max(320, min(maxWidth, 1920))
            let scale = min(1.0, Double(clampedMax) / max(1.0, logicalWidth))
            let outWidth = max(1, Int((logicalWidth * scale).rounded()))
            let outHeight = max(1, Int((logicalHeight * scale).rounded()))

            // Reuse a fresh ScreenStreamEngine frame when capturing a full display without per-window PID filtering.
            if windowPID == nil,
               let targetDisplayID = Optional(agentScreen?.displayID ?? CGMainDisplayID()),
               let fresh = ScreenStreamEngine.shared.latestFreshFrame(maxAgeSeconds: 0.45, matchingDisplayID: targetDisplayID),
               let jpegData = fresh.jpegData,
               Self.visibleSecureFieldRects(isTrusted: isAccessibilityTrusted).isEmpty,
               Self.blockedAppWindowRects(onDisplayBounds: bounds).isEmpty {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "fj-cap-\(UUID().uuidString.prefix(12).lowercased()).jpg"
                )
                let imagePath = url.path
                if (try? jpegData.write(to: url, options: .atomic)) != nil {
                    _ = chmod(imagePath, 0o600)
                    return .success(ScreenCaptureResult(
                        jpegBase64: jpegData.base64EncodedString(),
                        width: fresh.width,
                        height: fresh.height,
                        screenWidth: logicalWidth,
                        screenHeight: logicalHeight,
                        frontmostApp: observedApp,
                        frontmostTitle: observedTitle,
                        imagePath: imagePath,
                        mapping: fresh.mapping
                    ))
                }
            }

            let config = SCStreamConfiguration()
            config.width = outWidth
            config.height = outHeight
            config.showsCursor = false
            config.captureResolution = .nominal

            let rawImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let mapping = ScreenMapping(
                shotWidth: rawImage.width,
                shotHeight: rawImage.height,
                displayOriginX: originX,
                displayOriginY: originY,
                displayWidthPt: logicalWidth,
                displayHeightPt: logicalHeight
            )
            // Mask visible AXSecureTextField areas and blocked password-manager windows so secrets never leave this Mac.
            let secureRects: [CGRect]
            if let matchingAXWindow, let windowPID {
                guard let current = Self.captureAXWindow(pid: windowPID, frame: bounds, title: observedTitle),
                      CFEqual(current, matchingAXWindow),
                      let afterMasks = Self.secureFieldRects(in: current, requireComplete: true) else {
                    return .failure(.windowCaptureUnproven)
                }
                secureRects = beforeMasks + afterMasks
            } else {
                secureRects = Self.visibleSecureFieldRects(isTrusted: isAccessibilityTrusted)
                    + Self.blockedAppWindowRects(onDisplayBounds: bounds)
            }
            let encoded: Result<ScreenCaptureResult, MacGUIError> = autoreleasepool {
                let secureMasked = SecureFieldMasker.redact(cgImage: rawImage, secureRectsGlobal: secureRects, mapping: mapping)
                if matchingAXWindow != nil, secureRects.contains(where: { $0.intersects(bounds) }), secureMasked === rawImage {
                    return .failure(.windowCaptureUnproven)
                }
                // Apply on-device Vision OCR privacy filter before JPEG encoding.
                let privacyMode = UserDefaultsScreenPrivacyPreferences.shared.mode
                let privacyResult = ScreenPrivacyFilter.shared.filter(
                    cgImage: secureMasked,
                    mode: privacyMode,
                    targetWindowRectNorm: nil
                )
                let cgImage = SetOfMarkAnnotator.downscaleTo1080pIfNeeded(privacyResult.image)
                let jpegQuality: CGFloat = UserDefaultsAgentQualityPreferences.shared.mode.enablesSetOfMarkOCR
                    ? SetOfMarkAnnotator.defaultJPEGQuality
                    : 0.60
                guard let jpegData = SetOfMarkAnnotator.encodeHighClarityJPEG(cgImage: cgImage, quality: jpegQuality) else {
                    return .failure(.captureFailed)
                }

                let url = FileManager.default.temporaryDirectory.appendingPathComponent(
                    "fj-cap-\(UUID().uuidString.prefix(12).lowercased()).jpg"
                )
                let imagePath = url.path
                do {
                    try jpegData.write(to: url, options: .atomic)
                } catch {
                    return .failure(.captureFailed)
                }
                _ = chmod(imagePath, 0o600)

                return .success(ScreenCaptureResult(
                    jpegBase64: jpegData.base64EncodedString(),
                    width: cgImage.width,
                    height: cgImage.height,
                    screenWidth: logicalWidth,
                    screenHeight: logicalHeight,
                    frontmostApp: observedApp,
                    frontmostTitle: observedTitle,
                    imagePath: imagePath,
                    mapping: mapping
                ))
            }
            return encoded
        } catch {
            return .failure(.captureFailed)
        }
    }

    public func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        let point = CGPoint(x: x, y: y)
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        if let refusal = Self.validateAgentScreenPoint(point, snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        if let blocker = windowOwnerBlocking(at: point) {
            return .refused(reason: blocker)
        }

        let isRight = button == "right"
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let mouseButton: CGMouseButton = isRight ? .right : .left
        let clickCount = max(1, min(clicks, 2))

        guard let source = makeEventSource(),
              let moveEvent = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: mouseButton) else {
            return .refused(reason: "Could not create macOS pointer event.")
        }
        let savedCursor = agentScreen != nil ? CGEvent(source: nil)?.location : nil
        let heldFlags = currentHeldFlags()
        InjectedInputTracker.shared.begin()
        defer {
            restoreCursorIfNeeded(saved: savedCursor, agentScreen: agentScreen)
            InjectedInputTracker.shared.end()
        }

        moveEvent.flags = heldFlags
        InjectedInputTracker.tag(moveEvent)
        guard liveInputFence.dispatch(permit, { moveEvent.post(tap: .cghidEventTap) }) else {
            return .refused(reason: "Input stopped before moving the pointer.")
        }
        usleep(8_000)

        for state in 1...clickCount {
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: mouseButton),
                  let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: mouseButton) else {
                return .uncertain(reason: "Failed to post mouse click event \(state).")
            }
            down.flags = heldFlags
            up.flags = heldFlags
            down.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(state))
            InjectedInputTracker.tag(down)
            InjectedInputTracker.tag(up)
            guard liveInputFence.dispatch(permit, { down.post(tap: .cghidEventTap) }) else {
                return state == 1 ? .refused(reason: "Input stopped before clicking.") :
                    .uncertain(reason: "Input stopped after a partial click sequence.")
            }
            usleep(10_000)
            up.post(tap: .cghidEventTap)
            if state < clickCount {
                usleep(30_000)
            }
        }
        return .verified(detail: "Clicked \(button) (\(clickCount)x) at (\(Int(x)), \(Int(y))).")
    }

    struct ForegroundKeyboardTarget: @unchecked Sendable {
        let pid: pid_t
        let window: AXUIElement?
        let element: AXUIElement?
    }

    @TaskLocal static var approvedKeyboardTarget: ForegroundKeyboardTarget?

    func foregroundKeyboardTarget() -> ForegroundKeyboardTarget? {
        guard isAccessibilityTrusted, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.12)
        func attribute(_ name: String) -> AXUIElement? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, name as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }
        let window = attribute(kAXFocusedWindowAttribute) ?? attribute(kAXMainWindowAttribute)
        let element = attribute(kAXFocusedUIElementAttribute)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        return ForegroundKeyboardTarget(pid: pid, window: window, element: element)
    }

    private func isCurrentKeyboardTarget(_ expected: ForegroundKeyboardTarget) -> Bool {
        guard let current = foregroundKeyboardTarget(), current.pid == expected.pid else { return false }
        func equal(_ lhs: AXUIElement?, _ rhs: AXUIElement?) -> Bool {
            if let lhs, let rhs { return CFEqual(lhs, rhs) }
            return lhs == nil && rhs == nil
        }
        return equal(current.window, expected.window) && equal(current.element, expected.element)
    }

    public func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        if let agentScreen, let refusal = Self.validateAgentScreenKeyboardFrame(frontmostWindowFrame(), snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        guard let target = Self.approvedKeyboardTarget ?? foregroundKeyboardTarget(),
              target.window != nil || target.element != nil,
              isCurrentKeyboardTarget(target) else {
            return .refused(reason: "The approved keyboard target is no longer focused.")
        }
        let front = frontmostAppInfo()
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .refused(reason: "Refused to type into blocked password manager app: \(front.appName).")
        }
        if isFocusedElementSecure() {
            return .refused(reason: "Refused to type into a secure password field.")
        }

        // Route multiline, long, or non-ASCII (e.g. Vietnamese diacritics / CJK) text
        // through clipboard-backed paste-and-restore so IMEs (OpenKey/EVKey) never mangle characters.
        let needsPaste = text.contains("\n") || text.count > 48 || text.unicodeScalars.contains(where: { $0.value > 0x7F })
        if needsPaste {
            return Self.$approvedKeyboardTarget.withValue(target) {
                InputDispatchFence.$actionPermit.withValue(permit) { pasteText(text, submit: submit) }
            }
        }

        guard let source = makeEventSource() else {
            return .refused(reason: "Could not create macOS keyboard event source.")
        }

        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        let characters = Array(text)
        for (index, ch) in characters.enumerated() {
            if let agentScreen, !isKeyboardFocusOnAgentDesktop(agentScreen) {
                return index == 0
                    ? .refused(reason: "Refused: keyboard focus moved to your main display.")
                    : .uncertain(reason: "Typing stopped after focus moved back to your main display.")
            }
            guard isCurrentKeyboardTarget(target) else {
                return index == 0 ? .refused(reason: "The keyboard target changed before typing.") :
                    .uncertain(reason: "Typing stopped after focus changed. Inspect the original window.")
            }
            var slice = Array(String(ch).utf16)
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
            guard liveInputFence.dispatch(permit, {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }) else {
                return index == 0 ? .refused(reason: "Input stopped before dispatch.") : .uncertain(reason: "Typing stopped after partial delivery. Verify the target before retrying.")
            }
            if index + 1 < characters.count {
                // Let the target process the stroke and publish a changed AX focus before the next one.
                usleep(4_000)
            }
        }

        if submit {
            usleep(8_000)
            guard isCurrentKeyboardTarget(target) else {
                return .uncertain(reason: "Typing stopped before Return because focus changed.")
            }
            guard let enterDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
                  let enterUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) else {
                return .uncertain(reason: "Typed text, but failed to press Return.")
            }
            InjectedInputTracker.tag(enterDown)
            InjectedInputTracker.tag(enterUp)
            guard liveInputFence.dispatch(permit, {
                enterDown.post(tap: .cghidEventTap)
                enterUp.post(tap: .cghidEventTap)
            }) else {
                return .uncertain(reason: "Typing stopped before Return.")
            }
        }
        return .verified(detail: "Typed \(text.count) characters\(submit ? " and pressed Return" : "").")
    }

    /// PID delivery follows the application's key window. Require a single window
    /// and leave foreground applications to scoped AX actions or explicit foreground input.
    private func canPostBackgroundKeys(to pid: pid_t) -> Bool {
        guard !Task.isCancelled,
              let foreground = NSWorkspace.shared.frontmostApplication,
              foreground.processIdentifier != pid else { return false }
        let root = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(root, 0.15) == .success else { return false }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], windows.count == 1 else { return false }
        guard !Task.isCancelled, let currentForeground = NSWorkspace.shared.frontmostApplication else { return false }
        return currentForeground.processIdentifier != pid
    }

    /// Posts Unicode keystrokes directly to `pid` without stealing keyboard focus or moving the cursor.
    /// Returns `nil` when per-process delivery cannot be safely attempted.
    public func backgroundTypeText(pid: pid_t, text: String, submit: Bool) -> VerifiedActionOutcome? {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        guard isAccessibilityTrusted, pid > 0 else { return nil }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let appName = app.localizedName ?? ""
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) {
            return .refused(reason: "Refused to type into blocked app: \(appName).")
        }
        guard canPostBackgroundKeys(to: pid), let source = makeEventSource() else { return nil }

        let characters = Array(text)
        for (index, ch) in characters.enumerated() {
            if index > 0 && !canPostBackgroundKeys(to: pid) {
                return .uncertain(reason: "Background target changed after partial delivery. Read the window before retrying.")
            }
            var slice = Array(String(ch).utf16)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                return index == 0 ? nil : .uncertain(reason: "Background input stopped after partial delivery. Read the window before retrying.")
            }
            slice.withUnsafeMutableBufferPointer { buf in
                down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
                up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
            }
            InjectedInputTracker.tag(down)
            InjectedInputTracker.tag(up)
            guard liveInputFence.dispatch(permit, {
                down.postToPid(pid)
                up.postToPid(pid)
            }) else {
                return index == 0 ? .refused(reason: "Input stopped before dispatch.") : .uncertain(reason: "Typing stopped after partial delivery. Verify the target before retrying.")
            }
            if index + 1 < characters.count {
                usleep(1_500)
            }
        }

        if submit {
            usleep(12_000)
            guard canPostBackgroundKeys(to: pid) else {
                return .uncertain(reason: "Background target changed before Return. Read the window before retrying.")
            }
            guard let enterDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
                  let enterUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) else {
                return .uncertain(reason: "Posted background text to PID \(pid), but failed to post Return.")
            }
            InjectedInputTracker.tag(enterDown)
            InjectedInputTracker.tag(enterUp)
            guard liveInputFence.dispatch(permit, {
                enterDown.postToPid(pid)
                enterUp.postToPid(pid)
            }) else {
                return .uncertain(reason: "Typing stopped before Return.")
            }
        }
        return .verified(detail: "Posted \(text.count) characters in background to \(appName.isEmpty ? "PID \(pid)" : appName)\(submit ? " with Return" : "").")
    }

    /// Posts a validated key combo directly to `pid` without changing focus or warping the pointer.
    public func backgroundPressKey(pid: pid_t, combo: String) -> VerifiedActionOutcome? {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        guard isAccessibilityTrusted, pid > 0 else { return nil }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let appName = app.localizedName ?? ""
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) {
            return .refused(reason: "Refused to send key combo to blocked app: \(appName).")
        }
        guard let normalized = try? MacToolContractValidator.validateKeyCombo(combo) else {
            return .refused(reason: "Invalid key combo: \(combo).")
        }
        let parts = normalized.split(separator: "+").map(String.init)
        guard let keyName = parts.last else { return nil }
        let source = makeEventSource()
        let keyCode: CGKeyCode
        var flags = CGEventFlags()
        if let mapped = Self.virtualKeyCodes[keyName] {
            keyCode = mapped
        } else if keyName.count == 1, let stroke = KeyboardLayoutResolver.shared.resolve(character: keyName, source: source) {
            keyCode = stroke.keyCode
            flags.insert(stroke.extraFlags)
        } else {
            return nil
        }
        for mod in parts.dropLast() {
            switch mod {
            case "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt": flags.insert(.maskAlternate)
            case "ctrl": flags.insert(.maskControl)
            default: break
            }
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return nil
        }
        guard canPostBackgroundKeys(to: pid) else { return nil }
        down.flags = flags
        up.flags = flags
        InjectedInputTracker.tag(down)
        InjectedInputTracker.tag(up)
        guard liveInputFence.dispatch(permit, {
            down.postToPid(pid)
            up.postToPid(pid)
        }) else { return .refused(reason: "Input stopped before dispatch.") }
        return .verified(detail: "Posted key '\(normalized)' in background to \(appName.isEmpty ? "PID \(pid)" : appName).")
    }

    public func pressKey(combo: String) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        if let agentScreen = AgentScreenManager.shared.activeSnapshot(),
           let refusal = Self.validateAgentScreenKeyboardFrame(frontmostWindowFrame(), snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        guard let target = Self.approvedKeyboardTarget ?? foregroundKeyboardTarget(),
              isCurrentKeyboardTarget(target) else {
            return .refused(reason: "The approved keyboard target is no longer focused.")
        }
        let front = frontmostAppInfo()
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .refused(reason: "Refused to send key combo to blocked app: \(front.appName).")
        }
        guard let normalized = try? MacToolContractValidator.validateKeyCombo(combo) else {
            return .refused(reason: "Invalid key combo: \(combo).")
        }
        let parts = normalized.split(separator: "+").map(String.init)
        guard let keyName = parts.last else {
            return .refused(reason: "Unsupported key in combo: \(combo).")
        }
        let source = makeEventSource()
        let keyCode: CGKeyCode
        var flags = CGEventFlags()
        if let mapped = Self.virtualKeyCodes[keyName] {
            keyCode = mapped
        } else if keyName.count == 1, let stroke = KeyboardLayoutResolver.shared.resolve(character: keyName, source: source) {
            keyCode = stroke.keyCode
            flags.insert(stroke.extraFlags)
        } else {
            return .refused(reason: "Unsupported key in combo: \(combo).")
        }

        for mod in parts.dropLast() {
            switch mod {
            case "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt": flags.insert(.maskAlternate)
            case "ctrl": flags.insert(.maskControl)
            default: break
            }
        }

        guard let source,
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
        guard isCurrentKeyboardTarget(target), liveInputFence.dispatch(permit, { down.post(tap: .cghidEventTap) }) else {
            return .refused(reason: "Input stopped before dispatch.")
        }
        usleep(12_000)
        up.post(tap: .cghidEventTap)
        return .verified(detail: "Pressed \(normalized).")
    }

    public func frontmostWindowText(maxChars: Int = 2400) -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
        return extractWindowText(app: app, windowTitleHint: nil, maxChars: maxChars)
    }

    public func windowAppInfo(pid: pid_t, windowTitleHint: String?) -> (appName: String, bundleIdentifier: String?, windowTitle: String) {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return ("", nil, "")
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        let bundleID = app.bundleIdentifier
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: appName) || pid == ProcessInfo.processInfo.processIdentifier {
            return (appName, bundleID, "")
        }
        var title = windowTitleHint ?? ""
        if isAccessibilityTrusted {
            let root = AXUIElementCreateApplication(pid)
            _ = AXUIElementSetMessagingTimeout(root, 0.15)
            if let win = resolveWindowElement(for: root, titleHint: windowTitleHint) {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let str = titleRef as? String {
                    title = str
                }
            }
        }
        return (appName, bundleID, title)
    }

    public func windowFrame(pid: pid_t, windowTitleHint: String?) -> CGRect? {
        guard isAccessibilityTrusted,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else {
            return nil
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) || pid == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.15)
        guard let window = resolveWindowElement(for: root, titleHint: windowTitleHint) else { return nil }
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posObj = posRef,
              let sizeObj = sizeRef,
              let rect = extractRect(posObj: posObj as AnyObject, sizeObj: sizeObj as AnyObject),
              rect.width >= 20, rect.height >= 20 else {
            return nil
        }
        return rect
    }

    public func windowText(pid: pid_t, windowTitleHint: String?, maxChars: Int = 2400) -> String {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return "" }
        return extractWindowText(app: app, windowTitleHint: windowTitleHint, maxChars: maxChars)
    }

    private func resolveWindowElement(for root: AXUIElement, titleHint: String?) -> AXUIElement? {
        if let hint = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            var winsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &winsRef) == .success,
               let wins = winsRef as? [AXUIElement] {
                for w in wins {
                    var tRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &tRef) == .success,
                       let t = tRef as? String,
                       t.localizedCaseInsensitiveContains(hint) {
                        return w
                    }
                }
                if let first = wins.first { return first }
            }
        }
        return primaryWindow(for: root)
    }

    private func extractWindowText(app: NSRunningApplication, windowTitleHint: String?, maxChars: Int) -> String {
        guard isAccessibilityTrusted, maxChars > 0 else { return "" }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) {
            return ""
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if app.processIdentifier == ownPID { return "" }

        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.2)
        let searchWeb = Self.shouldSearchForWebArea(bundleIdentifier: app.bundleIdentifier)
        if searchWeb {
            enableWebAccessibility(for: root, pid: app.processIdentifier)
        }

        guard let window = resolveWindowElement(for: root, titleHint: windowTitleHint) else { return "" }
        return Self.extractVisibleText(from: window, bundleIdentifier: app.bundleIdentifier, maxChars: maxChars)
    }

    public static func extractVisibleText(from window: AXUIElement, bundleIdentifier: String?, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        let searchWeb = shouldSearchForWebArea(bundleIdentifier: bundleIdentifier)
        var webArea: AXUIElement?
        if searchWeb {
            // Batched BFS up to 220 nodes or 100ms to locate AXWebArea in browsers/Electron apps.
            let bfsAttrs = [kAXRoleAttribute, kAXChildrenAttribute] as CFArray
            let bfsDeadline = CFAbsoluteTimeGetCurrent() + 0.10
            var bfsQueue: [AXUIElement] = [window]
            var bfsIndex = 0
            while bfsIndex < bfsQueue.count && bfsIndex < 220 && CFAbsoluteTimeGetCurrent() < bfsDeadline {
                let el = bfsQueue[bfsIndex]
                bfsIndex += 1
                var valuesRef: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(el, bfsAttrs, [], &valuesRef) == .success,
                      let arr = valuesRef as? [AnyObject], arr.count == 2 else {
                    continue
                }
                if (arr[0] as? String) == "AXWebArea" {
                    webArea = el
                    break
                }
                if let children = arr[1] as? [AXUIElement] {
                    bfsQueue.append(contentsOf: children)
                }
            }
        }

        let start = CFAbsoluteTimeGetCurrent()
        if let webArea {
            let webText = walkWindowTextStatic(from: webArea, maxChars: maxChars, softDeadline: start + 0.25, hardDeadline: start + 0.40, emptyDeadline: start + 0.70)
            if webText.count >= 40 {
                return webText
            }
            let fallbackStart = CFAbsoluteTimeGetCurrent()
            let fallbackText = walkWindowTextStatic(from: window, maxChars: maxChars, softDeadline: fallbackStart + 0.22, hardDeadline: fallbackStart + 0.32, emptyDeadline: fallbackStart + 0.60)
            return fallbackText.count > webText.count ? fallbackText : webText
        }
        return walkWindowTextStatic(from: window, maxChars: maxChars, softDeadline: start + 0.22, hardDeadline: start + 0.32, emptyDeadline: start + 0.60)
    }

    private static func walkWindowTextStatic(
        from startNode: AXUIElement,
        maxChars: Int,
        softDeadline: CFAbsoluteTime,
        hardDeadline: CFAbsoluteTime,
        emptyDeadline: CFAbsoluteTime
    ) -> String {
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
        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXChildrenAttribute] as CFArray

        while !stack.isEmpty && seenNodes < 900 && totalChars < maxChars {
            let now = CFAbsoluteTimeGetCurrent()
            if totalChars == 0 {
                if now >= emptyDeadline { break }
            } else if totalChars >= 120 {
                if now >= softDeadline { break }
            } else if now >= hardDeadline {
                break
            }
            let el = stack.removeLast()
            seenNodes += 1
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valuesRef) == .success,
                  let arr = valuesRef as? [AnyObject], arr.count == 6 else {
                continue
            }
            let role = (arr[0] as? String) ?? ""
            let subrole = (arr[1] as? String) ?? ""
            // Never read password / secure fields.
            if subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole {
                continue
            }
            let valStr = (arr[2] as? String) ?? ""
            let titleStr = (arr[3] as? String) ?? ""
            let descStr = (arr[4] as? String) ?? ""
            let shouldExtract: Bool
            if role == "AXStaticText" || role == "AXHeading" || role == "AXTextField" || role == "AXTextArea" || role == "AXLink" {
                shouldExtract = true
            } else if role == "AXGroup" && !descStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                shouldExtract = true
            } else {
                shouldExtract = false
            }
            if shouldExtract {
                let raw: String
                if !valStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    raw = valStr
                } else if !titleStr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    raw = titleStr
                } else {
                    raw = descStr
                }
                let cleaned = raw
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !cleaned.isEmpty,
                   cleaned.count <= 280,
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
            if let children = arr[5] as? [AXUIElement] {
                for child in children.reversed() {
                    stack.append(child)
                }
            }
        }
        return collected.joined(separator: " | ")
    }

    public func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        let point = CGPoint(x: x, y: y)
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        if let refusal = Self.validateAgentScreenPoint(point, snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        if let blocker = windowOwnerBlocking(at: point, allowOwnWindow: true) {
            return .refused(reason: blocker)
        }
        guard let source = makeEventSource(),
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
        let savedCursor = agentScreen != nil ? CGEvent(source: nil)?.location : nil
        InjectedInputTracker.shared.begin()
        defer {
            restoreCursorIfNeeded(saved: savedCursor, agentScreen: agentScreen)
            InjectedInputTracker.shared.end()
        }

        InjectedInputTracker.tag(move)
        InjectedInputTracker.tag(scrollEv)
        guard liveInputFence.dispatch(permit, {
            move.post(tap: .cghidEventTap)
            scrollEv.post(tap: .cghidEventTap)
        }) else { return .refused(reason: "Input stopped before scrolling.") }
        return .verified(detail: "Scrolled (\(dx), \(dy)) at (\(Int(x)), \(Int(y))).")
    }

    public func drag(x1: Double, y1: Double, x2: Double, y2: Double) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        let start = CGPoint(x: x1, y: y1)
        let end = CGPoint(x: x2, y: y2)
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        if let refusal = Self.validateAgentScreenPoint(start, snapshot: agentScreen)
            ?? Self.validateAgentScreenPoint(end, snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        if let blocker = windowOwnerBlocking(at: start) ?? windowOwnerBlocking(at: end) {
            return .refused(reason: blocker)
        }
        guard let source = makeEventSource(),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) else {
            return .refused(reason: "Could not create drag pointer events.")
        }

        let savedCursor = agentScreen != nil ? CGEvent(source: nil)?.location : nil
        InjectedInputTracker.shared.begin()
        defer {
            restoreCursorIfNeeded(saved: savedCursor, agentScreen: agentScreen)
            InjectedInputTracker.shared.end()
        }

        InjectedInputTracker.tag(move)
        InjectedInputTracker.tag(down)
        guard liveInputFence.dispatch(permit, { move.post(tap: .cghidEventTap) }) else {
            return .refused(reason: "Input stopped before dragging.")
        }
        usleep(15_000)
        guard liveInputFence.dispatch(permit, {
            heldLock.lock()
            heldMouseButton = (.left, start)
            heldLock.unlock()
            down.post(tap: .cghidEventTap)
        }) else { return .refused(reason: "Input stopped before dragging.") }

        var releasePoint = start
        defer {
            heldLock.lock()
            let needsRelease = heldMouseButton != nil
            heldMouseButton = nil
            heldLock.unlock()
            if needsRelease {
                up.location = CGEvent(source: nil)?.location ?? releasePoint
                InjectedInputTracker.tag(up)
                up.post(tap: .cghidEventTap)
            }
        }
        usleep(18_000)
        let steps = 10
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let pt = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
            if let dragEv = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                InjectedInputTracker.tag(dragEv)
                guard liveInputFence.dispatch(permit, { dragEv.post(tap: .cghidEventTap) }) else {
                    return .uncertain(reason: "Input stopped during the drag. Check the window before retrying.")
                }
                releasePoint = pt
            }
            usleep(8_000)
        }
        return .verified(detail: "Dragged from (\(Int(x1)), \(Int(y1))) to (\(Int(x2)), \(Int(y2))).")
    }

    public func moveMouse(x: Double, y: Double) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        let point = CGPoint(x: x, y: y)
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        if let refusal = Self.validateAgentScreenPoint(point, snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        if let blocker = windowOwnerBlocking(at: point, allowOwnWindow: true) {
            return .refused(reason: blocker)
        }
        guard let source = makeEventSource(),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) else {
            return .refused(reason: "Could not create move event.")
        }
        let savedCursor = agentScreen != nil ? CGEvent(source: nil)?.location : nil
        InjectedInputTracker.shared.begin()
        defer {
            restoreCursorIfNeeded(saved: savedCursor, agentScreen: agentScreen)
            InjectedInputTracker.shared.end()
        }
        InjectedInputTracker.tag(move)
        guard liveInputFence.dispatch(permit, { move.post(tap: .cghidEventTap) }) else {
            return .refused(reason: "Input stopped before moving the pointer.")
        }
        return .verified(detail: "Moved mouse to (\(Int(x)), \(Int(y))).")
    }

    public func pasteText(_ text: String, submit: Bool) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        if let agentScreen = AgentScreenManager.shared.activeSnapshot(),
           let refusal = Self.validateAgentScreenKeyboardFrame(frontmostWindowFrame(), snapshot: agentScreen) {
            return .refused(reason: refusal)
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        guard let target = Self.approvedKeyboardTarget ?? foregroundKeyboardTarget(),
              target.window != nil || target.element != nil,
              isCurrentKeyboardTarget(target) else {
            return .refused(reason: "The approved keyboard target is no longer focused.")
        }
        let front = frontmostAppInfo()
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
            return .refused(reason: "Refused to paste into blocked password manager app: \(front.appName).")
        }
        if isFocusedElementSecure() {
            return .refused(reason: "Refused to paste into a secure password field.")
        }
        guard let source = makeEventSource(),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            return .refused(reason: "Could not create paste keyboard event.")
        }

        // Snapshot current pasteboard items so the user's clipboard is restored cleanly afterward.
        let pasteboard = NSPasteboard.general
        let savedItems: [[(NSPasteboard.PasteboardType, Data)]] = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }

        guard liveInputFence.allows(permit), isCurrentKeyboardTarget(target) else {
            return .refused(reason: "Input stopped or the target changed before paste.")
        }
        // Tag pasteboard item with nspasteboard.org Concealed/Transient markers so clipboard-history
        // apps (Maccy, Raycast, Alfred, Paste) skip agent pastes and vault fills.
        pasteboard.clearContents()
        let transientItem = NSPasteboardItem()
        transientItem.setString(text, forType: .string)
        transientItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        transientItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        pasteboard.writeObjects([transientItem])
        let ourChangeCount = pasteboard.changeCount
        defer {
            // Restore previous clipboard only if nothing else modified it in the meantime.
            if pasteboard.changeCount == ourChangeCount {
                pasteboard.clearContents()
                if !savedItems.isEmpty {
                    let restoredObjects: [NSPasteboardItem] = savedItems.compactMap { pairs in
                        guard !pairs.isEmpty else { return nil }
                        let item = NSPasteboardItem()
                        for (type, data) in pairs {
                            item.setData(data, forType: type)
                        }
                        return item
                    }
                    if !restoredObjects.isEmpty {
                        pasteboard.writeObjects(restoredObjects)
                    }
                }
            }
        }

        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        InjectedInputTracker.tag(vDown)
        InjectedInputTracker.tag(vUp)
        guard isCurrentKeyboardTarget(target), liveInputFence.dispatch(permit, { vDown.post(tap: .cghidEventTap) }) else {
            return .refused(reason: "Input stopped before paste.")
        }
        usleep(12_000)
        vUp.post(tap: .cghidEventTap)
        usleep(45_000)

        if submit {
            if let enterDown = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
               let enterUp = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) {
                InjectedInputTracker.tag(enterDown)
                InjectedInputTracker.tag(enterUp)
                guard isCurrentKeyboardTarget(target), liveInputFence.dispatch(permit, { enterDown.post(tap: .cghidEventTap) }) else {
                    return .uncertain(reason: "Paste may have been delivered. Input stopped before Return.")
                }
                usleep(10_000)
                enterUp.post(tap: .cghidEventTap)
            }
        }

        return .verified(detail: "Pasted \(text.count) characters\(submit ? " and pressed Return" : "") (clipboard restored).")
    }

    public func holdKey(_ key: String) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else { return .refused(reason: "Input stopped before dispatch.") }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let spec = Self.modifierKeyCodes[lower] else {
            return .refused(reason: "Only modifier keys (cmd, shift, opt, ctrl) may be held.")
        }
        guard let source = makeEventSource(),
              let down = CGEvent(keyboardEventSource: source, virtualKey: spec.code, keyDown: true) else {
            return .refused(reason: "Could not create key-down event for \(lower).")
        }
        let canonical = lower == "command" ? "cmd" : (lower == "option" || lower == "alt" ? "opt" : (lower == "control" ? "ctrl" : lower))
        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }
        guard liveInputFence.dispatch(permit, {
            heldLock.lock()
            heldKeys[canonical] = spec
            var flags = CGEventFlags()
            for entry in heldKeys.values { flags.insert(entry.flag) }
            heldLock.unlock()
            down.flags = flags
            InjectedInputTracker.tag(down)
            down.post(tap: .cghidEventTap)
        }) else { return .refused(reason: "Input stopped before holding the key.") }
        return .verified(detail: "Holding \(canonical).")
    }

    public func releaseKey(_ key: String) -> VerifiedActionOutcome {
        let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "all" {
            releaseAllHeldInput()
            return .verified(detail: "Released all held keys and buttons.")
        }
        let canonical = lower == "command" ? "cmd" : (lower == "option" || lower == "alt" ? "opt" : (lower == "control" ? "ctrl" : lower))
        heldLock.lock()
        let spec = heldKeys.removeValue(forKey: canonical) ?? Self.modifierKeyCodes[lower]
        var remainingFlags = CGEventFlags()
        for entry in heldKeys.values { remainingFlags.insert(entry.flag) }
        heldLock.unlock()

        guard let spec,
              let source = makeEventSource(),
              let up = CGEvent(keyboardEventSource: source, virtualKey: spec.code, keyDown: false) else {
            return .verified(detail: "No held key to release for \(canonical).")
        }
        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }
        up.flags = remainingFlags
        InjectedInputTracker.tag(up)
        up.post(tap: .cghidEventTap)
        return .verified(detail: "Released \(canonical).")
    }

    public func releaseAllHeldInput() {
        heldLock.lock()
        let keysToRelease = Array(heldKeys.values)
        heldKeys.removeAll()
        let mouseToRelease = heldMouseButton
        heldMouseButton = nil
        heldLock.unlock()

        guard !keysToRelease.isEmpty || mouseToRelease != nil else { return }
        guard let source = makeEventSource() else { return }

        InjectedInputTracker.shared.begin()
        defer { InjectedInputTracker.shared.end() }

        if let mouse = mouseToRelease {
            let upType: CGEventType = mouse.button == .right ? .rightMouseUp : .leftMouseUp
            let position = CGEvent(source: nil)?.location ?? mouse.downAt
            if let upEv = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: position, mouseButton: mouse.button) {
                InjectedInputTracker.tag(upEv)
                upEv.post(tap: .cghidEventTap)
            }
        }
        for spec in keysToRelease {
            if let up = CGEvent(keyboardEventSource: source, virtualKey: spec.code, keyDown: false) {
                up.flags = []
                InjectedInputTracker.tag(up)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    public func cursorLocation() -> (x: Double, y: Double)? {
        guard let ev = CGEvent(source: nil) else { return nil }
        let p = ev.location
        return (Double(p.x), Double(p.y))
    }

    public func focusedElementSummary() -> String? {
        guard isAccessibilityTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.1)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = focusedRef,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }
        let el = focused as! AXUIElement
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        if pid == ProcessInfo.processInfo.processIdentifier { return nil }
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid) {
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: app.localizedName ?? "") {
                return nil
            }
        }
        var valsRef: CFArray?
        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valsRef) == .success,
              let arr = valsRef as? [AnyObject], arr.count == 4 else {
            return nil
        }
        let role = (arr[0] as? String) ?? ""
        let subrole = (arr[1] as? String) ?? ""
        if subrole == kAXSecureTextFieldSubrole { return "secure_field" }
        let title = ElementTextHygiene.clean(arr[2] as? String, maxLength: 48)
        let desc = ElementTextHygiene.clean(arr[3] as? String, maxLength: 48)
        let label = title.isEmpty ? desc : title
        return label.isEmpty ? role : "\(role) \"\(label)\""
    }

    public func elementSummaryAt(x: Double, y: Double) -> (role: String, label: String)? {
        guard isAccessibilityTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.1)
        var hitRef: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &hitRef) == .success,
              let hit = hitRef else {
            return nil
        }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        if pid == ProcessInfo.processInfo.processIdentifier { return nil }
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid) {
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: app.localizedName ?? "") {
                return nil
            }
        }
        var current: AXUIElement? = hit
        var primaryRole = ""
        for hop in 0..<3 {
            guard let el = current else { break }
            _ = AXUIElementSetMessagingTimeout(el, 0.1)
            var valsRef: CFArray?
            let attrs = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] as CFArray
            if AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valsRef) == .success,
               let arr = valsRef as? [AnyObject], arr.count == 4 {
                let role = (arr[0] as? String) ?? ""
                if hop == 0 { primaryRole = role }
                let title = ElementTextHygiene.clean(arr[1] as? String, maxLength: 80)
                let desc = ElementTextHygiene.clean(arr[2] as? String, maxLength: 80)
                let help = ElementTextHygiene.clean(arr[3] as? String, maxLength: 80)
                let label = !title.isEmpty ? title : (!desc.isEmpty ? desc : help)
                if !label.isEmpty {
                    return (role.isEmpty ? primaryRole : role, label)
                }
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = parentRef,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = (parent as! AXUIElement)
        }
        return primaryRole.isEmpty ? nil : (primaryRole, "")
    }

    static func blockedAppWindowRects(onDisplayBounds displayBounds: CGRect) -> [CGRect] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var rects: [CGRect] = []
        for row in rows {
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer < 0 { continue }
            if let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0 { continue }
            let ownerPID = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let ownerName = (row[kCGWindowOwnerName as String] as? String) ?? ""
            let bundleID = ownerPID > 0 ? NSRunningApplication(processIdentifier: ownerPID)?.bundleIdentifier : nil
            guard WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: ownerName) else {
                continue
            }
            if let boundsDict = row[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
               rect.width > 0, rect.height > 0, rect.intersects(displayBounds) {
                rects.append(rect)
            }
        }
        return rects
    }

    public func backgroundScroll(pid: pid_t, windowTitleHint: String?, dx: Int, dy: Int) -> VerifiedActionOutcome? {
        guard isAccessibilityTrusted, pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            return nil
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: app.localizedName ?? "") {
                return nil
            }
        }
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.15)
        guard let window = resolveWindowElement(for: root, titleHint: windowTitleHint) else {
            return nil
        }
        let scrollAttr: CFString = (abs(dy) >= abs(dx))
            ? kAXVerticalScrollBarAttribute as CFString
            : kAXHorizontalScrollBarAttribute as CFString
        let rawDelta = (abs(dy) >= abs(dx)) ? dy : dx
        guard rawDelta != 0 else { return nil }

        var queue: [(el: AXUIElement, depth: Int)] = [(window, 0)]
        var visited = 0
        let maxNodes = 150
        while !queue.isEmpty && visited < maxNodes {
            let (node, depth) = queue.removeFirst()
            visited += 1
            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String ?? "") : ""
            if role == "AXScrollArea" {
                var barRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(node, scrollAttr, &barRef) == .success,
                   let barObj = barRef,
                   CFGetTypeID(barObj) == AXUIElementGetTypeID() {
                    let bar = barObj as! AXUIElement
                    var settable: DarwinBoolean = false
                    if AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable) == .success,
                       settable.boolValue {
                        var valRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(bar, kAXValueAttribute as CFString, &valRef) == .success,
                           let num = valRef as? NSNumber {
                            let current = num.doubleValue
                            let magnitude = max(0.08, min(0.35, Double(abs(rawDelta)) / 1000.0))
                            let step = rawDelta > 0 ? magnitude : -magnitude
                            let next = max(0.0, min(1.0, current + step))
                            if AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: next)) == .success {
                                return .verified(detail: "Scrolled background window via AXScrollBar (\(String(format: "%.2f", current)) -> \(String(format: "%.2f", next))).")
                            }
                        }
                    }
                }
            }
            if depth < 10, let children = Self.copyArrayAttribute(node, attribute: kAXChildrenAttribute as CFString) {
                for child in children.prefix(40) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    public func openWindowSummaries(limit: Int = 6) -> [String] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var seen: Set<String> = []
        var result: [String] = []
        for row in rows {
            guard result.count < limit else { break }
            let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            if layer != 0 { continue }
            if let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0 { continue }
            let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1
            if pid <= 0 || pid == ownPID { continue }
            let owner = (row[kCGWindowOwnerName as String] as? String) ?? ""
            let bundleID = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: owner) { continue }
            guard let bounds = row[kCGWindowBounds as String] as? [String: CGFloat],
                  let bw = bounds["Width"], let bh = bounds["Height"], bw >= 80, bh >= 60 else { continue }
            let title = ElementTextHygiene.clean(row[kCGWindowName as String] as? String, maxLength: 48)
            let entry = title.isEmpty ? owner : "\(owner): \"\(title)\""
            if !entry.isEmpty && seen.insert(entry).inserted {
                result.append(entry)
            }
        }
        return result
    }

    public func frontmostElementTable(limit: Int = 120) -> ActionableElementSnapshot {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            clearElementCache()
            return ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
        }
        return extractElementTable(app: app, windowTitleHint: nil, limit: limit)
    }

    public func windowElementTable(pid: pid_t, windowTitleHint: String?, limit: Int = 120) -> ActionableElementSnapshot {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            return ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
        }
        return extractElementTable(app: app, windowTitleHint: windowTitleHint, limit: limit)
    }

    private func extractElementTable(app: NSRunningApplication, windowTitleHint: String?, limit: Int) -> ActionableElementSnapshot {
        guard isAccessibilityTrusted, limit > 0 else {
            clearElementCache()
            return ActionableElementSnapshot(appName: "", windowTitle: "", elements: [], truncated: false)
        }
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        let bundleID = app.bundleIdentifier
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: appName) || app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            clearElementCache()
            return ActionableElementSnapshot(appName: appName, windowTitle: "", elements: [], truncated: false)
        }

        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.25)
        if Self.shouldSearchForWebArea(bundleIdentifier: bundleID) {
            enableWebAccessibility(for: root, pid: app.processIdentifier)
        }

        guard let window = resolveWindowElement(for: root, titleHint: windowTitleHint) else {
            clearElementCache()
            return ActionableElementSnapshot(appName: appName, windowTitle: "", elements: [], truncated: false)
        }
        if Self.shouldSearchForWebArea(bundleIdentifier: bundleID) {
            waitForBrowserWebAreaIfNeeded(root: root, window: window, bundleID: bundleID)
        }
        var titleRef: CFTypeRef?
        let windowTitle = ElementTextHygiene.clean(
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success ? (titleRef as? String) : nil,
            maxLength: 120
        )

        let attrs = [
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXValueAttribute,
            kAXEnabledAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXChildrenAttribute,
            kAXPlaceholderValueAttribute,
            kAXHelpAttribute,
            kAXFocusedAttribute
        ] as CFArray

        let ignoredStandardActions: Set<String> = [
            kAXPressAction as String,
            "AXShowAlternateUI",
            "AXScrollToVisible"
        ]

        // Discover top-most overlay layers first (open menu, popover, sheet, dialog) so they receive
        // the lowest #N IDs and are never hidden behind background controls with matching labels.
        var queue: [(el: AXUIElement, layer: ElementOverlayLayer?, dialogContext: String?)] = []
        var visitedHashes = Set<UInt>()

        if let winsRef = Self.copyArrayAttribute(root, attribute: kAXWindowsAttribute as CFString) {
            for w in winsRef where !CFEqual(w, window) {
                var subRef: CFTypeRef?
                var roleRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(w, kAXRoleAttribute as CFString, &roleRef)
                _ = AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &subRef)
                let wr = (roleRef as? String) ?? ""
                let ws = (subRef as? String) ?? ""
                if wr == "AXMenu" {
                    queue.append((w, .menu, nil))
                } else if ws == "AXDialog" || ws == "AXSystemDialog" {
                    var dtRef: CFTypeRef?
                    let dTitle = ElementTextHygiene.clean(
                        AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &dtRef) == .success ? (dtRef as? String) : nil,
                        maxLength: 80
                    )
                    queue.append((w, .dialog, dTitle.isEmpty ? nil : dTitle))
                } else if wr == "AXSheet" {
                    queue.append((w, .sheet, nil))
                }
            }
        }
        queue.append((window, nil, nil))

        var seen = 0
        var items: [ActionableElement] = []
        var overlayItems: [ActionableElement] = []
        var overlayElements: [(element: AXUIElement, snapshot: ActionableElement)] = []
        var baseElements: [(element: AXUIElement, snapshot: ActionableElement)] = []
        var truncated = false
        var focusedSummary: String? = nil
        let maxVisited = 1200
        let start = CFAbsoluteTimeGetCurrent()
        let softDeadline = start + 0.20
        let hardDeadline = start + 0.30

        while !queue.isEmpty && seen < maxVisited {
            let now = CFAbsoluteTimeGetCurrent()
            if now >= hardDeadline || ((overlayItems.count + items.count) >= 25 && now >= softDeadline) {
                truncated = true
                break
            }
            let entry = queue.removeFirst()
            let el = entry.el
            let hash = CFHash(el)
            if !visitedHashes.insert(hash).inserted { continue }
            seen += 1
            var valsRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valsRef) == .success,
                  let arr = valsRef as? [AnyObject], arr.count == 12 else {
                continue
            }
            let role = (arr[0] as? String) ?? ""
            let subrole = (arr[1] as? String) ?? ""
            // STRICT: Never list password fields or anything beneath them.
            if subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole {
                continue
            }

            var currentLayer = entry.layer
            var currentDialog = entry.dialogContext
            if role == "AXMenu" {
                currentLayer = .menu
            } else if role == "AXPopover" {
                currentLayer = .popover
            } else if role == "AXSheet" {
                currentLayer = .sheet
                let sTitle = ElementTextHygiene.clean(arr[2] as? String, maxLength: 80)
                if !sTitle.isEmpty { currentDialog = sTitle }
            } else if subrole == "AXDialog" || subrole == "AXSystemDialog" {
                currentLayer = .dialog
                let dTitle = ElementTextHygiene.clean(arr[2] as? String, maxLength: 80)
                if !dTitle.isEmpty { currentDialog = dTitle }
            }

            let isFocused = (arr[11] as? Bool) ?? false

            if ActionableElementSnapshot.actionableRoles.contains(role),
               let frame = extractRect(posObj: arr[6], sizeObj: arr[7]),
               frame.width >= 6, frame.height >= 6 {
                let title = ElementTextHygiene.clean(arr[2] as? String, maxLength: 120)
                let desc = ElementTextHygiene.clean(arr[3] as? String, maxLength: 120)
                let label = title.isEmpty ? desc : title
                let valClean = ElementTextHygiene.clean(arr[4] as? String, maxLength: 120)
                let valStr = valClean.isEmpty ? nil : valClean
                let placeholderClean = ElementTextHygiene.clean(arr[9] as? String, maxLength: 80)
                let placeholder = placeholderClean.isEmpty ? nil : placeholderClean
                let helpClean = ElementTextHygiene.clean(arr[10] as? String, maxLength: 80)
                let help = helpClean.isEmpty ? nil : helpClean
                let isEnabled = (arr[5] as? Bool) ?? true

                if !label.isEmpty || valStr != nil || placeholder != nil || role == "AXTextField" || role == "AXSearchField" || role == "AXTextArea" {
                    var secondary: [String] = []
                    if items.count + overlayItems.count < limit {
                        var namesRef: CFArray?
                        if AXUIElementCopyActionNames(el, &namesRef) == .success,
                           let names = namesRef as? [String] {
                            secondary = names.filter { !ignoredStandardActions.contains($0) }.prefix(4).map { $0 }
                        }
                    }

                    let item = ActionableElement(
                        id: 0,
                        role: role,
                        label: label,
                        value: valStr,
                        centerX: Double(frame.midX),
                        centerY: Double(frame.midY),
                        width: Double(frame.width),
                        height: Double(frame.height),
                        enabled: isEnabled,
                        layer: currentLayer,
                        placeholder: placeholder,
                        help: help,
                        dialogContext: currentDialog,
                        isFocused: isFocused,
                        secondaryActions: secondary
                    )
                    if isFocused && focusedSummary == nil {
                        focusedSummary = label.isEmpty ? item.shortRole : "\(item.shortRole) \"\(label)\""
                    }
                    if currentLayer != nil {
                        overlayItems.append(item)
                        overlayElements.append((element: el, snapshot: item))
                    } else {
                        items.append(item)
                        baseElements.append((element: el, snapshot: item))
                    }
                    if overlayItems.count + items.count >= limit {
                        truncated = !queue.isEmpty
                        break
                    }
                }
            }

            if let children = arr[8] as? [AXUIElement] {
                for child in children {
                    queue.append((child, currentLayer, currentDialog))
                }
            }
        }
        if !queue.isEmpty && (overlayItems.count + items.count) < limit {
            truncated = true
        }

        // Renumber with overlay-layer items first (#1, #2, ...) followed by occlusion-filtered background controls.
        let windowFrame: CGRect? = {
            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let p = posRef, let s = sizeRef else { return nil }
            return extractRect(posObj: p, sizeObj: s)
        }()
        let filteredBasePairs: [(element: AXUIElement, snapshot: ActionableElement, visibilityPercent: Int)]
        if let windowFrame {
            let stack = WindowOcclusionFilter.liveWindowStack()
            let baseSnapshots = baseElements.map(\.snapshot)
            let visible = WindowOcclusionFilter.filter(
                elements: baseSnapshots,
                owningWindowFrame: windowFrame,
                owningPID: app.processIdentifier,
                windowStack: stack
            )
            // Preserve matching AXUIElement references by object geometry/label signature.
            var remaining = baseElements
            var matched: [(element: AXUIElement, snapshot: ActionableElement, visibilityPercent: Int)] = []
            matched.reserveCapacity(visible.count)
            for item in visible {
                if let idx = remaining.firstIndex(where: {
                    $0.snapshot.role == item.element.role
                        && $0.snapshot.label == item.element.label
                        && $0.snapshot.centerX == item.element.centerX
                        && $0.snapshot.centerY == item.element.centerY
                }) {
                    let pair = remaining.remove(at: idx)
                    matched.append((element: pair.element, snapshot: pair.snapshot, visibilityPercent: item.visibilityPercent))
                }
            }
            filteredBasePairs = matched
        } else {
            filteredBasePairs = baseElements.map { ($0.element, $0.snapshot, 100) }
        }

        let orderedPairs: [(element: AXUIElement, snapshot: ActionableElement, visibilityPercent: Int)] =
            overlayElements.map { ($0.element, $0.snapshot, 100) } + filteredBasePairs
        var numberedItems: [ActionableElement] = []
        var nextCache: [Int: (element: AXUIElement, snapshot: ActionableElement, appName: String, bundleID: String?)] = [:]
        numberedItems.reserveCapacity(orderedPairs.count)
        for (idx, pair) in orderedPairs.enumerated() {
            let newID = idx + 1
            let s = pair.snapshot
            let numbered = ActionableElement(
                id: newID,
                role: s.role,
                label: s.label,
                value: s.value,
                centerX: s.centerX,
                centerY: s.centerY,
                width: s.width,
                height: s.height,
                enabled: s.enabled,
                layer: s.layer,
                placeholder: s.placeholder,
                help: s.help,
                dialogContext: s.dialogContext,
                isFocused: s.isFocused,
                secondaryActions: s.secondaryActions,
                visibilityPercent: pair.visibilityPercent < 100 ? pair.visibilityPercent : nil
            )
            numberedItems.append(numbered)
            nextCache[newID] = (element: pair.element, snapshot: numbered, appName: appName, bundleID: bundleID)
        }

        elementLock.lock()
        cachedElements = nextCache
        elementLock.unlock()

        return ActionableElementSnapshot(
            appName: appName,
            windowTitle: windowTitle,
            elements: numberedItems,
            truncated: truncated,
            focusedElementSummary: focusedSummary
        )
    }

    public func actOnElement(id: Int, action: ElementActionKind) -> VerifiedActionOutcome {
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        elementLock.lock()
        let entry = cachedElements[id]
        elementLock.unlock()
        guard let entry else {
            return .refused(reason: "stale_target: Element #\(id) is missing or expired from the latest table.")
        }
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: entry.bundleID, appName: entry.appName) {
            return .refused(reason: "Refused to interact with blocked password manager app: \(entry.appName).")
        }

        // Re-read live AX properties right before acting (`stale_target` protection).
        let liveAttrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var liveValsRef: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(entry.element, liveAttrs, [], &liveValsRef) == .success,
              let liveArr = liveValsRef as? [AnyObject], liveArr.count == 6 else {
            return .refused(reason: "stale_target: Element #\(id) no longer exists in the UI.")
        }
        let liveRole = (liveArr[0] as? String) ?? ""
        let liveSubrole = (liveArr[1] as? String) ?? ""
        if liveSubrole == kAXSecureTextFieldSubrole || liveRole == kAXSecureTextFieldSubrole {
            return .refused(reason: "Refused to interact with a secure text field.")
        }
        let liveTitle = ElementTextHygiene.clean(liveArr[2] as? String, maxLength: 120)
        let liveDesc = ElementTextHygiene.clean(liveArr[3] as? String, maxLength: 120)
        let liveLabel = liveTitle.isEmpty ? liveDesc : liveTitle
        if let liveRect = extractRect(posObj: liveArr[4], sizeObj: liveArr[5]),
           !entry.snapshot.matchesLive(
               role: liveRole,
               label: liveLabel,
               centerX: Double(liveRect.midX),
               centerY: Double(liveRect.midY),
               width: Double(liveRect.width),
               height: Double(liveRect.height)
           ) {
            return .refused(reason: "stale_target: Element #\(id) changed role, label, or position since the table was captured.")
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
            let isDirectInput = ["AXTextField", "AXTextArea", "AXSearchField"].contains(entry.snapshot.role)
            _ = AXUIElementSetAttributeValue(entry.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let focusClick = click(x: entry.snapshot.centerX, y: entry.snapshot.centerY, button: "left", clicks: 1)
            if case .refused = focusClick {
                return focusClick
            }
            usleep(isDirectInput ? 60_000 : 180_000)
            return typeText(text, submit: submit)

        case .paste(let text, let submit):
            let isDirectInput = ["AXTextField", "AXTextArea", "AXSearchField"].contains(entry.snapshot.role)
            _ = AXUIElementSetAttributeValue(entry.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let focusClick = click(x: entry.snapshot.centerX, y: entry.snapshot.centerY, button: "left", clicks: 1)
            if case .refused = focusClick {
                return focusClick
            }
            usleep(isDirectInput ? 60_000 : 180_000)
            return pasteText(text, submit: submit)

        case .secondaryAction(let actionName):
            var namesRef: CFArray?
            guard AXUIElementCopyActionNames(entry.element, &namesRef) == .success,
                  let available = namesRef as? [String],
                  available.contains(actionName) else {
                return .refused(reason: "Element #\(id) does not expose secondary action '\(actionName)'.")
            }
            let err = AXUIElementPerformAction(entry.element, actionName as CFString)
            if err == .success {
                return .verified(detail: "Performed \(actionName) on #\(id) (\(entry.snapshot.shortRole) \"\(entry.snapshot.label)\").")
            }
            return .refused(reason: "Accessibility action '\(actionName)' failed on #\(id) (error \(err.rawValue)).")
        }
    }

    public func cropInspectRegion(imagePath: String, x: Int, y: Int, w: Int, h: Int) -> String? {
        guard w > 0, h > 0 else { return nil }
        return autoreleasepool {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: imagePath)),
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
    }

    /// Bounded poll for `AXWebArea` readiness on Chromium/Safari/Firefox windows (max 1.5s, 20ms step).
    /// Returns immediately if the window already has content or is a non-web utility window.
    private func waitForBrowserWebAreaIfNeeded(root: AXUIElement, window: AXUIElement, bundleID: String?) {
        guard Self.shouldSearchForWebArea(bundleIdentifier: bundleID) else { return }
        if Self.containsAXWebArea(in: window, depth: 0, maxDepth: 6) {
            return
        }
        let deadline = CFAbsoluteTimeGetCurrent() + 1.5
        while CFAbsoluteTimeGetCurrent() < deadline {
            usleep(20_000)
            if Self.containsAXWebArea(in: window, depth: 0, maxDepth: 6) {
                return
            }
        }
    }

    private static func containsAXWebArea(in element: AXUIElement, depth: Int, maxDepth: Int) -> Bool {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXWebArea" {
            return true
        }
        guard depth < maxDepth,
              let children = copyArrayAttribute(element, attribute: kAXChildrenAttribute as CFString) else {
            return false
        }
        for child in children.prefix(24) {
            if containsAXWebArea(in: child, depth: depth + 1, maxDepth: maxDepth) {
                return true
            }
        }
        return false
    }

    /// Walks `kAXMenuBarAttribute` strictly via Accessibility and performs `kAXPressAction`
    /// on the matching menu item WITHOUT activating the app or moving the cursor.
    public func invokeMenu(pid: pid_t, menuPath: [String]) -> VerifiedActionOutcome {
        let permit = liveInputFence.currentPermit()
        guard liveInputFence.allows(permit) else {
            return .refused(reason: "Input stopped before menu invocation.")
        }
        guard isAccessibilityTrusted else {
            return .refused(reason: "Accessibility permission is not granted for FreeJump.app.")
        }
        guard menuPath.count >= 2, menuPath.count <= 4,
              menuPath.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return .refused(reason: "menu_path must contain 2 to 4 non-empty segments (e.g. [\"File\", \"Save\"]).")
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            let name = app.localizedName ?? app.bundleIdentifier ?? ""
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: name) {
                return .refused(reason: "Refused to invoke menu on blocked app: \(name).")
            }
        }
        let appAX = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(appAX, 1.0)
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appAX, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBarObj = menuBarRef else {
            return .refused(reason: "Could not access menu bar for pid \(pid).")
        }
        let menuBar = menuBarObj as! AXUIElement
        var currentContainer: AXUIElement = menuBar

        for (index, rawSegment) in menuPath.enumerated() {
            let targetTitle = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isLeaf = (index == menuPath.count - 1)
            guard let children = Self.copyArrayAttribute(currentContainer, attribute: kAXChildrenAttribute as CFString) else {
                return .refused(reason: "Menu level '\(rawSegment)' has no accessible items.")
            }
            var matched: AXUIElement? = nil
            for child in children {
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    if title == targetTitle || title.hasPrefix(targetTitle + "…") || title.hasPrefix(targetTitle + "...") {
                        matched = child
                        break
                    }
                }
            }
            guard let found = matched else {
                return .refused(reason: "Menu item '\(rawSegment)' not found.")
            }
            if isLeaf {
                var enabledRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(found, kAXEnabledAttribute as CFString, &enabledRef) == .success,
                   let enabled = enabledRef as? Bool, !enabled {
                    return .refused(reason: "Menu item '\(rawSegment)' is disabled.")
                }
                guard liveInputFence.allows(permit) else {
                    return .refused(reason: "Input stopped before pressing menu item.")
                }
                var pressErr: AXError = .failure
                let dispatched = liveInputFence.dispatch(permit) {
                    pressErr = AXUIElementPerformAction(found, kAXPressAction as CFString)
                }
                guard dispatched else {
                    return .refused(reason: "Input stopped before pressing menu item.")
                }
                guard pressErr == .success else {
                    return .uncertain(reason: "AXPress on menu '\(menuPath.joined(separator: " → "))' returned error \(pressErr.rawValue).")
                }
                return .verified(detail: "Invoked menu \(menuPath.joined(separator: " → ")) in background.")
            } else {
                // Descend into child AXMenu of the AXMenuBarItem / submenu item.
                guard let subChildren = Self.copyArrayAttribute(found, attribute: kAXChildrenAttribute as CFString),
                      let subMenu = subChildren.first else {
                    return .refused(reason: "Submenu '\(rawSegment)' is unavailable.")
                }
                currentContainer = subMenu
            }
        }
        return .refused(reason: "Menu path could not be resolved.")
    }

    /// Structurally detects macOS permission/consent dialogs carrying negative buttons like
    /// "Don't Allow", "Deny", or "Không cho phép". NEVER auto-clicks Allow — returns metadata
    /// so the agent can pause and hand control to the human via HumanHandoffBar.
    public func detectBlockingConsentDialog() -> (ownerApp: String, dialogTitle: String)? {
        guard isAccessibilityTrusted else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let agentScreen = AgentScreenManager.shared.activeSnapshot()
        let trackedAgentPIDs = agentScreen != nil ? AgentScreenManager.shared.trackedAgentPIDs() : []
        let denyTokens = ["don't allow", "dont allow", "deny", "không cho phép", "từ chối"]
        let candidatePIDs = NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated, app.processIdentifier != ownPID else { return false }
            if agentScreen != nil {
                return trackedAgentPIDs.contains(app.processIdentifier)
            }
            let bid = (app.bundleIdentifier ?? "").lowercased()
            let name = (app.localizedName ?? "").lowercased()
            return bid.contains("user.notification")
                || bid.contains("coreServicesuiagent".lowercased())
                || bid.contains("securityagent")
                || bid.contains("tcc")
                || name.contains("usernotification")
                || app.isActive
        }
        for app in candidatePIDs {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            _ = AXUIElementSetMessagingTimeout(root, 0.15)
            guard let windows = Self.copyArrayAttribute(root, attribute: kAXWindowsAttribute as CFString) else {
                continue
            }
            for win in windows.prefix(6) {
                if let agentScreen {
                    var posRef: CFTypeRef?
                    var szRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
                       AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &szRef) == .success,
                       let pv = posRef, let sv = szRef,
                       CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() {
                        var pt = CGPoint.zero
                        var sz = CGSize.zero
                        if AXValueGetValue(pv as! AXValue, .cgPoint, &pt),
                           AXValueGetValue(sv as! AXValue, .cgSize, &sz),
                           !agentScreen.bounds.contains(CGPoint(x: pt.x + sz.width / 2, y: pt.y + sz.height / 2)) {
                            continue
                        }
                    }
                }
                var subRef: CFTypeRef?
                var roleRef: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subRef)
                _ = AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &roleRef)
                let sub = (subRef as? String) ?? ""
                let role = (roleRef as? String) ?? ""
                guard sub == "AXDialog" || sub == "AXSystemDialog" || role == "AXSheet" else { continue }
                if Self.windowContainsButton(matching: denyTokens, in: win, depth: 0, maxDepth: 4) {
                    var titleRef: CFTypeRef?
                    _ = AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef)
                    let title = ElementTextHygiene.clean(titleRef as? String, maxLength: 100)
                    let owner = app.localizedName ?? app.bundleIdentifier ?? "macOS"
                    return (ownerApp: owner, dialogTitle: title.isEmpty ? "Permission dialog" : title)
                }
            }
        }
        return nil
    }

    private static func windowContainsButton(matching tokens: [String], in root: AXUIElement, depth: Int, maxDepth: Int) -> Bool {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXButton" {
            var titleRef: CFTypeRef?
            var descRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(root, kAXTitleAttribute as CFString, &titleRef)
            _ = AXUIElementCopyAttributeValue(root, kAXDescriptionAttribute as CFString, &descRef)
            let label = ((titleRef as? String) ?? (descRef as? String) ?? "").lowercased()
            if tokens.contains(where: { label.contains($0) }) {
                return true
            }
        }
        guard depth < maxDepth,
              let children = copyArrayAttribute(root, attribute: kAXChildrenAttribute as CFString) else {
            return false
        }
        for child in children.prefix(30) {
            if windowContainsButton(matching: tokens, in: child, depth: depth + 1, maxDepth: maxDepth) {
                return true
            }
        }
        return false
    }

    /// Fuses Apple Vision OCR regions into `elements` and draws crisp Set-of-Mark `#N` labels
    /// onto a 1080p-bounded high-clarity JPEG (quality 0.85).
    public func fuseOCRAndAnnotate(
        capture: ScreenCaptureResult,
        elements: [ActionableElement]
    ) -> (jpegBase64: String, fusedElements: [ActionableElement])? {
        return autoreleasepool {
            guard let data = Data(base64Encoded: capture.jpegBase64),
                  let nsImage = NSImage(data: data),
                  let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return nil
            }
            let regions = VisionElementFusion.recognizeRegions(in: cgImage, mapping: capture.mapping)
            let fused = VisionElementFusion.fuse(ocrRegions: regions, into: elements)
            let annotated = SetOfMarkAnnotator.annotate(cgImage: cgImage, elements: fused, mapping: capture.mapping)
            guard let jpeg = SetOfMarkAnnotator.encodeHighClarityJPEG(cgImage: annotated, quality: SetOfMarkAnnotator.defaultJPEGQuality) else {
                return nil
            }
            return (jpegBase64: jpeg.base64EncodedString(), fusedElements: fused)
        }
    }

    private static func copyArrayAttribute(_ element: AXUIElement, attribute: CFString) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success,
              let arr = ref as? [AXUIElement] else {
            return nil
        }
        return arr
    }

    private static func selectDisplay(
        from displays: [SCDisplay],
        windows: [SCWindow],
        frontmostPID: pid_t?,
        cursor: (x: Double, y: Double)?
    ) -> SCDisplay? {
        guard !displays.isEmpty else { return nil }
        if displays.count == 1 { return displays[0] }
        if let frontmostPID,
           let frontWin = windows.first(where: {
               $0.owningApplication?.processID == frontmostPID &&
               $0.isOnScreen && $0.windowLayer == 0 &&
               $0.frame.width > 50 && $0.frame.height > 50
           }) {
            let center = CGPoint(x: frontWin.frame.midX, y: frontWin.frame.midY)
            if let match = displays.first(where: { CGDisplayBounds($0.displayID).contains(center) }) {
                return match
            }
        }
        if let cursor {
            let pt = CGPoint(x: cursor.x, y: cursor.y)
            if let match = displays.first(where: { CGDisplayBounds($0.displayID).contains(pt) }) {
                return match
            }
        }
        return displays.first
    }

    private static func captureFramesMatch(_ frame: CGRect, _ expected: AgentPresenceRect) -> Bool {
        abs(frame.minX - expected.x) <= 2 && abs(frame.minY - expected.y) <= 2 &&
            abs(frame.width - expected.width) <= 2 && abs(frame.height - expected.height) <= 2
    }

    private static func captureAXWindow(pid: pid_t, frame: CGRect, title: String?) -> AXUIElement? {
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.15)
        var refs: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &refs) == .success,
              let windows = refs as? [AXUIElement] else { return nil }
        let matches = windows.filter { window in
            var axTitle: CFTypeRef?
            var position: CFTypeRef?
            var size: CFTypeRef?
            if let title, !title.isEmpty {
                guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &axTitle) == .success,
                      axTitle as? String == title else { return false }
            }
            guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size, CFGetTypeID(position) == AXValueGetTypeID(),
                  CFGetTypeID(size) == AXValueGetTypeID() else { return false }
            var point = CGPoint.zero
            var dimensions = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return false }
            return captureFramesMatch(frame, AgentPresenceRect(x: point.x, y: point.y,
                                                               width: dimensions.width, height: dimensions.height))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func visibleSecureFieldRects(isTrusted: Bool) -> [CGRect] {
        guard isTrusted, let app = NSWorkspace.shared.frontmostApplication else { return [] }
        let appName = app.localizedName ?? app.bundleIdentifier ?? ""
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) {
            return []
        }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return []
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXUIElementSetMessagingTimeout(root, 0.12)
        var targetRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &targetRef) != .success || targetRef == nil {
            _ = AXUIElementCopyAttributeValue(root, kAXMainWindowAttribute as CFString, &targetRef)
        }
        guard let focused = targetRef,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return []
        }
        return secureFieldRects(in: focused as! AXUIElement, requireComplete: false) ?? []
    }

    private static func secureFieldRects(in window: AXUIElement, requireComplete: Bool) -> [CGRect]? {
        let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray
        var queue: [AXUIElement] = [window]
        var seen = 0
        var rects: [CGRect] = []
        while !queue.isEmpty && seen < 350 {
            let el = queue.removeFirst()
            seen += 1
            var valsRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &valsRef) == .success,
                  let arr = valsRef as? [AnyObject], arr.count == 5 else {
                if requireComplete { return nil }
                continue
            }
            let role = (arr[0] as? String) ?? ""
            let subrole = (arr[1] as? String) ?? ""
            if subrole == kAXSecureTextFieldSubrole || role == kAXSecureTextFieldSubrole {
                var pt = CGPoint.zero
                var sz = CGSize.zero
                guard CFGetTypeID(arr[2]) == AXValueGetTypeID(), CFGetTypeID(arr[3]) == AXValueGetTypeID(),
                      AXValueGetValue(arr[2] as! AXValue, .cgPoint, &pt),
                      AXValueGetValue(arr[3] as! AXValue, .cgSize, &sz) else {
                    if requireComplete { return nil }
                    continue
                }
                if sz.width > 0 && sz.height > 0 { rects.append(CGRect(origin: pt, size: sz)) }
                continue
            }
            if let children = arr[4] as? [AXUIElement] {
                queue.append(contentsOf: children)
            }
        }
        return requireComplete && !queue.isEmpty ? nil : rects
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
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleID, appName: ownerName) {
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
