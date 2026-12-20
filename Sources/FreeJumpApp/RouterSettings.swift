import AppKit
import Foundation
import SwiftUI
import FreeJumpCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case agents, routers, permissions, macControl, general

    var id: Self { self }

    var labelKey: String {
        switch self {
        case .agents: return "settings.tab.agents"
        case .routers: return "settings.tab.routers"
        case .permissions: return "settings.tab.permissions"
        case .macControl: return "settings.tab.mac_control"
        case .general: return "settings.tab.general"
        }
    }

    var icon: String {
        switch self {
        case .agents: return "terminal"
        case .routers: return "network"
        case .permissions: return "lock.shield"
        case .macControl: return "macwindow"
        case .general: return "slider.horizontal.3"
        }
    }
}

/// 5-tab Settings window matching Figma `06`, `06a`, `06b`, `06c`, `06d` (860×560).
struct RouterSettingsView: View {
    @State private var tab: SettingsTab = .routers
    @State var profiles: [RouterProfileV2]
    @State private var selectedID: UUID?
    @State private var draft: RouterProfileV2
    @State private var secret = ""
    @State private var errorMessage: String?
    @State private var testResult: (ok: Bool, text: String)?
    @State private var testing = false

    let agents: [AgentDescriptor]
    let selectedAgentKind: AgentKind
    @State private var defaultPermissionMode: PermissionMode
    let workspaces: [URL]
    let accessibilityTrusted: Bool
    let credentials: any RouterCredentialStore

    @AppStorage("io.github.niko0xdev.freejump.appearance") private var appearanceRaw: String = FJAppearance.system.rawValue
    @AppStorage("io.github.niko0xdev.freejump.approval-expiry") private var approvalExpiry: Int = 30
    @AppStorage("io.github.niko0xdev.freejump.show-target-outline") private var showTargetOutline: Bool = true
    @AppStorage("io.github.niko0xdev.freejump.open-at-login") private var openAtLogin: Bool = false

    let onSelectDefaultAgent: (AgentKind) -> Void
    let onSelectDefaultPermissionMode: (PermissionMode) -> Void
    let onAddWorkspace: () -> Void
    let onRecheckAgents: () -> Void
    let onSave: ([RouterProfileV2], UUID?) -> Void
    let onClose: () -> Void

    init(
        initialTab: SettingsTab = .routers,
        profiles: [RouterProfileV2],
        selectedID: UUID?,
        agents: [AgentDescriptor],
        selectedAgentKind: AgentKind,
        defaultPermissionMode: PermissionMode = .ask,
        workspaces: [URL],
        accessibilityTrusted: Bool,
        credentials: any RouterCredentialStore = KeychainCredentialStore(),
        onSelectDefaultAgent: @escaping (AgentKind) -> Void,
        onSelectDefaultPermissionMode: @escaping (PermissionMode) -> Void = { _ in },
        onAddWorkspace: @escaping () -> Void,
        onRecheckAgents: @escaping () -> Void,
        onSave: @escaping ([RouterProfileV2], UUID?) -> Void,
        onClose: @escaping () -> Void
    ) {
        self._tab = State(initialValue: initialTab)
        self._profiles = State(initialValue: profiles)
        let active = profiles.first(where: { $0.id == selectedID }) ?? profiles.first ?? RouterProfileV2(
            name: "local-router",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:3456",
            model: "claude-sonnet-4-6",
            authMode: .bearer,
            permissionMode: defaultPermissionMode
        )
        self._selectedID = State(initialValue: profiles.contains(where: { $0.id == active.id }) ? active.id : nil)
        self._draft = State(initialValue: active)
        self.agents = agents
        self.selectedAgentKind = selectedAgentKind
        self._defaultPermissionMode = State(initialValue: defaultPermissionMode)
        self.workspaces = workspaces
        self.accessibilityTrusted = accessibilityTrusted
        self.credentials = credentials
        self.onSelectDefaultAgent = onSelectDefaultAgent
        self.onSelectDefaultPermissionMode = onSelectDefaultPermissionMode
        self.onAddWorkspace = onAddWorkspace
        self.onRecheckAgents = onRecheckAgents
        self.onSave = onSave
        self.onClose = onClose
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left sidebar (180pt, bgBody)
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
                    Button {
                        tab = item
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.icon)
                                .font(.system(size: 12))
                                .frame(width: 16)
                            Text(Localizer.string(item.labelKey))
                                .font(.system(size: 13, weight: tab == item ? .semibold : .regular))
                            Spacer()
                        }
                        .foregroundStyle(tab == item ? FJTheme.textPrimary : FJTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            tab == item ? FJTheme.bgHover : Color.clear,
                            in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
                Text("FreeJump 0.4.0 · Apache-2.0")
                    .font(.system(size: 10.5))
                    .foregroundStyle(FJTheme.textTertiary)
                    .padding(.horizontal, 10)
            }
            .padding(14)
            .frame(width: 190)
            .frame(maxHeight: .infinity)
            .background(FJTheme.bgBody)

            Divider()

            // Right detail pane (bgSurface)
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch tab {
                        case .agents: agentsPane
                        case .routers: routersPane
                        case .permissions: permissionsPane
                        case .macControl: macControlPane
                        case .general: generalPane
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()
                HStack {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12))
                            .foregroundStyle(FJTheme.statusError)
                    }
                    Spacer()
                    Button(Localizer.string("action.cancel"), action: onClose)
                        .buttonStyle(FJSecondaryButtonStyle())
                    Button(Localizer.string("action.save")) {
                        saveCurrent()
                    }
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
        .frame(width: 860, height: 560)
    }

    // MARK: - 06a Agents
    private var agentsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.agents"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)
            Text(Localizer.string("settings.agents.subtitle"))
                .font(.system(size: 13))
                .foregroundStyle(FJTheme.textSecondary)

            VStack(spacing: 8) {
                ForEach(AgentKind.allCases) { kind in
                    let desc = agents.first { $0.kind == kind }
                    let isDefault = kind == selectedAgentKind
                    let available = desc?.status == .available
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(kind.displayName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(FJTheme.textPrimary)
                                if isDefault {
                                    FJStatusBadge(text: Localizer.string("label.default"), tone: .neutral)
                                }
                                if !kind.defaultCapabilities.mcp {
                                    FJStatusBadge(text: "No MCP", tone: .warning)
                                }
                            }
                            Text(available ? (desc?.version ?? "installed") : Localizer.string("settings.agents.not_found"))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(available ? FJTheme.textSecondary : FJTheme.textTertiary)
                        }
                        Spacer()
                        if available && !isDefault {
                            Button(Localizer.string("action.set_default")) {
                                onSelectDefaultAgent(kind)
                            }
                            .buttonStyle(FJSecondaryButtonStyle())
                        }
                    }
                    .padding(12)
                    .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                            .strokeBorder(isDefault ? FJTheme.borderEmphasized : FJTheme.borderDefault, lineWidth: 1)
                    )
                }
            }

            HStack {
                Text(Localizer.string("settings.agents.footer"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textTertiary)
                Spacer()
                Button(Localizer.string("action.recheck"), action: onRecheckAgents)
                    .buttonStyle(FJSecondaryButtonStyle())
            }
        }
    }

    // MARK: - 06 Routers
    private var routersPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.routers"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.statusInfo)
                Text(Localizer.string("settings.routers.optional_note"))
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.textSecondary)
                Spacer()
            }
            .padding(10)
            .background(FJTheme.bgBody.opacity(0.65), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                    .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
            )

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(profiles) { item in
                        Button {
                            selectedID = item.id
                            draft = item
                            secret = ""
                            testResult = nil
                            errorMessage = nil
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    Text(item.protocolKind.displayName)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(FJTheme.textTertiary)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(
                                draft.id == item.id ? FJTheme.bgHover : Color.clear,
                                in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 6) {
                        Button(Localizer.string("action.add_profile")) {
                            let newProfile = RouterProfileV2(
                                name: "new-router",
                                protocolKind: .anthropicMessages,
                                baseURLString: "https://router.example.com",
                                model: "claude-sonnet-4-6",
                                authMode: .apiKey,
                                permissionMode: .ask
                            )
                            profiles.append(newProfile)
                            selectedID = newProfile.id
                            draft = newProfile
                            secret = ""
                            testResult = nil
                            errorMessage = nil
                        }
                        .buttonStyle(FJSecondaryButtonStyle())

                        if profiles.count > 0 {
                            Button(Localizer.string("action.delete")) {
                                let id = draft.id
                                credentials.remove(profileID: id)
                                profiles.removeAll { $0.id == id }
                                selectedID = profiles.first?.id
                                if let first = profiles.first { draft = first }
                            }
                            .buttonStyle(FJSecondaryButtonStyle())
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(width: 190)

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    labeledField(Localizer.string("label.field_name")) {
                        TextField("", text: $draft.name)
                            .textFieldStyle(.roundedBorder)
                    }
                    labeledField(Localizer.string("label.field_protocol")) {
                        VStack(alignment: .leading, spacing: 3) {
                            Picker("", selection: $draft.protocolKind) {
                                ForEach(RouterProtocol.allCases) { proto in
                                    Text(proto.displayName).tag(proto)
                                }
                            }
                            .labelsHidden()
                            Text(protocolHint(draft.protocolKind))
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textTertiary)
                        }
                    }
                    labeledField(Localizer.string("label.field_url")) {
                        VStack(alignment: .leading, spacing: 3) {
                            TextField("http://127.0.0.1:3456", text: $draft.baseURLString)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                            Text(Localizer.string("settings.routers.url_hint"))
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textTertiary)
                        }
                    }
                    labeledField(Localizer.string("label.field_model")) {
                        TextField("claude-sonnet-4-6", text: $draft.model)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    labeledField(Localizer.string("label.field_auth")) {
                        Picker("", selection: $draft.authMode) {
                            ForEach(RouterAuthMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()
                    }
                    if draft.authMode.requiresSecret {
                        labeledField(Localizer.string("label.field_token")) {
                            SecureField("••••••••••••", text: $secret)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    HStack(spacing: 10) {
                        Button(Localizer.string("action.check_reachability")) {
                            runConnectionTest()
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                        .disabled(testing)

                        if let testResult {
                            FJStatusBadge(
                                text: testResult.text,
                                tone: testResult.ok ? .success : .error,
                                showDot: true
                            )
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - 06b Permissions
    private var permissionsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.permissions"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)
            Text(Localizer.string("settings.permissions.subtitle"))
                .font(.system(size: 13))
                .foregroundStyle(FJTheme.textSecondary)

            VStack(spacing: 8) {
                ForEach(PermissionMode.allCases) { mode in
                    let selected = (selectedID == nil ? defaultPermissionMode : draft.permissionMode) == mode
                    Button {
                        draft.permissionMode = mode
                        defaultPermissionMode = mode
                        onSelectDefaultPermissionMode(mode)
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
                        .background(selected ? FJTheme.bgHover : FJTheme.bgBody.opacity(0.5), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                                .strokeBorder(selected ? FJTheme.borderEmphasized : FJTheme.borderDefault, lineWidth: selected ? 1.5 : 1)
                        )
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
                Button(Localizer.string("action.add_folder"), action: onAddWorkspace)
                    .buttonStyle(FJSecondaryButtonStyle())
            }
            ForEach(workspaces, id: \.path) { url in
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(FJTheme.textSecondary)
                    Text(url.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(FJTheme.textPrimary)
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

    // MARK: - 06c Mac control
    private var macControlPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.mac_control"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("settings.mac.accessibility"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(
                        accessibilityTrusted
                            ? Localizer.string("settings.mac.ax_granted")
                            : Localizer.string("settings.mac.ax_missing")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(accessibilityTrusted ? FJTheme.statusSuccess : FJTheme.textSecondary)
                }
                Spacer()
                if !accessibilityTrusted {
                    Button(Localizer.string("action.open_settings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }
            .padding(12)
            .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))

            Divider()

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

            Toggle(isOn: $showTargetOutline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("settings.mac.outline_title"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("settings.mac.outline_desc"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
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
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 06d General
    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.general"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            Toggle(Localizer.string("settings.general.open_at_login"), isOn: $openAtLogin)
                .font(.system(size: 13))

            HStack {
                Text(Localizer.string("settings.general.shortcut"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FJTheme.textPrimary)
                Spacer()
                Text("⌥ Space")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(FJTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(FJTheme.bgHover, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
                    )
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
        }
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FJTheme.textSecondary)
            content()
        }
    }

    private func protocolHint(_ proto: RouterProtocol) -> String {
        switch proto {
        case .anthropicMessages:
            return Localizer.string("settings.routers.hint_anthropic")
        case .openAIChatCompletions, .openAIResponses:
            return Localizer.string("settings.routers.hint_openai")
        }
    }

    private func permissionTitle(_ mode: PermissionMode) -> String {
        switch mode {
        case .readOnly: return Localizer.string("perm.read_only.title")
        case .ask: return Localizer.string("perm.ask.title")
        case .auto: return Localizer.string("perm.auto.title")
        }
    }

    private func permissionDesc(_ mode: PermissionMode) -> String {
        switch mode {
        case .readOnly: return Localizer.string("perm.read_only.desc")
        case .ask: return Localizer.string("perm.ask.desc")
        case .auto: return Localizer.string("perm.auto.desc")
        }
    }

    private func runConnectionTest() {
        testing = true
        testResult = nil
        let key = draft.authMode.requiresSecret
            ? (secret.isEmpty ? ((try? credentials.read(profileID: draft.id)) ?? "") : secret)
            : ""
        Task {
            let res = await DoctorChecker.checkRouterReachability(profile: draft, secret: key)
            switch res {
            case .reachable(_, let ms):
                testResult = (true, Localizer.format("doctor.connected_ms", ms))
            case .refused(let code, _):
                testResult = (false, "HTTP \(code)")
            case .unreachable:
                testResult = (false, Localizer.string("doctor.unreachable"))
            }
            testing = false
        }
    }

    private func saveCurrent() {
        // When not on Routers tab and no custom router profiles exist, just close (general/permissions already applied).
        if tab != .routers && profiles.isEmpty {
            onClose()
            return
        }
        do {
            try draft.validate(secret: secret.isEmpty ? nil : secret)
            if draft.authMode.requiresSecret {
                if !secret.isEmpty {
                    try credentials.write(secret, profileID: draft.id)
                } else if (try? credentials.read(profileID: draft.id)) == nil {
                    throw RouterProfileValidationError.missingSecret
                }
            } else {
                credentials.remove(profileID: draft.id)
            }
            if let idx = profiles.firstIndex(where: { $0.id == draft.id }) {
                profiles[idx] = draft
            } else {
                profiles.append(draft)
            }
            selectedID = draft.id
            secret = ""
            errorMessage = nil
            onSave(profiles, selectedID)
        } catch let error as RouterProfileValidationError {
            errorMessage = DoctorChecker.validationRemediation(error)
        } catch {
            errorMessage = "Could not store credential in macOS Keychain."
        }
    }
}
