import Foundation

/// Read-only discovered API provider config from local CLI settings or environment.
/// Secret values are NEVER included in `description` or `redactedLabel`.
public struct DiscoveredAPIProvider: Equatable, Sendable, CustomStringConvertible {
    public let sourceLabel: String
    public let protocolKind: RouterProtocol
    public let baseURLString: String
    public let model: String
    public let authMode: RouterAuthMode
    public let secret: String

    public init(
        sourceLabel: String,
        protocolKind: RouterProtocol,
        baseURLString: String,
        model: String,
        authMode: RouterAuthMode,
        secret: String
    ) {
        self.sourceLabel = sourceLabel
        self.protocolKind = protocolKind
        self.baseURLString = baseURLString
        self.model = model
        self.authMode = authMode
        self.secret = secret
    }

    public var hostDisplay: String {
        guard let url = URL(string: baseURLString), let host = url.host else {
            return baseURLString
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    public var redactedLabel: String {
        "\(hostDisplay) · \(model)"
    }

    public var description: String {
        "DiscoveredAPIProvider(source: \(sourceLabel), protocol: \(protocolKind.rawValue), host: \(hostDisplay), model: \(model), auth: \(authMode.rawValue), secret: [REDACTED])"
    }

    /// Properly appends `/messages` or `/chat/completions` without duplicating `/v1`.
    public func endpointURL() -> URL? {
        var base = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else { return nil }
        let hasV1 = base.hasSuffix("/v1")
        let suffix: String
        switch protocolKind {
        case .anthropicMessages:
            suffix = hasV1 ? "/messages" : "/v1/messages"
        case .openAIChatCompletions:
            suffix = hasV1 ? "/chat/completions" : "/v1/chat/completions"
        case .openAIResponses:
            suffix = hasV1 ? "/responses" : "/v1/responses"
        }
        return URL(string: base + suffix)
    }
}

public enum LocalProviderDiscovery {
    public static func discover(
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DiscoveredAPIProvider? {
        if let claude = discoverFromClaudeSettings(homeDirectory: homeDirectory) {
            return claude
        }
        if let envProvider = discoverFromEnvironment(environment) {
            return envProvider
        }
        if let opencode = discoverFromOpenCodeConfig(homeDirectory: homeDirectory, environment: environment) {
            return opencode
        }
        return nil
    }

    static func discoverFromClaudeSettings(homeDirectory: String) -> DiscoveredAPIProvider? {
        let path = URL(fileURLWithPath: homeDirectory).appendingPathComponent(".claude/settings.json")
        guard let data = try? Data(contentsOf: path),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let env = (json["env"] as? [String: Any]) ?? [:]
        let authToken = nonEmpty(env["ANTHROPIC_AUTH_TOKEN"] as? String)
        let apiKey = nonEmpty(env["ANTHROPIC_API_KEY"] as? String)
        guard let secret = authToken ?? apiKey else {
            return nil
        }
        let authMode: RouterAuthMode = authToken != nil ? .bearer : .apiKey
        let baseURL = nonEmpty(env["ANTHROPIC_BASE_URL"] as? String) ?? "https://api.anthropic.com/v1"

        let modelCandidate = nonEmpty(env["ANTHROPIC_DEFAULT_SONNET_MODEL"] as? String)
            ?? nonEmpty(env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] as? String)
            ?? nonEmpty(json["model"] as? String)
            ?? "claude-sonnet-4-6"
        let model = mapClaudeModelAlias(modelCandidate)

        return DiscoveredAPIProvider(
            sourceLabel: "Claude Code settings",
            protocolKind: .anthropicMessages,
            baseURLString: baseURL,
            model: model,
            authMode: authMode,
            secret: secret
        )
    }

    static func discoverFromEnvironment(_ environment: [String: String]) -> DiscoveredAPIProvider? {
        if let token = nonEmpty(environment["ANTHROPIC_AUTH_TOKEN"]) ?? nonEmpty(environment["ANTHROPIC_API_KEY"]) {
            let authMode: RouterAuthMode = nonEmpty(environment["ANTHROPIC_AUTH_TOKEN"]) != nil ? .bearer : .apiKey
            let base = nonEmpty(environment["ANTHROPIC_BASE_URL"]) ?? "https://api.anthropic.com/v1"
            let model = mapClaudeModelAlias(nonEmpty(environment["ANTHROPIC_DEFAULT_SONNET_MODEL"]) ?? "claude-sonnet-4-6")
            return DiscoveredAPIProvider(
                sourceLabel: "Environment (Anthropic)",
                protocolKind: .anthropicMessages,
                baseURLString: base,
                model: model,
                authMode: authMode,
                secret: token
            )
        }
        if let key = nonEmpty(environment["OPENAI_API_KEY"]) {
            let base = nonEmpty(environment["OPENAI_BASE_URL"]) ?? "https://api.openai.com/v1"
            let model = nonEmpty(environment["OPENAI_MODEL"]) ?? "gpt-4.1-mini"
            return DiscoveredAPIProvider(
                sourceLabel: "Environment (OpenAI)",
                protocolKind: .openAIChatCompletions,
                baseURLString: base,
                model: model,
                authMode: .bearer,
                secret: key
            )
        }
        if let key = nonEmpty(environment["OPENROUTER_API_KEY"]) {
            return DiscoveredAPIProvider(
                sourceLabel: "Environment (OpenRouter)",
                protocolKind: .openAIChatCompletions,
                baseURLString: "https://openrouter.ai/api/v1",
                model: "anthropic/claude-sonnet-4-6",
                authMode: .bearer,
                secret: key
            )
        }
        return nil
    }

    static func discoverFromOpenCodeConfig(homeDirectory: String, environment: [String: String]) -> DiscoveredAPIProvider? {
        let candidates = [
            URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/opencode/opencode.json"),
            URL(fileURLWithPath: homeDirectory).appendingPathComponent(".config/opencode/config.json")
        ]
        for path in candidates {
            guard let data = try? Data(contentsOf: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let fullModel = nonEmpty(json["model"] as? String),
                  let slashIdx = fullModel.firstIndex(of: "/"),
                  let providers = json["provider"] as? [String: Any] else {
                continue
            }
            let providerID = String(fullModel[..<slashIdx])
            let modelID = String(fullModel[fullModel.index(after: slashIdx)...])
            guard !providerID.isEmpty, !modelID.isEmpty,
                  let providerObj = providers[providerID] as? [String: Any],
                  let options = providerObj["options"] as? [String: Any],
                  let baseURL = nonEmpty(options["baseURL"] as? String) else {
                continue
            }
            let rawKey = nonEmpty(options["apiKey"] as? String) ?? ""
            let secret = resolveEnvSubstitution(rawKey, environment: environment)
            guard !secret.isEmpty else { continue }
            let npm = (providerObj["npm"] as? String) ?? ""
            let proto: RouterProtocol = npm.contains("anthropic") ? .anthropicMessages : .openAIChatCompletions
            let authMode: RouterAuthMode = proto == .anthropicMessages ? .apiKey : .bearer
            return DiscoveredAPIProvider(
                sourceLabel: "OpenCode config",
                protocolKind: proto,
                baseURLString: baseURL,
                model: modelID,
                authMode: authMode,
                secret: secret
            )
        }
        return nil
    }

    private static func mapClaudeModelAlias(_ raw: String) -> String {
        switch raw.lowercased() {
        case "sonnet": return "claude-sonnet-4-6"
        case "haiku": return "claude-haiku-4-5"
        case "opus": return "claude-opus-4-6"
        default: return raw
        }
    }

    private static func resolveEnvSubstitution(_ value: String, environment: [String: String]) -> String {
        guard value.hasPrefix("{env:"), value.hasSuffix("}") else { return value }
        let varName = String(value.dropFirst(5).dropLast(1))
        return nonEmpty(environment[varName]) ?? ""
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
