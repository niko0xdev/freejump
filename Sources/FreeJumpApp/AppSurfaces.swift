import AppKit
import Carbon
import FreeJumpCore
import SwiftUI

/// Borderless floating panel for the Skydive-style sticky top-center Composer.
final class FloatingComposerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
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

/// Floating permission setup window (`level = .floating`) so it stays visible
/// alongside System Settings while the user drags `FreeJump.app` into the list.
@MainActor
final class PermissionSetupWindowController: ObservableObject {
    private var controller: NSWindowController?

    func show(kind: MacPermissionKind, model: ChatWindowModel) {
        let view = PermissionSetupView(
            kind: kind,
            model: model,
            onClose: { [weak self] in self?.close() }
        )
        let host = NSHostingController(rootView: view)
        if let window = controller?.window {
            window.contentViewController = host
        } else {
            let window = NSWindow(contentViewController: host)
            window.title = Localizer.string("mac_perm.\(kind.rawValue).title")
            window.setContentSize(NSSize(width: 420, height: 390))
            window.styleMask = [.titled, .closable]
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            // Place toward the right edge so it sits beside System Settings cleanly.
            let x = round(max(screen.minX + 20, screen.maxX - 460))
            let y = round(screen.midY - 195)
            window.setFrameOrigin(NSPoint(x: x, y: y))
            controller = NSWindowController(window: window)
        }
        controller?.window?.title = Localizer.string("mac_perm.\(kind.rawValue).title")
        controller?.showWindow(nil)
        controller?.window?.orderFrontRegardless()
    }

    func close() {
        controller?.window?.orderOut(nil)
    }
}

/// Dedicated centered macOS Settings window (`780 × 540`) so Settings never clips
/// inside the compact floating pill.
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
            window.setContentSize(NSSize(width: 780, height: 540))
            window.minSize = NSSize(width: 680, height: 480)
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

/// Manages the sticky floating top-center Composer pill & expandable drawer.
/// Appears automatically on launch; can be closed via the close (`×`) button and
/// reopened from the menu-bar icon or `⌥ Space`.
@MainActor
final class FloatingComposerController: ObservableObject {
    @Published var isPinned = true
    @Published private(set) var isVisible = false

    private var panel: FloatingComposerPanel?
    private var resignObserver: NSObjectProtocol?
    private var hasPositionedOnce = false
    private weak var modelRef: ChatWindowModel?

    func show(model: ChatWindowModel, expanded: ExpandedChatController, settings: SettingsWindowController, permissionSetup: PermissionSetupWindowController) {
        self.modelRef = model
        if panel == nil {
            let root = ChatWindow(
                model: model,
                surface: .panel,
                floating: self,
                settingsWindow: settings,
                permissionSetup: permissionSetup,
                onExpand: { [weak self] in
                    self?.hide()
                    expanded.show(model: model, settings: settings, permissionSetup: permissionSetup)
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
            win.maxSize = NSSize(width: 460, height: 580)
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
            panel = win

            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let model = self.modelRef else { return }
                    let hasModal = model.doctorSurface == .panel
                        || model.scopePickerSurface == .panel
                        || model.pendingApproval != nil
                    if !self.isPinned && !hasModal && self.panel?.attachedSheet == nil {
                        self.hide()
                    }
                }
            }
        }

        if !hasPositionedOnce, let panel {
            positionAtTopCenter(panel)
            hasPositionedOnce = true
        }

        NSApp.activate(ignoringOtherApps: true)
        panel?.orderFrontRegardless()
        panel?.makeKeyAndOrderFront(nil)
        isVisible = true
    }

    func updateSize(width: CGFloat, height: CGFloat) {
        guard let panel, width.isFinite, height.isFinite, width > 0, height > 0 else { return }
        let targetW = max(320, min(ceil(width), 460))
        let targetH = max(38, min(ceil(height), 560))
        let currentFrame = panel.frame
        if abs(currentFrame.width - targetW) < 1 && abs(currentFrame.height - targetH) < 2 {
            return
        }
        // Keep top-center anchored so the pill expands smoothly downward.
        let screenFrame = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let midX = currentFrame.midX
        let topY = currentFrame.maxY
        var nextX = round(midX - targetW / 2)
        nextX = max(screenFrame.minX + 12, min(nextX, screenFrame.maxX - targetW - 12))
        var nextY = round(topY - targetH)
        nextY = max(screenFrame.minY + 12, min(nextY, screenFrame.maxY - targetH - 6))
        panel.setFrame(NSRect(x: nextX, y: nextY, width: targetW, height: targetH), display: true, animate: false)
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
        modelRef?.surfaceHidden(.panel)
    }

    func toggle(model: ChatWindowModel, expanded: ExpandedChatController, settings: SettingsWindowController, permissionSetup: PermissionSetupWindowController) {
        if isVisible, panel?.isVisible == true {
            hide()
        } else {
            show(model: model, expanded: expanded, settings: settings, permissionSetup: permissionSetup)
        }
    }

    func togglePin() {
        isPinned.toggle()
        panel?.level = isPinned ? .floating : .normal
    }

    private func positionAtTopCenter(_ panel: NSPanel) {
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 320
        let height: CGFloat = 40
        let x = round(screenFrame.midX - width / 2)
        let y = round(screenFrame.maxY - height - 14)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }
}

/// MenuBarExtra triggers the floating panel and expanded window; the larger window
/// is a retained projection of the same model, never a second task session.
@MainActor
final class ExpandedChatController: ObservableObject {
    private var controller: NSWindowController?

    func show(model: ChatWindowModel, settings: SettingsWindowController, permissionSetup: PermissionSetupWindowController) {
        if controller == nil {
            let host = NSHostingController(
                rootView: ChatWindow(model: model, surface: .expanded, settingsWindow: settings, permissionSetup: permissionSetup)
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
