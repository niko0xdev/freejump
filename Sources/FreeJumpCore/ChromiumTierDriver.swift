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
        guard let url = URL(string: trimmed),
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
        let clean = ElementTextHygiene.clean(redacted)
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

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 4.0
            cfg.timeoutIntervalForResource = 6.0
            self.session = URLSession(configuration: cfg)
        }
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

    private struct CDPPageTarget {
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
