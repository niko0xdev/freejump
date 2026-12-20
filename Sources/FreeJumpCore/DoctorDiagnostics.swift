import Foundation

public enum DoctorCheckStatus: String, Codable, Equatable, Sendable {
    case ok
    case warning
    case failing
}

public struct DoctorCheckItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let category: String
    public let title: String
    public let detail: String
    public let status: DoctorCheckStatus
    public let remediationHint: String?

    public init(
        id: String,
        category: String,
        title: String,
        detail: String,
        status: DoctorCheckStatus,
        remediationHint: String? = nil
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.detail = detail
        self.status = status
        self.remediationHint = remediationHint
    }
}

public struct DoctorReport: Equatable, Sendable {
    public let agents: [AgentDescriptor]
    public let agentChecks: [DoctorCheckItem]
    public let accessibilityCheck: DoctorCheckItem
    public let checkedAt: Date

    public init(
        agents: [AgentDescriptor],
        agentChecks: [DoctorCheckItem],
        accessibilityCheck: DoctorCheckItem,
        checkedAt: Date = Date()
    ) {
        self.agents = agents
        self.agentChecks = agentChecks
        self.accessibilityCheck = accessibilityCheck
        self.checkedAt = checkedAt
    }

    public var allChecks: [DoctorCheckItem] {
        [accessibilityCheck] + agentChecks
    }
}

public enum RouterReachabilityResult: Equatable, Sendable {
    case reachable(statusCode: Int, latencyMs: Int)
    case refused(statusCode: Int, remediationHint: String)
    case unreachable(remediationHint: String)
}

public enum DoctorChecker {
    public static func inspect(
        registry: AgentRegistry,
        accessibilityTrusted: Bool
    ) async -> DoctorReport {
        let descriptors = await registry.discoverAll()
        let agentChecks: [DoctorCheckItem] = descriptors.map { desc in
            let status: DoctorCheckStatus
            let detail: String
            switch desc.status {
            case .available:
                status = .ok
                detail = "\(desc.version ?? "installed") (supported: \(desc.supportedVersionRange)) · \(desc.executablePath ?? "")"
            case .missing:
                status = desc.kind == .pi ? .warning : .failing
                detail = "Not installed (supported: \(desc.supportedVersionRange))"
            case .probeFailed:
                status = .failing
                detail = "Found at \(desc.executablePath ?? ""), but version check failed"
            case .unsupportedVersion:
                status = .warning
                detail = "Detected \(desc.version ?? "unknown"), expected \(desc.supportedVersionRange)"
            }
            return DoctorCheckItem(
                id: "agent-\(desc.kind.rawValue)",
                category: "Agents",
                title: desc.kind.displayName,
                detail: detail,
                status: status,
                remediationHint: desc.remediationHint
            )
        }

        let axCheck = DoctorCheckItem(
            id: "permission-accessibility",
            category: "Permissions",
            title: "Accessibility",
            detail: accessibilityTrusted
                ? "Granted for FreeJump.app"
                : "Not granted for FreeJump.app",
            status: accessibilityTrusted ? .ok : .warning,
            remediationHint: accessibilityTrusted
                ? nil
                : "Open System Settings → Privacy & Security → Accessibility and enable FreeJump.app to allow Mac window control."
        )

        return DoctorReport(
            agents: descriptors,
            agentChecks: agentChecks,
            accessibilityCheck: axCheck
        )
    }

    /// Explicit, user-initiated reachability probe. Makes a minimal HTTP request
    /// without including any user prompt, document content, or logging the secret.
    public static func checkRouterReachability(
        profile: RouterProfileV2,
        secret: String,
        timeoutSeconds: TimeInterval = 10
    ) async -> RouterReachabilityResult {
        let baseURL: URL
        do {
            baseURL = try profile.validatedURL()
            try profile.validate(secret: secret)
        } catch let error as RouterProfileValidationError {
            return .unreachable(remediationHint: validationRemediation(error))
        } catch {
            return .unreachable(remediationHint: "Fix the router profile URL and auth settings before testing.")
        }

        let probeURL: URL
        switch profile.protocolKind {
        case .anthropicMessages:
            probeURL = baseURL.appendingPathComponent("v1/models")
        case .openAIChatCompletions, .openAIResponses:
            if baseURL.path.hasSuffix("/v1") {
                probeURL = baseURL.appendingPathComponent("models")
            } else {
                probeURL = baseURL.appendingPathComponent("v1/models")
            }
        }

        var request = URLRequest(url: probeURL)
        request.httpMethod = "GET"
        request.timeoutInterval = max(1, min(timeoutSeconds, 30))
        switch profile.authMode {
        case .none:
            break
        case .bearer:
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        case .apiKey:
            if profile.protocolKind == .anthropicMessages {
                request.setValue(secret, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else {
                request.setValue(secret, forHTTPHeaderField: "x-api-key")
            }
        }

        let started = Date()
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let latencyMs = Int(Date().timeIntervalSince(started) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return .unreachable(remediationHint: "Router did not return an HTTP response. Verify the base URL.")
            }
            if (200...299).contains(http.statusCode) {
                return .reachable(statusCode: http.statusCode, latencyMs: latencyMs)
            }
            return .refused(statusCode: http.statusCode, remediationHint: httpRemediation(http.statusCode))
        } catch {
            return .unreachable(remediationHint: "Could not reach \(baseURL.host ?? "router"). Verify the URL, local server status, or network connection.")
        }
    }

    public static func validationRemediation(_ error: RouterProfileValidationError) -> String {
        switch error {
        case .emptyName: return "Enter a name for this router profile."
        case .invalidURL: return "Enter a valid router URL (HTTPS, or HTTP for localhost/127.0.0.1/::1 only)."
        case .unsupportedScheme: return "Use https:// (or http:// only on loopback hosts)."
        case .nonLoopbackHTTP: return "Plain HTTP is only allowed for localhost, 127.0.0.1, or ::1. Switch to https://."
        case .missingHost: return "Add a host name to the router URL."
        case .userInfoForbidden: return "Remove username/password credentials from the URL; store secrets in the token field."
        case .queryForbidden: return "Remove query parameters (?...) from the router base URL."
        case .fragmentForbidden: return "Remove URL fragments (#...) from the router base URL."
        case .invalidModel: return "Enter a valid model identifier using letters, numbers, '.', '_', '-', ':', or '/'."
        case .missingSecret: return "Enter the API token required for this auth mode."
        case .unexpectedSecret: return "Clear the token field or switch auth mode from None to Bearer / x-api-key."
        case .invalidSecretCharacters: return "Remove whitespace or control characters from the API token."
        case .secretTooLong: return "Shorten the API token to 4096 bytes or fewer."
        case .incompatibleProtocol: return "Select a router profile protocol supported by the chosen agent."
        }
    }

    private static func httpRemediation(_ status: Int) -> String {
        switch status {
        case 401, 403:
            return "Router rejected the credential (HTTP \(status)). Check the API token and auth header mode (Bearer vs x-api-key)."
        case 404:
            return "Endpoint not found (HTTP 404). Check the base URL path (avoid duplicating /v1) and router protocol."
        case 429:
            return "Router rate-limited the probe (HTTP 429). Wait briefly and try again."
        default:
            return "Router returned HTTP \(status). Check router logs and profile protocol."
        }
    }
}
