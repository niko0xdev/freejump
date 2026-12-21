import Foundation
import Testing
@testable import FreeJumpCore

@Suite("CodexAdapter")
struct CodexAdapterTests {
    @Test("Normalises thread, reasoning, shell command, agent message, error, and terminal events")
    func streamNormalisation() throws {
        let turnID = UUID()
        var normalizer = CodexStreamNormalizer(secret: "sk-codex-secret", turnID: turnID)

        let lines: [String] = [
            #"{"type":"thread.started","thread_id":"thr_123"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.completed","item":{"id":"i1","type":"reasoning","text":"checking files"}}"#,
            #"{"type":"item.started","item":{"id":"i2","type":"command_execution","command":"ls -la"}}"#,
            #"{"type":"item.completed","item":{"id":"i2","type":"command_execution","aggregated_output":"README.md sk-codex-secret","exit_code":0}}"#,
            #"{"type":"item.completed","item":{"id":"i3","type":"agent_message","text":"All done"}}"#,
            #"{"type":"unknown.future","x":1}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":11,"output_tokens":4}}"#
        ]

        var allEvents: [AgentEvent] = []
        for line in lines {
            allEvents += try normalizer.consume(Data(line.utf8))
        }

        #expect(normalizer.discoveredThreadID == "thr_123")
        #expect(allEvents.contains { if case .thinkingDelta("checking files") = $0 { return true }; return false })
        #expect(allEvents.contains { if case .toolCall(let c) = $0, c.name == "shell" { return true }; return false })
        #expect(allEvents.contains {
            if case .toolResult(let r) = $0, r.outputSummary.contains("[REDACTED]") && !r.outputSummary.contains("sk-codex-secret") { return true }
            return false
        })
        #expect(allEvents.contains { if case .textDelta("All done") = $0 { return true }; return false })
        #expect(allEvents.contains { if case .diagnostic(let d) = $0, d.contains("unknown.future") { return true }; return false })
        #expect(allEvents.contains { if case .terminal(let t) = $0, case .success = t.outcome { return true }; return false })
    }

    @Test("Builds isolated sandbox, router provider, and MCP flags")
    func argumentsAndEnvironment() {
        let profile = RouterProfileV2(
            name: "OpenAI",
            protocolKind: .openAIResponses,
            baseURLString: "http://127.0.0.1:8080/v1",
            model: "gpt-5",
            authMode: .bearer,
            permissionMode: .readOnly
        )
        let session = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/codex",
            profile: profile,
            secret: "sk-local",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws"),
            mcpServer: MCPServerConfig(executablePath: "/tmp/FreeJumpMCP")
        )
        let args = CodexAdapter.buildArguments(for: session)
        #expect(args.contains("exec"))
        #expect(args.contains("--json"))
        #expect(args.contains("--ignore-user-config"))
        #expect(args.contains("read-only"))
        #expect(args.contains { $0.contains("model_providers.freejump.base_url=") })
        #expect(args.contains { $0.contains("mcp_servers.freejump.command=") })
        #expect(args.contains { $0.contains("developer_instructions=") && $0.contains("open_url") })
        #expect(args.last == "-")

        let resumeArgs = CodexAdapter.buildArguments(for: session, resumeThreadID: "thr_123")
        #expect(resumeArgs.contains("resume"))
        #expect(resumeArgs.contains("thr_123"))

        let env = CodexAdapter.buildEnvironment(for: session, isolatedDir: URL(fileURLWithPath: "/tmp/isolated"))
        #expect(env["CODEX_HOME"] == "/tmp/isolated")
        #expect(env["FREEJUMP_ROUTER_KEY"] == "sk-local")
    }

    @Test("CLI default mode preserves user config/HOME and omits provider overrides")
    func cliDefaultMode() {
        let session = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/codex",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let args = CodexAdapter.buildArguments(for: session)
        #expect(!args.contains("--ignore-user-config"))
        #expect(!args.contains("--ignore-rules"))
        #expect(!args.contains("-m"))
        #expect(!args.contains { $0.contains("model_provider=") })
        let env = CodexAdapter.buildEnvironment(for: session, isolatedDir: URL(fileURLWithPath: "/tmp/isolated"))
        #expect(env["CODEX_HOME"] != "/tmp/isolated")
        #expect(env["HOME"] != "/tmp/isolated")
        #expect(env["FREEJUMP_ROUTER_KEY"] == nil)
    }

    @Test("Injects shared memory with safe TOML escaping for quotes, newlines, and backslashes")
    func sharedMemoryAndTomlEscaping() {
        let hostileMemory = "Line 1 with \"quotes\" and \\backslash\\\nLine 2\twith tab"
        let session = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/codex",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws"),
            memoryContext: hostileMemory
        )
        let args = CodexAdapter.buildArguments(for: session)
        let devArg = args.first { $0.hasPrefix("developer_instructions=") }
        #expect(devArg != nil)
        #expect(devArg!.contains(#"\"quotes\""#))
        #expect(devArg!.contains(#"\\backslash\\"#))
        #expect(devArg!.contains(#"\nLine 2\twith tab"#))
        #expect(!devArg!.contains("\n"))

        let disabledSession = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/codex",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let disabledArgs = CodexAdapter.buildArguments(for: disabledSession)
        #expect(!disabledArgs.contains { $0.hasPrefix("developer_instructions=") })
    }
}
