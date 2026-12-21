import Foundation

/// Energy voice activity detection with an adaptive noise floor and a
/// hangover. Fed one `VoicePCM.windowMilliseconds` window at a time; used by
/// hands-free listening to cut utterances out of an always-open microphone.
///
/// A steady sound below speech level (a fan close to the mic) is not silence
/// to an energy gate, so on its own it would keep an utterance open. Once the
/// sound after speech has stayed well under its loudest part, and steady, for
/// `noiseEscapeMilliseconds`, the utterance ends anyway.
public struct EnergyVAD: Sendable {
    public enum Event: Equatable, Sendable {
        case speechStarted
        /// The utterance's PCM, from a little before speech started to the
        /// end of the hangover.
        case speechEnded(Data)
    }

    public var speechMarginDB: Double = 12
    public var minimumSpeechDBFS: Double = -45
    public var hangoverMilliseconds: Int = 600
    public var minimumSpeechMilliseconds: Int = 240
    public var preRollMilliseconds: Int = 300
    public var maxUtteranceSeconds: Double = 30
    public var noiseEscapeMilliseconds: Int = 1_500
    public var noiseEscapeDB: Double = 10
    public var noiseSteadyDB: Double = 4

    public private(set) var noiseFloorDBFS: Double = -60
    public private(set) var inSpeech = false

    private var preRoll: [Data] = []
    private var utterance = Data()
    private var speechWindows = 0
    private var quietWindows = 0
    private var peakDBFS: Double = -120
    private var steadyWindows = 0
    private var steadyLevel: Double = -120
    private let rate: Int

    public init(rate: Int = VoicePCM.sampleRate) {
        self.rate = rate
    }

    private var windowMs: Int { VoicePCM.windowMilliseconds }

    /// Feeds one window; returns an event when speech starts or ends.
    public mutating func feed(_ window: Data) -> Event? {
        let level = VoicePCM.rmsDBFS(VoicePCM.samples(window))
        let threshold = max(minimumSpeechDBFS, noiseFloorDBFS + speechMarginDB)

        if !inSpeech {
            // Track the room while nobody talks: fall fast, rise slowly.
            noiseFloorDBFS = level < noiseFloorDBFS
                ? level
                : noiseFloorDBFS + 0.05 * (level - noiseFloorDBFS)
            preRoll.append(window)
            let keep = max(1, preRollMilliseconds / windowMs)
            if preRoll.count > keep { preRoll.removeFirst(preRoll.count - keep) }
            if level > threshold {
                speechWindows += 1
                if speechWindows * windowMs >= minimumSpeechMilliseconds {
                    inSpeech = true
                    utterance = preRoll.reduce(into: Data()) { $0.append($1) }
                    preRoll.removeAll()
                    quietWindows = 0
                    peakDBFS = level
                    steadyWindows = 0
                    return .speechStarted
                }
            } else {
                speechWindows = 0
            }
            return nil
        }

        utterance.append(window)
        peakDBFS = max(peakDBFS, level)
        if level > threshold {
            quietWindows = 0
        } else {
            quietWindows += 1
        }

        // Noise escape: steady sound well under the speech peak.
        if level < peakDBFS - noiseEscapeDB, abs(level - steadyLevel) <= noiseSteadyDB {
            steadyWindows += 1
        } else {
            steadyWindows = 0
            steadyLevel = level
        }

        let ended = quietWindows * windowMs >= hangoverMilliseconds
            || steadyWindows * windowMs >= noiseEscapeMilliseconds
            || VoicePCM.seconds(utterance, rate: rate) >= maxUtteranceSeconds
        guard ended else { return nil }
        let pcm = utterance
        reset()
        return .speechEnded(pcm)
    }

    public mutating func reset() {
        inSpeech = false
        utterance = Data()
        speechWindows = 0
        quietWindows = 0
        peakDBFS = -120
        steadyWindows = 0
        steadyLevel = -120
        preRoll.removeAll()
    }
}

/// Early transcription: people stop talking a few hundred milliseconds
/// before they let go of the talk keys. Once the speaker has been quiet for
/// `pauseMilliseconds` after speech, what was said so far can be transcribed
/// at once. If they then talk again, that early run is thrown away.
///
/// Talking again is judged more strictly than speech is found: any sound
/// more than `afterMarginDB` above the room, or above the silence gate,
/// drops the early run, so a quiet last word still counts.
public struct TrailingPauseTracker: Sendable {
    public enum Decision: Equatable, Sendable {
        case none
        /// Start transcribing the first `byteCount` bytes now.
        case startEarly(byteCount: Int)
        /// The speaker talked again: discard the early transcript.
        case invalidate
    }

    public var pauseMilliseconds: Int = 350
    public var afterMarginDB: Double = 6
    public var speechMarginDB: Double = 12

    private var floor: Double = -60
    private var heardSpeech = false
    private var quietWindows = 0
    private var lastSpeechEndByte = 0
    private var totalBytes = 0
    public private(set) var earlyByteCount: Int?

    public init() {}

    public mutating func feed(_ window: Data) -> Decision {
        let level = VoicePCM.rmsDBFS(VoicePCM.samples(window))
        totalBytes += window.count
        let speechThreshold = max(VoiceUtterance.silenceDBFS + 10, floor + speechMarginDB)
        let soundThreshold = min(VoiceUtterance.silenceDBFS, floor + afterMarginDB)

        if !heardSpeech {
            floor = level < floor ? level : floor + 0.05 * (level - floor)
            if level > speechThreshold {
                heardSpeech = true
                lastSpeechEndByte = totalBytes
            }
            return .none
        }

        if earlyByteCount != nil {
            if level > soundThreshold {
                earlyByteCount = nil
                quietWindows = 0
                lastSpeechEndByte = totalBytes
                return .invalidate
            }
            return .none
        }

        if level > speechThreshold {
            quietWindows = 0
            lastSpeechEndByte = totalBytes
            return .none
        }
        quietWindows += 1
        if quietWindows * VoicePCM.windowMilliseconds >= pauseMilliseconds {
            earlyByteCount = lastSpeechEndByte
            return .startEarly(byteCount: lastSpeechEndByte)
        }
        return .none
    }
}
