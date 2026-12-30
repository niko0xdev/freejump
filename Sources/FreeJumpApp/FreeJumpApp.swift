import AppKit
import SwiftUI
import FreeJumpCore

private struct PanelSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 { value = next }
    }
}

@MainActor
final class FreeJumpAppDelegate: NSObject, NSApplicationDelegate {
    var onLaunch: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.onLaunch?()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let action = URLSchemeRouter.parse(url) else { continue }
            switch action {
            case .open:
                NotificationCenter.default.post(name: .freeJumpExternalPrefill, object: nil, userInfo: ["prompt": "", "guideMode": false])
            case .prefillAsk(let prompt):
                NotificationCenter.default.post(name: .freeJumpExternalPrefill, object: nil, userInfo: ["prompt": prompt, "guideMode": false])
            case .prefillGuide(let prompt):
                NotificationCenter.default.post(name: .freeJumpExternalPrefill, object: nil, userInfo: ["prompt": prompt, "guideMode": true])
            case .doctor:
                NotificationCenter.default.post(name: .freeJumpExternalDoctor, object: nil)
            }
        }
    }
}

@main
@MainActor
struct FreeJumpApp: App {
    @NSApplicationDelegateAdaptor(FreeJumpAppDelegate.self) private var appDelegate
    @StateObject private var model = ChatWindowModel()
    @StateObject private var windows = ExpandedChatController()
    @StateObject private var floating = FloatingComposerController()
    @StateObject private var settingsWindow = SettingsWindowController()
    @StateObject private var doctorWindow = DoctorWindowController()
    @StateObject private var permissionSetup = PermissionSetupWindowController()
    @StateObject private var launcher = LaunchCoordinator()

    var body: some Scene {
        MenuBarExtra {
            Button(Localizer.string("action.toggle_composer")) {
                floating.toggle(
                    model: model,
                    expanded: windows,
                    settings: settingsWindow,
                    doctor: doctorWindow,
                    permissionSetup: permissionSetup
                )
            }
            .keyboardShortcut(.space, modifiers: .option)

            Button(Localizer.string("action.expand")) {
                floating.hide()
                windows.show(
                    model: model,
                    settings: settingsWindow,
                    doctor: doctorWindow,
                    permissionSetup: permissionSetup
                )
            }

            Divider()

            Button(Localizer.string("action.settings")) {
                settingsWindow.show(
                    model: model,
                    permissionSetup: permissionSetup,
                    initialTab: model.hasMissingCorePermission ? .permissions : .agents
                )
            }

            Button(Localizer.string("action.doctor")) {
                doctorWindow.show(model: model, permissionSetup: permissionSetup)
            }

            Button(Localizer.string(model.isRecordingWorkflow ? "workflow.stop_recording" : "workflow.start_recording")) {
                model.toggleWorkflowRecording()
            }

            Button(Localizer.string("updates.menu_check")) {
                Task { await model.checkForUpdatesInteractively() }
            }

            Divider()

            Button(Localizer.string("action.quit")) {
                Task { await model.terminateAfterStopping() }
            }
        } label: {
            Image(nsImage: FreeJumpBrandIcon.menuBarTemplateImage())
                .accessibilityLabel("FreeJump")
                .onAppear {
                    appDelegate.onLaunch = {
                        launcher.startIfNeeded(
                            model: model,
                            windows: windows,
                            floating: floating,
                            settings: settingsWindow,
                            doctor: doctorWindow,
                            permissionSetup: permissionSetup
                        )
                    }
                    launcher.startIfNeeded(
                        model: model,
                        windows: windows,
                        floating: floating,
                        settings: settingsWindow,
                        doctor: doctorWindow,
                        permissionSetup: permissionSetup
                    )
                }
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class LaunchCoordinator: ObservableObject {
    private var started = false
    private var hotKey: GlobalHotKeyManager?
    private var takeoverMonitor: GlobalTakeoverMonitor?

    func startIfNeeded(
        model: ChatWindowModel,
        windows: ExpandedChatController,
        floating: FloatingComposerController,
        settings: SettingsWindowController,
        doctor: DoctorWindowController,
        permissionSetup: PermissionSetupWindowController
    ) {
        guard !started else { return }
        started = true
        hotKey = GlobalHotKeyManager {
            Task { @MainActor in
                floating.toggle(
                    model: model,
                    expanded: windows,
                    settings: settings,
                    doctor: doctor,
                    permissionSetup: permissionSetup
                )
            }
        }
        NotificationCenter.default.addObserver(forName: .freeJumpSummonShortcutChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.hotKey?.reregister(shortcut: SummonShortcutPreferences.shared.shortcut)
                model.writeReadinessSnapshot()
            }
        }
        NotificationCenter.default.addObserver(forName: .freeJumpExternalMCPChanged, object: nil, queue: .main) { [weak model] _ in
            Task { @MainActor in
                model?.syncExternalMCPServer()
                model?.writeReadinessSnapshot()
            }
        }
        NotificationCenter.default.addObserver(forName: .freeJumpExternalPrefill, object: nil, queue: .main) { [weak model, weak floating, weak windows] note in
            let prompt = (note.userInfo?["prompt"] as? String) ?? ""
            let guide = (note.userInfo?["guideMode"] as? Bool) ?? false
            Task { @MainActor in
                guard let model, let floating, let windows else { return }
                if guide { model.setDefaultPermissionMode(.readOnly) }
                if !prompt.isEmpty { model.draft = prompt }
                floating.show(model: model, expanded: windows, settings: settings, doctor: doctor, permissionSetup: permissionSetup)
            }
        }
        NotificationCenter.default.addObserver(forName: .freeJumpExternalDoctor, object: nil, queue: .main) { [weak model] _ in
            Task { @MainActor in
                guard let model else { return }
                doctor.show(model: model, permissionSetup: permissionSetup)
            }
        }
        model.syncExternalMCPServer()
        model.writeReadinessSnapshot()
        VoiceController.shared.attach(model: model) { [weak floating, weak windows] in
            guard let floating, let windows else { return }
            // Voice lands in the composer, so make sure one is on screen.
            if windows.isVisible || floating.isVisible { return }
            floating.show(
                model: model,
                expanded: windows,
                settings: settings,
                doctor: doctor,
                permissionSetup: permissionSetup
            )
        }
        takeoverMonitor = GlobalTakeoverMonitor { [weak model] in
            model?.emergencyStop()
        }
        floating.show(
            model: model,
            expanded: windows,
            settings: settings,
            doctor: doctor,
            permissionSetup: permissionSetup
        )
    }
}

enum ChatSurface: Equatable {
    case panel, expanded
}

/// Thin MainActor observer of TurnCoordinator, AgentRegistry, WindowScopeManager,
/// ApprovalGate, MacPermissionService, and MCPBridgeServer.
@MainActor
final class ChatWindowModel: ObservableObject {
    @Published var draft = ""
    @Published var transcript: [TranscriptItem] = []
    @Published var status = Localizer.string("status.ready")
    @Published var busy = false
    @Published var stopping = false
    @Published var needsUserInput = false
    @Published var lastSubmittedPrompt: String = ""
    @Published var turnStartedAt: Date?
    @Published var pendingPermission: PermissionRequestEvent?

    @Published var agents: [AgentDescriptor] = []
    @Published var selectedAgentKind: AgentKind = .claudeCode
    @Published var useFastGUIEngine: Bool = false
    @Published var fastGUIPerceptionMode: FastGUIPerceptionMode = .axFirstVisionOnDemand
    @Published var fastGUIProvider: DiscoveredAPIProvider?
    @Published var defaultPermissionMode: PermissionMode = .auto
    @Published var workspaceURL: URL?
    @Published var recentWorkspaces: [URL] = []

    @Published var permissionStatuses: [MacPermissionStatus] = MacPermissionService.allStatuses()
    @Published var requestedPermissions: Set<MacPermissionKind> = []
    @Published var availableWindows: [ScopedWindowInfo] = []
    @Published var selectedWindowRefs: Set<String> = []
    @Published var pendingApproval: MacApprovalRequest?
    @Published var workers: [WorkerSnapshot] = []
    @Published var activeWorkerCount: Int = 0
    @Published private(set) var runningPlanCount: Int = 0
    private var stopRevision: UInt64 = 0
    @Published var pendingPlan: SubtaskPlan? = nil
    @Published var usage: TaskUsageSnapshot = .zero
    @Published var contextUsage: ContextUsageSnapshot? = nil
    @Published var agentQualityMode: AgentQualityMode = UserDefaultsAgentQualityPreferences.shared.mode
    @Published var agentDesktopEnabled: Bool = AgentScreenPreferences.shared.isEnabled
    @Published var agentDesktopStatus: String = "Stopped"
    @Published var agentDesktopPreviewVisible: Bool = false
    @Published var activeRemoteSource: String? = nil
    @Published var savedChatSummaries: [ChatSessionSummary] = []
    @Published var showSavedChatsSheet = false
    @Published var currentChatID = ChatSessionStore.primaryPersonalSessionID
    @Published var pendingBudgetPause: UsageBudgetPause? = nil
    private var pendingRestoredHistory: [SavedHistoryPair] = []

    @Published var scopePickerSurface: ChatSurface?
    @Published var dismissedLastResult = false
    @Published var showMemoryFirstRunNotice = false
    @Published var lastMemoryConfirmation: (itemID: UUID, entryID: String)? = nil
    @Published var attachments: [ComposerContextAttachment] = []
    @Published var lockedAppTarget: String? = AppTrustPolicyStore.shared.lockedAppTarget
    @Published var isRecordingWorkflow = false
    @Published var recordedWorkflowSteps: [RecordedWorkflowStep] = []
    @Published var showWorkflowReviewSheet = false
    @Published var availableUpdate: AvailableRelease? = nil
    @Published var updateStatusMessage: String? = nil
    @Published var externalMCPRunning = false
    private var externalMCPBridge: MCPBridgeServer?
    private let externalMCPTasks = ExternalMCPTasks()
    private var useDemoModeOnce = false

    static let defaultPermissionModeKey = "io.github.niko0xdev.freejump.default-permission-mode"
    static let useFastGUIKey = "io.github.niko0xdev.freejump.use-fast-gui"
    static let fastGUIPerceptionModeKey = "io.github.niko0xdev.freejump.fast-gui-perception-mode"

    var isScreenRecordingNeeded: Bool {
        !(useFastGUIEngine && fastGUIPerceptionMode == .axOnly)
    }

    private final class ActivePresenceBackendBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: AgentPresenceBackend = .local
        func set(_ value: AgentPresenceBackend) {
            lock.withLock { current = value }
        }
        func get() -> AgentPresenceBackend {
            lock.withLock { current }
        }
    }

    private final class ActivePermissionModeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: PermissionMode = .ask
        func set(_ value: PermissionMode) {
            lock.withLock { current = value }
        }
        func get() -> PermissionMode {
            lock.withLock { current }
        }
    }

    private let activePresenceBackend = ActivePresenceBackendBox()
    private let activePermissionMode = ActivePermissionModeBox()
    let presencePreferences = AgentPresencePreferences.shared
    let parallelPreferences = ParallelPreferences.shared
    let presenceSink: CompositeAgentPresenceSink = CompositeAgentPresenceSink([
        TargetOverlayPresenceSink(),
        PresenceVoiceOverAnnouncer.shared
    ])
    let registry = AgentRegistry()
    let coordinator: TurnCoordinator
    let orchestrator: Orchestrator
    let resourceBroker = ResourceBroker()
    let windowScope = WindowScopeManager()
    let approvalGate = ApprovalGate(timeoutSeconds: 30)
    let guiDriver = LiveMacGUIDriver()
    let userInputTakeoverMonitor = UserInputTakeoverMonitor()
    let memoryStore = SharedMemoryStore.shared
    let memoryPreferences = UserDefaultsMemoryPreferences.shared
    let memoryWriteGuard: MemoryWriteGuard
    let memoryContextBuilder: MemoryContextBuilder
    let discoveryHook: AppDiscoveryHook
    private var mcpBridge: MCPBridgeServer?
    private var actionExecutor: VerifiedActionExecutor?
    private var activeBackend: (any AgentBackend)?
    private var fastGUIBackend: FastGUIBackend?
    nonisolated(unsafe) private var axDistributedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceActivateObserver: NSObjectProtocol?
    private var lastObservedAppAt: [String: Date] = [:]
    private var lastActivatedApp: (name: String, bundleID: String?)? = nil

    init() {
        presencePreferences.migrateIfNeeded()
        self.coordinator = TurnCoordinator(presenceSink: presenceSink)
        self.memoryWriteGuard = MemoryWriteGuard(store: memoryStore, preferences: memoryPreferences)
        self.memoryContextBuilder = MemoryContextBuilder(store: memoryStore, preferences: memoryPreferences)
        self.discoveryHook = AppDiscoveryHook(store: memoryStore, preferences: memoryPreferences)
        self.orchestrator = Orchestrator(
            primaryCoordinator: self.coordinator,
            broker: self.resourceBroker,
            approvalGate: self.approvalGate,
            discoveryHook: self.discoveryHook
        )
        self.showMemoryFirstRunNotice = !memoryPreferences.hasShownFirstRunNotice

        if let savedAgent = UserDefaults.standard.string(forKey: RouterProfileStore.selectedAgentKey),
           let kind = AgentKind(rawValue: savedAgent) {
            selectedAgentKind = kind
        }
        if let savedPerm = UserDefaults.standard.string(forKey: Self.defaultPermissionModeKey),
           let mode = PermissionMode(rawValue: savedPerm) {
            defaultPermissionMode = mode
        } else {
            defaultPermissionMode = .auto
        }
        fastGUIProvider = LocalProviderDiscovery.discover()
        if UserDefaults.standard.object(forKey: Self.useFastGUIKey) != nil {
            useFastGUIEngine = UserDefaults.standard.bool(forKey: Self.useFastGUIKey) && (fastGUIProvider != nil)
        } else {
            useFastGUIEngine = (fastGUIProvider != nil)
        }
        if let savedPerception = UserDefaults.standard.string(forKey: Self.fastGUIPerceptionModeKey),
           let mode = FastGUIPerceptionMode(rawValue: savedPerception) {
            fastGUIPerceptionMode = mode
        } else {
            fastGUIPerceptionMode = .axFirstVisionOnDemand
        }
        if let savedWS = UserDefaults.standard.string(forKey: RouterProfileStore.selectedWorkspaceKey),
           FileManager.default.fileExists(atPath: savedWS) {
            workspaceURL = URL(fileURLWithPath: savedWS)
        } else {
            workspaceURL = FileManager.default.homeDirectoryForCurrentUser
        }
        if let ws = workspaceURL { recentWorkspaces = [ws] }
        syncActivePresenceBackend()
        activePermissionMode.set(defaultPermissionMode)

        actionExecutor = VerifiedActionExecutor(
            scope: windowScope,
            approvalGate: approvalGate,
            guiDriver: guiDriver,
            generationProvider: { [weak self] in
                guard let self else { return 0 }
                return await self.coordinator.generation
            },
            autoApproveSafeActionsProvider: { [weak self] in
                guard let self else { return false }
                return await MainActor.run {
                    self.defaultPermissionMode == .auto
                }
            },
            presenceSink: presenceSink,
            backendProvider: { [box = activePresenceBackend] in
                box.get()
            },
            preActionLeadDelayProvider: { isPointerTool in
                guard isPointerTool,
                      AgentScreenManager.shared.activeSnapshot() == nil,
                      AgentPresencePreferences.shared.mode == .cursorAndHighlight,
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                    return 0
                }
                return UserDefaultsActionSpeedPreferences.shared.speed.leadDelayNanoseconds(isPointerTool: true)
            },
            resourceBroker: resourceBroker,
            onPlanRequested: { [weak self] plan in
                guard let self else { return .failed("App deallocated.") }
                let cfg = self.parallelPreferences.currentConfig()
                guard cfg.isParallelEnabled else { return .disabled }
                let mode = self.activePermissionMode.get()
                if !plan.requiresUserApproval(autoRunReadOnlyEnabled: cfg.autoRunReadOnlyPlans, parentPermissionMode: mode) {
                    let (_, synth) = await self.runParallelPlanAndSynthesize(plan)
                    return .completed(synth)
                } else {
                    await self.orchestrator.proposePlan(plan)
                    return .awaitingApproval(planID: plan.planID, subtaskCount: plan.subtasks.count)
                }
            },
            memoryStore: memoryStore,
            memoryGuard: memoryWriteGuard,
            memoryBuilder: memoryContextBuilder,
            memoryPreferences: memoryPreferences,
            discoveryHook: discoveryHook,
            permissionModeProvider: { [box = activePermissionMode] in
                box.get()
            },
            auditLog: ActionAuditLog.shared
        )

        axDistributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: MacPermissionService.accessibilityChangedNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                self?.refreshPermissions()
            }
        }

        workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            let isRegular = (app.activationPolicy == .regular)
            let name = (app.localizedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let bid = app.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.recordActivatedWorkspaceApp(pid: pid, isRegular: isRegular, appName: name, bundleIdentifier: bid)
            }
        }

        Task {
            await attachObservers()
            await restorePrimaryPersonalSessionOnLaunch()
            await refreshAgents()
            await prewarmActiveAgentIfNeeded()
        }

        // FreeFall parity ("You stay in charge"): Esc×2 stops everything; touching mouse/keyboard on the active display pauses.
        userInputTakeoverMonitor.isAgentBusy = { [weak self] in
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated { [weak self] in
                guard let self else { return false }
                return self.busy || self.runningPlanCount > 0 || self.activeWorkerCount > 0
            }
        }
        userInputTakeoverMonitor.agentDisplayContext = {
            if let snap = AgentScreenManager.shared.activeSnapshot() {
                return (displayID: snap.displayID, isolated: true)
            }
            return (displayID: CGMainDisplayID(), isolated: false)
        }
        userInputTakeoverMonitor.onDecision = { [weak self] decision in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch decision {
                case .ignore:
                    break
                case .emergencyKillAll:
                    self.emergencyStop()
                    self.status = "Stopped (Esc × 2)"
                case .pauseForUserTakeover(let reason):
                    guard self.busy || self.runningPlanCount > 0 else { return }
                    self.emergencyStop()
                    self.status = "Paused — user takeover (\(reason))"
                }
            }
        }
        if AXIsProcessTrusted() {
            _ = userInputTakeoverMonitor.start()
        }
    }

    deinit {
        userInputTakeoverMonitor.stop()
        if let axDistributedObserver {
            DistributedNotificationCenter.default().removeObserver(axDistributedObserver)
        }
        if let workspaceActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivateObserver)
        }
    }

    private func recordActivatedWorkspaceApp(pid: pid_t, isRegular: Bool, appName: String, bundleIdentifier: String?) {
        guard memoryPreferences.isMemoryEnabled,
              isRegular,
              pid != ProcessInfo.processInfo.processIdentifier,
              !appName.isEmpty else {
            return
        }
        let lowerName = appName.lowercased()
        let lowerBid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if SharedMemoryStore.excludedFrequentAppKeys.contains(lowerName)
            || (lowerBid.map { SharedMemoryStore.excludedFrequentAppKeys.contains($0) } ?? false) {
            return
        }
        if WindowScopeManager.isBlockedByPolicyOrDefault(bundleIdentifier: bundleIdentifier, appName: appName) {
            return
        }
        let canonical = SharedMemoryStore.canonicalKeySync(appName: appName, bundleIdentifier: bundleIdentifier)
        let now = Date()
        if let last = lastObservedAppAt[canonical], now.timeIntervalSince(last) < 30.0 {
            return
        }
        let previousApp = lastActivatedApp
        lastActivatedApp = (name: appName, bundleID: bundleIdentifier)
        lastObservedAppAt[canonical] = now
        let store = memoryStore
        let autoLearn = memoryPreferences.isEffectiveAutoLearningEnabled
        Task {
            _ = try? await store.upsertAppSeen(appName: appName, bundleIdentifier: bundleIdentifier, at: now)
            if autoLearn {
                try? await store.recordAppBehaviorEvent(
                    appName: appName,
                    bundleIdentifier: bundleIdentifier,
                    previousAppName: previousApp?.name,
                    previousBundleIdentifier: previousApp?.bundleID,
                    at: now
                )
            }
        }
    }

    private func attachObservers() async {
        _ = await coordinator.addListener { [weak self] snapshot in
            Task { @MainActor in
                guard let self else { return }
                let wasBusy = self.busy
                self.transcript = snapshot.transcript
                self.busy = snapshot.isBusy
                self.stopping = snapshot.isStopping
                self.needsUserInput = snapshot.needsUserInput
                self.pendingPermission = snapshot.pendingPermission
                self.usage = snapshot.usage
                self.contextUsage = snapshot.contextUsage
                self.pendingBudgetPause = snapshot.pendingBudgetPause
                self.status = self.localizedStatus(snapshot.statusText)
                AgentDesktopPreviewController.shared.setActiveTaskState(
                    busy: snapshot.isBusy,
                    statusText: snapshot.isBusy ? self.status : nil
                )
                if let handoff = snapshot.pendingHandoff {
                    HumanHandoffBarController.shared.show(
                        request: handoff,
                        onDone: { [weak self] in
                            Task { await self?.fastGUIBackend?.completeHandoff(id: handoff.id, resumed: true) }
                        },
                        onStop: { [weak self] in
                            self?.stop()
                        }
                    )
                } else {
                    HumanHandoffBarController.shared.dismiss()
                }
                if snapshot.isBusy && !wasBusy {
                    self.turnStartedAt = Date()
                } else if !snapshot.isBusy {
                    self.turnStartedAt = nil
                    if wasBusy {
                        self.activeRemoteSource = nil
                        self.saveCurrentChatIfEnabled()
                    }
                }
            }
        }
        _ = await coordinator.addCancelHook { [weak self] in
            guard let self else { return }
            await self.approvalGate.invalidateAll()
            await MainActor.run {
                self.mcpBridge?.stop()
                self.mcpBridge = nil
            }
        }
        // Background read-only recurring task loop (every 60s + wake catch-up).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { await self?.runScheduledReadOnlyTick() }
        }
        Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                await self?.runScheduledReadOnlyTick()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func runScheduledReadOnlyTick() async {
        let executor = actionExecutor
        let results = await RecurringTaskScheduler.shared.tick { schedule, allowedClasses in
            guard allowedClasses.isSubset(of: [.compute, .backgroundRead]) else {
                return .refusedNonReadOnly
            }
            guard let executor else {
                return .skippedPaused
            }
            let res = await executor.executeTool(name: "list_scoped_windows", arguments: [:])
            if res.isError { return .failed }
            return .completed
        }
        for entry in results where entry.outcome == .completed {
            await MainActor.run {
                self.status = "Scheduled task completed: \(entry.scheduleName)"
            }
        }
        _ = await approvalGate.addObserver { [weak self] request in
            Task { @MainActor in
                self?.pendingApproval = request
            }
        }
        _ = await orchestrator.addListener { [weak self] orchSnap in
            Task { @MainActor in
                guard let self else { return }
                self.workers = orchSnap.workers
                self.activeWorkerCount = orchSnap.activeWorkerCount
                self.pendingPlan = orchSnap.pendingPlan
            }
        }
        await TelegramRemoteBridge.shared.configureHandlers(
            isBusy: { [weak self] in
                await Task { @MainActor in self?.busy ?? false }.value
            },
            onTask: { [weak self] prompt, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.activeRemoteSource = "Telegram"
                    self.draft = prompt
                    self.submit(from: .expanded)
                }
            },
            onStop: { [weak self] in
                Task { @MainActor in
                    self?.stop()
                }
            }
        )
        await TelegramRemoteBridge.shared.startPollingIfConfigured()
        if AgentScreenPreferences.shared.isEnabled {
            setAgentDesktopEnabled(true)
        } else {
            let st = await AgentScreenManager.shared.status()
            agentDesktopStatus = Self.formatAgentDesktopStatus(st)
        }
    }

    func setAgentDesktopEnabled(_ enabled: Bool) {
        AgentScreenPreferences.shared.isEnabled = enabled
        agentDesktopEnabled = enabled
        Task { @MainActor in
            if enabled {
                let st = await AgentScreenManager.shared.start(
                    width: AgentScreenPreferences.shared.width,
                    height: AgentScreenPreferences.shared.height
                )
                self.agentDesktopStatus = Self.formatAgentDesktopStatus(st)
                if case .running = st {
                    self.status = "Agent Desktop ready (main screen protected)"
                } else {
                    self.agentDesktopEnabled = false
                    self.status = self.agentDesktopStatus
                }
            } else {
                AgentDesktopPreviewController.shared.close()
                self.agentDesktopPreviewVisible = false
                await AgentScreenManager.shared.stop()
                self.agentDesktopStatus = "Stopped"
                self.status = "Agent Desktop stopped"
            }
        }
    }

    func toggleAgentDesktopPreview() {
        AgentDesktopPreviewController.shared.toggle { [weak self] in
            Task { @MainActor in
                self?.setAgentDesktopEnabled(false)
            }
        }
        agentDesktopPreviewVisible = AgentDesktopPreviewController.shared.isVisible
    }

    private static func formatAgentDesktopStatus(_ st: AgentScreenStatus) -> String {
        switch st {
        case .stopped: return "Stopped"
        case .running(let id, let w, let h): return "Running (\(w)×\(h), id \(id))"
        case .unavailable(let reason): return "Unavailable: \(reason)"
        }
    }

    func setAgentQualityMode(_ mode: AgentQualityMode) {
        agentQualityMode = mode
        UserDefaultsAgentQualityPreferences.shared.mode = mode
        status = "Mode: \(mode.displayName)"
    }

    private func restorePrimaryPersonalSessionOnLaunch() async {
        guard ChatSessionPreferences.shared.isEnabled,
              let session = await ChatSessionStore.shared.loadPrimaryPersonalSession() else {
            return
        }
        let restoredItems: [TranscriptItem] = session.messages.suffix(100).map { msg in
            let turnID = UUID()
            if msg.role == "user" {
                return TranscriptItem(turnID: turnID, kind: .user(msg.text))
            } else {
                return TranscriptItem(turnID: turnID, kind: .assistant(text: msg.text, thinking: "", isIncomplete: false, receipt: nil))
            }
        }
        let seed = session.compactedHistory.isEmpty
            ? ChatSessionStore.buildCompactedHistory(from: session.messages, maxMessages: 24)
            : session.compactedHistory
        await coordinator.restoreTranscript(restoredItems)
        await fastGUIBackend?.restoreCompactedHistory(seed)
        await MainActor.run {
            self.currentChatID = ChatSessionStore.primaryPersonalSessionID
            self.pendingRestoredHistory = seed
            self.dismissedLastResult = true
        }
    }

    func saveCurrentChatIfEnabled() {
        guard ChatSessionPreferences.shared.isEnabled, !transcript.isEmpty else { return }
        let msgs: [SavedChatMessage] = Array(transcript.compactMap { item in
            switch item.kind {
            case .user(let text): return SavedChatMessage(role: "user", text: text)
            case .assistant(let text, _, _, _): return SavedChatMessage(role: "assistant", text: text)
            default: return nil
            }
        }.suffix(100))
        guard !msgs.isEmpty else { return }
        let title = msgs.first(where: { $0.role == "user" })?.text ?? "Personal Session"
        let id = ChatSessionStore.primaryPersonalSessionID
        let qMode = agentQualityMode
        let totalTokens = usage.sessionInputTokens + usage.sessionOutputTokens
        let backend = fastGUIBackend
        let fallbackHistory = pendingRestoredHistory
        Task {
            let exported = await backend?.exportCompactedHistory() ?? []
            let effectiveHistory = exported.isEmpty
                ? (fallbackHistory.isEmpty ? ChatSessionStore.buildCompactedHistory(from: msgs, maxMessages: 24) : fallbackHistory)
                : exported
            let session = SavedChatSession(
                id: id,
                title: String(title.prefix(60)),
                messages: msgs,
                compactedHistory: effectiveHistory,
                qualityMode: qMode,
                totalTokens: totalTokens
            )
            _ = try? await ChatSessionStore.shared.save(session)
            let summaries = await ChatSessionStore.shared.listSummaries()
            await MainActor.run {
                self.currentChatID = id
                self.pendingRestoredHistory = effectiveHistory
                self.savedChatSummaries = summaries
            }
        }
    }

    func exportCurrentChatAuditBundle() {
        let msgs: [SavedChatMessage] = transcript.compactMap { item in
            switch item.kind {
            case .user(let text): return SavedChatMessage(role: "user", text: text)
            case .assistant(let text, _, _, _): return SavedChatMessage(role: "assistant", text: text)
            default: return nil
            }
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "freejump-chat-\(Int(Date().timeIntervalSince1970)).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let session = SavedChatSession(
            id: currentChatID,
            title: msgs.first(where: { $0.role == "user" })?.text ?? "FreeJump Chat",
            messages: msgs,
            qualityMode: agentQualityMode
        )
        Task {
            if let data = try? await ChatSessionStore.shared.exportAuditBundle(session: session) {
                try? data.write(to: url, options: .atomic)
                await MainActor.run { self.status = "Exported redacted audit JSON." }
            }
        }
    }

    func resumeSavedChat(id: UUID) {
        Task {
            guard let session = await ChatSessionStore.shared.load(id: id) else { return }
            let restoredItems: [TranscriptItem] = session.messages.suffix(100).map { msg in
                let turnID = UUID()
                if msg.role == "user" {
                    return TranscriptItem(turnID: turnID, kind: .user(msg.text))
                } else {
                    return TranscriptItem(turnID: turnID, kind: .assistant(text: msg.text, thinking: "", isIncomplete: false, receipt: nil))
                }
            }
            let seed = session.compactedHistory.isEmpty
                ? ChatSessionStore.buildCompactedHistory(from: session.messages, maxMessages: 24)
                : session.compactedHistory
            await coordinator.restoreTranscript(restoredItems)
            await fastGUIBackend?.restoreCompactedHistory(seed)
            await MainActor.run {
                self.currentChatID = ChatSessionStore.primaryPersonalSessionID
                self.pendingRestoredHistory = seed
                self.agentQualityMode = session.qualityMode
                self.showSavedChatsSheet = false
                self.status = "Resumed chat: \(session.title)"
                self.saveCurrentChatIfEnabled()
            }
        }
    }

    private func localizedStatus(_ raw: String) -> String {
        switch raw {
        case "Ready": return Localizer.string("status.ready")
        case "Completed.": return Localizer.string("status.completed")
        case "Needs your reply": return Localizer.string("status.needs_reply")
        case "Stopped.", "Session reset", "New session": return Localizer.string("status.stopped")
        case "Stopping...": return Localizer.string("status.stopping")
        case "Connecting to router...": return Localizer.string("status.connecting")
        case "Streaming response...": return Localizer.string("status.streaming")
        case "Thinking...": return Localizer.string("status.thinking")
        default: return raw
        }
    }

    var effectiveProfile: RouterProfileV2 {
        RouterProfileV2.cliDefault(permissionMode: defaultPermissionMode)
    }

    var selectedAgentDescriptor: AgentDescriptor? {
        agents.first { $0.kind == selectedAgentKind }
    }

    var activeAgentDisplayName: String {
        if useFastGUIEngine {
            return Localizer.string("settings.fast_gui.title")
        }
        return selectedAgentKind.displayName
    }

    var agentSupportsMCP: Bool {
        useFastGUIEngine || selectedAgentKind.defaultCapabilities.mcp
    }

    var userPromptsInSession: [String] {
        transcript.compactMap { item in
            if case .user(let text) = item.kind { return text }
            return nil
        }
    }

    var hasMissingCorePermission: Bool {
        permissionStatuses.contains { !$0.isGranted && $0.kind.isRequiredForCore }
    }

    var latestRunningStatus: FloatingPillRunningStatus {
        FloatingPillStatusFormatter.runningStatus(
            transcript: transcript,
            fallbackStatus: status,
            stoppingLabel: Localizer.string("status.stopping"),
            isStopping: stopping
        )
    }

    var latestStreamingLine: String {
        latestRunningStatus.text
    }

    var latestCompletedMarkdown: String {
        FloatingPillStatusFormatter.latestCompletedMarkdown(transcript: transcript)
    }

    var latestCompletedSummary: String {
        FloatingPillStatusFormatter.latestCompletedSummary(transcript: transcript)
    }

    var pickersDisabled: Bool {
        busy || stopping || pendingApproval != nil
    }

    var canSubmit: Bool {
        !stopping && pendingApproval == nil &&
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func badgeState() -> (text: String, tone: StatusBadgeTone, dot: Bool) {
        if pendingApproval != nil || pendingPermission != nil {
            return (Localizer.string("panel.waiting"), .warning, true)
        }
        if needsUserInput {
            return (Localizer.string("status.needs_reply"), .warning, true)
        }
        if stopping {
            return (Localizer.string("status.stopping"), .live, true)
        }
        if busy {
            return (Localizer.string("panel.working"), .live, true)
        }
        return (Localizer.string("status.ready"), .neutral, false)
    }

    private func syncActivePresenceBackend() {
        activePresenceBackend.set(useFastGUIEngine ? .fastGUI : AgentPresenceBackend(agentKind: selectedAgentKind))
    }

    func refreshAgents() async {
        fastGUIProvider = LocalProviderDiscovery.discover()
        if fastGUIProvider != nil,
           (UserDefaults.standard.object(forKey: Self.useFastGUIKey) as? Bool) == true {
            useFastGUIEngine = true
        }
        syncActivePresenceBackend()
        activePermissionMode.set(defaultPermissionMode)
        agents = await registry.discoverAll()
    }

    func reloadFastGUIProvider() {
        let discovered = LocalProviderDiscovery.discover()
        fastGUIProvider = discovered
        if let discovered, let existing = fastGUIBackend {
            Task { await existing.updateProvider(discovered) }
        }
        if discovered != nil {
            selectFastGUIEngine()
        }
    }

    private func prewarmActiveAgentIfNeeded() async {
        guard !useFastGUIEngine,
              selectedAgentKind == .claudeCode,
              let exe = selectedAgentDescriptor?.executablePath,
              let ws = workspaceURL else {
            return
        }
        let mcpConfig = ensureMCPBridgeConfig()
        let backend = makeBackendIfNeeded(for: .claudeCode)
        guard let claude = backend as? ClaudeCodeAdapter else { return }
        let session = AgentSessionConfig(
            executablePath: exe,
            profile: effectiveProfile,
            secret: "",
            workspaceURL: ws,
            mcpServer: mcpConfig
        )
        await claude.warmUp(session: session)
    }

    func refreshPermissions(forceWrite: Bool = false) {
        let latest = MacPermissionService.allStatuses()
        let changed = (latest != permissionStatuses)
        if changed {
            permissionStatuses = latest
        }
        for item in latest where item.isGranted {
            requestedPermissions.remove(item.kind)
        }
        if changed || forceWrite {
            writeReadinessSnapshot()
        }
    }

    func writeReadinessSnapshot() {
        var perms: [String: String] = [:]
        var problems: [String] = []
        for s in permissionStatuses {
            perms[s.kind.rawValue] = s.state.rawValue
            if s.kind == .accessibility && !s.isGranted {
                problems.append("missing_accessibility")
            }
        }
        let snapshot = ReadinessSnapshot(
            version: "0.7.29",
            activeBackend: useFastGUIEngine ? "fast-gui" : selectedAgentKind.rawValue,
            permissionMode: defaultPermissionMode.rawValue,
            summonShortcut: SummonShortcutPreferences.shared.shortcut.displayString,
            voiceShortcut: VoiceController.shared.settings.talkShortcut.displayString,
            externalMCPEnabled: ExternalMCPPreferences.shared.isEnabled,
            permissions: perms,
            problems: problems
        )
        _ = ReadinessStatusWriter.write(snapshot)
    }

    func syncExternalMCPServer() {
        let prefs = ExternalMCPPreferences.shared
        if !prefs.isEnabled {
            Task { await externalMCPTasks.cancelRunning() }
            externalMCPBridge?.stop()
            externalMCPBridge = nil
            externalMCPRunning = false
            return
        }
        guard externalMCPBridge == nil, let executor = actionExecutor else {
            externalMCPRunning = (externalMCPBridge != nil)
            return
        }
        let token = prefs.readOrCreateToken()
        let bridge = MCPBridgeServer(
            socketPath: prefs.socketPath,
            sessionToken: token,
            expectedGeneration: nil,
            currentGenerationProvider: { [weak self] in
                guard let self else { return 0 }
                return await self.coordinator.generation
            },
            handler: { [weak self] name, args in
                if ExternalMCPTaskCall.recognizes(name) {
                    guard let self else {
                        return (true, ["status": "refused", "error": "app_unavailable"])
                    }
                    return await self.handleExternalWindowTask(name, arguments: args)
                }
                return await executor.executeTool(name: name, arguments: args)
            }
        )
        do {
            try bridge.start()
            externalMCPBridge = bridge
            externalMCPRunning = true
        } catch {
            externalMCPRunning = false
            status = "External MCP failed: \(error.localizedDescription)"
        }
    }

    private func handleExternalWindowTask(
        _ name: String, arguments: [String: Any]
    ) async -> (isError: Bool, payload: [String: Any]) {
        guard ExternalMCPPreferences.shared.isEnabled,
              let call = try? ExternalMCPTaskCall.parse(name, arguments: arguments) else {
            return (true, ["status": "refused", "error": "invalid_arguments"])
        }
        let id: UUID
        let outcome: ExternalMCPTasks.Outcome?
        switch call {
        case .status(let taskID):
            id = taskID
            outcome = await externalMCPTasks.status(taskID)
        case .cancel(let taskID):
            id = taskID
            outcome = await externalMCPTasks.cancel(taskID)
        case .start(let windowRef, let prompt, let mode):
            id = UUID()
            let writes = mode == .ask
            guard !writes || (defaultPermissionMode == .ask || defaultPermissionMode == .auto) else {
                return (true, ["status": "refused", "error": "writes_disabled"])
            }
            guard let target = try? windowScope.resolveWindow(windowRef: windowRef),
                  let scope = windowScope.workerScope(windowRef: windowRef, app: target.info.appName, workerID: id.uuidString),
                  let assigned = AssignedWindowTarget(
                    windowRef: windowRef, pid: target.identity.pid, appName: target.info.appName,
                    bundleIdentifier: target.identity.bundleIdentifier, windowTitle: target.info.title
                  ) else {
                return (true, ["status": "refused", "error": "window_not_in_scope"])
            }
            guard let provider = fastGUIProvider ?? LocalProviderDiscovery.discover() else {
                return (true, ["status": "refused", "error": "provider_unavailable"])
            }
            let generation = stopRevision
            let driver = LiveMacGUIDriver(inputFence: guiDriver.liveInputFence)
            let executor = VerifiedActionExecutor(
                scope: scope, approvalGate: approvalGate, guiDriver: driver,
                generationProvider: { [weak self] in
                    guard let self else { return .max }
                    return await self.externalTaskGeneration(writes: writes)
                },
                autoApproveSafeActionsProvider: { false }, workerID: id.uuidString,
                allowedResourceClasses: writes ? [.backgroundRead, .backgroundWrite] : [.backgroundRead],
                allowedToolNames: writes ? [.listScopedWindows, .readWindow, .press, .setValue] : [.listScopedWindows, .readWindow],
                requireApprovalForMutations: true,
                resourceBroker: resourceBroker,
                permissionModeProvider: { [box = activePermissionMode] in
                    let mode = box.get()
                    return writes && (mode == .ask || mode == .auto) ? .ask : .readOnly
                }
            )
            let backend = FastGUIBackend(
                executor: executor, guiDriver: driver, provider: provider, maxSteps: 6,
                perceptionMode: .axOnly, assignedWindow: assigned, workerID: id.uuidString,
                parallelEnabledProvider: { false }
            )
            var profile = effectiveProfile
            profile.permissionMode = writes ? .ask : .readOnly
            let session = AgentSessionConfig(
                generation: generation, executablePath: FastGUIBackend.sentinelExecutablePath,
                profile: profile, secret: "", workspaceURL: workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser
            )
            guard await externalMCPTasks.start(id: id, operation: { [weak self] in
                await self?.runExternalWindowTask(backend, session: session, id: id, prompt: prompt) ?? .cancelled
            }) else {
                return (true, ["status": "refused", "error": "external_task_busy"])
            }
            outcome = .running
        }
        guard let outcome else { return (true, ["status": "refused", "error": "unknown_task"]) }
        var fields = outcome.fields
        fields["task_id"] = id.uuidString
        return (false, fields)
    }

    private func externalTaskGeneration(writes: Bool) -> UInt64 {
        guard ExternalMCPPreferences.shared.isEnabled,
              !writes || (defaultPermissionMode == .ask || defaultPermissionMode == .auto) else { return .max }
        return stopRevision
    }

    private func runExternalWindowTask(
        _ backend: FastGUIBackend, session: AgentSessionConfig, id: UUID, prompt: String
    ) async -> ExternalMCPTasks.Outcome {
        runningPlanCount += 1
        defer { runningPlanCount = max(0, runningPlanCount - 1) }
        do {
            try Task.checkCancellation()
            try await backend.start(session: session)
            try Task.checkCancellation()
            try await backend.send(turn: AgentTurnRequest(turnID: id, generation: session.generation, prompt: prompt))
            for await event in backend.events {
                guard case .terminal(let terminal) = event, terminal.turnID == id else { continue }
                await backend.cancelAndDrain()
                switch terminal.outcome {
                case .success(let text):
                    let safe = String(SecretRedactor.redactPatterns(text ?? "").prefix(8000))
                    return terminal.needsInput ? .needsInput(safe) : .completed(safe)
                case .failure(_, let message), .uncertain(let message):
                    return .failed(String(SecretRedactor.redactPatterns(message).prefix(500)))
                case .cancelled:
                    return .cancelled
                }
            }
        } catch {
            await backend.cancelAndDrain()
            return Task.isCancelled ? .cancelled : .failed("Could not start the scoped Fast GUI task.")
        }
        await backend.cancelAndDrain()
        return Task.isCancelled ? .cancelled : .failed("The task ended without a result.")
    }

    func toggleSingleAppLockToFrontmost() {
        if lockedAppTarget != nil {
            AppTrustPolicyStore.shared.setLockedApp(nil)
            lockedAppTarget = nil
            status = Localizer.string("trust.unlocked")
            return
        }
        let front = guiDriver.frontmostAppInfo()
        guard !front.appName.isEmpty else { return }
        if AppTrustPolicyStore.shared.setLockedApp(front.appName) {
            lockedAppTarget = front.appName
            status = Localizer.format("trust.locked_to", front.appName)
        } else {
            status = Localizer.string("trust.cannot_lock_blocked")
        }
    }

    func addAttachment(_ item: ComposerContextAttachment) {
        guard attachments.count < ComposerContextAttachment.maxAttachments else { return }
        attachments.append(item)
    }

    func removeAttachment(id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    func attachContext(kind: String) {
        let provider = LiveComposerContextProvider.shared
        switch kind {
        case "selection":
            switch provider.captureSelectedText() {
            case .success(let att): addAttachment(att)
            case .failure(let err): status = "Selection: \(err)"
            }
        case "finder":
            switch provider.captureFinderSelection() {
            case .success(let att): addAttachment(att)
            case .failure(let err): status = "Finder: \(err)"
            }
        case "clipboard":
            switch provider.captureClipboard() {
            case .success(let att): addAttachment(att)
            case .failure(let err): status = "Clipboard: \(err)"
            }
        case "snip":
            Task {
                switch await provider.captureRegionSnip() {
                case .success(let att): addAttachment(att)
                case .failure: break
                }
            }
        default:
            break
        }
    }

    func toggleWorkflowRecording() {
        Task {
            if isRecordingWorkflow {
                let captured = await WorkflowRecorder.shared.stop()
                isRecordingWorkflow = false
                recordedWorkflowSteps = captured
                showWorkflowReviewSheet = true
            } else {
                await WorkflowRecorder.shared.start()
                isRecordingWorkflow = true
                status = Localizer.string("workflow.recording_active")
            }
        }
    }

    func runDemoTurn() {
        useDemoModeOnce = true
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = "Demo walkthrough"
        }
        submit(from: .panel)
    }

    func checkForUpdatesInteractively() async {
        updateStatusMessage = Localizer.string("updates.checking")
        switch await GitHubReleaseUpdateChecker.shared.checkForUpdate() {
        case .success(let release):
            if let release {
                availableUpdate = release
                updateStatusMessage = Localizer.format("updates.available", release.tagName)
                NSWorkspace.shared.open(release.htmlURL)
            } else {
                availableUpdate = nil
                updateStatusMessage = Localizer.string("updates.up_to_date")
            }
        case .failure:
            updateStatusMessage = Localizer.string("updates.check_failed")
        }
    }

    func requestPermission(_ kind: MacPermissionKind) async {
        requestedPermissions.insert(kind)
        _ = await MacPermissionService.request(kind)
        refreshPermissions()
    }

    func selectFastGUIEngine() {
        guard fastGUIProvider != nil else { return }
        useFastGUIEngine = true
        UserDefaults.standard.set(true, forKey: Self.useFastGUIKey)
        syncActivePresenceBackend()
        activePermissionMode.set(defaultPermissionMode)
        activeBackend = nil
        if busy || stopping || pendingApproval != nil {
            Task { await coordinator.stop(clearTranscript: false) }
        }
    }

    func setFastGUIPerceptionMode(_ mode: FastGUIPerceptionMode) {
        fastGUIPerceptionMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.fastGUIPerceptionModeKey)
        if let existing = fastGUIBackend {
            Task { await existing.updatePerceptionMode(mode) }
        }
    }

    func selectAgent(_ kind: AgentKind) {
        let changed = useFastGUIEngine || selectedAgentKind != kind
        guard changed else { return }
        useFastGUIEngine = false
        UserDefaults.standard.set(false, forKey: Self.useFastGUIKey)
        selectedAgentKind = kind
        UserDefaults.standard.set(kind.rawValue, forKey: RouterProfileStore.selectedAgentKey)
        syncActivePresenceBackend()
        activePermissionMode.set(defaultPermissionMode)
        activeBackend = nil
        if busy || stopping || pendingApproval != nil {
            Task { await coordinator.stop(clearTranscript: false) }
        }
        if kind == .claudeCode {
            Task { await prewarmActiveAgentIfNeeded() }
        }
    }

    func setDefaultPermissionMode(_ mode: PermissionMode) {
        defaultPermissionMode = mode
        activePermissionMode.set(mode)
        UserDefaults.standard.set(mode.rawValue, forKey: Self.defaultPermissionModeKey)
    }

    func chooseWorkspace() {
        guard !pickersDisabled else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            workspaceURL = url
            if !recentWorkspaces.contains(url) {
                recentWorkspaces.append(url)
            }
            UserDefaults.standard.set(url.path, forKey: RouterProfileStore.selectedWorkspaceKey)
            Task { await coordinator.stop(clearTranscript: false) }
        }
    }

    func refreshWindows() {
        refreshPermissions()
        availableWindows = windowScope.refreshAvailableWindows()
        selectedWindowRefs = []
        if !windowScope.isTrusted {
            status = Localizer.string("label.ax_not_granted")
        }
    }

    func toggleWindowScope(_ ref: String) {
        if selectedWindowRefs.contains(ref) {
            selectedWindowRefs.remove(ref)
        } else {
            selectedWindowRefs.insert(ref)
        }
        windowScope.setScopedWindows(Array(selectedWindowRefs))
    }

    private func ensureMCPBridgeConfig() -> MCPServerConfig? {
        guard let helperPath = Self.locateMCPHelper(),
              let executor = actionExecutor else {
            return nil
        }
        if mcpBridge == nil {
            let bridge = MCPBridgeServer(
                currentGenerationProvider: { [weak self] in
                    guard let self else { return 0 }
                    return await self.coordinator.generation
                }
            ) { name, args in
                await executor.executeTool(name: name, arguments: args)
            }
            if (try? bridge.start()) != nil {
                mcpBridge = bridge
            }
        }
        return mcpBridge?.mcpServerConfig(executablePath: helperPath)
    }

    func dismissMemoryFirstRunNotice() {
        memoryPreferences.hasShownFirstRunNotice = true
        showMemoryFirstRunNotice = false
    }

    func undoMemoryEntry(itemID: UUID, entryID: String) {
        Task {
            try? await memoryStore.softDeleteEntry(id: entryID)
            if let idx = transcript.firstIndex(where: { $0.id == itemID }),
               case .memoryConfirmation(_, let msg, let isErr, _) = transcript[idx].kind {
                transcript[idx].kind = .memoryConfirmation(entryID: entryID, message: msg, isError: isErr, undone: true)
            }
            if lastMemoryConfirmation?.itemID == itemID {
                lastMemoryConfirmation = nil
            }
            status = Localizer.string("memory.status.undone")
        }
    }

    private func handleExplicitMemoryCommand(_ command: LocalMemoryCommand, prompt: String) {
        let turnID = UUID()
        transcript.append(TranscriptItem(turnID: turnID, kind: .user(prompt)))
        Task {
            switch command {
            case .forgetLast:
                if let last = try? await memoryStore.lastUserSavedEntry() {
                    try? await memoryStore.softDeleteEntry(id: last.id)
                    let msg = Localizer.format("memory.status.forgot_entry", last.text)
                    transcript.append(TranscriptItem(turnID: turnID, kind: .memoryConfirmation(entryID: nil, message: msg, isError: false, undone: false)))
                    lastMemoryConfirmation = nil
                    status = Localizer.string("status.completed")
                } else {
                    let msg = Localizer.string("memory.status.nothing_to_forget")
                    transcript.append(TranscriptItem(turnID: turnID, kind: .memoryConfirmation(entryID: nil, message: msg, isError: true, undone: false)))
                    status = msg
                }

            case .remember(let scope, let appName, let text):
                let result = await memoryWriteGuard.write(
                    scope: scope,
                    appName: appName,
                    bundleIdentifier: nil,
                    kind: scope == .global ? .fact : .tip,
                    text: text,
                    sourceBackend: "user",
                    source: .user,
                    status: .active
                )
                switch result {
                case .saved(let entry):
                    let scopeLabel = entry.scope == .global
                        ? Localizer.string("memory.scope_global")
                        : (entry.appName ?? entry.scopeKey)
                    let msg = Localizer.format("memory.status.saved_entry", scopeLabel, entry.text)
                    await coordinator.appendSyntheticTurn(turnID: turnID, prompt: prompt, response: msg, isError: false)
                    await fastGUIBackend?.appendExternalTurn(prompt: prompt, outcome: msg)
                    pendingRestoredHistory.append(contentsOf: [
                        SavedHistoryPair(role: "user", text: "Previous request: \(prompt)"),
                        SavedHistoryPair(role: "assistant", text: "Result: \(msg)")
                    ])
                    lastMemoryConfirmation = (itemID: turnID, entryID: entry.id)
                    status = Localizer.string("status.completed")
                    saveCurrentChatIfEnabled()
                case .duplicate(let entry):
                    let msg = Localizer.format("memory.status.duplicate_entry", entry.text)
                    await coordinator.appendSyntheticTurn(turnID: turnID, prompt: prompt, response: msg, isError: false)
                    await fastGUIBackend?.appendExternalTurn(prompt: prompt, outcome: msg)
                    pendingRestoredHistory.append(contentsOf: [
                        SavedHistoryPair(role: "user", text: "Previous request: \(prompt)"),
                        SavedHistoryPair(role: "assistant", text: "Result: \(msg)")
                    ])
                    lastMemoryConfirmation = nil
                    status = Localizer.string("status.completed")
                    saveCurrentChatIfEnabled()
                case .rejected(let reason):
                    let msg = Localizer.format("memory.reject_reason", reason.rawValue)
                    await coordinator.appendSyntheticTurn(turnID: turnID, prompt: prompt, response: msg, isError: true)
                    lastMemoryConfirmation = nil
                    status = msg
                }
            }
        }
    }

    private func appendInstantResult(turnID: UUID, prompt: String, text: String, isError: Bool, statusMessage: String) {
        let finalStatus = isError ? statusMessage : Localizer.string("status.completed")
        status = finalStatus
        let backend = fastGUIBackend
        let coord = coordinator
        pendingRestoredHistory.append(contentsOf: [
            SavedHistoryPair(role: "user", text: "Previous request: \(prompt)"),
            SavedHistoryPair(role: "assistant", text: "Result: \(text)")
        ])
        Task {
            await coord.appendSyntheticTurn(turnID: turnID, prompt: prompt, response: text, isError: isError)
            await backend?.appendExternalTurn(prompt: prompt, outcome: text)
            await MainActor.run {
                self.saveCurrentChatIfEnabled()
            }
        }
    }

    func submit(from surface: ChatSurface, onMissingAgent: (() -> Void)? = nil) {
        guard canSubmit else { return }

        let profile = effectiveProfile
        let rawPrompt = draft
        draft = ""
        lastSubmittedPrompt = rawPrompt
        dismissedLastResult = false
        let ws = workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser

        // Check slash commands & saved snippets before routing.
        var prompt = rawPrompt
        if let match = SlashCommandParser.parse(rawPrompt, snippets: PromptSnippetStore.shared.snippets) {
            switch match {
            case .builtIn(let cmd, let arg):
                switch cmd {
                case .guide:
                    setDefaultPermissionMode(.readOnly)
                    guard !arg.isEmpty else { return }
                    prompt = arg
                case .dry:
                    setDefaultPermissionMode(.dryRun)
                    guard !arg.isEmpty else { return }
                    prompt = arg
                case .ask:
                    setDefaultPermissionMode(.ask)
                    guard !arg.isEmpty else { return }
                    prompt = arg
                case .auto:
                    setDefaultPermissionMode(.auto)
                    guard !arg.isEmpty else { return }
                    prompt = arg
                case .lock:
                    if arg.isEmpty {
                        toggleSingleAppLockToFrontmost()
                    } else if AppTrustPolicyStore.shared.setLockedApp(arg) {
                        lockedAppTarget = arg
                        status = Localizer.format("trust.locked_to", arg)
                    } else {
                        status = Localizer.string("trust.cannot_lock_blocked")
                    }
                    return
                case .unlock:
                    AppTrustPolicyStore.shared.setLockedApp(nil)
                    lockedAppTarget = nil
                    status = Localizer.string("trust.unlocked")
                    return
                case .record:
                    toggleWorkflowRecording()
                    return
                case .clear:
                    stop(clear: true)
                    return
                case .demo:
                    useDemoModeOnce = true
                    prompt = arg.isEmpty ? "Demo walkthrough" : arg
                case .brief:
                    prompt = arg.isEmpty ? "Summarize unread Mail, today's Calendar events, and open Reminders using read-only tools." : arg
                case .fast:
                    setAgentQualityMode(.fast)
                    return
                case .quality:
                    setAgentQualityMode(.quality)
                    return
                case .export:
                    exportCurrentChatAuditBundle()
                    return
                case .chats:
                    Task {
                        let list = await ChatSessionStore.shared.listSummaries()
                        await MainActor.run {
                            self.savedChatSummaries = list
                            self.showSavedChatsSheet = true
                        }
                    }
                    return
                case .vault:
                    Task {
                        let entries = await CredentialVault.shared.listEntries()
                        await MainActor.run {
                            let names = entries.map { "\($0.label) (\($0.id))" }.joined(separator: ", ")
                            self.status = entries.isEmpty ? "Vault is empty. Add entries in Settings › General." : "Vault: \(names)"
                        }
                    }
                    return
                }
            case .snippet(_, let expanded):
                prompt = expanded
            }
        }

        // Compose attached context (bounded untrusted framing) + first image for Fast GUI.
        let currentAttachments = attachments
        attachments = []
        let attachedImageBase64 = currentAttachments.compactMap(\.firstImageBase64JPEG).first
        prompt = ComposerContextFormatter.composePrompt(userPrompt: prompt, attachments: currentAttachments)

        // Steer the running task when the user sends a follow-up mid-turn.
        if busy {
            Task {
                _ = try? await coordinator.steer(prompt: prompt)
            }
            return
        }

        // Zero-key offline demo turn.
        if useDemoModeOnce {
            useDemoModeOnce = false
            Task {
                let demo = DemoFixtureBackend(presenceSink: presenceSink)
                await coordinator.configureSession(
                    backend: demo,
                    executablePath: "freejump://demo",
                    profile: profile,
                    secret: "",
                    workspaceURL: ws,
                    mcpServer: nil
                )
                _ = try? await coordinator.send(prompt: prompt)
            }
            return
        }

        // 0ms explicit memory command ("remember that ..." / "nhớ rằng ..." / "forget that").
        if let memoryCmd = LocalInstantCommandRouter.matchMemoryCommand(prompt) {
            handleExplicitMemoryCommand(memoryCmd, prompt: prompt)
            return
        }

        // 0ms local fast path for unambiguous single-step EN/VI commands (disabled in Guide / Read-Only mode).
        // Execute off @MainActor so NSWorkspace/AX/open never blocks the main RunLoop.
        if defaultPermissionMode != .readOnly,
           let instant = LocalInstantCommandRouter.match(prompt),
           let executor = actionExecutor {
            Task.detached(priority: .userInitiated) { [weak self] in
                let turnID = UUID()
                let result: (isError: Bool, payload: [String: Any])
                if instant.toolName == "press_key", instant.arguments["combo"] == "cmd+z" {
                    result = await executor.executeSmartUndo()
                } else {
                    result = await executor.executeTool(name: instant.toolName, arguments: instant.toDictionary())
                }
                let msg = (result.payload["message"] as? String) ?? instant.displaySummary
                let text = result.isError ? "⚠️ \(msg)" : "✅ \(instant.displaySummary)"
                await self?.appendInstantResult(turnID: turnID, prompt: prompt, text: text, isError: result.isError, statusMessage: msg)
            }
            return
        }

        Task {
            // Fast GUI Direct Engine (FreeFall-style direct SSE streaming, zero CLI cold-start).
            if useFastGUIEngine {
                guard let provider = fastGUIProvider ?? LocalProviderDiscovery.discover(),
                      let executor = actionExecutor else {
                    if draft.isEmpty {
                        draft = prompt
                    }
                    status = Localizer.string("settings.fast_gui.unavailable")
                    onMissingAgent?()
                    return
                }
                fastGUIProvider = provider
                let configuredMaxSteps = UserDefaultsUsageBudgetPreferences.shared.config.maxSteps
                let resolvedMaxSteps = configuredMaxSteps > 0 ? configuredMaxSteps : 24
                let backend: FastGUIBackend
                if let existing = fastGUIBackend {
                    await existing.updateProvider(provider)
                    await existing.updatePerceptionMode(fastGUIPerceptionMode)
                    await existing.updateMaxSteps(resolvedMaxSteps)
                    backend = existing
                } else {
                    let created = FastGUIBackend(
                        executor: executor,
                        guiDriver: guiDriver,
                        provider: provider,
                        maxSteps: resolvedMaxSteps,
                        onOverlayCommand: { cmd in
                            Task { @MainActor in
                                TargetOverlayController.shared.apply(cmd)
                            }
                        },
                        presenceSink: presenceSink,
                        memoryStore: memoryStore,
                        memoryGuard: memoryWriteGuard,
                        memoryBuilder: memoryContextBuilder,
                        discoveryHook: discoveryHook,
                        memoryPreferences: memoryPreferences,
                        perceptionMode: fastGUIPerceptionMode,
                        parallelEnabledProvider: { [prefs = parallelPreferences] in
                            prefs.currentConfig().isParallelEnabled
                        }
                    )
                    fastGUIBackend = created
                    backend = created
                }
                let liveHistory = await fastGUIBackend?.exportCompactedHistory() ?? []
                let preservedHistory = liveHistory.isEmpty ? pendingRestoredHistory : liveHistory
                if let attachedImageBase64 {
                    await backend.setNextAttachedImageBase64JPEG(attachedImageBase64)
                }
                await coordinator.configureSession(
                    backend: backend,
                    executablePath: FastGUIBackend.sentinelExecutablePath,
                    profile: profile,
                    secret: "",
                    workspaceURL: ws,
                    mcpServer: nil
                )
                if !preservedHistory.isEmpty {
                    await backend.restoreCompactedHistory(preservedHistory)
                }
                do {
                    _ = try await coordinator.send(prompt: prompt)
                } catch {
                    status = error.localizedDescription
                }
                return
            }

            if agents.isEmpty {
                await refreshAgents()
            }
            guard let exe = selectedAgentDescriptor?.executablePath else {
                if draft.isEmpty {
                    draft = prompt
                }
                status = Localizer.string("status.missing_agent")
                onMissingAgent?()
                return
            }

            let backend = makeBackendIfNeeded(for: selectedAgentKind)
            var mcpConfig: MCPServerConfig? = nil
            if selectedAgentKind.defaultCapabilities.mcp {
                // Lazily attach MCP bridge without running slow synchronous AX refresh on @MainActor.
                // WindowScopeManager auto-scopes visible non-blocked windows lazily on first list_scoped_windows call.
                mcpConfig = ensureMCPBridgeConfig()
            }

            await coordinator.configureSession(
                backend: backend,
                executablePath: exe,
                profile: profile,
                secret: "",
                workspaceURL: ws,
                mcpServer: mcpConfig
            )
            do {
                _ = try await coordinator.send(prompt: prompt)
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func respondToPermission(requestID: String, allow: Bool) {
        Task {
            await coordinator.respondToPermission(requestID: requestID, allow: allow)
        }
    }

    func cancelWorker(_ workerID: String) {
        Task {
            await orchestrator.cancelWorker(workerID)
        }
    }

    func approveReadOnlyBatch(forWorker workerID: String) {
        Task {
            _ = await approvalGate.approveReadOnlyBatch(forWorker: workerID)
        }
    }

    func rejectPlan() {
        Task {
            await orchestrator.rejectPlan()
        }
    }

    func runParallelPlanAndSynthesize(_ plan: SubtaskPlan) async -> (ScheduleExecutionReport, SynthesisOutput) {
        let cfg = parallelPreferences.currentConfig()
        let promptContext = userPromptsInSession.last ?? ""
        let capturedProvider = fastGUIProvider ?? LocalProviderDiscovery.discover()
        let capturedAutoApprove = (defaultPermissionMode == .auto)
        let capturedPerception = fastGUIPerceptionMode
        let capturedWorkspace = workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser
        let capturedProfile = effectiveProfile
        let capturedOrch = orchestrator
        let capturedGate = approvalGate
        let capturedGUI = guiDriver
        let capturedSink = presenceSink
        let capturedScope = windowScope
        let capturedMemStore = memoryStore
        let capturedMemBuilder = memoryContextBuilder
        let capturedMemPrefs = memoryPreferences
        runningPlanCount += 1
        defer { runningPlanCount = max(0, runningPlanCount - 1) }

        guard let provider = capturedProvider else {
            let emptyReport = ScheduleExecutionReport(planID: plan.planID, results: [], timelines: [], totalWallMs: 0, abortedEarly: true)
            let synth = SynthesisOutput(text: "A model provider is unavailable for parallel execution.", usedFallback: true, citedWorkers: [], missingOrFailedWorkers: plan.subtasks.map(\.title))
            return (emptyReport, synth)
        }

        let runnerConfig = ParallelWorkerRunnerConfig(
            provider: provider,
            profile: capturedProfile,
            workspaceURL: capturedWorkspace,
            perceptionMode: capturedPerception,
            autoApproveSafeActions: capturedAutoApprove
        )
        return await ParallelWorkerRunner.executePlan(
            plan,
            userPrompt: promptContext,
            config: cfg,
            runnerConfig: runnerConfig,
            orchestrator: capturedOrch,
            parentScope: capturedScope,
            approvalGate: capturedGate,
            parentGUIDriver: capturedGUI,
            presenceSink: capturedSink,
            memoryStore: capturedMemStore,
            memoryBuilder: capturedMemBuilder,
            memoryPreferences: capturedMemPrefs
        )
    }

    func approvePlan(_ plan: SubtaskPlan) {
        let promptContext = userPromptsInSession.last ?? ""
        let revision = stopRevision
        Task {
            guard revision == stopRevision else { return }
            let (_, synth) = await runParallelPlanAndSynthesize(plan)
            guard revision == stopRevision else { return }
            let turnID = UUID()
            await coordinator.appendSyntheticTurn(turnID: turnID, prompt: promptContext, response: synth.text, isError: false)
            await fastGUIBackend?.appendExternalTurn(prompt: promptContext, outcome: synth.text)
            await MainActor.run { [weak self] in
                guard let self, revision == self.stopRevision else { return }
                self.pendingRestoredHistory.append(contentsOf: [
                    SavedHistoryPair(role: "user", text: "Previous request: \(promptContext)"),
                    SavedHistoryPair(role: "assistant", text: "Result: \(synth.text)")
                ])
                self.status = Localizer.string("status.completed")
                self.saveCurrentChatIfEnabled()
            }
        }
    }

    func continueAfterBudgetPause() {
        Task { await coordinator.continueAfterBudgetPause() }
    }

    func stopAfterBudgetPause() {
        Task { await coordinator.stopAfterBudgetPause() }
    }

    func decideMacApproval(approve: Bool) {
        guard let req = pendingApproval else { return }
        Task {
            _ = await approvalGate.decide(
                requestID: req.id,
                expectedGeneration: req.generation,
                expectedCall: req.call,
                approve: approve
            )
        }
    }

    func stopAndEdit() {
        let saved = lastSubmittedPrompt
        stop(clear: false)
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !saved.isEmpty {
            draft = saved
        }
    }

    func emergencyStop() {
        guard busy || pendingApproval != nil || pendingPermission != nil || runningPlanCount > 0 else { return }
        stop()
    }

    func stop(clear: Bool = false) {
        stopRevision &+= 1
        let fence = guiDriver.liveInputFence
        let stopEpoch = fence.suspend()
        guiDriver.releaseAllHeldInput()
        TargetOverlayController.shared.clearImmediately()
        let backend = fastGUIBackend
        if clear {
            lastSubmittedPrompt = ""
            lastMemoryConfirmation = nil
            pendingRestoredHistory = []
            currentChatID = ChatSessionStore.primaryPersonalSessionID
            Task {
                await discoveryHook.resetSession()
                await backend?.clearSessionHistory()
                await ChatSessionStore.shared.clearPrimaryPersonalSession()
            }
        }
        Task {
            if !clear, let exported = await backend?.exportCompactedHistory(), !exported.isEmpty {
                await MainActor.run {
                    self.pendingRestoredHistory = exported
                }
            }
            await externalMCPTasks.cancelRunning()
            await orchestrator.stopAll(clearTranscript: clear)
            fence.resume(after: stopEpoch)
        }
    }

    func surfaceHidden(_ surface: ChatSurface) {
        if pendingApproval != nil {
            stop()
        }
    }

    func terminateAfterStopping() async {
        await externalMCPTasks.cancelRunning()
        externalMCPBridge?.stop()
        await coordinator.stop(clearTranscript: true)
        userInputTakeoverMonitor.stop()
        mcpBridge?.stop()
        mcpBridge = nil
        NSApp.terminate(nil)
    }

    private func makeBackendIfNeeded(for kind: AgentKind) -> any AgentBackend {
        if let existing = activeBackend, existing.kind == kind {
            return existing
        }
        let backend: any AgentBackend
        switch kind {
        case .claudeCode:
            backend = ClaudeCodeAdapter(memoryBuilder: memoryContextBuilder)
        case .codex:
            backend = CodexAdapter(memoryBuilder: memoryContextBuilder)
        case .openCode:
            let drv = guiDriver
            backend = OpenCodeAdapter(
                memoryBuilder: memoryContextBuilder,
                frontmostAppProvider: {
                    let info = drv.frontmostAppInfo()
                    return (appName: info.appName, bundleIdentifier: info.bundleIdentifier)
                }
            )
        case .pi:
            let drv = guiDriver
            backend = PiAdapter(
                memoryBuilder: memoryContextBuilder,
                frontmostAppProvider: {
                    let info = drv.frontmostAppInfo()
                    return (appName: info.appName, bundleIdentifier: info.bundleIdentifier)
                }
            )
        case .geminiCLI:
            backend = GeminiCLIAdapter(memoryBuilder: memoryContextBuilder)
        }
        activeBackend = backend
        return backend
    }

    private static func locateMCPHelper() -> String? {
        if let bundleExec = Bundle.main.executableURL {
            let sibling = bundleExec.deletingLastPathComponent().appendingPathComponent("FreeJumpMCP").path
            if FileManager.default.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        let devBuild = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .appendingPathComponent("FreeJumpMCP").path
        if FileManager.default.isExecutableFile(atPath: devBuild) {
            return devBuild
        }
        return nil
    }
}

@MainActor
struct ChatWindow: View {
    @ObservedObject var model: ChatWindowModel
    let surface: ChatSurface
    var floating: FloatingComposerController? = nil
    var settingsWindow: SettingsWindowController? = nil
    var doctorWindow: DoctorWindowController? = nil
    var permissionSetup: PermissionSetupWindowController? = nil
    var onExpand: (() -> Void)? = nil
    @State private var confirmClear = false
    @State private var pillInputHeight: CGFloat = 22
    @State private var expandedInputHeight: CGFloat = 28
    @State private var emptyMascotFloat = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("io.github.niko0xdev.freejump.appearance") private var appearanceRaw: String = FJAppearance.system.rawValue
    @ObservedObject private var voice = VoiceController.shared

    private var compact: Bool { surface == .panel }

    var body: some View {
        Group {
            if compact {
                panelLayout
            } else {
                expandedLayout
            }
        }
        .preferredColorScheme(FJAppearance(rawValue: appearanceRaw)?.colorScheme)
        .background(SurfaceLifecycle(onClose: { model.surfaceHidden(surface) }))
        .sheet(isPresented: Binding(
            get: { !compact && model.scopePickerSurface == surface },
            set: { if !$0 && model.scopePickerSurface == surface { model.scopePickerSurface = nil } }
        )) {
            MacScopePickerSheet(
                windows: model.availableWindows,
                selectedRefs: model.selectedWindowRefs,
                trusted: model.windowScope.isTrusted,
                onRefresh: model.refreshWindows,
                onToggle: model.toggleWindowScope,
                onRequestAX: {
                    permissionSetup?.show(kind: .accessibility, model: model)
                    Task { await model.requestPermission(.accessibility); model.refreshWindows() }
                },
                onClose: { model.scopePickerSurface = nil }
            )
        }
        .confirmationDialog(Localizer.string("label.confirm_clear_draft"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(Localizer.string("label.discard_and_new"), role: .destructive) { model.stop(clear: true) }
        }
        .onExitCommand {
            if voice.phase == .listening || voice.isStarting {
                voice.cancel()
            } else if voice.phase == .speaking {
                voice.stopSpeaking()
            } else if model.busy || model.pendingApproval != nil {
                model.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
        .sheet(isPresented: $model.showWorkflowReviewSheet) {
            WorkflowReviewSheet(
                steps: model.recordedWorkflowSteps,
                onSaved: { pack in
                    model.status = "Saved skill pack: \(pack.appName)"
                },
                onClose: {
                    model.showWorkflowReviewSheet = false
                }
            )
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                    provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                        if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                            Task { @MainActor in model.addAttachment(.filePath(path: url.path)) }
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier("public.image") {
                    provider.loadDataRepresentation(forTypeIdentifier: "public.image") { data, _ in
                        if let data, data.count <= ComposerContextAttachment.maxImageBytes {
                            Task { @MainActor in model.addAttachment(.imageData(data: data, label: "Dropped Image")) }
                        }
                    }
                }
            }
            return true
        }
    }

    // MARK: - Floating Pill (Figma 25:560 · Idle / Typing / Running · 320pt)
    private var hasDraftText: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitAction() {
        model.submit(from: surface) {
            if let permissionSetup {
                doctorWindow?.show(model: model, permissionSetup: permissionSetup)
            }
        }
    }

    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
    }

    private var idlePillView: some View {
        HStack(alignment: pillInputHeight > 28 ? .bottom : .center, spacing: 6) {
            // Left slot: Hide composer
            Button {
                floating?.hide()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FJTheme.textSecondary)
                    .fjHoverCircle(size: 24)
            }
            .buttonStyle(.plain)
            .help(Localizer.string("action.hide_panel"))
            .accessibilityLabel(Localizer.string("action.hide_panel"))

            // Center slot: Auto-wrapping, tight auto-growing input
            ZStack(alignment: .topLeading) {
                ChatComposer(
                    draft: $model.draft,
                    compactSingleLine: true,
                    minHeight: 22,
                    maxHeight: 128,
                    onHeightChange: { height in
                        pillInputHeight = height
                    },
                    onSend: submitAction
                )
                .frame(height: pillInputHeight)

                if model.draft.isEmpty {
                    Text(Localizer.string("panel.pill_placeholder"))
                        .font(.system(size: 13))
                        .foregroundStyle(FJTheme.textTertiary)
                        .padding(.leading, 9)
                        .padding(.top, 3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            // Right slot: Mic button + Send button (Typing) or controls chevron (Idle)
            HStack(spacing: 4) {
                VoiceMicButton(voice: voice, style: .pill)
                if hasDraftText {
                    sendIconButton(compact: true)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else {
                    Menu {
                        Button(Localizer.string("action.expand")) {
                            onExpand?()
                        }
                        Button(Localizer.string("action.new_chat")) {
                            model.stop(clear: true)
                        }
                        .disabled(model.transcript.isEmpty)
                        Divider()
                        Button(Localizer.string("action.settings")) {
                            if let permissionSetup {
                                settingsWindow?.show(
                                    model: model,
                                    permissionSetup: permissionSetup,
                                    initialTab: model.hasMissingCorePermission ? .permissions : .agents
                                )
                            }
                        }
                        Button(Localizer.string("action.doctor")) {
                            if let permissionSetup {
                                doctorWindow?.show(model: model, permissionSetup: permissionSetup)
                            }
                        }
                        Button(Localizer.string("action.reset_position")) {
                            floating?.resetPosition()
                        }
                        Divider()
                        Button(Localizer.string(model.lockedAppTarget == nil ? "trust.lock_frontmost" : "trust.unlock_app")) {
                            model.toggleSingleAppLockToFrontmost()
                        }
                        Button(Localizer.string(model.isRecordingWorkflow ? "workflow.stop_recording" : "workflow.start_recording")) {
                            model.toggleWorkflowRecording()
                        }
                        Button(Localizer.string("demo.try_btn")) {
                            model.runDemoTurn()
                        }
                        Menu(Localizer.string("context.attach_menu")) {
                            Button(Localizer.string("context.selection")) { model.attachContext(kind: "selection") }
                            Button(Localizer.string("context.finder")) { model.attachContext(kind: "finder") }
                            Button(Localizer.string("context.clipboard")) { model.attachContext(kind: "clipboard") }
                            Button(Localizer.string("context.snip")) { model.attachContext(kind: "snip") }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(FJTheme.textSecondary)
                            .fjHoverCircle(size: 24)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(Localizer.string("action.toggle_drawer"))
                    .accessibilityLabel(Localizer.string("action.toggle_drawer"))
                    .transition(.opacity)
                }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .frame(width: 368)
        .frame(minHeight: 36)
        .background(
            ZStack {
                pillShape.fill(.ultraThinMaterial)
                pillShape.fill(FJTheme.bgPopover.opacity(0.88))
                WindowDragArea(showHandCursor: false)
            }
        )
        .overlay(
            pillShape.strokeBorder(
                voice.phase == .listening
                    ? FJTheme.statusError.opacity(0.75)
                    : (hasDraftText ? FJTheme.accentDefault.opacity(0.65) : FJTheme.borderDefault),
                lineWidth: (voice.phase == .listening || hasDraftText) ? 0.75 : FJTheme.hairline
            )
        )
        .animation(FJMotion.snappy, value: pillInputHeight)
        .animation(FJMotion.snappy, value: hasDraftText)
        .animation(FJMotion.snappy, value: voice.phase)
    }

    private var runningPillView: some View {
        let running = model.latestRunningStatus
        let isWaiting = model.pendingApproval != nil || model.pendingPermission != nil
        let activeWorkerLabel: String? = {
            if model.activeWorkerCount > 1 {
                return Localizer.format("parallel.pill.agents_working", model.activeWorkerCount)
            }
            if model.activeWorkerCount == 1,
               let active = model.workers.first(where: { !$0.state.isTerminal }) {
                return "\(active.title) · \(active.lastStatus)"
            }
            return nil
        }()
        let statusText = activeWorkerLabel ?? running.text
        return HStack(spacing: 8) {
            // Left slot: Glide mascot replaces close button while running
            GlideMascotView(pose: isWaiting ? .waiting : .working, size: 22)
                .overlay(WindowDragArea(showHandCursor: true))
                .help(Localizer.string("action.drag_bar"))

            // Center slot: Draggable live status line
            HStack(spacing: 4) {
                Group {
                    if let activeWorkerLabel {
                        Text(activeWorkerLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                    } else {
                        switch running.kind {
                        case .tool:
                            Text(running.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(FJTheme.textPrimary)
                        case .message:
                            MarkdownText(
                                markdown: running.text,
                                fontSize: 12,
                                inline: true,
                                textColor: FJTheme.textPrimary
                            )
                        case .status:
                            Text(statusText)
                                .font(.system(size: 12))
                                .foregroundStyle(FJTheme.textSecondary)
                        }
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .id(statusText)
                .contentTransition(.opacity)
                .transition(.opacity)
                .animation(FJMotion.micro, value: statusText)
                Spacer(minLength: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(WindowDragArea(showHandCursor: true))
            .help(Localizer.string("action.drag_bar"))

            // Right slot: Stop & Edit (optional) + Compact Stop button
            HStack(spacing: 4) {
                if !model.stopping && !model.lastSubmittedPrompt.isEmpty {
                    Button {
                        model.stopAndEdit()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(FJTheme.textSecondary)
                            .fjHoverCircle(size: 22)
                    }
                    .buttonStyle(.plain)
                    .help(Localizer.string("action.stop_and_edit"))
                    .accessibilityLabel(Localizer.string("action.stop_and_edit"))
                }
                runningStopButton
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .frame(width: 368, height: 36)
        .background(
            ZStack {
                pillShape.fill(.ultraThinMaterial)
                pillShape.fill(FJTheme.bgPopover.opacity(0.88))
                WindowDragArea(showHandCursor: false)
            }
        )
        .overlay(FJRunningBorderOverlay(shape: pillShape, isActive: !model.stopping))
    }

    private var panelLayout: some View {
        let suggestions = SlashCommandParser.suggestions(for: model.draft, snippets: PromptSnippetStore.shared.snippets)
        let isRunningState = model.busy || model.stopping || model.pendingApproval != nil || model.pendingPermission != nil || model.activeWorkerCount > 0 || model.runningPlanCount > 0
        return VStack(spacing: 6) {
            if model.isRecordingWorkflow || model.lockedAppTarget != nil || !model.attachments.isEmpty {
                HStack(spacing: 5) {
                    if model.isRecordingWorkflow {
                        Button { model.toggleWorkflowRecording() } label: {
                            HStack(spacing: 4) {
                                Circle().fill(FJTheme.statusError).frame(width: 5.5, height: 5.5)
                                Text(Localizer.string("workflow.recording_badge"))
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(FJTheme.statusError)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(FJTheme.statusErrorBg, in: Capsule())
                            .overlay(Capsule().strokeBorder(FJTheme.statusError.opacity(0.35), lineWidth: FJTheme.hairline))
                        }
                        .buttonStyle(.plain)
                    }
                    if let locked = model.lockedAppTarget {
                        Button { model.toggleSingleAppLockToFrontmost() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill").font(.system(size: 9))
                                Text(locked)
                                Image(systemName: "xmark").font(.system(size: 8))
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(FJTheme.bgPopover.opacity(0.92), in: Capsule())
                            .overlay(Capsule().strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline))
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(model.attachments) { att in
                        Button { model.removeAttachment(id: att.id) } label: {
                            HStack(spacing: 3) {
                                Text(att.chipLabel).lineLimit(1)
                                Image(systemName: "xmark").font(.system(size: 8))
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(FJTheme.accentDefault)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 3)
                            .background(FJTheme.accentSoft, in: Capsule())
                            .overlay(Capsule().strokeBorder(FJTheme.accentDefault.opacity(0.25), lineWidth: FJTheme.hairline))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 368, alignment: .leading)
                .transition(FJMotion.popIn)
            }

            Group {
                if isRunningState {
                    runningPillView
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    idlePillView
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(FJMotion.snappy, value: isRunningState)

            if !suggestions.isEmpty && !model.busy {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(suggestions) { item in
                        SlashSuggestionRow(
                            trigger: item.trigger,
                            hint: item.isBuiltIn ? Localizer.string("slash.\(item.title).hint") : item.title
                        ) {
                            model.draft = "\(item.trigger) "
                        }
                    }
                }
                .padding(4)
                .frame(width: 368)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: 13, style: .continuous).fill(FJTheme.bgPopover.opacity(0.92))
                    }
                )
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline))
                .transition(FJMotion.popIn)
            }

            if VoiceStatusRow(voice: voice).isVisible {
                VoiceFloatingStatusPill(voice: voice)
                    .transition(FJMotion.popIn)
            }

            if let approval = model.pendingApproval {
                macApprovalCard(approval, compact: true)
                    .frame(width: 380)
                    .transition(FJMotion.popIn)
            } else if let perm = model.pendingPermission {
                panelPermissionCard(perm)
                    .frame(width: 380)
                    .transition(FJMotion.popIn)
            } else if let plan = model.pendingPlan {
                SubtaskPlanCard(
                    plan: plan,
                    windowLabel: model.windowScope.labelForSelectedWindow,
                    onApprove: model.approvePlan,
                    onReject: model.rejectPlan
                )
                .frame(width: 380)
                .transition(FJMotion.popIn)
            } else if model.showMemoryFirstRunNotice {
                memoryFirstRunNoticeCard(compact: true)
                    .frame(width: 360)
                    .transition(FJMotion.popIn)
            } else if !model.busy && !model.stopping && model.activeWorkerCount == 0 && model.runningPlanCount == 0 && model.pendingPlan == nil && !model.dismissedLastResult && !model.latestCompletedMarkdown.isEmpty {
                CompletedWhisperCard(
                    markdown: model.latestCompletedMarkdown,
                    needsInput: model.needsUserInput,
                    turnCount: model.userPromptsInSession.count,
                    undoAction: model.lastMemoryConfirmation.map { pair in
                        { model.undoMemoryEntry(itemID: pair.itemID, entryID: pair.entryID) }
                    },
                    onExpand: onExpand,
                    onReset: { model.stop(clear: true) },
                    onDismiss: { model.dismissedLastResult = true }
                )
                .transition(FJMotion.popIn)
            }
        }
        .fixedSize()
        .animation(FJMotion.snappy, value: suggestions.isEmpty)
        .animation(FJMotion.snappy, value: model.pendingApproval != nil)
        .animation(FJMotion.snappy, value: model.pendingPermission != nil)
        .animation(FJMotion.snappy, value: model.dismissedLastResult)
        .animation(FJMotion.snappy, value: model.showMemoryFirstRunNotice)
        .animation(FJMotion.snappy, value: model.attachments.count)
        .animation(FJMotion.snappy, value: model.isRecordingWorkflow)
        .animation(FJMotion.snappy, value: model.lockedAppTarget)
        .animation(FJMotion.snappy, value: voice.phase)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PanelSizeKey.self, value: geo.size)
            }
        )
        .onPreferenceChange(PanelSizeKey.self) { size in
            floating?.updateSize(width: size.width, height: size.height)
        }
    }

    private func panelPermissionCard(_ request: PermissionRequestEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                GlideMascotView(pose: .waiting, size: 28)
                Image(systemName: "hand.raised")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FJTheme.statusWarning)
                    .accessibilityHidden(true)
                Text(Localizer.format("permission.agent_wants", model.activeAgentDisplayName, request.toolName))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
            }
            if !request.summary.isEmpty {
                Text(request.summary)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(FJTheme.textPrimary)
                    .lineLimit(3)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FJTheme.bgInput, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                            .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                    )
            }
            Text(Localizer.format(
                "permission.context_line",
                model.workspaceURL?.lastPathComponent ?? "~",
                model.effectiveProfile.permissionMode.displayName
            ))
            .font(.system(size: 11))
            .foregroundStyle(FJTheme.textSecondary)

            HStack(spacing: 8) {
                Spacer()
                Button(Localizer.string("action.deny")) {
                    model.respondToPermission(requestID: request.requestID, allow: false)
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                Button(Localizer.string("action.allow_once")) {
                    model.respondToPermission(requestID: request.requestID, allow: true)
                }
                .buttonStyle(FJPrimaryButtonStyle())
            }
        }
        .padding(12)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(FJTheme.statusWarningBg.opacity(0.92))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous)
                .strokeBorder(FJTheme.statusWarning.opacity(0.45), lineWidth: 0.75)
        )
    }

    // MARK: - Expanded Chat Window (1100×720)
    private var expandedLayout: some View {
        let badge = model.badgeState()
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    FreeJumpBrandMark(size: 20)
                    Text("FreeJump")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    iconToolbarButton("square.and.pencil", help: "action.new_chat") {
                        if model.draft.isEmpty { model.stop(clear: true) } else { confirmClear = true }
                    }
                    .disabled(model.stopping)
                }
                .padding(.top, 26)

                VStack(alignment: .leading, spacing: 4) {
                    Text(Localizer.string("window.session_label"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)
                    ForEach(Array(model.userPromptsInSession.enumerated()), id: \.offset) { _, prompt in
                        SessionPromptRow(prompt: prompt)
                    }
                }

                Spacer()

                Rectangle()
                    .fill(FJTheme.borderSubtle)
                    .frame(height: FJTheme.hairline)
                HStack(spacing: 6) {
                    Button {
                        if let permissionSetup {
                            doctorWindow?.show(model: model, permissionSetup: permissionSetup)
                        }
                    } label: {
                        Label(Localizer.string("action.doctor"), systemImage: "stethoscope")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FJTheme.textSecondary)
                    Spacer()
                    Button {
                        if let permissionSetup {
                            settingsWindow?.show(model: model, permissionSetup: permissionSetup, initialTab: .agents)
                        }
                    } label: {
                        Label(Localizer.string("action.settings"), systemImage: "gearshape")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FJTheme.textSecondary)
                }
            }
            .padding(14)
            .frame(width: 230)
            .frame(maxHeight: .infinity)
            .background(FJTheme.bgBody)

            Rectangle()
                .fill(FJTheme.borderSubtle)
                .frame(width: FJTheme.hairline)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    FJContextChip(
                        icon: model.useFastGUIEngine ? "bolt.fill" : "terminal",
                        label: model.activeAgentDisplayName
                    )
                    FJContextChip(icon: "folder", label: model.workspaceURL?.lastPathComponent ?? Localizer.string("label.no_workspace"))
                    if !model.selectedWindowRefs.isEmpty {
                        FJContextChip(icon: "macwindow", label: Localizer.format("label.scoped_windows_count", model.selectedWindowRefs.count))
                    }
                    if model.agentDesktopEnabled {
                        FJContextChip(icon: "display", label: "Agent Desktop")
                    }
                    Spacer()
                    FJStatusBadge(text: badge.text, tone: badge.tone, showDot: badge.dot)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)

                Rectangle()
                    .fill(FJTheme.borderSubtle)
                    .frame(height: FJTheme.hairline)

                Group {
                    if model.transcript.isEmpty {
                        VStack(spacing: 10) {
                            GlideMascotView(pose: .ready, size: 84)
                                .offset(y: emptyMascotFloat && !reduceMotion ? -3 : 3)
                                .onAppear {
                                    guard !reduceMotion else { return }
                                    withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                                        emptyMascotFloat = true
                                    }
                                }
                            Text(Localizer.string("label.empty_title"))
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(FJTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ChatTranscript(
                            items: model.transcript,
                            agentName: model.activeAgentDisplayName,
                            workspaceName: model.workspaceURL?.lastPathComponent ?? "~",
                            permissionModeName: model.effectiveProfile.permissionMode.displayName,
                            onPermissionDecision: model.respondToPermission,
                            onUndoMemory: { itemID, entryID in
                                model.undoMemoryEntry(itemID: itemID, entryID: entryID)
                            }
                        )
                        .padding(.horizontal, 20)
                    }
                }

                if model.showMemoryFirstRunNotice {
                    memoryFirstRunNoticeCard(compact: false)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                }

                if !model.workers.isEmpty {
                    WorkerListView(workers: model.workers, onCancelWorker: model.cancelWorker)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                }

                if let plan = model.pendingPlan {
                    SubtaskPlanCard(
                        plan: plan,
                        windowLabel: model.windowScope.labelForSelectedWindow,
                        onApprove: model.approvePlan,
                        onReject: model.rejectPlan
                    )
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                }

                if let remote = model.activeRemoteSource {
                    HStack(spacing: 6) {
                        Circle().fill(FJTheme.accentDefault).frame(width: 7, height: 7)
                        Text("Sent via: \(remote)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(FJTheme.textPrimary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(FJTheme.bgBody, in: Capsule())
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                }

                if let ctx = model.contextUsage, ctx.estimatedTokens > 0 {
                    HStack(spacing: 8) {
                        ProgressView(value: ctx.fraction)
                            .frame(width: 64)
                        Text("\(ctx.estimatedTokens / 1000)k / \(ctx.budgetTokens / 1000)k tokens" + (ctx.compressionCount > 0 ? " · compacted ×\(ctx.compressionCount)" : ""))
                            .font(.system(size: 11))
                            .foregroundStyle(FJTheme.textSecondary)
                        Spacer()
                        Picker("", selection: Binding(
                            get: { model.agentQualityMode },
                            set: { model.setAgentQualityMode($0) }
                        )) {
                            Text("Fast").tag(AgentQualityMode.fast)
                            Text("Quality").tag(AgentQualityMode.quality)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 120)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                }

                if let pause = model.pendingBudgetPause {
                    HStack(spacing: 8) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .foregroundStyle(FJTheme.statusWarning)
                        Text(pause.reason)
                            .font(.system(size: 12))
                            .foregroundStyle(FJTheme.textPrimary)
                        Spacer()
                        Button(Localizer.string("action.stop")) { model.stopAfterBudgetPause() }
                            .buttonStyle(FJSecondaryButtonStyle())
                        Button(Localizer.string("action.continue")) { model.continueAfterBudgetPause() }
                            .buttonStyle(FJPrimaryButtonStyle())
                    }
                    .padding(10)
                    .background(FJTheme.statusWarningBg.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                } else if let warning = model.usage.activeWarning {
                    Text(warning)
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.statusWarning)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 4)
                }

                if let approval = model.pendingApproval {
                    macApprovalCard(approval, compact: false)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                }

                composerCard(compact: false)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FJTheme.bgSurface)
        }
        .frame(minWidth: 760, minHeight: 520)
        .sheet(isPresented: $model.showSavedChatsSheet) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Saved Chats")
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button("Export Current") { model.exportCurrentChatAuditBundle() }
                        .buttonStyle(FJSecondaryButtonStyle())
                    Button("Close") { model.showSavedChatsSheet = false }
                        .buttonStyle(FJSecondaryButtonStyle())
                }
                if model.savedChatSummaries.isEmpty {
                    Text("No saved chats yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textSecondary)
                        .padding(.vertical, 20)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(model.savedChatSummaries) { summary in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(summary.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .lineLimit(1)
                                        Text("\(summary.messageCount) messages · \(summary.qualityMode.displayName)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(FJTheme.textSecondary)
                                    }
                                    Spacer()
                                    Button("Resume") { model.resumeSavedChat(id: summary.id) }
                                        .buttonStyle(FJSecondaryButtonStyle())
                                    Button(role: .destructive) {
                                        Task {
                                            await ChatSessionStore.shared.delete(id: summary.id)
                                            let list = await ChatSessionStore.shared.listSummaries()
                                            await MainActor.run { model.savedChatSummaries = list }
                                        }
                                    } label: {
                                        Image(systemName: "trash").font(.system(size: 11))
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(8)
                                .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }
            .padding(20)
            .frame(width: 460, height: 360)
        }
    }

    // MARK: - Minimalist Composer Card (auto-sizing, flat hairline, zero shadow)
    private func composerCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                ChatComposer(
                    draft: $model.draft,
                    compactSingleLine: false,
                    minHeight: 28,
                    maxHeight: 120,
                    onHeightChange: { height in
                        expandedInputHeight = height
                    },
                    onSend: submitAction
                )
                .frame(height: expandedInputHeight)
                if model.draft.isEmpty {
                    Text(
                        model.transcript.isEmpty
                            ? Localizer.string("panel.pill_placeholder")
                            : Localizer.string("panel.placeholder_followup")
                    )
                    .font(.system(size: 13.5))
                    .foregroundStyle(FJTheme.textTertiary)
                    .padding(.leading, 15)
                    .padding(.top, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .padding(.top, 4)

            if VoiceStatusRow(voice: voice).isVisible {
                VoiceStatusRow(voice: voice)
            }

            HStack(spacing: 6) {
                Button {
                    model.chooseWorkspace()
                } label: {
                    FJContextChip(
                        icon: "folder",
                        label: model.workspaceURL?.lastPathComponent ?? Localizer.string("label.no_workspace")
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.pickersDisabled)
                .accessibilityLabel(Localizer.string("label.workspace"))

                Button {
                    model.refreshWindows()
                    model.scopePickerSurface = surface
                } label: {
                    FJContextChip(
                        icon: "macwindow",
                        label: model.selectedWindowRefs.isEmpty
                            ? Localizer.string("action.mac_scope")
                            : "\(model.selectedWindowRefs.count)",
                        muted: !model.agentSupportsMCP
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.pickersDisabled || !model.agentSupportsMCP)
                .help(model.agentSupportsMCP ? Localizer.string("action.mac_scope") : Localizer.string("label.mcp_unsupported"))
                .accessibilityLabel(Localizer.string("action.mac_scope"))

                Button {
                    model.setAgentDesktopEnabled(!model.agentDesktopEnabled)
                } label: {
                    FJContextChip(
                        icon: model.agentDesktopEnabled ? "display.and.arrow.down" : "display",
                        label: model.agentDesktopEnabled ? "Isolated" : "Agent Desktop",
                        muted: !model.agentDesktopEnabled
                    )
                }
                .buttonStyle(.plain)
                .help(model.agentDesktopEnabled ? "Agent Desktop active — main screen protected. Click to stop." : "Run FreeJump on an isolated virtual Agent Desktop so it never touches your working windows.")
                .accessibilityLabel("Toggle Agent Desktop")

                if model.agentDesktopEnabled {
                    Button {
                        model.toggleAgentDesktopPreview()
                    } label: {
                        Image(systemName: model.agentDesktopPreviewVisible ? "eye.fill" : "eye")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(FJTheme.accentDefault)
                            .frame(width: 24, height: 24)
                            .background(FJTheme.accentSoft, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Show or hide Agent Desktop live preview")
                    .accessibilityLabel("Toggle Agent Desktop Preview")
                }

                Spacer(minLength: 4)

                VoiceMicButton(voice: voice)

                if model.busy || model.stopping {
                    if hasDraftText && !model.stopping {
                        sendIconButton(compact: false)
                    }
                    stopIconButton
                } else {
                    sendIconButton(compact: false)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 7)
        }
        .background(
            FJTheme.bgInput,
            in: RoundedRectangle(cornerRadius: FJTheme.radiusComposer, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusComposer, style: .continuous)
                .strokeBorder(
                    hasDraftText ? FJTheme.borderEmphasized : FJTheme.borderDefault,
                    lineWidth: hasDraftText ? FJTheme.strokeFocused : FJTheme.hairline
                )
        )
        .animation(FJMotion.snappy, value: expandedInputHeight)
        .animation(FJMotion.micro, value: hasDraftText)
    }

    private func sendIconButton(compact: Bool) -> some View {
        let side: CGFloat = compact ? 24 : 26
        return Button {
            submitAction()
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: compact ? 11 : 11.5, weight: .bold))
                .foregroundStyle(FJTheme.accentOn)
                .frame(width: side, height: side)
                .background(
                    FJTheme.accentDefault.opacity(model.canSubmit ? 1.0 : 0.28),
                    in: Circle()
                )
                .scaleEffect(model.canSubmit ? 1.0 : 0.92)
        }
        .buttonStyle(.plain)
        .disabled(!model.canSubmit)
        .animation(FJMotion.snappy, value: model.canSubmit)
        .help(Localizer.string("action.send"))
        .accessibilityLabel(Localizer.string("action.send"))
    }

    private var runningStopButton: some View {
        Button {
            model.stop()
        } label: {
            ZStack {
                if !model.stopping {
                    RunningPulseRing()
                }
                Circle()
                    .fill(FJTheme.statusError.opacity(model.stopping ? 0.45 : 1.0))
                    .frame(width: 22, height: 22)
                Image(systemName: "stop.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .disabled(model.stopping)
        .help(Localizer.string(model.stopping ? "action.stopping" : "action.stop"))
        .accessibilityLabel(Localizer.string(model.stopping ? "action.stopping" : "action.stop"))
    }

    private var stopIconButton: some View {
        Button {
            model.stop()
        } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(FJTheme.statusError.opacity(model.stopping ? 0.5 : 1.0), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(model.stopping)
        .help(Localizer.string("action.stop"))
        .accessibilityLabel(Localizer.string("action.stop"))
    }

    // MARK: - First-Run Shared Memory Notice
    private func memoryFirstRunNoticeCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "memorychip")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FJTheme.accentDefault)
                Text(Localizer.string("memory.notice.title"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
            }
            Text(Localizer.string("memory.notice.body"))
                .font(.system(size: 11.5))
                .foregroundStyle(FJTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                if let permissionSetup {
                    Button(Localizer.string("memory.notice.open_settings")) {
                        model.dismissMemoryFirstRunNotice()
                        settingsWindow?.show(model: model, permissionSetup: permissionSetup, initialTab: .memory)
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                Button(Localizer.string("memory.notice.got_it")) {
                    model.dismissMemoryFirstRunNotice()
                }
                .buttonStyle(FJPrimaryButtonStyle())
            }
        }
        .padding(compact ? 11 : 13)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(FJTheme.bgPopover.opacity(0.92))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous)
                .strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline)
        )
    }

    // MARK: - Mac Action Confirmation Card
    private func macApprovalCard(_ req: MacApprovalRequest, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                GlideMascotView(pose: .waiting, size: 28)
                Text(Localizer.string("mac_confirm.title"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                if let wName = req.workerName, !wName.isEmpty {
                    FJStatusBadge(text: wName, tone: .live)
                }
                if let cat = req.irreversibleCategory {
                    FJStatusBadge(text: cat.rawValue.replacingOccurrences(of: "_", with: " ").capitalized, tone: .error)
                }
                if req.queuedCount > 0 {
                    FJStatusBadge(text: Localizer.format("parallel.approval.queued_more", req.queuedCount), tone: .neutral)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let remaining = max(0, Int(ceil(req.expiry.timeIntervalSince(ctx.date))))
                    FJStatusBadge(
                        text: Localizer.format("mac_confirm.countdown", remaining),
                        tone: remaining <= 8 ? .error : .warning,
                        showDot: true
                    )
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                kvRow(Localizer.string("mac_confirm.window"), "\(req.appName) · \(req.windowTitle)")
                if let role = req.elementRole {
                    kvRow(Localizer.string("mac_confirm.element"), "\(req.elementLabel.map { "\($0) · " } ?? "")\(role)")
                }
                kvRow(Localizer.string("mac_confirm.action"), req.operationLabel)
                if req.isReadOnly, let wID = req.workerID {
                    Button(Localizer.string("parallel.approval.approve_batch")) {
                        model.approveReadOnlyBatch(forWorker: wID)
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            if let exact = req.exactText {
                ScrollView {
                    Text(exact)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(FJTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
                .frame(maxHeight: compact ? 64 : 110)
                .background(FJTheme.bgInput, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                        .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                )
            }

            HStack {
                Text(Localizer.format("mac_confirm.footer", model.activeAgentDisplayName))
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textTertiary)
                Spacer()
                Button(Localizer.string("action.deny")) {
                    model.decideMacApproval(approve: false)
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                // Intentionally NO Return / .defaultAction shortcut: Return MUST never approve a Mac action.
                if req.countdownSeconds > 0 {
                    TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                        let shownAt = req.expiry.addingTimeInterval(-30)
                        let unlockAt = shownAt.addingTimeInterval(req.countdownSeconds)
                        let waitLeft = max(0, Int(ceil(unlockAt.timeIntervalSince(ctx.date))))
                        Button(waitLeft > 0 ? "\(Localizer.string("action.approve_once")) (\(waitLeft)s)" : Localizer.string("action.approve_once")) {
                            model.decideMacApproval(approve: true)
                        }
                        .buttonStyle(FJPrimaryButtonStyle())
                        .disabled(waitLeft > 0)
                    }
                } else {
                    Button(Localizer.string("action.approve_once")) {
                        model.decideMacApproval(approve: true)
                    }
                    .buttonStyle(FJPrimaryButtonStyle())
                }
            }
        }
        .padding(14)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(FJTheme.bgPopover.opacity(0.92))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous)
                .strokeBorder(FJTheme.statusWarning.opacity(0.5), lineWidth: 0.75)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Localizer.string("accessibility.approval_card"))
    }

    private func kvRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(.system(size: 11.5))
                .foregroundStyle(FJTheme.textTertiary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FJTheme.textPrimary)
                .lineLimit(2)
        }
    }

    private func iconToolbarButton(_ systemName: String, help key: String, tinted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tinted ? FJTheme.textPrimary : FJTheme.textSecondary)
                .background(tinted ? FJTheme.bgHover : Color.clear, in: Circle())
                .fjHoverCircle(size: 28)
        }
        .buttonStyle(.plain)
        .help(Localizer.string(key))
        .accessibilityLabel(Localizer.string(key))
    }
}

// MARK: - Mac Scope Picker Sheet
private struct MacScopePickerSheet: View {
    let windows: [ScopedWindowInfo]
    let selectedRefs: Set<String>
    let trusted: Bool
    let onRefresh: () -> Void
    let onToggle: (String) -> Void
    let onRequestAX: () -> Void
    let onClose: () -> Void

    @State private var query = ""

    private var filteredGroups: [(app: String, items: [ScopedWindowInfo])] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = windows.filter { w in
            trimmed.isEmpty || w.appName.lowercased().contains(trimmed) || w.title.lowercased().contains(trimmed)
        }
        let grouped = Dictionary(grouping: matches, by: \.appName)
        return grouped.keys.sorted().map { key in (app: key, items: grouped[key] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("scope.title"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("scope.subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .accessibilityLabel(Localizer.string("action.refresh_windows"))
            }

            if !trusted {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Localizer.string("label.ax_not_granted"))
                        .font(.system(size: 12))
                        .foregroundStyle(FJTheme.statusWarning)
                    Button(Localizer.string("action.request"), action: onRequestAX)
                        .buttonStyle(FJPrimaryButtonStyle())
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FJTheme.statusWarningBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            } else {
                TextField(Localizer.string("scope.filter_placeholder"), text: $query)
                    .textFieldStyle(FJTextFieldStyle())

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(filteredGroups, id: \.app) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.app.uppercased())
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(FJTheme.textTertiary)
                                    .padding(.horizontal, 4)
                                ForEach(group.items) { win in
                                    let isSelected = selectedRefs.contains(win.windowRef)
                                    Button {
                                        onToggle(win.windowRef)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                                .foregroundStyle(isSelected ? FJTheme.accentDefault : FJTheme.textTertiary)
                                            Text(win.title.isEmpty ? win.appName : win.title)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(FJTheme.textPrimary)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(8)
                                        .fjInteractiveCard(selected: isSelected, cornerRadius: FJTheme.radiusElement)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("1PASSWORD · KEYCHAIN ACCESS")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(FJTheme.textTertiary)
                                .padding(.horizontal, 4)
                            HStack(spacing: 8) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(FJTheme.textTertiary)
                                Text(Localizer.string("scope.blocked_note"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(FJTheme.textTertiary)
                                Spacer()
                            }
                            .padding(8)
                            .background(FJTheme.bgBody, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                        }
                    }
                }
                .frame(height: 260)
            }

            HStack {
                Text(Localizer.string("scope.footer"))
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textTertiary)
                Spacer()
                Button(Localizer.string("action.done"), action: onClose)
                    .buttonStyle(FJPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 400)
        .background(FJTheme.bgPopover)
    }
}

// MARK: - Completed Result Whisper (quiet hierarchy + 30s dim + 2-minute auto-dismiss)
private struct CompletedWhisperCard: View {
    let markdown: String
    var needsInput: Bool = false
    var turnCount: Int = 0
    var undoAction: (() -> Void)? = nil
    let onExpand: (() -> Void)?
    var onReset: (() -> Void)? = nil
    let onDismiss: () -> Void

    @State private var isHovered = false
    @State private var isDimmed = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            GlideMascotView(pose: needsInput ? .waiting : .done, size: 24)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if needsInput {
                        FJStatusBadge(text: Localizer.string("status.needs_reply"), tone: .warning)
                    }
                    if turnCount > 0 {
                        Text("Follow-up · \(turnCount) lượt")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                }
                ScrollView {
                    MarkdownText(
                        markdown: markdown,
                        fontSize: 12,
                        inline: false,
                        textColor: isHovered ? FJTheme.textPrimary : FJTheme.textSecondary
                    )
                    .textSelection(.enabled)
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
                if let undoAction {
                    Button(Localizer.string("action.undo"), action: undoAction)
                        .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            VStack(spacing: 4) {
                Button {
                    onExpand?()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(FJTheme.textTertiary)
                        .fjHoverCircle(size: 22)
                }
                .buttonStyle(.plain)
                .help(Localizer.string("action.expand"))
                .accessibilityLabel(Localizer.string("action.expand"))

                if let onReset {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(FJTheme.textTertiary)
                            .fjHoverCircle(size: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Reset context (/clear)")
                    .accessibilityLabel("Reset context")
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(FJTheme.textTertiary)
                        .fjHoverCircle(size: 22)
                }
                .buttonStyle(.plain)
                .help(Localizer.string("action.dismiss"))
                .accessibilityLabel(Localizer.string("action.dismiss"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: 360)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous)
                    .fill(FJTheme.bgPopover.opacity(isHovered ? 0.92 : 0.78))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous)
                .strokeBorder(
                    needsInput
                        ? FJTheme.statusWarning.opacity(0.55)
                        : (isHovered ? FJTheme.borderDefault : FJTheme.borderSubtle),
                    lineWidth: FJTheme.hairline
                )
        )
        .opacity(isHovered || needsInput ? 1.0 : (isDimmed ? 0.58 : 0.90))
        .animation(FJMotion.micro, value: isHovered)
        .animation(.easeInOut(duration: 0.25), value: isDimmed)
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                isDimmed = false
            }
        }
        .task(id: "\(markdown.hashValue)-\(isHovered)-\(needsInput)") {
            guard !isHovered && !needsInput else { return }
            do {
                try await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                isDimmed = true
                try await Task.sleep(for: .seconds(90))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    onDismiss()
                }
            } catch {
                // Cancelled on hover, new message, typing, or manual dismiss.
            }
        }
    }
}

// MARK: - Floating Pill Pulse Ring
private struct RunningPulseRing: View {
    @State private var breathing = false

    var body: some View {
        Circle()
            .stroke(FJTheme.statusError.opacity(breathing ? 0.25 : 0.78), lineWidth: 0.75)
            .frame(width: 26, height: 26)
            .scaleEffect(breathing ? 1.08 : 1.0)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    breathing = true
                }
            }
    }
}

private struct SlashSuggestionRow: View {
    let trigger: String
    let hint: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(trigger)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isHovered ? FJTheme.accentDefault : FJTheme.textPrimary)
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isHovered ? FJTheme.bgHover : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(FJMotion.micro, value: isHovered)
    }
}

private struct SessionPromptRow: View {
    let prompt: String
    @State private var isHovered = false

    var body: some View {
        Text(prompt)
            .font(.system(size: 12))
            .foregroundStyle(isHovered ? FJTheme.textPrimary : FJTheme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isHovered ? FJTheme.bgHover.opacity(1.5) : FJTheme.bgHover,
                in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
            )
            .onHover { isHovered = $0 }
            .animation(FJMotion.micro, value: isHovered)
    }
}
