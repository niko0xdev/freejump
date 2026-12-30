import AppKit
import SwiftUI
import FreeJumpCore

/// Settings › Voice: talk shortcut, where speech becomes text, language,
/// what happens after speaking, spoken replies, and hands-free listening.
struct VoiceSettingsPane: View {
    @ObservedObject var model: ChatWindowModel
    @ObservedObject var voice: VoiceController

    @State private var recording = false
    @State private var shortcutProblem: String?
    @State private var keyMonitor: Any?
    @State private var serviceKey = ""
    @State private var keySaved = false
    @State private var keyError: String?
    @State private var appleAvailabilityKey: String?

    private static let languages: [(tag: String, key: String)] = [
        ("", "voice.language.system"),
        ("vi-VN", "voice.language.vi"),
        ("en-GB", "voice.language.en_gb"),
        ("en-US", "voice.language.en_us"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Localizer.string("settings.tab.voice"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)

            Text(Localizer.string("voice.settings.intro"))
                .font(.system(size: 12))
                .foregroundStyle(FJTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            shortcutRow
            permissionRows

            Divider()
            sectionTitle("voice.settings.engine_title")
            Picker("", selection: $voice.settings.engine) {
                Text(Localizer.string("voice.engine.apple")).tag(VoiceEngine.appleOnDevice)
                Text("TinyASR").tag(VoiceEngine.tinyASR)
                Text(Localizer.string("voice.engine.local_whisper")).tag(VoiceEngine.localWhisper)
                Text(Localizer.string("voice.engine.service")).tag(VoiceEngine.service)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            hint(engineHint)
            engineFields

            row("voice.settings.language") {
                Picker("", selection: $voice.settings.language) {
                    ForEach(Self.languages, id: \.tag) { item in
                        let key = item.tag.isEmpty && voice.settings.engine == .tinyASR
                            ? "voice.language.detect_en_vi" : item.key
                        Text(Localizer.string(key)).tag(item.tag)
                    }
                }
                .labelsHidden()
                .frame(width: 180)
            }

            if voice.settings.engine == .appleOnDevice, let appleAvailabilityKey {
                hint(Localizer.string(appleAvailabilityKey))
            }

            if voice.settings.engine != .appleOnDevice {
                Toggle(Localizer.string("voice.settings.fallback"), isOn: $voice.settings.fallbackToApple)
                    .font(.system(size: 13))
            }

            row("voice.settings.early") {
                Picker("", selection: $voice.settings.earlyTranscription) {
                    Text(Localizer.string("voice.early.auto")).tag(EarlyTranscriptionMode.auto)
                    Text(Localizer.string("voice.early.on")).tag(EarlyTranscriptionMode.on)
                    Text(Localizer.string("voice.early.off")).tag(EarlyTranscriptionMode.off)
                }
                .labelsHidden()
                .frame(width: 180)
            }

            Divider()
            sectionTitle("voice.settings.after_title")
            Toggle(Localizer.string("voice.settings.send_after"), isOn: $voice.settings.sendAfterSpeaking)
                .font(.system(size: 13))
            hint(Localizer.string("voice.settings.send_after_hint"))

            Toggle(Localizer.string("voice.settings.speak_replies"), isOn: $voice.settings.speakReplies)
                .font(.system(size: 13))
            hint(Localizer.string("voice.settings.speak_replies_hint"))
            HStack(spacing: 8) {
                Button("English") {
                    voice.speak("FreeJump is ready to read replies on this Mac.", previewLanguage: "en-US")
                }
                Button("Tiếng Việt") {
                    voice.speak("FreeJump sẵn sàng đọc câu trả lời trên máy Mac này.", previewLanguage: "vi-VN")
                }
            }
            .buttonStyle(FJSecondaryButtonStyle())
            .disabled(voice.isStarting || voice.phase == .listening || voice.phase == .transcribing)

            Toggle(Localizer.string("voice.settings.barge_in"), isOn: $voice.settings.bargeInEnabled)
                .font(.system(size: 13))
            hint(Localizer.string("voice.settings.barge_in_hint"))

            row("voice.settings.realtime") {
                Picker("", selection: $voice.settings.realtimeVoiceProvider) {
                    ForEach(RealtimeVoiceProvider.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
            }

            Divider()
            sectionTitle("voice.settings.hands_free_title")
            Toggle(Localizer.string("voice.settings.hands_free"), isOn: $voice.settings.handsFree)
                .font(.system(size: 13))
                .disabled(!voice.handsFreeAllowed)
            hint(voice.handsFreeAllowed
                 ? Localizer.format("voice.settings.hands_free_hint", voice.settings.wakePhrase)
                 : Localizer.string("voice.settings.hands_free_local_only"))
            if voice.settings.handsFree {
                row("voice.settings.wake_phrase") {
                    TextField("", text: $voice.settings.wakePhrase)
                        .textFieldStyle(FJTextFieldStyle())
                        .frame(width: 180)
                }
            }

            privacyNote
        }
        .task(id: voice.settings.language) {
            appleAvailabilityKey = nil
            let key = await AppleSpeechTranscriber.availabilityKey(language: voice.settings.language)
            if !Task.isCancelled { appleAvailabilityKey = key }
        }
        .onDisappear(perform: stopRecordingShortcut)
    }

    // MARK: - Shortcut

    private var shortcutRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("voice.settings.talk_shortcut") {
                Button {
                    recording ? stopRecordingShortcut() : startRecordingShortcut()
                } label: {
                    Text(recording ? Localizer.string("voice.settings.press_keys") : voice.settings.talkShortcut.displayString)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(FJTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(recording ? FJTheme.accentSoft : FJTheme.bgInput, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(recording ? FJTheme.accentDefault.opacity(0.6) : FJTheme.borderDefault, lineWidth: FJTheme.hairline))
                }
                .buttonStyle(.plain)
                .help(Localizer.string("voice.settings.change_shortcut"))
            }
            hint(Localizer.format("voice.settings.talk_shortcut_hint", voice.settings.talkShortcut.displayString))
            if let shortcutProblem {
                Text(shortcutProblem).font(.system(size: 11)).foregroundStyle(FJTheme.statusError)
            } else if !voice.shortcutRegistered {
                Text(Localizer.string("voice.shortcut.taken")).font(.system(size: 11)).foregroundStyle(FJTheme.statusError)
            }
        }
    }

    private func startRecordingShortcut() {
        recording = true
        shortcutProblem = nil
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecordingShortcut()
                return nil
            }
            var mods: UInt32 = 0
            let flags = event.modifierFlags
            if flags.contains(.command) { mods |= TalkShortcut.command }
            if flags.contains(.option) { mods |= TalkShortcut.option }
            if flags.contains(.control) { mods |= TalkShortcut.control }
            if flags.contains(.shift) { mods |= TalkShortcut.shift }
            let candidate = TalkShortcut(keyCode: UInt32(event.keyCode), modifiers: mods)
            switch candidate.problem {
            case .needsModifier:
                shortcutProblem = Localizer.string("voice.shortcut.needs_modifier")
            case .sameAsOpenPanel:
                shortcutProblem = Localizer.string("voice.shortcut.same_as_panel")
            case .reservedBySystem:
                shortcutProblem = Localizer.format("voice.shortcut.reserved", candidate.displayString)
            case nil:
                voice.settings.talkShortcut = candidate
                shortcutProblem = nil
                stopRecordingShortcut()
            }
            return nil
        }
    }

    private func stopRecordingShortcut() {
        recording = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    // MARK: - Permissions

    private var permissionRows: some View {
        let kinds: [MacPermissionKind] = [.microphone, .speechRecognition]
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(kinds) { kind in
                let granted = model.permissionStatuses.first { $0.kind == kind }?.isGranted ?? false
                HStack(spacing: 8) {
                    Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(granted ? FJTheme.statusSuccess : FJTheme.textTertiary)
                    Text(Localizer.string("mac_perm.\(kind.rawValue).title"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textPrimary)
                    Spacer()
                    if !granted {
                        Button(Localizer.string("voice.settings.allow")) {
                            Task { await model.requestPermission(kind) }
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                    }
                }
            }
        }
        .padding(10)
        .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
    }

    // MARK: - Engine

    private var engineHint: String {
        switch voice.settings.engine {
        case .appleOnDevice: return Localizer.string("voice.engine.apple_hint")
        case .tinyASR: return Localizer.string("voice.engine.tinyasr_hint")
        case .localWhisper: return Localizer.string("voice.engine.local_whisper_hint")
        case .service: return Localizer.string("voice.engine.service_hint")
        }
    }

    @ViewBuilder
    private var engineFields: some View {
        switch voice.settings.engine {
        case .appleOnDevice, .tinyASR:
            EmptyView()
        case .localWhisper:
            field("voice.settings.url", text: $voice.settings.localWhisperURL, placeholder: "http://127.0.0.1:8080")
            field("voice.settings.model", text: $voice.settings.localWhisperModel, placeholder: "whisper-1")
        case .service:
            field("voice.settings.url", text: $voice.settings.serviceBaseURL, placeholder: "https://api.openai.com/v1")
            field("voice.settings.model", text: $voice.settings.serviceModel, placeholder: "gpt-4o-mini-transcribe")
            row("voice.settings.key") {
                HStack(spacing: 6) {
                    SecureField(Localizer.string(keySaved ? "voice.settings.key_saved" : "voice.settings.key_placeholder"), text: $serviceKey)
                        .textFieldStyle(FJTextFieldStyle())
                        .frame(width: 180)
                    Button(Localizer.string("voice.settings.save_key")) { saveKey() }
                        .buttonStyle(FJSecondaryButtonStyle())
                        .disabled(serviceKey.isEmpty)
                }
            }
            if let keyError {
                Text(keyError).font(.system(size: 11)).foregroundStyle(FJTheme.statusError)
            }
            Color.clear.frame(height: 0).onAppear {
                keySaved = (try? KeychainCredentialStore().read(profileID: VoiceSettings.serviceCredentialID)) != nil
            }
        }
    }

    private func saveKey() {
        do {
            try KeychainCredentialStore().write(serviceKey.trimmingCharacters(in: .whitespacesAndNewlines), profileID: VoiceSettings.serviceCredentialID)
            serviceKey = ""
            keySaved = true
            keyError = nil
        } catch {
            keyError = Localizer.string("voice.settings.key_invalid")
        }
    }

    private var privacyNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Localizer.string("voice.settings.privacy_title"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FJTheme.textPrimary)
            Text(Localizer.string("voice.settings.privacy_body"))
                .font(.system(size: 12))
                .foregroundStyle(FJTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FJTheme.bgBody.opacity(0.6), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
    }

    // MARK: - Helpers

    private func sectionTitle(_ key: String) -> some View {
        Text(Localizer.string(key))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(FJTheme.textPrimary)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(FJTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row<Content: View>(_ key: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(Localizer.string(key))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FJTheme.textPrimary)
            Spacer()
            content()
        }
    }

    private func field(_ key: String, text: Binding<String>, placeholder: String) -> some View {
        row(key) {
            TextField(placeholder, text: text)
                .textFieldStyle(FJTextFieldStyle())
                .frame(width: 260)
        }
    }
}
