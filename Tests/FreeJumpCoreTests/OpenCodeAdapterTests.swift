import Foundation
import Testing
@testable import FreeJumpCore

@Suite("OpenCodeAdapter")
struct OpenCodeAdapterTests {
    @Test("Normalises text, tool, diagnostic, and terminal events")
    func streamNormalisation() throws {
        let turnID = UUID()
        var normalizer = OpenCodeStreamNormalizer(secret: "sk-oc-secret", turnID: turnID)

        let lines: [String] = [
            #"{"type":"step_start","sessionID":"ses_42","part":{}}"#,
            #"{"type":"reasoning","sessionID":"ses_42","part":{"text":"thinking"}}"#,
            #"{"type":"tool_use","sessionID":"ses_42","part":{"callID":"c1","tool":"read","state":{"status":"pending","input":{"file":"a.swift"}}}}"#,
            #"{"type":"tool_use","sessionID":"ses_42","part":{"callID":"c1","tool":"read","state":{"status":"completed","output":"ok sk-oc-secret"}}}"#,
            #"{"type":"text","sessionID":"ses_42","part":{"text":"Finished"}}"#,
            #"{"type":"other_event","sessionID":"ses_42","part":{}}"#,
            #"{"type":"step_finish","sessionID":"ses_42","part":{"reason":"stop","tokens":{"input":8,"output":2}}}"#
        ]

        var allEvents: [AgentEvent] = []
        for line in lines {
            allEvents += try normalizer.consume(Data(line.utf8))
        }

        #expect(normalizer.discoveredSessionID == "ses_42")
        #expect(allEvents.contains { if case .thinkingDelta("thinking") = $0 { return true }; return false })
        #expect(allEvents.contains { if case .toolCall(let c) = $0, c.name == "read" { return true }; return false })
        #expect(allEvents.contains {
            if case .toolResult(let r) = $0, r.outputSummary.contains("[REDACTED]") { return true }
            return false
        })
        #expect(allEvents.contains { if case .textDelta("Finished") = $0 { return true }; return false })
        #expect(allEvents.contains { if case .diagnostic(let d) = $0, d.contains("other_event") { return true }; return false })
        #expect(allEvents.contains { if case .terminal(let t) = $0, case .success = t.outcome { return true }; return false })
    }

    @Test("Builds isolated provider configs for both Anthropic and OpenAI protocols")
    func configGeneration() throws {
        let anthropic = RouterProfileV2(
            name: "Anthropic",
            protocolKind: .anthropicMessages,
            baseURLString: "http://127.0.0.1:8080",
            model: "claude-sonnet-4-6",
            authMode: .apiKey,
            permissionMode: .readOnly
        )
        let s1 = AgentSessionConfig(
            executablePath: "/Users/test/.bun/bin/opencode",
            profile: anthropic,
            secret: "sk-a",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws"),
            mcpServer: MCPServerConfig(executablePath: "/tmp/FreeJumpMCP")
        )
        let c1 = try OpenCodeAdapter.buildConfigJSON(for: s1)
        #expect(c1.contains("@ai-sdk/anthropic"))
        #expect(c1.contains("\"edit\":\"deny\""))
        #expect(c1.contains("FreeJumpMCP"))
        #expect(!c1.contains("sk-a"))

        let openai = RouterProfileV2(
            name: "OpenAI",
            protocolKind: .openAIChatCompletions,
            baseURLString: "http://127.0.0.1:8081/v1",
            model: "gpt-4.1",
            authMode: .bearer,
            permissionMode: .ask
        )
        let s2 = AgentSessionConfig(
            executablePath: "/Users/test/.bun/bin/opencode",
            profile: openai,
            secret: "sk-o",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let c2 = try OpenCodeAdapter.buildConfigJSON(for: s2)
        #expect(c2.contains("@ai-sdk/openai-compatible"))
        #expect(c2.contains("\"edit\":\"ask\""))
        #expect(!c2.contains("sk-o"))
    }

    @Test("CLI default mode preserves user config and injects MCP via OPENCODE_CONFIG_CONTENT")
    func cliDefaultMode() {
        let session = AgentSessionConfig(
            executablePath: "/Users/test/.bun/bin/opencode",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws"),
            mcpServer: MCPServerConfig(executablePath: "/tmp/FreeJumpMCP")
        )
        let args = OpenCodeAdapter.buildArguments(for: session, prompt: "hi")
        #expect(!args.contains("--model"))
        #expect(args.contains("--standalone"))
        let warmArgs = OpenCodeAdapter.buildArguments(for: session, serverURL: "http://127.0.0.1:4321", prompt: "hi")
        #expect(warmArgs.contains("--server"))
        #expect(!warmArgs.contains("--standalone"))
        let env = OpenCodeAdapter.buildEnvironment(
            for: session,
            isolatedDir: URL(fileURLWithPath: "/tmp/isolated"),
            configPath: URL(fileURLWithPath: "/tmp/isolated/opencode.json"),
            serverPassword: "pw123"
        )
        #expect(env["HOME"] != "/tmp/isolated")
        #expect(env["OPENCODE_CONFIG"] != "/tmp/isolated/opencode.json")
        #expect(env["OPENCODE_CONFIG_CONTENT"]?.contains("FreeJumpMCP") == true)
        #expect(env["OPENCODE_PASSWORD"] == "pw123")
    }

    @Test("Prefixes shared memory without altering user request and skips prefix when disabled")
    func composePromptWithMemory() {
        let userText = "Check repo status and summarise changes verbatim."
        let mem = "[FreeJump Memory]\n- [global/fact] \"Prefers concise replies\""
        let withMem = OpenCodeAdapter.composePrompt(userPrompt: userText, includeDesktopInstruction: false, memoryBlock: mem)
        #expect(withMem.hasPrefix(mem))
        #expect(withMem.hasSuffix(userText))

        let withoutMem = OpenCodeAdapter.composePrompt(userPrompt: userText, includeDesktopInstruction: false, memoryBlock: nil)
        #expect(withoutMem == userText)
    }
}
