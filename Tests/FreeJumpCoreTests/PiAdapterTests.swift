import Foundation
import Testing
@testable import FreeJumpCore

@Suite("PiAdapter")
struct PiAdapterTests {
    @Test("Declares MCP unsupported so Mac control is disabled for Pi sessions")
    func capabilitiesDisableMCP() {
        #expect(AgentKind.pi.defaultCapabilities.mcp == false)
        #expect(AgentKind.pi.defaultCapabilities.streaming == true)
    }

    @Test("Normalises pi-coding-agent JSON mode events")
    func streamNormalisation() throws {
        let turnID = UUID()
        var normalizer = PiStreamNormalizer(secret: "sk-pi-secret", turnID: turnID)

        let lines: [String] = [
            #"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"hmm"}}"#,
            #"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Result sk-pi-secret"}}"#,
            #"{"type":"tool_execution_start","toolCallId":"t1","toolName":"read","args":{"path":"README.md"}}"#,
            #"{"type":"tool_execution_end","toolCallId":"t1","toolName":"read","result":"contents","isError":false}"#,
            #"{"type":"custom_future_event"}"#,
            #"{"type":"agent_end"}"#
        ]

        var allEvents: [AgentEvent] = []
        for line in lines {
            allEvents += try normalizer.consume(Data(line.utf8))
        }

        #expect(allEvents.contains { if case .thinkingDelta("hmm") = $0 { return true }; return false })
        #expect(allEvents.contains {
            if case .textDelta(let s) = $0, s.contains("[REDACTED]") && !s.contains("sk-pi-secret") { return true }
            return false
        })
        #expect(allEvents.contains { if case .toolCall(let c) = $0, c.name == "read" { return true }; return false })
        #expect(allEvents.contains { if case .toolResult(let r) = $0, r.callID == "t1" { return true }; return false })
        #expect(allEvents.contains { if case .diagnostic(let d) = $0, d.contains("custom_future_event") { return true }; return false })
        #expect(allEvents.contains { if case .terminal(let t) = $0, case .success = t.outcome { return true }; return false })
    }

    @Test("Read-only mode restricts Pi tool set")
    func readOnlyArguments() {
        let profile = RouterProfileV2(
            name: "Pi",
            protocolKind: .openAIChatCompletions,
            baseURLString: "http://127.0.0.1:8080/v1",
            model: "local-model",
            authMode: .none,
            permissionMode: .readOnly
        )
        let session = AgentSessionConfig(
            executablePath: "/usr/local/bin/pi",
            profile: profile,
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let args = PiAdapter.buildArguments(for: session, sessionFilePath: "/tmp/pi/session.jsonl", prompt: "hello")
        #expect(args.contains("--mode"))
        #expect(args.contains("json"))
        #expect(args.contains("--tools"))
        #expect(args.contains("read,grep,find,ls"))
        #expect(args.contains("--provider"))
        #expect(args.contains("freejump"))
        #expect(args.contains("--offline"))
    }

    @Test("Builds isolated models.json and surfaces stopReason error")
    func modelsJSONAndErrorStopReason() throws {
        let profile = RouterProfileV2(
            name: "Pi",
            protocolKind: .openAIChatCompletions,
            baseURLString: "http://127.0.0.1:8080/v1",
            model: "local-model",
            authMode: .bearer
        )
        let session = AgentSessionConfig(
            executablePath: "/usr/local/bin/pi",
            profile: profile,
            secret: "sk-hidden",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let json = try PiAdapter.buildModelsJSON(for: session)
        #expect(json.contains("openai-completions"))
        #expect(json.contains("FREEJUMP_ROUTER_KEY"))
        #expect(!json.contains("sk-hidden"))

        var normalizer = PiStreamNormalizer(secret: "sk-hidden", turnID: UUID())
        let errLine = #"{"type":"message_end","message":{"stopReason":"error","errorMessage":"401 invalid key sk-hidden"}}"#
        let events = try normalizer.consume(Data(errLine.utf8))
        #expect(events.contains {
            if case .terminal(let t) = $0, case .failure(let code, let msg) = t.outcome {
                return code == .modelFailure && msg.contains("[REDACTED]") && !msg.contains("sk-hidden")
            }
            return false
        })
    }

    @Test("CLI default mode preserves user config/HOME and omits freejump provider flags")
    func cliDefaultMode() {
        let session = AgentSessionConfig(
            executablePath: "/usr/local/bin/pi",
            profile: .cliDefault(permissionMode: .ask),
            secret: "",
            workspaceURL: URL(fileURLWithPath: "/tmp/ws")
        )
        let args = PiAdapter.buildArguments(for: session, prompt: "hi")
        #expect(!args.contains("--provider"))
        #expect(!args.contains("--offline"))
        #expect(!args.contains("--no-extensions"))
        let env = PiAdapter.buildEnvironment(for: session, isolatedDir: URL(fileURLWithPath: "/tmp/isolated"))
        #expect(env["HOME"] != "/tmp/isolated")
        #expect(env["PI_CODING_AGENT_DIR"] != "/tmp/isolated")
    }

    @Test("Prefixes shared memory without altering user request and skips prefix when disabled")
    func composePromptWithMemory() {
        let userText = "Keep my exact prompt text untouched."
        let mem = "[FreeJump Memory]\n- [global/fact] \"Use English\""
        let withMem = PiAdapter.composePrompt(userPrompt: userText, memoryBlock: mem)
        #expect(withMem.hasPrefix(mem))
        #expect(withMem.hasSuffix(userText))
        #expect(PiAdapter.composePrompt(userPrompt: userText, memoryBlock: nil) == userText)
    }
}
