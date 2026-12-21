import AppKit
import CoreGraphics
import Foundation

/// Resolves single-character virtual keycodes and modifier layer flags for the
/// currently active macOS keyboard layout (without ever posting events).
/// Cached by a lightweight fingerprint of probe keycodes so switching layouts updates automatically.
public final class KeyboardLayoutResolver: @unchecked Sendable {
    public struct Stroke: Equatable, Sendable {
        public let keyCode: CGKeyCode
        public let extraFlags: CGEventFlags

        public init(keyCode: CGKeyCode, extraFlags: CGEventFlags) {
            self.keyCode = keyCode
            self.extraFlags = extraFlags
        }
    }

    public static let shared = KeyboardLayoutResolver()

    private static let fingerprintCodes: [CGKeyCode] = [0, 6, 10, 12, 24, 29, 30, 33, 43, 50]
    private static let mainKeyCodes: [CGKeyCode] = Array(0...50).map { CGKeyCode($0) } + [93, 94]

    private let lock = NSLock()
    private var cachedFingerprint: [String]?
    private var cachedTable: [String: Stroke] = [:]

    public init() {}

    public func resolve(character: String, source: CGEventSource? = CGEventSource(stateID: .hidSystemState)) -> Stroke? {
        guard character.count == 1 else { return nil }
        let lowered = character.lowercased()
        let probeSource = source ?? CGEventSource(stateID: .hidSystemState)
        let currentFP = Self.fingerprintCodes.map { Self.probeChar(code: $0, flags: [], source: probeSource) }

        lock.lock()
        defer { lock.unlock() }
        if cachedFingerprint != currentFP || cachedTable.isEmpty {
            cachedTable = Self.buildTable(source: probeSource)
            cachedFingerprint = currentFP
        }
        return cachedTable[lowered]
    }

    private static func buildTable(source: CGEventSource?) -> [String: Stroke] {
        let layers: [CGEventFlags] = [
            [],
            .maskShift,
            .maskAlternate,
            [.maskShift, .maskAlternate]
        ]
        var table: [String: Stroke] = [:]
        for flags in layers {
            for code in mainKeyCodes {
                let ch = probeChar(code: code, flags: flags, source: source)
                guard ch.count == 1, let scalar = ch.unicodeScalars.first, scalar.value >= 0x20 else {
                    continue
                }
                if table[ch] == nil {
                    table[ch] = Stroke(keyCode: code, extraFlags: flags)
                }
            }
        }
        return table
    }

    private static func probeChar(code: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) -> String {
        guard let probe = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else {
            return ""
        }
        probe.flags = flags
        guard let nsEvent = NSEvent(cgEvent: probe), nsEvent.type == .keyDown else {
            return ""
        }
        return (nsEvent.characters ?? "").lowercased()
    }
}
