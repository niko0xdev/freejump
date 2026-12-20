import AppKit
import Carbon
import FreeJumpCore
import SwiftUI

/// Borderless floating panel for the Skydive-style sticky Composer pill.
/// Excluded from ScreenCaptureKit (`sharingType = .none`) and ignores injected events
/// posted by FreeJump itself so the agent can never click its own approval buttons or pill.
final class FloatingComposerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if Self.isInputEvent(event.type) && InjectedInputTracker.isInjected(event.cgEvent) {
            return
        }
        super.sendEvent(event)
    }

    private static func isInputEvent(_ type: NSEvent.EventType) -> Bool {
        switch type {
        case .keyDown, .keyUp, .flagsChanged,
             .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            return true
        default:
            return false
        }
    }
}

/// AppKit drag handle overlay that lets users drag the floating pill to any position
/// on screen — even when FreeJump is not the active app (`acceptsFirstMouse`).
struct WindowDragArea: NSViewRepresentable {
    var showHandCursor: Bool = true

    func makeNSView(context: Context) -> WindowDragNSView {
        let view = WindowDragNSView()
        view.showHandCursor = showHandCursor
        return view
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {
        nsView.showHandCursor = showHandCursor
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class WindowDragNSView: NSView {
        var showHandCursor: Bool = true

        override var mouseDownCanMoveWindow: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            if showHandCursor {
                addCursorRect(bounds, cursor: .openHand)
            }
        }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// Registers a global Carbon hotkey (`⌥ Space`) without requiring Input Monitoring permission.
final class GlobalHotKeyManager {
    private static var handler: (() -> Void)?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    init(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(optionKey), onTrigger: @escaping () -> Void) {
        Self.handler = onTrigger

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async {
                GlobalHotKeyManager.handler?()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &eventHandlerRef)

        let hotKeyID = EventHotKeyID(signature: OSType(0x464A4D50), id: 1) // "FJMP"
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }
}

/// Borderless, non-activating panel for the drag-to-grant helper. Clicking it
/// never activates FreeJump, so System Settings stays frontmost as the drop target.
final class PermissionHelperPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Skydive-style drag-to-grant helper. It docks right against the System
/// Settings window and follows it while that window moves.
@MainActor
final class PermissionSetupWindowController: ObservableObject {
    private var panel: PermissionHelperPanel?
    private var followTimer: Timer?
    private var lastSettingsFrame: CGRect?

    func show(kind: MacPermissionKind, model: ChatWindowModel) {
        let view = PermissionSetupView(
            kind: kind,
            model: model,
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingController(rootView: view)
        let size = host.view.fittingSize

        let panel = self.panel ?? {
            let panel = PermissionHelperPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            self.panel = panel
            return panel
        }()
        panel.contentViewController = host
        panel.setContentSize(size)

        lastSettingsFrame = nil
        if !dockToSettingsWindow() {
            placeFallback(panel)
        }
        panel.orderFrontRegardless()
        startFollowing()
    }

    func close() {
        followTimer?.invalidate()
        followTimer = nil
        panel?.orderOut(nil)
    }

    /// Re-docks the helper whenever System Settings appears, moves, or resizes.
    private func startFollowing() {
        followTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = self?.dockToSettingsWindow()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    @discardableResult
    private func dockToSettingsWindow() -> Bool {
        guard let panel,
              let bounds = SystemSettingsWindowLocator.current(),
              let primaryHeight = NSScreen.screens.first?.frame.height
        else { return false }
        let settingsFrame = PermissionHelperPlacement.cocoaRect(
            fromWindowBounds: bounds,
            primaryScreenHeight: primaryHeight
        )
        if settingsFrame == lastSettingsFrame { return true }
        lastSettingsFrame = settingsFrame

        let screen = NSScreen.screens.first { $0.frame.intersects(settingsFrame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = PermissionHelperPlacement.frame(
            panelSize: panel.frame.size,
            settingsWindow: settingsFrame,
            visibleFrame: visible
        )
        panel.setFrame(frame, display: true)
        return true
    }

    /// Until System Settings has opened, wait near the top-right of the screen.
    private func placeFallback(_ panel: NSPanel) {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = round(screen.maxX - panel.frame.width - 24)
        let y = round(screen.maxY - panel.frame.height - 24)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

/// Dedicated lightweight Doctor window so opening diagnostics never expands the floating pill.
@MainActor
final class DoctorWindowController: ObservableObject {
    private var controller: NSWindowController?

    func show(model: ChatWindowModel, permissionSetup: PermissionSetupWindowController) {
        let view = DoctorView(
            registry: model.registry,
            model: model,
            permissionSetup: permissionSetup,
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingController(rootView: view)
        if let window = controller?.window {
            window.contentViewController = host
        } else {
            let window = NSWindow(contentViewController: host)
            window.title = Localizer.string("action.doctor")
            window.setContentSize(NSSize(width: 540, height: 460))
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            controller = NSWindowController(window: window)
        }
        NSApp.activate(ignoringOtherApps: true)
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        controller?.window?.orderOut(nil)
    }
}

/// Dedicated centered macOS Settings window (`680 × 500`) with 3 clean tabs:
/// Agents, Permissions, and General.
@MainActor
final class SettingsWindowController: ObservableObject {
    private var controller: NSWindowController?

    func show(model: ChatWindowModel, permissionSetup: PermissionSetupWindowController, initialTab: SettingsTab = .agents) {
        let view = SettingsView(
            initialTab: initialTab,
            model: model,
            permissionSetup: permissionSetup,
            onClose: { [weak self] in self?.close() }
        )
        if let window = controller?.window {
            let host = NSHostingController(rootView: view)
            window.contentViewController = host
        } else {
            let host = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: host)
            window.title = Localizer.string("action.settings")
            window.setContentSize(NSSize(width: 680, height: 500))
            window.minSize = NSSize(width: 640, height: 460)
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            controller = NSWindowController(window: window)
        }
        NSApp.activate(ignoringOtherApps: true)
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        controller?.window?.orderOut(nil)
    }
}

/// Manages the sticky, draggable floating Composer pill (Skydive-style HUD).
/// Stays floating until explicitly closed via the close (`×`) button, menu-bar icon, or `⌥ Space`.
@MainActor
final class FloatingComposerController: ObservableObject {
    static let savedMidXKey = "io.github.niko0xdev.freejump.pill-mid-x"
    static let savedTopYKey = "io.github.niko0xdev.freejump.pill-top-y"

    @Published private(set) var isVisible = false

    private var panel: FloatingComposerPanel?
    private var moveObserver: NSObjectProtocol?
    private var hasPositionedOnce = false
    private var isProgrammaticMove = false
    private weak var modelRef: ChatWindowModel?

    func show(
        model: ChatWindowModel,
        expanded: ExpandedChatController,
        settings: SettingsWindowController,
        doctor: DoctorWindowController,
        permissionSetup: PermissionSetupWindowController
    ) {
        self.modelRef = model
        if panel == nil {
            let root = ChatWindow(
                model: model,
                surface: .panel,
                floating: self,
                settingsWindow: settings,
                doctorWindow: doctor,
                permissionSetup: permissionSetup,
                onExpand: { [weak self] in
                    self?.hide()
                    expanded.show(
                        model: model,
                        settings: settings,
                        doctor: doctor,
                        permissionSetup: permissionSetup
                    )
                }
            )
            let host = NSHostingController(rootView: root)

            let win = FloatingComposerPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 40),
                styleMask: [.borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: 320, height: 38)
            win.maxSize = NSSize(width: 440, height: 520)
            win.contentViewController = host
            win.setContentSize(NSSize(width: 320, height: 40))
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = true
            win.level = .floating
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.isMovableByWindowBackground = true
            win.hidesOnDeactivate = false
            win.isReleasedWhenClosed = false
            win.sharingType = .none
            panel = win

            moveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isProgrammaticMove, let panel = self.panel else { return }
                    let defaults = UserDefaults.standard
                    defaults.set(Double(panel.frame.midX), forKey: Self.savedMidXKey)
                    defaults.set(Double(panel.frame.maxY), forKey: Self.savedTopYKey)
                }
            }
        }

        if !hasPositionedOnce, let panel {
            positionInitial(panel)
            hasPositionedOnce = true
        }

        NSApp.activate(ignoringOtherApps: true)
        panel?.orderFrontRegardless()
        panel?.makeKeyAndOrderFront(nil)
        isVisible = true
    }

    func updateSize(width: CGFloat, height: CGFloat) {
        guard let panel, width.isFinite, height.isFinite, width > 0, height > 0 else { return }
        let targetW = max(320, min(ceil(width), 440))
        let targetH = max(38, min(ceil(height), 520))
        let currentFrame = panel.frame
        if abs(currentFrame.width - targetW) < 1 && abs(currentFrame.height - targetH) < 2 {
            return
        }
        // Keep top-center anchored so inline approval/whisper bars expand smoothly downward.
        let screenFrame = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var nextX = round(currentFrame.midX - targetW / 2)
        nextX = max(screenFrame.minX + 12, min(nextX, screenFrame.maxX - targetW - 12))
        var nextY = round(currentFrame.maxY - targetH)
        nextY = max(screenFrame.minY + 12, min(nextY, screenFrame.maxY - targetH - 6))

        isProgrammaticMove = true
        defer { isProgrammaticMove = false }
        panel.setFrame(NSRect(x: nextX, y: nextY, width: targetW, height: targetH), display: true, animate: false)
    }

    func resetPosition() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Self.savedMidXKey)
        defaults.removeObject(forKey: Self.savedTopYKey)
        if let panel {
            positionAtTopCenter(panel)
        }
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
        modelRef?.surfaceHidden(.panel)
    }

    func toggle(
        model: ChatWindowModel,
        expanded: ExpandedChatController,
        settings: SettingsWindowController,
        doctor: DoctorWindowController,
        permissionSetup: PermissionSetupWindowController
    ) {
        if isVisible, panel?.isVisible == true {
            hide()
        } else {
            show(
                model: model,
                expanded: expanded,
                settings: settings,
                doctor: doctor,
                permissionSetup: permissionSetup
            )
        }
    }

    private func positionInitial(_ panel: NSPanel) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.savedMidXKey) != nil,
           defaults.object(forKey: Self.savedTopYKey) != nil {
            let savedMidX = CGFloat(defaults.double(forKey: Self.savedMidXKey))
            let savedTopY = CGFloat(defaults.double(forKey: Self.savedTopYKey))
            let anchor = NSPoint(x: savedMidX, y: savedTopY)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.insetBy(dx: -40, dy: -40).contains(anchor) }) {
                let sf = screen.visibleFrame
                let w = panel.frame.width > 0 ? panel.frame.width : 320
                let h = panel.frame.height > 0 ? panel.frame.height : 40
                let x = round(max(sf.minX + 12, min(savedMidX - w / 2, sf.maxX - w - 12)))
                let y = round(max(sf.minY + 12, min(savedTopY - h, sf.maxY - h - 6)))
                isProgrammaticMove = true
                defer { isProgrammaticMove = false }
                panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
                return
            }
        }
        positionAtTopCenter(panel)
    }

    private func positionAtTopCenter(_ panel: NSPanel) {
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = panel.frame.width > 0 ? panel.frame.width : 320
        let height: CGFloat = panel.frame.height > 0 ? panel.frame.height : 40
        let x = round(screenFrame.midX - width / 2)
        let y = round(screenFrame.maxY - height - 14)
        isProgrammaticMove = true
        defer { isProgrammaticMove = false }
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    deinit {
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
        }
    }
}

/// MenuBarExtra triggers the floating pill and expanded window; the larger window
/// is a retained projection of the same model, never a second task session.
@MainActor
final class ExpandedChatController: ObservableObject {
    private var controller: NSWindowController?

    func show(
        model: ChatWindowModel,
        settings: SettingsWindowController,
        doctor: DoctorWindowController,
        permissionSetup: PermissionSetupWindowController
    ) {
        if controller == nil {
            let host = NSHostingController(
                rootView: ChatWindow(
                    model: model,
                    surface: .expanded,
                    settingsWindow: settings,
                    doctorWindow: doctor,
                    permissionSetup: permissionSetup
                )
            )
            let window = NSWindow(contentViewController: host)
            window.title = "FreeJump"
            window.setContentSize(NSSize(width: 1100, height: 720))
            window.minSize = NSSize(width: 760, height: 520)
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            controller = NSWindowController(window: window)
        }
        NSApp.activate(ignoringOtherApps: true)
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }
}

struct SurfaceLifecycle: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) { view.onClose = onClose }

    final class ObserverView: NSView {
        var onClose: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let newWindow {
                center.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: newWindow)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func closed(_ notification: Notification) { onClose?() }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

/// Global human-takeover & emergency kill-switch monitor (Skydive / FreeFall-style):
/// - Pressing Escape twice within 0.8s immediately stops any running turn.
/// - Clicking outside FreeJump's own windows while the agent is acting (and not our own injected event)
///   immediately yields control back to the human.
final class GlobalTakeoverMonitor {
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var lastEscapeAt: Date?
    private let isAgentActing: () -> Bool
    private let onEmergencyStop: () -> Void

    init(isAgentActing: @escaping () -> Bool, onEmergencyStop: @escaping () -> Void) {
        self.isAgentActing = isAgentActing
        self.onEmergencyStop = onEmergencyStop
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event)
            return event
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleGlobalMouseDown(event)
        }
    }

    private func handleKey(_ event: NSEvent) {
        guard !InjectedInputTracker.isInjected(event.cgEvent) else { return }
        guard event.keyCode == 53 else { return } // Escape
        let now = Date()
        if let last = lastEscapeAt, now.timeIntervalSince(last) <= 0.8 {
            lastEscapeAt = nil
            DispatchQueue.main.async { [weak self] in
                self?.onEmergencyStop()
            }
        } else {
            lastEscapeAt = now
        }
    }

    private func handleGlobalMouseDown(_ event: NSEvent) {
        guard !InjectedInputTracker.shared.isPosting,
              !InjectedInputTracker.isInjected(event.cgEvent) else {
            return
        }
        // Only treat physical clicks outside FreeJump's own windows as human takeover.
        let loc = NSEvent.mouseLocation
        let hitOwnWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(loc) }
        guard !hitOwnWindow else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isAgentActing() else { return }
            self.onEmergencyStop()
        }
    }

    deinit {
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
    }
}
