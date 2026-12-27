import Darwin
import Foundation

public enum BrowserGuardrailError: Error, Equatable, Sendable {
    case blockedURL(String)
    case scriptTooLong(Int)
    case forbiddenScriptPattern(String)
}

/// Guardrails for CDP browser automation, navigation, and structured page scraping.
/// Enforces blocked origins (Chrome Web Store, internal `chrome://` pages), blocks credential
/// theft/exfiltration patterns in scripts, and wraps extracted content in untrusted-data framing.
public enum BrowserScriptGuardrails {
    public static let maxScriptLength = 30_000
    public static let defaultMaxResultBytes = 8192

    private static let blockedSchemes: Set<String> = [
        "chrome", "chrome-extension", "edge", "about", "file", "javascript", "data", "devtools"
    ]

    private static let blockedHostSubstrings: [String] = [
        "chromewebstore.google.com",
        "chrome.google.com/webstore"
    ]

    private static let forbiddenScriptPatterns: [(name: String, regex: NSRegularExpression)] = {
        let raw: [(String, String)] = [
            ("document.cookie", #"\bdocument\s*\.\s*cookie\b"#),
            ("localStorage", #"\blocalStorage\b"#),
            ("sessionStorage", #"\bsessionStorage\b"#),
            ("indexedDB", #"\bindexedDB\b"#),
            ("navigator.sendBeacon", #"\bsendBeacon\s*\("#),
            ("fetch", #"\bfetch\s*\("#),
            ("XMLHttpRequest", #"\bXMLHttpRequest\b"#),
            ("WebSocket", #"\bWebSocket\s*\("#),
            ("eval", #"\beval\s*\("#),
            ("Function constructor", #"\bnew\s+Function\s*\("#),
            ("password field read", #"input\[type=['\"]?password['\"]?\]"#)
        ]
        return raw.compactMap { name, pattern in
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            return (name, rx)
        }
    }()

    public static func isBlockedURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return true }
        let scheme = (url.scheme ?? "").lowercased()
        if blockedSchemes.contains(scheme) {
            return true
        }
        let lowerFull = trimmed.lowercased()
        if blockedHostSubstrings.contains(where: { lowerFull.contains($0) }) {
            return true
        }
        return false
    }

    public static func validateURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isBlockedURL(trimmed),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            throw BrowserGuardrailError.blockedURL(trimmed)
        }
        return url
    }

    public static func validateScript(_ script: String) throws {
        if script.count > maxScriptLength {
            throw BrowserGuardrailError.scriptTooLong(script.count)
        }
        let range = NSRange(script.startIndex..<script.endIndex, in: script)
        for item in forbiddenScriptPatterns {
            if item.regex.firstMatch(in: script, range: range) != nil {
                throw BrowserGuardrailError.forbiddenScriptPattern(item.name)
            }
        }
    }

    public static func scrubResult(
        _ raw: String,
        maxBytes: Int = defaultMaxResultBytes,
        wrapUntrusted: Bool = true
    ) -> String {
        let redacted = SecretRedactor.redactPatterns(raw)
        let neutralised = redacted.replacingOccurrences(
            of: "</untrusted_browser_data>",
            with: "[/untrusted_browser_data]",
            options: .caseInsensitive
        )
        let cleaned = ElementTextHygiene.clean(neutralised, maxLength: maxBytes)
        let bounded = String(cleaned.prefix(maxBytes))
        guard wrapUntrusted else { return bounded }
        return "<untrusted_browser_data>\n\(bounded)\n</untrusted_browser_data>"
    }
}

/// Persisted chunk from structured page scraping (`chromium_scrape`).
public struct ScrapeIndexEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let url: String
    public let createdAt: Date
    public let dataJSON: String
    public let pendingSummary: String?

    public init(
        id: Int,
        title: String,
        url: String,
        createdAt: Date = Date(),
        dataJSON: String,
        pendingSummary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.createdAt = createdAt
        self.dataJSON = dataJSON
        self.pendingSummary = pendingSummary
    }
}

/// Stores scraped chunks under `~/Library/Application Support/FreeJump/scrapes/<sessionID>/<n>.json` (`0600`)
/// so long research/scraping runs keep small working context while retaining full indexed data.
public actor ScrapeIndexStore {
    public static let shared = ScrapeIndexStore()

    private let baseDirectory: URL
    private let sessionID: String
    private var nextID: Int = 1

    public init(baseDirectory: URL? = nil, sessionID: String = "default") {
        let resolvedBase = baseDirectory ?? Self.defaultBaseDirectory()
        self.baseDirectory = resolvedBase
        self.sessionID = sessionID.replacingOccurrences(of: "/", with: "_")
    }

    public static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("FreeJump/scrapes")
    }

    private var sessionDirectory: URL {
        baseDirectory.appendingPathComponent(sessionID)
    }

    @discardableResult
    public func saveChunk(
        title: String,
        url: String,
        dataJSON: String,
        pendingSummary: String? = nil
    ) throws -> ScrapeIndexEntry {
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        let id = nextID
        nextID += 1
        let safeTitle = ElementTextHygiene.clean(SecretRedactor.redactPatterns(title), maxLength: 120)
        let safeData = SecretRedactor.redactPatterns(dataJSON)
        let entry = ScrapeIndexEntry(
            id: id,
            title: safeTitle.isEmpty ? "Chunk #\(id)" : safeTitle,
            url: url,
            dataJSON: safeData,
            pendingSummary: pendingSummary.map { ElementTextHygiene.clean($0, maxLength: 200) }
        )
        let fileURL = sessionDirectory.appendingPathComponent("\(id).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(entry)
        try data.write(to: fileURL, options: .atomic)
        _ = chmod(fileURL.path, 0o600)
        return entry
    }

    public func readChunk(id: Int) -> ScrapeIndexEntry? {
        let fileURL = sessionDirectory.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ScrapeIndexEntry.self, from: data)
    }

    public func listIndexSummaries() -> [String] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: sessionDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        let entries: [ScrapeIndexEntry] = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return try? decoder.decode(ScrapeIndexEntry.self, from: data)
            }
            .sorted { $0.id < $1.id }
        return entries.map { entry in
            var line = "#\(entry.id) \(entry.title) (\(entry.url)) — \(entry.dataJSON.count) chars"
            if let pending = entry.pendingSummary, !pending.isEmpty {
                line += " | pending: \(pending)"
            }
            return line
        }
    }
}
