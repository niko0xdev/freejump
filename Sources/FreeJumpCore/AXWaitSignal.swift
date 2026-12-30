import ApplicationServices
import Foundation

/// Process notifications wake a scoped AX re-read. They never prove the window
/// state by themselves, and the bounded poll covers apps without notifications.
@MainActor
final class AXWaitSignal {
    private final class CallbackContext {
        let updates: AsyncStream<Void>.Continuation
        init(_ updates: AsyncStream<Void>.Continuation) { self.updates = updates }
    }

    private let application: AXUIElement
    private let context: CallbackContext
    private let observer: AXObserver?
    private var registered: [CFString] = []

    init(pid: pid_t, updates: AsyncStream<Void>.Continuation) {
        application = AXUIElementCreateApplication(pid)
        context = CallbackContext(updates)
        var created: AXObserver?
        let success = AXObserverCreate(pid, { _, _, _, pointer in
            guard let pointer else { return }
            Unmanaged<CallbackContext>.fromOpaque(pointer).takeUnretainedValue().updates.yield(())
        }, &created) == .success
        observer = success ? created : nil
        guard let observer else { return }
        for name in [kAXValueChangedNotification, kAXFocusedUIElementChangedNotification,
                     kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification,
                     kAXSheetCreatedNotification, kAXLayoutChangedNotification] {
            let notification = name as CFString
            if AXObserverAddNotification(observer, application, notification,
                                         Unmanaged.passUnretained(context).toOpaque()) == .success {
                registered.append(notification)
            }
        }
        if !registered.isEmpty {
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    func stop() {
        guard let observer, !registered.isEmpty else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        for notification in registered { AXObserverRemoveNotification(observer, application, notification) }
        registered.removeAll()
    }
}
