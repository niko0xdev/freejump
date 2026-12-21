import Foundation

/// Zero-key offline demo backend so first-time users can experience FreeJump's
/// floating pill streaming, presence highlights, and safe approval flow without
/// configuring an API key or agent CLI.
public actor DemoFixtureBackend: AgentBackend {
    public nonisolated let kind: AgentKind = .claudeCode
    public nonisolated let capabilities: AgentCapabilities = AgentCapabilities(
        streaming: true,
        mcp: false,
        permissionModes: [.readOnly, .dryRun, .ask, .auto],
        sessionResume: true,
        supportedProtocols: [.anthropicMessages]
    )
    public nonisolated let events: AsyncStream<AgentEvent>
    public nonisolated var presenceBackend: AgentPresenceBackend { .local }

    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let presenceSink: (any AgentPresenceSink)?
    private var cancelled = false

    public init(presenceSink: (any AgentPresenceSink)? = nil) {
        self.presenceSink = presenceSink
        var captured: AsyncStream<AgentEvent>.Continuation!
        self.events = AsyncStream { captured = $0 }
        self.continuation = captured
    }

    public func probe() async -> AgentProbeResult {
        AgentProbeResult(status: .available, executablePath: "freejump://demo", version: "demo")
    }

    public func start(session: AgentSessionConfig) async throws {
        cancelled = false
    }

    public func send(turn: AgentTurnRequest) async throws {
        cancelled = false
        let steps: [(String, AgentPresencePhase, String)] = [
            ("Demo mode active (offline, zero API keys used).\n\n", .thinking, "Thinking (Demo)"),
            ("1. Reading scoped window metadata via macOS Accessibility (passwords masked).\n", .looking, "Scanning Demo window"),
            ("2. Planning safe, verified step with irreversible-action guard enabled.\n", .acting, "Highlighting demo action"),
            ("3. Ready! Configure a CLI or API key in **Settings › Agents** anytime to run live tasks.", .done, "Demo complete")
        ]

        for (idx, (chunk, phase, label)) in steps.enumerated() {
            if cancelled {
                continuation.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .cancelled)))
                return
            }
            presenceSink?.emit(AgentPresenceEvent(
                sequence: UInt64(idx + 1),
                generation: 1,
                phase: phase,
                point: AgentPresencePoint(x: 420 + Double(idx * 40), y: 260),
                targetRect: AgentPresenceRect(x: 340 + Double(idx * 24), y: 220, width: 220, height: 64),
                label: label,
                toolKind: "demo",
                backend: .local
            ))
            continuation.yield(.textDelta(chunk))
            try? await Task.sleep(nanoseconds: 220_000_000)
        }
        continuation.yield(.terminal(TerminalEvent(turnID: turn.turnID, outcome: .success(finalText: "Demo complete (offline)"))))
    }

    public func respondToPermission(requestID: String, allow: Bool) async throws {}

    public func cancel() async {
        cancelled = true
    }
}
