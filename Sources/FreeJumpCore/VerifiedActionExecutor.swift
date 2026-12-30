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
    private let frameRing: FrameRing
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
    private let allowedToolNames: Set<MacToolName>?
    private let requireApprovalForMutations: Bool
    private let resourceBroker: ResourceBroker?
    private let onPlanProposed: (@Sendable (SubtaskPlan) async -> Void)?
    private let onPlanRequested: (@Sendable (SubtaskPlan) async -> ParallelPlanDispatchOutcome)?
    private let memoryStore: SharedMemoryStore?
    private let memoryGuard: MemoryWriteGuard?
    private let memoryBuilder: MemoryContextBuilder?
    private let memoryPreferences: (any MemoryPreferencesProvider)?
    private let discoveryHook: AppDiscoveryHook?
    private let apiTierDriver: any APITierDriver
    private let chromiumTierDriver: any ChromiumTierDriver
    private let credentialVault: CredentialVault
    private let webSearchDriver: any WebSearchDriver
    private let mobileDriver: any MobileDeviceDriver
    private let targetPIDProvider: (@Sendable () -> pid_t?)?
    private let permissionModeProvider: (@Sendable () -> PermissionMode)?
    private let auditLog: ActionAuditLog?
    private let safetyStateLock = NSLock()
    private var recentSubmittedGen: UInt64 = 0
    private var recentSubmittedKeys: Set<String> = []
    private var lastMutatedAppName: String? = nil

    public var lastMutatedApp: String? {
        safetyStateLock.lock()
        defer { safetyStateLock.unlock() }
        return lastMutatedAppName
    }

    private func recordMutatedApp(_ appName: String) {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ignored: Set<String> = ["screen", "freejump", "shortcuts", "applescript", "focused app", "focused field"]
        guard !ignored.contains(trimmed.lowercased()) else { return }
        safetyStateLock.lock()
        lastMutatedAppName = trimmed
        safetyStateLock.unlock()
    }

    private func checkDuplicateSubmission(
        generation: UInt64,
        appName: String,
        text: String,
        submit: Bool
    ) -> IrreversibleActionClassification? {
        guard submit else { return nil }
        let norm = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !norm.isEmpty else { return nil }
        let key = "\(appName.lowercased())::\(norm)"
        safetyStateLock.lock()
        defer { safetyStateLock.unlock() }
        if generation != recentSubmittedGen {
            recentSubmittedKeys.removeAll()
            recentSubmittedGen = generation
        }
        if recentSubmittedKeys.contains(key) {
            return IrreversibleActionClassification(
                category: .send,
                reason: "Prevented duplicate submission of the exact same text to \(appName)."
            )
        }
        return nil
    }

    private func recordSubmission(
        generation: UInt64,
        appName: String,
        text: String,
        submit: Bool
    ) {
        guard submit else { return }
        let norm = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !norm.isEmpty else { return }
        let key = "\(appName.lowercased())::\(norm)"
        safetyStateLock.lock()
        defer { safetyStateLock.unlock() }
        if generation != recentSubmittedGen {
            recentSubmittedKeys.removeAll()
            recentSubmittedGen = generation
        }
        recentSubmittedKeys.insert(key)
    }

    private static func parseFocusedSummary(_ summary: String?) -> (role: String?, label: String?) {
        guard let raw = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return (nil, nil)
        }
        if raw == "secure_field" {
            return ("AXSecureTextField", nil)
        }
        if let quoteRange = raw.range(of: " \""), raw.hasSuffix("\"") {
            let role = String(raw[..<quoteRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let labelStart = quoteRange.upperBound
            let labelEnd = raw.index(before: raw.endIndex)
            let label = labelStart <= labelEnd ? String(raw[labelStart..<labelEnd]) : ""
            return (role.isEmpty ? nil : role, label.isEmpty ? nil : label)
        }
        return (raw, nil)
    }

    /// Focuses the last mutated app (if different from frontmost) and sends `cmd+z`.
    public func executeSmartUndo() async -> (isError: Bool, payload: [String: Any]) {
        if let targetApp = lastMutatedApp {
            let front = guiDriver.frontmostAppInfo().appName
            if !front.isEmpty && front.lowercased() != targetApp.lowercased() {
                let focusRes = await executeTool(name: "open_app", arguments: ["app_name": targetApp])
                if focusRes.isError {
                    return focusRes
                }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }
        return await executeTool(name: "press_key", arguments: ["combo": "cmd+z"])
    }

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
        allowedToolNames: Set<MacToolName>? = nil,
        requireApprovalForMutations: Bool = false,
        resourceBroker: ResourceBroker? = nil,
        onPlanProposed: (@Sendable (SubtaskPlan) async -> Void)? = nil,
        onPlanRequested: (@Sendable (SubtaskPlan) async -> ParallelPlanDispatchOutcome)? = nil,
        memoryStore: SharedMemoryStore? = nil,
        memoryGuard: MemoryWriteGuard? = nil,
        memoryBuilder: MemoryContextBuilder? = nil,
        memoryPreferences: (any MemoryPreferencesProvider)? = nil,
        discoveryHook: AppDiscoveryHook? = nil,
        apiTierDriver: any APITierDriver = LiveAPITierDriver.shared,
        chromiumTierDriver: any ChromiumTierDriver = LiveChromiumTierDriver.shared,
        credentialVault: CredentialVault = .shared,
        webSearchDriver: any WebSearchDriver = LiveWebSearchDriver.shared,
        mobileDriver: any MobileDeviceDriver = LiveMobileDeviceDriver.shared,
        targetPIDProvider: (@Sendable () -> pid_t?)? = nil,
        permissionModeProvider: (@Sendable () -> PermissionMode)? = nil,
        auditLog: ActionAuditLog? = ActionAuditLog.shared,
        frameRing: FrameRing = ScreenStreamEngine.shared.ring
    ) {
        self.scope = scope
        self.frameRing = frameRing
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
        self.allowedToolNames = allowedToolNames
        self.requireApprovalForMutations = requireApprovalForMutations
        self.resourceBroker = resourceBroker
        self.onPlanProposed = onPlanProposed
        self.onPlanRequested = onPlanRequested
        self.memoryStore = memoryStore
        self.memoryPreferences = memoryPreferences
        self.apiTierDriver = apiTierDriver
        self.chromiumTierDriver = chromiumTierDriver
        self.credentialVault = credentialVault
        self.webSearchDriver = webSearchDriver
        self.mobileDriver = mobileDriver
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
        return await generationProvider() == generation && inputStillAllowed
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
        focusedRole: String? = nil,
        focusedLabel: String? = nil,
        secondaryActionName: String? = nil,
        forcedClassification: IrreversibleActionClassification? = nil,
        operationLabel: String,
        exactText: String? = nil,
        presencePoint: AgentPresencePoint? = nil,
        presenceRect: AgentPresenceRect? = nil,
        presenceLabel: String,
        toolKind: String,
        bundleIdentifier: String? = nil,
        isSecureField: Bool = false
    ) async -> MacApprovalDecision {
        guard inputStillAllowed else { return .invalidated }
        // Compute classification and effective mode once (avoids duplicate AppTrust/classifier work).
        let defaultAuto = await autoApproveSafeActionsProvider()
        let baseMode = permissionModeProvider?() ?? (defaultAuto ? .auto : .ask)
        let effectiveMode = AppTrustPolicyStore.shared.effectivePermissionMode(
            forApp: appName,
            bundleIdentifier: bundleIdentifier,
            defaultMode: baseMode
        )

        // Respect Dry-run mode: never execute mutating actions; preview via presence highlight instead.
        if (baseMode == .dryRun || effectiveMode == .dryRun), call.name.isMutating {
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

        if requireApprovalForMutations, baseMode == .readOnly, call.name.isMutating {
            return .denied(reason: "The session is read-only.")
        }
        if let effectiveMode {
            if effectiveMode == .readOnly && call.name.isMutating {
                return .denied(reason: "App '\(appName)' is set to Read-only in App Trust Policy.")
            }
        } else if !appName.isEmpty && appName != "Screen" && appName != "Shortcuts" && appName != "AppleScript" {
            return .denied(reason: "App '\(appName)' is blocked by App Trust Policy.")
        }

        let classification = forcedClassification ?? IrreversibleActionClassifier.classify(
            call: call,
            elementRole: elementRole,
            elementLabel: elementLabel,
            dialogTitle: dialogContext,
            appName: appName,
            focusedRole: focusedRole,
            focusedLabel: focusedLabel,
            secondaryActionName: secondaryActionName
        )
        let autoAllowed = effectiveMode == .auto && classification == nil
            && !(requireApprovalForMutations && call.name.isMutating)
        if autoAllowed {
            guard await generationProvider() == startGen, inputStillAllowed else {
                return .invalidated
            }
            if effectiveMode == .auto && baseMode != .auto {
                await auditLog?.record(
                    appName: appName,
                    toolName: toolKind,
                    actionCategory: call.name.resourceClass.rawValue,
                    executionPath: "per_app_auto",
                    approvalDecision: "auto",
                    outcome: "approved"
                )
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

    private static let backgroundInputMessage = "Background keyboard input could not be safely delivered. Use a scoped element action or request foreground control separately."

    private static var backgroundInputUnavailable: (isError: Bool, payload: [String: Any]) {
        (true, ["status": "refused", "error": "background_unavailable", "message": backgroundInputMessage])
    }

    var allowsForegroundTools: Bool { allowedResourceClasses?.contains(.foreground) != false }
    var allowsBackgroundReadTools: Bool { allowedResourceClasses?.contains(.backgroundRead) != false }

    func restrictToAssignedWindow(_ windowRef: String) -> Bool {
        scope.restrictToAssignedWindow(windowRef)
    }

    func captureScopedWindow(windowRef: String, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> {
        let fence = guiDriver.inputDispatchFence
        let permit = fence?.currentPermit()
        guard fence?.allows(permit) != false, allowedResourceClasses?.contains(.backgroundRead) != false,
              let target = try? scope.resolveWindow(windowRef: windowRef) else {
            return .failure(.windowCaptureUnproven)
        }
        let generation = await generationProvider()
        let result = await guiDriver.captureWindow(target, maxWidth: maxWidth)
        guard case .success(let capture) = result else { return result }
        guard !Task.isCancelled, await generationProvider() == generation, fence?.allows(permit) != false,
              let current = try? scope.resolveWindow(windowRef: windowRef),
              current.token == target.token, current.identity == target.identity,
              current.windowFrame == target.windowFrame else {
            try? FileManager.default.removeItem(atPath: capture.imagePath)
            return .failure(.windowCaptureUnproven)
        }
        return result
    }

    func pressScopedPoint(windowRef: String, capture: ScreenCaptureResult, x: Int, y: Int, expectedText: String? = nil) async -> (isError: Bool, payload: [String: Any]) {
        let fence = guiDriver.inputDispatchFence
        let permit = fence?.currentPermit()
        guard fence?.allows(permit) != false else {
            return (true, ["status": "refused", "error": "input_stopped", "message": "Input has stopped."])
        }
        let mapping = capture.mapping
        guard x >= 0, y >= 0, x < mapping.shotWidth, y < mapping.shotHeight,
              mapping.displayWidthPt > 0, mapping.displayHeightPt > 0 else {
            return (true, ["status": "refused", "message": "Point is outside the scoped screenshot."])
        }
        guard let snapshot = try? scope.readWindow(windowRef: windowRef), !snapshot.truncated else {
            return (true, ["status": "refused", "message": "Cannot prove the button from the scoped Accessibility tree."])
        }
        let global = mapping.toGlobal(shotX: Double(x), shotY: Double(y))
        let point = AgentPresencePoint(x: global.x, y: global.y)
        let candidates = snapshot.nodes.filter { node in
            node.role == "AXButton" && node.isEnabled && !node.isSecure &&
                node.actions.contains("AXPress") && node.frame?.contains(point) == true
        }
        guard candidates.count == 1, let button = candidates.first else {
            return (true, ["status": "refused", "message": "The point does not identify exactly one enabled Accessibility button."])
        }
        return await InputDispatchFence.$actionPermit.withValue(permit) {
            await executeTool(name: "press", arguments: ["element_ref": button.elementRef], observePressEffect: true, expectedPressText: expectedText) {
                guard case .success(let current) = await self.captureScopedWindow(windowRef: windowRef, maxWidth: 960) else {
                    return false
                }
                defer { try? FileManager.default.removeItem(atPath: current.imagePath) }
                return current.mapping == mapping && current.frameHash == capture.frameHash
            }
        }
    }

    func pressScopedElement(elementRef: String, expectedText: String? = nil) async -> (isError: Bool, payload: [String: Any]) {
        await executeTool(name: "press", arguments: ["element_ref": elementRef],
                          observePressEffect: true, expectedPressText: expectedText, verifyPressView: nil)
    }

    public func executeTool(name: String, arguments: [String: Any]) async -> (isError: Bool, payload: [String: Any]) {
        await executeTool(name: name, arguments: arguments, verifyPressView: nil)
    }

    enum WindowWaitResult: String, Sendable {
        case matched, timedOut, unavailable, cancelled
    }

    func waitForWindowText(windowRef: String, text: String, present: Bool, milliseconds: Int) async -> WindowWaitResult {
        guard allowedToolNames?.contains(.verifyState) != false,
              allowedResourceClasses?.contains(MacToolName.verifyState.resourceClass) != false,
              let target = try? scope.resolveWindow(windowRef: windowRef) else { return .unavailable }
        let generation = await generationProvider()
        let permit = guiDriver.inputDispatchFence?.currentPermit()
        let expected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(milliseconds))
        let (stream, updates) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = await AXWaitSignal(pid: target.identity.pid, updates: updates)
        let poll = Task {
            while !Task.isCancelled && clock.now < deadline {
                let next = min(clock.now.advanced(by: .milliseconds(20)), deadline)
                do { try await clock.sleep(until: next) } catch { break }
                updates.yield(())
            }
            updates.finish()
        }
        updates.yield(())
        var result: WindowWaitResult = .timedOut
        for await _ in stream {
            guard !Task.isCancelled, await generationProvider() == generation,
                  guiDriver.inputDispatchFence.map({ $0.allows(permit) }) ?? true else {
                result = .cancelled
                break
            }
            guard clock.now < deadline else { break }
            if let observation = scope.observePressState(target: target),
               observation.containsExactText(expected) == present, clock.now < deadline {
                result = .matched
                break
            }
        }
        poll.cancel()
        updates.finish()
        await observer.stop()
        guard !Task.isCancelled, await generationProvider() == generation,
              guiDriver.inputDispatchFence.map({ $0.allows(permit) }) ?? true else { return .cancelled }
        return result
    }

    func executeObservedClick(
        arguments: [String: Any], beforeDispatch: @escaping () async -> Bool
    ) async -> (isError: Bool, payload: [String: Any]) {
        await executeTool(name: "click", arguments: arguments, verifyPressView: nil, beforeClick: beforeDispatch)
    }

    private var inputStillAllowed: Bool {
        guard !Task.isCancelled else { return false }
        return guiDriver.inputDispatchFence.map { $0.allows($0.currentPermit()) } ?? true
    }

    private func executeTool(
        name: String, arguments: [String: Any], observePressEffect: Bool = false, expectedPressText: String? = nil,
        verifyPressView: (() async -> Bool)?, beforeClick: (() async -> Bool)? = nil
    ) async -> (isError: Bool, payload: [String: Any]) {
        let permit = guiDriver.inputDispatchFence?.currentPermit()
        if guiDriver.inputDispatchFence != nil && permit == nil {
            return (true, ["status": "refused", "error": "input_stopped", "message": "Input has stopped."])
        }
        return await InputDispatchFence.$actionPermit.withValue(permit) {
            guard inputStillAllowed else {
                return (true, ["status": "refused", "error": "input_stopped", "message": "Input has stopped."])
            }
            return await dispatchTool(name: name, arguments: arguments, observePressEffect: observePressEffect,
                                      expectedPressText: expectedPressText, verifyPressView: verifyPressView, beforeClick: beforeClick)
        }
    }

    private func dispatchTool(
        name: String, arguments: [String: Any], observePressEffect: Bool = false, expectedPressText: String? = nil,
        verifyPressView: (() async -> Bool)?, beforeClick: (() async -> Bool)? = nil
    ) async -> (isError: Bool, payload: [String: Any]) {
        let call: ValidatedMacToolCall
        do {
            call = try MacToolContractValidator.validate(toolName: name, arguments: arguments)
        } catch let error as MacToolContractError {
            return (true, ["status": "refused", "error": error.rawValue, "message": "Tool call rejected by contract validator."])
        } catch {
            return (true, ["status": "refused", "error": "invalid_arguments", "message": "Invalid tool arguments."])
        }

        if let allowedToolNames, !allowedToolNames.contains(call.name) {
            return (true, ["status": "refused", "error": "tool_not_allowed_for_worker",
                           "message": "This tool is outside the window task's allow-list."])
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

        case .readWindow(let windowRef, let query, let changesOnly):
            let startGen = await generationProvider()
            let targetRect = presenceSink == nil ? nil : scope.windowFrame(windowRef: windowRef)
            let resolvedInfo = try? scope.resolveWindow(windowRef: windowRef)
            if presenceSink != nil {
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
            }
            do {
                let filtered = try scope.readWindowFiltered(windowRef: windowRef, query: query, changesOnly: changesOnly)
                let snapshot = filtered.snapshot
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
                var payload: [String: Any] = [
                    "status": filtered.unchanged ? "unchanged" : "ok",
                    "snapshot_id": snapshot.snapshotID,
                    "window_ref": snapshot.windowRef,
                    "app_name": snapshot.appName,
                    "title": snapshot.title,
                    "truncated": snapshot.truncated,
                    "total_nodes": filtered.totalNodes,
                    "nodes": nodes
                ]
                if let sinceID = filtered.sinceSnapshotID { payload["since_snapshot_id"] = sinceID }
                if changesOnly {
                    payload["added_or_changed"] = filtered.addedCount
                    payload["removed"] = filtered.removedCount
                }
                if let resolved = resolvedInfo,
                   !filtered.unchanged,
                   !WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: resolved.identity.bundleIdentifier, appName: resolved.identity.appName) {
                    let rawText = scope.readWindowVisibleText(windowRef: windowRef, maxChars: 2000)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rawText.isEmpty {
                        payload["visible_text"] = VaultValueRedactor.shared.redact(SecretRedactor.redactPatterns(rawText))
                    }
                }
                let result: (isError: Bool, payload: [String: Any]) = (false, payload)
                if presenceSink != nil {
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
                }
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            let expectedText = expectedPressText?.trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCanonicalMapping
            if let expectedText, expectedText.isEmpty || expectedText.count > 512 {
                return (true, ["status": "refused", "error": "invalid_expectation",
                               "message": "Expected result text must contain 1 to 512 characters."])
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            let before = observePressEffect ? scope.observePressState(target: finalTarget.window) : nil
            if let expectedText, before?.containsResultText(expectedText) != false {
                let present = before != nil
                await emitPresence(generation: startGen, phase: .failed, label: "Result baseline unavailable",
                                   toolKind: MacToolName.press.rawValue)
                return (true, ["status": "refused",
                               "error": present ? "expectation_already_present" : "expectation_unobservable",
                               "message": present ? "Expected result text is already present. Read the window before choosing an action."
                                                  : "Cannot establish a baseline for the expected result."])
            }
            if let verifyPressView, !(await verifyPressView()) {
                await emitPresence(generation: startGen, phase: .failed, label: "Window image changed",
                                   toolKind: MacToolName.press.rawValue)
                return (true, ["status": "refused", "error": "stale_view",
                               "message": "The scoped image changed after observation. Use look_window again."])
            }
            guard await generationProvider() == startGen, inputStillAllowed else {
                return (true, ["status": "refused", "error": "stale_generation",
                               "message": "Session changed or stopped before dispatch."])
            }
            var outcome = scope.executePress(target: finalTarget)
            var matchedExpectation = false
            if observePressEffect, !outcome.isError {
                outcome = .uncertain(reason: expectedText == nil
                    ? "The button acknowledged the press. No change was verified in the scoped window. Inspect the result before repeating the action."
                    : "The expected new result text did not appear in the scoped window. Inspect the result before repeating the action.")
                if let before {
                    for delay in expectedText == nil ? [0, 80, 160] : [0, 100, 250, 400] {
                        if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                        guard await generationProvider() == startGen, inputStillAllowed else { break }
                        guard let after = scope.observePressState(target: finalTarget.window) else { continue }
                        if let expectedText {
                            guard after.containsResultText(expectedText) else { continue }
                            matchedExpectation = true
                            outcome = .verified(detail: "The expected new result text appeared in the scoped window.")
                            break
                        }
                        if after != before {
                            outcome = .verified(detail: "The button acknowledged the press and the scoped window changed. Read the window to confirm the requested result.")
                            break
                        }
                    }
                }
            }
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
            var payload: [String: Any] = [
                "status": outcome.statusString,
                "message": outcome.message,
                "execution_path": ActionExecutionPath.backgroundAX.rawValue
            ]
            if observePressEffect, !outcome.isError {
                payload["effect"] = matchedExpectation ? "expectation_met" : "window_changed"
                payload["window_ref"] = finalTarget.window.windowRef
            }
            return (outcome.isError, payload)

        case .setValue(let elementRef, let text, let insert):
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
                operationLabel: insert ? "Insert at selection" : "Set value",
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome = scope.executeSetValue(target: finalTarget, text: text, insertAtSelection: insert)
            if !outcome.isError {
                recordMutatedApp(finalTarget.window.info.appName)
            }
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard workerID == nil || windowRef != nil else {
                return (true, ["status": "refused", "error": "window_ref_required",
                               "message": "Worker capture requires a scoped window reference."])
            }
            let startGen = await generationProvider()
            var targetRect: AgentPresenceRect? = nil
            var resolvedAppName: String? = nil
            var resolvedBundle: String? = nil
            if let windowRef {
                guard let resolved = try? scope.resolveWindow(windowRef: windowRef) else {
                    await emitPresence(
                        generation: startGen,
                        phase: .failed,
                        label: "Window unavailable",
                        toolKind: MacToolName.captureScreen.rawValue
                    )
                    return (true, ["status": "refused", "error": "window_not_in_scope", "message": "Window is not in scope."])
                }
                targetRect = resolved.windowFrame
                resolvedAppName = resolved.info.appName
                resolvedBundle = resolved.identity.bundleIdentifier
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
            let result: Result<ScreenCaptureResult, MacGUIError>
            if let windowRef {
                result = await captureScopedWindow(windowRef: windowRef, maxWidth: maxWidth)
            } else {
                result = await guiDriver.captureScreen(windowPID: nil, maxWidth: maxWidth)
            }
            switch result {
            case .success(let cap):
                let changed = previousFrameHash.map { $0.lowercased() != cap.frameHash.lowercased() } ?? true
                await emitPresence(
                    generation: startGen,
                    phase: .done,
                    targetRect: targetRect,
                    label: PresenceLabelSanitiser.label(actionVerb: changed ? "Viewed" : "Unchanged", appName: cap.frontmostApp, bundleIdentifier: resolvedBundle),
                    toolKind: MacToolName.captureScreen.rawValue,
                    appName: cap.frontmostApp,
                    bundleIdentifier: resolvedBundle
                )
                if !changed {
                    try? FileManager.default.removeItem(atPath: cap.imagePath)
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
                        "frame_seq": cap.observationFrameSeq ?? 0,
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
                    bundleIdentifier: resolvedBundle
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

        case .click(let x, let y, let button, let clicks, let expectedFrameSeq):
            if let expectedFrameSeq, expectedFrameSeq > 0,
               frameRing.isPointStale(globalX: x, globalY: y, since: expectedFrameSeq) {
                return (true, [
                    "status": "refused",
                    "error": "stale_target",
                    "message": "Screen changed at (\(Int(x)), \(Int(y))) since frame \(expectedFrameSeq). Re-observe before clicking."
                ])
            }
            let startGen = await generationProvider()
            let front = guiDriver.frontmostAppInfo()
            let hitElement = guiDriver.elementSummaryAt(x: x, y: y)
            let pt = AgentPresencePoint(x: x, y: y)
            let clickVerb = clicks == 2 ? "Double click" : (button == "right" ? "Right click" : "Click")
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: clickVerb,
                role: hitElement?.role,
                title: hitElement?.label,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Screen" : front.appName,
                windowTitle: front.windowTitle,
                elementRole: hitElement?.role,
                elementLabel: hitElement?.label,
                operationLabel: "Click \(button) (\(Int(x)), \(Int(y)))",
                presencePoint: pt,
                presenceLabel: actionLabel,
                toolKind: MacToolName.click.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            if let beforeClick, !(await beforeClick()) {
                return (true, ["status": "refused", "error": "stale_target", "message": "The observed window changed. Re-observe before clicking."])
            }
            guard await generationProvider() == startGen, inputStillAllowed else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            if let expectedFrameSeq, expectedFrameSeq > 0,
               frameRing.isPointStale(globalX: x, globalY: y, since: expectedFrameSeq) {
                return (true, ["status": "refused", "error": "stale_target", "message": "The observation is stale. Re-observe before clicking."])
            }
            let outcome = guiDriver.click(x: x, y: y, button: button, clicks: clicks)
            if !outcome.isError {
                recordMutatedApp(front.appName)
            }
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
            let targetPID = targetPIDProvider?()
            if targetPIDProvider != nil && targetPID == nil {
                return Self.backgroundInputUnavailable
            }
            let foregroundDriver = targetPID == nil ? guiDriver as? LiveMacGUIDriver : nil
            let keyboardTarget = foregroundDriver?.foregroundKeyboardTarget()
            if foregroundDriver != nil && keyboardTarget == nil {
                return (true, ["status": "refused", "error": "keyboard_target_unavailable",
                               "message": "The foreground keyboard target is unavailable."])
            }
            let front = targetPID.map { guiDriver.windowAppInfo(pid: $0, windowTitleHint: nil) }
                ?? guiDriver.frontmostAppInfo()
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
            let winRect = targetPID == nil ? frontmostPresenceRect() : nil
            // NEVER include `text` in presence labels.
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Typing in",
                appName: front.appName.isEmpty ? "field" : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let effectiveAppName = front.appName.isEmpty ? "Focused Field" : front.appName
            let focused = Self.parseFocusedSummary(targetPID == nil ? guiDriver.focusedElementSummary() : nil)
            let dupClass = checkDuplicateSubmission(generation: startGen, appName: effectiveAppName, text: text, submit: submit)
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: effectiveAppName,
                windowTitle: front.windowTitle,
                focusedRole: focused.role,
                focusedLabel: focused.label,
                forcedClassification: dupClass,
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome: VerifiedActionOutcome
            let execPath: ActionExecutionPath?
            if let pid = targetPID {
                let delivery = targetPIDProvider?() == pid
                    ? guiDriver.backgroundTypeText(pid: pid, text: text, submit: submit) : nil
                execPath = delivery == nil ? nil : .backgroundPIDEvent
                outcome = delivery ?? .refused(reason: Self.backgroundInputMessage)
            } else {
                outcome = LiveMacGUIDriver.$approvedKeyboardTarget.withValue(keyboardTarget) {
                    guiDriver.typeText(text, submit: submit)
                }
                execPath = .foreground
            }
            if !outcome.isError {
                recordMutatedApp(front.appName)
                recordSubmission(generation: startGen, appName: effectiveAppName, text: text, submit: submit)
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
                "message": outcome.message
            ]
            if let execPath {
                payload["execution_path"] = execPath.rawValue
            } else {
                payload["error"] = "background_unavailable"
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
            let foregroundDriver = guiDriver as? LiveMacGUIDriver
            let keyboardTarget = foregroundDriver?.foregroundKeyboardTarget()
            if foregroundDriver != nil && keyboardTarget == nil {
                return (true, ["status": "refused", "error": "keyboard_target_unavailable",
                               "message": "The foreground keyboard target is unavailable."])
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
            let effectiveAppName = front.appName.isEmpty ? "Focused Field" : front.appName
            let focused = Self.parseFocusedSummary(guiDriver.focusedElementSummary())
            let dupClass = checkDuplicateSubmission(generation: startGen, appName: effectiveAppName, text: text, submit: submit)
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: effectiveAppName,
                windowTitle: front.windowTitle,
                focusedRole: focused.role,
                focusedLabel: focused.label,
                forcedClassification: dupClass,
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            let outcome = LiveMacGUIDriver.$approvedKeyboardTarget.withValue(keyboardTarget) {
                guiDriver.pasteText(text, submit: submit)
            }
            if !outcome.isError {
                recordMutatedApp(front.appName)
                recordSubmission(generation: startGen, appName: effectiveAppName, text: text, submit: submit)
            }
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
            let targetPID = targetPIDProvider?()
            if targetPIDProvider != nil && targetPID == nil {
                return Self.backgroundInputUnavailable
            }
            let foregroundDriver = targetPID == nil ? guiDriver as? LiveMacGUIDriver : nil
            let keyboardTarget = foregroundDriver?.foregroundKeyboardTarget()
            if foregroundDriver != nil && keyboardTarget == nil {
                return (true, ["status": "refused", "error": "keyboard_target_unavailable",
                               "message": "The foreground keyboard target is unavailable."])
            }
            let front = targetPID.map { guiDriver.windowAppInfo(pid: $0, windowTitleHint: nil) }
                ?? guiDriver.frontmostAppInfo()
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
            let winRect = targetPID == nil ? frontmostPresenceRect() : nil
            let actionLabel = PresenceLabelSanitiser.label(
                actionVerb: "Pressing",
                title: combo,
                appName: front.appName.isEmpty ? nil : front.appName,
                bundleIdentifier: front.bundleIdentifier
            )
            let focused = Self.parseFocusedSummary(targetPID == nil ? guiDriver.focusedElementSummary() : nil)
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? "Focused App" : front.appName,
                windowTitle: front.windowTitle,
                focusedRole: focused.role,
                focusedLabel: focused.label,
                operationLabel: "Press key \(combo)",
                presenceRect: winRect,
                presenceLabel: actionLabel,
                toolKind: MacToolName.pressKey.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            let outcome: VerifiedActionOutcome
            let execPath: ActionExecutionPath?
            if let pid = targetPID {
                let delivery = targetPIDProvider?() == pid
                    ? guiDriver.backgroundPressKey(pid: pid, combo: combo) : nil
                execPath = delivery == nil ? nil : .backgroundPIDEvent
                outcome = delivery ?? .refused(reason: Self.backgroundInputMessage)
            } else {
                outcome = LiveMacGUIDriver.$approvedKeyboardTarget.withValue(keyboardTarget) {
                    guiDriver.pressKey(combo: combo)
                }
                execPath = .foreground
            }
            if !outcome.isError {
                recordMutatedApp(front.appName)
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
                "message": outcome.message
            ]
            if let execPath {
                payload["execution_path"] = execPath.rawValue
            } else {
                payload["error"] = "background_unavailable"
            }
            return await attachDiscoveryHintIfNeeded(
                to: (outcome.isError, payload),
                appName: front.appName,
                bundleIdentifier: front.bundleIdentifier
            )

        case .scroll(let x, let y, let dx, let dy):
            let targetPID = targetPIDProvider?()
            if targetPIDProvider != nil && targetPID == nil {
                return Self.backgroundInputUnavailable
            }
            let startGen = await generationProvider()
            let front = targetPID.map { guiDriver.windowAppInfo(pid: $0, windowTitleHint: nil) }
                ?? guiDriver.frontmostAppInfo()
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            let outcome: VerifiedActionOutcome
            if let pid = targetPID {
                outcome = guiDriver.backgroundScroll(pid: pid, windowTitleHint: nil, dx: dx, dy: dy)
                    ?? .refused(reason: "Background scrolling unavailable for this window.")
            } else {
                guard await leadBeforePointerActionIfNeeded(generation: startGen, isPointerTool: true) else {
                    return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
                }
                outcome = guiDriver.scroll(x: x, y: y, dx: dx, dy: dy)
            }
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            if !outcome.isError {
                recordMutatedApp(front.appName)
            }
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            var matchedProcedures: [[String: Any]] = []
            if let procStore = Optional(ProceduralSkillStore.storeForMemoryStore(memoryStore ?? .shared)),
               let matched = await procStore.matchRelevantSkill(forPrompt: query, activeAppName: targetApp) {
                matchedProcedures.append([
                    "id": matched.id,
                    "name": matched.name,
                    "description": matched.description,
                    "steps": matched.compactOneLineSteps(maxChars: 300)
                ])
            }
            let memDB = memoryStore ?? .shared
            let episodeHits = (try? await memDB.searchEpisodes(query: query, limit: 3)) ?? []
            let pastSessions: [[String: Any]] = episodeHits.map { hit in
                [
                    "prompt": hit.episode.prompt,
                    "outcome": hit.episode.outcomeSummary,
                    "apps": hit.episode.apps
                ]
            }
            await emitPresence(
                generation: startGen,
                phase: .done,
                label: "Checked memory",
                toolKind: MacToolName.memoryRecall.rawValue,
                appName: targetApp,
                bundleIdentifier: targetBundle
            )
            var recallPayload: [String: Any] = [
                "status": "ok",
                "memory": result?.text ?? "",
                "entry_count": result?.usedEntryIDs.count ?? 0
            ]
            if !matchedProcedures.isEmpty {
                recallPayload["procedural_skills"] = matchedProcedures
            }
            if !pastSessions.isEmpty {
                recallPayload["past_sessions"] = pastSessions
            }
            return (false, recallPayload)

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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
                let currentMode = permissionModeProvider?() ?? .ask
                let plan = try SubtaskPlanValidator.parseAndValidate(json: planJSON, parentPermissionMode: currentMode)
                for subtask in plan.subtasks {
                    if let ref = subtask.assignedWindowRef {
                        guard let app = subtask.assignedApps.first, scope.isValidAssignment(windowRef: ref, app: app) else {
                            throw SubtaskPlanValidationError.invalidAssignedWindow
                        }
                    }
                }
                guard await generationProvider() == startGen, inputStillAllowed else {
                    return (true, ["status": "refused", "error": "stale_generation",
                                   "message": "Session changed or stopped before proposing the plan."])
                }
                if let onPlanRequested {
                    let outcome = await onPlanRequested(plan)
                    switch outcome {
                    case .completed(let synth):
                        await emitPresence(
                            generation: startGen,
                            phase: .done,
                            label: "Completed \(plan.subtasks.count) subtasks",
                            toolKind: MacToolName.spawnSubtask.rawValue
                        )
                        return (false, [
                            "status": "completed",
                            "plan_id": plan.planID,
                            "subtask_count": plan.subtasks.count,
                            "is_read_only": plan.isReadOnly,
                            "summary": synth.text,
                            "cited_workers": synth.citedWorkers,
                            "missing_workers": synth.missingOrFailedWorkers,
                            "message": "Completed \(plan.subtasks.count) parallel subtask(s)."
                        ])
                    case .awaitingApproval(let planID, let count):
                        await emitPresence(
                            generation: startGen,
                            phase: .done,
                            label: "Awaiting plan approval",
                            toolKind: MacToolName.spawnSubtask.rawValue
                        )
                        return (false, [
                            "status": "awaiting_approval",
                            "plan_id": planID,
                            "subtask_count": count,
                            "is_read_only": plan.isReadOnly,
                            "message": "Proposed parallel plan with \(count) subtask(s); awaiting user approval."
                        ])
                    case .disabled:
                        await emitPresence(
                            generation: startGen,
                            phase: .done,
                            label: "Parallel disabled",
                            toolKind: MacToolName.spawnSubtask.rawValue
                        )
                        return (true, [
                            "status": "disabled",
                            "error": "parallel_disabled",
                            "message": "Parallel execution is disabled in Settings; complete the steps sequentially instead."
                        ])
                    case .failed(let msg):
                        await emitPresence(
                            generation: startGen,
                            phase: .failed,
                            label: "Parallel failed",
                            toolKind: MacToolName.spawnSubtask.rawValue
                        )
                        return (true, [
                            "status": "failed",
                            "error": "parallel_failed",
                            "message": msg
                        ])
                    }
                }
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
            guard await generationProvider() == startGen, inputStillAllowed else {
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
                guard await generationProvider() == startGen, inputStillAllowed else {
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

        case .vaultFill(let entryID, let field, _, let elementID, let submit):
            let startGen = await generationProvider()
            guard let entry = await credentialVault.entry(id: entryID) else {
                return (true, ["status": "refused", "error": "vault_entry_not_found", "message": "Vault entry '\(entryID)' not found."])
            }
            let front = guiDriver.frontmostAppInfo()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: front.appName.isEmpty ? entry.domainOrApp : front.appName,
                windowTitle: entry.label,
                operationLabel: "Fill vault field '\(field)' from '\(entry.label)'",
                exactText: nil,
                presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Fill vault", title: entry.label),
                toolKind: MacToolName.vaultFill.rawValue,
                bundleIdentifier: front.bundleIdentifier
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            guard await generationProvider() == startGen, inputStillAllowed else {
                return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
            }
            guard let secret = await credentialVault.readSecret(entryID: entryID, field: field), !secret.isEmpty else {
                return (true, ["status": "refused", "error": "vault_field_not_found", "message": "Field '\(field)' not found in vault entry '\(entry.label)'."])
            }
            VaultValueRedactor.shared.record(secret: secret)
            let outcome: VerifiedActionOutcome
            if field.lowercased() == "pin" {
                let snapshot = guiDriver.frontmostElementTable(limit: 80)
                guard let keys = CredentialVault.findPINKeyElements(for: secret, in: snapshot) else {
                    return (true, ["status": "refused", "error": "pin_keypad_not_found", "message": "Could not locate all digit keys on the visible PIN keypad."])
                }
                var allOK = true
                for keyEl in keys {
                    let stepRes = guiDriver.actOnElement(id: keyEl.id, action: .press)
                    if stepRes.isError { allOK = false; break }
                }
                outcome = allOK ? .verified(detail: "PIN entered from vault entry '\(entry.label)'.") : .uncertain(reason: "PIN entry stopped partway.")
            } else if let elID = elementID {
                outcome = guiDriver.actOnElement(id: elID, action: .paste(text: secret, submit: submit))
            } else {
                outcome = guiDriver.pasteText(secret, submit: submit)
            }
            await auditLog?.record(
                appName: front.appName.isEmpty ? entry.domainOrApp : front.appName,
                toolName: "vault_fill",
                actionCategory: "account_or_security",
                executionPath: "vault",
                approvalDecision: "approved",
                outcome: outcome.statusString
            )
            // NEVER return or echo the secret value!
            return (outcome.isError, [
                "status": outcome.statusString,
                "message": outcome.isError
                    ? "Could not fill '\(field)' from vault entry '\(entry.label)'."
                    : "Filled '\(field)' from vault entry '\(entry.label)'."
            ])

        case .chromiumTabs(let action, let urlString, let tabID, let port, let host):
            let startGen = await generationProvider()
            if action != "list" {
                let decision = await approveOrAutoApprove(
                    generation: startGen,
                    call: call,
                    appName: "Google Chrome",
                    windowTitle: "Chromium Tabs",
                    operationLabel: "Chromium tab \(action)\(urlString.map { " \($0)" } ?? "")",
                    presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Browser tab", title: action),
                    toolKind: MacToolName.chromiumTabs.rawValue,
                    bundleIdentifier: "com.google.Chrome"
                )
                guard decision == .approved else {
                    return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
                }
            }
            let parsedURL = urlString.flatMap { URL(string: $0) }
            let res = await chromiumTierDriver.manageTabs(action: action, url: parsedURL, tabID: tabID, port: port, host: host)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "chromium_tabs_failed", "message": "\(err)"])
            }

        case .chromiumAct(let action, let x, let y, let text, let key, let acceptDialog, let port, let host):
            let startGen = await generationProvider()
            let decision = await approveOrAutoApprove(
                generation: startGen,
                call: call,
                appName: "Google Chrome",
                windowTitle: "Chromium Action",
                operationLabel: "Chromium \(action)",
                exactText: text,
                presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Browser", title: action),
                toolKind: MacToolName.chromiumAct.rawValue,
                bundleIdentifier: "com.google.Chrome"
            )
            guard decision == .approved else {
                return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
            }
            let res = await chromiumTierDriver.dispatchAction(
                action: action, x: x, y: y, text: text, key: key, acceptDialog: acceptDialog, port: port, host: host
            )
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "chromium_act_failed", "message": "\(err)"])
            }

        case .chromiumScrape(let mode, let offset, let maxChars, let port, let host):
            let res = await chromiumTierDriver.scrapeStructured(mode: mode, offset: offset, maxChars: maxChars, port: port, host: host)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "chromium_scrape_failed", "message": "\(err)"])
            }

        case .webSearch(let query, let maxResults):
            let res = await webSearchDriver.search(query: query, maxResults: maxResults)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "web_search_failed", "message": "\(err)"])
            }

        case .mobileControl(let platformRaw, let actionRaw, let deviceID, let target, let x, let y, let x2, let y2, let text):
            guard let platform = MobilePlatform(rawValue: platformRaw),
                  let action = MobileControlAction(rawValue: actionRaw) else {
                return (true, ["status": "refused", "error": "invalid_arguments", "message": "Invalid mobile platform or action."])
            }
            if action.isMutating {
                let startGen = await generationProvider()
                let decision = await approveOrAutoApprove(
                    generation: startGen,
                    call: call,
                    appName: platform == .iosSimulator ? "iOS Simulator" : "Android",
                    windowTitle: deviceID ?? action.rawValue,
                    operationLabel: "Mobile \(platform.rawValue): \(action.rawValue)",
                    exactText: text ?? target,
                    presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Mobile", title: action.rawValue),
                    toolKind: MacToolName.mobileControl.rawValue,
                    bundleIdentifier: nil
                )
                guard decision == .approved else {
                    return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
                }
            }
            let req = MobileDeviceRequest(
                platform: platform, action: action, deviceID: deviceID,
                target: target, x: x, y: y, x2: x2, y2: y2, text: text
            )
            let res = await mobileDriver.execute(req)
            switch res {
            case .success(let output):
                return (false, ["status": "verified", "tier": "api", "output": output])
            case .failure(let err):
                return (true, ["status": "refused", "tier": "api", "error": "mobile_control_failed", "message": "\(err)"])
            }

        case .invokeMenu(let windowRef, let menuPath):
            let startGen = await generationProvider()
            do {
                let target = try scope.resolveWindow(windowRef: windowRef)
                let pathLabel = menuPath.joined(separator: " → ")
                let decision = await approveOrAutoApprove(
                    generation: startGen,
                    call: call,
                    appName: target.info.appName,
                    windowTitle: target.info.title,
                    elementLabel: menuPath.last ?? pathLabel,
                    operationLabel: "Invoke menu \(pathLabel) in \(target.info.appName)",
                    presenceLabel: PresenceLabelSanitiser.label(actionVerb: "Menu", title: menuPath.last),
                    toolKind: MacToolName.invokeMenu.rawValue,
                    bundleIdentifier: target.identity.bundleIdentifier
                )
                guard decision == .approved else {
                    return (true, ["status": "refused", "error": "approval_denied", "message": Self.decisionMessage(decision)])
                }
                guard await generationProvider() == startGen, inputStillAllowed else {
                    return (true, ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped before dispatch."])
                }
                let outcome = guiDriver.invokeMenu(pid: target.identity.pid, menuPath: menuPath)
                await auditLog?.record(
                    appName: target.info.appName,
                    toolName: "invoke_menu",
                    actionCategory: "background_write",
                    executionPath: "background_ax",
                    approvalDecision: "approved",
                    outcome: outcome.statusString
                )
                return (outcome.isError, [
                    "status": outcome.statusString,
                    "execution_path": "background_ax",
                    "menu_path": menuPath,
                    "message": outcome.message
                ])
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Window is not available in scope."])
            } catch {
                return (true, ["status": "refused", "error": "window_unavailable", "message": error.localizedDescription])
            }

        case .verifyState(let windowRef, let elementRef, let expectContains, let expectNotContains, let expectValue):
            do {
                let snapshot = try scope.readWindow(windowRef: windowRef)
                let targetText: String
                if let elRef = elementRef {
                    guard let node = snapshot.nodes.first(where: { $0.elementRef == elRef }) else {
                        return (false, [
                            "status": "verified",
                            "matched": false,
                            "reason": "element_not_found",
                            "snapshot_id": snapshot.snapshotID
                        ])
                    }
                    targetText = [node.label, node.value ?? ""].joined(separator: " ")
                } else {
                    targetText = snapshot.nodes.map { "\($0.label) \($0.value ?? "")" }.joined(separator: "\n")
                }

                var failures: [String] = []
                if let ec = expectContains, !ec.isEmpty, !targetText.localizedCaseInsensitiveContains(ec) {
                    failures.append("missing_contains")
                }
                if let enc = expectNotContains, !enc.isEmpty, targetText.localizedCaseInsensitiveContains(enc) {
                    failures.append("present_forbidden")
                }
                if let ev = expectValue {
                    let matchedValue: Bool
                    if let elRef = elementRef, let node = snapshot.nodes.first(where: { $0.elementRef == elRef }) {
                        matchedValue = (node.value ?? "") == ev
                    } else {
                        matchedValue = snapshot.nodes.contains { ($0.value ?? "") == ev }
                    }
                    if !matchedValue { failures.append("value_mismatch") }
                }
                let matched = failures.isEmpty
                return (false, [
                    "status": "verified",
                    "matched": matched,
                    "snapshot_id": snapshot.snapshotID,
                    "window_ref": windowRef,
                    "failures": failures,
                    "message": matched ? "All postconditions matched." : "Postcondition mismatch: \(failures.joined(separator: ", "))."
                ])
            } catch let error as WindowScopeError {
                return (true, ["status": "refused", "error": error.rawValue, "message": "Window is not available in scope."])
            } catch {
                return (true, ["status": "refused", "error": "window_unavailable", "message": error.localizedDescription])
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
        let permit = guiDriver.inputDispatchFence?.currentPermit()
        if guiDriver.inputDispatchFence != nil && permit == nil {
            return (true, ["status": "refused", "error": "input_stopped", "message": "Input has stopped."])
        }
        return await InputDispatchFence.$actionPermit.withValue(permit) {
            await dispatchElementAction(id: id, action: action, element: element)
        }
    }

    private func dispatchElementAction(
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

        let effectiveAppName = front.appName.isEmpty ? "Screen" : front.appName
        let secondaryActionName: String?
        if case .secondaryAction(let name) = action {
            secondaryActionName = name
        } else {
            secondaryActionName = nil
        }
        let submittedFlag: Bool
        switch action {
        case .type(_, let submit), .paste(_, let submit): submittedFlag = submit
        default: submittedFlag = false
        }
        let dupClass = exactText.flatMap {
            checkDuplicateSubmission(generation: startGen, appName: effectiveAppName, text: $0, submit: submittedFlag)
        }
        let decision = await approveOrAutoApprove(
            generation: startGen,
            call: syntheticCall,
            appName: effectiveAppName,
            windowTitle: front.windowTitle,
            elementRole: element.role,
            elementLabel: element.label,
            dialogContext: element.dialogContext,
            secondaryActionName: secondaryActionName,
            forcedClassification: dupClass,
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
        guard await generationProvider() == startGen, inputStillAllowed else {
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
        if !outcome.isError {
            recordMutatedApp(front.appName)
            if let exactText {
                recordSubmission(generation: startGen, appName: effectiveAppName, text: exactText, submit: submittedFlag)
            }
        }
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
