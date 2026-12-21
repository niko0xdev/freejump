import AppKit
import ApplicationServices
import Foundation

/// Public, opaque representation of a scoped window.
/// Never exposes native handles, AXUIElements, or PIDs outside the app process.
public struct ScopedWindowInfo: Identifiable, Codable, Equatable, Sendable {
    public var id: String { windowRef }
    public let windowRef: String
    public let appName: String
    public let title: String
    public let displayLabel: String

    public init(windowRef: String, appName: String, title: String, displayLabel: String? = nil) {
        self.windowRef = windowRef
        self.appName = appName
        self.title = title
        self.displayLabel = displayLabel ?? (title.isEmpty ? appName : "\(appName) — \(title)")
    }
}

/// Process-internal identity for a window (never serialized or sent to agents/routers).
public struct NativeWindowIdentity: Equatable, Hashable, Sendable {
    public let pid: pid_t
    public let launchDate: Date
    public let windowIndexFallback: Int
    public let appName: String
    public let title: String
    public let bundleIdentifier: String?

    public init(
        pid: pid_t,
        launchDate: Date,
        windowIndexFallback: Int = 0,
        appName: String,
        title: String,
        bundleIdentifier: String? = nil
    ) {
        self.pid = pid
        self.launchDate = launchDate
        self.windowIndexFallback = windowIndexFallback
        self.appName = appName
        self.title = title
        self.bundleIdentifier = bundleIdentifier
    }
}

public struct AXSnapshotLimits: Equatable, Sendable {
    public let maxDepth: Int
    public let maxNodes: Int
    public let maxTextLength: Int
    public let snapshotTTLSeconds: TimeInterval

    public static let `default` = AXSnapshotLimits(
        maxDepth: 6,
        maxNodes: 200,
        maxTextLength: 512,
        snapshotTTLSeconds: 60
    )

    public init(maxDepth: Int = 6, maxNodes: Int = 200, maxTextLength: Int = 512, snapshotTTLSeconds: TimeInterval = 60) {
        self.maxDepth = max(1, min(maxDepth, 16))
        self.maxNodes = max(1, min(maxNodes, 1000))
        self.maxTextLength = max(16, min(maxTextLength, 4096))
        self.snapshotTTLSeconds = max(1, min(snapshotTTLSeconds, 300))
    }
}

public struct AXSnapshotNode: Codable, Equatable, Sendable {
    public let elementRef: String
    public let role: String
    public let subrole: String?
    public let label: String
    public let value: String?
    public let isEnabled: Bool
    public let isSecure: Bool
    public let isSettable: Bool
    public let actions: [String]
    public let depth: Int
    public let frame: AgentPresenceRect?

    public init(
        elementRef: String,
        role: String,
        subrole: String? = nil,
        label: String,
        value: String?,
        isEnabled: Bool,
        isSecure: Bool,
        isSettable: Bool,
        actions: [String],
        depth: Int,
        frame: AgentPresenceRect? = nil
    ) {
        self.elementRef = elementRef
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = value
        self.isEnabled = isEnabled
        self.isSecure = isSecure
        self.isSettable = isSettable
        self.actions = actions
        self.depth = depth
        self.frame = frame
    }
}

public struct WindowSnapshot: Codable, Equatable, Sendable {
    public let snapshotID: String
    public let windowRef: String
    public let appName: String
    public let title: String
    public let nodes: [AXSnapshotNode]
    public let truncated: Bool

    public init(snapshotID: String, windowRef: String, appName: String, title: String, nodes: [AXSnapshotNode], truncated: Bool) {
        self.snapshotID = snapshotID
        self.windowRef = windowRef
        self.appName = appName
        self.title = title
        self.nodes = nodes
        self.truncated = truncated
    }
}

public enum WindowScopeError: String, Error, Equatable, Sendable {
    case accessibilityDenied = "accessibility_denied"
    case windowNotInScope = "window_not_in_scope"
    case windowClosedOrChanged = "window_closed_or_changed"
    case staleElementRef = "stale_element_ref"
    case secureFieldForbidden = "secure_field_forbidden"
    case snapshotUnavailable = "snapshot_unavailable"
}

public struct RawAXElementEntry: Sendable {
    public let localHandle: UUID
    public let role: String
    public let subrole: String?
    public let label: String
    public let value: String?
    public let isEnabled: Bool
    public let isSecure: Bool
    public let isSettable: Bool
    public let actions: [String]
    public let depth: Int
    public let frame: AgentPresenceRect?

    public init(
        localHandle: UUID = UUID(),
        role: String,
        subrole: String? = nil,
        label: String,
        value: String?,
        isEnabled: Bool = true,
        isSecure: Bool = false,
        isSettable: Bool = false,
        actions: [String] = [],
        depth: Int = 0,
        frame: AgentPresenceRect? = nil
    ) {
        self.localHandle = localHandle
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = value
        self.isEnabled = isEnabled
        self.isSecure = isSecure
        self.isSettable = isSettable
        self.actions = actions
        self.depth = depth
        self.frame = frame
    }
}

public protocol WindowScopeDriver: AnyObject {
    /// Checks AXIsProcessTrusted() without ever prompting the user.
    var isTrusted: Bool { get }
    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)]
    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool
    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)?
    func windowFrame(_ token: UUID, matching identity: NativeWindowIdentity) -> AgentPresenceRect?
    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome
}

public extension WindowScopeDriver {
    func windowFrame(_ token: UUID, matching identity: NativeWindowIdentity) -> AgentPresenceRect? { nil }
    func availableWindows(includingOffScreenForAppNames: Set<String>) -> [(token: UUID, identity: NativeWindowIdentity)] {
        availableWindows()
    }
}

/// Manages session-scoped windows for any macOS app via Accessibility.
/// Enforces opaque refs, duplicate-title disambiguation, expiration, secure-field exclusion,
/// and strict permission checks without ever auto-prompting.
public final class WindowScopeManager: @unchecked Sendable {
    private let lock = NSLock()
    private let driver: any WindowScopeDriver
    private let limits: AXSnapshotLimits
    private let nowProvider: () -> Date
    private let allowedAppNames: Set<String>?
    public let ownerWorkerID: String?

    private var listedByRef: [String: (token: UUID, identity: NativeWindowIdentity, info: ScopedWindowInfo)] = [:]
    private var selectedRefs: [String] = []

    private struct SnapshotRecord {
        let id: String
        let windowRef: String
        let expiry: Date
        let elementsByRef: [String: (handle: UUID, node: AXSnapshotNode)]
    }

    private var latestSnapshots: [String: SnapshotRecord] = [:]
    private var refToSnapshot: [String: String] = [:]

    public convenience init(
        limits: AXSnapshotLimits = .default,
        allowedAppNames: Set<String>? = nil,
        ownerWorkerID: String? = nil
    ) {
        self.init(
            driver: LiveAXWindowDriver(),
            limits: limits,
            allowedAppNames: allowedAppNames,
            ownerWorkerID: ownerWorkerID
        )
    }

    public init(
        driver: any WindowScopeDriver,
        limits: AXSnapshotLimits = .default,
        nowProvider: @escaping () -> Date = { Date() },
        allowedAppNames: Set<String>? = nil,
        ownerWorkerID: String? = nil
    ) {
        self.driver = driver
        self.limits = limits
        self.nowProvider = nowProvider
        self.allowedAppNames = allowedAppNames.map { Set($0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }) }
        self.ownerWorkerID = ownerWorkerID
    }

    public static let defaultBlockedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.bitwarden.desktop",
        "com.apple.securityagent",
        "com.apple.SecurityAgent",
        "com.apple.coreservicesuiagent",
        "com.apple.coreservices.uiagent",
        "com.apple.CoreServicesUIAgent",
        "com.apple.localauthentication.uiagent",
        "com.apple.LocalAuthentication.UIAgent",
        "com.apple.usernotificationcenter",
        "com.apple.UserNotificationCenter"
    ]

    public static let defaultBlockedAppNames: [String] = [
        "1Password",
        "Keychain Access",
        "Passwords",
        "Bitwarden",
        "SecurityAgent",
        "CoreServicesUIAgent",
        "LocalAuthenticationUIAgent",
        "Notification Center"
    ]

    public static func isBlockedApp(bundleIdentifier: String?, appName: String) -> Bool {
        if let bid = bundleIdentifier {
            if defaultBlockedBundleIDs.contains(bid) || defaultBlockedBundleIDs.contains(bid.lowercased()) {
                return true
            }
        }
        return defaultBlockedAppNames.contains { $0.caseInsensitiveCompare(appName) == .orderedSame }
    }

    public static func isBlockedByPolicyOrDefault(bundleIdentifier: String?, appName: String) -> Bool {
        AppTrustPolicyStore.shared.isBlocked(bundleIdentifier: bundleIdentifier, appName: appName)
    }

    public var isTrusted: Bool { driver.isTrusted }

    /// Lists all discoverable windows across running apps (for the native UI picker only).
    /// Secure password-manager apps are never offered.
    public func refreshAvailableWindows() -> [ScopedWindowInfo] {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted else {
            listedByRef = [:]
            selectedRefs = []
            latestSnapshots = [:]
            refToSnapshot = [:]
            return []
        }

        let discovered = driver.availableWindows(includingOffScreenForAppNames: allowedAppNames ?? []).filter {
            if Self.isBlockedByPolicyOrDefault(bundleIdentifier: $0.identity.bundleIdentifier, appName: $0.identity.appName) {
                return false
            }
            if let allowed = allowedAppNames {
                let nameMatch = allowed.contains($0.identity.appName.lowercased())
                let bundleMatch = $0.identity.bundleIdentifier.map { allowed.contains($0.lowercased()) } ?? false
                return nameMatch || bundleMatch
            }
            return true
        }
        // Disambiguate duplicate (appName, title) pairs so users can distinguish two identically titled windows.
        var titleCounts: [String: Int] = [:]
        for item in discovered {
            let key = "\(item.identity.appName)|\(item.identity.title)"
            titleCounts[key, default: 0] += 1
        }
        var seenCounts: [String: Int] = [:]
        var nextListed: [String: (token: UUID, identity: NativeWindowIdentity, info: ScopedWindowInfo)] = [:]
        var infos: [ScopedWindowInfo] = []

        for item in discovered {
            let key = "\(item.identity.appName)|\(item.identity.title)"
            let index = (seenCounts[key] ?? 0) + 1
            seenCounts[key] = index
            let base = item.identity.title.isEmpty ? item.identity.appName : "\(item.identity.appName) — \(item.identity.title)"
            let label = (titleCounts[key] ?? 1) > 1 ? "\(base) (#\(index))" : base
            let ref = "win_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
            let info = ScopedWindowInfo(windowRef: String(ref), appName: item.identity.appName, title: item.identity.title, displayLabel: label)
            nextListed[info.windowRef] = (token: item.token, identity: item.identity, info: info)
            infos.append(info)
        }

        listedByRef = nextListed
        selectedRefs = []
        latestSnapshots = [:]
        refToSnapshot = [:]
        return infos
    }

    public func setScopedWindows(_ windowRefs: [String]) {
        lock.lock()
        defer { lock.unlock() }
        selectedRefs = windowRefs.filter { listedByRef[$0] != nil }
        latestSnapshots = [:]
        refToSnapshot = [:]
    }

    /// Lazily refreshes and auto-scopes all non-blocked visible windows when no explicit scope exists.
    public func ensureAutoScopeIfEmpty() -> [ScopedWindowInfo] {
        let existing = scopedWindows()
        if !existing.isEmpty { return existing }
        let discovered = refreshAvailableWindows()
        setScopedWindows(discovered.map(\.windowRef))
        return discovered
    }

    public func pidForScopedWindow(_ windowRef: String) -> pid_t? {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted, selectedRefs.contains(windowRef), let entry = listedByRef[windowRef] else {
            return nil
        }
        return entry.identity.pid
    }

    public func scopedWindows() -> [ScopedWindowInfo] {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted else {
            selectedRefs = []
            return []
        }
        var valid: [ScopedWindowInfo] = []
        var keptRefs: [String] = []
        for ref in selectedRefs {
            guard let entry = listedByRef[ref],
                  driver.isWindowValid(entry.token, matching: entry.identity) else {
                continue
            }
            keptRefs.append(ref)
            valid.append(entry.info)
        }
        selectedRefs = keptRefs
        return valid
    }

    public func invalidateAllSnapshots() {
        lock.lock()
        defer { lock.unlock() }
        latestSnapshots = [:]
        refToSnapshot = [:]
    }

    public func clearScope() {
        lock.lock()
        defer { lock.unlock() }
        selectedRefs = []
        latestSnapshots = [:]
        refToSnapshot = [:]
    }

    public func readWindow(windowRef: String) throws -> WindowSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted else { throw WindowScopeError.accessibilityDenied }
        guard selectedRefs.contains(windowRef), let entry = listedByRef[windowRef] else {
            throw WindowScopeError.windowNotInScope
        }
        guard driver.isWindowValid(entry.token, matching: entry.identity) else {
            selectedRefs.removeAll { $0 == windowRef }
            throw WindowScopeError.windowClosedOrChanged
        }
        guard let raw = driver.snapshotWindow(entry.token, matching: entry.identity, limits: limits) else {
            throw WindowScopeError.snapshotUnavailable
        }

        // Expire old snapshot refs for this window so stale refs can never be reused.
        if let old = latestSnapshots.removeValue(forKey: windowRef) {
            for oldRef in old.elementsByRef.keys {
                refToSnapshot.removeValue(forKey: oldRef)
            }
        }

        let snapID = "snap_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        var nodes: [AXSnapshotNode] = []
        var map: [String: (handle: UUID, node: AXSnapshotNode)] = [:]

        for item in raw.nodes.prefix(limits.maxNodes) {
            let elRef = "el_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
            let isSecure = item.isSecure || item.role == kAXSecureTextFieldSubrole || item.subrole == kAXSecureTextFieldSubrole
            let redactedValue: String? = isSecure ? nil : item.value.map { String($0.prefix(limits.maxTextLength)) }
            let safeLabel = String(item.label.prefix(limits.maxTextLength))
            let node = AXSnapshotNode(
                elementRef: String(elRef),
                role: item.role,
                subrole: item.subrole,
                label: safeLabel,
                value: redactedValue,
                isEnabled: item.isEnabled,
                isSecure: isSecure,
                isSettable: isSecure ? false : item.isSettable,
                actions: isSecure ? [] : item.actions,
                depth: min(item.depth, limits.maxDepth),
                frame: isSecure ? nil : item.frame?.clamped()
            )
            nodes.append(node)
            map[node.elementRef] = (handle: item.localHandle, node: node)
            refToSnapshot[node.elementRef] = windowRef
        }

        let record = SnapshotRecord(
            id: String(snapID),
            windowRef: windowRef,
            expiry: nowProvider().addingTimeInterval(limits.snapshotTTLSeconds),
            elementsByRef: map
        )
        latestSnapshots[windowRef] = record
        return WindowSnapshot(
            snapshotID: record.id,
            windowRef: windowRef,
            appName: entry.info.appName,
            title: entry.info.title,
            nodes: nodes,
            truncated: raw.truncated || raw.nodes.count > limits.maxNodes
        )
    }

    public struct ResolvedWindowTarget: Sendable {
        public let windowRef: String
        public let token: UUID
        public let identity: NativeWindowIdentity
        public let info: ScopedWindowInfo
        public let windowFrame: AgentPresenceRect?

        public init(
            windowRef: String,
            token: UUID,
            identity: NativeWindowIdentity,
            info: ScopedWindowInfo,
            windowFrame: AgentPresenceRect? = nil
        ) {
            self.windowRef = windowRef
            self.token = token
            self.identity = identity
            self.info = info
            self.windowFrame = windowFrame
        }
    }

    public struct ResolvedElementTarget: Sendable {
        public let window: ResolvedWindowTarget
        public let elementRef: String
        public let elementHandle: UUID
        public let node: AXSnapshotNode
    }

    public func windowFrame(windowRef: String) -> AgentPresenceRect? {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted, selectedRefs.contains(windowRef), let entry = listedByRef[windowRef] else {
            return nil
        }
        guard driver.isWindowValid(entry.token, matching: entry.identity) else {
            return nil
        }
        return driver.windowFrame(entry.token, matching: entry.identity)?.clamped()
    }

    public func resolveWindow(windowRef: String) throws -> ResolvedWindowTarget {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted else { throw WindowScopeError.accessibilityDenied }
        guard selectedRefs.contains(windowRef), let entry = listedByRef[windowRef] else {
            throw WindowScopeError.windowNotInScope
        }
        guard driver.isWindowValid(entry.token, matching: entry.identity) else {
            selectedRefs.removeAll { $0 == windowRef }
            throw WindowScopeError.windowClosedOrChanged
        }
        let frame = driver.windowFrame(entry.token, matching: entry.identity)?.clamped()
        return ResolvedWindowTarget(windowRef: windowRef, token: entry.token, identity: entry.identity, info: entry.info, windowFrame: frame)
    }

    public func resolveElement(elementRef: String, requireNonSecure: Bool = true) throws -> ResolvedElementTarget {
        lock.lock()
        defer { lock.unlock() }
        guard driver.isTrusted else { throw WindowScopeError.accessibilityDenied }
        guard let windowRef = refToSnapshot[elementRef],
              let snapshot = latestSnapshots[windowRef],
              nowProvider() < snapshot.expiry,
              let elEntry = snapshot.elementsByRef[elementRef] else {
            throw WindowScopeError.staleElementRef
        }
        if requireNonSecure && elEntry.node.isSecure {
            throw WindowScopeError.secureFieldForbidden
        }
        guard selectedRefs.contains(windowRef), let winEntry = listedByRef[windowRef] else {
            throw WindowScopeError.windowNotInScope
        }
        guard driver.isWindowValid(winEntry.token, matching: winEntry.identity) else {
            selectedRefs.removeAll { $0 == windowRef }
            throw WindowScopeError.windowClosedOrChanged
        }
        let winFrame = driver.windowFrame(winEntry.token, matching: winEntry.identity)?.clamped()
        return ResolvedElementTarget(
            window: ResolvedWindowTarget(windowRef: windowRef, token: winEntry.token, identity: winEntry.identity, info: winEntry.info, windowFrame: winFrame),
            elementRef: elementRef,
            elementHandle: elEntry.handle,
            node: elEntry.node
        )
    }

    func executePress(target: ResolvedElementTarget) -> VerifiedActionOutcome {
        guard driver.isTrusted, driver.isWindowValid(target.window.token, matching: target.window.identity) else {
            return .refused(reason: "Target window or Accessibility permission is no longer valid.")
        }
        return driver.performPress(windowToken: target.window.token, elementHandle: target.elementHandle)
    }

    func executeSetValue(target: ResolvedElementTarget, text: String) -> VerifiedActionOutcome {
        guard !target.node.isSecure else {
            return .refused(reason: "Cannot set value on a secure text field.")
        }
        guard driver.isTrusted, driver.isWindowValid(target.window.token, matching: target.window.identity) else {
            return .refused(reason: "Target window or Accessibility permission is no longer valid.")
        }
        return driver.performSetValue(windowToken: target.window.token, elementHandle: target.elementHandle, text: text)
    }

    func executeFocusWindow(target: ResolvedWindowTarget) -> VerifiedActionOutcome {
        guard driver.isTrusted, driver.isWindowValid(target.token, matching: target.identity) else {
            return .refused(reason: "Target window or Accessibility permission is no longer valid.")
        }
        return driver.performFocusWindow(windowToken: target.token, matching: target.identity)
    }
}

/// Real macOS Accessibility driver. Never prompts for permission.
public final class LiveAXWindowDriver: WindowScopeDriver {
    private var windowElements: [UUID: AXUIElement] = [:]
    private var elementHandles: [UUID: AXUIElement] = [:]

    public init() {}

    public var isTrusted: Bool { AXIsProcessTrusted() }

    public func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] {
        availableWindows(includingOffScreenForAppNames: [])
    }

    /// Discovers running windows across macOS. When `includingOffScreenForAppNames` is non-empty
    /// (used for parallel workers with explicit `assignedApps`), relaxes `optionOnScreenOnly`
    /// and raises AX timeout to `0.35 s` only for those explicitly requested apps.
    public func availableWindows(includingOffScreenForAppNames targetAppNames: Set<String>) -> [(token: UUID, identity: NativeWindowIdentity)] {
        windowElements = [:]
        elementHandles = [:]
        guard isTrusted else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let lowerTargets = Set(targetAppNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var results: [(token: UUID, identity: NativeWindowIdentity)] = []

        // Fast pre-filter (<2ms) using WindowServer metadata before making any AX Mach IPC calls.
        var visibleStandardPIDs: Set<pid_t> = []
        if let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for row in rows {
                let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
                let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
                if layer == 0 && alpha > 0,
                   let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value {
                    visibleStandardPIDs.insert(pid)
                }
            }
        }

        let winAttrs = [kAXRoleAttribute, kAXTitleAttribute]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != ownPID {
            let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
            // Skip blocked password managers and user-blocked apps BEFORE touching AX IPC.
            if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: app.bundleIdentifier, appName: appName) {
                continue
            }
            let isExplicitTarget = lowerTargets.contains(appName.lowercased())
                || (app.bundleIdentifier.map { lowerTargets.contains($0.lowercased()) } ?? false)
            if !isExplicitTarget && !visibleStandardPIDs.isEmpty && !visibleStandardPIDs.contains(app.processIdentifier) {
                continue
            }
            guard let launchDate = app.launchDate ?? Self.kernelStartDate(pid: app.processIdentifier) else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            let timeout: Float = isExplicitTarget ? 0.35 : 0.10
            guard AXUIElementSetMessagingTimeout(root, timeout) == .success,
                  let windows = copyAttr(root, kAXWindowsAttribute) as? [AXUIElement] else {
                continue
            }
            for (idx, win) in windows.prefix(30).enumerated() {
                let attrs = copyMultipleAttrs(win, winAttrs)
                guard (attrs[kAXRoleAttribute] as? String) == kAXWindowRole else { continue }
                let title = (attrs[kAXTitleAttribute] as? String) ?? ""
                let token = UUID()
                windowElements[token] = win
                results.append((
                    token: token,
                    identity: NativeWindowIdentity(
                        pid: app.processIdentifier,
                        launchDate: launchDate,
                        windowIndexFallback: idx,
                        appName: appName,
                        title: title,
                        bundleIdentifier: app.bundleIdentifier
                    )
                ))
            }
        }
        return results
    }

    public func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool {
        guard isTrusted,
              let win = windowElements[token],
              let app = NSRunningApplication(processIdentifier: identity.pid),
              !app.isTerminated,
              (app.launchDate ?? Self.kernelStartDate(pid: identity.pid)) == identity.launchDate else {
            return false
        }
        let root = AXUIElementCreateApplication(identity.pid)
        guard AXUIElementSetMessagingTimeout(root, 0.2) == .success,
              let windows = copyAttr(root, kAXWindowsAttribute) as? [AXUIElement] else {
            return false
        }
        return windows.contains { CFEqual($0, win) }
    }

    private static let containerOnlyRoles: Set<String> = [
        "AXWindow",
        "AXGroup",
        "AXScrollArea",
        "AXSplitGroup",
        "AXToolbar",
        "AXLayoutArea",
        "AXList",
        "AXOutline"
    ]

    public func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        guard isWindowValid(token, matching: identity), let rootWin = windowElements[token] else {
            return nil
        }
        _ = AXUIElementSetMessagingTimeout(rootWin, 0.25)
        var queue: [(el: AXUIElement, depth: Int)] = [(rootWin, 0)]
        var nodes: [RawAXElementEntry] = []
        var truncated = false
        let baseAttrs = [
            kAXRoleAttribute,
            kAXSubroleAttribute,
            kAXTitleAttribute,
            kAXDescriptionAttribute,
            kAXEnabledAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXChildrenAttribute
        ]

        while !queue.isEmpty {
            if nodes.count >= limits.maxNodes {
                truncated = true
                break
            }
            let (el, depth) = queue.removeFirst()
            let attrs = copyMultipleAttrs(el, baseAttrs)
            let role = (attrs[kAXRoleAttribute] as? String) ?? "AXUnknown"
            let subrole = attrs[kAXSubroleAttribute] as? String
            let isSecure = subrole == kAXSecureTextFieldSubrole
            let title = (attrs[kAXTitleAttribute] as? String) ?? ""
            let desc = (attrs[kAXDescriptionAttribute] as? String) ?? ""
            let label = !title.isEmpty ? title : desc
            let isEnabled = (attrs[kAXEnabledAttribute] as? Bool) ?? true

            let value: String?
            let isSettable: Bool
            if isSecure || Self.containerOnlyRoles.contains(role) {
                value = nil
                isSettable = false
            } else {
                value = copyAttr(el, kAXValueAttribute) as? String
                var settable = DarwinBoolean(false)
                isSettable = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
            }

            let actions: [String]
            if Self.containerOnlyRoles.contains(role) {
                actions = []
            } else {
                var actionNamesRef: CFArray?
                if AXUIElementCopyActionNames(el, &actionNamesRef) == .success,
                   let arr = actionNamesRef as? [String] {
                    actions = arr
                } else {
                    actions = []
                }
            }

            let parsedFrame: AgentPresenceRect?
            if isSecure {
                parsedFrame = nil
            } else if let posObj = attrs[kAXPositionAttribute],
                      let sizeObj = attrs[kAXSizeAttribute] {
                parsedFrame = Self.extractPresenceRect(posObj: posObj, sizeObj: sizeObj)
            } else {
                parsedFrame = nil
            }

            let handle = UUID()
            elementHandles[handle] = el
            nodes.append(RawAXElementEntry(
                localHandle: handle,
                role: role,
                subrole: subrole,
                label: label,
                value: value,
                isEnabled: isEnabled,
                isSecure: isSecure,
                isSettable: isSettable,
                actions: actions,
                depth: depth,
                frame: parsedFrame
            ))

            if depth < limits.maxDepth,
               let children = attrs[kAXChildrenAttribute] as? [AXUIElement] {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return (nodes, truncated)
    }

    public func windowFrame(_ token: UUID, matching identity: NativeWindowIdentity) -> AgentPresenceRect? {
        guard isTrusted,
              let win = windowElements[token] else {
            return nil
        }
        let attrs = copyMultipleAttrs(win, [kAXPositionAttribute, kAXSizeAttribute])
        guard let posObj = attrs[kAXPositionAttribute],
              let sizeObj = attrs[kAXSizeAttribute] else {
            return nil
        }
        return Self.extractPresenceRect(posObj: posObj, sizeObj: sizeObj)
    }

    private static func extractPresenceRect(posObj: CFTypeRef, sizeObj: CFTypeRef) -> AgentPresenceRect? {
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
        let rect = AgentPresenceRect(x: Double(pt.x), y: Double(pt.y), width: Double(sz.width), height: Double(sz.height))
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return rect.clamped()
    }

    public func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome {
        guard isTrusted, let el = elementHandles[elementHandle] else {
            return .refused(reason: "Element is no longer available.")
        }
        let err = AXUIElementPerformAction(el, kAXPressAction as CFString)
        if err == .success {
            return .verified(detail: "AXPress performed and acknowledged by target element.")
        }
        return .uncertain(reason: "AXPress returned status \(err.rawValue); verify the window state manually.")
    }

    public func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome {
        guard isTrusted, let el = elementHandles[elementHandle] else {
            return .refused(reason: "Element is no longer available.")
        }
        let subrole = copyAttr(el, kAXSubroleAttribute) as? String
        if subrole == kAXSecureTextFieldSubrole {
            return .refused(reason: "Refused to write to a secure text field.")
        }
        let err = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString)
        guard err == .success else {
            return .uncertain(reason: "AX set value returned status \(err.rawValue); no retry performed.")
        }
        guard let observed = copyAttr(el, kAXValueAttribute) as? String else {
            return .uncertain(reason: "Value was set, but read-back returned no string.")
        }
        if observed == text {
            return .verified(detail: "Value set and verified by AX read-back.")
        }
        return .uncertain(reason: "Read-back value did not exactly match requested text; no retry performed.")
    }

    public func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome {
        guard isWindowValid(windowToken, matching: identity),
              let win = windowElements[windowToken],
              let app = NSRunningApplication(processIdentifier: identity.pid) else {
            return .refused(reason: "Window is no longer valid.")
        }
        _ = app.activate()
        let err = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        if err != .success {
            return .uncertain(reason: "Raise action returned status \(err.rawValue).")
        }
        let root = AXUIElementCreateApplication(identity.pid)
        if let focused = copyAttr(root, kAXFocusedWindowAttribute),
           CFGetTypeID(focused) == AXUIElementGetTypeID(),
           CFEqual(focused, win) {
            return .verified(detail: "Window focused and verified by AX read-back.")
        }
        return .uncertain(reason: "Raise sent, but focused window could not be verified.")
    }

    private func copyAttr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Reads multiple Accessibility attributes in a single Mach IPC round-trip.
    private func copyMultipleAttrs(_ element: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
        var valuesRef: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &valuesRef)
        guard err == .success, let arr = valuesRef as? [AnyObject], arr.count == names.count else {
            // Fallback to individual reads if the target app rejects batched calls.
            var dict: [String: CFTypeRef] = [:]
            for name in names {
                if let val = copyAttr(element, name) {
                    dict[name] = val
                }
            }
            return dict
        }
        var dict: [String: CFTypeRef] = [:]
        for (idx, name) in names.enumerated() {
            let item = arr[idx] as CFTypeRef
            if CFGetTypeID(item) == AXValueGetTypeID(),
               AXValueGetType(item as! AXValue) == .axError {
                continue
            }
            dict[name] = item
        }
        return dict
    }

    /// Reads the process start timestamp from the kernel (`KERN_PROC_PID`) when
    /// `NSRunningApplication.launchDate` is nil (e.g., bare executables not launched via `.app`).
    private static func kernelStartDate(pid: pid_t) -> Date? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        let tv = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000.0)
    }
}
