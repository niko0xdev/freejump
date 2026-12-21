import Foundation

public enum RealtimeVoiceProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case geminiLive = "gemini-live"
    case openAIRealtime = "openai-realtime"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .geminiLive: return "Gemini Live (Preview)"
        case .openAIRealtime: return "OpenAI Realtime (Preview)"
        }
    }
}

/// Pure, testable local voice barge-in state machine over audio RMS level windows.
/// Requires sustained speech above `threshold` for `minOnsetMs` so speaker clicks or
/// short coughs do not falsely interrupt TTS or a running agent turn.
public struct VoiceBargeInDetector: Equatable, Sendable {
    public let threshold: Float
    public let minOnsetMs: Double
    public let cooldownMs: Double

    private var speechStartMs: Double?
    private var lastTriggeredMs: Double?

    public init(threshold: Float = 0.065, minOnsetMs: Double = 220, cooldownMs: Double = 1500) {
        self.threshold = threshold
        self.minOnsetMs = minOnsetMs
        self.cooldownMs = cooldownMs
    }

    public mutating func reset() {
        speechStartMs = nil
    }

    /// Returns `true` exactly once when sustained human speech onset is detected while active.
    public mutating func consume(level: Float, timestampMs: Double, isAgentActive: Bool) -> Bool {
        guard isAgentActive else {
            speechStartMs = nil
            return false
        }
        if let last = lastTriggeredMs, timestampMs - last < cooldownMs {
            return false
        }
        if level >= threshold {
            if let start = speechStartMs {
                if timestampMs - start >= minOnsetMs {
                    speechStartMs = nil
                    lastTriggeredMs = timestampMs
                    return true
                }
            } else {
                speechStartMs = timestampMs
            }
        } else {
            speechStartMs = nil
        }
        return false
    }
}
