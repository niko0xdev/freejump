import Foundation

/// Where push to talk turns speech into text.
public enum VoiceEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Apple's speech recognition on this Mac (default). Nothing is sent.
    case appleOnDevice = "apple"
    /// Bundled TinyASR models for English and Vietnamese.
    case tinyASR = "tinyasr"
    /// A Whisper server on this Mac (whisper.cpp, faster-whisper, …),
    /// loopback only.
    case localWhisper = "local-whisper"
    /// An OpenAI-compatible transcription service: OpenAI, Groq, or a router.
    case service = "service"

    public var id: Self { self }

    public var staysOnDevice: Bool { self != .service }
}

/// Whether to transcribe in the pause before the talk keys are released.
public enum EarlyTranscriptionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Only when speech stays on this Mac, where a discarded early run costs
    /// nothing but CPU.
    case auto
    /// For any engine; a service may be called twice for one request.
    case on
    case off

    public var id: Self { self }

    public func enabled(for engine: VoiceEngine) -> Bool {
        switch self {
        case .auto: return engine.staysOnDevice
        case .on: return true
        case .off: return false
        }
    }
}

/// A hold-to-talk key combination, in Carbon terms so it can be registered
/// as a global hotkey without Input Monitoring.
public struct TalkShortcut: Codable, Equatable, Hashable, Sendable {
    public static let command: UInt32 = 0x0100
    public static let shift: UInt32 = 0x0200
    public static let option: UInt32 = 0x0800
    public static let control: UInt32 = 0x1000

    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// ⌃⌥V: a key of its own, apart from the ⌥Space that opens the panel,
    /// and clear of the input source keys (⌃Space, ⌃⌥Space).
    public static let defaultTalk = TalkShortcut(keyCode: 9, modifiers: control | option)
    /// The panel hotkey, ⌥Space.
    public static let openPanel = TalkShortcut(keyCode: 49, modifiers: option)

    public enum Problem: Equatable, Sendable {
        case needsModifier
        case sameAsOpenPanel
        case reservedBySystem
    }

    /// Shortcuts macOS already uses: Spotlight, input sources, app switching,
    /// screenshots, Force Quit, lock screen, and the common editing keys.
    static let reserved: Set<TalkShortcut> = Set<TalkShortcut>([
        TalkShortcut(keyCode: 49, modifiers: command),                    // ⌘Space
        TalkShortcut(keyCode: 49, modifiers: control),                    // ⌃Space
        TalkShortcut(keyCode: 49, modifiers: control | option),           // ⌃⌥Space
        TalkShortcut(keyCode: 49, modifiers: option | command),           // ⌥⌘Space
        TalkShortcut(keyCode: 49, modifiers: control | command),          // ⌃⌘Space
        TalkShortcut(keyCode: 48, modifiers: command),                    // ⌘Tab
        TalkShortcut(keyCode: 48, modifiers: command | shift),            // ⇧⌘Tab
        TalkShortcut(keyCode: 50, modifiers: command),                    // ⌘`
        TalkShortcut(keyCode: 20, modifiers: command | shift),            // ⇧⌘3
        TalkShortcut(keyCode: 21, modifiers: command | shift),            // ⇧⌘4
        TalkShortcut(keyCode: 23, modifiers: command | shift),            // ⇧⌘5
        TalkShortcut(keyCode: 53, modifiers: option | command),           // ⌥⌘Esc
        TalkShortcut(keyCode: 12, modifiers: control | command),          // ⌃⌘Q
        TalkShortcut(keyCode: 3, modifiers: control | command),           // ⌃⌘F
        TalkShortcut(keyCode: 4, modifiers: option | command),            // ⌥⌘H
    ]).union([0, 1, 4, 6, 7, 8, 9, 12, 13, 15, 17, 31, 35, 45, 46].map {
        TalkShortcut(keyCode: $0, modifiers: command)                     // ⌘A, ⌘S, ⌘C, ⌘V, …
    })

    public var problem: Problem? {
        let meaningful = modifiers & (Self.command | Self.option | Self.control)
        if meaningful == 0 { return .needsModifier }
        if self == Self.openPanel { return .sameAsOpenPanel }
        if Self.reserved.contains(self) { return .reservedBySystem }
        return nil
    }

    public var displayString: String {
        var s = ""
        if modifiers & Self.control != 0 { s += "⌃" }
        if modifiers & Self.option != 0 { s += "⌥" }
        if modifiers & Self.shift != 0 { s += "⇧" }
        if modifiers & Self.command != 0 { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
            20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
            29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
            39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
            48: "Tab", 49: "Space", 50: "`", 53: "Esc", 36: "Return",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
            100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return names[code] ?? "Key \(code)"
    }
}

/// Everything the Voice settings tab stores. Secrets live in the Keychain,
/// never here.
public struct VoiceSettings: Codable, Equatable, Sendable {
    public var engine: VoiceEngine = .appleOnDevice
    /// BCP 47 tag ("vi-VN", "en-GB"); "" follows the Mac's language.
    public var language: String = ""
    public var talkShortcut: TalkShortcut = .defaultTalk
    /// Off: the transcript lands in the composer to read and edit first.
    public var sendAfterSpeaking: Bool = false
    public var earlyTranscription: EarlyTranscriptionMode = .auto
    /// When the chosen engine fails, try Apple's on-device speech.
    public var fallbackToApple: Bool = true
    public var serviceBaseURL: String = "https://api.openai.com/v1"
    public var serviceModel: String = "gpt-4o-mini-transcribe"
    public var localWhisperURL: String = "http://127.0.0.1:8080"
    public var localWhisperModel: String = "whisper-1"
    /// Read a short summary of each finished turn aloud, on this Mac.
    public var speakReplies: Bool = false
    /// Keep the microphone open and act on speech that starts with the wake phrase.
    public var handsFree: Bool = false
    public var wakePhrase: String = WakePhrase.defaultPhrase
    /// Opt-in full-duplex barge-in: speaking while TTS or a turn is active interrupts & steers.
    public var bargeInEnabled: Bool = false
    /// Optional realtime voice bridge provider (Preview).
    public var realtimeVoiceProvider: RealtimeVoiceProvider = .off

    public init() {}

    public static let defaultsKey = "io.github.niko0xdev.freejump.voice"
    /// Keychain account for the speech service key.
    public static let serviceCredentialID = UUID(uuidString: "00000000-0000-0000-0000-00000000F0CE")!

    private enum CodingKeys: String, CodingKey {
        case engine, language, talkShortcut, sendAfterSpeaking, earlyTranscription, fallbackToApple
        case serviceBaseURL, serviceModel, localWhisperURL, localWhisperModel
        case speakReplies, handsFree, wakePhrase, bargeInEnabled, realtimeVoiceProvider
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = VoiceSettings()
        engine = (try? c.decodeIfPresent(VoiceEngine.self, forKey: .engine)) ?? d.engine
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? d.language
        talkShortcut = (try? c.decodeIfPresent(TalkShortcut.self, forKey: .talkShortcut)) ?? d.talkShortcut
        sendAfterSpeaking = (try? c.decodeIfPresent(Bool.self, forKey: .sendAfterSpeaking)) ?? d.sendAfterSpeaking
        earlyTranscription = (try? c.decodeIfPresent(EarlyTranscriptionMode.self, forKey: .earlyTranscription)) ?? d.earlyTranscription
        fallbackToApple = (try? c.decodeIfPresent(Bool.self, forKey: .fallbackToApple)) ?? d.fallbackToApple
        serviceBaseURL = (try? c.decodeIfPresent(String.self, forKey: .serviceBaseURL)) ?? d.serviceBaseURL
        serviceModel = (try? c.decodeIfPresent(String.self, forKey: .serviceModel)) ?? d.serviceModel
        localWhisperURL = (try? c.decodeIfPresent(String.self, forKey: .localWhisperURL)) ?? d.localWhisperURL
        localWhisperModel = (try? c.decodeIfPresent(String.self, forKey: .localWhisperModel)) ?? d.localWhisperModel
        speakReplies = (try? c.decodeIfPresent(Bool.self, forKey: .speakReplies)) ?? d.speakReplies
        handsFree = (try? c.decodeIfPresent(Bool.self, forKey: .handsFree)) ?? d.handsFree
        wakePhrase = (try? c.decodeIfPresent(String.self, forKey: .wakePhrase)) ?? d.wakePhrase
        bargeInEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .bargeInEnabled)) ?? d.bargeInEnabled
        realtimeVoiceProvider = (try? c.decodeIfPresent(RealtimeVoiceProvider.self, forKey: .realtimeVoiceProvider)) ?? d.realtimeVoiceProvider
        if talkShortcut.problem != nil { talkShortcut = d.talkShortcut }
    }

    public static func load(from defaults: UserDefaults = .standard) -> VoiceSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let value = try? JSONDecoder().decode(VoiceSettings.self, from: data) else {
            return VoiceSettings()
        }
        return value
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    public var earlyTranscriptionEnabled: Bool {
        earlyTranscription.enabled(for: engine)
    }
}

/// A short, speakable summary of a finished turn: no code, links, tables, or
/// Markdown marks, at most a couple of sentences.
public enum SpokenSummary {
    public static func make(from markdown: String, limit: Int = 280) -> String? {
        var lines: [String] = []
        var inFence = false
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            if inFence || line.isEmpty { continue }
            if line.hasPrefix("|") || line.allSatisfy({ "-|: ".contains($0) }) { continue }
            lines.append(line)
        }
        var text = lines.joined(separator: " ")
        let rules: [(String, String)] = [
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),            // images
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),         // links keep their text
            (#"https?://\S+"#, ""),                    // bare URLs
            (#"`([^`]*)`"#, "$1"),                     // inline code
            (#"(^|\s)#{1,6}\s+"#, "$1"),               // headings
            (#"(^|\s)(?:[-*+]|\d+\.)\s+"#, "$1"),      // list markers
            (#"[*_~]{1,3}"#, ""),                      // emphasis
            (#"[✅⚠️❌🟢🔴]"#, ""),
            (#"\s+"#, " "),
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.count <= limit { return text }

        var out = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            let candidate = out + sentence
            if candidate.trimmingCharacters(in: .whitespaces).count > limit {
                stop = true
            } else {
                out = candidate
            }
        }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.isEmpty {
            let cut = text.prefix(limit)
            let end = cut.lastIndex(of: " ") ?? cut.endIndex
            out = String(cut[..<end]) + "…"
        }
        return out
    }
}
