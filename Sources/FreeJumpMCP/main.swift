import Foundation
import FreeJumpCore

/// Unprivileged stdio MCP server for FreeJump Mac control.
/// Holds NO Accessibility permission; forwards every tool call over an authenticated
/// per-session Unix domain socket to the running FreeJump.app.
@main
struct FreeJumpMCPServer {
    static func main() {
        let env = ProcessInfo.processInfo.environment
        let args = CommandLine.arguments
        var socketPath = env["FREEJUMP_MCP_SOCKET"] ?? ""
        var token = env["FREEJUMP_MCP_TOKEN"] ?? ""

        let external = args.contains("--external")
        if external {
            if socketPath.isEmpty {
                socketPath = ExternalMCPPreferences.shared.socketPath
            }
            if let tfIdx = args.firstIndex(of: "--token-file"), tfIdx + 1 < args.count {
                token = ExternalMCPTokenFileValidator.readSecureToken(atPath: args[tfIdx + 1]) ?? ""
            } else if token.isEmpty {
                token = ExternalMCPPreferences.shared.readToken() ?? ""
            }
            if token.isEmpty {
                FileHandle.standardError.write(Data("FreeJumpMCP --external: missing FREEJUMP_MCP_TOKEN or Keychain token. Enable External MCP in FreeJump Settings › General.\n".utf8))
            }
        }

        let stdin = FileHandle.standardInput
        let stdout = FileHandle.standardOutput
        var buffer = Data()

        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if buffer.count > 1_048_576 {
                break
            }
            while let nl = buffer.firstIndex(of: 10) {
                let line = Data(buffer.prefix(upTo: nl))
                buffer.removeSubrange(...nl)
                let trimmed = line.filter { $0 != 13 }
                guard !trimmed.isEmpty else { continue }
                if let reply = handleMessage(trimmed, socketPath: socketPath, token: token, external: external),
                   var data = try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes]) {
                    data.append(10)
                    stdout.write(data)
                }
            }
        }
    }

    private static func handleMessage(_ line: Data, socketPath: String, token: String, external: Bool) -> [String: Any]? {
        guard let msg = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return [
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"]
            ]
        }

        let id = msg["id"]
        guard let method = msg["method"] as? String else {
            guard let id else { return nil }
            return [
                "jsonrpc": "2.0",
                "id": id,
                "error": ["code": -32600, "message": "Invalid Request"]
            ]
        }

        // Notifications have no id and expect no response.
        if id == nil {
            return nil
        }
        let responseID = id!

        switch method {
        case "initialize":
            let params = msg["params"] as? [String: Any]
            let protocolVersion = (params?["protocolVersion"] as? String) ?? "2024-11-05"
            return [
                "jsonrpc": "2.0",
                "id": responseID,
                "result": [
                    "protocolVersion": protocolVersion,
                    "capabilities": [
                        "tools": ["listChanged": false]
                    ],
                    "serverInfo": [
                        "name": "freejump-mcp",
                        "version": "0.7.26"
                    ]
                ]
            ]

        case "ping":
            return ["jsonrpc": "2.0", "id": responseID, "result": [:]]

        case "tools/list":
            return [
                "jsonrpc": "2.0",
                "id": responseID,
                "result": [
                    "tools": MacToolContractValidator.toolDefinitions() + (external ? ExternalMCPTaskCall.toolDefinitions() : [])
                ]
            ]

        case "tools/call":
            guard let params = msg["params"] as? [String: Any],
                  let toolName = params["name"] as? String else {
                return [
                    "jsonrpc": "2.0",
                    "id": responseID,
                    "error": ["code": -32602, "message": "Missing tool name"]
                ]
            }
            let args = params["arguments"] as? [String: Any] ?? [:]

            // Validate strictly before crossing the socket.
            do {
                if external, ExternalMCPTaskCall.recognizes(toolName) {
                    _ = try ExternalMCPTaskCall.parse(toolName, arguments: args)
                } else {
                    _ = try MacToolContractValidator.validate(toolName: toolName, arguments: args)
                }
            } catch let error as MacToolContractError {
                return toolResult(id: responseID, isError: true, payload: [
                    "status": "refused",
                    "error": error.rawValue,
                    "message": "Tool call rejected by strict contract validation."
                ])
            } catch {
                return toolResult(id: responseID, isError: true, payload: [
                    "status": "refused",
                    "error": "invalid_arguments",
                    "message": "Invalid tool arguments."
                ])
            }

            guard !socketPath.isEmpty, !token.isEmpty else {
                return toolResult(id: responseID, isError: true, payload: [
                    "status": "refused",
                    "error": "bridge_unconfigured",
                    "message": "No active FreeJump Mac control session is attached."
                ])
            }

            let response = MCPBridgeServer.callBridge(
                socketPath: socketPath,
                token: token,
                toolName: toolName,
                arguments: args
            )
            return toolResult(id: responseID, isError: response.isError, payload: response.payload)

        default:
            return [
                "jsonrpc": "2.0",
                "id": responseID,
                "error": ["code": -32601, "message": "Method not found: \(method)"]
            ]
        }
    }

    private static func toolResult(id: Any, isError: Bool, payload: [String: Any]) -> [String: Any] {
        var cleanPayload = payload
        let imageBase64 = cleanPayload.removeValue(forKey: "_image_base64") as? String
        let imageMime = (cleanPayload.removeValue(forKey: "_image_mime_type") as? String) ?? "image/jpeg"
        let memoryHint = cleanPayload.removeValue(forKey: "_memory_hint") as? String
        let jsonData = (try? JSONSerialization.data(withJSONObject: cleanPayload, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        let text = String(decoding: jsonData, as: UTF8.self)
        var content: [[String: Any]] = [
            ["type": "text", "text": text]
        ]
        if let imageBase64, !imageBase64.isEmpty {
            content.append([
                "type": "image",
                "data": imageBase64,
                "mimeType": imageMime
            ])
        }
        if let memoryHint, !memoryHint.isEmpty {
            content.append([
                "type": "text",
                "text": "[memory_hint]\n\(memoryHint)"
            ])
        }
        return [
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "isError": isError,
                "content": content
            ]
        ]
    }
}
