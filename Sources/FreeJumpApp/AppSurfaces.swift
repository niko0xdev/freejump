import AppKit
import SwiftUI

/// MenuBarExtra is the only SwiftUI scene. The larger window is an explicit,
/// retained projection of the same model, never a second task session.
@MainActor
final class ExpandedChatController: ObservableObject {
    private var controller: NSWindowController?

    func show(model: ChatWindowModel) {
        if controller == nil {
            let host = NSHostingController(rootView: ChatWindow(model: model, surface: .expanded))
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
    let onHide: () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onHide = onHide
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) { view.onHide = onHide }

    final class ObserverView: NSView {
        var onHide: (() -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window, window !== newWindow { onHide?() }
            if let newWindow {
                for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                             NSWindow.didMiniaturizeNotification] {
                    center.addObserver(self, selector: #selector(hidden), name: name, object: newWindow)
                }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func hidden(_ notification: Notification) { onHide?() }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
