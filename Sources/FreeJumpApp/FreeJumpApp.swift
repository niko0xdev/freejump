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
}

@main
@MainActor
struct FreeJumpApp: App {
    @NSApplicationDelegateAdaptor(FreeJumpAppDelegate.self) private var appDelegate
    @StateObject private var model = ChatWindowModel()
    @StateObject private var windows = ExpandedChatController()
    @StateObject private var floating = FloatingComposerController()
    @StateObject private var launcher = LaunchCoordinator()
    @AppStorage("io.github.niko0xdev.freejump.appearance") private var appearanceRaw: String = FJAppearance.system.rawValue

    var body: some Scene {
        MenuBarExtra {
            Button(Localizer.string("action.toggle_composer")) {
                floating.toggle(model: model, expanded: windows)
            }
            .keyboardShortcut(.space, modifiers: .option)

            Button(Localizer.string("action.expand")) {
                floating.hide()
                windows.show(model: model)
            }

            Divider()

            Button(Localizer.string("action.doctor")) {
                model.isDrawerExpanded = true
                floating.show(model: model, expanded: windows)
                model.doctorSurface = .panel
            }

            Button(Localizer.string("action.settings")) {
                model.isDrawerExpanded = true
                floating.show(model: model, expanded: windows)
                model.openSettings(surface: .panel, tab: .routers)
            }

            Divider()

            Button(Localizer.string("action.quit")) {
                Task { await model.terminateAfterStopping() }
            }
        } label: {
            Label("FreeJump", systemImage: "arrow.up.right.square")
                .onAppear {
                    appDelegate.onLaunch = {
                        launcher.startIfNeeded(model: model, windows: windows, floating: floating)
                    }
                    launcher.startIfNeeded(model: model, windows: windows, floating: floating)
                }
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class LaunchCoordinator: ObservableObject {
    private var started = false
    private var hotKey: GlobalHotKeyManager?

    func startIfNeeded(model: ChatWindowModel, windows: ExpandedChatController, floating: FloatingComposerController) {
        guard !started else { return }
        started = true
        hotKey = GlobalHotKeyManager {
            Task { @MainActor in
                floating.toggle(model: model, expanded: windows)
            }
        }
        // Automatically show the sticky center Composer when FreeJump opens.
        floating.show(model: model, expanded: windows)
    }
}

enum ChatSurface: Equatable {
    case panel, expanded
}

/// Thin MainActor observer of TurnCoordinator, AgentRegistry, WindowScopeManager,
/// ApprovalGate, and MCPBridgeServer.
@MainActor
final class ChatWindowModel: ObservableObject {
    @Published var draft = ""
    @Published var transcript: [TranscriptItem] = []
    @Published var status = Localizer.string("status.ready")
    @Published var busy = false
    @Published var stopping = false
    @Published var turnStartedAt: Date?
    @Published var pendingPermission: PermissionRequestEvent?

    @Published var agents: [AgentDescriptor] = []
    @Published var selectedAgentKind: AgentKind = .claudeCode
    @Published var profiles: [RouterProfileV2] = []
    @Published var selectedProfileID: UUID?
    @Published var defaultPermissionMode: PermissionMode = .ask
    @Published var workspaceURL: URL?
    @Published var recentWorkspaces: [URL] = []

    static let defaultPermissionModeKey = "io.github.niko0xdev.freejump.default-permission-mode"

    @Published var availableWindows: [ScopedWindowInfo] = []
    @Published var selectedWindowRefs: Set<String> = []
    @Published var pendingApproval: MacApprovalRequest?

    @Published var settingsSurface: ChatSurface?
    @Published var settingsInitialTab: SettingsTab = .routers
    @Published var doctorSurface: ChatSurface?
    @Published var scopePickerSurface: ChatSurface?
    @Published var isDrawerExpanded = false

    let registry = AgentRegistry()
    let credentials: any RouterCredentialStore = KeychainCredentialStore()
    let coordinator = TurnCoordinator()
    let windowScope = WindowScopeManager()
    let approvalGate = ApprovalGate(timeoutSeconds: 30)
    private var mcpBridge: MCPBridgeServer?
    private var actionExecutor: VerifiedActionExecutor?
    private var activeBackend: (any AgentBackend)?

    init() {
        profiles = RouterProfileStore.loadProfiles(credentials: credentials, migrateLegacy: true)
        if let savedProfile = UserDefaults.standard.string(forKey: RouterProfileStore.selectedProfileKey),
           let uuid = UUID(uuidString: savedProfile),
           profiles.contains(where: { $0.id == uuid }) {
            selectedProfileID = uuid
        } else {
            selectedProfileID = nil // Default to existing CLI config/login out of the box.
        }

        if let savedPerm = UserDefaults.standard.string(forKey: Self.defaultPermissionModeKey),
           let mode = PermissionMode(rawValue: savedPerm) {
            defaultPermissionMode = mode
        }

        if let savedAgent = UserDefaults.standard.string(forKey: RouterProfileStore.selectedAgentKey),
           let kind = AgentKind(rawValue: savedAgent) {
            selectedAgentKind = kind
        }

        if let savedWS = UserDefaults.standard.string(forKey: RouterProfileStore.selectedWorkspaceKey),
           FileManager.default.fileExists(atPath: savedWS) {
            workspaceURL = URL(fileURLWithPath: savedWS)
        } else {
            workspaceURL = FileManager.default.homeDirectoryForCurrentUser
        }
        if let ws = workspaceURL { recentWorkspaces = [ws] }

        actionExecutor = VerifiedActionExecutor(
            scope: windowScope,
            approvalGate: approvalGate,
            generationProvider: { [weak self] in
                guard let self else { return 0 }
                return await self.coordinator.generation
            }
        )

        Task {
            await attachObservers()
            await refreshAgents()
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
                self.pendingPermission = snapshot.pendingPermission
                self.status = self.localizedStatus(snapshot.statusText)
                if snapshot.isBusy && !wasBusy {
                    self.turnStartedAt = Date()
                } else if !snapshot.isBusy {
                    self.turnStartedAt = nil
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
        _ = await approvalGate.addObserver { [weak self] request in
            Task { @MainActor in
                self?.pendingApproval = request
            }
        }
    }

    private func localizedStatus(_ raw: String) -> String {
        switch raw {
        case "Ready": return Localizer.string("status.ready")
        case "Completed.": return Localizer.string("status.completed")
        case "Stopped.", "Session reset", "New session": return Localizer.string("status.stopped")
        case "Stopping...": return Localizer.string("status.stopping")
        case "Connecting to router...": return Localizer.string("status.connecting")
        case "Streaming response...": return Localizer.string("status.streaming")
        case "Thinking...": return Localizer.string("status.thinking")
        default: return raw
        }
    }

    var selectedProfile: RouterProfileV2? {
        profiles.first { $0.id == selectedProfileID }
    }

    var effectiveProfile: RouterProfileV2 {
        selectedProfile ?? RouterProfileV2.cliDefault(permissionMode: defaultPermissionMode)
    }

    func setDefaultPermissionMode(_ mode: PermissionMode) {
        defaultPermissionMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.defaultPermissionModeKey)
    }

    var selectedAgentDescriptor: AgentDescriptor? {
        agents.first { $0.kind == selectedAgentKind }
    }

    var agentSupportsMCP: Bool {
        selectedAgentKind.defaultCapabilities.mcp
    }

    var missingOptionalAgentNotice: String? {
        let missing = agents.filter { $0.status == .missing }
        if missing.contains(where: { $0.kind == .pi }) {
            return Localizer.string("panel.pi_not_found")
        }
        return nil
    }

    var userPromptsInSession: [String] {
        transcript.compactMap { item in
            if case .user(let text) = item.kind { return text }
            return nil
        }
    }

    var activeTurnPrompt: String? {
        userPromptsInSession.last
    }

    var activeTurnSteps: [(state: FJStepTimelineRow.StepState, title: String, meta: String?)] {
        var result: [(FJStepTimelineRow.StepState, String, String?)] = []
        guard let lastUserIdx = transcript.lastIndex(where: { if case .user = $0.kind { return true }; return false }) else {
            return []
        }
        let tail = transcript[(lastUserIdx + 1)...]
        for item in tail {
            switch item.kind {
            case .toolCall(let call):
                result.append((.running, call.name, call.inputSummary.isEmpty ? nil : String(call.inputSummary.prefix(24))))
            case .toolResult(let res):
                result.append((res.isError ? .error : .done, res.name ?? Localizer.string("label.tool_result"), res.isError ? "error" : "ok"))
            default:
                break
            }
        }
        return Array(result.suffix(4))
    }

    var activeAssistantPreview: String {
        guard let lastUserIdx = transcript.lastIndex(where: { if case .user = $0.kind { return true }; return false }) else {
            return ""
        }
        for item in transcript[(lastUserIdx + 1)...].reversed() {
            if case .assistant(let text, _, _, _) = item.kind, !text.isEmpty {
                return text
            }
        }
        return ""
    }

    var pickersDisabled: Bool {
        busy || stopping || pendingApproval != nil
    }

    var canSubmit: Bool {
        !busy && !stopping && pendingApproval == nil &&
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func badgeState() -> (text: String, tone: StatusBadgeTone, dot: Bool) {
        if pendingApproval != nil || pendingPermission != nil {
            return (Localizer.string("panel.waiting"), .warning, true)
        }
        if stopping {
            return (Localizer.string("status.stopping"), .live, true)
        }
        if busy {
            return (Localizer.string("panel.working"), .live, true)
        }
        return (Localizer.string("status.ready"), .neutral, false)
    }

    func refreshAgents() async {
        agents = await registry.discoverAll()
    }

    func selectAgent(_ kind: AgentKind) {
        guard !pickersDisabled, selectedAgentKind != kind else { return }
        selectedAgentKind = kind
        UserDefaults.standard.set(kind.rawValue, forKey: RouterProfileStore.selectedAgentKey)
        activeBackend = nil
        Task { await coordinator.stop(clearTranscript: false) }
    }

    func selectProfile(_ id: UUID?) {
        guard !pickersDisabled, selectedProfileID != id else { return }
        selectedProfileID = id
        if let id {
            UserDefaults.standard.set(id.uuidString, forKey: RouterProfileStore.selectedProfileKey)
        } else {
            UserDefaults.standard.removeObject(forKey: RouterProfileStore.selectedProfileKey)
        }
        Task { await coordinator.stop(clearTranscript: false) }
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

    func openSettings(surface: ChatSurface, tab: SettingsTab = .routers) {
        settingsInitialTab = tab
        settingsSurface = surface
    }

    func saveProfiles(_ updated: [RouterProfileV2], selectedID: UUID?) {
        profiles = updated
        selectedProfileID = selectedID
        RouterProfileStore.saveProfiles(updated)
        if let selectedID {
            UserDefaults.standard.set(selectedID.uuidString, forKey: RouterProfileStore.selectedProfileKey)
        }
        settingsSurface = nil
        status = Localizer.string("status.saved_profile")
        Task { await coordinator.stop(clearTranscript: false) }
    }

    func submit(from surface: ChatSurface) {
        guard canSubmit, settingsSurface == nil else { return }
        let profile = effectiveProfile
        if !profile.isCLIDefault && !selectedAgentKind.supportedProtocols.contains(profile.protocolKind) {
            status = Localizer.string("status.incompatible")
            return
        }
        guard let exe = selectedAgentDescriptor?.executablePath else {
            status = Localizer.string("status.missing_agent")
            doctorSurface = surface
            return
        }
        let secret: String
        if !profile.isCLIDefault && profile.authMode.requiresSecret {
            do {
                secret = try credentials.read(profileID: profile.id)
            } catch {
                openSettings(surface: surface, tab: .routers)
                return
            }
        } else {
            secret = ""
        }

        let prompt = draft
        draft = ""
        let ws = workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser

        Task {
            let backend = makeBackendIfNeeded(for: selectedAgentKind)
            var mcpConfig: MCPServerConfig? = nil
            if selectedAgentKind.defaultCapabilities.mcp && !selectedWindowRefs.isEmpty,
               let helperPath = Self.locateMCPHelper(),
               let executor = actionExecutor {
                if mcpBridge == nil {
                    let bridge = MCPBridgeServer { name, args in
                        await executor.executeTool(name: name, arguments: args)
                    }
                    if (try? bridge.start()) != nil {
                        mcpBridge = bridge
                    }
                }
                mcpConfig = mcpBridge?.mcpServerConfig(executablePath: helperPath)
            }

            await coordinator.configureSession(
                backend: backend,
                executablePath: exe,
                profile: profile,
                secret: secret,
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

    func stop(clear: Bool = false) {
        Task {
            await coordinator.stop(clearTranscript: clear)
        }
    }

    func surfaceHidden(_ surface: ChatSurface) {
        if pendingApproval != nil {
            stop()
        }
    }

    func terminateAfterStopping() async {
        await coordinator.stop(clearTranscript: true)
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
        case .claudeCode: backend = ClaudeCodeAdapter()
        case .codex: backend = CodexAdapter()
        case .openCode: backend = OpenCodeAdapter()
        case .pi: backend = PiAdapter()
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
    var onExpand: (() -> Void)? = nil
    @State private var confirmClear = false
    @AppStorage("io.github.niko0xdev.freejump.appearance") private var appearanceRaw: String = FJAppearance.system.rawValue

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
            get: { model.settingsSurface == surface },
            set: { if !$0 && model.settingsSurface == surface { model.settingsSurface = nil } }
        )) {
            RouterSettingsView(
                initialTab: model.settingsInitialTab,
                profiles: model.profiles,
                selectedID: model.selectedProfileID,
                agents: model.agents,
                selectedAgentKind: model.selectedAgentKind,
                defaultPermissionMode: model.defaultPermissionMode,
                workspaces: model.recentWorkspaces,
                accessibilityTrusted: model.windowScope.isTrusted,
                credentials: model.credentials,
                onSelectDefaultAgent: model.selectAgent,
                onSelectDefaultPermissionMode: model.setDefaultPermissionMode,
                onAddWorkspace: model.chooseWorkspace,
                onRecheckAgents: { Task { await model.refreshAgents() } },
                onSave: model.saveProfiles,
                onClose: { model.settingsSurface = nil }
            )
        }
        .sheet(isPresented: Binding(
            get: { model.doctorSurface == surface },
            set: { if !$0 && model.doctorSurface == surface { model.doctorSurface = nil } }
        )) {
            DoctorView(
                registry: model.registry,
                profiles: model.profiles,
                credentials: model.credentials,
                accessibilityTrusted: model.windowScope.isTrusted,
                onClose: { model.doctorSurface = nil }
            )
        }
        .sheet(isPresented: Binding(
            get: { model.scopePickerSurface == surface },
            set: { if !$0 && model.scopePickerSurface == surface { model.scopePickerSurface = nil } }
        )) {
            MacScopePickerSheet(
                windows: model.availableWindows,
                selectedRefs: model.selectedWindowRefs,
                trusted: model.windowScope.isTrusted,
                onRefresh: model.refreshWindows,
                onToggle: model.toggleWindowScope,
                onClose: { model.scopePickerSurface = nil }
            )
        }
        .confirmationDialog(Localizer.string("label.confirm_clear_draft"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(Localizer.string("label.discard_and_new"), role: .destructive) { model.stop(clear: true) }
        }
        .onExitCommand {
            if model.busy || model.pendingApproval != nil { model.stop() }
        }
    }

    // MARK: - Minimal Top-Center Pill (300×40) -> Expandable Drawer (440pt)
    private var showDrawer: Bool {
        model.isDrawerExpanded
            || model.busy
            || model.stopping
            || model.pendingApproval != nil
            || model.pendingPermission != nil
            || !model.transcript.isEmpty
            || model.settingsSurface == .panel
            || model.doctorSurface == .panel
            || model.scopePickerSurface == .panel
    }

    private var hasDraftText: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var compactPillView: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                ChatComposer(draft: $model.draft, compactSingleLine: true, onSend: { model.submit(from: surface) })
                    .frame(height: 28)
                if model.draft.isEmpty {
                    Text(Localizer.string("panel.pill_placeholder"))
                        .font(.system(size: 13))
                        .foregroundStyle(FJTheme.textPrimary.opacity(0.68))
                        .padding(.leading, 11)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

            if hasDraftText {
                Button {
                    model.submit(from: surface)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(FJTheme.accentOn)
                        .frame(width: 24, height: 24)
                        .background(FJTheme.accentDefault, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Localizer.string("action.send"))
            } else {
                Button {
                    model.isDrawerExpanded = true
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(FJTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(Localizer.string("action.toggle_drawer"))
                .accessibilityLabel(Localizer.string("action.toggle_drawer"))
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .frame(width: 300, height: 40)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(FJTheme.bgPopover.opacity(0.55))
            }
        )
        .overlay(
            Capsule().strokeBorder(FJTheme.borderDefault.opacity(0.9), lineWidth: 1)
        )
    }

    private var panelLayout: some View {
        Group {
            if showDrawer {
                expandedDrawerLayout
            } else {
                compactPillView
            }
        }
        .fixedSize()
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PanelSizeKey.self, value: geo.size)
            }
        )
        .onPreferenceChange(PanelSizeKey.self) { size in
            floating?.updateSize(width: size.width, height: size.height)
        }
    }

    private var expandedDrawerLayout: some View {
        let badge = model.badgeState()
        return VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                FreeJumpBrandMark(size: 20)
                Text("FreeJump")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                FJStatusBadge(text: badge.text, tone: badge.tone, showDot: badge.dot)
                    .accessibilityLabel(Localizer.format("accessibility.status", badge.text))
                Spacer()
                if let floating {
                    iconToolbarButton(
                        floating.isPinned ? "pin.fill" : "pin",
                        help: floating.isPinned ? "action.unpin" : "action.pin",
                        tinted: floating.isPinned
                    ) {
                        floating.togglePin()
                    }
                }
                iconToolbarButton("square.and.pencil", help: "action.new_chat") {
                    if model.draft.isEmpty { model.stop(clear: true) } else { confirmClear = true }
                }
                .disabled(model.stopping)
                iconToolbarButton("stethoscope", help: "action.doctor") {
                    model.doctorSurface = surface
                }
                iconToolbarButton("gearshape", help: "action.settings") {
                    model.openSettings(surface: surface, tab: .routers)
                }
                .disabled(model.pickersDisabled)
                if let onExpand {
                    iconToolbarButton("arrow.up.left.and.arrow.down.right", help: "action.expand", action: onExpand)
                }
                iconToolbarButton("chevron.up", help: "action.hide_panel") {
                    model.isDrawerExpanded = false
                }
            }

            // Composer card
            composerCard(compact: true)

            // State body
            if let approval = model.pendingApproval {
                macApprovalCard(approval, compact: true)
            } else if let perm = model.pendingPermission {
                panelPermissionCard(perm)
            } else if model.busy || !model.activeTurnSteps.isEmpty {
                panelWorkingCard
            } else {
                Text(Localizer.string("panel.idle_helper"))
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Footer notice when optional CLI missing or Accessibility off, plus hotkey hint
            HStack(spacing: 8) {
                if let notice = model.missingOptionalAgentNotice {
                    Button {
                        model.doctorSurface = surface
                    } label: {
                        FJStatusBadge(text: notice, tone: .warning, showDot: true)
                    }
                    .buttonStyle(.plain)
                }
                if !model.windowScope.isTrusted {
                    Button {
                        model.doctorSurface = surface
                    } label: {
                        FJStatusBadge(text: "Accessibility", tone: .neutral, showDot: true)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Text("⌥ Space")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(FJTheme.textTertiary)
            }
        }
        .padding(14)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(FJTheme.bgPopover, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
        )
    }

    private var panelWorkingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let prompt = model.activeTurnPrompt {
                HStack {
                    Text(prompt)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    if let start = model.turnStartedAt {
                        TimelineView(.periodic(from: start, by: 1)) { ctx in
                            let elapsed = max(0, Int(ctx.date.timeIntervalSince(start)))
                            Text(String(format: "%d:%02d", elapsed / 60, elapsed % 60))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(FJTheme.textTertiary)
                        }
                    }
                }
            }

            ForEach(Array(model.activeTurnSteps.enumerated()), id: \.offset) { _, step in
                FJStepTimelineRow(state: step.state, title: step.title, meta: step.meta)
            }

            let preview = model.activeAssistantPreview
            if !preview.isEmpty {
                Text(preview)
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.textSecondary)
                    .lineLimit(3)
                    .padding(.top, 2)
            }
        }
        .padding(12)
        .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
        )
    }

    private func panelPermissionCard(_ request: PermissionRequestEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FJTheme.statusWarning)
                    .accessibilityHidden(true)
                Text(Localizer.format("permission.agent_wants", model.selectedAgentKind.displayName, request.toolName))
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
                    .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                            .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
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
        .background(FJTheme.statusWarningBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                .strokeBorder(FJTheme.statusWarning.opacity(0.75), lineWidth: 1.5)
        )
    }

    // MARK: - 05 Expanded Chat Window (1100×720)
    private var expandedLayout: some View {
        let badge = model.badgeState()
        return HStack(spacing: 0) {
            // Left sidebar (230pt, bgBody)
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
                .padding(.top, 26) // space for transparent titlebar traffic lights

                VStack(alignment: .leading, spacing: 6) {
                    Text(Localizer.string("window.session_label"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textTertiary)
                    ForEach(Array(model.userPromptsInSession.enumerated()), id: \.offset) { _, prompt in
                        Text(prompt)
                            .font(.system(size: 12.5))
                            .foregroundStyle(FJTheme.textPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(FJTheme.bgHover, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                    }
                    if model.userPromptsInSession.isEmpty {
                        Text(Localizer.string("label.empty_subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                }

                Spacer()

                Divider()
                HStack(spacing: 6) {
                    Button {
                        model.doctorSurface = surface
                    } label: {
                        Label(Localizer.string("action.doctor"), systemImage: "stethoscope")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FJTheme.textSecondary)
                    Spacer()
                    Button {
                        model.openSettings(surface: surface, tab: .routers)
                    } label: {
                        Label(Localizer.string("action.settings"), systemImage: "gearshape")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(FJTheme.textSecondary)
                    .disabled(model.pickersDisabled)
                }
            }
            .padding(14)
            .frame(width: 230)
            .frame(maxHeight: .infinity)
            .background(FJTheme.bgBody)

            Divider()

            // Right main pane (bgSurface)
            VStack(alignment: .leading, spacing: 0) {
                // Top context bar
                HStack(spacing: 8) {
                    FJContextChip(icon: "terminal", label: "\(model.selectedAgentKind.displayName) · \(model.selectedProfile?.name ?? Localizer.string("label.cli_default"))")
                    FJContextChip(icon: "folder", label: model.workspaceURL?.lastPathComponent ?? Localizer.string("label.no_workspace"))
                    if !model.selectedWindowRefs.isEmpty {
                        FJContextChip(icon: "macwindow", label: Localizer.format("label.scoped_windows_count", model.selectedWindowRefs.count))
                    }
                    Spacer()
                    FJStatusBadge(text: badge.text, tone: badge.tone, showDot: badge.dot)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

                Divider()

                // Transcript
                Group {
                    if model.transcript.isEmpty {
                        VStack(spacing: 8) {
                            FreeJumpBrandMark(size: 32)
                            Text(Localizer.string("label.empty_title"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(FJTheme.textPrimary)
                            Text(Localizer.string("label.empty_subtitle"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(FJTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ChatTranscript(
                            items: model.transcript,
                            agentName: model.selectedAgentKind.displayName,
                            workspaceName: model.workspaceURL?.lastPathComponent ?? "~",
                            permissionModeName: model.effectiveProfile.permissionMode.displayName,
                            onPermissionDecision: model.respondToPermission
                        )
                        .padding(.horizontal, 20)
                    }
                }

                if let approval = model.pendingApproval {
                    macApprovalCard(approval, compact: false)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                }

                // Bottom docked composer
                VStack(alignment: .leading, spacing: 6) {
                    composerCard(compact: false)
                    HStack {
                        Text(Localizer.string("window.mac_always_ask"))
                            .font(.system(size: 11))
                            .foregroundStyle(FJTheme.textTertiary)
                        Spacer()
                        Text(Localizer.string("label.composer_hint"))
                            .font(.system(size: 11))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FJTheme.bgSurface)
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    // MARK: - Composer Card
    private func composerCard(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                ChatComposer(draft: $model.draft, onSend: { model.submit(from: surface) })
                    .frame(minHeight: compact ? 52 : 64, maxHeight: compact ? 84 : 112)
                if model.draft.isEmpty {
                    Text(
                        model.transcript.isEmpty
                            ? Localizer.string("panel.placeholder_idle")
                            : Localizer.string("panel.placeholder_followup")
                    )
                    .font(.system(size: 13))
                    .foregroundStyle(FJTheme.textTertiary)
                    .padding(.leading, 14)
                    .padding(.top, 9)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }

            HStack(spacing: 6) {
                // Agent picker chip
                Menu {
                    ForEach(AgentKind.allCases) { kind in
                        Button {
                            model.selectAgent(kind)
                        } label: {
                            let avail = model.agents.first { $0.kind == kind }?.status == .available
                            Text(avail ? kind.displayName : "\(kind.displayName) (missing)")
                        }
                    }
                } label: {
                    FJContextChip(icon: "terminal", label: model.selectedAgentKind.displayName)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.pickersDisabled)
                .accessibilityLabel(Localizer.string("label.agent"))

                // Profile picker chip
                Menu {
                    Button {
                        model.selectProfile(nil)
                    } label: {
                        if model.selectedProfileID == nil {
                            Label(Localizer.string("label.cli_default"), systemImage: "checkmark")
                        } else {
                            Text(Localizer.string("label.cli_default"))
                        }
                    }
                    if !model.profiles.isEmpty {
                        Divider()
                    }
                    ForEach(model.profiles) { profile in
                        Button {
                            model.selectProfile(profile.id)
                        } label: {
                            let compat = model.selectedAgentKind.supportedProtocols.contains(profile.protocolKind)
                            let title = compat ? profile.name : "\(profile.name) (\(Localizer.string("label.incompatible_protocol")))"
                            if model.selectedProfileID == profile.id {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                    Divider()
                    Button(Localizer.string("action.settings")) {
                        model.openSettings(surface: surface, tab: .routers)
                    }
                } label: {
                    FJContextChip(
                        icon: "network",
                        label: model.selectedProfile?.name ?? Localizer.string("label.cli_default")
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.pickersDisabled)
                .accessibilityLabel(Localizer.string("label.profile"))

                // Workspace folder chip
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

                // Mac scope chip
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

                Spacer(minLength: 4)

                if model.busy || model.stopping {
                    Button(model.stopping ? Localizer.string("action.stopping") : Localizer.string("action.stop")) {
                        model.stop()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    .disabled(model.stopping)
                } else {
                    Button(Localizer.string("action.send")) {
                        model.submit(from: surface)
                    }
                    .buttonStyle(FJPrimaryButtonStyle())
                    .disabled(!model.canSubmit)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
        )
    }

    // MARK: - 04 Mac Action Confirmation Card
    private func macApprovalCard(_ req: MacApprovalRequest, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(Localizer.string("mac_confirm.title"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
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
                .background(FJTheme.bgBody, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                        .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
                )
            }

            HStack {
                Text(Localizer.format("mac_confirm.footer", model.selectedAgentKind.displayName))
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textTertiary)
                Spacer()
                Button(Localizer.string("action.deny")) {
                    model.decideMacApproval(approve: false)
                }
                .buttonStyle(FJSecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                // Intentionally NO Return / .defaultAction shortcut: Return MUST never approve a Mac action.
                Button(Localizer.string("action.approve_once")) {
                    model.decideMacApproval(approve: true)
                }
                .buttonStyle(FJPrimaryButtonStyle())
            }
        }
        .padding(14)
        .background(FJTheme.bgPopover, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                .strokeBorder(FJTheme.statusLive, lineWidth: 1.5)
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
                .frame(width: 24, height: 24)
                .background(tinted ? FJTheme.bgHover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Localizer.string(key))
        .accessibilityLabel(Localizer.string(key))
    }
}

// MARK: - 08 Mac Scope Picker Sheet (400pt)
private struct MacScopePickerSheet: View {
    let windows: [ScopedWindowInfo]
    let selectedRefs: Set<String>
    let trusted: Bool
    let onRefresh: () -> Void
    let onToggle: (String) -> Void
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
                Text(Localizer.string("label.ax_not_granted"))
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.statusWarning)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FJTheme.statusWarningBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            } else {
                TextField(Localizer.string("scope.filter_placeholder"), text: $query)
                    .textFieldStyle(.roundedBorder)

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
                                        .background(
                                            isSelected ? FJTheme.bgHover : FJTheme.bgSurface,
                                            in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                                                .strokeBorder(isSelected ? FJTheme.borderEmphasized : FJTheme.borderDefault, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Built-in blocked secure apps (never selectable)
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
