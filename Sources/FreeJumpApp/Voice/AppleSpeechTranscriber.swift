import AVFoundation
import Foundation
import FreeJumpCore
@preconcurrency import Speech

/// Apple's speech recognition, on this Mac only. On macOS 26 and later it
/// uses SpeechAnalyzer's DictationTranscriber; earlier, or when that has no
/// model for the language, SFSpeechRecognizer with on-device recognition
/// required. It never falls back to Apple's servers.
struct AppleSpeechTranscriber: SpeechTranscribing {
    var label: String { "Apple speech on this Mac" }
    var staysOnDevice: Bool { true }

    static func availabilityKey(language: String) async -> String {
        let locale = language.isEmpty ? Locale.current : Locale(identifier: language)
        if #available(macOS 26, *), let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let transcriber = DictationTranscriber(locale: supported, preset: .shortDictation)
            switch await AssetInventory.status(forModules: [transcriber]) {
            case .installed: return "voice.engine.apple_installed"
            case .supported, .downloading: return "voice.engine.apple_downloadable"
            default: break
            }
        }
        if SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true {
            return "voice.engine.apple_installed"
        }
        return "voice.engine.apple_unavailable"
    }

    func transcribe(pcm: Data, sampleRate: Int, language: String) async throws -> String {
        try Task.checkCancellation()
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw SpeechToTextError.permissionDenied
        }
        let locale = language.isEmpty ? Locale.current : Locale(identifier: language)
        if #available(macOS 26, *) {
            if let text = try await AnalyzerPath.transcribe(pcm: pcm, sampleRate: sampleRate, locale: locale) {
                return text
            }
        }
        return try await legacy(pcm: pcm, sampleRate: sampleRate, locale: locale)
    }

    static func buffer(pcm: Data, sampleRate: Int) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)),
              let channel = buffer.int16ChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(pcm.count / 2)
        pcm.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(channel[0], base, pcm.count / 2 * 2)
            }
        }
        return buffer
    }

    private func legacy(pcm: Data, sampleRate: Int, locale: Locale) async throws -> String {
        try Task.checkCancellation()
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw SpeechToTextError.unsupportedLanguage(locale.identifier)
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw SpeechToTextError.unsupportedLanguage(locale.identifier)
        }
        guard recognizer.isAvailable else {
            throw SpeechToTextError.unavailable("recogniser busy")
        }
        guard let buffer = Self.buffer(pcm: pcm, sampleRate: sampleRate) else {
            throw SpeechToTextError.unavailable("audio")
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.append(buffer)
        request.endAudio()

        final class RecognitionCompletion: @unchecked Sendable {
            private let lock = NSLock()
            private var finished = false
            private var continuation: CheckedContinuation<String, Error>?
            private var task: SFSpeechRecognitionTask?

            func register(_ continuation: CheckedContinuation<String, Error>) -> Bool {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return false
                }
                self.continuation = continuation
                lock.unlock()
                return true
            }

            func setTask(_ newTask: SFSpeechRecognitionTask) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    newTask.cancel()
                    return
                }
                task = newTask
                lock.unlock()
            }

            func finish(_ result: Result<String, Error>, cancelTask: Bool = false) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    return
                }
                finished = true
                let continuation = self.continuation
                let taskToCancel = cancelTask ? task : nil
                self.continuation = nil
                task = nil
                lock.unlock()
                taskToCancel?.cancel()
                continuation?.resume(with: result)
            }
        }
        let completion = RecognitionCompletion()
        let text: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard completion.register(continuation) else { return }
                completion.setTask(recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        completion.finish(.success(result.bestTranscription.formattedString))
                    } else if let error {
                        let nsError = error as NSError
                        // 1110: no speech detected.
                        completion.finish(nsError.code == 1110
                            ? .success("")
                            : .failure(SpeechToTextError.unavailable(nsError.domain)))
                    }
                })
                DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak completion] in
                    completion?.finish(.failure(SpeechToTextError.timedOut), cancelTask: true)
                }
            }
        } onCancel: {
            completion.finish(.failure(CancellationError()), cancelTask: true)
        }
        try Task.checkCancellation()
        return text
    }
}

@available(macOS 26, *)
private enum AnalyzerPath {
    /// nil when SpeechAnalyzer has no dictation model for the language, so
    /// the caller can try SFSpeechRecognizer instead.
    static func transcribe(pcm: Data, sampleRate: Int, locale: Locale) async throws -> String? {
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            return nil
        }
        let transcriber = DictationTranscriber(locale: supported, preset: .shortDictation)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            break
        case .supported, .downloading:
            // Apple's own on-device model for this language, fetched once.
            if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                do {
                    try await request.downloadAndInstall()
                } catch {
                    try Task.checkCancellation()
                    return nil
                }
            }
        default:
            return nil
        }

        try Task.checkCancellation()
        guard let source = AppleSpeechTranscriber.buffer(pcm: pcm, sampleRate: sampleRate) else { return nil }
        let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let input: AVAudioPCMBuffer
        if let analyzerFormat, analyzerFormat != source.format {
            guard let converted = convert(source, to: analyzerFormat) else { return nil }
            input = converted
        } else {
            input = source
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let collector = Task { () throws -> String in
            var parts: [String] = []
            for try await result in transcriber.results {
                parts.append(String(result.text.characters))
            }
            return parts.joined(separator: " ")
        }
        defer {
            continuation.finish()
            collector.cancel()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await analyzer.start(inputSequence: stream)
            continuation.yield(AnalyzerInput(buffer: input))
            continuation.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try Task.checkCancellation()
            return try await collector.value
        } onCancel: {
            continuation.finish()
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)) else {
            return nil
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .endOfStream
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil ? out : nil
    }
}
