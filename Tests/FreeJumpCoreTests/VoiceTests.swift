import Foundation
import Testing
@testable import FreeJumpCore

private func tone(dbfs: Double, ms: Int, rate: Int = VoicePCM.sampleRate) -> Data {
    let count = rate * ms / 1000
    let amplitude = pow(10, dbfs / 20) * 32767 * 2.0.squareRoot()
    let samples = (0..<count).map { i -> Int16 in
        Int16(clamping: Int(amplitude * sin(2 * .pi * 220 * Double(i) / Double(rate))))
    }
    return VoicePCM.data(samples)
}

private func windows(_ pcm: Data) -> [Data] {
    let step = VoicePCM.sampleRate * VoicePCM.windowMilliseconds / 1000 * 2
    return stride(from: 0, to: pcm.count, by: step).map { pcm.subdata(in: $0..<min(pcm.count, $0 + step)) }
}

@Suite("Voice utterance")
struct VoiceUtteranceTests {
    @Test("Silence is never transcribed, speech is")
    func silenceGate() {
        #expect(!VoiceUtterance.heardSpeech(Data(count: 32_000)))
        #expect(!VoiceUtterance.heardSpeech(tone(dbfs: -70, ms: 500)))
        #expect(VoiceUtterance.heardSpeech(tone(dbfs: -60, ms: 300) + tone(dbfs: -25, ms: 300)))
    }

    @Test("Level of a full-scale sine is about -3 dBFS")
    func rmsLevel() {
        let level = VoicePCM.rmsDBFS(VoicePCM.samples(tone(dbfs: -20, ms: 100)))
        #expect(abs(level - -20) < 0.5)
        #expect(VoicePCM.rmsDBFS([Int16]()) == -120)
    }

    @Test("Noise tags are dropped")
    func cleanTags() {
        #expect(VoiceUtterance.cleanTranscript("[BLANK_AUDIO]") == "")
        #expect(VoiceUtterance.cleanTranscript(" (coughing) ♪ ♪ ") == "")
        #expect(VoiceUtterance.cleanTranscript("Open  Safari [noise] please") == "Open Safari please")
        #expect(VoiceUtterance.cleanTranscript("...") == "")
    }

    @Test("Whole-utterance stop words in English and Vietnamese")
    func stopWords() {
        for text in ["stop", "Stop.", "stop, stop", "hey FreeJump stop please", "Dừng lại!", "thôi", "dừng đi", "Hủy"] {
            #expect(VoiceUtterance.isStop(text), "\(text)")
        }
        for text in ["stop the timer", "dừng nhạc Spotify", "open Notes", ""] {
            #expect(!VoiceUtterance.isStop(text), "\(text)")
        }
    }

    @Test("Commands: push to talk dictates, hands-free also sends and clears")
    func classify() {
        #expect(VoiceCommand.classify("[BLANK_AUDIO]", controlWords: false) == .nothing)
        #expect(VoiceCommand.classify("stop", controlWords: false) == .stop)
        #expect(VoiceCommand.classify("send", controlWords: false) == .dictate("send"))
        #expect(VoiceCommand.classify("Gửi đi", controlWords: true) == .send)
        #expect(VoiceCommand.classify("xoá hết", controlWords: true) == .clear)
        #expect(VoiceCommand.classify("send an email to the team", controlWords: true) == .dictate("send an email to the team"))
    }

    @Test("Dictation appends to the draft with one space")
    func appendDraft() {
        #expect(VoiceUtterance.append("open Notes", to: "") == "open Notes")
        #expect(VoiceUtterance.append("then search", to: "open Notes  \n") == "open Notes then search")
    }

    @Test("Messages fit one status line")
    func fit() {
        #expect(VoiceUtterance.fit(["a very long message that does not fit in forty", "short"]) == "short")
        #expect(VoiceUtterance.fit([String(repeating: "x", count: 50)]).count == 40)
        for error: SpeechToTextError in [.missingKey, .unauthorised, .http(503), .tooLong(seconds: 130), .permissionDenied] {
            #expect(error.shortMessage.count <= 40, "\(error)")
        }
    }

    @Test("Wake phrase gates hands-free speech")
    func wakePhrase() {
        #expect(WakePhrase.strip("FreeJump, open Safari") == "open Safari")
        #expect(WakePhrase.strip("hey free jump open Notes") == "open Notes")
        #expect(WakePhrase.strip("freejump") == "")
        #expect(WakePhrase.strip("open Safari") == nil)
        #expect(WakePhrase.strip("Máy tính ơi mở Safari", phrase: "máy tính ơi") == "mở Safari")
    }
}

@Suite("Voice activity")
struct VoiceActivityTests {
    @Test("VAD finds one utterance between silences and ends it after the hangover")
    func vadUtterance() {
        var vad = EnergyVAD()
        let audio = tone(dbfs: -70, ms: 600) + tone(dbfs: -25, ms: 900) + tone(dbfs: -70, ms: 900)
        var events: [EnergyVAD.Event] = []
        for w in windows(audio) {
            if let e = vad.feed(w) { events.append(e) }
        }
        #expect(events.count == 2)
        #expect(events.first == .speechStarted)
        if case .speechEnded(let pcm)? = events.last {
            #expect(VoicePCM.seconds(pcm) > 0.9)
            #expect(VoicePCM.seconds(pcm) < 2.0)
        } else {
            Issue.record("no end event")
        }
    }

    @Test("A short click is not speech")
    func vadIgnoresClick() {
        var vad = EnergyVAD()
        let audio = tone(dbfs: -70, ms: 300) + tone(dbfs: -20, ms: 60) + tone(dbfs: -70, ms: 900)
        #expect(windows(audio).compactMap { vad.feed($0) }.isEmpty)
    }

    @Test("Steady fan noise after speech still ends the utterance")
    func vadNoiseEscape() {
        var vad = EnergyVAD()
        let audio = tone(dbfs: -70, ms: 300) + tone(dbfs: -20, ms: 600) + tone(dbfs: -38, ms: 2_500)
        let ended = windows(audio).compactMap { vad.feed($0) }.contains {
            if case .speechEnded = $0 { return true }
            return false
        }
        #expect(ended)
    }

    @Test("Early transcription starts in the pause and is dropped if speech resumes")
    func trailingPause() {
        var tracker = TrailingPauseTracker()
        var decisions: [TrailingPauseTracker.Decision] = []
        let audio = tone(dbfs: -70, ms: 300) + tone(dbfs: -25, ms: 600) + tone(dbfs: -70, ms: 450)
        for w in windows(audio) {
            let d = tracker.feed(w)
            if d != .none { decisions.append(d) }
        }
        #expect(decisions.count == 1)
        guard case .startEarly(let bytes)? = decisions.first else {
            Issue.record("no early start")
            return
        }
        #expect(bytes > 0 && bytes < audio.count)
        let resumed = windows(tone(dbfs: -30, ms: 90)).map { tracker.feed($0) }
        #expect(resumed.contains(.invalidate))
        #expect(tracker.earlyByteCount == nil)
    }
}

@Suite("Speech to text")
struct SpeechToTextTests {
    @Test("Endpoint accepts a base with or without a version")
    func endpoints() throws {
        #expect(try OpenAICompatibleTranscriber.endpoint(for: "https://api.openai.com/v1").absoluteString == "https://api.openai.com/v1/audio/transcriptions")
        #expect(try OpenAICompatibleTranscriber.endpoint(for: "https://api.groq.com/openai/v1/").absoluteString == "https://api.groq.com/openai/v1/audio/transcriptions")
        #expect(try OpenAICompatibleTranscriber.endpoint(for: "http://127.0.0.1:8080").absoluteString == "http://127.0.0.1:8080/v1/audio/transcriptions")
        #expect(try OpenAICompatibleTranscriber.endpoint(for: "https://r.example/v1/audio/transcriptions").absoluteString == "https://r.example/v1/audio/transcriptions")
        #expect(throws: SpeechToTextError.invalidURL) { try OpenAICompatibleTranscriber.endpoint(for: "ftp://x") }
        #expect(throws: SpeechToTextError.invalidURL) { try OpenAICompatibleTranscriber.endpoint(for: "https://user:pw@x.example/v1") }
    }

    @Test("Speech services require a key and HTTPS outside loopback")
    func transportRules() throws {
        let pcm = tone(dbfs: -20, ms: 100)
        #expect(throws: SpeechToTextError.insecureURL) {
            try OpenAICompatibleTranscriber(baseURLString: "http://api.example/v1", model: "m", apiKey: "k").makeRequest(pcm: pcm, sampleRate: 16_000, language: "")
        }
        #expect(throws: SpeechToTextError.missingKey) {
            try OpenAICompatibleTranscriber(baseURLString: "https://api.example/v1", model: "m", apiKey: " ").makeRequest(pcm: pcm, sampleRate: 16_000, language: "")
        }
        let localService = OpenAICompatibleTranscriber(baseURLString: "http://localhost:8080", model: "", apiKey: "k")
        let request = try localService.makeRequest(pcm: pcm, sampleRate: 16_000, language: "", boundary: "B")
        #expect(request.url?.path == "/v1/audio/transcriptions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("name=\"model\"\r\n\r\n\(VoiceSettings().serviceModel)"))
        #expect(!body.contains("name=\"language\""))
    }

    @Test("Request is multipart WAV with model, language, and bearer key")
    func requestShape() throws {
        let pcm = tone(dbfs: -20, ms: 100)
        let t = OpenAICompatibleTranscriber(baseURLString: "https://api.example/v1", model: "gpt-4o-mini-transcribe", apiKey: "sk-test")
        let request = try t.makeRequest(pcm: pcm, sampleRate: 16_000, language: "vi-VN", boundary: "B")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("name=\"model\"\r\n\r\ngpt-4o-mini-transcribe"))
        #expect(body.contains("name=\"language\"\r\n\r\nvi\r\n"))
        #expect(body.contains("filename=\"speech.wav\""))
        #expect(body.contains("RIFF"))
        #expect(body.hasSuffix("--B--\r\n"))
        #expect(PCMWave.wav(pcm: pcm, sampleRate: 16_000).count == 44 + pcm.count)
    }

    @Test("HTTP results map to text or short errors")
    func responses() async throws {
        let ok = OpenAICompatibleTranscriber(baseURLString: "https://api.example/v1", model: "m", apiKey: "k") { req in
            (Data(#"{"text":" mở Safari "}"#.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(try await ok.transcribe(pcm: Data(count: 320), sampleRate: 16_000, language: "") == " mở Safari ")

        let denied = OpenAICompatibleTranscriber(baseURLString: "https://api.example/v1", model: "m", apiKey: "k") { req in
            (Data(), HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: SpeechToTextError.unauthorised) { try await denied.transcribe(pcm: Data(count: 320), sampleRate: 16_000, language: "") }

        let down = OpenAICompatibleTranscriber(baseURLString: "https://api.example/v1", model: "m", apiKey: "k") { _ in
            throw URLError(.cannotConnectToHost)
        }
        await #expect(throws: SpeechToTextError.unreachable) { try await down.transcribe(pcm: Data(count: 320), sampleRate: 16_000, language: "") }
    }

    struct Stub: SpeechTranscribing {
        let label: String
        let staysOnDevice: Bool
        let result: Result<String, SpeechToTextError>
        func transcribe(pcm: Data, sampleRate: Int, language: String) async throws -> String {
            try result.get()
        }
    }

    @Test("A cancelled speech request does not launch fallback transcription")
    func cancelledSpeechDoesNotFallback() async {
        let cancelled = OpenAICompatibleTranscriber(
            baseURLString: "https://api.example/v1", model: "m", apiKey: "k"
        ) { _ in
            throw URLError(.cancelled)
        }
        let chain = FallbackTranscriber([
            cancelled,
            Stub(label: "fallback", staysOnDevice: true, result: .success("unexpected output")),
        ])
        await #expect(throws: CancellationError.self) {
            try await chain.transcribe(pcm: Data(), sampleRate: 16_000, language: "vi-VN")
        }
    }

    @Test("Fallback tries the next engine and reports the first error")
    func fallback() async throws {
        final class Box: @unchecked Sendable { var label: String? }
        let box = Box()
        let chain = FallbackTranscriber([
            Stub(label: "service", staysOnDevice: false, result: .failure(.missingKey)),
            Stub(label: "apple", staysOnDevice: true, result: .success("ok")),
        ]) { label, _ in box.label = label }
        #expect(try await chain.transcribe(pcm: Data(), sampleRate: 16_000, language: "") == "ok")
        #expect(box.label == "apple")
        #expect(!chain.staysOnDevice)

        let failing = FallbackTranscriber([
            Stub(label: "a", staysOnDevice: true, result: .failure(.http(500))),
            Stub(label: "b", staysOnDevice: true, result: .failure(.permissionDenied)),
        ])
        await #expect(throws: SpeechToTextError.http(500)) { try await failing.transcribe(pcm: Data(), sampleRate: 16_000, language: "") }
    }
}

@Suite("Voice settings")
struct VoiceSettingsTests {
    @Test("Defaults keep speech on this Mac and review before sending")
    func defaults() {
        let s = VoiceSettings()
        #expect(s.engine == .appleOnDevice)
        #expect(!s.sendAfterSpeaking)
        #expect(!s.speakReplies)
        #expect(!s.handsFree)
        #expect(s.earlyTranscriptionEnabled)
        var cloud = s
        cloud.engine = .service
        #expect(!cloud.earlyTranscriptionEnabled)
        cloud.earlyTranscription = .on
        #expect(cloud.earlyTranscriptionEnabled)
    }

    @Test("Talk shortcut is its own key, clear of system shortcuts")
    func shortcut() {
        #expect(TalkShortcut.defaultTalk.problem == nil)
        #expect(TalkShortcut.defaultTalk.displayString == "⌃⌥V")
        #expect(TalkShortcut.openPanel.problem == .sameAsOpenPanel)
        #expect(TalkShortcut(keyCode: 49, modifiers: TalkShortcut.control).problem == .reservedBySystem)
        #expect(TalkShortcut(keyCode: 9, modifiers: TalkShortcut.command).problem == .reservedBySystem)
        #expect(TalkShortcut(keyCode: 9, modifiers: TalkShortcut.shift).problem == .needsModifier)
        #expect(TalkShortcut(keyCode: 122, modifiers: TalkShortcut.option).displayString == "⌥F1")
    }

    @Test("Settings round-trip and recover from a bad shortcut")
    func roundTrip() throws {
        let suite = "voice-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var s = VoiceSettings()
        s.engine = .tinyASR
        s.language = "vi-VN"
        s.speakReplies = true
        s.save(to: defaults)
        #expect(VoiceSettings.load(from: defaults) == s)

        let broken = #"{"engine":"service","talkShortcut":{"keyCode":49,"modifiers":2048}}"#
        defaults.set(Data(broken.utf8), forKey: VoiceSettings.defaultsKey)
        let loaded = VoiceSettings.load(from: defaults)
        #expect(loaded.engine == .service)
        #expect(loaded.talkShortcut == .defaultTalk)
        #expect(speechLanguageCode("pt_BR") == "pt")
    }

    @Test("Spoken summary drops code, links, and Markdown")
    func spokenSummary() {
        let md = """
        ## Done
        I opened **Safari** and searched for [FreeJump](https://example.com).

        ```swift
        print("hidden")
        ```
        | a | b |
        |---|---|
        - Visit https://example.com/x for more.
        """
        let s = SpokenSummary.make(from: md)
        #expect(s == "Done I opened Safari and searched for FreeJump. Visit for more.")
        #expect(SpokenSummary.make(from: "```\ncode\n```") == nil)
        let long = String(repeating: "This sentence is quite long indeed. ", count: 20)
        #expect((SpokenSummary.make(from: long)?.count ?? 999) <= 280)
    }
}

@Suite("Voice mic button presentation")
struct VoiceMicButtonPresentationTests {
    @Test("Phase precedence covers all 6 states")
    func phasePrecedence() {
        #expect(VoiceMicButtonPresentation.phase(isStarting: false, isListening: false, isTranscribing: false, isSpeaking: false, handsFreeActive: false) == .idle)
        #expect(VoiceMicButtonPresentation.phase(isStarting: false, isListening: false, isTranscribing: false, isSpeaking: false, handsFreeActive: true) == .handsFreeStandby)
        #expect(VoiceMicButtonPresentation.phase(isStarting: false, isListening: false, isTranscribing: false, isSpeaking: true, handsFreeActive: true) == .speaking)
        #expect(VoiceMicButtonPresentation.phase(isStarting: true, isListening: false, isTranscribing: false, isSpeaking: true, handsFreeActive: true) == .starting)
        #expect(VoiceMicButtonPresentation.phase(isStarting: true, isListening: false, isTranscribing: true, isSpeaking: true, handsFreeActive: true) == .transcribing)
        #expect(VoiceMicButtonPresentation.phase(isStarting: true, isListening: true, isTranscribing: true, isSpeaking: true, handsFreeActive: true) == .listening)
    }

    @Test("Meter bars pad, emphasize center, and clamp to 0.15...1.0")
    func meterBars() {
        #expect(VoiceMicButtonPresentation.meterBars(from: [0.5, 0.8], count: 0).isEmpty)

        let empty = VoiceMicButtonPresentation.meterBars(from: [], count: 4)
        #expect(empty.count == 4)
        #expect(empty.allSatisfy { $0 >= 0.15 && $0 <= 1.0 })

        let flat = VoiceMicButtonPresentation.meterBars(from: [0.8, 0.8, 0.8, 0.8], count: 4)
        #expect(flat[1] > flat[0])
        #expect(flat[2] > flat[3])
        #expect(flat.allSatisfy { $0 >= 0.15 && $0 <= 1.0 })

        let short = VoiceMicButtonPresentation.meterBars(from: [1.0], count: 4)
        #expect(short.count == 4)
        #expect(short[0] == 0.15)
        #expect(short[3] > short[0])

        let extreme = VoiceMicButtonPresentation.meterBars(from: [-5.0, .nan, .infinity, 3.0], count: 4)
        #expect(extreme.allSatisfy { $0 >= 0.15 && $0 <= 1.0 })
        #expect(extreme[0] == 0.15)
        #expect(extreme[1] == 0.15)
        #expect(extreme[2] == 0.15)
    }
}

@Test func bilingualSpokenReplyUsesTheMatchingLocale() {
    let english = "The requested report is ready and the window is open."
    let vietnamese = "Tôi đã mở cửa sổ cài đặt và tìm thấy tùy chọn giọng nói."
    #expect(SpokenReplyLanguage.preferredTags(for: english, fallback: "en-GB").first == "en-GB")
    #expect(SpokenReplyLanguage.preferredTags(for: vietnamese, fallback: "en-US").first == "vi-VN")
    #expect(SpokenReplyLanguage.preferredTags(for: english, fallback: "vi-VN").first == "en-US")
    #expect(SpokenReplyLanguage.preferredTags(for: "OK", fallback: "vi-VN").first == "vi-VN")
}

@Test("Legacy local Whisper settings migrate to offline TinyASR")
func legacyWhisperMigrates() throws {
    let previous = Data("""
        {"engine":"local-whisper","language":"vi-VN","earlyTranscription":"off","fallbackToApple":false,
         "serviceModel":"custom-transcriber","localWhisperURL":"http://localhost:8080/inference",
         "localWhisperModel":"old-local-model"}
        """.utf8)
    let settings = try JSONDecoder().decode(VoiceSettings.self, from: previous)
    #expect(settings.engine == .tinyASR && settings.engine.staysOnDevice)
    #expect(settings.language == "vi-VN")
    #expect(settings.earlyTranscription == .off && !settings.fallbackToApple)
    #expect(settings.serviceModel == "custom-transcriber")
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any]
    #expect(encoded?["engine"] as? String == "tinyasr")
    #expect(encoded?["localWhisperURL"] == nil && encoded?["localWhisperModel"] == nil)
}

@Suite("Bundled TinyASR")
struct TinyASRTests {
    @Test("TinyASR is opt-in and stays on device")
    func settings() throws {
        #expect(VoiceSettings().engine == .appleOnDevice)
        let decoded = try JSONDecoder().decode(VoiceSettings.self, from: Data(#"{"engine":"tinyasr"}"#.utf8))
        #expect(decoded.engine == .tinyASR)
        #expect(decoded.earlyTranscriptionEnabled)
        #expect(TinyASRTranscriber().staysOnDevice)
    }

    @Test("Unsupported language and invalid recording inputs fail before loading models")
    func invalidInput() async throws {
        let transcriber = TinyASRTranscriber()
        await #expect(throws: SpeechToTextError.unsupportedLanguage("fr-FR")) {
            try await transcriber.transcribe(pcm: Data(), sampleRate: 16_000, language: "fr-FR")
        }
        await #expect(throws: SpeechToTextError.badResponse) {
            try await transcriber.transcribe(pcm: Data(count: 1), sampleRate: 16_000, language: "vi-VN")
        }
        await #expect(throws: SpeechToTextError.tooLong(seconds: 121)) {
            try await transcriber.transcribe(pcm: Data(count: 120 * 32_000 + 2), sampleRate: 16_000, language: "en-US")
        }
        #expect(try await transcriber.transcribe(pcm: Data(), sampleRate: 16_000, language: "en-GB") == "")
    }

    @Test("Packaged TinyASR detects English and Vietnamese and ignores silence",
          .enabled(if: ProcessInfo.processInfo.environment["FREEJUMP_TINYASR_TEST_BUNDLE"] != nil))
    func packagedSpeech() async throws {
        let env = ProcessInfo.processInfo.environment
        let bundlePath = try #require(env["FREEJUMP_TINYASR_TEST_BUNDLE"])
        let bundle = try #require(Bundle(path: bundlePath))
        let fixtures = URL(fileURLWithPath: try #require(env["FREEJUMP_TINYASR_TEST_PCM"]))
        let transcriber = TinyASRTranscriber(bundle: bundle)
        let english = try Data(contentsOf: fixtures.appendingPathComponent("en.pcm"))
        let vietnamese = try Data(contentsOf: fixtures.appendingPathComponent("vi.pcm"))
        for (pcm, language, expected) in [(english, "en-GB", "blue window"), (vietnamese, "vi-VN", "cửa sổ màu xanh")] {
            for code in ["", language] {
                let text = try await transcriber.transcribe(pcm: pcm, sampleRate: 16_000, language: code)
                #expect(text.lowercased().contains(expected), "\(language): \(text)")
            }
        }
        let silence = Data(count: 16_000 * 2)
        #expect(try await transcriber.transcribe(pcm: silence, sampleRate: 16_000, language: "") == "")
    }
}
