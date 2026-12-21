import SwiftUI
import FreeJumpCore

/// Live microphone level bars.
struct VoiceWaveform: View {
    let levels: [CGFloat]
    var tint: Color = FJTheme.accentDefault

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(tint)
                    .frame(width: 2.5, height: 3 + level * 13)
            }
        }
        .frame(height: 16)
        .animation(.easeOut(duration: 0.08), value: levels)
        .accessibilityHidden(true)
    }
}

/// The mic button in the composer: click to talk, click again to finish.
struct VoiceMicButton: View {
    @ObservedObject var voice: VoiceController

    private var active: Bool { voice.phase == .listening }

    var body: some View {
        Button {
            voice.toggleFromButton()
        } label: {
            Image(systemName: active ? "mic.fill" : "mic")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(active ? FJTheme.accentOn : FJTheme.textSecondary)
                .frame(width: 24, height: 24)
                .background(active ? FJTheme.statusError : Color.clear, in: Circle())
                .overlay(Circle().strokeBorder(active ? Color.clear : FJTheme.borderDefault, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(voice.phase == .transcribing)
        .help(Localizer.format("voice.mic.help", voice.settings.talkShortcut.displayString))
        .accessibilityLabel(Localizer.string(active ? "voice.mic.stop" : "voice.mic.start"))
    }
}

/// One line under the composer while voice is in use: listening with a
/// waveform, transcribing, speaking, hands-free on, or a short note.
struct VoiceStatusRow: View {
    @ObservedObject var voice: VoiceController

    var isVisible: Bool {
        voice.phase != .idle || voice.note != nil || voice.handsFreeActive
    }

    var body: some View {
        HStack(spacing: 8) {
            switch voice.phase {
            case .listening:
                Circle().fill(FJTheme.statusError).frame(width: 6, height: 6)
                VoiceWaveform(levels: voice.levels)
                Text(Localizer.format("voice.status.listening", voice.settings.talkShortcut.displayString))
            case .transcribing:
                ProgressView().controlSize(.mini)
                Text(Localizer.string("voice.status.transcribing"))
            case .speaking:
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(FJTheme.accentDefault)
                Text(Localizer.string("voice.status.speaking"))
                Spacer(minLength: 4)
                Button(Localizer.string("voice.action.stop_speaking")) { voice.stopSpeaking() }
                    .buttonStyle(.plain)
                    .foregroundStyle(FJTheme.textPrimary)
            case .idle:
                if let note = voice.note {
                    Image(systemName: "info.circle").foregroundStyle(FJTheme.textTertiary)
                    Text(note)
                } else if voice.handsFreeActive {
                    Image(systemName: "ear").foregroundStyle(FJTheme.statusLive)
                    VoiceWaveform(levels: voice.levels, tint: FJTheme.textTertiary)
                    Text(Localizer.format("voice.status.hands_free", voice.settings.wakePhrase))
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(FJTheme.textSecondary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .accessibilityElement(children: .combine)
    }
}
