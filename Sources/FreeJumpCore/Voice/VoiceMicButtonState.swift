import Foundation

/// Visual state for the composer microphone button across both the floating pill
/// and the expanded chat composer.
public enum VoiceMicButtonPhase: Equatable, Sendable {
    case idle
    case handsFreeStandby
    case starting
    case listening
    case transcribing
    case speaking
}

/// Pure presentation helpers for the Skydive-style composer microphone button
/// and its compact inline waveform meter.
public enum VoiceMicButtonPresentation {
    public static func phase(
        isStarting: Bool,
        isListening: Bool,
        isTranscribing: Bool,
        isSpeaking: Bool,
        handsFreeActive: Bool
    ) -> VoiceMicButtonPhase {
        if isListening { return .listening }
        if isTranscribing { return .transcribing }
        if isStarting { return .starting }
        if isSpeaking { return .speaking }
        if handsFreeActive { return .handsFreeStandby }
        return .idle
    }

    public static func meterBars(from levels: [Double], count: Int = 4) -> [Double] {
        guard count > 0 else { return [] }
        let tail: [Double]
        if levels.count >= count {
            tail = Array(levels.suffix(count))
        } else {
            tail = Array(repeating: 0.0, count: count - levels.count) + levels
        }

        let weights: [Double]
        if count == 4 {
            weights = [0.72, 1.0, 0.94, 0.68]
        } else if count == 1 {
            weights = [1.0]
        } else {
            let center = Double(count - 1) / 2.0
            weights = (0..<count).map { index in
                let distance = abs(Double(index) - center) / center
                return 1.0 - distance * 0.30
            }
        }

        return zip(tail, weights).map { value, weight in
            let clamped = max(0.0, min(1.0, value.isFinite ? value : 0.0))
            return max(0.15, min(1.0, 0.15 + clamped * 0.85 * weight))
        }
    }
}
