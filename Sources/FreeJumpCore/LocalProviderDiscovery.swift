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
    public let fastTextModel: String?

    public init(
        sourceLabel: String,
        protocolKind: RouterProtocol,
        baseURLString: String,
        model: String,
        authMode: RouterAuthMode,
        secret: String,
        fastTextModel: String? = nil
    ) {
        self.sourceLabel = sourceLabel
        self.protocolKind = protocolKind
        self.baseURLString = baseURLString
        self.model = model
        self.authMode = authMode
        self.secret = secret
        self.fastTextModel = fastTextModel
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

public struct CustomFastGUIConfig: Codable, Equatable, Sendable {
    public var baseURLString: String
    public var model: String
    public var protocolKind: RouterProtocol
    public var authMode: RouterAuthMode

    public init(
        baseURLString: String,
        model: String,
        protocolKind: RouterProtocol = .anthropicMessages,
        authMode: RouterAuthMode = .bearer
    ) {
        self.baseURLString = baseURLString
        self.model = model
        self.protocolKind = protocolKind
        self.authMode = authMode
    }
}

public enum CustomFastGUIConfigStore {
    public static let defaultsKey = "io.github.niko0xdev.freejump.fast-gui-custom-config"
    public static let credentialID = UUID(uuidString: "00000000-0000-0000-0000-0000000000F1")!

    public static func loadConfig(defaults: UserDefaults = .standard) -> CustomFastGUIConfig? {
        guard let data = defaults.data(forKey: defaultsKey),
              let cfg = try? JSONDecoder().decode(CustomFastGUIConfig.self, from: data),
              !cfg.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !cfg.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return cfg
    }

    public static func loadProvider(
        defaults: UserDefaults = .standard,
        credentials: any RouterCredentialStore = KeychainCredentialStore()
    ) -> DiscoveredAPIProvider? {
        guard let cfg = loadConfig(defaults: defaults),
              let secret = try? credentials.read(profileID: credentialID),
              !secret.isEmpty else {
            return nil
        }
        return DiscoveredAPIProvider(
            sourceLabel: "Custom Keychain",
            protocolKind: cfg.protocolKind,
            baseURLString: cfg.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines),
            model: cfg.model.trimmingCharacters(in: .whitespacesAndNewlines),
            authMode: cfg.authMode,
            secret: secret
        )
    }

    public static func save(
        config: CustomFastGUIConfig,
        apiKey: String,
        defaults: UserDefaults = .standard,
        credentials: any RouterCredentialStore = KeychainCredentialStore()
    ) throws {
        let trimmedURL = config.baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmedURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && parsed.host.map(RouterProfileV2.isLoopbackHost) == true),
              parsed.host?.isEmpty == false else {
            throw RouterProfileValidationError.invalidURL
        }
        guard !trimmedModel.isEmpty else {
            throw RouterProfileValidationError.invalidModel
        }
        try RouterProfileV2.validateSecret(trimmedKey, authMode: config.authMode)
        try credentials.write(trimmedKey, profileID: credentialID)
        let clean = CustomFastGUIConfig(
            baseURLString: trimmedURL,
            model: trimmedModel,
            protocolKind: config.protocolKind,
            authMode: config.authMode
        )
        let data = try JSONEncoder().encode(clean)
        defaults.set(data, forKey: defaultsKey)
    }

    public static func clear(
        defaults: UserDefaults = .standard,
        credentials: any RouterCredentialStore = KeychainCredentialStore()
    ) {
        defaults.removeObject(forKey: defaultsKey)
        credentials.remove(profileID: credentialID)
    }
}

public enum LocalProviderDiscovery {
    public static func discover(
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard,
        credentials: any RouterCredentialStore = KeychainCredentialStore()
    ) -> DiscoveredAPIProvider? {
        if let custom = CustomFastGUIConfigStore.loadProvider(defaults: defaults, credentials: credentials) {
            return custom
        }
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
        let haikuCandidate = nonEmpty(env["ANTHROPIC_DEFAULT_HAIKU_MODEL"] as? String).map(mapClaudeModelAlias)
        let fastTextModel = (haikuCandidate != model) ? haikuCandidate : nil

        return DiscoveredAPIProvider(
            sourceLabel: "Claude Code settings",
            protocolKind: .anthropicMessages,
            baseURLString: baseURL,
            model: model,
            authMode: authMode,
            secret: secret,
            fastTextModel: fastTextModel
        )
    }

    static func discoverFromEnvironment(_ environment: [String: String]) -> DiscoveredAPIProvider? {
        if let token = nonEmpty(environment["ANTHROPIC_AUTH_TOKEN"]) ?? nonEmpty(environment["ANTHROPIC_API_KEY"]) {
            let authMode: RouterAuthMode = nonEmpty(environment["ANTHROPIC_AUTH_TOKEN"]) != nil ? .bearer : .apiKey
            let base = nonEmpty(environment["ANTHROPIC_BASE_URL"]) ?? "https://api.anthropic.com/v1"
            let model = mapClaudeModelAlias(nonEmpty(environment["ANTHROPIC_DEFAULT_SONNET_MODEL"]) ?? "claude-sonnet-4-6")
            let haikuCandidate = nonEmpty(environment["ANTHROPIC_DEFAULT_HAIKU_MODEL"]).map(mapClaudeModelAlias)
            let fastTextModel = (haikuCandidate != model) ? haikuCandidate : nil
            return DiscoveredAPIProvider(
                sourceLabel: "Environment (Anthropic)",
                protocolKind: .anthropicMessages,
                baseURLString: base,
                model: model,
                authMode: authMode,
                secret: token,
                fastTextModel: fastTextModel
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

    /// Probes strictly loopback local LLM servers (Ollama on `:11434`, LM Studio on `:1234`).
    /// Never connects to non-loopback addresses.
    public static func discoverLocalServers(timeout: TimeInterval = 0.45) async -> [DiscoveredAPIProvider] {
        var found: [DiscoveredAPIProvider] = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout
        cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg)

        // 1. Ollama (http://127.0.0.1:11434/api/tags)
        if let ollamaURL = URL(string: "http://127.0.0.1:11434/api/tags"),
           let (data, resp) = try? await session.data(from: ollamaURL),
           let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let models = obj["models"] as? [[String: Any]],
           let first = models.first?["name"] as? String, !first.isEmpty {
            found.append(DiscoveredAPIProvider(
                sourceLabel: "Ollama (Local)",
                protocolKind: .openAIChatCompletions,
                baseURLString: "http://127.0.0.1:11434/v1",
                model: first,
                authMode: .none,
                secret: ""
            ))
        }

        // 2. LM Studio (http://127.0.0.1:1234/v1/models)
        if let lmURL = URL(string: "http://127.0.0.1:1234/v1/models"),
           let (data, resp) = try? await session.data(from: lmURL),
           let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let models = obj["data"] as? [[String: Any]],
           let first = models.first?["id"] as? String, !first.isEmpty {
            found.append(DiscoveredAPIProvider(
                sourceLabel: "LM Studio (Local)",
                protocolKind: .openAIChatCompletions,
                baseURLString: "http://127.0.0.1:1234/v1",
                model: first,
                authMode: .none,
                secret: ""
            ))
        }

        return found
    }
}
