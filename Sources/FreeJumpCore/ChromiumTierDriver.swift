import Foundation

public enum ChromiumTierError: Error, Equatable, Sendable {
    case nonLoopbackHostRejected(String)
    case invalidPort(Int)
    case invalidURL(String)
    case invalidParameter(String)
    case unavailable(String)
    case requestFailed(String)
}

public protocol ChromiumTierDriver: Sendable {
    func readActiveTab(port: Int, host: String) async -> Result<String, ChromiumTierError>
    func navigate(url: URL, port: Int, host: String) async -> Result<String, ChromiumTierError>
    func webMCP(action: String, toolName: String?, argumentsJSON: String?, port: Int, host: String) async -> Result<String, ChromiumTierError>
    func manageTabs(action: String, url: URL?, tabID: String?, port: Int, host: String) async -> Result<String, ChromiumTierError>
    func readAXTree(port: Int, host: String, maxNodes: Int) async -> Result<String, ChromiumTierError>
    func dispatchAction(action: String, x: Double?, y: Double?, text: String?, key: String?, acceptDialog: Bool?, port: Int, host: String) async -> Result<String, ChromiumTierError>
    func scrapeStructured(mode: String, offset: Int, maxChars: Int, port: Int, host: String) async -> Result<String, ChromiumTierError>
}

public extension ChromiumTierDriver {
    func manageTabs(action: String, url: URL?, tabID: String?, port: Int, host: String) async -> Result<String, ChromiumTierError> {
        .failure(.unavailable(LiveChromiumTierDriver.fallbackGuidance))
    }

    func readAXTree(port: Int, host: String, maxNodes: Int) async -> Result<String, ChromiumTierError> {
        .failure(.unavailable(LiveChromiumTierDriver.fallbackGuidance))
    }

    func dispatchAction(action: String, x: Double?, y: Double?, text: String?, key: String?, acceptDialog: Bool?, port: Int, host: String) async -> Result<String, ChromiumTierError> {
        .failure(.unavailable(LiveChromiumTierDriver.fallbackGuidance))
    }

    func scrapeStructured(mode: String, offset: Int, maxChars: Int, port: Int, host: String) async -> Result<String, ChromiumTierError> {
        .failure(.unavailable(LiveChromiumTierDriver.fallbackGuidance))
    }
}

/// Validates loopback-only CDP hosts/ports to guarantee zero SSRF exposure.
public enum ChromiumLoopbackGuard {
    public static let defaultPort = 9222
    public static let minPort = 1024
    public static let maxPort = 65535

    public static let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    public static func validateEndpoint(host: String, port: Int) throws -> URL {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard allowedHosts.contains(trimmed) else {
            throw ChromiumTierError.nonLoopbackHostRejected(trimmed)
        }
        guard port >= minPort && port <= maxPort else {
            throw ChromiumTierError.invalidPort(port)
        }
        let formattedHost = trimmed == "::1" ? "[::1]" : trimmed
        guard let url = URL(string: "http://\(formattedHost):\(port)/json") else {
            throw ChromiumTierError.invalidParameter("Invalid loopback endpoint.")
        }
        return url
    }

    public static func validateNavigationURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !BrowserScriptGuardrails.isBlockedURL(trimmed),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else {
            throw ChromiumTierError.invalidURL(trimmed)
        }
        return url
    }

    /// Scrubs common password/secret markers from DOM text snapshots before returning to an agent.
    public static func scrubDOMSnapshot(_ raw: String, maxBytes: Int = 8192) -> String {
        let redacted = SecretRedactor.redactPatterns(raw)
        let clean = ElementTextHygiene.clean(redacted, maxLength: maxBytes)
        return String(clean.prefix(maxBytes))
    }
}

/// Live loopback Chrome DevTools Protocol (CDP) + WebMCP driver for Chrome / Arc / Brave.
/// Uses pure URLSession HTTP + WebSocket (zero external dependencies).
public actor LiveChromiumTierDriver: ChromiumTierDriver {
    public static let shared = LiveChromiumTierDriver()
    public static let fallbackGuidance =
        "No Chromium CDP listener found on loopback. Launch Chrome/Arc/Brave with --remote-debugging-port=9222, or fall back to Tier-2 AX / Tier-3 capture_screen."

    private let session: URLSession
    private let scrapeStore: ScrapeIndexStore

    public init(session: URLSession? = nil, scrapeStore: ScrapeIndexStore = .shared) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 4.0
            cfg.timeoutIntervalForResource = 6.0
            self.session = URLSession(configuration: cfg)
        }
        self.scrapeStore = scrapeStore
    }

    public func readActiveTab(port: Int = ChromiumLoopbackGuard.defaultPort, host: String = "127.0.0.1") async -> Result<String, ChromiumTierError> {
        let listURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        do {
            let target = try await fetchActivePageTarget(listURL: listURL)
            let wsURLString = target.webSocketDebuggerURL
            guard let wsURL = URL(string: wsURLString),
                  let wsHost = wsURL.host?.lowercased(),
                  ChromiumLoopbackGuard.allowedHosts.contains(wsHost) else {
                return .failure(.nonLoopbackHostRejected(wsURLString))
            }

            // Read title, URL, scrubbed visible text (password inputs excluded), and WebMCP tool names.
            let expression = #"""
            (() => {
              const clone = document.body ? document.body.cloneNode(true) : null;
              if (clone) {
                clone.querySelectorAll('input[type="password"], [autocomplete*="password"], script, style').forEach(el => el.remove());
              }
              const text = (clone ? clone.innerText : '').slice(0, 6000);
              const tools = [];
              if (navigator.modelContext && typeof navigator.modelContext.getTools === 'function') {
                try { tools.push(...navigator.modelContext.getTools().map(t => t.name || String(t))); } catch {}
              } else if (window.__webmcp && Array.isArray(window.__webmcp.tools)) {
                tools.push(...window.__webmcp.tools.map(t => t.name || String(t)));
              }
              return JSON.stringify({ title: document.title, url: location.href, text, webmcp_tools: tools });
            })()
            """#

            let evalResult = try await sendCDP(
                wsURL: wsURL,
                method: "Runtime.evaluate",
                params: ["expression": expression, "returnByValue": true]
            )
            let rawValue = ((evalResult["result"] as? [String: Any])?["value"] as? String) ?? ""
            let safe = ChromiumLoopbackGuard.scrubDOMSnapshot(rawValue, maxBytes: 8192)
            return .success(safe.isEmpty ? "Tab: \(target.title) (\(target.url))" : safe)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    public func navigate(url: URL, port: Int = ChromiumLoopbackGuard.defaultPort, host: String = "127.0.0.1") async -> Result<String, ChromiumTierError> {
        let listURL: URL
        let safeURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
            safeURL = try ChromiumLoopbackGuard.validateNavigationURL(url.absoluteString)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        do {
            let target = try await fetchActivePageTarget(listURL: listURL)
            guard let wsURL = URL(string: target.webSocketDebuggerURL),
                  let wsHost = wsURL.host?.lowercased(),
                  ChromiumLoopbackGuard.allowedHosts.contains(wsHost) else {
                return .failure(.nonLoopbackHostRejected(target.webSocketDebuggerURL))
            }
            _ = try await sendCDP(
                wsURL: wsURL,
                method: "Page.navigate",
                params: ["url": safeURL.absoluteString]
            )
            return .success("Navigated active Chromium tab to \(safeURL.absoluteString)")
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    public func webMCP(
        action: String,
        toolName: String?,
        argumentsJSON: String?,
        port: Int = ChromiumLoopbackGuard.defaultPort,
        host: String = "127.0.0.1"
    ) async -> Result<String, ChromiumTierError> {
        let listURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        do {
            let target = try await fetchActivePageTarget(listURL: listURL)
            guard let wsURL = URL(string: target.webSocketDebuggerURL),
                  let wsHost = wsURL.host?.lowercased(),
                  ChromiumLoopbackGuard.allowedHosts.contains(wsHost) else {
                return .failure(.nonLoopbackHostRejected(target.webSocketDebuggerURL))
            }

            let expr: String
            if action == "list" {
                expr = #"""
                (() => {
                  const tools = (navigator.modelContext && typeof navigator.modelContext.getTools === 'function')
                    ? navigator.modelContext.getTools()
                    : ((window.__webmcp && Array.isArray(window.__webmcp.tools)) ? window.__webmcp.tools : []);
                  return JSON.stringify(tools.map(t => ({ name: t.name, description: t.description || '' })));
                })()
                """#
            } else if action == "call" {
                guard let name = toolName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                      name.range(of: "^[a-zA-Z0-9._-]{1,64}$", options: .regularExpression) != nil else {
                    return .failure(.invalidParameter("Invalid WebMCP tool name."))
                }
                let argsPayload = argumentsJSON?.trimmingCharacters(in: .whitespacesAndNewlines)
                let safeArgs = (argsPayload?.isEmpty == false) ? argsPayload! : "{}"
                guard let argsData = safeArgs.data(using: .utf8),
                      (try? JSONSerialization.jsonObject(with: argsData)) is [String: Any] else {
                    return .failure(.invalidParameter("arguments_json must be a valid JSON object."))
                }
                expr = """
                (async () => {
                  const name = \(Self.jsQuote(name));
                  const args = \(safeArgs);
                  if (navigator.modelContext && typeof navigator.modelContext.executeTool === 'function') {
                    return JSON.stringify(await navigator.modelContext.executeTool(name, args));
                  }
                  if (window.__webmcp && typeof window.__webmcp.call === 'function') {
                    return JSON.stringify(await window.__webmcp.call(name, args));
                  }
                  throw new Error('Page does not expose WebMCP tools');
                })()
                """
            } else {
                return .failure(.invalidParameter("Unsupported action: \(action)"))
            }

            let evalResult = try await sendCDP(
                wsURL: wsURL,
                method: "Runtime.evaluate",
                params: ["expression": expr, "returnByValue": true, "awaitPromise": true]
            )
            if let exc = evalResult["exceptionDetails"] as? [String: Any],
               let msg = exc["text"] as? String {
                return .failure(.requestFailed(msg))
            }
            let rawValue = ((evalResult["result"] as? [String: Any])?["value"] as? String) ?? "[]"
            return .success(ChromiumLoopbackGuard.scrubDOMSnapshot(rawValue, maxBytes: 8192))
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    // MARK: - Tab Management

    public func manageTabs(
        action: String,
        url: URL? = nil,
        tabID: String? = nil,
        port: Int = ChromiumLoopbackGuard.defaultPort,
        host: String = "127.0.0.1"
    ) async -> Result<String, ChromiumTierError> {
        let listURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        let base = listURL.deletingLastPathComponent() // http://host:port
        let normalizedAction = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        do {
            switch normalizedAction {
            case "list":
                let (data, resp) = try await session.data(from: listURL)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                    return .failure(.unavailable(Self.fallbackGuidance))
                }
                let pages = arr.filter { ($0["type"] as? String) == "page" }
                let summary = pages.prefix(20).enumerated().map { idx, page -> String in
                    let id = (page["id"] as? String) ?? "?"
                    let title = ElementTextHygiene.clean(page["title"] as? String, maxLength: 80)
                    let pageURL = ElementTextHygiene.clean(page["url"] as? String, maxLength: 140)
                    return "\(idx + 1). [\(id)] \(title) — \(pageURL)"
                }.joined(separator: "\n")
                return .success(summary.isEmpty ? "No open page tabs." : summary)

            case "new":
                let targetPath: String
                if let url {
                    let safeURL = try ChromiumLoopbackGuard.validateNavigationURL(url.absoluteString)
                    let encoded = safeURL.absoluteString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? safeURL.absoluteString
                    targetPath = "/json/new?\(encoded)"
                } else {
                    targetPath = "/json/new"
                }
                guard let reqURL = URL(string: base.absoluteString + targetPath) else {
                    return .failure(.invalidParameter("Invalid tab URL."))
                }
                var req = URLRequest(url: reqURL)
                req.httpMethod = "PUT"
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return .failure(.requestFailed("Failed to create Chromium tab."))
                }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let id = obj["id"] as? String {
                    return .success("Opened new tab [\(id)] \(url?.absoluteString ?? "")")
                }
                return .success("Opened new Chromium tab.")

            case "switch":
                guard let id = tabID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      id.range(of: #"^[A-Za-z0-9_-]{4,80}$"#, options: .regularExpression) != nil,
                      let reqURL = URL(string: base.absoluteString + "/json/activate/\(id)") else {
                    return .failure(.invalidParameter("Valid tab_id required for switch."))
                }
                let (_, resp) = try await session.data(from: reqURL)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return .failure(.requestFailed("Failed to activate tab \(id)."))
                }
                if let target = try? await fetchPageTarget(id: id, listURL: listURL),
                   let wsURL = URL(string: target.webSocketDebuggerURL) {
                    _ = try? await sendCDP(wsURL: wsURL, method: "Emulation.setFocusEmulationEnabled", params: ["enabled": true])
                }
                return .success("Switched to tab [\(id)].")

            case "close":
                guard let id = tabID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      id.range(of: #"^[A-Za-z0-9_-]{4,80}$"#, options: .regularExpression) != nil,
                      let reqURL = URL(string: base.absoluteString + "/json/close/\(id)") else {
                    return .failure(.invalidParameter("Valid tab_id required for close."))
                }
                let (_, resp) = try await session.data(from: reqURL)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return .failure(.requestFailed("Failed to close tab \(id)."))
                }
                return .success("Closed tab [\(id)].")

            default:
                return .failure(.invalidParameter("Unsupported tabs action: \(action). Use list, new, switch, or close."))
            }
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    // MARK: - Raw CDP Accessibility Tree (Zero Runtime.enable, Zero In-Page JS)

    public func readAXTree(
        port: Int = ChromiumLoopbackGuard.defaultPort,
        host: String = "127.0.0.1",
        maxNodes: Int = 180
    ) async -> Result<String, ChromiumTierError> {
        let listURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        do {
            let target = try await fetchActivePageTarget(listURL: listURL)
            guard let wsURL = URL(string: target.webSocketDebuggerURL),
                  let wsHost = wsURL.host?.lowercased(),
                  ChromiumLoopbackGuard.allowedHosts.contains(wsHost) else {
                return .failure(.nonLoopbackHostRejected(target.webSocketDebuggerURL))
            }

            let axResult = try await sendCDP(wsURL: wsURL, method: "Accessibility.getFullAXTree", params: [:])
            let nodes = (axResult["nodes"] as? [[String: Any]]) ?? []
            let formatted = Self.formatAXNodes(nodes, maxNodes: max(10, min(300, maxNodes)))
            return .success(BrowserScriptGuardrails.scrubResult(formatted, maxBytes: 8192))
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    public static func formatAXNodes(_ nodes: [[String: Any]], maxNodes: Int = 180) -> String {
        let interactiveRoles: Set<String> = [
            "button", "link", "textbox", "searchbox", "combobox", "checkbox",
            "radio", "tab", "menuitem", "heading", "option", "switch"
        ]
        var lines: [String] = []
        var idx = 1
        for node in nodes {
            if idx > maxNodes { break }
            if (node["ignored"] as? Bool) == true { continue }
            let roleObj = node["role"] as? [String: Any]
            let role = ((roleObj?["value"] as? String) ?? "").lowercased()
            guard interactiveRoles.contains(role) else { continue }
            let nameObj = node["name"] as? [String: Any]
            let name = ElementTextHygiene.clean(nameObj?["value"] as? String, maxLength: 80)
            let valObj = node["value"] as? [String: Any]
            let val = ElementTextHygiene.clean(valObj?["value"] as? String, maxLength: 60)
            guard !name.isEmpty || !val.isEmpty else { continue }
            var line = "[\(idx)] \(role)"
            if !name.isEmpty { line += " \"\(name)\"" }
            if !val.isEmpty && val != name { line += " val=\"\(val)\"" }
            lines.append(line)
            idx += 1
        }
        return lines.isEmpty ? "No interactive AX nodes found." : lines.joined(separator: "\n")
    }

    // MARK: - Trusted CDP Input Actions + Dialog Handling

    public func dispatchAction(
        action: String,
        x: Double? = nil,
        y: Double? = nil,
        text: String? = nil,
        key: String? = nil,
        acceptDialog: Bool? = nil,
        port: Int = ChromiumLoopbackGuard.defaultPort,
        host: String = "127.0.0.1"
    ) async -> Result<String, ChromiumTierError> {
        let listURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        do {
            let target = try await fetchActivePageTarget(listURL: listURL)
            guard let wsURL = URL(string: target.webSocketDebuggerURL),
                  let wsHost = wsURL.host?.lowercased(),
                  ChromiumLoopbackGuard.allowedHosts.contains(wsHost) else {
                return .failure(.nonLoopbackHostRejected(target.webSocketDebuggerURL))
            }

            switch normalized {
            case "click":
                guard let cx = x, let cy = y, cx >= 0, cy >= 0, cx <= 16_000, cy <= 16_000 else {
                    return .failure(.invalidParameter("Valid x, y coordinates required for click."))
                }
                _ = try await sendCDP(wsURL: wsURL, method: "Input.dispatchMouseEvent", params: [
                    "type": "mousePressed", "x": cx, "y": cy, "button": "left", "clickCount": 1
                ])
                _ = try await sendCDP(wsURL: wsURL, method: "Input.dispatchMouseEvent", params: [
                    "type": "mouseReleased", "x": cx, "y": cy, "button": "left", "clickCount": 1
                ])
                try? await Task.sleep(nanoseconds: 150_000_000)
                return .success("Dispatched CDP click at (\(Int(cx)), \(Int(cy))).")

            case "input_text":
                guard let value = text, !value.isEmpty, value.count <= 4096 else {
                    return .failure(.invalidParameter("Valid text (1...4096 chars) required for input_text."))
                }
                _ = try await sendCDP(wsURL: wsURL, method: "Input.insertText", params: ["text": value])
                try? await Task.sleep(nanoseconds: 120_000_000)
                return .success("Inserted \(value.count) characters via CDP.")

            case "press_key":
                guard let keyName = key?.trimmingCharacters(in: .whitespacesAndNewlines), !keyName.isEmpty, keyName.count <= 32 else {
                    return .failure(.invalidParameter("Valid key name required for press_key."))
                }
                _ = try await sendCDP(wsURL: wsURL, method: "Input.dispatchKeyEvent", params: ["type": "keyDown", "key": keyName])
                _ = try await sendCDP(wsURL: wsURL, method: "Input.dispatchKeyEvent", params: ["type": "keyUp", "key": keyName])
                try? await Task.sleep(nanoseconds: 120_000_000)
                return .success("Dispatched CDP key '\(keyName)'.")

            case "dialog":
                let accept = acceptDialog ?? false
                _ = try await sendCDP(wsURL: wsURL, method: "Page.handleJavaScriptDialog", params: [
                    "accept": accept,
                    "promptText": text ?? ""
                ])
                return .success("Handled JS dialog (accept=\(accept)).")

            default:
                return .failure(.invalidParameter("Unsupported chromium_act action: \(action)."))
            }
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    // MARK: - Guardrailed Structured Page Scraper

    public func scrapeStructured(
        mode: String = "records",
        offset: Int = 0,
        maxChars: Int = 6000,
        port: Int = ChromiumLoopbackGuard.defaultPort,
        host: String = "127.0.0.1"
    ) async -> Result<String, ChromiumTierError> {
        let listURL: URL
        do {
            listURL = try ChromiumLoopbackGuard.validateEndpoint(host: host, port: port)
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.invalidParameter(error.localizedDescription))
        }

        let safeOffset = max(0, min(offset, 50_000))
        let safeMax = max(500, min(maxChars, 12_000))
        let cleanMode = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Screened reader script: no selectors from the model, read-only, excludes password inputs.
        let readerScript = """
        (() => {
          const mode = \(Self.jsQuote(cleanMode));
          const offset = \(safeOffset);
          const maxChars = \(safeMax);
          const title = document.title || '';
          const url = location.href || '';
          let payload = null;
          if (mode === 'table') {
            const tables = Array.from(document.querySelectorAll('table')).slice(0, 3).map(t =>
              Array.from(t.querySelectorAll('tr')).slice(0, 40).map(tr =>
                Array.from(tr.querySelectorAll('th,td')).map(c => (c.innerText || '').trim().slice(0, 120))
              )
            );
            payload = { mode: 'table', title, url, tables };
          } else if (mode === 'article') {
            const root = document.querySelector('article, main, [role="main"]') || document.body;
            const clone = root ? root.cloneNode(true) : null;
            if (clone) clone.querySelectorAll('script,style,nav,footer,input').forEach(e => e.remove());
            const fullText = (clone ? clone.innerText : '').trim();
            payload = { mode: 'article', title, url, offset, totalChars: fullText.length, text: fullText.slice(offset, offset + maxChars) };
          } else {
            const root = document.querySelector('main, [role="main"], article') || document.body;
            const items = Array.from(root ? root.querySelectorAll('article, li, [role="listitem"], tr') : [])
              .map(el => {
                const text = (el.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 260);
                const link = el.querySelector('a[href]');
                return { text, href: link ? link.href : null };
              })
              .filter(r => r.text.length >= 12)
              .slice(offset, offset + 30);
            payload = { mode: 'records', title, url, offset, count: items.length, items };
          }
          return JSON.stringify(payload);
        })()
        """

        do {
            try BrowserScriptGuardrails.validateScript(readerScript)
        } catch let err {
            return .failure(.invalidParameter("Scrape script rejected by guardrails: \(err)"))
        }

        do {
            let target = try await fetchActivePageTarget(listURL: listURL)
            guard let wsURL = URL(string: target.webSocketDebuggerURL),
                  let wsHost = wsURL.host?.lowercased(),
                  ChromiumLoopbackGuard.allowedHosts.contains(wsHost) else {
                return .failure(.nonLoopbackHostRejected(target.webSocketDebuggerURL))
            }

            let evalResult = try await sendCDP(
                wsURL: wsURL,
                method: "Runtime.evaluate",
                params: ["expression": readerScript, "returnByValue": true]
            )
            let rawJSON = ((evalResult["result"] as? [String: Any])?["value"] as? String) ?? "{}"
            let scrubbed = BrowserScriptGuardrails.scrubResult(rawJSON, maxBytes: safeMax, wrapUntrusted: false)
            let saved = try? await scrapeStore.saveChunk(
                title: target.title,
                url: target.url,
                dataJSON: scrubbed,
                pendingSummary: nil
            )
            let prefix = saved.map { "Saved scrape index #\($0.id) (\(target.title)).\n" } ?? ""
            return .success(prefix + BrowserScriptGuardrails.scrubResult(scrubbed, maxBytes: safeMax, wrapUntrusted: true))
        } catch let err as ChromiumTierError {
            return .failure(err)
        } catch {
            return .failure(.unavailable(Self.fallbackGuidance))
        }
    }

    private struct CDPPageTarget {
        let id: String
        let title: String
        let url: String
        let webSocketDebuggerURL: String
    }

    private func fetchActivePageTarget(listURL: URL) async throws -> CDPPageTarget {
        let (data, response) = try await session.data(from: listURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw ChromiumTierError.unavailable(Self.fallbackGuidance)
        }
        guard let page = arr.first(where: { ($0["type"] as? String) == "page" && ($0["webSocketDebuggerUrl"] as? String)?.isEmpty == false }),
              let ws = page["webSocketDebuggerUrl"] as? String else {
            throw ChromiumTierError.unavailable("No inspectable Chromium page tab found.")
        }
        return CDPPageTarget(
            id: (page["id"] as? String) ?? "",
            title: (page["title"] as? String) ?? "",
            url: (page["url"] as? String) ?? "",
            webSocketDebuggerURL: ws
        )
    }

    private func fetchPageTarget(id: String, listURL: URL) async throws -> CDPPageTarget {
        let (data, response) = try await session.data(from: listURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let page = arr.first(where: { ($0["id"] as? String) == id }),
              let ws = page["webSocketDebuggerUrl"] as? String else {
            throw ChromiumTierError.unavailable("Tab \(id) not found.")
        }
        return CDPPageTarget(
            id: id,
            title: (page["title"] as? String) ?? "",
            url: (page["url"] as? String) ?? "",
            webSocketDebuggerURL: ws
        )
    }

    private func sendCDP(wsURL: URL, method: String, params: [String: Any]) async throws -> [String: Any] {
        let task = session.webSocketTask(with: wsURL)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        let payload: [String: Any] = ["id": 1, "method": method, "params": params]
        let reqData = try JSONSerialization.data(withJSONObject: payload)
        guard let reqText = String(data: reqData, encoding: .utf8) else {
            throw ChromiumTierError.requestFailed("Failed to encode CDP request.")
        }
        try await task.send(.string(reqText))

        for _ in 0..<8 {
            let message = try await task.receive()
            let text: String
            switch message {
            case .string(let s): text = s
            case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
            @unknown default: continue
            }
            guard let data = text.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (obj["id"] as? Int) == 1 else {
                continue
            }
            if let errObj = obj["error"] as? [String: Any], let msg = errObj["message"] as? String {
                throw ChromiumTierError.requestFailed(msg)
            }
            return (obj["result"] as? [String: Any]) ?? [:]
        }
        throw ChromiumTierError.requestFailed("CDP response timed out.")
    }

    private static func jsQuote(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}
