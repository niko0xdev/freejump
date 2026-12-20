import AppKit
import SwiftUI
import FreeJumpCore

@main
@MainActor
struct FreeJumpApp: App {
    @StateObject private var model = ChatWindowModel()
    @StateObject private var windows = ExpandedChatController()

    var body: some Scene {
        MenuBarExtra {
            ChatWindow(model: model, surface: .panel, onExpand: { windows.show(model: model) })
        } label: {
            Label("FreeJump", systemImage: "arrow.up.right.square")
        }
        .menuBarExtraStyle(.window)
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

    @Published var agents: [AgentDescriptor] = []
    @Published var selectedAgentKind: AgentKind = .claudeCode
    @Published var profiles: [RouterProfileV2] = []
    @Published var selectedProfileID: UUID?
    @Published var workspaceURL: URL?

    @Published var availableWindows: [ScopedWindowInfo] = []
    @Published var selectedWindowRefs: Set<String> = []
    @Published var pendingApproval: MacApprovalRequest?

    @Published var settingsSurface: ChatSurface?
    @Published var doctorSurface: ChatSurface?
    @Published var scopePickerSurface: ChatSurface?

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
            selectedProfileID = profiles.first?.id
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
                self.transcript = snapshot.transcript
                self.busy = snapshot.isBusy
                self.stopping = snapshot.isStopping
                self.status = self.localizedStatus(snapshot.statusText)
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

    var selectedAgentDescriptor: AgentDescriptor? {
        agents.first { $0.kind == selectedAgentKind }
    }

    var agentSupportsMCP: Bool {
        selectedAgentKind.defaultCapabilities.mcp
    }

    var pickersDisabled: Bool {
        busy || stopping || pendingApproval != nil
    }

    var canSubmit: Bool {
        !busy && !stopping && pendingApproval == nil &&
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func refreshAgents() async {
        let discovered = await registry.discoverAll()
        agents = discovered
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
        guard let profile = selectedProfile else {
            settingsSurface = surface
            return
        }
        guard selectedAgentKind.supportedProtocols.contains(profile.protocolKind) else {
            status = Localizer.string("status.incompatible")
            return
        }
        guard let exe = selectedAgentDescriptor?.executablePath else {
            status = Localizer.string("status.missing_agent")
            doctorSurface = surface
            return
        }
        let secret: String
        if profile.authMode.requiresSecret {
            do {
                secret = try credentials.read(profileID: profile.id)
            } catch {
                settingsSurface = surface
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
    var onExpand: (() -> Void)? = nil
    @State private var confirmClear = false
    private var compact: Bool { surface == .panel }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.right.square")
                .foregroundStyle(.tint).accessibilityHidden(true)
            Text("FreeJump").font(compact ? .headline : .title.bold())
            Spacer()
            Button(Localizer.string("action.new_chat")) {
                if model.draft.isEmpty { model.stop(clear: true) }
                else { confirmClear = true }
            }
            .disabled(model.stopping)
            Button { model.doctorSurface = surface } label: {
                Image(systemName: "stethoscope")
            }
            .help(Localizer.string("action.doctor"))
            .accessibilityLabel(Localizer.string("action.doctor"))
            Button { model.settingsSurface = surface } label: {
                Image(systemName: "gearshape")
            }
            .help(Localizer.string("action.settings"))
            .accessibilityLabel(Localizer.string("action.settings"))
            .disabled(model.pickersDisabled)
            if let onExpand {
                Button {
                    onExpand()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .help(Localizer.string("action.expand"))
                .accessibilityLabel(Localizer.string("action.expand"))
                Button {
                    Task { await model.terminateAfterStopping() }
                } label: {
                    Image(systemName: "power")
                }
                .help(Localizer.string("action.quit"))
                .accessibilityLabel(Localizer.string("action.quit"))
            }
        }
    }

    private var pickersRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker(Localizer.string("label.agent"), selection: Binding(
                    get: { model.selectedAgentKind },
                    set: { model.selectAgent($0) }
                )) {
                    ForEach(AgentKind.allCases) { kind in
                        let desc = model.agents.first { $0.kind == kind }
                        let suffix = desc?.status == .available ? "" : " (missing)"
                        Text("\(kind.displayName)\(suffix)").tag(kind)
                    }
                }
                .labelsHidden()
                .accessibilityLabel(Localizer.string("label.agent"))

                Picker(Localizer.string("label.profile"), selection: Binding(
                    get: { model.selectedProfileID },
                    set: { model.selectProfile($0) }
                )) {
                    Text(Localizer.string("label.no_profile")).tag(UUID?.none)
                    ForEach(model.profiles) { profile in
                        let compat = model.selectedAgentKind.supportedProtocols.contains(profile.protocolKind)
                        let label = compat ? profile.name : "\(profile.name) (\(Localizer.string("label.incompatible_protocol")))"
                        Text(label).tag(Optional(profile.id))
                    }
                }
                .labelsHidden()
                .accessibilityLabel(Localizer.string("label.profile"))
            }
            .disabled(model.pickersDisabled)

            HStack(spacing: 8) {
                Button {
                    model.chooseWorkspace()
                } label: {
                    Label(
                        model.workspaceURL?.lastPathComponent ?? Localizer.string("label.no_workspace"),
                        systemImage: "folder"
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                .disabled(model.pickersDisabled)
                .accessibilityLabel(Localizer.string("label.workspace"))

                Spacer()

                Button {
                    model.refreshWindows()
                    model.scopePickerSurface = surface
                } label: {
                    Label(
                        model.selectedWindowRefs.isEmpty
                            ? Localizer.string("action.mac_scope")
                            : Localizer.format("label.scoped_windows_count", model.selectedWindowRefs.count),
                        systemImage: "macwindow"
                    )
                }
                .disabled(model.pickersDisabled || !model.agentSupportsMCP)
                .help(model.agentSupportsMCP ? Localizer.string("action.mac_scope") : Localizer.string("label.mcp_unsupported"))
                .accessibilityLabel(Localizer.string("action.mac_scope"))
            }
            .font(.caption)

            if !model.agentSupportsMCP {
                Text(Localizer.string("label.mcp_unsupported"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .trailing, spacing: 5) {
            ZStack(alignment: .topLeading) {
                ChatComposer(draft: $model.draft, onSend: { model.submit(from: surface) })
                    .frame(minHeight: compact ? 58 : 76, maxHeight: compact ? 74 : 112)
                if model.draft.isEmpty {
                    Text(Localizer.string("label.composer_placeholder"))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 14).padding(.top, 9)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            HStack {
                Text(Localizer.string("label.composer_hint"))
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button(Localizer.string("action.send")) { model.submit(from: surface) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSubmit)
            }
        }
    }

    private var activity: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: model.busy ? "ellipsis.bubble" : "circle")
                .accessibilityHidden(true).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                if compact { Text(Localizer.string("label.now")).font(.caption.weight(.semibold)) }
                Text(model.status).font(.callout).foregroundStyle(.secondary)
                    .accessibilityLabel(Localizer.format("accessibility.status", model.status))
            }
            Spacer(minLength: 2)
            Button(model.stopping ? Localizer.string("action.stopping") : Localizer.string("action.stop")) {
                model.stop()
            }
            .disabled(model.stopping || !(model.busy || model.pendingApproval != nil))
        }
        .padding(compact ? 8 : 0)
        .background(.quaternary.opacity(compact ? 1 : 0), in: RoundedRectangle(cornerRadius: 8))
    }

    private func approvalCard(_ req: MacApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Localizer.string("label.confirm_mac_action")).font(.headline)
            Text("\(req.appName) — \(req.windowTitle)").font(.caption.weight(.semibold))
            if let role = req.elementRole {
                Text("\(role)\(req.elementLabel.map { ": \($0)" } ?? "") · \(req.operationLabel)")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(req.operationLabel).font(.caption).foregroundStyle(.secondary)
            }
            if let exact = req.exactText {
                ScrollView {
                    Text(exact).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .font(.callout.monospaced())
                }
                .frame(maxHeight: compact ? 64 : 110)
            }
            HStack {
                Button(Localizer.string("action.deny")) {
                    model.decideMacApproval(approve: false)
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                // Intentionally NO .defaultAction / Return shortcut: Return must NEVER approve a Mac action.
                Button(Localizer.string("action.approve_once")) {
                    model.decideMacApproval(approve: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(10)
        .background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Localizer.string("accessibility.approval_card"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 9 : 12) {
            headerBar
            pickersRow
            if compact { composer; activity }
            Divider()
            if model.transcript.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bubble.left")
                        .font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(Localizer.string("label.empty_title"))
                        .font(.subheadline.weight(.semibold))
                    Text(Localizer.string("label.empty_subtitle"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ChatTranscript(
                    items: model.transcript,
                    agentName: model.selectedAgentKind.displayName,
                    onPermissionDecision: model.respondToPermission
                )
            }
            if let approval = model.pendingApproval {
                approvalCard(approval)
            }
            if !compact { composer; activity }
        }
        .padding(compact ? 14 : 20)
        .frame(minWidth: compact ? 420 : 520, minHeight: compact ? 480 : 500)
        .frame(width: compact ? 420 : nil, height: compact ? 480 : nil)
        .background(SurfaceLifecycle(onHide: { model.surfaceHidden(surface) }))
        .sheet(isPresented: Binding(
            get: { model.settingsSurface == surface },
            set: { if !$0 && model.settingsSurface == surface { model.settingsSurface = nil } }
        )) {
            RouterSettingsView(
                profiles: model.profiles,
                selectedID: model.selectedProfileID,
                credentials: model.credentials,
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
}

private struct MacScopePickerSheet: View {
    let windows: [ScopedWindowInfo]
    let selectedRefs: Set<String>
    let trusted: Bool
    let onRefresh: () -> Void
    let onToggle: (String) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(Localizer.string("action.mac_scope")).font(.title3.bold())
                Spacer()
                Button(Localizer.string("action.refresh_windows"), action: onRefresh)
            }
            if !trusted {
                Text(Localizer.string("label.ax_not_granted"))
                    .font(.callout).foregroundStyle(.orange)
            } else if windows.isEmpty {
                Text("No eligible windows found.").foregroundStyle(.secondary)
            } else {
                List(windows) { win in
                    Toggle(isOn: Binding(
                        get: { selectedRefs.contains(win.windowRef) },
                        set: { _ in onToggle(win.windowRef) }
                    )) {
                        Text(win.displayLabel)
                    }
                }
                .frame(height: 240)
            }
            HStack {
                Spacer()
                Button(Localizer.string("action.done"), action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
