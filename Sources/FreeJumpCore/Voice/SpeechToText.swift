import Foundation

/// Turns one recording (mono PCM16) into text.
public protocol SpeechTranscribing: Sendable {
    /// A short label for logs and the composer status, never the key or URL.
    var label: String { get }
    /// True when audio never leaves this Mac.
    var staysOnDevice: Bool { get }
    func transcribe(pcm: Data, sampleRate: Int, language: String) async throws -> String
}

public enum SpeechToTextError: Error, Equatable, Sendable {
    case missingKey
    case unauthorised
    case insecureURL
    case notLoopback
    case invalidURL
    case http(Int)
    case unreachable
    case timedOut
    case badResponse
    case tooLong(seconds: Int)
    case permissionDenied
    case unsupportedLanguage(String)
    case unavailable(String)

    /// One short line for the composer status (≤ 40 characters).
    public var shortMessage: String {
        switch self {
        case .missingKey: return "No speech key. See Settings › Voice."
        case .unauthorised: return "Speech key was refused."
        case .insecureURL: return "Speech URL must use https."
        case .notLoopback: return "Whisper must run on this Mac."
        case .invalidURL: return "Speech URL is not valid."
        case .http(let code): return "Speech service failed (HTTP \(code))."
        case .unreachable: return "Speech service did not answer."
        case .timedOut: return "Speech service timed out."
        case .badResponse: return "Speech service sent no text."
        case .tooLong(let s): return VoiceUtterance.fit(["Too long (\(s) s). Say it in parts.", "Too long. Say it in parts."])
        case .permissionDenied: return "Allow Speech Recognition first."
        case .unsupportedLanguage: return "Language not available on Mac."
        case .unavailable: return "Speech is not available."
        }
    }
}

/// ISO 639-1 code for a BCP 47 tag ("vi-VN" -> "vi"); "" stays "" (detect).
public func speechLanguageCode(_ tag: String) -> String {
    let trimmed = tag.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return "" }
    return String(trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased()
}

public enum PCMWave {
    /// A 16-bit mono RIFF/WAVE file around raw PCM, built in memory.
    public static func wav(pcm: Data, sampleRate: Int) -> Data {
        var out = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
        out.append(contentsOf: Array("RIFF".utf8))
        u32(UInt32(36 + pcm.count))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(1) // PCM
        u16(1) // mono
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))
        u16(2)
        u16(16)
        out.append(contentsOf: Array("data".utf8))
        u32(UInt32(pcm.count))
        out.append(pcm)
        return out
    }
}

public typealias SpeechHTTPSender = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

private final class LoopbackSpeechDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private let loopbackSpeechSession: URLSession = {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.connectionProxyDictionary = [:]
    cfg.timeoutIntervalForRequest = 30
    cfg.timeoutIntervalForResource = 60
    return URLSession(configuration: cfg, delegate: LoopbackSpeechDelegate(), delegateQueue: nil)
}()

public let defaultSpeechHTTPSender: SpeechHTTPSender = { request in
    // FreeFall PR #79: bypass environment proxies for loopback Whisper/STT servers.
    let isLoopback = request.url?.host.map(RouterProfileV2.isLoopbackHost) == true
    let session: URLSession = isLoopback ? loopbackSpeechSession : .shared
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw SpeechToTextError.badResponse }
    return (data, http)
}

/// Any service with an OpenAI-compatible `/v1/audio/transcriptions`
/// endpoint: OpenAI, Groq, a router, or a Whisper server on this Mac.
public struct OpenAICompatibleTranscriber: SpeechTranscribing {
    public let baseURLString: String
    public let model: String
    public let apiKey: String?
    public let loopbackOnly: Bool
    public let timeoutSeconds: TimeInterval
    private let send: SpeechHTTPSender

    public init(
        baseURLString: String,
        model: String,
        apiKey: String?,
        loopbackOnly: Bool = false,
        timeoutSeconds: TimeInterval = 30,
        send: @escaping SpeechHTTPSender = defaultSpeechHTTPSender
    ) {
        self.baseURLString = baseURLString
        self.model = model
        self.apiKey = apiKey
        self.loopbackOnly = loopbackOnly
        self.timeoutSeconds = timeoutSeconds
        self.send = send
    }

    public var label: String { loopbackOnly ? "Whisper on this Mac" : "speech service" }

    public var staysOnDevice: Bool { loopbackOnly }

    /// The transcription endpoint for a base URL. Accepts the base with or
    /// without a version segment, or the full endpoint.
    public static func endpoint(for base: String, allowWhisperInference: Bool = false) throws -> URL {
        var text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard var comps = URLComponents(string: text),
              let scheme = comps.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil else {
            throw SpeechToTextError.invalidURL
        }
        comps.query = nil
        comps.fragment = nil
        var path = comps.path
        let nativeWhisper = allowWhisperInference && RouterProfileV2.isLoopbackHost(host) && path == "/inference"
        if !nativeWhisper && !path.hasSuffix("/audio/transcriptions") {
            let last = path.split(separator: "/").last.map(String.init) ?? ""
            let isVersion = last.count >= 2 && last.first == "v" && last.dropFirst().allSatisfy(\.isNumber)
            path += isVersion ? "/audio/transcriptions" : "/v1/audio/transcriptions"
        }
        comps.path = path
        guard let url = comps.url else { throw SpeechToTextError.invalidURL }
        return url
    }

    public func validatedEndpoint() throws -> URL {
        let url = try Self.endpoint(for: baseURLString, allowWhisperInference: loopbackOnly)
        let loopback = RouterProfileV2.isLoopbackHost(url.host ?? "")
        if loopbackOnly && !loopback { throw SpeechToTextError.notLoopback }
        if !loopback && url.scheme?.lowercased() != "https" { throw SpeechToTextError.insecureURL }
        return url
    }

    public func makeRequest(pcm: Data, sampleRate: Int, language: String, boundary: String = "FreeJump-\(UUID().uuidString)") throws -> URLRequest {
        let url = try validatedEndpoint()
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !loopbackOnly && key.isEmpty { throw SpeechToTextError.missingKey }

        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model.isEmpty ? "whisper-1" : model)
        field("response_format", "json")
        var code = speechLanguageCode(language)
        if code.isEmpty, loopbackOnly, url.path == "/inference" {
            code = Locale.current.language.languageCode?.identifier ?? "en"
        }
        if !code.isEmpty { field("language", code) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(PCMWave.wav(pcm: pcm, sampleRate: sampleRate))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        return request
    }

    public func transcribe(pcm: Data, sampleRate: Int, language: String) async throws -> String {
        let request = try makeRequest(pcm: pcm, sampleRate: sampleRate, language: language)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch let error as SpeechToTextError {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw SpeechToTextError.timedOut
            case .cancelled: throw CancellationError()
            default: throw SpeechToTextError.unreachable
            }
        }
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw SpeechToTextError.unauthorised
        default: throw SpeechToTextError.http(response.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String else {
            throw SpeechToTextError.badResponse
        }
        return text
    }
}

/// Tries each transcriber in order. The first one that returns wins; when
/// all fail, the first error is thrown (it names the choice the user made).
public struct FallbackTranscriber: SpeechTranscribing {
    public let chain: [any SpeechTranscribing]
    public let onFallback: (@Sendable (String, SpeechToTextError?) -> Void)?

    public init(_ chain: [any SpeechTranscribing], onFallback: (@Sendable (String, SpeechToTextError?) -> Void)? = nil) {
        self.chain = chain
        self.onFallback = onFallback
    }

    public var label: String { chain.first?.label ?? "speech" }
    public var staysOnDevice: Bool { chain.allSatisfy(\.staysOnDevice) }

    public func transcribe(pcm: Data, sampleRate: Int, language: String) async throws -> String {
        var firstError: Error?
        for (index, transcriber) in chain.enumerated() {
            try Task.checkCancellation()
            do {
                let text = try await transcriber.transcribe(pcm: pcm, sampleRate: sampleRate, language: language)
                try Task.checkCancellation()
                if index > 0 {
                    onFallback?(transcriber.label, firstError as? SpeechToTextError)
                }
                return text
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? SpeechToTextError.unavailable("no transcriber")
    }
}
