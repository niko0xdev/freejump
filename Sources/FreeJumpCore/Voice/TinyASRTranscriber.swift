import Darwin
import Foundation

/// The bundled English/Vietnamese recognizer. Its native library and models
/// load on first use. A single worker owns the models off the main actor.
public struct TinyASRTranscriber: SpeechTranscribing {
    public let label = "TinyASR"
    public let staysOnDevice = true
    private let worker: TinyASRWorker

    public init() { worker = .bundled }

    init(bundle: Bundle) { worker = TinyASRWorker(bundle: bundle) }

    public func transcribe(pcm: Data, sampleRate: Int, language: String) async throws -> String {
        try Task.checkCancellation()
        guard sampleRate == VoicePCM.sampleRate, pcm.count.isMultiple(of: 2) else {
            throw SpeechToTextError.badResponse
        }
        let duration = VoicePCM.seconds(pcm)
        guard duration <= VoicePCM.maxTalkSeconds else {
            throw SpeechToTextError.tooLong(seconds: Int(duration.rounded(.up)))
        }
        let code = speechLanguageCode(language)
        guard code.isEmpty || code == "en" || code == "vi" else {
            throw SpeechToTextError.unsupportedLanguage(language)
        }
        guard !pcm.isEmpty else { return "" }
        return try await worker.transcribe(pcm: pcm, language: code)
    }
}

private actor TinyASRWorker {
    static let bundled = TinyASRWorker(bundle: .main)
    private let bundle: Bundle
    private var engine: TinyASREngine?

    init(bundle: Bundle) { self.bundle = bundle }

    func transcribe(pcm: Data, language: String) throws -> String {
        try Task.checkCancellation()
        if engine == nil {
            guard let frameworks = bundle.privateFrameworksURL, let resources = bundle.resourceURL else {
                throw SpeechToTextError.unavailable("TinyASR bundle")
            }
            engine = try TinyASREngine(library: frameworks.appendingPathComponent("libtinyasr.dylib"),
                                       models: resources.appendingPathComponent("TinyASR"))
        }
        guard let engine else { throw SpeechToTextError.unavailable("TinyASR engine") }
        let samples = VoicePCM.samples(pcm).map { Float($0) / 32768 }
        return try samples.withUnsafeBufferPointer { try engine.transcribe($0, language: language) }
    }
}

private final class TinyASREngine {
    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    private let api: TinyASRLibrary
    private let models: URL
    private var recognizer: OpaquePointer?
    private var recognizerLanguage: String?
    private var detector: OpaquePointer?

    init(library: URL, models: URL) throws {
        api = try TinyASRLibrary(url: library)
        self.models = models
    }

    deinit {
        if let recognizer { api.freeModel(recognizer) }
        if let detector { api.freeDetector(detector) }
    }

    private var vad: URL { models.appendingPathComponent("silero_vad.onnx") }

    private func model(for language: String) throws -> OpaquePointer {
        if let recognizer, recognizerLanguage == language { return recognizer }
        if let recognizer { api.freeModel(recognizer) }
        recognizer = nil
        recognizerLanguage = nil
        let modelFile = models.appendingPathComponent(language == "en" ? "en-ru-uk.tzf" : "vi.tzf")
        guard let loaded = api.loadModel(modelFile.path, vad.path, nil, 0) else {
            throw SpeechToTextError.unavailable("TinyASR model")
        }
        api.modelThreads(loaded, 4)
        recognizer = loaded
        recognizerLanguage = language
        return loaded
    }

    private func language(of audio: UnsafeBufferPointer<Float>) throws -> String? {
        if detector == nil {
            let weights = try Data(contentsOf: models.appendingPathComponent("tinylid.bin"))
            let vadData = try Data(contentsOf: vad)
            guard let loaded = weights.withUnsafeBytes({ api.loadDetector($0.baseAddress, $0.count) }) else {
                throw SpeechToTextError.unavailable("TinyASR language model")
            }
            guard vadData.withUnsafeBytes({ api.detectorVAD(loaded, $0.baseAddress, $0.count) }) == 0 else {
                api.freeDetector(loaded)
                throw SpeechToTextError.unavailable("TinyASR voice activity model")
            }
            api.detectorThreads(loaded, 4)
            detector = loaded
        }
        guard let detector else { throw SpeechToTextError.unavailable("TinyASR language model") }
        var code = [CChar](repeating: 0, count: 32)
        let result = api.detect(detector, audio.baseAddress, audio.count, "en,vi", &code, code.count, nil)
        guard result >= 0 else { throw SpeechToTextError.badResponse }
        return result == 1 ? String(cString: code) : nil
    }

    func transcribe(_ audio: UnsafeBufferPointer<Float>, language: String) throws -> String {
        guard let selected = language.isEmpty ? try self.language(of: audio) : language else { return "" }
        try Task.checkCancellation()
        let model = try model(for: selected)
        guard let file = api.newFile(model, selected, 4, nil, 0) else { throw SpeechToTextError.badResponse }
        defer { api.freeFile(file) }
        let decoder = JSONDecoder()
        var text = ""
        func drain() throws {
            while let piece = api.next(file) {
                try Task.checkCancellation()
                let words = try decoder.decode([Word].self, from: Data(String(cString: piece).utf8))
                for word in words {
                    if !text.isEmpty, word.join != true { text += " " }
                    text += word.text
                }
            }
        }
        for start in stride(from: 0, to: audio.count, by: VoicePCM.sampleRate) {
            try Task.checkCancellation()
            api.push(file, audio.baseAddress?.advanced(by: start), min(VoicePCM.sampleRate, audio.count - start))
            try drain()
        }
        api.finish(file)
        try drain()
        try Task.checkCancellation()
        return text
    }
}

/// Pinned TinyASR C API v10. The app owns the runtime; SwiftPM builds
/// without the bundle can still use the other recognition engines.
private struct TinyASRLibrary {
    typealias Free = @convention(c) (OpaquePointer?) -> Void
    typealias SetThreads = @convention(c) (OpaquePointer?, UInt32) -> Void
    typealias Load = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafeMutablePointer<CChar>?, Int) -> OpaquePointer?
    typealias NewFile = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?, UInt32, UnsafeMutablePointer<CChar>?, Int) -> OpaquePointer?
    typealias Push = @convention(c) (OpaquePointer?, UnsafePointer<Float>?, Int) -> Void
    typealias Next = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    typealias LoadDetector = @convention(c) (UnsafeRawPointer?, Int) -> OpaquePointer?
    typealias DetectorVAD = @convention(c) (OpaquePointer?, UnsafeRawPointer?, Int) -> Int32
    typealias Detect = @convention(c) (OpaquePointer?, UnsafePointer<Float>?, Int, UnsafePointer<CChar>?, UnsafeMutablePointer<CChar>?, Int, UnsafeMutablePointer<Float>?) -> Int32

    private let library: LibraryHandle
    let loadModel: Load
    let modelThreads: SetThreads
    let freeModel: Free
    let newFile: NewFile
    let push: Push
    let finish: Free
    let next: Next
    let freeFile: Free
    let loadDetector: LoadDetector
    let detectorVAD: DetectorVAD
    let detectorThreads: SetThreads
    let detect: Detect
    let freeDetector: Free

    init(url: URL) throws {
        let library = try LibraryHandle(url: url)
        let version: @convention(c) () -> UInt32 = try library.symbol("tinyasr_version")
        guard version() == 10 else { throw SpeechToTextError.unavailable("TinyASR library version") }
        self.library = library
        loadModel = try library.symbol("tinyasr_load_file")
        modelThreads = try library.symbol("tinyasr_set_threads")
        freeModel = try library.symbol("tinyasr_free")
        newFile = try library.symbol("tinyasr_file_new")
        push = try library.symbol("tinyasr_file_push")
        finish = try library.symbol("tinyasr_file_finish")
        next = try library.symbol("tinyasr_file_next")
        freeFile = try library.symbol("tinyasr_file_free")
        loadDetector = try library.symbol("tinylid_load")
        detectorVAD = try library.symbol("tinylid_set_vad")
        detectorThreads = try library.symbol("tinylid_set_threads")
        detect = try library.symbol("tinylid_detect")
        freeDetector = try library.symbol("tinylid_free")
    }
}

private final class LibraryHandle {
    private let handle: UnsafeMutableRawPointer

    init(url: URL) throws {
        guard let handle = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) else {
            throw SpeechToTextError.unavailable("TinyASR library")
        }
        self.handle = handle
    }

    deinit { dlclose(handle) }

    func symbol<F>(_ name: String) throws -> F {
        guard let address = dlsym(handle, name) else {
            throw SpeechToTextError.unavailable("TinyASR symbol")
        }
        return unsafeBitCast(address, to: F.self)
    }
}
