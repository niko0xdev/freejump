import AVFoundation
import Combine
import Foundation
import FreeJumpCore
import Speech

/// Push to talk, hands-free listening, and spoken replies. Voice only fills
/// the composer, sends what the user can already see, clears it, or stops the
/// running turn: it never answers an approval or a permission prompt.
@MainActor
final class VoiceController: ObservableObject {
    static let shared = VoiceController()

    enum Phase: Equatable {
        case idle
        case listening
        case transcribing
        case speaking
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var handsFreeActive = false
    /// Recent window levels, 0…1, for the waveform.
    @Published private(set) var levels: [CGFloat] = Array(repeating: 0, count: 18)
    /// One short line under the composer (errors and hints).
    @Published private(set) var note: String?
    /// Live partial transcript preview while speaking (lets users catch misheard input early).
    @Published private(set) var partialTranscriptPreview: String = ""
    @Published var settings = VoiceSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            apply(previous: oldValue)
        }
    }
    @Published private(set) var shortcutRegistered = true

    private weak var model: ChatWindowModel?
    private var revealComposer: (() -> Void)?
    private let recorder = MicrophoneRecorder()
    private let synthesizer = AVSpeechSynthesizer()
    private var speechDelegate: SpeechDelegate?
    private var activeUtterance: ObjectIdentifier?
    private var cancellables: Set<AnyCancellable> = []
    private var noteTask: Task<Void, Never>?

    // Push-to-talk session
    private var recording = Data()
    private var overflow = false
    private var pause = TrailingPauseTracker()
    private var earlyTask: Task<String, Error>?
    private var earlyBytes: Int?
    private var transcription: Task<Void, Never>?

    // Hands-free
    private var vad = EnergyVAD()
    private var handsFreeTranscription: Task<Void, Never>?
    private var bargeIn = VoiceBargeInDetector()
    private var bargeInStartedAt = Date()

    private enum Mode { case none, pushToTalk, handsFree }
    private var mode: Mode = .none
    /// The talk keys are down (or the mic button was clicked) and the
    /// microphone is not open yet (a permission prompt may be up).
    @Published private(set) var isStarting = false
    /// Whether the active push-to-talk capture was started from the composer
    /// mic button rather than the hold-to-talk shortcut.
    @Published private(set) var triggeredByButton = false
    /// The keys came up while starting: finish as soon as recording begins.
    private var releaseRequested = false
    /// Cancel was requested while starting: abort as soon as setup returns.
    private var cancelRequested = false

    private init() {}

    func attach(model: ChatWindowModel, revealComposer: @escaping () -> Void) {
        self.model = model
        self.revealComposer = revealComposer
        recorder.onWindow = { [weak self] window, level in
            Task { @MainActor [weak self] in self?.receive(window, level: level) }
        }
        let delegate = SpeechDelegate { [weak self] id in
            Task { @MainActor [weak self] in self?.speechFinished(id) }
        }
        speechDelegate = delegate
        synthesizer.delegate = delegate

        var wasBusy = model.busy
        model.$busy
            .receive(on: RunLoop.main)
            .sink { [weak self] busy in
                guard let self else { return }
                if wasBusy && !busy { self.turnFinished() }
                wasBusy = busy
            }
            .store(in: &cancellables)
        apply(previous: nil)
    }

    // MARK: - Settings

    private func apply(previous: VoiceSettings?) {
        if previous?.talkShortcut != settings.talkShortcut || previous == nil {
            shortcutRegistered = HotKeyCenter.shared.register(
                id: HotKeyID.talk,
                keyCode: settings.talkShortcut.keyCode,
                modifiers: settings.talkShortcut.modifiers,
                onPress: { [weak self] in self?.talkPressed() },
                onRelease: { [weak self] in self?.talkReleased() }
            )
        }
        if previous?.handsFree != settings.handsFree || previous?.engine != settings.engine || previous == nil {
            if settings.handsFree && settings.engine.staysOnDevice {
                startHandsFree()
            } else {
                stopHandsFree()
            }
        }
        if !settings.speakReplies { stopSpeaking() }
    }

    var handsFreeAllowed: Bool { settings.engine.staysOnDevice }

    // MARK: - Push to talk

    /// The composer's mic button: click to start, click again to finish (or
    /// cancel while opening the microphone).
    func toggleFromButton() {
        if isStarting {
            cancel()
        } else if mode == .pushToTalk {
            talkReleased()
        } else {
            talkPressed(fromButton: true)
        }
    }

    func talkPressed(fromButton: Bool = false) {
        stopSpeaking()
        guard mode != .pushToTalk, !isStarting, phase != .transcribing else { return }
        isStarting = true
        releaseRequested = false
        cancelRequested = false
        triggeredByButton = fromButton
        revealComposer?()
        Task {
            await beginPushToTalk()
            isStarting = false
            if cancelRequested {
                cancelRequested = false
                if mode == .pushToTalk {
                    cancelPushToTalk()
                }
                return
            }
            if releaseRequested, mode == .pushToTalk {
                finishPushToTalk()
            }
        }
    }

    func talkReleased() {
        if mode == .pushToTalk {
            finishPushToTalk()
        } else if isStarting {
            releaseRequested = true
        }
    }

    func cancel() {
        if isStarting {
            cancelRequested = true
            releaseRequested = false
            isStarting = false
            triggeredByButton = false
            phase = .idle
            note = nil
        } else if mode == .pushToTalk {
            cancelPushToTalk()
        } else if phase == .transcribing {
            transcription?.cancel()
            transcription = nil
            phase = .idle
            partialTranscriptPreview = ""
            note = nil
            resumeHandsFreeIfNeeded()
        } else if phase == .speaking {
            stopSpeaking()
        }
    }

    private func cancelPushToTalk() {
        recorder.stop()
        mode = .none
        recording = Data()
        overflow = false
        earlyTask?.cancel()
        earlyTask = nil
        earlyBytes = nil
        partialTranscriptPreview = ""
        triggeredByButton = false
        resetLevels()
        phase = .idle
        note = nil
        resumeHandsFreeIfNeeded()
    }

    private func ensureMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            model?.refreshPermissions()
            if !granted { show(Localizer.string("voice.note.mic_denied")) }
            return granted
        default:
            show(Localizer.string("voice.note.mic_denied"))
            return false
        }
    }

    private func ensureSpeechRecognition() async -> Bool {
        guard needsAppleSpeech else { return true }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            let status = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
            }
            model?.refreshPermissions()
            if status == .authorized || settings.engine != .appleOnDevice { return true }
            show(Self.message(for: SpeechToTextError.permissionDenied))
            return false
        default:
            // A service can still transcribe; Apple is only the fallback then.
            if settings.engine != .appleOnDevice { return true }
            show(Self.message(for: SpeechToTextError.permissionDenied))
            return false
        }
    }

    private var needsAppleSpeech: Bool {
        settings.engine == .appleOnDevice || settings.fallbackToApple
    }

    private func beginPushToTalk() async {
        guard await ensureMicrophone(), await ensureSpeechRecognition() else { return }
        // Pause hands-free while the talk keys are held; one owner of the mic.
        let resumeHandsFree = handsFreeActive
        if resumeHandsFree { stopHandsFree() }
        recording = Data()
        overflow = false
        pause = TrailingPauseTracker()
        earlyTask?.cancel()
        earlyTask = nil
        earlyBytes = nil
        partialTranscriptPreview = ""
        mode = .pushToTalk
        phase = .listening
        note = nil
        do {
            try recorder.start()
        } catch {
            mode = .none
            phase = .idle
            show(Localizer.string("voice.note.no_mic"))
            if resumeHandsFree { startHandsFree() }
        }
    }

    private func finishPushToTalk() {
        recorder.stop()
        mode = .none
        let wasButton = triggeredByButton
        triggeredByButton = false
        let pcm = recording
        recording = Data()
        let early = earlyTask
        let earlyCount = earlyBytes
        earlyTask = nil
        earlyBytes = nil
        resetLevels()

        if overflow {
            early?.cancel()
            partialTranscriptPreview = ""
            phase = .idle
            show(Self.message(for: SpeechToTextError.tooLong(seconds: Int(VoicePCM.maxTalkSeconds))))
            resumeHandsFreeIfNeeded()
            return
        }
        guard !pcm.isEmpty else {
            early?.cancel()
            partialTranscriptPreview = ""
            phase = .idle
            show(Localizer.string(wasButton ? "voice.note.no_speech" : "voice.note.hold_keys"))
            resumeHandsFreeIfNeeded()
            return
        }
        guard VoiceUtterance.heardSpeech(pcm) else {
            early?.cancel()
            partialTranscriptPreview = ""
            phase = .idle
            show(Localizer.string("voice.note.no_speech"))
            resumeHandsFreeIfNeeded()
            return
        }

        phase = .transcribing
        transcription = Task { [weak self] in
            guard let self else { return }
            do {
                var text: String?
                // Only valid when nothing but quiet followed the early cut.
                if let early, earlyCount != nil,
                   let earlyText = try? await withTaskCancellationHandler(operation: {
                       try await early.value
                   }, onCancel: { early.cancel() }),
                   !VoiceUtterance.cleanTranscript(earlyText).isEmpty {
                    text = earlyText
                }
                try Task.checkCancellation()
                if text == nil {
                    text = try await self.makeTranscriber().transcribe(pcm: pcm, sampleRate: VoicePCM.sampleRate, language: self.settings.language)
                }
                try Task.checkCancellation()
                self.handle(text ?? "", controlWords: false)
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .idle
                self.show(Self.message(for: error))
            }
            self.transcription = nil
            self.resumeHandsFreeIfNeeded()
        }
    }

    // MARK: - Audio windows

    private func receive(_ window: Data, level: Double) {
        pushLevel(level)
        switch mode {
        case .pushToTalk:
            guard !overflow else { return }
            if VoicePCM.seconds(recording) + VoicePCM.seconds(window) > VoicePCM.maxTalkSeconds {
                // Past the cap: nothing of this recording is transcribed or sent.
                overflow = true
                recording = Data()
                earlyTask?.cancel()
                earlyTask = nil
                return
            }
            recording.append(window)
            guard settings.earlyTranscriptionEnabled else { return }
            switch pause.feed(window) {
            case .startEarly(let bytes):
                let head = recording.prefix(bytes)
                earlyBytes = bytes
                let transcriber = makeTranscriber()
                let language = settings.language
                let wakePhrase = settings.wakePhrase
                earlyTask = Task { [weak self] in
                    let raw = try await transcriber.transcribe(pcm: Data(head), sampleRate: VoicePCM.sampleRate, language: language)
                    try Task.checkCancellation()
                    await MainActor.run { [weak self] in
                        guard let self, self.mode == .pushToTalk, !Task.isCancelled else { return }
                        let cleaned = VoiceUtterance.cleanTranscript(raw)
                        if !cleaned.isEmpty {
                            self.partialTranscriptPreview = cleaned
                            let busy = self.model?.busy == true
                            let early = VoiceEarlyClassifier.evaluatePartial(
                                cleaned,
                                wakePhrase: wakePhrase,
                                handsFree: false,
                                agentBusy: busy
                            )
                            if early.isStopWord && busy {
                                self.model?.stop()
                            }
                        }
                    }
                    return raw
                }
            case .invalidate:
                earlyTask?.cancel()
                earlyTask = nil
                earlyBytes = nil
            case .none:
                break
            }
        case .handsFree:
            if settings.bargeInEnabled && (phase == .speaking || (model?.busy == true)) {
                let linearRMS = Float(pow(10.0, level / 20.0))
                let elapsedMs = Date().timeIntervalSince(bargeInStartedAt) * 1000.0
                if bargeIn.consume(level: linearRMS, timestampMs: elapsedMs, isAgentActive: true) {
                    stopSpeaking()
                    if let model, model.busy {
                        model.status = Localizer.string("voice.status.barge_in")
                    }
                    cancelHandsFreeTranscription()
                    vad = EnergyVAD()
                    _ = vad.feed(window)
                    return
                }
            }
            guard handsFreeTranscription == nil, phase != .speaking else { return }
            if case .speechEnded(let pcm)? = vad.feed(window) {
                handsFreeUtterance(pcm)
            }
        case .none:
            break
        }
    }

    private func pushLevel(_ dbfs: Double) {
        // -60 dBFS -> 0, -10 dBFS -> 1
        let v = CGFloat(min(1, max(0, (dbfs + 60) / 50)))
        levels.removeFirst()
        levels.append(v)
    }

    private func resetLevels() {
        levels = Array(repeating: 0, count: levels.count)
    }

    // MARK: - Hands-free

    private func startHandsFree() {
        guard settings.handsFree, handsFreeAllowed, mode == .none else { return }
        Task {
            guard settings.handsFree, handsFreeAllowed, mode == .none, !isStarting else { return }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  SFSpeechRecognizer.authorizationStatus() == .authorized || settings.engine != .appleOnDevice else {
                handsFreeActive = false
                show(Localizer.string("voice.note.handsfree_permissions"))
                return
            }
            vad = EnergyVAD()
            do {
                try recorder.start()
                mode = .handsFree
                handsFreeActive = true
            } catch {
                handsFreeActive = false
                show(Localizer.string("voice.note.no_mic"))
            }
        }
    }

    private func stopHandsFree() {
        cancelHandsFreeTranscription()
        if mode == .handsFree {
            recorder.stop()
            mode = .none
        }
        handsFreeActive = false
        resetLevels()
    }

    private func cancelHandsFreeTranscription() {
        handsFreeTranscription?.cancel()
        handsFreeTranscription = nil
    }

    private func resumeHandsFreeIfNeeded() {
        if settings.handsFree && handsFreeAllowed && mode == .none {
            startHandsFree()
        }
    }

    private func handsFreeUtterance(_ pcm: Data) {
        guard settings.handsFree, handsFreeAllowed, VoiceUtterance.heardSpeech(pcm) else { return }
        let transcriber = makeTranscriber()
        let language = settings.language
        let phrase = settings.wakePhrase
        handsFreeTranscription = Task { [weak self] in
            let text = try? await transcriber.transcribe(pcm: pcm, sampleRate: VoicePCM.sampleRate, language: language)
            guard !Task.isCancelled, let self else { return }
            self.handsFreeTranscription = nil
            // Speech not addressed to FreeJump is dropped, never shown or kept.
            guard let text, let request = WakePhrase.strip(text, phrase: phrase), !request.isEmpty else { return }
            self.revealComposer?()
            self.handle(request, controlWords: true)
        }
    }

    // MARK: - Transcript handling

    private func handle(_ transcript: String, controlWords: Bool) {
        phase = .idle
        partialTranscriptPreview = ""
        guard let model else { return }
        switch VoiceCommand.classify(transcript, controlWords: controlWords) {
        case .nothing:
            show(Localizer.string("voice.note.no_speech"))
        case .stop:
            if model.busy || model.pendingApproval != nil || model.pendingPermission != nil {
                model.stop()
                show(Localizer.string("voice.note.stopped"))
            } else {
                show(Localizer.string("voice.note.nothing_to_stop"))
            }
        case .clear:
            model.draft = ""
        case .send:
            if model.canSubmit {
                model.submit(from: .panel)
            } else {
                show(Localizer.string("voice.note.nothing_to_send"))
            }
        case .dictate(let text):
            model.draft = VoiceUtterance.append(text, to: model.draft)
            if settings.sendAfterSpeaking && model.canSubmit {
                model.submit(from: .panel)
            }
        }
    }

    private func makeTranscriber() -> any SpeechTranscribing {
        let apple = AppleSpeechTranscriber()
        let primary: any SpeechTranscribing
        switch settings.engine {
        case .appleOnDevice:
            return apple
        case .tinyASR:
            primary = TinyASRTranscriber()
        case .localWhisper:
            primary = OpenAICompatibleTranscriber(
                baseURLString: settings.localWhisperURL,
                model: settings.localWhisperModel,
                apiKey: nil,
                loopbackOnly: true
            )
        case .service:
            let key = try? KeychainCredentialStore().read(profileID: VoiceSettings.serviceCredentialID)
            primary = OpenAICompatibleTranscriber(
                baseURLString: settings.serviceBaseURL,
                model: settings.serviceModel,
                apiKey: key
            )
        }
        guard settings.fallbackToApple else { return primary }
        return FallbackTranscriber([primary, apple]) { label, _ in
            Task { @MainActor in
                VoiceController.shared.show(Localizer.format("voice.note.fallback", label))
            }
        }
    }

    static func message(for error: Error) -> String {
        guard let e = error as? SpeechToTextError else { return Localizer.string("voice.note.failed") }
        switch e {
        case .missingKey: return Localizer.string("voice.error.missing_key")
        case .unauthorised: return Localizer.string("voice.error.unauthorised")
        case .insecureURL: return Localizer.string("voice.error.insecure_url")
        case .notLoopback: return Localizer.string("voice.error.not_loopback")
        case .invalidURL: return Localizer.string("voice.error.invalid_url")
        case .http(let code): return Localizer.format("voice.error.http", code)
        case .unreachable: return Localizer.string("voice.error.unreachable")
        case .timedOut: return Localizer.string("voice.error.timed_out")
        case .badResponse: return Localizer.string("voice.error.bad_response")
        case .tooLong(let seconds): return Localizer.format("voice.error.too_long", seconds)
        case .permissionDenied: return Localizer.string("voice.error.permission")
        case .unsupportedLanguage: return Localizer.string("voice.error.language")
        case .unavailable: return Localizer.string("voice.error.unavailable")
        }
    }

    // MARK: - Spoken replies

    private func turnFinished() {
        guard settings.speakReplies, !isStarting, mode != .pushToTalk, phase != .transcribing,
              let model, !model.stopping, let summary = SpokenSummary.make(from: model.latestCompletedMarkdown) else { return }
        speak(summary)
    }

    func speak(_ text: String, previewLanguage: String? = nil) {
        guard !isStarting, mode != .pushToTalk, phase != .transcribing else { return }
        stopSpeaking()
        let utterance = AVSpeechUtterance(string: text)
        let language = settings.language.isEmpty
            ? (Locale.current.language.languageCode?.identifier ?? "en")
            : settings.language
        let tags = previewLanguage.map { [$0, speechLanguageCode($0)] }
            ?? SpokenReplyLanguage.preferredTags(for: text, fallback: language)
        utterance.voice = tags
            .lazy.compactMap { AVSpeechSynthesisVoice(language: $0) }.first
        activeUtterance = ObjectIdentifier(utterance)
        phase = .speaking
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        activeUtterance = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        if phase == .speaking { phase = .idle }
    }

    private func speechFinished(_ id: ObjectIdentifier) {
        guard activeUtterance == id else { return }
        activeUtterance = nil
        if phase == .speaking { phase = .idle }
    }

    // MARK: - Notes

    func show(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }
}

private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    let onFinish: (ObjectIdentifier) -> Void
    init(onFinish: @escaping (ObjectIdentifier) -> Void) { self.onFinish = onFinish }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish(ObjectIdentifier(utterance))
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish(ObjectIdentifier(utterance))
    }
}
