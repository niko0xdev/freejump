import CoreGraphics
import Foundation

public struct ObservedUserInput: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case keyDown
        case mouseDown
        case mouseMove
        case mouseDrag
        case scroll
    }

    public let kind: Kind
    public let keyCode: UInt16?
    public let userData: Int64
    public let timestamp: TimeInterval
    public let x: Double?
    public let y: Double?
    public let displayID: CGDirectDisplayID?

    public init(
        kind: Kind,
        keyCode: UInt16? = nil,
        userData: Int64 = 0,
        timestamp: TimeInterval,
        x: Double? = nil,
        y: Double? = nil,
        displayID: CGDirectDisplayID? = nil
    ) {
        self.kind = kind
        self.keyCode = keyCode
        self.userData = userData
        self.timestamp = timestamp
        self.x = x
        self.y = y
        self.displayID = displayID
    }
}

public enum TakeoverDecision: Equatable, Sendable {
    case ignore
    case pauseForUserTakeover(reason: String)
    case emergencyKillAll
}

/// Pure, testable arbiter implementing FreeFall's "You stay in charge" rules:
/// - Ignores synthetic input tagged with `injectedEventTag`
/// - Esc × 2 within `0.65s` ALWAYS triggers `.emergencyKillAll`
/// - When controlling the main display, real mouse/keyboard pauses immediately
/// - When isolated on the virtual Agent Desktop, main-display user activity is ignored so you can keep working!
public struct UserInputArbiter: Sendable {
    public static let escapeKeyCode: UInt16 = 53
    public let injectedEventTag: Int64
    public let doubleEscapeWindowSeconds: TimeInterval
    public let pointerTolerancePt: Double
    public let pointerWindowSeconds: TimeInterval

    private var lastEscapeAt: TimeInterval?
    private var lastPointerPoint: (x: Double, y: Double)?
    private var accumulatedMovePt: Double = 0
    private var moveWindowStartedAt: TimeInterval?

    public init(
        injectedEventTag: Int64 = FreeJumpEventTag.userData,
        doubleEscapeWindowSeconds: TimeInterval = 0.65,
        pointerTolerancePt: Double = 28.0,
        pointerWindowSeconds: TimeInterval = 0.5
    ) {
        self.injectedEventTag = injectedEventTag
        self.doubleEscapeWindowSeconds = max(0.2, doubleEscapeWindowSeconds)
        self.pointerTolerancePt = max(5.0, pointerTolerancePt)
        self.pointerWindowSeconds = max(0.1, pointerWindowSeconds)
    }

    public mutating func reset() {
        lastEscapeAt = nil
        lastPointerPoint = nil
        accumulatedMovePt = 0
        moveWindowStartedAt = nil
    }

    public mutating func observe(
        _ input: ObservedUserInput,
        agentBusy: Bool,
        agentDisplayID: CGDirectDisplayID?,
        agentIsolatedOnVirtualDisplay: Bool
    ) -> TakeoverDecision {
        // Ignore FreeJump's own synthetic events unconditionally.
        if input.userData == injectedEventTag {
            return .ignore
        }

        // Esc × 2 always triggers emergency stop, even when isolated on Agent Desktop.
        if input.kind == .keyDown && input.keyCode == Self.escapeKeyCode {
            if let prev = lastEscapeAt, (input.timestamp - prev) <= doubleEscapeWindowSeconds && (input.timestamp - prev) >= 0 {
                lastEscapeAt = nil
                return .emergencyKillAll
            }
            lastEscapeAt = input.timestamp
            return .ignore
        }

        guard agentBusy else {
            accumulatedMovePt = 0
            lastPointerPoint = nil
            return .ignore
        }

        // When isolated on virtual Agent Desktop, protect user's freedom on their main display.
        if agentIsolatedOnVirtualDisplay {
            if let agentDisplayID, let inputDisplayID = input.displayID {
                if inputDisplayID != agentDisplayID {
                    return .ignore
                }
            } else {
                // Unknown display or main-display keyboard input while isolated: don't interrupt user!
                return .ignore
            }
        }

        switch input.kind {
        case .mouseDown:
            return .pauseForUserTakeover(reason: "mouse click")
        case .mouseDrag:
            return .pauseForUserTakeover(reason: "mouse drag")
        case .scroll:
            return .pauseForUserTakeover(reason: "scroll")
        case .keyDown:
            return .pauseForUserTakeover(reason: "keyboard input")
        case .mouseMove:
            guard let x = input.x, let y = input.y else { return .ignore }
            if let started = moveWindowStartedAt, (input.timestamp - started) > pointerWindowSeconds {
                accumulatedMovePt = 0
                moveWindowStartedAt = input.timestamp
            } else if moveWindowStartedAt == nil {
                moveWindowStartedAt = input.timestamp
            }
            if let prev = lastPointerPoint {
                let dist = hypot(x - prev.x, y - prev.y)
                accumulatedMovePt += dist
            }
            lastPointerPoint = (x, y)
            if accumulatedMovePt >= pointerTolerancePt {
                accumulatedMovePt = 0
                lastPointerPoint = nil
                return .pauseForUserTakeover(reason: "mouse movement")
            }
            return .ignore
        }
    }
}

/// Listen-only macOS CGEvent tap monitoring real user input for Esc×2 kill and touch-to-pause.
public final class UserInputTakeoverMonitor: @unchecked Sendable {
    public var isAgentBusy: @Sendable () -> Bool = { false }
    public var agentDisplayContext: @Sendable () -> (displayID: CGDirectDisplayID?, isolated: Bool) = { (nil, false) }
    public var onDecision: (@Sendable (TakeoverDecision) -> Void)?

    private let lock = NSLock()
    private var arbiter = UserInputArbiter(injectedEventTag: FreeJumpEventTag.userData)
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var lastErrorMessage: String?

    public init() {}

    public func lastError() -> String? {
        lock.withLock { lastErrorMessage }
    }

    public func isRunning() -> Bool {
        lock.withLock { tap != nil }
    }

    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if tap != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        let mask: CGEventMask = [
            CGEventType.keyDown,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged,
            .scrollWheel
        ].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<UserInputTakeoverMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let existing = monitor.lock.withLock({ monitor.tap }) {
                    CGEvent.tapEnable(tap: existing, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            if let observed = UserInputTakeoverMonitor.translate(type: type, event: event) {
                monitor.handle(observed)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            lock.withLock {
                lastErrorMessage = "Could not create listen-only input tap (grant Accessibility or Input Monitoring)."
            }
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0) else {
            lock.withLock {
                lastErrorMessage = "Could not create run loop source for input tap."
            }
            return false
        }

        lock.withLock {
            self.tap = createdTap
            self.runLoopSource = source
            self.lastErrorMessage = nil
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: createdTap, enable: true)
        return true
    }

    public func stop() {
        let (oldTap, oldSource) = lock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
            let pair = (tap, runLoopSource)
            tap = nil
            runLoopSource = nil
            arbiter.reset()
            return pair
        }
        if let oldTap {
            CGEvent.tapEnable(tap: oldTap, enable: false)
        }
        if let oldSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource, .commonModes)
        }
    }

    private func handle(_ input: ObservedUserInput) {
        if input.kind != .keyDown && InjectedInputTracker.shared.isPosting {
            return
        }
        let busy = isAgentBusy()
        let ctx = agentDisplayContext()
        let decision = lock.withLock {
            arbiter.observe(
                input,
                agentBusy: busy,
                agentDisplayID: ctx.displayID,
                agentIsolatedOnVirtualDisplay: ctx.isolated
            )
        }
        if decision != .ignore {
            onDecision?(decision)
        }
    }

    private static func translate(type: CGEventType, event: CGEvent) -> ObservedUserInput? {
        let kind: ObservedUserInput.Kind
        switch type {
        case .keyDown: kind = .keyDown
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .mouseMoved: kind = .mouseMove
        case .leftMouseDragged, .rightMouseDragged: kind = .mouseDrag
        case .scrollWheel: kind = .scroll
        default: return nil
        }
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let now = ProcessInfo.processInfo.systemUptime
        let keyCode: UInt16? = (kind == .keyDown) ? UInt16(event.getIntegerValueField(.keyboardEventKeycode)) : nil
        let point = (kind == .keyDown) ? nil : event.location
        let displayID: CGDirectDisplayID? = point.flatMap { Self.displayID(containing: $0) }
        return ObservedUserInput(
            kind: kind,
            keyCode: keyCode,
            userData: userData,
            timestamp: now,
            x: point.map { Double($0.x) },
            y: point.map { Double($0.y) },
            displayID: displayID
        )
    }

    private static func displayID(containing point: CGPoint) -> CGDirectDisplayID? {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        let err = CGGetDisplaysWithPoint(point, 1, &display, &count)
        return (err == .success && count > 0) ? display : nil
    }
}
