import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import FreeJumpCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case agents, memory, voice, permissions, general

    var id: Self { self }

    var labelKey: String {
        switch self {
        case .agents: return "settings.tab.agents"
        case .memory: return "settings.tab.memory"
        case .voice: return "settings.tab.voice"
        case .permissions: return "settings.tab.permissions"
        case .general: return "settings.tab.general"
        }
    }

    var icon: String {
        switch self {
        case .agents: return "terminal"
        case .memory: return "memorychip"
        case .voice: return "mic"
        case .permissions: return "lock.shield"
        case .general: return "slider.horizontal.3"
        }
    }
}

/// Clean 5-tab Settings window (`680 × 500`):
/// Agents, Memory, Voice, Permissions, and General.
struct SettingsView: View {
    @State private var tab: SettingsTab
    @Namespace private var tabNamespace
    @ObservedObject var model: ChatWindowModel
    let permissionSetup: PermissionSetupWindowController
    let onClose: () -> Void

    @AppStorage("io.github.niko0xdev.freejump.appearance") private var appearanceRaw: String = FJAppearance.system.rawValue
    @AppStorage("io.github.niko0xdev.freejump.approval-expiry") private var approvalExpiry: Int = 30
    @AppStorage(AgentPresencePreferences.modeKey) private var presenceModeRaw: String = AgentPresenceMode.cursorAndHighlight.rawValue
    @AppStorage(AgentPresencePreferences.voiceOverKey) private var presenceVoiceOverEnabled: Bool = true
    @AppStorage(ParallelPreferences.enabledKey) private var parallelEnabled: Bool = false
    @AppStorage(UserDefaultsActionSpeedPreferences.storageKey) private var actionSpeedRaw: String = ActionSpeed.balanced.rawValue
    @AppStorage(UserDefaultsScreenPrivacyPreferences.storageKey) private var screenPrivacyRaw: String = ScreenPrivacyMode.sensitivePatterns.rawValue
    @State private var budgetMaxRequests: Int = UserDefaultsUsageBudgetPreferences.shared.config.maxModelRequests
    @State private var budgetMaxSteps: Int = UserDefaultsUsageBudgetPreferences.shared.config.maxSteps
    @State private var budgetWarningPercent: Int = UserDefaultsUsageBudgetPreferences.shared.config.warningThresholdPercent
    @State private var allowedShortcutsText: String = UserDefaultsShortcutAllowListPreferences.shared.allowedShortcuts.joined(separator: ", ")
    @State private var schedulesGlobalPaused: Bool = false
    @State private var scheduleList: [RecurringTaskSchedule] = []
    @State private var newScheduleName: String = ""
    @State private var newSchedulePrompt: String = ""
    @State private var newScheduleHour: Int = 8
    @State private var newScheduleMinute: Int = 30
    @AppStorage(ParallelPreferences.maxWorkersKey) private var parallelMaxWorkers: Int = 3
    @AppStorage(ParallelPreferences.autoRunReadOnlyKey) private var parallelAutoRunReadOnly: Bool = false
    @AppStorage(ParallelPreferences.minFreeMemoryMBKey) private var parallelMinFreeMemoryMB: Int = 1024

    @State private var openAtLogin: Bool = false
    @State private var loginItemError: String?
    @State private var showFastGUIKeySheet: Bool = false
    @State private var showAuditLogSheet: Bool = false
    @State private var recordingSummonShortcut: Bool = false
    @State private var summonShortcutError: String? = nil
    @State private var summonKeyMonitor: Any? = nil
    @State private var summonShortcutDisplay: String = SummonShortcutPreferences.shared.shortcut.displayString
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetTitle: String = ""
    @State private var newSnippetTemplate: String = ""
    @State private var snippetList: [PromptSnippet] = PromptSnippetStore.shared.snippets
    @State private var newBlockedApp: String = ""
    @State private var blockedApps: [String] = Array(AppTrustPolicyStore.shared.customBlockedApps).sorted()
    @State private var externalMCPEnabled: Bool = ExternalMCPPreferences.shared.isEnabled
    @State private var externalMCPCopyMessage: String? = nil
    @State private var auditLogEnabled: Bool = AuditLogPreferences.shared.isEnabled
    @State private var autoCheckUpdates: Bool = UserDefaults.standard.bool(forKey: GitHubReleaseUpdateChecker.autoCheckKey)
    @State private var linkedDisplaysEnabled: Bool = LinkedDisplayPreferences.shared.config.enabled
    @State private var actionDisplayID: UInt32 = LinkedDisplayPreferences.shared.config.actionDisplayID ?? CGMainDisplayID()
    @State private var referenceDisplayID: UInt32 = LinkedDisplayPreferences.shared.config.referenceDisplayID ?? CGMainDisplayID()

    init(
        initialTab: SettingsTab = .agents,
        model: ChatWindowModel,
        permissionSetup: PermissionSetupWindowController,
        onClose: @escaping () -> Void
    ) {
        self._tab = State(initialValue: initialTab)
        self.model = model
        self.permissionSetup = permissionSetup
        self.onClose = onClose
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left sidebar
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    FreeJumpBrandMark(size: 18)
                    Text("FreeJump")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)

                ForEach(SettingsTab.allCases) { item in
                    SettingsSidebarTabButton(
                        item: item,
                        isSelected: tab == item,
                        namespace: tabNamespace
                    ) {
                        withAnimation(FJMotion.snappy) {
                            tab = item
                        }
                    }
                }

                Spacer()
                Text("FreeJump 0.7.17 · Apache-2.0")
                    .font(.system(size: 10.5))
                    .foregroundStyle(FJTheme.textTertiary)
                    .padding(.horizontal, 10)
            }
            .padding(14)
            .frame(width: 170)
            .frame(maxHeight: .infinity)
            .background(FJTheme.bgBody)

            Rectangle()
                .fill(FJTheme.borderSubtle)
                .frame(width: FJTheme.hairline)

            // Right detail pane
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch tab {
                        case .agents: agentsPane
                        case .memory: MemorySettingsPane(store: model.memoryStore, preferences: model.memoryPreferences)
                        case .voice: VoiceSettingsPane(model: model, voice: VoiceController.shared)
                        case .permissions: permissionsPane
                        case .general: generalPane
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(tab)
                    .transition(.opacity)
                    .animation(FJMotion.micro, value: tab)
                }

                Rectangle()
                    .fill(FJTheme.borderSubtle)
                    .frame(height: FJTheme.hairline)
                HStack {
                    Spacer()
                    Button(Localizer.string("action.done"), action: onClose)
                        .buttonStyle(FJPrimaryButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(FJTheme.bgSurface)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FJTheme.bgSurface)
        }
        .preferredColorScheme(FJAppearance(rawValue: appearanceRaw)?.colorScheme)
        .frame(minWidth: 640, minHeight: 460)
        .onAppear {
            model.refreshPermissions()
            if model.agents.isEmpty {
                Task { await model.refreshAgents() }
            }
            openAtLogin = (SMAppService.mainApp.status == .enabled)
            Task {
                let snap = await RecurringTaskScheduler.shared.snapshot()
                schedulesGlobalPaused = snap.globalPaused
                scheduleList = snap.schedules
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            model.refreshPermissions()
        }
        .task(id: tab) {
            guard tab == .permissions else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                model.refreshPermissions()
            }
        }
        .sheet(isPresented: $showFastGUIKeySheet) {
            FastGUIProviderSheet(model: model) {
                showFastGUIKeySheet = false
            }
        }
    }

    // MARK: - Agents
    private var agentsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.agents"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)
            Text(Localizer.string("settings.agents.subtitle"))
                .font(.system(size: 13))
                .foregroundStyle(FJTheme.textSecondary)

            VStack(spacing: 8) {
                // Fast GUI (Direct) engine card — FreeFall-style zero-CLI-overhead mode.
                let fastAvailable = model.fastGUIProvider != nil
                let isFastDefault = model.useFastGUIEngine && fastAvailable
                Button {
                    model.selectFastGUIEngine()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isFastDefault ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(isFastDefault ? FJTheme.accentDefault : FJTheme.textTertiary)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(Localizer.string("settings.fast_gui.title"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(FJTheme.textPrimary)
                                FJStatusBadge(text: Localizer.string("settings.fast_gui.badge"), tone: .live)
                                if isFastDefault {
                                    FJStatusBadge(text: Localizer.string("label.default"), tone: .success)
                                }
                            }
                            Text(model.fastGUIProvider?.redactedLabel ?? Localizer.string("settings.fast_gui.unavailable"))
                                .font(.system(size: 11.5, design: fastAvailable ? .monospaced : .default))
                                .foregroundStyle(fastAvailable ? FJTheme.textSecondary : FJTheme.textTertiary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Button(Localizer.string("settings.fast_gui.api_key_btn")) {
                            showFastGUIKeySheet = true
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                        if fastAvailable && !isFastDefault {
                            Text(Localizer.string("action.set_default"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(FJTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                                        .strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline)
                                )
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fjInteractiveCard(selected: isFastDefault, cornerRadius: FJTheme.radiusContainer)
                }
                .buttonStyle(.plain)
                .disabled(!fastAvailable)
                .opacity(fastAvailable ? 1.0 : 0.6)

                if fastAvailable {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text(Localizer.string("settings.fast_gui.perception_title"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(FJTheme.textPrimary)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { model.fastGUIPerceptionMode },
                                set: { model.setFastGUIPerceptionMode($0) }
                            )) {
                                Text(Localizer.string("settings.fast_gui.mode_ax_only"))
                                    .tag(FastGUIPerceptionMode.axOnly)
                                Text(Localizer.string("settings.fast_gui.mode_ax_vision"))
                                    .tag(FastGUIPerceptionMode.axFirstVisionOnDemand)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 230)
                        }
                        Text(Localizer.string(
                            model.fastGUIPerceptionMode == .axOnly
                                ? "settings.fast_gui.mode_ax_only_desc"
                                : "settings.fast_gui.mode_ax_vision_desc"
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FJTheme.bgBody.opacity(0.5), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                            .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                    )
                }

                ForEach(AgentKind.allCases) { kind in
                    let desc = model.agents.first { $0.kind == kind }
                    let isDefault = !model.useFastGUIEngine && kind == model.selectedAgentKind
                    let available = desc?.status == .available
                    let subtitle: String = {
                        guard let desc else {
                            return Localizer.string("settings.agents.checking")
                        }
                        switch desc.status {
                        case .available:
                            return desc.version ?? "installed"
                        case .missing:
                            return Localizer.string("settings.agents.not_found")
                        case .probeFailed, .unsupportedVersion:
                            return desc.remediationHint ?? desc.status.rawValue
                        }
                    }()

                    Button {
                        model.selectAgent(kind)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isDefault ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(isDefault ? FJTheme.accentDefault : FJTheme.textTertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(kind.displayName)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    if isDefault {
                                        FJStatusBadge(text: Localizer.string("label.default"), tone: .success)
                                    }
                                    if !kind.defaultCapabilities.mcp {
                                        FJStatusBadge(text: "No MCP", tone: .warning)
                                    }
                                }
                                Text(subtitle)
                                    .font(.system(size: 11.5, design: desc?.status == .available ? .monospaced : .default))
                                    .foregroundStyle(available ? FJTheme.textSecondary : FJTheme.textTertiary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if available && !isDefault {
                                Text(Localizer.string("action.set_default"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(FJTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                                            .strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline)
                                    )
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fjInteractiveCard(selected: isDefault, cornerRadius: FJTheme.radiusContainer)
                    }
                    .buttonStyle(.plain)
                    .disabled(!available)
                    .opacity(available || isDefault || desc == nil ? 1.0 : 0.6)
                }
            }

            HStack {
                Text(Localizer.string("settings.agents.footer"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textTertiary)
                Spacer()
                Button(Localizer.string("action.recheck")) {
                    Task { await model.refreshAgents() }
                }
                .buttonStyle(FJSecondaryButtonStyle())
            }

            Divider()

            Text(Localizer.string("settings.permissions.subtitle"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            VStack(spacing: 8) {
                ForEach(PermissionMode.allCases) { mode in
                    let selected = model.defaultPermissionMode == mode
                    Button {
                        model.setDefaultPermissionMode(mode)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? FJTheme.accentDefault : FJTheme.textTertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(permissionTitle(mode))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(FJTheme.textPrimary)
                                Text(permissionDesc(mode))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(FJTheme.textSecondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .fjInteractiveCard(selected: selected, cornerRadius: FJTheme.radiusContainer)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack {
                Text(Localizer.string("settings.permissions.workspaces"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Spacer()
                Button(Localizer.string("action.choose_workspace")) {
                    model.chooseWorkspace()
                }
                .buttonStyle(FJSecondaryButtonStyle())
            }
            if let ws = model.workspaceURL {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(FJTheme.textSecondary)
                    Text(ws.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(FJTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(8)
                .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            }

            Text(Localizer.string("settings.permissions.mac_always_ask"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FJTheme.textTertiary)
        }
    }

    // MARK: - Permissions (macOS Privacy & Security + Mac safety)
    private var permissionsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("settings.tab.permissions"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("settings.mac.permissions_subtitle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
                Button {
                    model.refreshPermissions()
                } label: {
                    Label(Localizer.string("action.recheck"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(FJSecondaryButtonStyle())

                if model.permissionStatuses.contains(where: { !$0.isGranted && ($0.kind.requiresRelaunchAfterGrant || model.requestedPermissions.contains($0.kind)) }) {
                    Button {
                        FreeJumpBundleLocator.relaunch()
                    } label: {
                        Label(Localizer.string("perm_drag.relaunch"), systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            if model.permissionStatuses.contains(where: { !$0.isGranted && ($0.kind.isRequiredForCore || ($0.kind.isRecommended && model.isScreenRecordingNeeded)) }) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Localizer.string("perm_drag.inline_hint"))
                        .font(.system(size: 12))
                        .foregroundStyle(FJTheme.textSecondary)
                    Text(Localizer.string("perm_state.stale_hint"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                    HStack(spacing: 10) {
                        DraggableAppTile(compact: true)
                        Button {
                            FreeJumpBundleLocator.revealInFinder()
                        } label: {
                            Label(Localizer.string("perm_drag.reveal_finder"), systemImage: "folder")
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                    }
                }
                .padding(12)
                .background(FJTheme.statusWarningBg.opacity(0.65), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
            }

            VStack(spacing: 8) {
                ForEach(model.permissionStatuses) { item in
                    macPermissionRow(item)
                }
            }

            Divider()

            Text(Localizer.string("settings.mac.approvals_heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("settings.mac.expiry_title"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("settings.mac.expiry_desc"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
                Picker("", selection: $approvalExpiry) {
                    Text("15 s").tag(15)
                    Text("30 s").tag(30)
                    Text("60 s").tag(60)
                }
                .labelsHidden()
                .frame(width: 90)
            }

            Divider()

            Text(Localizer.string("settings.mac.never_offered"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)
            ForEach(WindowScopeManager.defaultBlockedAppNames, id: \.self) { app in
                HStack {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textTertiary)
                    Text(app)
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    Text(Localizer.string("settings.mac.built_in_block"))
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textTertiary)
                }
                .padding(.vertical, 3)
            }
        }
    }

    private func macPermissionRow(_ item: MacPermissionStatus) -> some View {
        let wasRequested = model.requestedPermissions.contains(item.kind)
        let actionState = item.actionState(wasRequestedInSession: wasRequested)
        let badgeTone: StatusBadgeTone = {
            if actionState == .needsRelaunchToApply { return .warning }
            switch item.state {
            case .granted: return .success
            case .denied: return .error
            case .notDetermined: return item.kind.isRequiredForCore ? .warning : .neutral
            }
        }()
        let badgeText: String = {
            if actionState == .needsRelaunchToApply {
                return Localizer.string("perm_state.relaunch_required")
            }
            switch item.state {
            case .granted: return Localizer.string("perm_state.granted")
            case .denied: return Localizer.string("perm_state.denied")
            case .notDetermined: return Localizer.string("perm_state.not_granted")
            }
        }()
        let tagText: String = {
            if item.kind.isRequiredForCore { return Localizer.string("perm_tier.required") }
            if item.kind.isRecommended && model.isScreenRecordingNeeded { return Localizer.string("perm_tier.recommended") }
            return Localizer.string("perm_tier.optional")
        }()

        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: item.kind.systemImage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(item.isGranted ? FJTheme.statusSuccess : FJTheme.textSecondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(Localizer.string("mac_perm.\(item.kind.rawValue).title"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(tagText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(FJTheme.textTertiary)
                    FJStatusBadge(text: badgeText, tone: badgeTone, showDot: true)
                }
                Text(Localizer.string("mac_perm.\(item.kind.rawValue).desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
                if item.kind.requiresRelaunchAfterGrant && !item.isGranted {
                    Text(Localizer.string("settings.mac.relaunch_note"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(FJTheme.textTertiary)
                } else if !item.isGranted && wasRequested {
                    Text(Localizer.string("perm_state.stale_hint"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(FJTheme.textTertiary)
                }
            }
            Spacer(minLength: 8)
            if actionState == .needsRelaunchToApply {
                Button(Localizer.string("perm_drag.relaunch")) {
                    FreeJumpBundleLocator.relaunch()
                }
                .buttonStyle(FJPrimaryButtonStyle())
            } else if !item.isGranted {
                Button(Localizer.string("action.request")) {
                    if !item.kind.usesSystemPrompt {
                        permissionSetup.show(kind: item.kind, model: model)
                    }
                    Task { await model.requestPermission(item.kind) }
                }
                .buttonStyle(FJPrimaryButtonStyle())
            }
            Button(Localizer.string("action.open_settings")) {
                MacPermissionService.openSystemSettings(for: item.kind)
            }
            .buttonStyle(FJSecondaryButtonStyle())
        }
        .padding(12)
        .background(FJTheme.bgBody.opacity(0.55), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                .strokeBorder(
                    item.kind.isRequiredForCore && !item.isGranted ? FJTheme.statusWarning.opacity(0.55) : FJTheme.borderSubtle,
                    lineWidth: item.kind.isRequiredForCore && !item.isGranted ? 0.75 : FJTheme.hairline
                )
        )
    }

    // MARK: - General
    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.general"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            Toggle(Localizer.string("settings.general.open_at_login"), isOn: Binding(
                get: { openAtLogin },
                set: { newValue in
                    do {
                        if newValue {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                        openAtLogin = (SMAppService.mainApp.status == .enabled)
                        loginItemError = nil
                    } catch {
                        loginItemError = error.localizedDescription
                        openAtLogin = (SMAppService.mainApp.status == .enabled)
                    }
                }
            ))
            .font(.system(size: 13))
            if let loginItemError {
                Text(loginItemError)
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.statusError)
            }

            HStack {
                Text(Localizer.string("settings.general.shortcut"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FJTheme.textPrimary)
                Spacer()
                Button {
                    if recordingSummonShortcut {
                        stopRecordingSummonShortcut()
                    } else {
                        startRecordingSummonShortcut()
                    }
                } label: {
                    Text(recordingSummonShortcut ? Localizer.string("voice.settings.press_keys") : summonShortcutDisplay)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(FJTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(recordingSummonShortcut ? FJTheme.accentSoft : FJTheme.bgInput, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(recordingSummonShortcut ? FJTheme.accentDefault.opacity(0.6) : FJTheme.borderDefault, lineWidth: FJTheme.hairline)
                        )
                }
                .buttonStyle(.plain)
                if summonShortcutDisplay != TalkShortcut.openPanel.displayString {
                    Button(Localizer.string("action.reset")) {
                        SummonShortcutPreferences.shared.resetToDefault()
                        summonShortcutDisplay = SummonShortcutPreferences.shared.shortcut.displayString
                        summonShortcutError = nil
                        NotificationCenter.default.post(name: .freeJumpSummonShortcutChanged, object: nil)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
            }
            if let summonShortcutError {
                Text(summonShortcutError)
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.statusError)
            }

            HStack {
                Text(Localizer.string("settings.general.appearance"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FJTheme.textPrimary)
                Spacer()
                Picker("", selection: $appearanceRaw) {
                    ForEach(FJAppearance.allCases) { item in
                        Text(Localizer.string(item.labelKey)).tag(item.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }

            HStack {
                Text(Localizer.string("settings.general.language"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FJTheme.textPrimary)
                Spacer()
                Text(Locale.current.language.languageCode?.identifier == "vi" ? "Tiếng Việt" : "English")
                    .font(.system(size: 12.5))
                    .foregroundStyle(FJTheme.textSecondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(Localizer.string("settings.presence.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Localizer.string("settings.presence.mode_title"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Text(Localizer.string("settings.presence.mode_desc"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { AgentPresenceMode(rawValue: presenceModeRaw) ?? .cursorAndHighlight },
                        set: { newMode in
                            presenceModeRaw = newMode.rawValue
                            AgentPresencePreferences.shared.mode = newMode
                            TargetOverlayController.shared.reloadSettings()
                        }
                    )) {
                        Text(Localizer.string("settings.presence.mode_off")).tag(AgentPresenceMode.off)
                        Text(Localizer.string("settings.presence.mode_highlight")).tag(AgentPresenceMode.highlightOnly)
                        Text(Localizer.string("settings.presence.mode_cursor_highlight")).tag(AgentPresenceMode.cursorAndHighlight)
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                Toggle(isOn: Binding(
                    get: { presenceVoiceOverEnabled },
                    set: { newValue in
                        presenceVoiceOverEnabled = newValue
                        AgentPresencePreferences.shared.voiceOverAnnouncementsEnabled = newValue
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Localizer.string("settings.presence.voiceover_title"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Text(Localizer.string("settings.presence.voiceover_desc"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                }

                Text(Localizer.string("settings.presence.accessibility_note"))
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textTertiary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(Localizer.string("settings.parallel.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)

                Toggle(isOn: $parallelEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Localizer.string("settings.parallel.enabled_title"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Text(Localizer.string("settings.parallel.enabled_desc"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                }

                if parallelEnabled {
                    HStack {
                        Text(Localizer.string("settings.parallel.max_workers"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Spacer()
                        Picker("", selection: $parallelMaxWorkers) {
                            ForEach(1...4, id: \.self) { n in
                                Text("\(n)").tag(n)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 80)
                    }

                    Toggle(Localizer.string("settings.parallel.auto_run_read_only"), isOn: $parallelAutoRunReadOnly)
                        .font(.system(size: 12.5))

                    HStack {
                        Text(Localizer.string("settings.parallel.min_memory"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Spacer()
                        Picker("", selection: $parallelMinFreeMemoryMB) {
                            Text("512 MB").tag(512)
                            Text("1024 MB").tag(1024)
                            Text("2048 MB").tag(2048)
                            Text("4096 MB").tag(4096)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }
                }

                Text(Localizer.string("settings.parallel.serial_note"))
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textTertiary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(Localizer.string("settings.speed.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Localizer.string("settings.speed.title"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Text(Localizer.string("settings.speed.desc"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { ActionSpeed(rawValue: actionSpeedRaw) ?? .balanced },
                        set: { newSpeed in
                            actionSpeedRaw = newSpeed.rawValue
                            UserDefaultsActionSpeedPreferences.shared.speed = newSpeed
                        }
                    )) {
                        Text(Localizer.string("settings.speed.deliberate")).tag(ActionSpeed.deliberate)
                        Text(Localizer.string("settings.speed.balanced")).tag(ActionSpeed.balanced)
                        Text(Localizer.string("settings.speed.fast")).tag(ActionSpeed.fast)
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Localizer.string("settings.screen_privacy.title"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FJTheme.textPrimary)
                        Text(Localizer.string("settings.screen_privacy.desc"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { ScreenPrivacyMode(rawValue: screenPrivacyRaw) ?? .sensitivePatterns },
                        set: { newMode in
                            screenPrivacyRaw = newMode.rawValue
                            UserDefaultsScreenPrivacyPreferences.shared.mode = newMode
                        }
                    )) {
                        Text(Localizer.string("settings.screen_privacy.off")).tag(ScreenPrivacyMode.off)
                        Text(Localizer.string("settings.screen_privacy.sensitive")).tag(ScreenPrivacyMode.sensitivePatterns)
                        Text(Localizer.string("settings.screen_privacy.strict")).tag(ScreenPrivacyMode.strict)
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(Localizer.string("settings.budget.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                HStack {
                    Text(Localizer.string("settings.budget.max_requests"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Stepper(value: $budgetMaxRequests, in: 0...200, step: 5) {
                        Text(budgetMaxRequests == 0 ? Localizer.string("settings.budget.unlimited") : "\(budgetMaxRequests)")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    .onChange(of: budgetMaxRequests) { _, val in
                        var cfg = UserDefaultsUsageBudgetPreferences.shared.config
                        cfg.maxModelRequests = val
                        UserDefaultsUsageBudgetPreferences.shared.config = cfg
                    }
                }
                HStack {
                    Text(Localizer.string("settings.budget.max_steps"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Stepper(value: $budgetMaxSteps, in: 0...100, step: 2) {
                        Text(budgetMaxSteps == 0 ? Localizer.string("settings.budget.unlimited") : "\(budgetMaxSteps)")
                            .font(.system(size: 12, design: .monospaced))
                    }
                    .onChange(of: budgetMaxSteps) { _, val in
                        var cfg = UserDefaultsUsageBudgetPreferences.shared.config
                        cfg.maxSteps = val
                        UserDefaultsUsageBudgetPreferences.shared.config = cfg
                    }
                }
                HStack {
                    Text(Localizer.string("settings.budget.warning_percent"))
                        .font(.system(size: 12.5))
                    Spacer()
                    Picker("", selection: $budgetWarningPercent) {
                        Text("50%").tag(50)
                        Text("75%").tag(75)
                        Text("90%").tag(90)
                    }
                    .labelsHidden()
                    .frame(width: 90)
                    .onChange(of: budgetWarningPercent) { _, val in
                        var cfg = UserDefaultsUsageBudgetPreferences.shared.config
                        cfg.warningThresholdPercent = val
                        UserDefaultsUsageBudgetPreferences.shared.config = cfg
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(Localizer.string("settings.shortcuts.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text(Localizer.string("settings.shortcuts.desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
                HStack {
                    TextField(Localizer.string("settings.shortcuts.placeholder"), text: $allowedShortcutsText)
                        .textFieldStyle(FJTextFieldStyle())
                    Button(Localizer.string("action.save")) {
                        let list = allowedShortcutsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        UserDefaultsShortcutAllowListPreferences.shared.allowedShortcuts = list
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(Localizer.string("settings.schedules.heading"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    Toggle(Localizer.string("settings.schedules.pause_all"), isOn: Binding(
                        get: { schedulesGlobalPaused },
                        set: { paused in
                            schedulesGlobalPaused = paused
                            Task { await RecurringTaskScheduler.shared.setGlobalPaused(paused) }
                        }
                    ))
                    .font(.system(size: 12))
                }
                Text(Localizer.string("settings.schedules.desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
                ForEach(scheduleList) { sched in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sched.name)
                                .font(.system(size: 12.5, weight: .medium))
                            Text(String(format: "%02d:%02d · %@", sched.hour, sched.minute, sched.prompt))
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                await RecurringTaskScheduler.shared.deleteSchedule(id: sched.id)
                                scheduleList = await RecurringTaskScheduler.shared.snapshot().schedules
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack(spacing: 6) {
                    TextField(Localizer.string("settings.schedules.name_placeholder"), text: $newScheduleName)
                        .textFieldStyle(FJTextFieldStyle())
                        .frame(width: 130)
                    TextField(Localizer.string("settings.schedules.prompt_placeholder"), text: $newSchedulePrompt)
                        .textFieldStyle(FJTextFieldStyle())
                    Button(Localizer.string("settings.schedules.add_btn")) {
                        let name = newScheduleName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let prompt = newSchedulePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, !prompt.isEmpty else { return }
                        let item = RecurringTaskSchedule(name: name, prompt: prompt, hour: newScheduleHour, minute: newScheduleMinute)
                        newScheduleName = ""
                        newSchedulePrompt = ""
                        Task {
                            await RecurringTaskScheduler.shared.upsertSchedule(item, approveNow: true)
                            scheduleList = await RecurringTaskScheduler.shared.snapshot().schedules
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text(Localizer.string("settings.general.privacy_title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text(Localizer.string("settings.general.history_off"))
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.textSecondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))

            Divider()

            // External MCP Server
            VStack(alignment: .leading, spacing: 8) {
                Toggle(Localizer.string("settings.external_mcp.toggle"), isOn: $externalMCPEnabled)
                    .font(.system(size: 13, weight: .medium))
                    .onChange(of: externalMCPEnabled) { _, enabled in
                        ExternalMCPPreferences.shared.isEnabled = enabled
                        NotificationCenter.default.post(name: .freeJumpExternalMCPChanged, object: nil)
                    }
                Text(Localizer.string("settings.external_mcp.desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
                if externalMCPEnabled {
                    HStack(spacing: 8) {
                        Button(Localizer.string("settings.external_mcp.copy_json")) {
                            let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/FreeJumpMCP").path
                            let json = ExternalMCPPreferences.shared.clientConfigJSON(executablePath: exe)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(json, forType: .string)
                            externalMCPCopyMessage = Localizer.string("action.copied")
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                        Button(Localizer.string("settings.external_mcp.copy_codex")) {
                            let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/FreeJumpMCP").path
                            let toml = ExternalMCPPreferences.shared.codexConfigTOML(executablePath: exe)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(toml, forType: .string)
                            externalMCPCopyMessage = Localizer.string("action.copied")
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                        Button(Localizer.string("settings.external_mcp.rotate")) {
                            ExternalMCPPreferences.shared.rotateToken()
                            NotificationCenter.default.post(name: .freeJumpExternalMCPChanged, object: nil)
                            externalMCPCopyMessage = Localizer.string("settings.external_mcp.rotated")
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                    }
                    if let externalMCPCopyMessage {
                        Text(externalMCPCopyMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(FJTheme.statusSuccess)
                    }
                }
            }

            Divider()

            // Prompt Snippets
            VStack(alignment: .leading, spacing: 8) {
                Text(Localizer.string("settings.snippets.heading"))
                    .font(.system(size: 13, weight: .semibold))
                ForEach(snippetList) { item in
                    HStack {
                        Text("/\(item.trigger)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Text("— \(item.title)")
                            .font(.system(size: 12))
                            .foregroundStyle(FJTheme.textSecondary)
                        Spacer()
                        Button(role: .destructive) {
                            PromptSnippetStore.shared.delete(id: item.id)
                            snippetList = PromptSnippetStore.shared.snippets
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack(spacing: 6) {
                    TextField("/trigger", text: $newSnippetTrigger).textFieldStyle(FJTextFieldStyle()).frame(width: 90)
                    TextField(Localizer.string("settings.snippets.title_placeholder"), text: $newSnippetTitle).textFieldStyle(FJTextFieldStyle()).frame(width: 120)
                    TextField(Localizer.string("settings.snippets.template_placeholder"), text: $newSnippetTemplate).textFieldStyle(FJTextFieldStyle())
                    Button(Localizer.string("action.add")) {
                        if let _ = try? PromptSnippetStore.shared.upsert(PromptSnippet(trigger: newSnippetTrigger, title: newSnippetTitle, template: newSnippetTemplate)) {
                            snippetList = PromptSnippetStore.shared.snippets
                            newSnippetTrigger = ""
                            newSnippetTitle = ""
                            newSnippetTemplate = ""
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Divider()

            // App Blocklist & Trust Policy
            VStack(alignment: .leading, spacing: 8) {
                Text(Localizer.string("trust.heading"))
                    .font(.system(size: 13, weight: .semibold))
                Text(Localizer.string("trust.desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
                HStack(spacing: 6) {
                    TextField(Localizer.string("trust.placeholder"), text: $newBlockedApp).textFieldStyle(FJTextFieldStyle())
                    Button(Localizer.string("action.add")) {
                        if AppTrustPolicyStore.shared.addBlockedApp(newBlockedApp) {
                            blockedApps = Array(AppTrustPolicyStore.shared.customBlockedApps).sorted()
                            newBlockedApp = ""
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                ForEach(blockedApps, id: \.self) { app in
                    HStack {
                        Text(app).font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) {
                            AppTrustPolicyStore.shared.removeBlockedApp(app)
                            blockedApps = Array(AppTrustPolicyStore.shared.customBlockedApps).sorted()
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Divider()

            // Multi-display Linked Screens
            VStack(alignment: .leading, spacing: 8) {
                Toggle(Localizer.string("displays.link_toggle"), isOn: $linkedDisplaysEnabled)
                    .font(.system(size: 13, weight: .medium))
                    .onChange(of: linkedDisplaysEnabled) { _, on in
                        LinkedDisplayPreferences.shared.config = LinkedDisplayConfig(enabled: on, actionDisplayID: actionDisplayID, referenceDisplayID: referenceDisplayID)
                    }
                Text(Localizer.string("displays.link_desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
            }

            Divider()

            // Sanitized Action Audit Log & Updates
            HStack {
                Toggle(Localizer.string("audit.toggle"), isOn: $auditLogEnabled)
                    .font(.system(size: 13, weight: .medium))
                    .onChange(of: auditLogEnabled) { _, on in
                        AuditLogPreferences.shared.isEnabled = on
                    }
                Spacer()
                Button(Localizer.string("audit.view_btn")) {
                    showAuditLogSheet = true
                }
                .buttonStyle(FJSecondaryButtonStyle())
            }
            .sheet(isPresented: $showAuditLogSheet) {
                AuditLogSheet { showAuditLogSheet = false }
            }

            Divider()

            HStack {
                Toggle(Localizer.string("updates.auto_check"), isOn: $autoCheckUpdates)
                    .font(.system(size: 13, weight: .medium))
                    .onChange(of: autoCheckUpdates) { _, on in
                        UserDefaults.standard.set(on, forKey: GitHubReleaseUpdateChecker.autoCheckKey)
                    }
                Spacer()
                Button(Localizer.string("updates.check_btn")) {
                    Task { await model.checkForUpdatesInteractively() }
                }
                .buttonStyle(FJSecondaryButtonStyle())
            }
            if let msg = model.updateStatusMessage {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textSecondary)
            }

            Divider()

            AutoCuaParitySettingsSection(model: model)
        }
        .onDisappear { stopRecordingSummonShortcut() }
    }

    private func startRecordingSummonShortcut() {
        recordingSummonShortcut = true
        summonShortcutError = nil
        summonKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecordingSummonShortcut()
                return nil
            }
            var mods: UInt32 = 0
            let flags = event.modifierFlags
            if flags.contains(.command) { mods |= TalkShortcut.command }
            if flags.contains(.option) { mods |= TalkShortcut.option }
            if flags.contains(.control) { mods |= TalkShortcut.control }
            if flags.contains(.shift) { mods |= TalkShortcut.shift }
            let candidate = TalkShortcut(keyCode: UInt32(event.keyCode), modifiers: mods)
            if let err = SummonShortcutPreferences.validate(candidate, voiceShortcut: VoiceController.shared.settings.talkShortcut) {
                switch err {
                case .needsModifier: summonShortcutError = Localizer.string("voice.shortcut.needs_modifier")
                case .reservedBySystem: summonShortcutError = Localizer.format("voice.shortcut.reserved", candidate.displayString)
                case .sameAsVoiceShortcut: summonShortcutError = Localizer.string("settings.general.shortcut_collision")
                }
                return nil
            }
            SummonShortcutPreferences.shared.shortcut = candidate
            summonShortcutDisplay = candidate.displayString
            summonShortcutError = nil
            NotificationCenter.default.post(name: .freeJumpSummonShortcutChanged, object: nil)
            stopRecordingSummonShortcut()
            return nil
        }
    }

    private func stopRecordingSummonShortcut() {
        if let monitor = summonKeyMonitor {
            NSEvent.removeMonitor(monitor)
            summonKeyMonitor = nil
        }
        recordingSummonShortcut = false
    }

    private func permissionTitle(_ mode: PermissionMode) -> String {
        switch mode {
        case .readOnly: return Localizer.string("perm.read_only.title")
        case .dryRun: return Localizer.string("perm.dry_run.title")
        case .ask: return Localizer.string("perm.ask.title")
        case .auto: return Localizer.string("perm.auto.title")
        }
    }

    private func permissionDesc(_ mode: PermissionMode) -> String {
        switch mode {
        case .readOnly: return Localizer.string("perm.read_only.desc")
        case .dryRun: return Localizer.string("perm.dry_run.desc")
        case .ask: return Localizer.string("perm.ask.desc")
        case .auto: return Localizer.string("perm.auto.desc")
        }
    }
}

private struct FastGUIProviderSheet: View {
    @ObservedObject var model: ChatWindowModel
    let onClose: () -> Void

    @State private var baseURL = "https://api.example.com/v1"
    @State private var modelName = "claude-sonnet-4-5"
    @State private var apiKey = ""
    @State private var authMode: RouterAuthMode = .bearer
    @State private var protocolKind: RouterProtocol = .anthropicMessages
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Localizer.string("settings.fast_gui.sheet_title"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text(Localizer.string("settings.fast_gui.sheet_desc"))
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.textSecondary)
            }

            if let current = model.fastGUIProvider {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(FJTheme.statusSuccess)
                    Text("\(current.sourceLabel) · \(current.redactedLabel)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(FJTheme.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Base URL")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(FJTheme.textSecondary)
                    TextField("https://api.example.com/v1", text: $baseURL)
                        .textFieldStyle(FJTextFieldStyle())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Model")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(FJTheme.textSecondary)
                    TextField("claude-sonnet-4-5", text: $modelName)
                        .textFieldStyle(FJTextFieldStyle())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("API Key")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(FJTheme.textSecondary)
                    SecureField("sk_...", text: $apiKey)
                        .textFieldStyle(FJTextFieldStyle())
                }

                HStack(spacing: 12) {
                    Picker("Protocol", selection: $protocolKind) {
                        Text("Anthropic").tag(RouterProtocol.anthropicMessages)
                        Text("OpenAI").tag(RouterProtocol.openAIChatCompletions)
                    }
                    .frame(maxWidth: .infinity)
                    Picker("Auth", selection: $authMode) {
                        Text("Bearer").tag(RouterAuthMode.bearer)
                        Text("x-api-key").tag(RouterAuthMode.apiKey)
                        Text("None (Local)").tag(RouterAuthMode.none)
                    }
                    .frame(maxWidth: .infinity)
                }

                HStack(spacing: 8) {
                    Button("Use Ollama (Local)") {
                        baseURL = "http://127.0.0.1:11434/v1"
                        protocolKind = .openAIChatCompletions
                        authMode = .none
                        Task {
                            let found = await LocalProviderDiscovery.discoverLocalServers()
                            if let ollama = found.first(where: { $0.sourceLabel.contains("Ollama") }) {
                                modelName = ollama.model
                            }
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    Button("Use LM Studio (Local)") {
                        baseURL = "http://127.0.0.1:1234/v1"
                        protocolKind = .openAIChatCompletions
                        authMode = .none
                        Task {
                            let found = await LocalProviderDiscovery.discoverLocalServers()
                            if let lm = found.first(where: { $0.sourceLabel.contains("LM Studio") }) {
                                modelName = lm.model
                            }
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.statusError)
            }

            HStack {
                if CustomFastGUIConfigStore.loadConfig() != nil {
                    Button(Localizer.string("settings.fast_gui.reset_auto")) {
                        CustomFastGUIConfigStore.clear()
                        model.reloadFastGUIProvider()
                        onClose()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                Spacer()
                Button(Localizer.string("action.cancel"), action: onClose)
                    .buttonStyle(FJSecondaryButtonStyle())
                Button(Localizer.string("settings.fast_gui.save")) {
                    do {
                        let cfg = CustomFastGUIConfig(
                            baseURLString: baseURL,
                            model: modelName,
                            protocolKind: protocolKind,
                            authMode: authMode
                        )
                        try CustomFastGUIConfigStore.save(config: cfg, apiKey: apiKey)
                        model.reloadFastGUIProvider()
                        onClose()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(FJPrimaryButtonStyle())
                .disabled(authMode.requiresSecret && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(FJTheme.bgPopover)
        .onAppear {
            if let existing = CustomFastGUIConfigStore.loadConfig() {
                baseURL = existing.baseURLString
                modelName = existing.model
                protocolKind = existing.protocolKind
                authMode = existing.authMode
            } else if let current = model.fastGUIProvider {
                baseURL = current.baseURLString
                modelName = current.model
                protocolKind = current.protocolKind
                authMode = current.authMode
            }
        }
    }
}

private struct SettingsSidebarTabButton: View {
    let item: SettingsTab
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.icon)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? FJTheme.accentDefault : (isHovered ? FJTheme.textPrimary : FJTheme.textSecondary))
                    .frame(width: 16)
                Text(Localizer.string(item.labelKey))
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? FJTheme.textPrimary : (isHovered ? FJTheme.textPrimary : FJTheme.textSecondary))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                        .fill(FJTheme.bgSelected)
                        .matchedGeometryEffect(id: "settingsTab", in: namespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                        .fill(FJTheme.bgHover)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(FJMotion.micro, value: isHovered)
    }
}
