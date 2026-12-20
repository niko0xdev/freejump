import Foundation

public enum VerifiedActionOutcome: Equatable, Sendable {
    case verified(detail: String)
    case refused(reason: String)
    case uncertain(reason: String)

    public var statusString: String {
        switch self {
        case .verified: return "verified"
        case .refused: return "refused"
        case .uncertain: return "uncertain"
        }
    }

    public var message: String {
        switch self {
        case .verified(let detail): return detail
        case .refused(let reason): return reason
        case .uncertain(let reason): return reason
        }
    }

    public var isError: Bool {
        switch self {
        case .verified: return false
        case .refused, .uncertain: return true
        }
    }
}

/// Orchestrates strict contract validation, scope resolution, native one-use approval,
/// pre-dispatch revalidation, and verified AX execution with zero automatic retries.
public final class VerifiedActionExecutor: @unchecked Sendable {
    private let scope: WindowScopeManager
    private let approvalGate: ApprovalGate
    private let generationProvider: @Sendable () async -> UInt64

    public init(
        scope: WindowScopeManager,
        approvalGate: ApprovalGate,
        generationProvider: @escaping @Sendable () async -> UInt64
    ) {
        self.scope = scope
        self.approvalGate = approvalGate
        self.generationProvider = generationProvider
    }

    public func executeTool(name: String, arguments: [String: Any]) async -> (isError: Bool, payload: [String: Any]) {
        let call: ValidatedMacToolCall
        do {
            call = try MacToolContractValidator.validate(toolName: name, arguments: arguments)
        } catch let error as MacToolContractError {
            return (true, ["status": "refused", "error": error.rawValue, "message": "Tool call rejected by contract validator."])
        } catch {
            return (true, ["status": "refused", "error": "invalid_arguments", "message": "Invalid tool arguments."])
        }

        switch call {
        case .listScopedWindows:
            guard scope.isTrusted else {
                return (true, ["status": "refused", "error": WindowScopeError.accessibilityDenied.rawValue, "message": "Accessibility permission is not granted for FreeJump.app."])
            }
            let windows = scope.scopedWindows()
            let list = windows.map { w in
                ["window_ref": w.windowRef, "app_name": w.appName, "title": w.title]
            }
            return (false, ["status": "ok", "windows": list])

        case .readWindow(let windowRef):
            do {
                let snapshot = try scope.readWindow(windowRef: windowRef)
                let nodes: [[String: Any]] = snapshot.nodes.map { node in
                    var d: [String: Any] = [
                        "element_ref": node.elementRef,
                        "role": node.role,
                        "label": node.label,
                        "enabled": node.isEnabled,
                        "secure": node.isSecure,
                        "settable": node.isSettable,
                        "actions": node.actions,
                        "depth": node.depth
                    ]
                    if let subrole = node.subrole { d["subrole"] = subrole }
                    if let value = node.value { d["value"] = value }
                    return d
                }
                return (false, [
                    "status": "ok",
                    "snapshot_id": snapshot.snapshotID,
                    "window_ref": snapshot.windowRef,
                    "app_name": snapshot.appName,
                    "title": snapshot.title,
                    "truncated": snapshot.truncated,
                    "nodes": nodes
                ])
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Could not read window: \(error.rawValue)."])
            } catch {
                return (true, ["status": "refused", "error": "snapshot_unavailable", "message": "Could not read window."])
            }

        case .focusWindow(let windowRef):
            let startGen = await generationProvider()
            let initialTarget: WindowScopeManager.ResolvedWindowTarget
            do {
                initialTarget = try scope.resolveWindow(windowRef: windowRef)
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Window is not valid for focus: \(error.rawValue)."])
            } catch {
                return (true, ["status": "refused", "error": "window_not_in_scope", "message": "Window is not in scope."])
            }

            let decision = await approvalGate.requestApproval(
                generation: startGen,
                call: call,
                appName: initialTarget.info.appName,
                windowTitle: initialTarget.info.title,
                operationLabel: "Focus window"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            // Revalidate immediately before dispatch.
            guard let finalTarget = try? scope.resolveWindow(windowRef: windowRef) else {
                return (true, ["status": "refused", "error": "window_closed_or_changed", "message": "Window changed before dispatch."])
            }
            let outcome = scope.executeFocusWindow(target: finalTarget)
            return (outcome.isError, ["status": outcome.statusString, "message": outcome.message])

        case .press(let elementRef):
            let startGen = await generationProvider()
            let initialTarget: WindowScopeManager.ResolvedElementTarget
            do {
                initialTarget = try scope.resolveElement(elementRef: elementRef, requireNonSecure: true)
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Element is not valid for press: \(error.rawValue)."])
            } catch {
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Element ref is invalid or expired."])
            }

            let decision = await approvalGate.requestApproval(
                generation: startGen,
                call: call,
                appName: initialTarget.window.info.appName,
                windowTitle: initialTarget.window.info.title,
                elementRole: initialTarget.node.role,
                elementLabel: initialTarget.node.label,
                operationLabel: "Press"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let finalTarget = try? scope.resolveElement(elementRef: elementRef, requireNonSecure: true) else {
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Target changed or expired before dispatch."])
            }
            let outcome = scope.executePress(target: finalTarget)
            return (outcome.isError, ["status": outcome.statusString, "message": outcome.message])

        case .setValue(let elementRef, let text):
            let startGen = await generationProvider()
            let initialTarget: WindowScopeManager.ResolvedElementTarget
            do {
                initialTarget = try scope.resolveElement(elementRef: elementRef, requireNonSecure: true)
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Element is not valid for set_value: \(error.rawValue)."])
            } catch {
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Element ref is invalid or expired."])
            }

            let decision = await approvalGate.requestApproval(
                generation: startGen,
                call: call,
                appName: initialTarget.window.info.appName,
                windowTitle: initialTarget.window.info.title,
                elementRole: initialTarget.node.role,
                elementLabel: initialTarget.node.label,
                operationLabel: "Set value",
                exactText: text
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let finalTarget = try? scope.resolveElement(elementRef: elementRef, requireNonSecure: true) else {
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Target changed or expired before dispatch."])
            }
            let outcome = scope.executeSetValue(target: finalTarget, text: text)
            return (outcome.isError, ["status": outcome.statusString, "message": outcome.message])
        }
    }

    private static func decisionMessage(_ decision: MacApprovalDecision) -> String {
        switch decision {
        case .approved: return "Approved."
        case .denied(let reason): return reason
        case .timedOut: return "User confirmation timed out; no action performed."
        case .invalidated: return "Session stopped or changed; action cancelled."
        }
    }
}
