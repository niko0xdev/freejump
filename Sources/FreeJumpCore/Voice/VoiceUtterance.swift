import Foundation

/// Mono PCM16 (little-endian) helpers shared by push to talk, early
/// transcription, and hands-free listening. Audio is only ever held in
/// memory: nothing here writes it to disk or to a log.
public enum VoicePCM {
    /// The sample rate FreeJump records at.
    public static let sampleRate = 16_000
    /// Longest push to talk FreeJump transcribes. Past this the recording is
    /// dropped whole, so nothing of it is sent anywhere.
    public static let maxTalkSeconds: Double = 120
    /// Loudness windows used by every gate here.
    public static let windowMilliseconds = 30

    public static func samples(_ pcm: Data) -> [Int16] {
        let count = pcm.count / 2
        var out = [Int16](repeating: 0, count: count)
        _ = out.withUnsafeMutableBytes { pcm.copyBytes(to: $0, count: count * 2) }
        return out.map { Int16(littleEndian: $0) }
    }

    public static func data(_ samples: [Int16]) -> Data {
        var little = samples.map { $0.littleEndian }
        return Data(bytes: &little, count: little.count * 2)
    }

    public static func seconds(_ pcm: Data, rate: Int = sampleRate) -> Double {
        guard rate > 0 else { return 0 }
        return Double(pcm.count / 2) / Double(rate)
    }

    /// RMS level in dBFS; -120 for an empty or digitally silent window.
    public static func rmsDBFS<C: Collection>(_ samples: C) -> Double where C.Element == Int16 {
        guard !samples.isEmpty else { return -120 }
        var sum = 0.0
        for s in samples {
            let v = Double(s) / 32768.0
            sum += v * v
        }
        let rms = (sum / Double(samples.count)).squareRoot()
        guard rms > 0 else { return -120 }
        return max(-120, 20 * log10(rms))
    }

    /// Splits PCM into `windowMilliseconds` windows and returns each window's level.
    public static func windowLevels(_ pcm: Data, rate: Int = sampleRate) -> [Double] {
        let all = samples(pcm)
        let step = max(1, rate * windowMilliseconds / 1000)
        var levels: [Double] = []
        levels.reserveCapacity(all.count / step + 1)
        var i = 0
        while i < all.count {
            levels.append(rmsDBFS(all[i..<min(all.count, i + step)]))
            i += step
        }
        return levels
    }
}

/// What a recording asks for before anything is planned. Ideas follow
/// Freefall's push to talk (silence gate, noise tags, whole-utterance stop
/// words), written fresh for FreeJump.
public enum VoiceUtterance {
    /// Quieter than this in every window is digital or near silence, far
    /// below speech from any microphone (about -40 to -15 dBFS).
    public static let silenceDBFS = -55.0

    /// False for silence: such a recording is never transcribed or sent.
    public static func heardSpeech(_ pcm: Data, rate: Int = VoicePCM.sampleRate) -> Bool {
        VoicePCM.windowLevels(pcm, rate: rate).contains { $0 > silenceDBFS }
    }

    private static let tagPattern = try! NSRegularExpression(
        pattern: #"\[[^\]]*\]|\([^)]*\)|\*[^*]*\*|[♪♫]+"#
    )

    /// The spoken words only: drops the non-speech tags speech-to-text
    /// writes for noise ("[BLANK_AUDIO]", "(coughing)", "♪"). Returns "" when
    /// nothing but tags or punctuation is left.
    public static func cleanTranscript(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let stripped = tagPattern.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        let hasWord = stripped.unicodeScalars.contains {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }
        guard hasWord else { return "" }
        return stripped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Lower case, no punctuation except ' and -, no diacritics, single spaces.
    /// Vietnamese "đ" folds to "d" so "dừng" and "dung" compare equal.
    static func normalise(_ text: String) -> String {
        let folded = text
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        let mapped = folded.unicodeScalars.map { scalar -> String in
            if CharacterSet.punctuationCharacters.contains(scalar) && scalar != "'" && scalar != "-" {
                return " "
            }
            return String(scalar)
        }.joined()
        return mapped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " '-"))
    }

    static let politeWords: [String] = [
        "hey", "ok", "okay", "please", "freejump", "free jump",
        "lam on", "nhe", "nha", "di", "oi"
    ]

    /// Strips leading and trailing courtesy words ("hey FreeJump stop please").
    static func core(_ text: String) -> String {
        var words = normalise(cleanTranscript(text)).split(separator: " ").map(String.init)
        func dropLeading() -> Bool {
            for polite in politeWords {
                let parts = polite.split(separator: " ").map(String.init)
                if words.count > parts.count, Array(words.prefix(parts.count)) == parts {
                    words.removeFirst(parts.count)
                    return true
                }
            }
            return false
        }
        func dropTrailing() -> Bool {
            for polite in politeWords {
                let parts = polite.split(separator: " ").map(String.init)
                if words.count > parts.count, Array(words.suffix(parts.count)) == parts {
                    words.removeLast(parts.count)
                    return true
                }
            }
            return false
        }
        while dropLeading() {}
        while dropTrailing() {}
        return words.joined(separator: " ")
    }

    static let stopPhrases: Set<String> = [
        "stop", "cancel", "abort", "halt",
        "dung", "dung lai", "thoi", "huy", "huy bo", "ngung", "ngung lai"
    ]

    static let sendPhrases: Set<String> = [
        "send", "send it", "submit", "go",
        "gui", "gui di", "gui no", "chay", "chay di", "thuc hien"
    ]

    static let clearPhrases: Set<String> = [
        "clear", "clear it", "scratch that", "delete that",
        "xoa", "xoa het", "xoa di", "xoa no"
    ]

    /// True when the whole utterance is a stop word ("stop", "dừng lại").
    /// "stop the timer" stays a task.
    public static func isStop(_ text: String) -> Bool {
        matches(text, stopPhrases)
    }

    private static func matches(_ text: String, _ phrases: Set<String>) -> Bool {
        let s = core(text)
        if phrases.contains(s) { return true }
        // "stop, stop" / "dừng dừng"
        let parts = s.split(separator: " ").map(String.init)
        return (2...3).contains(parts.count) && Set(parts).count == 1 && phrases.contains(parts[0])
    }

    /// Keeps a message short enough for one line of the composer status.
    public static func fit(_ candidates: [String], limit: Int = 40) -> String {
        candidates.first { $0.count <= limit } ?? String((candidates.last ?? "").prefix(limit))
    }
}

/// What a finished utterance does. Voice only ever fills the composer, sends
/// what the user can already see, clears it, or stops the running turn: it
/// never answers an approval or a permission prompt.
public enum VoiceCommand: Equatable, Sendable {
    case stop
    case send
    case clear
    case dictate(String)
    case nothing

    /// - Parameter controlWords: when false (push to talk) only "stop" is a
    ///   command and everything else is dictation. Hands-free listening turns
    ///   on "send" and "clear" too, because the hands are not on the keyboard.
    public static func classify(_ transcript: String, controlWords: Bool) -> VoiceCommand {
        let text = VoiceUtterance.cleanTranscript(transcript)
        guard !text.isEmpty else { return .nothing }
        if VoiceUtterance.isStop(text) { return .stop }
        if controlWords {
            if VoiceUtterance.matchesSend(text) { return .send }
            if VoiceUtterance.matchesClear(text) { return .clear }
        }
        return .dictate(text)
    }
}

extension VoiceUtterance {
    static func matchesSend(_ text: String) -> Bool { matches(text, sendPhrases) }
    static func matchesClear(_ text: String) -> Bool { matches(text, clearPhrases) }

    /// Joins dictated text onto what is already in the composer.
    public static func append(_ dictated: String, to draft: String) -> String {
        let base = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return dictated }
        return base + " " + dictated
    }
}

/// Hands-free listening only acts on speech that starts with the wake phrase,
/// so a call, a video, or a colleague talking nearby is ignored.
public enum WakePhrase {
    public static let defaultPhrase = "FreeJump"

    /// The words after the wake phrase, or nil when the utterance does not
    /// start with it. An utterance that is only the wake phrase returns "".
    public static func strip(_ transcript: String, phrase: String = defaultPhrase) -> String? {
        let text = VoiceUtterance.cleanTranscript(transcript)
        let wake = VoiceUtterance.normalise(phrase)
        guard !wake.isEmpty else { return text }
        let variants: Set<String> = [wake, wake.replacingOccurrences(of: " ", with: ""), spaced(wake)]
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var leading = 0
        // Allow "hey"/"ok" before the wake phrase.
        if let first = words.first, ["hey", "ok", "okay", "oi", "ê"].contains(VoiceUtterance.normalise(first)) {
            leading = 1
        }
        for n in 1...3 where words.count >= leading + n {
            let candidate = VoiceUtterance.normalise(words[leading..<(leading + n)].joined(separator: " "))
            if variants.contains(candidate) || variants.contains(candidate.replacingOccurrences(of: " ", with: "")) {
                let rest = words.dropFirst(leading + n).joined(separator: " ")
                return rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,.:;!-"))
            }
        }
        return nil
    }

    private static func spaced(_ wake: String) -> String {
        // "freejump" -> "free jump"
        if wake == "freejump" { return "free jump" }
        return wake
    }
}

public struct VoiceEarlyDecision: Equatable, Sendable {
    public let addressedToAgent: Bool
    public let isStopWord: Bool
    public let looksLikeActionRequest: Bool
    public let cleanedText: String

    public init(
        addressedToAgent: Bool,
        isStopWord: Bool,
        looksLikeActionRequest: Bool,
        cleanedText: String
    ) {
        self.addressedToAgent = addressedToAgent
        self.isStopWord = isStopWord
        self.looksLikeActionRequest = looksLikeActionRequest
        self.cleanedText = cleanedText
    }
}

/// Evaluates partial/early transcripts while the user is still speaking.
/// Recognizes EN/VI stop words immediately and explicit file/site imperatives
/// (e.g. "Open report.pdf", "Mở github.com" — FreeFall PR #3487 / Issue #3486).
public enum VoiceEarlyClassifier {
    private static let actionVerbs: [String] = [
        "open ", "close ", "click ", "press ", "type ", "search ", "find ", "check ",
        "read ", "send ", "save ", "run ", "start ", "switch ", "focus ", "scroll ",
        "mo ", "dong ", "bam ", "nhan ", "go ", "tim ", "kiem tra ", "doc ", "gui ",
        "luu ", "chay ", "chuyen ", "cuon ", "xem "
    ]

    private static let fileOrDomainRegex = try! NSRegularExpression(
        pattern: #"(?i)\b[a-z0-9][a-z0-9_-]*\.(?:pdf|docx?|xlsx?|pptx?|txt|md|csv|png|jpe?g|zip|json|swift|py|js|ts|com|org|net|io|dev|ai|vn|app|co|gov|edu)\b"#
    )

    public static func evaluatePartial(
        _ transcript: String,
        wakePhrase: String = WakePhrase.defaultPhrase,
        handsFree: Bool,
        agentBusy: Bool
    ) -> VoiceEarlyDecision {
        let cleaned = VoiceUtterance.cleanTranscript(transcript)
        guard !cleaned.isEmpty else {
            return VoiceEarlyDecision(addressedToAgent: false, isStopWord: false, looksLikeActionRequest: false, cleanedText: "")
        }

        let stopWord = VoiceUtterance.isStop(cleaned)
        let wakeRest = WakePhrase.strip(cleaned, phrase: wakePhrase)
        let effective = wakeRest ?? cleaned
        let normalized = VoiceUtterance.normalise(effective)

        let nsRange = NSRange(effective.startIndex..<effective.endIndex, in: effective)
        let namesFileOrSite = fileOrDomainRegex.firstMatch(in: effective, range: nsRange) != nil
        let startsWithAction = actionVerbs.contains(where: { normalized.hasPrefix($0) })
        let looksLikeAction = startsWithAction || namesFileOrSite

        let addressed: Bool
        if stopWord && agentBusy {
            addressed = true
        } else if handsFree {
            addressed = (wakeRest != nil)
        } else {
            addressed = true
        }

        return VoiceEarlyDecision(
            addressedToAgent: addressed,
            isStopWord: stopWord,
            looksLikeActionRequest: looksLikeAction,
            cleanedText: effective
        )
    }
}
