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

/// Orchestrates strict contract validation, scope resolution, native one-use approval
/// (or Smart Auto-Approval for non-sensitive actions when PermissionMode == .auto),
/// pre-dispatch revalidation, and verified AX / native GUI execution with zero automatic retries.
public final class VerifiedActionExecutor: @unchecked Sendable {
    private let scope: WindowScopeManager
    private let approvalGate: ApprovalGate
    private let guiDriver: any MacGUIDriver
    private let generationProvider: @Sendable () async -> UInt64
    private let autoApproveSafeActionsProvider: @Sendable () async -> Bool
    private let onVisualFeedback: (@Sendable (_ point: (Double, Double)?, _ label: String) -> Void)?
    private let memoryStore: SharedMemoryStore?
    private let memoryGuard: MemoryWriteGuard?
    private let memoryBuilder: MemoryContextBuilder?
    private let memoryPreferences: (any MemoryPreferencesProvider)?
    private let discoveryHook: AppDiscoveryHook?

    public init(
        scope: WindowScopeManager,
        approvalGate: ApprovalGate,
        guiDriver: any MacGUIDriver = LiveMacGUIDriver(),
        generationProvider: @escaping @Sendable () async -> UInt64,
        autoApproveSafeActionsProvider: @escaping @Sendable () async -> Bool = { false },
        onVisualFeedback: (@Sendable (_ point: (Double, Double)?, _ label: String) -> Void)? = nil,
        memoryStore: SharedMemoryStore? = nil,
        memoryGuard: MemoryWriteGuard? = nil,
        memoryBuilder: MemoryContextBuilder? = nil,
        memoryPreferences: (any MemoryPreferencesProvider)? = nil,
        discoveryHook: AppDiscoveryHook? = nil
    ) {
        self.scope = scope
        self.approvalGate = approvalGate
        self.guiDriver = guiDriver
        self.generationProvider = generationProvider
        self.autoApproveSafeActionsProvider = autoApproveSafeActionsProvider
        self.onVisualFeedback = onVisualFeedback
        self.memoryStore = memoryStore
        self.memoryPreferences = memoryPreferences
        if let memoryStore {
            let prefs = memoryPreferences ?? UserDefaultsMemoryPreferences.shared
            self.memoryGuard = memoryGuard ?? MemoryWriteGuard(store: memoryStore, preferences: prefs)
            self.memoryBuilder = memoryBuilder ?? MemoryContextBuilder(store: memoryStore, preferences: prefs)
            self.discoveryHook = discoveryHook ?? AppDiscoveryHook(store: memoryStore, preferences: prefs)
        } else {
            self.memoryGuard = memoryGuard
            self.memoryBuilder = memoryBuilder
            self.discoveryHook = discoveryHook
        }
    }

    private func attachDiscoveryHintIfNeeded(
        to result: (isError: Bool, payload: [String: Any]),
        appName: String,
        bundleIdentifier: String?
    ) async -> (isError: Bool, payload: [String: Any]) {
        guard let discoveryHook,
              let nudge = await discoveryHook.noteAppSeen(appName: appName, bundleIdentifier: bundleIdentifier) else {
            return result
        }
        var payload = result.payload
        payload["_memory_hint"] = nudge.mcpHintText
        return (result.isError, payload)
    }

    private func approveOrAutoApprove(
        generation startGen: UInt64,
        call: ValidatedMacToolCall,
        appName: String,
        windowTitle: String,
        elementRole: String? = nil,
        elementLabel: String? = nil,
        dialogContext: String? = nil,
        operationLabel: String,
        exactText: String? = nil
    ) async -> MacApprovalDecision {
        let autoAllowed = (await autoApproveSafeActionsProvider())
            && !MacToolContractValidator.isSensitiveAction(call: call, elementLabel: elementLabel, dialogContext: dialogContext)
        if autoAllowed {
            guard await generationProvider() == startGen else {
                return .invalidated
            }
            return .approved
        }
        return await approvalGate.requestApproval(
            generation: startGen,
            call: call,
            appName: appName,
            windowTitle: windowTitle,
            elementRole: elementRole,
            elementLabel: elementLabel,
            operationLabel: operationLabel,
            exactText: exactText
        )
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
            let windows = scope.ensureAutoScopeIfEmpty()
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
                let result: (isError: Bool, payload: [String: Any]) = (false, [
                    "status": "ok",
                    "snapshot_id": snapshot.snapshotID,
                    "window_ref": snapshot.windowRef,
                    "app_name": snapshot.appName,
                    "title": snapshot.title,
                    "truncated": snapshot.truncated,
                    "nodes": nodes
                ])
                let front = guiDriver.frontmostAppInfo()
                return await attachDiscoveryHintIfNeeded(to: result, appName: snapshot.appName, bundleIdentifier: front.appName == snapshot.appName ? front.bundleIdentifier : nil)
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

            let decision = await approveOrAutoApprove(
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
            guard let finalTarget = try? scope.resolveWindow(windowRef: windowRef) else {
                return (true, ["status": "refused", "error": "window_closed_or_changed", "message": "Window changed before dispatch."])
            }
            let outcome = scope.executeFocusWindow(target: finalTarget)
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: finalTarget.info.appName,
                bundleIdentifier: finalTarget.identity.bundleIdentifier
            )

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

            let decision = await approveOrAutoApprove(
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
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            let startGen = await generationProvider()
            let initialTarget: WindowScopeManager.ResolvedElementTarget
            do {
                initialTarget = try scope.resolveElement(elementRef: elementRef, requireNonSecure: true)
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Element is not valid for set_value: \(error.rawValue)."])
            } catch {
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Element ref is invalid or expired."])
            }

            let decision = await approveOrAutoApprove(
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

        case .openApp(let appName):
            if WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: appName) {
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to open blocked password manager app."])
            }
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: appName,
                windowTitle: "",
                operationLabel: "Open app"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.openApp(name: appName)
            if !outcome.isError { onVisualFeedback?(nil, "Open \(appName)") }
            let front = guiDriver.frontmostAppInfo()
            let hintApp = front.appName.isEmpty ? appName : front.appName
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: hintApp,
                bundleIdentifier: front.bundleIdentifier
            )

        case .openURL(let urlString, let appName):
            guard let url = URL(string: urlString) else {
                return (true, ["status": "refused", "error": "invalid_url", "message": "Invalid URL."])
            }
            if let appName, WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: appName) {
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to open URL in blocked app."])
            }
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: appName ?? "Default Browser",
                windowTitle: urlString,
                operationLabel: "Open URL",
                exactText: urlString
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.openURL(url, appName: appName)
            if !outcome.isError { onVisualFeedback?(nil, "Open \(url.host ?? "URL")") }
            return (outcome.isError, ["status": outcome.statusString, "message": outcome.message])

        case .captureScreen(let windowRef, let maxWidth):
            var targetPID: pid_t? = nil
            if let windowRef {
                guard let pid = scope.pidForScopedWindow(windowRef) else {
                    return (true, ["status": "refused", "error": "window_not_in_scope", "message": "Window is not in scope."])
                }
                targetPID = pid
            }
            switch await guiDriver.captureScreen(windowPID: targetPID, maxWidth: maxWidth) {
            case .success(let cap):
                let front = guiDriver.frontmostAppInfo()
                return await attachDiscoveryHintIfNeeded(
                    to: (false, [
                        "status": "ok",
                        "frontmost_app": cap.frontmostApp,
                        "frontmost_title": cap.frontmostTitle,
                        "width": cap.width,
                        "height": cap.height,
                        "screen_width": cap.screenWidth,
                        "screen_height": cap.screenHeight,
                        "image_path": cap.imagePath,
                        "_image_base64": cap.jpegBase64,
                        "_image_mime_type": "image/jpeg"
                    ]),
                    appName: cap.frontmostApp,
                    bundleIdentifier: front.bundleIdentifier
                )
            case .failure(let err):
                return (true, ["status": "refused", "error": err.rawValue, "message": "Screen capture failed: \(err.rawValue)."])
            }

        case .click(let x, let y, let button, let clicks):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Click \(button) (\(Int(x)), \(Int(y)))"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.click(x: x, y: y, button: button, clicks: clicks)
            if !outcome.isError { onVisualFeedback?((x, y), clicks == 2 ? "Double click" : (button == "right" ? "Right click" : "Click")) }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .typeText(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            let front = guiDriver.frontmostAppInfo()
            if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to type into blocked app."])
            }
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused Field" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: submit ? "Type text and press Return" : "Type text",
                exactText: text
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.typeText(text, submit: submit)
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .pasteText(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            let front = guiDriver.frontmostAppInfo()
            if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to paste into blocked app."])
            }
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused Field" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: submit ? "Paste text and press Return" : "Paste text",
                exactText: text
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.pasteText(text, submit: submit)
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .pressKey(let combo):
            let front = guiDriver.frontmostAppInfo()
            if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to send key combo to blocked app."])
            }
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused App" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Press key \(combo)"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.pressKey(combo: combo)
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .scroll(let x, let y, let dx, let dy):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Scroll (\(dx), \(dy))"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.scroll(x: x, y: y, dx: dx, dy: dy)
            if !outcome.isError { onVisualFeedback?((x, y), "Scroll") }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .drag(let x1, let y1, let x2, let y2):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Drag (\(Int(x1)), \(Int(y1))) → (\(Int(x2)), \(Int(y2)))"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.drag(x1: x1, y1: y1, x2: x2, y2: y2)
            if !outcome.isError { onVisualFeedback?((x2, y2), "Drag") }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .moveMouse(let x, let y):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Move mouse (\(Int(x)), \(Int(y)))"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.moveMouse(x: x, y: y)
            if !outcome.isError { onVisualFeedback?((x, y), "Move") }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .memoryRecall(let query, let app):
            guard let memoryPreferences, memoryPreferences.isMemoryEnabled else {
                return (true, ["status": "refused", "error": "memory_disabled", "message": "Shared memory is disabled in Settings → Memory."])
            }
            guard let memoryBuilder else {
                return (true, ["status": "refused", "error": "memory_unavailable", "message": "Shared memory is unavailable in this session."])
            }
            let front = guiDriver.frontmostAppInfo()
            let targetApp = app ?? (front.appName.isEmpty ? nil : front.appName)
            let targetBundle = (app == nil) ? front.bundleIdentifier : nil
            let request = MemoryContextRequest(
                scopes: [.global, .app],
                appName: targetApp,
                bundleIdentifier: targetBundle,
                userPrompt: query,
                backendID: nil,
                maxBytes: MemoryContextBuilder.defaultSessionMaxBytes,
                includeBuiltInSkill: targetApp != nil
            )
            let result = await memoryBuilder.build(request)
            return (false, [
                "status": "ok",
                "memory": result?.text ?? "",
                "entry_count": result?.usedEntryIDs.count ?? 0
            ])

        case .memoryRemember(let scopeStr, let kindStr, let text, let app):
            guard let memoryPreferences, memoryPreferences.isMemoryEnabled else {
                return (true, ["status": "refused", "error": "memory_disabled", "message": "Shared memory is disabled in Settings → Memory."])
            }
            guard let memoryGuard else {
                return (true, ["status": "refused", "error": "memory_unavailable", "message": "Shared memory is unavailable in this session."])
            }
            let memScope: MemoryScope = (scopeStr == "global") ? .global : .app
            let memKind: MemoryKind = MemoryKind(rawValue: kindStr) ?? .tip
            let front = guiDriver.frontmostAppInfo()
            let targetAppName: String?
            let targetBundle: String?
            if memScope == .global {
                targetAppName = nil
                targetBundle = nil
            } else {
                targetAppName = app ?? front.appName
                targetBundle = (app == nil) ? front.bundleIdentifier : nil
            }

            // Evaluate via write guard BEFORE requesting approval or touching the database.
            let eval = memoryGuard.evaluate(
                scope: memScope,
                appName: targetAppName,
                bundleIdentifier: targetBundle,
                kind: memKind,
                text: text
            )
            if let reason = eval.rejectionReason {
                return (true, [
                    "status": "refused",
                    "error": reason.rawValue,
                    "message": "Memory entry rejected (\(reason.rawValue))."
                ])
            }

            let startGen = await generationProvider()
            if memScope == .global {
                // Global facts proposed by an agent ALWAYS require explicit user approval.
                let decision = await approvalGate.requestApproval(
                    generation: startGen,
                    call: call,
                    appName: "FreeJump Memory",
                    windowTitle: "Global fact",
                    operationLabel: "Save global memory (\(memKind.rawValue))",
                    exactText: eval.sanitizedText
                )
                guard decision == .approved else {
                    return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
                }
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before saving memory."])
            }

            let writeOutcome = await memoryGuard.write(
                scope: memScope,
                appName: targetAppName,
                bundleIdentifier: targetBundle,
                kind: memKind,
                text: eval.sanitizedText,
                sourceBackend: "mcp",
                source: .agent
            )
            switch writeOutcome {
            case .saved(let entry):
                return (false, ["status": "saved", "id": entry.id, "scope": entry.scope.rawValue, "message": "Saved memory entry."])
            case .duplicate(let entry):
                return (false, ["status": "duplicate", "id": entry.id, "scope": entry.scope.rawValue, "message": "Memory entry already exists."])
            case .rejected(let reason):
                return (true, ["status": "refused", "error": reason.rawValue, "message": "Memory entry rejected (\(reason.rawValue))."])
            }
        }
    }

    /// Executes a numbered actionable element command (`click #N`, `press #N`, `focus #N`, `type #N "text"`)
    /// through the same Smart Auto-Approval / one-use ApprovalGate and visual feedback pipeline.
    public func executeElementAction(
        id: Int,
        action: ElementActionKind,
        element: ActionableElement?
    ) async -> (isError: Bool, payload: [String: Any]) {
        guard let element else {
            return (true, ["status": "refused", "error": "stale_element_ref", "message": "Element #\(id) is not in the latest element table."])
        }
        let startGen = await generationProvider()
        let syntheticCall: ValidatedMacToolCall
        let opLabel: String
        let exactText: String?
        switch action {
        case .press:
            syntheticCall = .press(elementRef: "el_table_\(id)")
            opLabel = "Press #\(id) \(element.shortRole)"
            exactText = nil
        case .focus:
            syntheticCall = .press(elementRef: "el_table_\(id)")
            opLabel = "Focus #\(id) \(element.shortRole)"
            exactText = nil
        case .type(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            syntheticCall = .typeText(text: text, submit: submit)
            opLabel = submit ? "Type into #\(id) and press Return" : "Type into #\(id)"
            exactText = text
        case .paste(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            syntheticCall = .pasteText(text: text, submit: submit)
            opLabel = submit ? "Paste into #\(id) and press Return" : "Paste into #\(id)"
            exactText = text
        case .secondaryAction(let actionName):
            syntheticCall = .press(elementRef: "el_table_\(id)")
            opLabel = "Action \(actionName) on #\(id) \(element.shortRole)"
            exactText = nil
        }
        let front = guiDriver.frontmostAppInfo()
        let decision = await approveOrAutoApprove(
            generation: startGen,
            call: syntheticCall,
            appName: front.appName.isEmpty ? "Screen" : front.appName,
            windowTitle: front.windowTitle,
            elementRole: element.role,
            elementLabel: element.label,
            dialogContext: element.dialogContext,
            operationLabel: opLabel,
            exactText: exactText
        )
        guard decision == .approved else {
            return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
        }
        guard await generationProvider() == startGen else {
            return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
        }
        let outcome = guiDriver.actOnElement(id: id, action: action)
        if !outcome.isError {
            let short = element.label.isEmpty ? "#\(id)" : "#\(id) \(element.label.prefix(18))"
            onVisualFeedback?((element.centerX, element.centerY), short)
        }
        return (outcome.isError, ["status": outcome.statusString, "message": outcome.message])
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
