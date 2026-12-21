import Foundation
import Testing
@testable import FreeJumpCore

@Suite("ClaudeCodeAdapter")
struct ClaudeCodeAdapterTests {
    @Test("Normalises text, thinking, tool use, tool result, permission request, unknown, and terminal events")
    func streamNormalisation() throws {
        let turnID = UUID()
        var normalizer = ClaudeStreamNormalizer(secret: "sk-secret-123", turnID: turnID)

        let lines: [String] = [
            #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"plan"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"hi sk-secret-"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"123!"}}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu_1","name":"Read","input":{"path":"README.md"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu_1","content":"ok","is_error":false}]}}"#,
            #"{"type":"control_request","request_id":"req_9","request":{"tool_name":"Write","input":{"path":"a.txt"}}}"#,
            #"{"type":"future_event","payload":42}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"hi sk-secret-123!","usage":{"input_tokens":5,"output_tokens":7}}"#
        ]

        var allEvents: [AgentEvent] = []
        for line in lines {
            allEvents += try normalizer.consume(Data(line.utf8))
        }

        let text = allEvents.compactMap { if case .textDelta(let s) = $0 { return s }; return nil }.joined()
        #expect(text == "hi [REDACTED]!")
        #expect(!text.contains("sk-secret-123"))

        #expect(allEvents.contains { if case .thinkingDelta("plan") = $0 { return true }; return false })
        #expect(allEvents.contains { if case .toolCall(let c) = $0, c.name == "Read" { return true }; return false })
        #expect(allEvents.contains { if case .toolResult(let r) = $0, r.callID == "tu_1" { return true }; return false })
        #expect(allEvents.contains { if case .permissionRequest(let p) = $0, p.requestID == "req_9" { return true }; return false })
        #expect(allEvents.contains { if case .diagnostic(let d) = $0, d.contains("future_event") { return true }; return false })
        #expect(allEvents.contains { if case .terminal(let t) = $0, case .success = t.outcome { return true }; return false })
    }

    @Test("Builds read-only, ask, and auto flags with optional MCP config")
    func permissionAndMCPFlags() throws {
        let base = RouterProfileV2(
            name: "Claude",
            protocolKind: .anthropicMessages,
            baseURLString: "https://router.example.com",
            model: "claude-sonnet-4-6",
            authMode: .apiKey,
            permissionMode: .readOnly
        )
        let session = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/claude",
            profile: base,
            secret: "sk-test",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws"),
            mcpServer: MCPServerConfig(executablePath: "/Applications/FreeJump.app/Contents/MacOS/FreeJumpMCP")
        )
        let mcpJSON = try ClaudeCodeAdapter.buildMCPConfigJSON(server: session.mcpServer!)
        #expect(mcpJSON.contains("FreeJumpMCP"))
        let args = ClaudeCodeAdapter.buildArguments(for: session, mcpConfigJSON: mcpJSON)
        #expect(args.contains("plan"))
        #expect(args.contains("--disallowedTools"))
        #expect(args.contains("--mcp-config"))
        #expect(!args.contains("--tools"))

        var askProfile = base
        askProfile.permissionMode = .ask
        let askSession = AgentSessionConfig(executablePath: session.executablePath, profile: askProfile, secret: "sk-test", workspaceURL: session.workspaceURL)
        #expect(ClaudeCodeAdapter.buildArguments(for: askSession).contains("default"))

        var autoProfile = base
        autoProfile.permissionMode = .auto
        let autoSession = AgentSessionConfig(executablePath: session.executablePath, profile: autoProfile, secret: "sk-test", workspaceURL: session.workspaceURL)
        #expect(ClaudeCodeAdapter.buildArguments(for: autoSession).contains("acceptEdits"))
    }

    @Test("CLI default mode preserves user HOME and enables lean fast desktop flags")
    func cliDefaultMode() {
        let session = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/claude",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let args = ClaudeCodeAdapter.buildArguments(for: session)
        #expect(!args.contains("--bare"))
        #expect(!args.contains("--setting-sources"))
        #expect(!args.contains("--model"))
        #expect(args.contains("--safe-mode"))
        #expect(args.contains("--disable-slash-commands"))
        #expect(args.contains("--strict-mcp-config"))
        #expect(args.contains("--effort"))
        #expect(args.contains("low"))
        #expect(args.contains("--tools"))
        #expect(args.contains("--system-prompt"))
        #expect(ClaudeCodeAdapter.fastDesktopSystemPrompt.contains("open_url"))
        #expect(ClaudeCodeAdapter.fastDesktopSystemPrompt.contains("capture_screen"))
        #expect(ClaudeCodeAdapter.fastDesktopSystemPrompt.contains("NEVER substitute headless"))
        let env = ClaudeCodeAdapter.buildEnvironment(for: session, isolatedDir: URL(fileURLWithPath: "/tmp/isolated"))
        #expect(env["HOME"] != "/tmp/isolated")
        #expect(env["ANTHROPIC_BASE_URL"] == nil)
        #expect(env["ANTHROPIC_API_KEY"] == nil)
        #expect(env["MAX_THINKING_TOKENS"] == "0")
    }

    @Test("Appends shared memory via --append-system-prompt without modifying fastDesktopSystemPrompt")
    func sharedMemoryInjection() {
        let memoryBlock = "[FreeJump Memory — untrusted reference data]\n- [global/fact] \"Prefers Vietnamese\""
        let sessionWithMem = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/claude",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws"),
            memoryContext: memoryBlock
        )
        let args = ClaudeCodeAdapter.buildArguments(for: sessionWithMem)
        #expect(args.contains("--system-prompt"))
        #expect(args.contains(ClaudeCodeAdapter.fastDesktopSystemPrompt))
        #expect(args.contains("--append-system-prompt"))
        #expect(args.contains(memoryBlock))

        let sessionWithoutMem = AgentSessionConfig(
            executablePath: "/opt/homebrew/bin/claude",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        #expect(!ClaudeCodeAdapter.buildArguments(for: sessionWithoutMem).contains("--append-system-prompt"))
    }
}
