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
/// pre-dispatch revalidation, typed presence emission, and verified AX / native GUI
/// execution with zero automatic retries.
public final class VerifiedActionExecutor: @unchecked Sendable {
    private let scope: WindowScopeManager
    private let approvalGate: ApprovalGate
    private let guiDriver: any MacGUIDriver
    private let generationProvider: @Sendable () async -> UInt64
    private let autoApproveSafeActionsProvider: @Sendable () async -> Bool
    private let presenceSink: (any AgentPresenceSink)?
    private let backendProvider: @Sendable () -> AgentPresenceBackend
    private let preActionLeadDelayProvider: @Sendable (_ isPointerTool: Bool) -> UInt64
    private let workerID: String?
    private let workerName: String?
    private let workerColorIndex: Int?
    private let allowedResourceClasses: Set<ToolResourceClass>?
    private let resourceBroker: ResourceBroker?
    private let onPlanProposed: (@Sendable (SubtaskPlan) async -> Void)?
    private let memoryStore: SharedMemoryStore?
    private let memoryGuard: MemoryWriteGuard?
    private let memoryBuilder: MemoryContextBuilder?
    private let memoryPreferences: (any MemoryPreferencesProvider)?
    private let discoveryHook: AppDiscoveryHook?
    private let apiTierDriver: any APITierDriver
    private let chromiumTierDriver: any ChromiumTierDriver
    private let targetPIDProvider: (@Sendable () -> pid_t?)?
    private let permissionModeProvider: (@Sendable () -> PermissionMode)?
    private let auditLog: ActionAuditLog?

    public init(
        scope: WindowScopeManager,
        approvalGate: ApprovalGate,
        guiDriver: any MacGUIDriver = LiveMacGUIDriver(),
        generationProvider: @escaping @Sendable () async -> UInt64,
        autoApproveSafeActionsProvider: @escaping @Sendable () async -> Bool = { false },
        presenceSink: (any AgentPresenceSink)? = nil,
        backendProvider: @escaping @Sendable () -> AgentPresenceBackend = { .local },
        preActionLeadDelayProvider: @escaping @Sendable (_ isPointerTool: Bool) -> UInt64 = { _ in 0 },
        workerID: String? = nil,
        workerName: String? = nil,
        workerColorIndex: Int? = nil,
        allowedResourceClasses: Set<ToolResourceClass>? = nil,
        resourceBroker: ResourceBroker? = nil,
        onPlanProposed: (@Sendable (SubtaskPlan) async -> Void)? = nil,
        memoryStore: SharedMemoryStore? = nil,
        memoryGuard: MemoryWriteGuard? = nil,
        memoryBuilder: MemoryContextBuilder? = nil,
        memoryPreferences: (any MemoryPreferencesProvider)? = nil,
        discoveryHook: AppDiscoveryHook? = nil,
        apiTierDriver: any APITierDriver = LiveAPITierDriver.shared,
        chromiumTierDriver: any ChromiumTierDriver = LiveChromiumTierDriver.shared,
        targetPIDProvider: (@Sendable () -> pid_t?)? = nil,
        permissionModeProvider: (@Sendable () -> PermissionMode)? = nil,
        auditLog: ActionAuditLog? = ActionAuditLog.shared
    ) {
        self.scope = scope
        self.approvalGate = approvalGate
        self.guiDriver = guiDriver
        self.generationProvider = generationProvider
        self.autoApproveSafeActionsProvider = autoApproveSafeActionsProvider
        self.presenceSink = presenceSink
        self.backendProvider = backendProvider
        self.preActionLeadDelayProvider = preActionLeadDelayProvider
        self.workerID = workerID
        self.workerName = workerName
        self.workerColorIndex = workerColorIndex
        self.allowedResourceClasses = allowedResourceClasses
        self.resourceBroker = resourceBroker
        self.onPlanProposed = onPlanProposed
        self.memoryStore = memoryStore
        self.memoryPreferences = memoryPreferences
        self.apiTierDriver = apiTierDriver
        self.chromiumTierDriver = chromiumTierDriver
        self.targetPIDProvider = targetPIDProvider
        self.permissionModeProvider = permissionModeProvider
        self.auditLog = auditLog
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

    private func emitPresence(
        generation: UInt64,
        phase: AgentPresencePhase,
        point: AgentPresencePoint? = nil,
        targetRect: AgentPresenceRect? = nil,
        label: String,
        toolKind: String,
        appName: String? = nil,
        bundleIdentifier: String? = nil,
        isSecureField: Bool = false
    ) async {
        guard let presenceSink else { return }
        guard await generationProvider() == generation else { return }

        let suppressed = PresenceLabelSanitiser.shouldSuppressTargetRect(
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            isSecureField: isSecureField
        )
        let safeLabel: String
        if WindowScopeManager.isBlockedApp(bundleIdentifier: bundleIdentifier, appName: appName ?? "") {
            safeLabel = PresenceLabelSanitiser.protectedAppLabel
        } else if isSecureField {
            safeLabel = PresenceLabelSanitiser.secureFieldLabel
        } else {
            safeLabel = PresenceLabelSanitiser.sanitizeRaw(label)
        }
        let safeRect = suppressed ? nil : targetRect?.clamped()
        let safePoint = suppressed ? nil : (point ?? safeRect?.center)

        var holdsFG = (workerID == nil)
        if let workerID, let resourceBroker {
            holdsFG = (await resourceBroker.currentForegroundHolder() == workerID)
        }

        presenceSink.emit(AgentPresenceEvent(
            generation: generation,
            phase: phase,
            point: safePoint,
            targetRect: safeRect,
            label: safeLabel,
            toolKind: toolKind,
            backend: backendProvider(),
            appName: appName,
            workerID: workerID,
            workerName: workerName,
            workerColorIndex: workerColorIndex,
            holdsForegroundLease: holdsFG
        ))
    }

    private func frontmostPresenceRect() -> AgentPresenceRect? {
        guard let cg = guiDriver.frontmostWindowFrame() else { return nil }
        return AgentPresenceRect(
            x: Double(cg.origin.x),
            y: Double(cg.origin.y),
            width: Double(cg.size.width),
            height: Double(cg.size.height)
        ).clamped()
    }

    private func leadBeforePointerActionIfNeeded(generation: UInt64, isPointerTool: Bool) async -> Bool {
        let delayNS = preActionLeadDelayProvider(isPointerTool)
        if delayNS > 0 {
            try? await Task.sleep(nanoseconds: delayNS)
        }
        return await generationProvider() == generation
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
        exactText: String? = nil,
        presencePoint: AgentPresencePoint? = nil,
        presenceRect: AgentPresenceRect? = nil,
        presenceLabel: String,
        toolKind: String,
        bundleIdentifier: String? = nil,
        isSecureField: Bool = false
    ) async -> MacApprovalDecision {
        // Respect Dry-run mode: never execute mutating actions; preview via presence highlight instead.
        if let mode = permissionModeProvider?(), mode == .dryRun, call.name.isMutating {
            await emitPresence(
                generation: startGen,
                phase: .looking,
                point: presencePoint,
                targetRect: presenceRect,
                label: "Preview: \(presenceLabel)",
                toolKind: toolKind,
                appName: appName.isEmpty ? nil : appName,
                bundleIdentifier: bundleIdentifier,
                isSecureField: isSecureField
            )
            await auditLog?.record(
                appName: appName,
                toolName: toolKind,
                actionCategory: "dry_run_preview",
                executionPath: "dry_run",
                approvalDecision: "preview_only",
                outcome: "skipped"
            )
            return .denied(reason: "Dry-run preview mode: action '\(operationLabel)' was previewed and not executed.")
        }

        // Enforce per-app trust overrides and custom blocklist.
        if let effectiveMode = AppTrustPolicyStore.shared.effectivePermissionMode(
            forApp: appName,
            bundleIdentifier: bundleIdentifier,
            defaultMode: permissionModeProvider?() ?? .ask
        ) {
            if effectiveMode == .readOnly && call.name.isMutating {
                return .denied(reason: "App '\(appName)' is set to Read-only in App Trust Policy.")
            }
            if effectiveMode == .dryRun && call.name.isMutating {
                return .denied(reason: "Dry-run preview for '\(appName)': action '\(operationLabel)' was not executed.")
            }
            if effectiveMode == .auto && call.name.isMutating {
                let classification = IrreversibleActionClassifier.classify(
                    call: call,
                    elementRole: elementRole,
                    elementLabel: elementLabel,
                    dialogTitle: dialogContext
                )
                if classification == nil {
                    guard await generationProvider() == startGen else { return .invalidated }
                    await auditLog?.record(
                        appName: appName,
                        toolName: toolKind,
                        actionCategory: call.name.resourceClass.rawValue,
                        executionPath: "per_app_auto",
                        approvalDecision: "auto",
                        outcome: "approved"
                    )
                    return .approved
                }
            }
        } else if !appName.isEmpty && appName != "Screen" && appName != "Shortcuts" && appName != "AppleScript" {
            return .denied(reason: "App '\(appName)' is blocked by App Trust Policy.")
        }

        let classification = IrreversibleActionClassifier.classify(
            call: call,
            elementRole: elementRole,
            elementLabel: elementLabel,
            dialogTitle: dialogContext
        )
        let effectiveDefaultAuto = await autoApproveSafeActionsProvider()
        let perAppOverride = AppTrustPolicyStore.shared.effectivePermissionMode(
            forApp: appName,
            bundleIdentifier: bundleIdentifier,
            defaultMode: effectiveDefaultAuto ? .auto : .ask
        )
        let autoAllowed = (perAppOverride == .auto) && (classification == nil)
        if autoAllowed {
            guard await generationProvider() == startGen else {
                return .invalidated
            }
            return .approved
        }

        await emitPresence(
            generation: startGen,
            phase: .awaitingApproval,
            point: presencePoint,
            targetRect: presenceRect,
            label: presenceLabel,
            toolKind: toolKind,
            appName: appName.isEmpty ? nil : appName,
            bundleIdentifier: bundleIdentifier,
            isSecureField: isSecureField
        )

        let decision = await approvalGate.requestApproval(
            generation: startGen,
            call: call,
            appName: appName,
            windowTitle: windowTitle,
            elementRole: elementRole,
            elementLabel: elementLabel,
            operationLabel: operationLabel,
            exactText: exactText,
            workerID: workerID,
            workerName: workerName,
            isReadOnly: !call.name.isMutating && call.name.resourceClass != .foreground,
            irreversibleCategory: classification?.category,
            countdownSeconds: classification?.countdownSeconds ?? 0
        )
        if decision != .approved {
            let reasonLabel: String
            switch decision {
            case .denied: reasonLabel = "Denied"
            case .timedOut: reasonLabel = "Approval expired"
            case .invalidated: reasonLabel = "Cancelled"
            case .approved: reasonLabel = ""
            }
            await emitPresence(
                generation: startGen,
                phase: .failed,
                point: presencePoint,
                targetRect: presenceRect,
                label: reasonLabel,
                toolKind: toolKind,
                appName: appName.isEmpty ? nil : appName,
                bundleIdentifier: bundleIdentifier,
                isSecureField: isSecureField
            )
        }
        return decision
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

        // Enforce per-worker tool resource class allow-list.
        if let allowedResourceClasses, !allowedResourceClasses.contains(call.name.resourceClass) {
            return (true, [
                "status": "refused",
                "error": "tool_not_allowed_for_worker",
                "message": "Tool '\(call.name.rawValue)' (\(call.name.resourceClass.rawValue)) is outside this worker's allow-list."
            ])
        }

        switch call {
        case .listScopedWindows:
            let startGen = await generationProvider()
            await emitPresence(
                generation: startGen,
                phase: .looking,
                label: "Listing windows",
                toolKind: MacToolName.listScopedWindows.rawValue
            )
            guard scope.isTrusted else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Accessibility required",
                    toolKind: MacToolName.listScopedWindows.rawValue
                )
                return (true, ["status": "refused", "error": WindowScopeError.accessibilityDenied.rawValue, "message": "Accessibility permission is not granted for FreeJump.app."])
            }
            let windows = scope.ensureAutoScopeIfEmpty()
            let list = windows.map { w in
                ["window_ref": w.windowRef, "app_name": w.appName, "title": w.title]
            }
            await emitPresence(
                generation: startGen,
                phase: .done,
                label: "Listed windows",
                toolKind: MacToolName.listScopedWindows.rawValue
            )
            return (false, ["status": "ok", "windows": list])

        case .readWindow(let windowRef):
            let startGen = await generationProvider()
            let targetRect = scope.windowFrame(windowRef: windowRef)
            let resolvedInfo = try? scope.resolveWindow(windowRef: windowRef)
            let lookLabel = PresenceLabelSanitiser.label(
                actionVerb: "Reading",
                appName: resolvedInfo?.info.appName,
                bundleIdentifier: resolvedInfo?.identity.bundleIdentifier
            )
            await emitPresence(
                generation: startGen,
                phase: .looking,
                targetRect: targetRect,
                label: lookLabel.isEmpty ? "Reading window" : lookLabel,
                toolKind: MacToolName.readWindow.rawValue,
                appName: resolvedInfo?.info.appName,
                bundleIdentifier: resolvedInfo?.identity.bundleIdentifier
            )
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
                let doneLabel = PresenceLabelSanitiser.label(
                    actionVerb: "Read",
                    appName: snapshot.appName,
                    bundleIdentifier: resolvedInfo?.identity.bundleIdentifier
                )
                await emitPresence(
                    generation: startGen,
                    phase: .done,
                    targetRect: targetRect,
                    label: doneLabel.isEmpty ? "Read window" : doneLabel,
                    toolKind: MacToolName.readWindow.rawValue,
                    appName: snapshot.appName,
                    bundleIdentifier: resolvedInfo?.identity.bundleIdentifier
                )
                let front = guiDriver.frontmostAppInfo()
                return await attachDiscoveryHintIfNeeded(to: result, appName: snapshot.appName, bundleIdentifier: front.appName == snapshot.appName ? front.bundleIdentifier : nil)
            } catch let error as WindowScopeError {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    targetRect: targetRect,
                    label: "Read failed",
                    toolKind: MacToolName.readWindow.rawValue,
                    appName: resolvedInfo?.info.appName,
                    bundleIdentifier: resolvedInfo?.identity.bundleIdentifier
                )
                return (true, ["status": "refused", "error": error.rawValue, "message": "Could not read window: \(error.rawValue)."])
            } catch {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    targetRect: targetRect,
                    label: "Read failed",
                    toolKind: MacToolName.readWindow.rawValue
                )
                return (true, ["status": "refused", "error": "snapshot_unavailable", "message": "Could not read window."])
            }

        case .focusWindow(let windowRef):
            let startGen = await generationProvider()
            let initialTarget: WindowScopeManager.ResolvedWindowTarget
            do {
                initialTarget = try scope.resolveWindow(windowRef: windowRef)
            } catch let error as WindowScopeError {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Window unavailable",
                    toolKind: MacToolName.focusWindow.rawValue
                )
                return (true, ["status": "refused", "error": error.rawValue, "message": "Window is not valid for focus: \(error.rawValue)."])
            } catch {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Window unavailable",
                    toolKind: MacToolName.focusWindow.rawValue
                )
                return (true, ["status": "refused", "error": "window_not_in_scope", "message": "Window is not in scope."])
            }

            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Focus",
                appName: initialTarget.info.appName,
                bundleIdentifier: initialTarget.identity.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: initialTarget.info.appName,
                windowTitle: initialTarget.info.title,
                operationLabel: "Focus window",
                presenceRect: initialTarget.windowFrame,
                presenceLabel: actionLabel,
                toolKind: MacToolName.focusWindow.rawValue,
                bundleIdentifier: initialTarget.identity.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let finalTarget = try? scope.resolveWindow(windowRef: windowRef) else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Window changed",
                    toolKind: MacToolName.focusWindow.rawValue,
                    appName: initialTarget.info.appName,
                    bundleIdentifier: initialTarget.identity.bundleIdentifier
                )
                return (true, ["status": "refused", "error": "window_closed_or_changed", "message": "Window changed before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                targetRect: finalTarget.windowFrame,
                label: actionLabel,
                toolKind: MacToolName.focusWindow.rawValue,
                appName: finalTarget.info.appName,
                bundleIdentifier: finalTarget.identity.bundleIdentifier
            )
            let outcome = scope.executeFocusWindow(target: finalTarget)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                targetRect: finalTarget.windowFrame,
                label: outcome.isError ? "Focus failed" : actionLabel,
                toolKind: MacToolName.focusWindow.rawValue,
                appName: finalTarget.info.appName,
                bundleIdentifier: finalTarget.identity.bundleIdentifier
            )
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
                let isSec = (error == .secureFieldForbidden)
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: isSec ? PresenceLabelSanitiser.secureFieldLabel : "Element unavailable",
                    toolKind: MacToolName.press.rawValue,
                    isSecureField: isSec
                )
                return (true, ["status": "refused", "error": error.rawValue, "message": "Element is not valid for press: \(error.rawValue)."])
            } catch {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Element unavailable",
                    toolKind: MacToolName.press.rawValue
                )
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Element ref is invalid or expired."])
            }

            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Press",
                role: initialTarget.node.role,
                title: initialTarget.node.label,
                appName: initialTarget.window.info.appName,
                bundleIdentifier: initialTarget.window.identity.bundleIdentifier,
                isSecureField: initialTarget.node.isSecure
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: initialTarget.window.info.appName,
                windowTitle: initialTarget.window.info.title,
                elementRole: initialTarget.node.role,
                elementLabel: initialTarget.node.label,
                operationLabel: "Press",
                presencePoint: initialTarget.node.frame?.center,
                presenceRect: initialTarget.node.frame,
                presenceLabel: actionLabel,
                toolKind: MacToolName.press.rawValue,
                bundleIdentifier: initialTarget.window.identity.bundleIdentifier,
                isSecureField: initialTarget.node.isSecure
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let finalTarget = try? scope.resolveElement(elementRef: elementRef, requireNonSecure: true) else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Target changed",
                    toolKind: MacToolName.press.rawValue,
                    appName: initialTarget.window.info.appName,
                    bundleIdentifier: initialTarget.window.identity.bundleIdentifier
                )
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Target changed or expired before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                point: finalTarget.node.frame?.center,
                targetRect: finalTarget.node.frame,
                label: actionLabel,
                toolKind: MacToolName.press.rawValue,
                appName: finalTarget.window.info.appName,
                bundleIdentifier: finalTarget.window.identity.bundleIdentifier,
                isSecureField: finalTarget.node.isSecure
            )
            let outcome = scope.executePress(target: finalTarget)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                point: finalTarget.node.frame?.center,
                targetRect: finalTarget.node.frame,
                label: outcome.isError ? "Press failed" : actionLabel,
                toolKind: MacToolName.press.rawValue,
                appName: finalTarget.window.info.appName,
                bundleIdentifier: finalTarget.window.identity.bundleIdentifier,
                isSecureField: finalTarget.node.isSecure
            )
            return (outcome.isError, [
                "status": outcome.statusString,
                "message": outcome.message,
                "execution_path": ActionExecutionPath.backgroundAX.rawValue
            ])

        case .setValue(let elementRef, let text):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            let startGen = await generationProvider()
            let initialTarget: WindowScopeManager.ResolvedElementTarget
            do {
                initialTarget = try scope.resolveElement(elementRef: elementRef, requireNonSecure: true)
            } catch let error as WindowScopeError {
                let isSec = (error == .secureFieldForbidden)
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: isSec ? PresenceLabelSanitiser.secureFieldLabel : "Field unavailable",
                    toolKind: MacToolName.setValue.rawValue,
                    isSecureField: isSec
                )
                return (true, ["status": "refused", "error": error.rawValue, "message": "Element is not valid for set_value: \(error.rawValue)."])
            } catch {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Field unavailable",
                    toolKind: MacToolName.setValue.rawValue
                )
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Element ref is invalid or expired."])
            }

            // NEVER pass typed text or field value into presence labels.
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Typing in",
                role: initialTarget.node.role,
                title: initialTarget.node.label,
                appName: initialTarget.window.info.appName,
                bundleIdentifier: initialTarget.window.identity.bundleIdentifier,
                isSecureField: initialTarget.node.isSecure
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: initialTarget.window.info.appName,
                windowTitle: initialTarget.window.info.title,
                elementRole: initialTarget.node.role,
                elementLabel: initialTarget.node.label,
                operationLabel: "Set value",
                exactText: text,
                presencePoint: initialTarget.node.frame?.center,
                presenceRect: initialTarget.node.frame,
                presenceLabel: actionLabel,
                toolKind: MacToolName.setValue.rawValue,
                bundleIdentifier: initialTarget.window.identity.bundleIdentifier,
                isSecureField: initialTarget.node.isSecure
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let finalTarget = try? scope.resolveElement(elementRef: elementRef, requireNonSecure: true) else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Target changed",
                    toolKind: MacToolName.setValue.rawValue,
                    appName: initialTarget.window.info.appName,
                    bundleIdentifier: initialTarget.window.identity.bundleIdentifier
                )
                return (true, ["status": "refused", "error": "stale_element_ref", "message": "Target changed or expired before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                point: finalTarget.node.frame?.center,
                targetRect: finalTarget.node.frame,
                label: actionLabel,
                toolKind: MacToolName.setValue.rawValue,
                appName: finalTarget.window.info.appName,
                bundleIdentifier: finalTarget.window.identity.bundleIdentifier,
                isSecureField: finalTarget.node.isSecure
            )
            let outcome = scope.executeSetValue(target: finalTarget, text: text)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                point: finalTarget.node.frame?.center,
                targetRect: finalTarget.node.frame,
                label: outcome.isError ? "Edit failed" : actionLabel,
                toolKind: MacToolName.setValue.rawValue,
                appName: finalTarget.window.info.appName,
                bundleIdentifier: finalTarget.window.identity.bundleIdentifier,
                isSecureField: finalTarget.node.isSecure
            )
            return (outcome.isError, [
                "status": outcome.statusString,
                "message": outcome.message,
                "execution_path": ActionExecutionPath.backgroundAX.rawValue
            ])

        case .openApp(let appName):
            if WindowScopeManager.isBlockedApp(bundleIdentifier: nil, appName: appName) {
                let startGen = await generationProvider()
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: PresenceLabelSanitiser.protectedAppLabel,
                    toolKind: MacToolName.openApp.rawValue,
                    appName: appName
                )
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to open blocked password manager app."])
            }
            let startGen = await generationProvider()
            let actionLabel = PresenceLabelSanitiser.label(actionVerb: "Opening", appName: appName)
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: appName,
                windowTitle: "",
                operationLabel: "Open app",
                presenceLabel: actionLabel,
                toolKind: MacToolName.openApp.rawValue
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                label: actionLabel,
                toolKind: MacToolName.openApp.rawValue,
                appName: appName
            )
            let outcome = guiDriver.openApp(name: appName)
            let front = guiDriver.frontmostAppInfo()
            let winRect = outcome.isError ? nil : frontmostPresenceRect()
            let hintApp = front.appName.isEmpty ? appName : front.appName
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                targetRect: winRect,
                label: outcome.isError ? "Open failed" : PresenceLabelSanitiser.label(actionVerb: "Opened", appName: hintApp, bundleIdentifier: front.bundleIdentifier),
                toolKind: MacToolName.openApp.rawValue,
                appName: hintApp,
                bundleIdentifier: front.bundleIdentifier
            )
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
                let startGen = await generationProvider()
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: PresenceLabelSanitiser.protectedAppLabel,
                    toolKind: MacToolName.openURL.rawValue,
                    appName: appName
                )
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to open URL in blocked app."])
            }
            let startGen = await generationProvider()
            let hostLabel = PresenceLabelSanitiser.label(actionVerb: "Opening", title: url.host ?? "URL", appName: appName)
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: appName ?? "Default Browser",
                windowTitle: urlString,
                operationLabel: "Open URL",
                exactText: urlString,
                presenceLabel: hostLabel,
                toolKind: MacToolName.openURL.rawValue
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                label: hostLabel,
                toolKind: MacToolName.openURL.rawValue,
                appName: appName
            )
            let outcome = guiDriver.openURL(url, appName: appName)
            let front = guiDriver.frontmostAppInfo()
            let winRect = outcome.isError ? nil : frontmostPresenceRect()
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                targetRect: winRect,
                label: outcome.isError ? "Open URL failed" : hostLabel,
                toolKind: MacToolName.openURL.rawValue,
                appName: front.appName.isEmpty ? appName : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            return (outcome.isError, ["status": outcome.statusString, "message": outcome.message])

        case .captureScreen(let windowRef, let maxWidth, let previousFrameHash):
            let startGen = await generationProvider()
            var targetPID: pid_t? = nil
            var targetRect: AgentPresenceRect? = nil
            var resolvedAppName: String? = nil
            var resolvedBundle: String? = nil
            if let windowRef {
                guard let pid = scope.pidForScopedWindow(windowRef) else {
                    await emitPresence(
                        generation: startGen,
                        phase: .failed,
                        label: "Window unavailable",
                        toolKind: MacToolName.captureScreen.rawValue
                    )
                    return (true, ["status": "refused", "error": "window_not_in_scope", "message": "Window is not in scope."])
                }
                targetPID = pid
                targetRect = scope.windowFrame(windowRef: windowRef)
                if let resolved = try? scope.resolveWindow(windowRef: windowRef) {
                    resolvedAppName = resolved.info.appName
                    resolvedBundle = resolved.identity.bundleIdentifier
                }
            } else {
                let front = guiDriver.frontmostAppInfo()
                resolvedAppName = front.appName.isEmpty ? nil : front.appName
                resolvedBundle = front.bundleIdentifier
                targetRect = frontmostPresenceRect()
            }
            let viewLabel = PresenceLabelSanitiser.label(
                actionVerb: "Viewing",
                appName: resolvedAppName,
                bundleIdentifier: resolvedBundle
            )
            await emitPresence(
                generation: startGen,
                phase: .looking,
                targetRect: targetRect,
                label: viewLabel.isEmpty ? "Viewing screen" : viewLabel,
                toolKind: MacToolName.captureScreen.rawValue,
                appName: resolvedAppName,
                bundleIdentifier: resolvedBundle
            )
            switch await guiDriver.captureScreen(windowPID: targetPID, maxWidth: maxWidth) {
            case .success(let cap):
                let front = guiDriver.frontmostAppInfo()
                let changed = previousFrameHash.map { $0.lowercased() != cap.frameHash.lowercased() } ?? true
                await emitPresence(
                    generation: startGen,
                    phase: .done,
                    targetRect: targetRect,
                    label: PresenceLabelSanitiser.label(actionVerb: changed ? "Viewed" : "Unchanged", appName: cap.frontmostApp, bundleIdentifier: front.bundleIdentifier),
                    toolKind: MacToolName.captureScreen.rawValue,
                    appName: cap.frontmostApp,
                    bundleIdentifier: front.bundleIdentifier
                )
                if !changed {
                    return (false, [
                        "status": "unchanged",
                        "changed": false,
                        "frame_hash": cap.frameHash,
                        "frontmost_app": cap.frontmostApp,
                        "frontmost_title": cap.frontmostTitle,
                        "message": "Screen frame unchanged since previous_frame_hash."
                    ])
                }
                return await attachDiscoveryHintIfNeeded(
                    to: (false, [
                        "status": "ok",
                        "changed": true,
                        "frame_hash": cap.frameHash,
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
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    targetRect: targetRect,
                    label: "Capture failed",
                    toolKind: MacToolName.captureScreen.rawValue,
                    appName: resolvedAppName,
                    bundleIdentifier: resolvedBundle
                )
                return (true, ["status": "refused", "error": err.rawValue, "message": "Screen capture failed: \(err.rawValue)."])
            }

        case .click(let x, let y, let button, let clicks):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let pt = AgentPresencePoint(x: x, y: y)
            let clickVerb = clicks == 2 ? "Double click" : (button == "right" ? "Right click" : "Click")
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: clickVerb,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Click \(button) (\(Int(x)), \(Int(y)))",
                presencePoint: pt,
                presenceLabel: actionLabel,
                toolKind: MacToolName.click.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                point: pt,
                label: actionLabel,
                toolKind: MacToolName.click.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            guard await leadBeforePointerActionIfNeeded(generation: startGen, isPointerTool: true) else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.click(x: x, y: y, button: button, clicks: clicks)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                point: pt,
                label: outcome.isError ? "Click failed" : actionLabel,
                toolKind: MacToolName.click.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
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
            let startGen = await generationProvider()
            if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: PresenceLabelSanitiser.protectedAppLabel,
                    toolKind: MacToolName.typeText.rawValue,
                    appName: front.appName,
                    bundleIdentifier: front.bundleIdentifier
                )
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to type into blocked app."])
            }
            let winRect = frontmostPresenceRect()
            // NEVER include `text` in presence labels.
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Typing in",
                appName: front.appName.isEmpty ? "field" : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused Field" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: submit ? "Type text and press Return" : "Type text",
                exactText: text,
                presenceRect: winRect,
                presenceLabel: actionLabel,
                toolKind: MacToolName.typeText.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                targetRect: winRect,
                label: actionLabel,
                toolKind: MacToolName.typeText.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let outcome: VerifiedActionOutcome
            let execPath: ActionExecutionPath
            let fallbackReason: String?
            if let pid = targetPIDProvider?(),
               let bgOutcome = guiDriver.backgroundTypeText(pid: pid, text: text, submit: submit) {
                outcome = bgOutcome
                execPath = .backgroundPIDEvent
                fallbackReason = nil
            } else {
                outcome = guiDriver.typeText(text, submit: submit)
                execPath = .foreground
                fallbackReason = targetPIDProvider?() == nil ? "No background target PID available." : "Background PID event delivery unavailable for target."
            }
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                targetRect: winRect,
                label: outcome.isError ? "Type failed" : actionLabel,
                toolKind: MacToolName.typeText.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            var payload: [String: Any] = [
                "status": outcome.statusString,
                "message": outcome.message,
                "execution_path": execPath.rawValue
            ]
            if let fallbackReason {
                payload["fallback_reason"] = fallbackReason
            }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, payload),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .pasteText(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            let front = guiDriver.frontmostAppInfo()
            let startGen = await generationProvider()
            if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: PresenceLabelSanitiser.protectedAppLabel,
                    toolKind: MacToolName.pasteText.rawValue,
                    appName: front.appName,
                    bundleIdentifier: front.bundleIdentifier
                )
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to paste into blocked app."])
            }
            let winRect = frontmostPresenceRect()
            // NEVER include pasted `text` in presence labels.
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Pasting in",
                appName: front.appName.isEmpty ? "field" : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused Field" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: submit ? "Paste text and press Return" : "Paste text",
                exactText: text,
                presenceRect: winRect,
                presenceLabel: actionLabel,
                toolKind: MacToolName.pasteText.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                targetRect: winRect,
                label: actionLabel,
                toolKind: MacToolName.pasteText.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let outcome = guiDriver.pasteText(text, submit: submit)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                targetRect: winRect,
                label: outcome.isError ? "Paste failed" : actionLabel,
                toolKind: MacToolName.pasteText.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .pressKey(let combo):
            let front = guiDriver.frontmostAppInfo()
            let startGen = await generationProvider()
            if WindowScopeManager.isBlockedApp(bundleIdentifier: front.bundleIdentifier, appName: front.appName) {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: PresenceLabelSanitiser.protectedAppLabel,
                    toolKind: MacToolName.pressKey.rawValue,
                    appName: front.appName,
                    bundleIdentifier: front.bundleIdentifier
                )
                return (true, ["status": "refused", "error": "blocked_app", "message": "Refused to send key combo to blocked app."])
            }
            let winRect = frontmostPresenceRect()
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Pressing",
                title: combo,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused App" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Press key \(combo)",
                presenceRect: winRect,
                presenceLabel: actionLabel,
                toolKind: MacToolName.pressKey.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                targetRect: winRect,
                label: actionLabel,
                toolKind: MacToolName.pressKey.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let outcome: VerifiedActionOutcome
            let execPath: ActionExecutionPath
            let fallbackReason: String?
            if let pid = targetPIDProvider?(),
               let bgOutcome = guiDriver.backgroundPressKey(pid: pid, combo: combo) {
                outcome = bgOutcome
                execPath = .backgroundPIDEvent
                fallbackReason = nil
            } else {
                outcome = guiDriver.pressKey(combo: combo)
                execPath = .foreground
                fallbackReason = targetPIDProvider?() == nil ? "No background target PID available." : "Background PID event delivery unavailable for target."
            }
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                targetRect: winRect,
                label: outcome.isError ? "Key failed" : actionLabel,
                toolKind: MacToolName.pressKey.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            var payload: [String: Any] = [
                "status": outcome.statusString,
                "message": outcome.message,
                "execution_path": execPath.rawValue
            ]
            if let fallbackReason {
                payload["fallback_reason"] = fallbackReason
            }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, payload),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .scroll(let x, let y, let dx, let dy):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let pt = AgentPresencePoint(x: x, y: y)
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Scrolling",
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Scroll (\(dx), \(dy))",
                presencePoint: pt,
                presenceLabel: actionLabel,
                toolKind: MacToolName.scroll.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                point: pt,
                label: actionLabel,
                toolKind: MacToolName.scroll.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            guard await leadBeforePointerActionIfNeeded(generation: startGen, isPointerTool: true) else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.scroll(x: x, y: y, dx: dx, dy: dy)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                point: pt,
                label: outcome.isError ? "Scroll failed" : actionLabel,
                toolKind: MacToolName.scroll.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .drag(let x1, let y1, let x2, let y2):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let startPt = AgentPresencePoint(x: x1, y: y1)
            let endPt = AgentPresencePoint(x: x2, y: y2)
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Dragging",
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Drag (\(Int(x1)), \(Int(y1))) → (\(Int(x2)), \(Int(y2)))",
                presencePoint: startPt,
                presenceLabel: actionLabel,
                toolKind: MacToolName.drag.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                point: startPt,
                label: actionLabel,
                toolKind: MacToolName.drag.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            guard await leadBeforePointerActionIfNeeded(generation: startGen, isPointerTool: true) else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.drag(x1: x1, y1: y1, x2: x2, y2: y2)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                point: endPt,
                label: outcome.isError ? "Drag failed" : actionLabel,
                toolKind: MacToolName.drag.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .moveMouse(let x, let y):
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let pt = AgentPresencePoint(x: x, y: y)
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Moving pointer",
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                operationLabel: "Move mouse (\(Int(x)), \(Int(y)))",
                presencePoint: pt,
                presenceLabel: actionLabel,
                toolKind: MacToolName.moveMouse.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            await emitPresence(
                generation: startGen,
                phase: .acting,
                point: pt,
                label: actionLabel,
                toolKind: MacToolName.moveMouse.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            guard await leadBeforePointerActionIfNeeded(generation: startGen, isPointerTool: true) else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = guiDriver.moveMouse(x: x, y: y)
            await emitPresence(
                generation: startGen,
                phase: outcome.isError ? .failed : .done,
                point: pt,
                label: outcome.isError ? "Move failed" : actionLabel,
                toolKind: MacToolName.moveMouse.rawValue,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, ["status": outcome.statusString, "message": outcome.message]),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .memoryRecall(let query, let app):
            let startGen = await generationProvider()
            await emitPresence(
                generation: startGen,
                phase: .looking,
                label: "Checking memory",
                toolKind: MacToolName.memoryRecall.rawValue,
                appName: app
            )
            guard let memoryPreferences, memoryPreferences.isMemoryEnabled else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Memory disabled",
                    toolKind: MacToolName.memoryRecall.rawValue
                )
                return (true, ["status": "refused", "error": "memory_disabled", "message": "Shared memory is disabled in Settings → Memory."])
            }
            guard let memoryBuilder else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Memory unavailable",
                    toolKind: MacToolName.memoryRecall.rawValue
                )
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
            await emitPresence(
                generation: startGen,
                phase: .done,
                label: "Checked memory",
                toolKind: MacToolName.memoryRecall.rawValue,
                appName: targetApp,
                bundleIdentifier: targetBundle
            )
            return (false, [
                "status": "ok",
                "memory": result?.text ?? "",
                "entry_count": result?.usedEntryIDs.count ?? 0
            ])

        case .memoryRemember(let scopeStr, let kindStr, let text, let app):
            let startGen = await generationProvider()
            guard let memoryPreferences, memoryPreferences.isMemoryEnabled else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Memory disabled",
                    toolKind: MacToolName.memoryRemember.rawValue
                )
                return (true, ["status": "refused", "error": "memory_disabled", "message": "Shared memory is disabled in Settings → Memory."])
            }
            guard let memoryGuard else {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Memory unavailable",
                    toolKind: MacToolName.memoryRemember.rawValue
                )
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

            let eval = memoryGuard.evaluate(
                scope: memScope,
                appName: targetAppName,
                bundleIdentifier: targetBundle,
                kind: memKind,
                text: text
            )
            if let reason = eval.rejectionReason {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Memory rejected",
                    toolKind: MacToolName.memoryRemember.rawValue
                )
                return (true, [
                    "status": "refused",
                    "error": reason.rawValue,
                    "message": "Memory entry rejected (\(reason.rawValue))."
                ])
            }

            if memScope == .global {
                await emitPresence(
                    generation: startGen,
                    phase: .awaitingApproval,
                    label: "Save global memory",
                    toolKind: MacToolName.memoryRemember.rawValue
                )
                let decision = await approvalGate.requestApproval(
                    generation: startGen,
                    call: call,
                    appName: "FreeJump Memory",
                    windowTitle: "Global fact",
                    operationLabel: "Save global memory (\(memKind.rawValue))",
                    exactText: eval.sanitizedText
                )
                guard decision == .approved else {
                    await emitPresence(
                        generation: startGen,
                        phase: .failed,
                        label: "Denied",
                        toolKind: MacToolName.memoryRemember.rawValue
                    )
                    return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
                }
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before saving memory."])
            }

            await emitPresence(
                generation: startGen,
                phase: .acting,
                label: "Saving memory",
                toolKind: MacToolName.memoryRemember.rawValue,
                appName: targetAppName,
                bundleIdentifier: targetBundle
            )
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
                await emitPresence(
                    generation: startGen,
                    phase: .done,
                    label: "Saved memory",
                    toolKind: MacToolName.memoryRemember.rawValue,
                    appName: targetAppName,
                    bundleIdentifier: targetBundle
                )
                return (false, ["status": "saved", "id": entry.id, "scope": entry.scope.rawValue, "message": "Saved memory entry."])
            case .duplicate(let entry):
                await emitPresence(
                    generation: startGen,
                    phase: .done,
                    label: "Memory exists",
                    toolKind: MacToolName.memoryRemember.rawValue,
                    appName: targetAppName,
                    bundleIdentifier: targetBundle
                )
                return (false, ["status": "duplicate", "id": entry.id, "scope": entry.scope.rawValue, "message": "Memory entry already exists."])
            case .rejected(let reason):
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Memory rejected",
                    toolKind: MacToolName.memoryRemember.rawValue,
                    appName: targetAppName,
                    bundleIdentifier: targetBundle
                )
                return (true, ["status": "refused", "error": reason.rawValue, "message": "Memory entry rejected (\(reason.rawValue))."])
            }

        case .spawnSubtask(let planJSON):
            let startGen = await generationProvider()
            await emitPresence(
                generation: startGen,
                phase: .thinking,
                label: "Planning subtasks",
                toolKind: MacToolName.spawnSubtask.rawValue
            )
            do {
                let plan = try SubtaskPlanValidator.parseAndValidate(json: planJSON)
                if let onPlanProposed {
                    await onPlanProposed(plan)
                }
                await emitPresence(
                    generation: startGen,
                    phase: .done,
                    label: "Proposed \(plan.subtasks.count) subtasks",
                    toolKind: MacToolName.spawnSubtask.rawValue
                )
                return (false, [
                    "status": "ok",
                    "plan_id": plan.planID,
                    "subtask_count": plan.subtasks.count,
                    "is_read_only": plan.isReadOnly,
                    "message": "Validated subtask plan with \(plan.subtasks.count) subtask(s)."
                ])
            } catch let err as SubtaskPlanValidationError {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Plan rejected",
                    toolKind: MacToolName.spawnSubtask.rawValue
                )
                return (true, [
                    "status": "refused",
                    "error": err.rawValue,
                    "message": "Subtask plan rejected (\(err.rawValue))."
                ])
            } catch {
                await emitPresence(
                    generation: startGen,
                    phase: .failed,
                    label: "Plan rejected",
                    toolKind: MacToolName.spawnSubtask.rawValue
                )
                return (true, [
                    "status": "refused",
                    "error": "invalid_plan_json",
                    "message": "Could not parse subtask plan JSON."
                ])
            }

        case .runShortcut(let shortcutName, let input):
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: "Shortcuts",
                windowTitle: shortcutName,
                operationLabel: "Run Shortcut '\(shortcutName)'",
                exactText: input,
                presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Shortcut", title: shortcutName),
                toolKind: MacToolName.runShortcut.rawValue
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let res = await apiTierDriver.runShortcut(name: shortcutName, input: input)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "shortcut_failed", "message": "\(err)"])
            }

        case .runAppleScript(let templateID, let path):
            let startGen = await generationProvider()
            guard let template = VettedAppleScriptTemplate(rawValue: templateID) else {
                return (true, ["status": "refused", "error": "invalid_template_id", "message": "Arbitrary AppleScript is refused; use a vetted template_id."])
            }
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: "AppleScript",
                windowTitle: template.rawValue,
                operationLabel: "Run vetted script '\(template.rawValue)'",
                exactText: path,
                presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Script", title: template.rawValue),
                toolKind: MacToolName.runAppleScript.rawValue
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let res = await apiTierDriver.runAppleScript(template: template, path: path)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "template_id": template.rawValue, "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "applescript_failed", "message": "\(err)"])
            }

        case .safariRead(let action, let tabHandle):
            let startGen = await generationProvider()
            await emitPresence(
                generation: startGen,
                phase: .looking,
                label: PresenceLabelSanitiser.label(actionVerb: "Safari", title: action),
                toolKind: MacToolName.safariRead.rawValue,
                appName: "Safari",
                bundleIdentifier: "com.apple.Safari"
            )
            var args: [String: Any] = [:]
            if let tabHandle { args["tab_handle"] = tabHandle }
            let res = await apiTierDriver.callSafariMCP(toolName: action, arguments: args)
            switch res {
            case .success(let output):
                return (false, ["status": "ok", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "safari_mcp_failed", "message": "\(err)"])
            }

        case .safariNavigate(let action, let url, let tabHandle):
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: "Safari",
                windowTitle: url ?? tabHandle ?? action,
                operationLabel: "Safari \(action)",
                exactText: url,
                presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Safari", title: action),
                toolKind: MacToolName.safariNavigate.rawValue,
                bundleIdentifier: "com.apple.Safari"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            var args: [String: Any] = [:]
            if let url { args["url"] = url }
            if let tabHandle {
                if action == "switch_tab" || action == "close_tab" {
                    args["handle"] = tabHandle
                } else {
                    args["tab_handle"] = tabHandle
                }
            }
            let res = await apiTierDriver.callSafariMCP(toolName: action, arguments: args)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "safari_mcp_failed", "message": "\(err)"])
            }

        case .chromiumRead(let port, let host):
            let startGen = await generationProvider()
            await emitPresence(
                generation: startGen,
                phase: .looking,
                label: PresenceLabelSanitiser.label(actionVerb: "Chromium", title: "read"),
                toolKind: MacToolName.chromiumRead.rawValue,
                appName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome"
            )
            let res = await chromiumTierDriver.readActiveTab(port: port, host: host)
            switch res {
            case .success(let output):
                await auditLog?.record(appName: "Chromium", toolName: "chromium_read", actionCategory: "background_read", executionPath: "cdp", approvalDecision: "read_only", outcome: "ok")
                return (false, ["status": "ok", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "chromium_cdp_failed", "message": "\(err)"])
            }

        case .chromiumNavigate(let urlString, let port, let host):
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: "Google Chrome",
                windowTitle: urlString,
                operationLabel: "Chromium navigate",
                exactText: urlString,
                presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Navigate", title: urlString),
                toolKind: MacToolName.chromiumNavigate.rawValue,
                bundleIdentifier: "com.google.Chrome"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let url = URL(string: urlString) else {
                return (true, ["status": "refused", "error": "invalid_url", "message": "Invalid navigation URL."])
            }
            let res = await chromiumTierDriver.navigate(url: url, port: port, host: host)
            switch res {
            case .success(let output):
                await auditLog?.record(appName: "Chromium", toolName: "chromium_navigate", actionCategory: "background_write", executionPath: "cdp", approvalDecision: "approved", outcome: "verified")
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "chromium_cdp_failed", "message": "\(err)"])
            }

        case .chromiumWebMCP(let action, let toolName, let argumentsJSON, let port, let host):
            let startGen = await generationProvider()
            if action == "call" {
                let decision = await approveOrAutoApprove(
                    generation: startGen,
                    call: call,
                    appName: "Google Chrome",
                    windowTitle: toolName ?? "webmcp",
                    elementLabel: toolName,
                    operationLabel: "WebMCP call '\(toolName ?? "")'",
                    exactText: argumentsJSON,
                    presenceLabel: PresenceLabelSanitiser.label(actionVerb: "WebMCP", title: toolName),
                    toolKind: MacToolName.chromiumWebMCP.rawValue,
                    bundleIdentifier: "com.google.Chrome"
                )
                guard decision == .approved else {
                    return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
                }
                guard await generationProvider() == startGen else {
                    return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
                }
            }
            let res = await chromiumTierDriver.webMCP(action: action, toolName: toolName, argumentsJSON: argumentsJSON, port: port, host: host)
            switch res {
            case .success(let output):
                await auditLog?.record(appName: "Chromium", toolName: "chromium_webmcp", actionCategory: action == "list" ? "background_read" : "background_write", executionPath: "webmcp", approvalDecision: action == "list" ? "read_only" : "approved", outcome: "verified")
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "chromium_webmcp_failed", "message": "\(err)"])
            }
        }
    }

    /// Executes a numbered actionable element command (`click #N`, `press #N`, `focus #N`, `type #N "text"`)
    /// through the same Smart Auto-Approval / one-use ApprovalGate and typed presence pipeline.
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
        let verb: String
        let exactText: String?
        let toolKind: String
        switch action {
        case .press:
            syntheticCall = .press(elementRef: "el_table_\(id)")
            opLabel = "Press #\(id) \(element.shortRole)"
            verb = "Press"
            exactText = nil
            toolKind = "element_press"
        case .focus:
            syntheticCall = .press(elementRef: "el_table_\(id)")
            opLabel = "Focus #\(id) \(element.shortRole)"
            verb = "Focus"
            exactText = nil
            toolKind = "element_focus"
        case .type(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            syntheticCall = .typeText(text: text, submit: submit)
            opLabel = submit ? "Type into #\(id) and press Return" : "Type into #\(id)"
            verb = "Typing in"
            exactText = text
            toolKind = "element_type"
        case .paste(let text, let submit):
            if let danger = MacToolContractValidator.containsDangerousShellText(text) {
                return (true, ["status": "refused", "error": "dangerous_text_denied", "message": "Refused dangerous text (\(danger))."])
            }
            syntheticCall = .pasteText(text: text, submit: submit)
            opLabel = submit ? "Paste into #\(id) and press Return" : "Paste into #\(id)"
            verb = "Pasting in"
            exactText = text
            toolKind = "element_paste"
        case .secondaryAction(let actionName):
            syntheticCall = .press(elementRef: "el_table_\(id)")
            opLabel = "Action \(actionName) on #\(id) \(element.shortRole)"
            verb = "Acting on"
            exactText = nil
            toolKind = "element_action"
        }

        let front = guiDriver.frontmostAppInfo()
        let isSecure = element.role == "AXSecureTextField"
        let elementRect = AgentPresenceRect(
            x: element.centerX - element.width / 2.0,
            y: element.centerY - element.height / 2.0,
            width: max(1, element.width),
            height: max(1, element.height)
        ).clamped()
        let pt = AgentPresencePoint(x: element.centerX, y: element.centerY)
        // NEVER include typed/pasted text or element.value in presence labels.
        let safeLabel = PresenceLabelSanitiser.label(
            actionVerb: verb,
            role: element.role,
            title: element.label,
            appName: front.appName.isEmpty ? nil : front.appName,
            bundleIdentifier: front.bundleIdentifier,
            isSecureField: isSecure
        )

        let decision = await approveOrAutoApprove(
            generation: startGen,
            call: syntheticCall,
            appName: front.appName.isEmpty ? "Screen" : front.appName,
            windowTitle: front.windowTitle,
            elementRole: element.role,
            elementLabel: element.label,
            dialogContext: element.dialogContext,
            operationLabel: opLabel,
            exactText: exactText,
            presencePoint: pt,
            presenceRect: elementRect,
            presenceLabel: safeLabel,
            toolKind: toolKind,
            bundleIdentifier: front.bundleIdentifier,
            isSecureField: isSecure
        )
        guard decision == .approved else {
            return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
        }
        guard await generationProvider() == startGen else {
            return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
        }
        await emitPresence(
            generation: startGen,
            phase: .acting,
            point: pt,
            targetRect: elementRect,
            label: safeLabel,
            toolKind: toolKind,
            appName: front.appName.isEmpty ? nil : front.appName,
            bundleIdentifier: front.bundleIdentifier,
            isSecureField: isSecure
        )
        let isPointerLead = (toolKind == "element_press" || toolKind == "element_focus")
        guard await leadBeforePointerActionIfNeeded(generation: startGen, isPointerTool: isPointerLead) else {
            return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
        }
        let outcome = guiDriver.actOnElement(id: id, action: action)
        await emitPresence(
            generation: startGen,
            phase: outcome.isError ? .failed : .done,
            point: pt,
            targetRect: elementRect,
            label: outcome.isError ? "Action failed" : safeLabel,
            toolKind: toolKind,
            appName: front.appName.isEmpty ? nil : front.appName,
            bundleIdentifier: front.bundleIdentifier,
            isSecureField: isSecure
        )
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
