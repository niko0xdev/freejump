import Foundation
import Testing
@testable import FreeJumpCore

// The production client runs in a separate process. A test client must not occupy
// a Swift executor thread while waiting for the bridge's asynchronous handler.
func callTestBridge(socketPath: String, token: String) async -> (isError: Bool, payload: [String: Any]) {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            let result = MCPBridgeServer.callBridge(socketPath: socketPath, token: token,
                toolName: "list_scoped_windows", arguments: [:], timeoutSeconds: 5)
            continuation.resume(returning: result)
        }
    }
}

@Suite("MCPServer")
struct MCPServerTests {
    @Test("Authenticated Unix socket bridge rejects bad tokens and executes valid read calls")
    func bridgeAuthAndReadCall() async throws {
        let server = MCPBridgeServer { name, args in
            if name == "list_scoped_windows" {
                return (false, ["status": "ok", "windows": []])
            }
            return (true, ["status": "refused", "error": "unexpected"])
        }
        try server.start()
        defer { server.stop() }

        let bad = await callTestBridge(socketPath: server.socketPath, token: "wrong-token")
        #expect(bad.isError == true)
        #expect(bad.payload["error"] as? String == "unauthorized")

        let good = await callTestBridge(socketPath: server.socketPath, token: server.sessionToken)
        #expect(good.isError == false)
        #expect(good.payload["status"] as? String == "ok")
    }

    @Test("Stopping bridge server immediately fails calls")
    func stoppingBridgeFailsCalls() throws {
        let server = MCPBridgeServer { _, _ in (false, ["status": "ok"]) }
        try server.start()
        let path = server.socketPath
        let token = server.sessionToken
        server.stop()

        let result = MCPBridgeServer.callBridge(socketPath: path, token: token, toolName: "list_scoped_windows", arguments: [:])
        #expect(result.isError == true)
    }

    @Test("Bridge rejects calls from a stale generation")
    func staleGenerationRejected() async throws {
        let server = MCPBridgeServer(
            expectedGeneration: 1,
            currentGenerationProvider: { 2 }
        ) { _, _ in
            (false, ["status": "ok"])
        }
        try server.start()
        defer { server.stop() }

        let result = await callTestBridge(socketPath: server.socketPath, token: server.sessionToken)
        #expect(result.isError == true)
        #expect(result.payload["error"] as? String == "stale_generation")
    }
}
