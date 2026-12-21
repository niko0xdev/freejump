import Carbon.HIToolbox
import Foundation

/// Global Carbon hotkeys with press and release callbacks. Carbon hotkeys
/// need no Input Monitoring permission, and a registered combination is not
/// delivered to the front app, so holding the talk keys types nothing.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    struct Handlers {
        var onPress: () -> Void
        var onRelease: (() -> Void)?
    }

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handlers: [UInt32: Handlers] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private static let signature = OSType(0x464A4D50) // "FJMP"

    private init() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == HotKeyCenter.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    HotKeyCenter.shared.dispatch(id: id, pressed: pressed)
                }
            }
            return noErr
        }
        types.withUnsafeMutableBufferPointer { buffer in
            _ = InstallEventHandler(GetApplicationEventTarget(), callback, buffer.count, buffer.baseAddress, nil, &eventHandlerRef)
        }
    }

    private func dispatch(id: UInt32, pressed: Bool) {
        guard let h = handlers[id] else { return }
        if pressed { h.onPress() } else { h.onRelease?() }
    }

    /// Registers (or replaces) the hotkey with this id. Returns false when
    /// another app already holds the combination.
    @discardableResult
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, onPress: @escaping () -> Void, onRelease: (() -> Void)? = nil) -> Bool {
        unregister(id: id)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        handlers[id] = Handlers(onPress: onPress, onRelease: onRelease)
        return true
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        handlers[id] = nil
    }
}

enum HotKeyID {
    static let openPanel: UInt32 = 1
    static let talk: UInt32 = 2
}
