import AppKit
import ApplicationServices
import Foundation

public struct MacTarget: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let label: String
}

public struct MacProposal: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let targetLabel: String
    public let text: String
}

/// A one-use, app-issued reference to the exact native ticket captured before inference.
public struct MacModelScope: Equatable, Sendable {
    public let targetRef: String
    public let snapshotID: String
    public let turnID: String
}

public enum MacResult: Equatable, Sendable { case verified, refused, uncertain }
public enum MacControlError: Error { case unavailable, invalidText, invalidModelProposal }

@MainActor protocol MacTargetDriver: AnyObject {
    var trusted: Bool { get }
    func windows() -> [MacTarget]
    func prepare(_ target: UUID) -> UUID?
    func apply(_ ticket: UUID, to target: UUID, text: String) -> MacResult
    func invalidate()
}

@MainActor public final class MacControl {
    private let driver: any MacTargetDriver
    private let clock = ContinuousClock()
    private var listed: [MacTarget] = []
    private var selected: MacTarget?
    private var pending: (proposal: MacProposal, target: UUID, ticket: UUID, expiry: ContinuousClock.Instant)?

    private var inFlightModel: (scope: MacModelScope, target: UUID, ticket: UUID, expiry: ContinuousClock.Instant)?

    public convenience init() { self.init(driver: TextEditAXDriver()) }
    init(driver: any MacTargetDriver) { self.driver = driver }
    public var trusted: Bool { driver.trusted }

    /// Explicit local target picker entry point. Refresh invalidates all prior selections.
    public func windows() -> [MacTarget] {
        stop()
        listed = driver.trusted ? driver.windows() : []
        return listed
    }

    public func select(_ targetID: UUID) throws {
        pending = nil
        inFlightModel = nil
        selected = nil
        driver.invalidate()
        guard driver.trusted, let item = listed.first(where: { $0.id == targetID }) else {
            throw MacControlError.unavailable
        }
        selected = item
    }

    public func prepare(text: String) throws -> MacProposal {
        clearPreparation()
        guard Self.validText(text) else { throw MacControlError.invalidText }
        guard driver.trusted, let selected, let ticket = driver.prepare(selected.id) else {
            throw MacControlError.unavailable
        }
        return stage(text: text, target: selected, ticket: ticket, expiry: clock.now.advanced(by: .seconds(15)))
    }

    /// Call before sending a dedicated, separately consented, scope-bound model request.
    /// Exposes only opaque references; do not send native identifiers or document contents.
    public func beginModelProposal() throws -> MacModelScope {
        clearPreparation()
        guard driver.trusted, let selected, let ticket = driver.prepare(selected.id) else {
            throw MacControlError.unavailable
        }
        let scope = MacModelScope(targetRef: "fj_" + UUID().uuidString.lowercased(),
                                  snapshotID: UUID().uuidString.lowercased(),
                                  turnID: UUID().uuidString.lowercased())
        inFlightModel = (scope, selected.id, ticket, clock.now.advanced(by: .seconds(75)))
        return scope
    }

    /// Validate untrusted model text and stage a preview only. The native approval
    /// button remains the only way to apply, reusing the original native ticket.
    public func prepare(modelJSON: String, for scope: MacModelScope) throws -> MacProposal {
        guard let active = inFlightModel, active.scope == scope else {
            throw MacControlError.invalidModelProposal
        }
        inFlightModel = nil // Even malformed responses cannot replay the active context.
        let now = clock.now
        guard now < active.expiry, driver.trusted, let selected, selected.id == active.target,
              let values = Self.decodeFlatProposal(modelJSON),
              values["kind"] == "fill_blank_text", values["target_ref"] == scope.targetRef,
              values["snapshot_id"] == scope.snapshotID, values["turn_id"] == scope.turnID,
              let reason = values["reason"], Self.validText(reason, maxBytes: 280),
              let text = values["text"], Self.validText(text) else {
            driver.invalidate()
            throw MacControlError.invalidModelProposal
        }
        return stage(text: text, target: selected, ticket: active.ticket,
                     expiry: min(active.expiry, now.advanced(by: .seconds(15))))
    }

    private func clearPreparation() {
        pending = nil
        inFlightModel = nil
        driver.invalidate()
    }

    private func stage(text: String, target: MacTarget, ticket: UUID,
                       expiry: ContinuousClock.Instant) -> MacProposal {
        let proposal = MacProposal(id: UUID(), targetLabel: target.label, text: text)
        pending = (proposal, target.id, ticket, expiry)
        return proposal
    }

    private static func validText(_ text: String, maxBytes: Int = 256) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.utf8.count <= maxBytes &&
        text.unicodeScalars.allSatisfy {
            // Do not let invisible directional overrides change what the native preview communicates.
            !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) &&
            (!CharacterSet.controlCharacters.contains($0) || $0.value == 10 || $0.value == 9)
        }
    }

    private static func decodeFlatProposal(_ raw: String) -> [String: String]? {
        guard raw.utf8.count <= 4096 else { return nil }
        // Every value must be one JSON string; count members before JSONSerialization
        // so duplicate keys cannot be collapsed into an apparently valid dictionary.
        let token = #""(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*""#
        let pair = token + #"\s*:\s*"# + token
        let pattern = #"\A\s*\{\s*"# + pair + #"(?:\s*,\s*"# + pair + #"){5}\s*\}\s*\z"#
        guard raw.range(of: pattern, options: .regularExpression) != nil,
              let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let values = object as? [String: String],
              Set(values.keys) == Set(["kind", "target_ref", "snapshot_id", "turn_id", "reason", "text"])
        else { return nil }
        return values
    }

    /// Call only from a distinct, explicit native user-confirmation button.
    /// Not a command or API for Claude/model/router/tool output.
    public func approve(_ proposalID: UUID) -> MacResult {
        guard let prior = pending, prior.proposal.id == proposalID else { return .refused }
        pending = nil // A matching approval is consumed even if revalidation fails.
        defer { driver.invalidate() }
        guard clock.now < prior.expiry, driver.trusted, selected?.id == prior.target else { return .refused }
        return driver.apply(prior.ticket, to: prior.target, text: prior.proposal.text)
    }

    public func stop() {
        pending = nil
        inFlightModel = nil
        selected = nil
        listed = []
        driver.invalidate()
    }
}

@MainActor private final class TextEditAXDriver: MacTargetDriver {
    private struct Window {
        let app: NSRunningApplication
        let started: Date
        let ref: AXUIElement
    }
    private var listed: [UUID: Window] = [:]
    private var prepared: (id: UUID, window: UUID, field: AXUIElement)?
    var trusted: Bool { AXIsProcessTrusted() } // Never prompt or mutate permissions.

    func windows() -> [MacTarget] {
        listed = [:]
        guard trusted else { return [] }
        var result: [MacTarget] = []
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit") {
            // A matching bundle identifier is not evidence of platform provenance.
            guard app.bundleURL?.resolvingSymlinksInPath().path == "/System/Applications/TextEdit.app",
                  let started = app.launchDate, !app.isTerminated else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            guard AXUIElementSetMessagingTimeout(root, 0.2) == .success,
                  let refs = attribute(root, kAXWindowsAttribute) as? [AXUIElement],
                  refs.count <= 20 else { continue }
            for ref in refs {
                let window = Window(app: app, started: started, ref: ref)
                guard eligibleField(window, blank: true) != nil else { continue }
                let id = UUID()
                listed[id] = window
                result.append(MacTarget(id: id, label: "TextEdit — blank document \(result.count + 1)"))
            }
        }
        // Without exporting window titles or using global focus, multiple equally
        // labeled blank editors cannot be selected unambiguously by a person.
        guard result.count == 1 else { listed = [:]; return [] }
        return result
    }

    func prepare(_ target: UUID) -> UUID? {
        prepared = nil
        guard let window = listed[target], let field = eligibleField(window, blank: true) else { return nil }
        let ticket = UUID()
        prepared = (ticket, target, field)
        return ticket
    }

    func apply(_ ticket: UUID, to target: UUID, text: String) -> MacResult {
        guard let prior = prepared, prior.id == ticket, prior.window == target else { return .refused }
        prepared = nil
        guard let window = listed[target], let field = eligibleField(window, blank: true),
              CFEqual(field, prior.field) else { return .refused }
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success
        else { return .uncertain } // Once submitted, no repeat is safe.
        guard let observed = eligibleField(window, blank: false), CFEqual(observed, field),
              attribute(observed, kAXValueAttribute) as? String == text else { return .uncertain }
        return .verified
    }

    func invalidate() { prepared = nil }

    private func eligibleField(_ window: Window, blank: Bool) -> AXUIElement? {
        guard trusted, !window.app.isTerminated,
              let current = NSRunningApplication(processIdentifier: window.app.processIdentifier),
              current.launchDate == window.started, current.bundleIdentifier == "com.apple.TextEdit",
              current.bundleURL?.resolvingSymlinksInPath().path == "/System/Applications/TextEdit.app" else { return nil }
        let root = AXUIElementCreateApplication(current.processIdentifier)
        guard AXUIElementSetMessagingTimeout(root, 0.2) == .success,
              let active = attribute(root, kAXWindowsAttribute) as? [AXUIElement],
              active.count <= 20, active.contains(where: { CFEqual($0, window.ref) }),
              // Check TextEdit's own focus, not global frontmost status. The
              // FreeJump confirmation UI is allowed to own global focus.
              let focused = attribute(root, kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID(),
              CFEqual(focused, window.ref),
              attribute(window.ref, kAXRoleAttribute) as? String == kAXWindowRole,
              attribute(window.ref, kAXMinimizedAttribute) as? Bool == false,
              let document = attribute(window.ref, kAXDocumentAttribute) as? String,
              document.isEmpty else { return nil } // Missing/unsupported is NOT proof of unsaved.
        var stack = [window.ref], fields: [AXUIElement] = []
        var remaining = 36
        while let node = stack.popLast() {
            guard remaining > 0 else { return nil }
            remaining -= 1
            guard let role = attribute(node, kAXRoleAttribute) as? String else { return nil }
            if role == kAXTextAreaRole {
                fields.append(node)
            } else if [kAXWindowRole, kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole].contains(role) {
                guard let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement],
                      children.count <= remaining, stack.count + children.count <= remaining else { return nil }
                stack += children
            }
        }
        guard fields.count == 1, let field = fields.first,
              attribute(field, kAXEnabledAttribute) as? Bool == true else { return nil }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue else { return nil }
        if blank {
            guard let value = attribute(field, kAXValueAttribute) as? String, value.isEmpty else { return nil }
        }
        return field
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
