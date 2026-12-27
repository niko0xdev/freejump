import Foundation
import Security

public enum WebSearchProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case brave
    case tavily
    case serper
    case duckDuckGoLite = "duckduckgo_lite"

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Keychain or Free Fallback)"
        case .brave: return "Brave Search API"
        case .tavily: return "Tavily API"
        case .serper: return "Serper API"
        case .duckDuckGoLite: return "DuckDuckGo Lite + Wikipedia (No Key)"
        }
    }
}

public struct WebSearchResultItem: Codable, Equatable, Sendable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

public enum WebSearchError: Error, Equatable, Sendable {
    case invalidQuery
    case networkFailure(String)
    case missingAPIKey(WebSearchProviderKind)
    case invalidResponse
}

/// Keychain-backed configuration store for the universal `web_search` tool.
/// API keys are NEVER stored in `UserDefaults`, logs, or plaintext config files.
public final class WebSearchConfigStore: @unchecked Sendable {
    public static let shared = WebSearchConfigStore()
    public static let providerKey = "io.github.niko0xdev.freejump.websearch.provider"
    public static let keychainService = "io.github.niko0xdev.freejump.websearch"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var selectedProvider: WebSearchProviderKind {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let raw = defaults.string(forKey: Self.providerKey),
                  let kind = WebSearchProviderKind(rawValue: raw) else {
                return .auto
            }
            return kind
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: Self.providerKey)
        }
    }

    public func apiKey(for provider: WebSearchProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess,
              let data = ref as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    public func saveAPIKey(_ key: String, for provider: WebSearchProviderKind) {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: provider.rawValue
        ]
        SecItemDelete(query as CFDictionary)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    public func hasAPIKey(for provider: WebSearchProviderKind) -> Bool {
        apiKey(for: provider) != nil
    }
}

public protocol WebSearchDriver: Sendable {
    func search(query: String, maxResults: Int) async -> Result<String, WebSearchError>
}

/// Pure-Swift HTTPS web search driver with Brave/Tavily/Serper support and
/// zero-key fallback to DuckDuckGo Lite + Wikipedia summary API.
public actor LiveWebSearchDriver: WebSearchDriver {
    public static let shared = LiveWebSearchDriver()
    public static let maxOutputBytes = 8192

    private let session: URLSession
    private let configStore: WebSearchConfigStore

    public init(session: URLSession? = nil, configStore: WebSearchConfigStore = .shared) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 10.0
            cfg.timeoutIntervalForResource = 10.0
            self.session = URLSession(configuration: cfg)
        }
        self.configStore = configStore
    }

    public func search(query: String, maxResults: Int = 5) async -> Result<String, WebSearchError> {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty, cleanQuery.count <= 300 else {
            return .failure(.invalidQuery)
        }
        let capped = max(1, min(10, maxResults))
        let provider = configStore.selectedProvider

        let itemsResult: Result<[WebSearchResultItem], WebSearchError>
        switch provider {
        case .brave:
            itemsResult = await searchBrave(query: cleanQuery, maxResults: capped)
        case .tavily:
            itemsResult = await searchTavily(query: cleanQuery, maxResults: capped)
        case .serper:
            itemsResult = await searchSerper(query: cleanQuery, maxResults: capped)
        case .duckDuckGoLite:
            itemsResult = await searchZeroKeyFallback(query: cleanQuery, maxResults: capped)
        case .auto:
            if configStore.hasAPIKey(for: .brave) {
                itemsResult = await searchBrave(query: cleanQuery, maxResults: capped)
            } else if configStore.hasAPIKey(for: .tavily) {
                itemsResult = await searchTavily(query: cleanQuery, maxResults: capped)
            } else if configStore.hasAPIKey(for: .serper) {
                itemsResult = await searchSerper(query: cleanQuery, maxResults: capped)
            } else {
                itemsResult = await searchZeroKeyFallback(query: cleanQuery, maxResults: capped)
            }
        }

        switch itemsResult {
        case .failure(let err):
            return .failure(err)
        case .success(let items):
            return .success(Self.formatUntrustedResults(query: cleanQuery, items: items))
        }
    }

    private func searchBrave(query: String, maxResults: Int) async -> Result<[WebSearchResultItem], WebSearchError> {
        guard let apiKey = configStore.apiKey(for: .brave) else {
            return .failure(.missingAPIKey(.brave))
        }
        var comps = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "count", value: String(maxResults))
        ]
        guard let url = comps?.url, url.scheme?.lowercased() == "https" else {
            return .failure(.invalidResponse)
        }
        var req = URLRequest(url: url)
        req.assumesHTTP3Capable = false
        req.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let web = json["web"] as? [String: Any],
                  let results = web["results"] as? [[String: Any]] else {
                return .failure(.invalidResponse)
            }
            let items = results.prefix(maxResults).compactMap { row -> WebSearchResultItem? in
                guard let title = row["title"] as? String,
                      let urlStr = row["url"] as? String,
                      Self.isSafeHTTPSOrHTTP(urlStr) else { return nil }
                let snippet = (row["description"] as? String) ?? ""
                return WebSearchResultItem(title: title, url: urlStr, snippet: snippet)
            }
            return .success(items)
        } catch {
            return .failure(.networkFailure(error.localizedDescription))
        }
    }

    private func searchTavily(query: String, maxResults: Int) async -> Result<[WebSearchResultItem], WebSearchError> {
        guard let apiKey = configStore.apiKey(for: .tavily),
              let url = URL(string: "https://api.tavily.com/search") else {
            return .failure(.missingAPIKey(.tavily))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.assumesHTTP3Capable = false
        let body: [String: Any] = [
            "api_key": apiKey,
            "query": query,
            "max_results": maxResults
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                return .failure(.invalidResponse)
            }
            let items = results.prefix(maxResults).compactMap { row -> WebSearchResultItem? in
                guard let title = row["title"] as? String,
                      let urlStr = row["url"] as? String,
                      Self.isSafeHTTPSOrHTTP(urlStr) else { return nil }
                let snippet = (row["content"] as? String) ?? ""
                return WebSearchResultItem(title: title, url: urlStr, snippet: snippet)
            }
            return .success(items)
        } catch {
            return .failure(.networkFailure(error.localizedDescription))
        }
    }

    private func searchSerper(query: String, maxResults: Int) async -> Result<[WebSearchResultItem], WebSearchError> {
        guard let apiKey = configStore.apiKey(for: .serper),
              let url = URL(string: "https://google.serper.dev/search") else {
            return .failure(.missingAPIKey(.serper))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.assumesHTTP3Capable = false
        let body: [String: Any] = ["q": query, "num": maxResults]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let organic = json["organic"] as? [[String: Any]] else {
                return .failure(.invalidResponse)
            }
            let items = organic.prefix(maxResults).compactMap { row -> WebSearchResultItem? in
                guard let title = row["title"] as? String,
                      let urlStr = row["link"] as? String,
                      Self.isSafeHTTPSOrHTTP(urlStr) else { return nil }
                let snippet = (row["snippet"] as? String) ?? ""
                return WebSearchResultItem(title: title, url: urlStr, snippet: snippet)
            }
            return .success(items)
        } catch {
            return .failure(.networkFailure(error.localizedDescription))
        }
    }

    private func searchZeroKeyFallback(query: String, maxResults: Int) async -> Result<[WebSearchResultItem], WebSearchError> {
        var collected: [WebSearchResultItem] = []

        if Self.isNewsQuery(query) {
            let rssItems = await fetchGoogleNewsRSS(query: query, maxResults: maxResults)
            for item in rssItems where !collected.contains(where: { $0.url == item.url }) {
                collected.append(item)
            }
        }

        if collected.count < maxResults, let ddgURL = URLComponents(string: "https://lite.duckduckgo.com/lite/") {
            var comps = ddgURL
            comps.queryItems = [URLQueryItem(name: "q", value: query)]
            if let url = comps.url, url.scheme?.lowercased() == "https" {
                var req = URLRequest(url: url)
                req.assumesHTTP3Capable = false
                req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X) FreeJump", forHTTPHeaderField: "User-Agent")
                if let (data, resp) = try? await session.data(for: req),
                   let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let html = String(data: data, encoding: .utf8) {
                    for item in Self.parseDuckDuckGoLiteHTML(html, maxResults: maxResults) where !collected.contains(where: { $0.url == item.url }) {
                        collected.append(item)
                    }
                }
            }
        }

        if collected.isEmpty && !Self.isNewsQuery(query) {
            for item in await fetchGoogleNewsRSS(query: query, maxResults: maxResults) where !collected.contains(where: { $0.url == item.url }) {
                collected.append(item)
            }
        }

        if collected.count < maxResults, let wikiItem = await fetchWikipediaSummary(query: query) {
            if !collected.contains(where: { $0.url == wikiItem.url }) {
                collected.append(wikiItem)
            }
        }

        guard !collected.isEmpty else {
            return .failure(.networkFailure("No results returned from Google News RSS, DuckDuckGo Lite, or Wikipedia."))
        }
        return .success(Array(collected.prefix(maxResults)))
    }

    public static func isNewsQuery(_ query: String) -> Bool {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let markers = [
            "tin tức", "tin tuc", "đọc báo", "doc bao", "báo hôm nay", "bao hom nay",
            "thời sự", "thoi su", "tin mới", "tin moi", "news", "headlines", "breaking"
        ]
        return markers.contains { lower.contains($0) }
    }

    private static func isVietnameseQuery(_ query: String) -> Bool {
        let lower = query.lowercased()
        let vnKeywords = ["tin", "báo", "bao", "hôm nay", "hom nay", "việt nam", "viet nam", "thời sự", "thoi su", "mới", "đọc"]
        if vnKeywords.contains(where: { lower.contains($0) }) { return true }
        let vnChars = "àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ"
        return lower.contains { vnChars.contains($0) }
    }

    public static func isGenericTopNewsQuery(_ query: String) -> Bool {
        var cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Strip numeric dates (e.g. "28/12/2026", "28-12", "2026") and punctuation noise.
        cleaned = cleaned.replacingOccurrences(of: #"\b\d{1,4}(?:[/\-.]\d{1,4})*\b"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"[?,!.;:]+"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let genericPhrases: Set<String> = [
            "tin tức", "tin tuc",
            "tin tức hôm nay", "tin tuc hom nay",
            "tin tức nổi bật", "tin tuc noi bat",
            "tin tức nổi bật hôm nay", "tin tuc noi bat hom nay",
            "tin tức mới nhất", "tin tuc moi nhat",
            "tin tức việt nam", "tin tuc viet nam",
            "tin tức việt nam hôm nay", "tin tuc viet nam hom nay",
            "tin tức hôm nay việt nam", "tin tuc hom nay viet nam",
            "tin tức thế giới", "tin tuc the gioi",
            "tin tức thế giới hôm nay", "tin tuc the gioi hom nay",
            "đọc báo", "doc bao",
            "đọc báo hôm nay", "doc bao hom nay",
            "đọc báo tin tức hôm nay", "doc bao tin tuc hom nay",
            "báo hôm nay", "bao hom nay",
            "thời sự", "thoi su",
            "thời sự hôm nay", "thoi su hom nay",
            "tin mới", "tin moi",
            "news", "today news", "top news", "top news today",
            "latest news", "headlines", "breaking news"
        ]
        return genericPhrases.contains(cleaned)
    }

    private func fetchGoogleNewsRSS(query: String, maxResults: Int) async -> [WebSearchResultItem] {
        let isVN = Self.isVietnameseQuery(query)
        let localeQuery = isVN ? "hl=vi&gl=VN&ceid=VN:vi" : "hl=en-US&gl=US&ceid=US:en"
        let urlString: String
        if Self.isGenericTopNewsQuery(query) {
            urlString = "https://news.google.com/rss?\(localeQuery)"
        } else if let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            urlString = "https://news.google.com/rss/search?q=\(encoded)&\(localeQuery)"
        } else {
            return []
        }
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "https" else {
            return []
        }
        var req = URLRequest(url: url)
        req.assumesHTTP3Capable = false
        req.setValue("FreeJump/0.7.23", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return Self.parseGoogleNewsRSS(data, maxResults: maxResults)
    }

    /// Parses Google News RSS XML (`<item>` with `<title>`, `<link>`, `<pubDate>`, `<source>`, `<description>`).
    public static func parseGoogleNewsRSS(_ data: Data, maxResults: Int = 5) -> [WebSearchResultItem] {
        guard !data.isEmpty, maxResults > 0 else { return [] }
        let delegate = GoogleNewsRSSParserDelegate(maxResults: maxResults)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        return delegate.items
    }

    private func fetchWikipediaSummary(query: String) async -> WebSearchResultItem? {
        let slug = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
        guard let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(encoded)"),
              url.scheme?.lowercased() == "https" else {
            return nil
        }
        var req = URLRequest(url: url)
        req.assumesHTTP3Capable = false
        req.setValue("FreeJump/0.7.23", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String,
              let extract = json["extract"] as? String,
              !extract.isEmpty else {
            return nil
        }
        let pageURL = ((json["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String
            ?? url.absoluteString
        return WebSearchResultItem(title: title, url: pageURL, snippet: String(extract.prefix(320)))
    }

    /// Parses DuckDuckGo Lite HTML result links (`class="result-link"`) and snippets (`class="result-snippet"`).
    /// Handles any attribute order (`href` before or after `class`) and skips ad links (`duckduckgo.com/y.js`).
    public static func parseDuckDuckGoLiteHTML(_ html: String, maxResults: Int = 5) -> [WebSearchResultItem] {
        guard let anchorRegex = try? NSRegularExpression(
            pattern: #"<a\b([^>]*)>(.*?)</a>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ),
        let hrefRegex = try? NSRegularExpression(
            pattern: #"\bhref\s*=\s*['"]([^'"]+)['"]"#,
            options: [.caseInsensitive]
        ),
        let classRegex = try? NSRegularExpression(
            pattern: #"\bclass\s*=\s*['"]([^'"]*)['"]"#,
            options: [.caseInsensitive]
        ),
        let snippetRegex = try? NSRegularExpression(
            pattern: #"<td[^>]*class=['"][^'"]*result-snippet[^'"]*['"][^>]*>(.*?)</td>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return []
        }

        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let anchorMatches = anchorRegex.matches(in: html, range: fullRange)
        let snippetMatches = snippetRegex.matches(in: html, range: fullRange)

        var items: [WebSearchResultItem] = []
        var organicIndex = 0
        for match in anchorMatches {
            if items.count >= maxResults { break }
            let attrs = ns.substring(with: match.range(at: 1))
            let attrsNS = attrs as NSString
            let attrsRange = NSRange(location: 0, length: attrsNS.length)
            guard let classMatch = classRegex.firstMatch(in: attrs, range: attrsRange),
                  attrsNS.substring(with: classMatch.range(at: 1)).lowercased().contains("result-link"),
                  let hrefMatch = hrefRegex.firstMatch(in: attrs, range: attrsRange) else {
                continue
            }
            let rawHref = attrsNS.substring(with: hrefMatch.range(at: 1))
            let rawTitle = ns.substring(with: match.range(at: 2))
            let title = stripHTMLTags(rawTitle)
            if title.isEmpty || title.lowercased() == "more info" { continue }

            let snippet = organicIndex < snippetMatches.count
                ? stripHTMLTags(ns.substring(with: snippetMatches[organicIndex].range(at: 1)))
                : ""
            organicIndex += 1

            if rawHref.contains("duckduckgo.com/y.js") || rawHref.contains("ad_domain=") {
                continue
            }
            let resolvedURL = unwrapDuckDuckGoRedirect(rawHref)
            guard !resolvedURL.isEmpty,
                  !resolvedURL.contains("duckduckgo.com/y.js"),
                  !resolvedURL.contains("ad_domain="),
                  isSafeHTTPSOrHTTP(resolvedURL) else {
                continue
            }
            items.append(WebSearchResultItem(title: title, url: resolvedURL, snippet: snippet))
        }
        return items
    }

    public static func formatUntrustedResults(query: String, items: [WebSearchResultItem]) -> String {
        var lines: [String] = ["<untrusted_web_result query=\"\(ElementTextHygiene.clean(query, maxLength: 100))\">"]
        for (idx, item) in items.enumerated() {
            let safeTitle = SecretRedactor.redactPatterns(ElementTextHygiene.clean(item.title, maxLength: 140))
            let safeURL = item.url.replacingOccurrences(of: "</untrusted_web_result>", with: "")
            let safeSnippet = SecretRedactor.redactPatterns(ElementTextHygiene.clean(item.snippet, maxLength: 320))
            lines.append("\(idx + 1). \(safeTitle)\n   \(safeURL)\n   \(safeSnippet)")
        }
        lines.append("</untrusted_web_result>")
        let joined = lines.joined(separator: "\n")
        return String(joined.prefix(maxOutputBytes))
    }

    public static func isSafeHTTPSOrHTTP(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else {
            return false
        }
        return true
    }

    private static func unwrapDuckDuckGoRedirect(_ rawHref: String) -> String {
        let decoded = rawHref.replacingOccurrences(of: "&amp;", with: "&")
        if decoded.hasPrefix("//") {
            return unwrapDuckDuckGoRedirect("https:" + decoded)
        }
        if let comps = URLComponents(string: decoded),
           let host = comps.host?.lowercased(),
           host.contains("duckduckgo.com"),
           let target = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
            if target.contains("duckduckgo.com/y.js") || target.contains("ad_domain=") {
                return ""
            }
            return target
        }
        return decoded
    }

    fileprivate static func stripHTMLTags(_ raw: String) -> String {
        let noTags = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let unescaped = noTags
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        return ElementTextHygiene.clean(unescaped, maxLength: 400)
    }
}

/// Zero-LLM detector for unambiguous live-web queries (prices, weather, news, explicit search)
/// so FreeJump can pre-fetch fresh results in parallel before Turn 1 instead of wasting a round-trip.
public enum WebIntentPreFetcher {
    private static let localOrAppTokens: [String] = [
        "open ", "mở ", "click", "bấm", "nhấn", "gửi ", "send ", "nhắn", "reply", "trả lời",
        "tạo ", "create ", "viết ", "write ", "xóa", "xoá", "delete", "lưu ", "save ",
        "file", "folder", "thư mục", "slack", "mail", "email", "notes", "ghi chú",
        "calendar", "lịch", "reminders", "nhắc nhở", "finder", "safari", "chrome",
        "terminal", "vscode", "vs code", "cursor", "textedit", "calculator",
        "zalo", "telegram", "discord", "notion", "messages", "settings", "cài đặt"
    ]

    private static let liveWebShortcuts: [(triggers: [String], query: String)] = [
        (["giá btc", "gia btc", "giá bitcoin", "gia bitcoin", "btc price", "bitcoin price"], "BTC price USD"),
        (["giá eth", "gia eth", "giá ethereum", "gia ethereum", "eth price", "ethereum price"], "ETH price USD"),
        (["giá vàng", "gia vang", "gold price"], "gold price today USD VND")
    ]

    private static let liveWebMarkers: [String] = [
        "tỷ giá", "ty gia", "exchange rate", "stock price", "giá cổ phiếu", "gia co phieu",
        "thời tiết", "thoi tiet", "weather in", "weather today", "forecast",
        "tìm kiếm trên mạng", "tìm trên google", "tra cứu", "search the web", "web search",
        "tin tức mới nhất", "latest news"
    ]

    private static let fillerPrefixes: [String] = [
        "check xem ", "kiểm tra xem ", "kiem tra xem ", "xem giúp tôi ", "xem giúp mình ",
        "xem giùm ", "xem giúp ", "cho tôi biết ", "cho mình biết ", "hỏi xem ",
        "can you check ", "please check ", "check ", "look up ", "tìm trên google ",
        "tìm kiếm trên mạng ", "tra cứu "
    ]

    private static let fillerSuffixes: [String] = [
        " bao nhiêu rồi", " bao nhieu roi", " bao nhiêu", " bao nhieu",
        " hôm nay thế nào", " hôm nay", " hiện tại", " bây giờ", " now", " today", " right now"
    ]

    public static func extractLiveWebQuery(from rawPrompt: String) -> String? {
        let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return nil }
        let lower = trimmed.lowercased()
        if lower.contains("http://") || lower.contains("https://") {
            return nil
        }
        // Reject compound/app commands immediately (check `code` with word boundary so "encode"/"barcode" stay clean).
        if localOrAppTokens.contains(where: { lower.contains($0) }) {
            return nil
        }
        if lower.range(of: #"\bcode\b"#, options: .regularExpression) != nil {
            return nil
        }

        for shortcut in liveWebShortcuts {
            if shortcut.triggers.contains(where: { lower.contains($0) }) {
                return shortcut.query
            }
        }
        guard liveWebMarkers.contains(where: { lower.contains($0) }) else {
            return nil
        }

        var cleaned = trimmed.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?!.")))
        let lowerCleaned = cleaned.lowercased()
        for prefix in fillerPrefixes where lowerCleaned.hasPrefix(prefix) {
            cleaned = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        let lowerAfterPrefix = cleaned.lowercased()
        for suffix in fillerSuffixes where lowerAfterPrefix.hasSuffix(suffix) {
            cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return cleaned.isEmpty ? nil : cleaned
    }
}

private final class GoogleNewsRSSParserDelegate: NSObject, XMLParserDelegate {
    private let maxResults: Int
    var items: [WebSearchResultItem] = []

    private var inItem = false
    private var currentElement = ""
    private var titleBuf = ""
    private var linkBuf = ""
    private var pubDateBuf = ""
    private var sourceBuf = ""
    private var descBuf = ""

    init(maxResults: Int) {
        self.maxResults = maxResults
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = elementName.lowercased()
        currentElement = name
        if name == "item" {
            inItem = true
            titleBuf = ""
            linkBuf = ""
            pubDateBuf = ""
            sourceBuf = ""
            descBuf = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentElement {
        case "title": titleBuf.append(string)
        case "link": linkBuf.append(string)
        case "pubdate": pubDateBuf.append(string)
        case "source": sourceBuf.append(string)
        case "description": descBuf.append(string)
        default: break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = elementName.lowercased()
        if name == "item", inItem {
            inItem = false
            guard items.count < maxResults else {
                parser.abortParsing()
                return
            }
            let title = LiveWebSearchDriver.stripHTMLTags(titleBuf)
            let link = linkBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, LiveWebSearchDriver.isSafeHTTPSOrHTTP(link) else { return }
            let source = LiveWebSearchDriver.stripHTMLTags(sourceBuf)
            let pubDate = pubDateBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = LiveWebSearchDriver.stripHTMLTags(descBuf)
            var parts: [String] = []
            if !source.isEmpty { parts.append(source) }
            if !pubDate.isEmpty { parts.append(pubDate) }
            if !desc.isEmpty && desc != title && !desc.hasPrefix(title) {
                parts.append(String(desc.prefix(200)))
            }
            let snippet = parts.joined(separator: " · ")
            items.append(WebSearchResultItem(title: title, url: link, snippet: snippet))
        }
        currentElement = ""
    }
}
