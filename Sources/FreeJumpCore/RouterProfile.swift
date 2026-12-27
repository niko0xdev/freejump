import Foundation
import Security

public enum RouterProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case anthropicMessages = "anthropic-messages"
    case openAIChatCompletions = "openai-chat-completions"
    case openAIResponses = "openai-responses"

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .anthropicMessages: return "Anthropic Messages"
        case .openAIChatCompletions: return "OpenAI Chat Completions"
        case .openAIResponses: return "OpenAI Responses"
        }
    }
}

public enum RouterAuthMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case bearer
    case apiKey = "api-key"

    public var id: Self { self }

    public var requiresSecret: Bool {
        self != .none
    }

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .bearer: return "Bearer"
        case .apiKey: return "x-api-key"
        }
    }
}

public enum PermissionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case readOnly = "read-only"
    case dryRun = "dry-run"
    case ask
    case auto

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .readOnly: return "Read-only"
        case .dryRun: return "Dry-run"
        case .ask: return "Ask"
        case .auto: return "Auto"
        }
    }
}

public struct ExecutionLimits: Codable, Equatable, Sendable {
    public var timeoutSeconds: TimeInterval
    public var maxPromptBytes: Int
    public var maxOutputBytes: Int
    public var maxLineBytes: Int

    public static let `default` = ExecutionLimits(
        timeoutSeconds: 300,
        maxPromptBytes: 65_536,
        maxOutputBytes: 2_097_152,
        maxLineBytes: 1_048_576
    )

    public init(
        timeoutSeconds: TimeInterval = 300,
        maxPromptBytes: Int = 65_536,
        maxOutputBytes: Int = 2_097_152,
        maxLineBytes: Int = 1_048_576
    ) {
        self.timeoutSeconds = max(0.1, min(timeoutSeconds, 3600))
        self.maxPromptBytes = max(1, min(maxPromptBytes, 1_048_576))
        self.maxOutputBytes = max(1024, min(maxOutputBytes, 33_554_432))
        self.maxLineBytes = max(1024, min(maxLineBytes, 16_777_216))
    }
}

public enum RouterProfileValidationError: String, Error, Equatable, Sendable {
    case emptyName
    case invalidURL
    case unsupportedScheme
    case nonLoopbackHTTP
    case missingHost
    case userInfoForbidden
    case queryForbidden
    case fragmentForbidden
    case invalidModel
    case missingSecret
    case unexpectedSecret
    case invalidSecretCharacters
    case secretTooLong
    case incompatibleProtocol
}

public struct RouterProfileV2: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var protocolKind: RouterProtocol
    public var baseURLString: String
    public var model: String
    public var authMode: RouterAuthMode
    public var permissionMode: PermissionMode
    public var limits: ExecutionLimits
    public var isCLIDefault: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        protocolKind: RouterProtocol,
        baseURLString: String,
        model: String,
        authMode: RouterAuthMode,
        permissionMode: PermissionMode = .ask,
        limits: ExecutionLimits = .default,
        isCLIDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.protocolKind = protocolKind
        self.baseURLString = baseURLString
        self.model = model
        self.authMode = authMode
        self.permissionMode = permissionMode
        self.limits = limits
        self.isCLIDefault = isCLIDefault
    }

    public static func cliDefault(
        permissionMode: PermissionMode = .ask,
        limits: ExecutionLimits = .default
    ) -> RouterProfileV2 {
        RouterProfileV2(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            name: "CLI Default",
            protocolKind: .anthropicMessages,
            baseURLString: "",
            model: "",
            authMode: .none,
            permissionMode: permissionMode,
            limits: limits,
            isCLIDefault: true
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, protocolKind, baseURLString, model, authMode, permissionMode, limits, isCLIDefault
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        protocolKind = try c.decode(RouterProtocol.self, forKey: .protocolKind)
        baseURLString = try c.decode(String.self, forKey: .baseURLString)
        model = try c.decode(String.self, forKey: .model)
        authMode = try c.decode(RouterAuthMode.self, forKey: .authMode)
        permissionMode = try c.decodeIfPresent(PermissionMode.self, forKey: .permissionMode) ?? .ask
        limits = try c.decodeIfPresent(ExecutionLimits.self, forKey: .limits) ?? .default
        isCLIDefault = try c.decodeIfPresent(Bool.self, forKey: .isCLIDefault) ?? false
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return normalized == "localhost"
            || normalized == "127.0.0.1"
            || normalized == "::1"
    }

    public func validatedURL() throws -> URL {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed)
        else {
            throw RouterProfileValidationError.invalidURL
        }

        // Check raw string for empty query '?' or fragment '#' markers that URLComponents may represent as "".
        if components.user != nil || components.password != nil || trimmed.contains("@") && (components.host != nil && trimmed.components(separatedBy: "/").prefix(3).joined(separator: "/").contains("@")) {
            throw RouterProfileValidationError.userInfoForbidden
        }
        if components.query != nil || components.percentEncodedQuery != nil || trimmed.contains("?") {
            throw RouterProfileValidationError.queryForbidden
        }
        if components.fragment != nil || components.percentEncodedFragment != nil || trimmed.contains("#") {
            throw RouterProfileValidationError.fragmentForbidden
        }

        guard let scheme = components.scheme?.lowercased() else {
            throw RouterProfileValidationError.invalidURL
        }
        guard scheme == "https" || scheme == "http" else {
            throw RouterProfileValidationError.unsupportedScheme
        }
        guard let host = components.host, !host.isEmpty else {
            throw RouterProfileValidationError.missingHost
        }
        if scheme == "http" && !Self.isLoopbackHost(host) {
            throw RouterProfileValidationError.nonLoopbackHTTP
        }
        guard let url = components.url else {
            throw RouterProfileValidationError.invalidURL
        }
        return url
    }

    public func validate(secret: String? = nil, for agent: AgentKind? = nil) throws {
        if isCLIDefault {
            return
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RouterProfileValidationError.emptyName
        }
        _ = try validatedURL()

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedModel.range(
            of: #"^[A-Za-z0-9._:/-]{1,160}$"#,
            options: .regularExpression
        ) != nil else {
            throw RouterProfileValidationError.invalidModel
        }

        if let secret {
            try Self.validateSecret(secret, authMode: authMode)
        }

        if let agent, !agent.supportedProtocols.contains(protocolKind) {
            throw RouterProfileValidationError.incompatibleProtocol
        }
    }

    public static func validateSecret(_ secret: String, authMode: RouterAuthMode) throws {
        switch authMode {
        case .none:
            if !secret.isEmpty {
                throw RouterProfileValidationError.unexpectedSecret
            }
        case .bearer, .apiKey:
            guard !secret.isEmpty else {
                throw RouterProfileValidationError.missingSecret
            }
            guard secret.utf8.count <= 4096 else {
                throw RouterProfileValidationError.secretTooLong
            }
            guard secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw RouterProfileValidationError.invalidSecretCharacters
            }
        }
    }

    /// Safe redacted diagnostics dictionary (never includes secrets, prompts, or document contents).
    public func redactedDiagnostics(for agent: AgentKind? = nil) -> [String: String] {
        var hostDisplay = "invalid"
        var schemeDisplay = "invalid"
        if let url = try? validatedURL(), let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            schemeDisplay = components.scheme?.lowercased() ?? "invalid"
            hostDisplay = components.host ?? "invalid"
            if let port = components.port {
                hostDisplay += ":\(port)"
            }
        }
        var dict: [String: String] = [
            "profile_id": id.uuidString,
            "name": name,
            "protocol": protocolKind.rawValue,
            "scheme": schemeDisplay,
            "host": hostDisplay,
            "model": model,
            "auth_mode": authMode.rawValue,
            "permission_mode": permissionMode.rawValue,
            "timeout_seconds": String(Int(limits.timeoutSeconds)),
            "max_prompt_bytes": String(limits.maxPromptBytes),
            "max_output_bytes": String(limits.maxOutputBytes),
            "credential_configured": authMode.requiresSecret ? "redacted" : "not_required"
        ]
        if let agent {
            dict["agent"] = agent.rawValue
            dict["compatible"] = String(agent.supportedProtocols.contains(protocolKind))
        }
        return dict
    }

    public static func exportDiagnosticsJSON(
        profiles: [RouterProfileV2],
        agents: [AgentDescriptor] = [],
        accessibilityTrusted: Bool? = nil
    ) -> String {
        var payload: [String: Any] = [
            "profiles": profiles.map { $0.redactedDiagnostics() },
            "agents": agents.map { desc in
                [
                    "kind": desc.kind.rawValue,
                    "installed": desc.executablePath != nil,
                    "version": desc.version ?? "unknown",
                    "supported_range": desc.supportedVersionRange,
                    "status": desc.status.rawValue,
                    "mcp_supported": desc.capabilities.mcp,
                    "protocols": desc.capabilities.supportedProtocols.map(\.rawValue)
                ] as [String: Any]
            }
        ]
        if let accessibilityTrusted {
            payload["accessibility_trusted"] = accessibilityTrusted
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        ), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

public protocol RouterCredentialStore: Sendable {
    func read(profileID: UUID) throws -> String
    func write(_ secret: String, profileID: UUID) throws
    func remove(profileID: UUID)
}

public enum RouterCredentialError: Error, Equatable, Sendable {
    case missingSecret
    case invalidSecret
    case keychainFailure(Int32)
}

public struct KeychainCredentialStore: RouterCredentialStore {
    public static let defaultService = "io.github.niko0xdev.freejump.router"
    public static let legacyService = "dev.freejump.router"

    public let service: String

    public init(service: String = KeychainCredentialStore.defaultService) {
        self.service = service
    }

    private func baseQuery(account: String, service: String? = nil) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service ?? self.service,
            kSecAttrAccount as String: account
        ]
    }

    public func read(profileID: UUID) throws -> String {
        try readRaw(account: profileID.uuidString, service: service)
    }

    public func write(_ secret: String, profileID: UUID) throws {
        guard !secret.isEmpty,
              secret.utf8.count <= 4096,
              secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw RouterCredentialError.invalidSecret
        }
        try writeRaw(secret, account: profileID.uuidString, service: service)
    }

    public func remove(profileID: UUID) {
        _ = SecItemDelete(baseQuery(account: profileID.uuidString) as CFDictionary)
    }

    public func readLegacy(account: String) throws -> String {
        try readRaw(account: account, service: Self.legacyService)
    }

    public func removeLegacy(account: String) {
        _ = SecItemDelete(baseQuery(account: account, service: Self.legacyService) as CFDictionary)
    }

    private func readRaw(account: String, service: String) throws -> String {
        var query = baseQuery(account: account, service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            throw RouterCredentialError.missingSecret
        }
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            throw RouterCredentialError.keychainFailure(status)
        }
        return text
    }

    private func writeRaw(_ secret: String, account: String, service: String) throws {
        let query = baseQuery(account: account, service: service)
        let value = [kSecValueData as String: Data(secret.utf8)]
        let updateStatus = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            let addStatus = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
            if addStatus == errSecSuccess { return }
            throw RouterCredentialError.keychainFailure(addStatus)
        }
        throw RouterCredentialError.keychainFailure(updateStatus)
    }
}

public final class InMemoryCredentialStore: RouterCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: String] = [:]

    public init(_ initial: [UUID: String] = [:]) {
        self.storage = initial
    }

    public func read(profileID: UUID) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let value = storage[profileID] else {
            throw RouterCredentialError.missingSecret
        }
        return value
    }

    public func write(_ secret: String, profileID: UUID) throws {
        guard !secret.isEmpty,
              secret.utf8.count <= 4096,
              secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw RouterCredentialError.invalidSecret
        }
        lock.lock()
        defer { lock.unlock() }
        storage[profileID] = secret
    }

    public func remove(profileID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: profileID)
    }
}

public enum RouterProfileStore {
    public static let profilesDefaultsKey = "io.github.niko0xdev.freejump.router-profiles"
    public static let selectedProfileKey = "io.github.niko0xdev.freejump.selected-router-profile"
    public static let selectedAgentKey = "io.github.niko0xdev.freejump.selected-agent"
    public static let selectedWorkspaceKey = "io.github.niko0xdev.freejump.selected-workspace"
    public static let legacyProfileDefaultsKey = "dev.freejump.router-profile"
    public static let migrationFlagKey = "io.github.niko0xdev.freejump.migrated-v04"

    private struct LegacySavedRouter: Codable {
        var executablePath: String?
        var baseURL: String?
        var model: String?
        var auth: String?
    }

    public static func loadProfiles(
        defaults: UserDefaults = .standard,
        credentials: (any RouterCredentialStore)? = nil,
        migrateLegacy: Bool = true
    ) -> [RouterProfileV2] {
        if let data = defaults.data(forKey: profilesDefaultsKey),
           let decoded = try? JSONDecoder().decode([RouterProfileV2].self, from: data),
           !decoded.isEmpty {
            return decoded
        }

        if migrateLegacy, !defaults.bool(forKey: migrationFlagKey),
           let legacyData = defaults.data(forKey: legacyProfileDefaultsKey),
           let legacy = try? JSONDecoder().decode(LegacySavedRouter.self, from: legacyData),
           let baseURL = legacy.baseURL, !baseURL.isEmpty,
           let model = legacy.model, !model.isEmpty {
            let authMode: RouterAuthMode = (legacy.auth == "apiKey") ? .apiKey : .bearer
            let migrated = RouterProfileV2(
                name: "Migrated Router",
                protocolKind: .anthropicMessages,
                baseURLString: baseURL,
                model: model,
                authMode: authMode,
                permissionMode: .ask
            )
            if let keychain = credentials as? KeychainCredentialStore {
                let legacyScope = "\(legacy.auth ?? "bearer")|\(baseURL)"
                if let secret = try? keychain.readLegacy(account: legacyScope) {
                    try? keychain.write(secret, profileID: migrated.id)
                    keychain.removeLegacy(account: legacyScope)
                }
            }
            saveProfiles([migrated], defaults: defaults)
            defaults.set(migrated.id.uuidString, forKey: selectedProfileKey)
            defaults.set(true, forKey: migrationFlagKey)
            return [migrated]
        }

        return []
    }

    public static func saveProfiles(_ profiles: [RouterProfileV2], defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: profilesDefaultsKey)
        }
    }
}

/// Redacts known secrets from any emitted text string, holding back potential partial prefixes at boundaries.
public struct SecretRedactor: Sendable {
    private let secretBytes: [UInt8]
    private var accumulated = Data()
    private var emittedCount = 0

    public init(secret: String) {
        self.secretBytes = Array(secret.utf8)
    }

    public mutating func ingest(_ chunk: String) -> String {
        guard !secretBytes.isEmpty else { return chunk }
        accumulated.append(contentsOf: chunk.utf8)
        let redacted = Self.replaceAll(in: Array(accumulated), needle: secretBytes)
        let maxPrefix = min(redacted.count, secretBytes.count - 1)
        var held = maxPrefix
        while held > 0 && !redacted.suffix(held).elementsEqual(secretBytes.prefix(held)) {
            held -= 1
        }
        let safeCount = max(0, redacted.count - held)
        guard safeCount > emittedCount else {
            return ""
        }
        let slice = redacted[emittedCount..<safeCount]
        emittedCount = safeCount
        return String(decoding: slice, as: UTF8.self)
    }

    public mutating func flush() -> String {
        guard !secretBytes.isEmpty else { return "" }
        let redacted = Self.replaceAll(in: Array(accumulated), needle: secretBytes)
        guard redacted.count > emittedCount else { return "" }
        let slice = redacted[emittedCount..<redacted.count]
        emittedCount = redacted.count
        return String(decoding: slice, as: UTF8.self)
    }

    public static func redact(_ text: String, secret: String) -> String {
        guard !secret.isEmpty else { return text }
        return text.replacingOccurrences(of: secret, with: "[REDACTED]")
    }

    private static let secretPatternRegexes: [NSRegularExpression] = [
        #"\b(?:sk-|sk_|ghp_|gho_|ghu_|ghs_|ghr_|xoxb-|xoxp-|xoxa-|AKIA|AIza)[A-Za-z0-9_-]{8,}\b"#,
        #"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
        #"(?i)\b(?:bearer|token|api[_-]?key|password|passwd|pass[-_ ]?phrase|pass[-_ ]?code|pwd|secret)\s*[:=]\s*[^\s"']{6,}"#,
        #"(?i)\bauthorization\s*:\s*[A-Za-z0-9._-]+\s+[^\s"']{6,}"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Redacts well-known API keys, JWTs, bearer tokens, and optional active secret.
    public static func redactPatterns(_ text: String, activeSecret: String = "") -> String {
        var out = redact(text, secret: activeSecret)
        for regex in secretPatternRegexes {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "[REDACTED]")
        }
        return out
    }

    private static let replacement = Array("[REDACTED]".utf8)

    private static func replaceAll(in haystack: [UInt8], needle: [UInt8]) -> [UInt8] {
        guard !needle.isEmpty, haystack.count >= needle.count else { return haystack }
        var result: [UInt8] = []
        result.reserveCapacity(haystack.count)
        var i = 0
        while i < haystack.count {
            if i + needle.count <= haystack.count &&
                haystack[i..<(i + needle.count)].elementsEqual(needle) {
                result.append(contentsOf: replacement)
                i += needle.count
            } else {
                result.append(haystack[i])
                i += 1
            }
        }
        return result
    }
}
