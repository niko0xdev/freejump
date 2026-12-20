import Foundation
import SwiftUI
import FreeJumpCore

struct RouterSettingsView: View {
    @State var profiles: [RouterProfileV2]
    @State private var selectedID: UUID?
    @State private var draft: RouterProfileV2
    @State private var secret = ""
    @State private var errorMessage: String?
    @State private var statusMessage: String?

    let credentials: any RouterCredentialStore
    let onSave: ([RouterProfileV2], UUID?) -> Void
    let onClose: () -> Void

    init(
        profiles: [RouterProfileV2],
        selectedID: UUID?,
        credentials: any RouterCredentialStore = KeychainCredentialStore(),
        onSave: @escaping ([RouterProfileV2], UUID?) -> Void,
        onClose: @escaping () -> Void
    ) {
        self._profiles = State(initialValue: profiles)
        let active = profiles.first(where: { $0.id == selectedID }) ?? profiles.first ?? RouterProfileV2(
            name: "Local Router",
            protocolKind: .openAIChatCompletions,
            baseURLString: "http://127.0.0.1:8080/v1",
            model: "local-model",
            authMode: .none,
            permissionMode: .ask
        )
        self._selectedID = State(initialValue: profiles.contains(where: { $0.id == active.id }) ? active.id : nil)
        self._draft = State(initialValue: active)
        self.credentials = credentials
        self.onSave = onSave
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("label.router_title")).font(.title2.bold())
            Text(Localizer.string("label.router_subtitle")).font(.callout).foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    List(selection: $selectedID) {
                        ForEach(profiles) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.body.weight(.medium))
                                Text(item.protocolKind.displayName).font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(Optional(item.id))
                        }
                    }
                    .frame(width: 190, height: 240)
                    .onChange(of: selectedID) { _, newID in
                        if let newID, let match = profiles.first(where: { $0.id == newID }) {
                            draft = match
                            secret = ""
                            errorMessage = nil
                            statusMessage = nil
                        }
                    }

                    HStack {
                        Button(Localizer.string("action.add_profile")) {
                            let newProfile = RouterProfileV2(
                                name: "New Router",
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
                            errorMessage = nil
                        }
                        Spacer()
                        if let id = selectedID {
                            Button(Localizer.string("action.delete"), role: .destructive) {
                                credentials.remove(profileID: id)
                                profiles.removeAll { $0.id == id }
                                selectedID = profiles.first?.id
                                if let first = profiles.first {
                                    draft = first
                                }
                            }
                        }
                    }
                }

                Form {
                    TextField(Localizer.string("label.field_name"), text: $draft.name)
                    Picker(Localizer.string("label.field_protocol"), selection: $draft.protocolKind) {
                        ForEach(RouterProtocol.allCases) { proto in
                            Text(proto.displayName).tag(proto)
                        }
                    }
                    TextField(Localizer.string("label.field_url"), text: $draft.baseURLString, prompt: Text("https://router.example.com"))
                    TextField(Localizer.string("label.field_model"), text: $draft.model)
                    Picker(Localizer.string("label.field_auth"), selection: $draft.authMode) {
                        ForEach(RouterAuthMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    if draft.authMode.requiresSecret {
                        SecureField(Localizer.string("label.field_token"), text: $secret)
                    }
                    Picker(Localizer.string("label.field_permission"), selection: $draft.permissionMode) {
                        ForEach(PermissionMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    TextField(
                        Localizer.string("label.field_timeout"),
                        value: $draft.limits.timeoutSeconds,
                        format: .number
                    )
                }
                .frame(minWidth: 320)
            }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
            } else if let statusMessage {
                Text(statusMessage).foregroundStyle(.secondary).font(.callout)
            }

            HStack {
                Spacer()
                Button(Localizer.string("action.cancel"), action: onClose)
                Button(Localizer.string("action.save")) {
                    saveCurrent()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 600)
    }

    private func saveCurrent() {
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
            statusMessage = Localizer.string("status.saved_profile")
            onSave(profiles, selectedID)
        } catch let error as RouterProfileValidationError {
            errorMessage = DoctorChecker.validationRemediation(error)
        } catch {
            errorMessage = "Could not store credential in macOS Keychain."
        }
    }
}
