import Foundation

public enum AgentKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claudeCode = "claude-code"
    case codex
    case openCode = "opencode"
    case pi
    case geminiCLI = "gemini-cli"

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .openCode: return "OpenCode"
        case .pi: return "Pi"
        case .geminiCLI: return "Gemini CLI"
        }
    }

    public var defaultExecutableName: String {
        switch self {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .openCode: return "opencode"
        case .pi: return "pi"
        case .geminiCLI: return "gemini"
        }
    }

    public var supportedVersionRange: String {
        switch self {
        case .claudeCode: return ">= 2.0.0"
        case .codex: return ">= 0.100.0"
        case .openCode: return ">= 1.0.0"
        case .pi: return ">= 0.1.0 (pi-coding-agent)"
        case .geminiCLI: return ">= 0.1.0"
        }
    }

    public var supportedProtocols: [RouterProtocol] {
        switch self {
        case .claudeCode:
            return [.anthropicMessages]
        case .codex:
            return [.openAIResponses, .openAIChatCompletions]
        case .openCode:
            return [.anthropicMessages, .openAIChatCompletions, .openAIResponses]
        case .pi:
            return [.anthropicMessages, .openAIChatCompletions, .openAIResponses]
        case .geminiCLI:
            return [.openAIChatCompletions]
        }
    }

    public var defaultCapabilities: AgentCapabilities {
        switch self {
        case .claudeCode:
            return AgentCapabilities(
                streaming: true,
                mcp: true,
                permissionModes: [.readOnly, .dryRun, .ask, .auto],
                sessionResume: true,
                supportedProtocols: supportedProtocols
            )
        case .codex:
            return AgentCapabilities(
                streaming: true,
                mcp: true,
                permissionModes: [.readOnly, .dryRun, .ask, .auto],
                sessionResume: true,
                supportedProtocols: supportedProtocols
            )
        case .openCode:
            return AgentCapabilities(
                streaming: true,
                mcp: true,
                permissionModes: [.readOnly, .dryRun, .ask, .auto],
                sessionResume: true,
                supportedProtocols: supportedProtocols
            )
        case .pi:
            return AgentCapabilities(
                streaming: true,
                mcp: false,
                permissionModes: [.readOnly, .dryRun, .ask, .auto],
                sessionResume: true,
                supportedProtocols: supportedProtocols
            )
        case .geminiCLI:
            return AgentCapabilities(
                streaming: true,
                mcp: false,
                permissionModes: [.readOnly, .dryRun, .ask, .auto],
                sessionResume: false,
                supportedProtocols: supportedProtocols
            )
        }
    }
}

public struct AgentCapabilities: Codable, Equatable, Sendable {
    public var streaming: Bool
    public var mcp: Bool
    public var permissionModes: [PermissionMode]
    public var sessionResume: Bool
    public var supportedProtocols: [RouterProtocol]

    public init(
        streaming: Bool,
        mcp: Bool,
        permissionModes: [PermissionMode],
        sessionResume: Bool,
        supportedProtocols: [RouterProtocol]
    ) {
        self.streaming = streaming
        self.mcp = mcp
        self.permissionModes = permissionModes
        self.sessionResume = sessionResume
        self.supportedProtocols = supportedProtocols
    }
}

public enum AgentProbeStatus: String, Codable, Equatable, Sendable {
    case available
    case missing
    case probeFailed = "probe-failed"
    case unsupportedVersion = "unsupported-version"
}

public struct AgentDescriptor: Identifiable, Codable, Equatable, Sendable {
    public var id: AgentKind { kind }
    public let kind: AgentKind
    public let executablePath: String?
    public let version: String?
    public let supportedVersionRange: String
    public let status: AgentProbeStatus
    public let capabilities: AgentCapabilities
    public let remediationHint: String?

    public init(
        kind: AgentKind,
        executablePath: String?,
        version: String?,
        supportedVersionRange: String,
        status: AgentProbeStatus,
        capabilities: AgentCapabilities,
        remediationHint: String? = nil
    ) {
        self.kind = kind
        self.executablePath = executablePath
        self.version = version
        self.supportedVersionRange = supportedVersionRange
        self.status = status
        self.capabilities = capabilities
        self.remediationHint = remediationHint
    }
}

public struct AgentProbeResult: Equatable, Sendable {
    public let status: AgentProbeStatus
    public let executablePath: String?
    public let version: String?
    public let rawOutput: String?

    public init(
        status: AgentProbeStatus,
        executablePath: String?,
        version: String?,
        rawOutput: String? = nil
    ) {
        self.status = status
        self.executablePath = executablePath
        self.version = version
        self.rawOutput = rawOutput
    }
}

public struct MCPServerConfig: Equatable, Sendable {
    public let name: String
    public let executablePath: String
    public let arguments: [String]
    public let environment: [String: String]

    public init(
        name: String = "freejump",
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) {
        self.name = name
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
    }
}

public struct AgentSessionConfig: Equatable, Sendable {
    public let sessionID: UUID
    public let generation: UInt64
    public let executablePath: String
    public let profile: RouterProfileV2
    public let secret: String
    public let workspaceURL: URL
    public let mcpServer: MCPServerConfig?
    public let memoryContext: String?

    public init(
        sessionID: UUID = UUID(),
        generation: UInt64 = 1,
        executablePath: String,
        profile: RouterProfileV2,
        secret: String,
        workspaceURL: URL,
        mcpServer: MCPServerConfig? = nil,
        memoryContext: String? = nil
    ) {
        self.sessionID = sessionID
        self.generation = generation
        self.executablePath = executablePath
        self.profile = profile
        self.secret = secret
        self.workspaceURL = workspaceURL
        self.mcpServer = mcpServer
        self.memoryContext = memoryContext
    }
}

public struct AgentTurnRequest: Equatable, Sendable {
    public let turnID: UUID
    public let generation: UInt64
    public let prompt: String

    public init(turnID: UUID = UUID(), generation: UInt64, prompt: String) {
        self.turnID = turnID
        self.generation = generation
        self.prompt = prompt
    }
}

public struct ToolCallEvent: Equatable, Sendable {
    public let callID: String
    public let name: String
    public let inputSummary: String

    public init(callID: String, name: String, inputSummary: String) {
        self.callID = callID
        self.name = name
        self.inputSummary = inputSummary
    }
}

public struct ToolResultEvent: Equatable, Sendable {
    public let callID: String
    public let name: String?
    public let outputSummary: String
    public let isError: Bool

    public init(callID: String, name: String? = nil, outputSummary: String, isError: Bool = false) {
        self.callID = callID
        self.name = name
        self.outputSummary = outputSummary
        self.isError = isError
    }
}

public struct PermissionRequestEvent: Equatable, Sendable {
    public let requestID: String
    public let toolName: String
    public let summary: String
    public let isWriteOperation: Bool

    public init(requestID: String, toolName: String, summary: String, isWriteOperation: Bool = true) {
        self.requestID = requestID
        self.toolName = toolName
        self.summary = summary
        self.isWriteOperation = isWriteOperation
    }
}

public struct UsageEvent: Equatable, Sendable {
    public let inputTokens: Int?
    public let outputTokens: Int?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

public enum TerminalOutcome: Equatable, Sendable {
    case success(finalText: String?)
    case failure(code: AgentErrorCode, message: String)
    case cancelled
    case uncertain(message: String)
}

public enum AgentErrorCode: String, Codable, Equatable, Sendable {
    case invalidProfile = "invalid_profile"
    case invalidPrompt = "invalid_prompt"
    case incompatibleProtocol = "incompatible_protocol"
    case launchFailed = "launch_failed"
    case transportFailed = "transport_failed"
    case malformedEvent = "malformed_event"
    case outputLimit = "output_limit"
    case noTerminal = "no_terminal"
    case modelFailure = "model_failure"
    case permissionDenied = "permission_denied"
    case stopped
    case timedOut = "timed_out"
    case unsupported
}

public struct TerminalEvent: Equatable, Sendable {
    public let turnID: UUID
    public let outcome: TerminalOutcome
    public let needsInput: Bool

    public init(turnID: UUID, outcome: TerminalOutcome, needsInput: Bool = false) {
        self.turnID = turnID
        self.outcome = outcome
        self.needsInput = needsInput
    }
}

public enum AgentEvent: Equatable, Sendable {
    case textDelta(String)
    case thinkingDelta(String)
    case toolCall(ToolCallEvent)
    case toolResult(ToolResultEvent)
    case permissionRequest(PermissionRequestEvent)
    case usage(UsageEvent)
    case contextUsage(ContextUsageSnapshot)
    case handoffRequested(HandoffRequest)
    case terminal(TerminalEvent)
    case diagnostic(String)
}

public protocol AgentBackend: Actor {
    nonisolated var kind: AgentKind { get }
    nonisolated var capabilities: AgentCapabilities { get }
    nonisolated var events: AsyncStream<AgentEvent> { get }
    nonisolated var presenceBackend: AgentPresenceBackend { get }

    func probe() async -> AgentProbeResult
    func start(session: AgentSessionConfig) async throws
    func send(turn: AgentTurnRequest) async throws
    func steer(instruction: String) async throws -> Bool
    func respondToPermission(requestID: String, allow: Bool) async throws
    func cancel() async
}

public extension AgentBackend {
    nonisolated var presenceBackend: AgentPresenceBackend {
        AgentPresenceBackend(agentKind: kind)
    }

    /// Default steering returns `false`, signalling `TurnCoordinator` to cancel and restart cleanly
    /// with the combined instruction context.
    func steer(instruction: String) async throws -> Bool {
        false
    }
}

public enum AgentBackendError: Error, Equatable, Sendable {
    case code(AgentErrorCode, String)
    case busy
    case notStarted
    case validation(RouterProfileValidationError)
}

/// Shared NDJSON line buffer with hard line/total caps.
/// Unknown event types are preserved as `.diagnostic` rather than failing the turn;
/// malformed JSON and output-size limit breaches fail the turn.
public struct NDJSONLineBuffer: Sendable {
    public let maxLineBytes: Int
    public let maxTotalBytes: Int
    private var buffer = Data()
    private var totalBytes = 0

    public init(maxLineBytes: Int = 1_048_576, maxTotalBytes: Int = 2_097_152) {
        self.maxLineBytes = maxLineBytes
        self.maxTotalBytes = maxTotalBytes
    }

    public mutating func consume(_ chunk: Data) throws -> [Data] {
        totalBytes += chunk.count
        guard totalBytes <= maxTotalBytes else {
            throw AgentBackendError.code(.outputLimit, "Output exceeded \(maxTotalBytes) bytes.")
        }
        buffer.append(chunk)
        var lines: [Data] = []
        while let newlineIndex = buffer.firstIndex(of: 10) {
            let line = Data(buffer.prefix(upTo: newlineIndex))
            buffer.removeSubrange(...newlineIndex)
            guard line.count <= maxLineBytes else {
                throw AgentBackendError.code(.outputLimit, "Line exceeded \(maxLineBytes) bytes.")
            }
            let trimmed = line.filter { $0 != 13 } // strip CR
            if !trimmed.allSatisfy({ $0 == 32 || $0 == 9 }) && !trimmed.isEmpty {
                lines.append(trimmed)
            }
        }
        guard buffer.count <= maxLineBytes else {
            throw AgentBackendError.code(.outputLimit, "Buffered line exceeded \(maxLineBytes) bytes.")
        }
        return lines
    }

    public mutating func flush() throws -> Data? {
        guard !buffer.isEmpty else { return nil }
        let remaining = buffer
        buffer.removeAll()
        let trimmed = remaining.filter { $0 != 13 }
        guard !trimmed.allSatisfy({ $0 == 32 || $0 == 9 }) && !trimmed.isEmpty else {
            return nil
        }
        guard trimmed.count <= maxLineBytes else {
            throw AgentBackendError.code(.outputLimit, "Final line exceeded \(maxLineBytes) bytes.")
        }
        return trimmed
    }

    public static func decodeObject(_ line: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw AgentBackendError.code(.malformedEvent, "Malformed JSON line in agent output stream.")
        }
        return object
    }
}

/// Deterministic in-memory backend used for unit tests and UI verification.
public actor FakeAgentBackend: AgentBackend {
    public nonisolated let kind: AgentKind
    public nonisolated let capabilities: AgentCapabilities
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation

    public private(set) var startCount = 0
    public private(set) var cancelCount = 0
    public private(set) var lastSession: AgentSessionConfig?
    public private(set) var receivedTurns: [AgentTurnRequest] = []
    public private(set) var permissionResponses: [(requestID: String, allow: Bool)] = []
    public private(set) var turnHistory: [String] = []

    private var probeResult: AgentProbeResult
    private var scriptedHandler: (@Sendable (AgentTurnRequest, [String], AsyncStream<AgentEvent>.Continuation) async -> Void)?

    public init(
        kind: AgentKind = .claudeCode,
        capabilities: AgentCapabilities? = nil,
        probeResult: AgentProbeResult? = nil,
        handler: (@Sendable (AgentTurnRequest, [String], AsyncStream<AgentEvent>.Continuation) async -> Void)? = nil
    ) {
        self.kind = kind
        self.capabilities = capabilities ?? kind.defaultCapabilities
        self.probeResult = probeResult ?? AgentProbeResult(
            status: .available,
            executablePath: "/usr/bin/fake-\(kind.rawValue)",
            version: "1.0.0"
        )
        self.scriptedHandler = handler
        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured
    }

    public func setHandler(
        _ handler: @escaping @Sendable (AgentTurnRequest, [String], AsyncStream<AgentEvent>.Continuation) async -> Void
    ) {
        self.scriptedHandler = handler
    }

    public func probe() async -> AgentProbeResult {
        probeResult
    }

    public func start(session: AgentSessionConfig) async throws {
        startCount += 1
        lastSession = session
        turnHistory = []
    }

    public func send(turn: AgentTurnRequest) async throws {
        receivedTurns.append(turn)
        turnHistory.append(turn.prompt)
        let historySnapshot = turnHistory
        let handler = scriptedHandler
        let cont = continuation
        if let handler {
            Task {
                await handler(turn, historySnapshot, cont)
            }
        } else {
            cont.yield(.textDelta("Echo: \(turn.prompt)"))
            cont.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .success(finalText: "Echo: \(turn.prompt)"))))
        }
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {
        permissionResponses.append((requestID: requestID, allow: allow))
    }

    public func cancel() async {
        cancelCount += 1
        turnHistory = []
    }

    public func emit(_ event: AgentEvent) {
        continuation.yield(event)
    }

    public func finishStream() {
        continuation.finish()
    }
}
