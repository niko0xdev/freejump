import FreeJumpCore
import SwiftUI

/// Settings section exposing the v0.7.16 AutoCua-parity features:
/// - Fast / Quality agent execution mode
/// - Universal Web Search provider & Keychain API key
/// - Zero-exposure Keychain Credential Vault CRUD (never displays saved secret values)
/// - Resumable Saved Chats toggle & clear-all action
/// - Opt-in Telegram Remote Control bridge (Keychain bot token + one-time pairing code)
/// - Opt-in Agent Virtual Display (Beta)
struct AutoCuaParitySettingsSection: View {
    @ObservedObject var model: ChatWindowModel

    @State private var searchProvider: WebSearchProviderKind = WebSearchConfigStore.shared.selectedProvider
    @State private var searchAPIKey: String = ""
    @State private var searchKeySavedMessage: String?

    @State private var vaultEntries: [CredentialVaultEntry] = []
    @State private var newVaultID: String = ""
    @State private var newVaultLabel: String = ""
    @State private var newVaultDomain: String = ""
    @State private var newVaultField: String = "password"
    @State private var newVaultSecret: String = ""
    @State private var vaultMessage: String?

    @State private var savedChatsEnabled: Bool = ChatSessionPreferences.shared.isEnabled
    @State private var savedChatCount: Int = 0

    @State private var telegramEnabled: Bool = TelegramRemotePreferences.shared.config.isEnabled
    @State private var telegramBotToken: String = ""
    @State private var telegramOwnerChatID: Int64? = TelegramRemotePreferences.shared.config.ownerChatID
    @State private var telegramOwnerUsername: String? = TelegramRemotePreferences.shared.config.ownerUsername
    @State private var telegramPairingCode: String? = nil
    @State private var telegramHasToken: Bool = TelegramRemotePreferences.shared.hasBotToken()

    @State private var agentScreenEnabled: Bool = AgentScreenPreferences.shared.isEnabled
    @State private var agentScreenStatusText: String = "Stopped"

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Execution Mode (Fast / Quality)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Agent Mode (Fast / Quality)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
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
                    .frame(width: 170)
                }
                Text("Fast uses low effort and skips extra OCR for speed; Quality enables Set-of-Mark OCR fusion and deeper verification.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
            }

            Divider()

            // Universal Web Search
            VStack(alignment: .leading, spacing: 8) {
                Text("Universal Web Search")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Picker("Provider", selection: $searchProvider) {
                    ForEach(WebSearchProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: searchProvider) { _, newValue in
                    WebSearchConfigStore.shared.selectedProvider = newValue
                }
                if searchProvider == .brave || searchProvider == .tavily || searchProvider == .serper {
                    HStack(spacing: 6) {
                        SecureField("API key (stored in Keychain)", text: $searchAPIKey)
                            .textFieldStyle(FJTextFieldStyle())
                        Button("Save Key") {
                            WebSearchConfigStore.shared.saveAPIKey(searchAPIKey, for: searchProvider)
                            searchAPIKey = ""
                            searchKeySavedMessage = "Saved in Keychain."
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                    }
                    if let msg = searchKeySavedMessage {
                        Text(msg)
                            .font(.system(size: 11))
                            .foregroundStyle(FJTheme.statusSuccess)
                    }
                }
            }

            Divider()

            // Keychain Credential Vault
            VStack(alignment: .leading, spacing: 8) {
                Text("Credential Vault (Keychain)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text("Secrets stay in macOS Keychain and are never shown to the AI model. Filling always requires your explicit approval.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)

                ForEach(vaultEntries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(entry.label) (\(entry.id))")
                                .font(.system(size: 12, weight: .medium))
                            Text("\(entry.domainOrApp) · fields: \(entry.fields.joined(separator: ", "))")
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textSecondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                await CredentialVault.shared.deleteEntry(id: entry.id)
                                vaultEntries = await CredentialVault.shared.listEntries()
                            }
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                    }
                }

                HStack(spacing: 6) {
                    TextField("id (e.g. github)", text: $newVaultID).textFieldStyle(FJTextFieldStyle()).frame(width: 110)
                    TextField("Label", text: $newVaultLabel).textFieldStyle(FJTextFieldStyle()).frame(width: 110)
                    TextField("Domain / App", text: $newVaultDomain).textFieldStyle(FJTextFieldStyle())
                }
                HStack(spacing: 6) {
                    TextField("Field (password/pin)", text: $newVaultField).textFieldStyle(FJTextFieldStyle()).frame(width: 130)
                    SecureField("Secret value", text: $newVaultSecret).textFieldStyle(FJTextFieldStyle())
                    Button("Add") {
                        let id = newVaultID.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = newVaultLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        let domain = newVaultDomain.trimmingCharacters(in: .whitespacesAndNewlines)
                        let field = newVaultField.trimmingCharacters(in: .whitespacesAndNewlines)
                        let secret = newVaultSecret
                        guard !id.isEmpty, !field.isEmpty, !secret.isEmpty else {
                            vaultMessage = "ID, field, and secret are required."
                            return
                        }
                        Task {
                            do {
                                _ = try await CredentialVault.shared.upsertEntry(
                                    id: id,
                                    label: label.isEmpty ? id : label,
                                    domainOrApp: domain,
                                    fieldValues: [field: secret]
                                )
                                vaultEntries = await CredentialVault.shared.listEntries()
                                newVaultID = ""
                                newVaultLabel = ""
                                newVaultDomain = ""
                                newVaultSecret = ""
                                vaultMessage = "Saved in Keychain."
                            } catch {
                                vaultMessage = "Could not save vault entry: \(error)"
                            }
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                if let vaultMessage {
                    Text(vaultMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textSecondary)
                }
            }

            Divider()

            // Resumable Saved Chats
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Save resumable chats locally (redacted, 0600)", isOn: $savedChatsEnabled)
                        .font(.system(size: 13, weight: .medium))
                        .onChange(of: savedChatsEnabled) { _, val in
                            ChatSessionPreferences.shared.isEnabled = val
                        }
                    Spacer()
                    Text("\(savedChatCount) saved")
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                HStack(spacing: 8) {
                    Button("Open Saved Chats") {
                        Task {
                            let list = await ChatSessionStore.shared.listSummaries()
                            await MainActor.run {
                                model.savedChatSummaries = list
                                model.showSavedChatsSheet = true
                            }
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    Button("Clear All Saved Chats") {
                        Task {
                            await ChatSessionStore.shared.deleteAll()
                            savedChatCount = 0
                            await MainActor.run { model.savedChatSummaries = [] }
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Divider()

            // Telegram Remote Control
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Telegram Remote Control (Owner-only)", isOn: $telegramEnabled)
                    .font(.system(size: 13, weight: .medium))
                    .onChange(of: telegramEnabled) { _, enabled in
                        var cfg = TelegramRemotePreferences.shared.config
                        cfg.isEnabled = enabled
                        TelegramRemotePreferences.shared.config = cfg
                        Task {
                            if enabled {
                                let code = await TelegramRemoteBridge.shared.rotatePairingCode()
                                telegramPairingCode = code
                                await TelegramRemoteBridge.shared.startPollingIfConfigured()
                            } else {
                                await TelegramRemoteBridge.shared.stopPolling()
                            }
                        }
                    }
                Text("Bot token lives only in Keychain. Before pairing, only /pair <CODE> is accepted; after pairing, only the owner chat ID is obeyed.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)

                HStack(spacing: 6) {
                    SecureField(telegramHasToken ? "Bot token saved (enter to replace)" : "Telegram Bot Token", text: $telegramBotToken)
                        .textFieldStyle(FJTextFieldStyle())
                    Button("Save Token") {
                        TelegramRemotePreferences.shared.saveBotToken(telegramBotToken)
                        telegramHasToken = TelegramRemotePreferences.shared.hasBotToken()
                        telegramBotToken = ""
                        Task { await TelegramRemoteBridge.shared.startPollingIfConfigured() }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }

                HStack(spacing: 10) {
                    if let owner = telegramOwnerChatID {
                        Text("Paired owner: \(telegramOwnerUsername.map { "@\($0) " } ?? "")(\(owner))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.statusSuccess)
                    } else if let code = telegramPairingCode {
                        Text("Send: /pair \(code)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(FJTheme.accentDefault)
                    } else {
                        Text("Not paired yet.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FJTheme.textSecondary)
                    }
                    Spacer()
                    Button("Rotate Code") {
                        Task { telegramPairingCode = await TelegramRemoteBridge.shared.rotatePairingCode() }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    Button("Disconnect") {
                        Task {
                            await TelegramRemoteBridge.shared.disconnect()
                            telegramEnabled = false
                            telegramOwnerChatID = nil
                            telegramOwnerUsername = nil
                            telegramPairingCode = nil
                        }
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Divider()

            // Opt-in Agent Virtual Display (Beta)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("Agent Virtual Display (Beta)", isOn: $agentScreenEnabled)
                        .font(.system(size: 13, weight: .medium))
                        .onChange(of: agentScreenEnabled) { _, enabled in
                            AgentScreenPreferences.shared.isEnabled = enabled
                            Task {
                                if enabled {
                                    let st = await AgentScreenManager.shared.start(
                                        width: AgentScreenPreferences.shared.width,
                                        height: AgentScreenPreferences.shared.height
                                    )
                                    agentScreenStatusText = formatAgentScreenStatus(st)
                                } else {
                                    await AgentScreenManager.shared.stop()
                                    agentScreenStatusText = "Stopped"
                                }
                            }
                        }
                    Spacer()
                    Text(agentScreenStatusText)
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Text("Creates an optional virtual display via runtime CGVirtualDisplay lookup so background apps stay off your main screen. Off by default; falls back safely if unavailable.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
            }
        }
        .task {
            vaultEntries = await CredentialVault.shared.listEntries()
            savedChatCount = await ChatSessionStore.shared.listSummaries().count
            telegramPairingCode = await TelegramRemoteBridge.shared.currentPairingCode()
            agentScreenStatusText = formatAgentScreenStatus(await AgentScreenManager.shared.status())
        }
    }

    private func formatAgentScreenStatus(_ st: AgentScreenStatus) -> String {
        switch st {
        case .stopped: return "Stopped"
        case .running(let id, let w, let h): return "Running (\(w)×\(h), id \(id))"
        case .unavailable(let reason): return "Unavailable: \(reason)"
        }
    }
}
