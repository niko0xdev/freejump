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

/// Compact 4-bar inline waveform shown inside the active composer mic button
/// (Skydive `GlassMicrophoneWaveform` style).
struct VoiceMiniWaveform: View {
    let levels: [CGFloat]
    var tint: Color = .white

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bars = VoiceMicButtonPresentation.meterBars(from: levels.map(Double.init), count: 4)
        HStack(alignment: .center, spacing: 1.5) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                Capsule()
                    .fill(tint)
                    .frame(width: 2, height: 3 + CGFloat(bar) * 10)
            }
        }
        .frame(height: 14)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: levels)
        .accessibilityHidden(true)
    }
}

private struct VoiceMicPulseRing: View {
    let size: CGFloat
    @State private var breathing = false

    var body: some View {
        Circle()
            .stroke(FJTheme.statusError.opacity(breathing ? 0.25 : 0.75), lineWidth: 1)
            .frame(width: size, height: size)
            .scaleEffect(breathing ? 1.08 : 1.0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true)) {
                    breathing = true
                }
            }
    }
}

/// The mic button in the composer (floating pill or expanded card):
/// idle mic, hands-free standby dot, starting/transcribing spinner,
/// active live waveform, or speaking indicator.
struct VoiceMicButton: View {
    enum Style { case pill, card }

    @ObservedObject var voice: VoiceController
    var style: Style = .card

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var side: CGFloat { style == .pill ? 26 : 28 }

    private var buttonPhase: VoiceMicButtonPhase {
        VoiceMicButtonPresentation.phase(
            isStarting: voice.isStarting,
            isListening: voice.phase == .listening,
            isTranscribing: voice.phase == .transcribing,
            isSpeaking: voice.phase == .speaking,
            handsFreeActive: voice.handsFreeActive
        )
    }

    private var helpText: String {
        switch buttonPhase {
        case .listening:
            return Localizer.string("voice.mic.stop")
        case .starting:
            return Localizer.string("voice.mic.cancel")
        case .transcribing:
            return Localizer.string("voice.status.transcribing")
        case .handsFreeStandby:
            return Localizer.format("voice.status.hands_free", voice.settings.wakePhrase)
        case .idle, .speaking:
            return Localizer.format("voice.mic.help", voice.settings.talkShortcut.displayString)
        }
    }

    private var accessibilityText: String {
        switch buttonPhase {
        case .listening:
            return Localizer.string("voice.mic.stop")
        case .starting:
            return Localizer.string("voice.mic.cancel")
        case .transcribing:
            return Localizer.string("voice.status.transcribing")
        case .idle, .handsFreeStandby, .speaking:
            return Localizer.string("voice.mic.start")
        }
    }

    var body: some View {
        Button {
            voice.toggleFromButton()
        } label: {
            iconContent
                .frame(width: side, height: side)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(buttonPhase == .transcribing)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: buttonPhase)
        .help(helpText)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var iconContent: some View {
        switch buttonPhase {
        case .listening:
            ZStack {
                if !reduceMotion {
                    VoiceMicPulseRing(size: side + 4)
                }
                Circle()
                    .fill(FJTheme.statusError)
                    .frame(width: side, height: side)
                VoiceMiniWaveform(levels: voice.levels, tint: .white)
            }
        case .starting, .transcribing:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.68)
                .frame(width: side, height: side)
                .background(FJTheme.bgHover, in: Circle())
        case .speaking:
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(FJTheme.accentDefault)
                .frame(width: side, height: side)
                .background(FJTheme.bgHover, in: Circle())
        case .handsFreeStandby:
            Image(systemName: "mic.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(FJTheme.statusLive)
                .frame(width: side, height: side)
                .background(isHovered ? FJTheme.bgHover : Color.clear, in: Circle())
                .overlay(
                    Circle().strokeBorder(style == .card ? FJTheme.borderDefault : Color.clear, lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(FJTheme.statusLive)
                        .frame(width: 5, height: 5)
                        .offset(x: -3, y: 3)
                }
        case .idle:
            Image(systemName: "mic")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? FJTheme.textPrimary : FJTheme.textSecondary)
                .frame(width: side, height: side)
                .background(isHovered ? FJTheme.bgHover : Color.clear, in: Circle())
                .overlay(
                    Circle().strokeBorder(style == .card ? FJTheme.borderDefault : Color.clear, lineWidth: 1)
                )
        }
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
                Text(
                    voice.triggeredByButton
                        ? Localizer.string("voice.status.listening_click")
                        : Localizer.format("voice.status.listening", voice.settings.talkShortcut.displayString)
                )
                Spacer(minLength: 4)
                Button {
                    voice.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textTertiary)
                        .fjHoverCircle(size: 20)
                }
                .buttonStyle(.plain)
                .help(Localizer.string("voice.action.cancel"))
                .accessibilityLabel(Localizer.string("voice.action.cancel"))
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
        .accessibilityElement(children: .contain)
    }
}

/// Frosted floating status pill docked below the composer pill while voice is
/// active, transcribing, speaking, hands-free, or showing a voice note.
struct VoiceFloatingStatusPill: View {
    @ObservedObject var voice: VoiceController

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VoiceStatusRow(voice: voice)
            .padding(.vertical, 6)
            .frame(width: 368)
            .background(
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(FJTheme.bgPopover.opacity(0.86))
                }
            )
            .overlay(shape.strokeBorder(FJTheme.borderDefault.opacity(0.8), lineWidth: 1))
            .overlay(shape.inset(by: 0.5).strokeBorder(FJTheme.borderHighlight, lineWidth: 0.5))
            .shadow(color: FJTheme.shadowSoft, radius: 10, x: 0, y: 4)
    }
}
