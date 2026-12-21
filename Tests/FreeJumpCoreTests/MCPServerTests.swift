import Foundation
import Testing
@testable import FreeJumpCore

@Suite("MCPServer")
struct MCPServerTests {
    @Test("Authenticated Unix socket bridge rejects bad tokens and executes valid read calls")
    func bridgeAuthAndReadCall() throws {
        let server = MCPBridgeServer { name, args in
            if name == "list_scoped_windows" {
                return (false, ["status": "ok", "windows": []])
            }
            return (true, ["status": "refused", "error": "unexpected"])
        }
        try server.start()
        defer { server.stop() }

        let bad = MCPBridgeServer.callBridge(
            socketPath: server.socketPath,
            token: "wrong-token",
            toolName: "list_scoped_windows",
            arguments: [:]
        )
        #expect(bad.isError == true)
        #expect(bad.payload["error"] as? String == "unauthorized")

        let good = MCPBridgeServer.callBridge(
            socketPath: server.socketPath,
            token: server.sessionToken,
            toolName: "list_scoped_windows",
            arguments: [:]
        )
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
    func staleGenerationRejected() throws {
        let server = MCPBridgeServer(
            expectedGeneration: 1,
            currentGenerationProvider: { 2 }
        ) { _, _ in
            (false, ["status": "ok"])
        }
        try server.start()
        defer { server.stop() }

        let result = MCPBridgeServer.callBridge(
            socketPath: server.socketPath,
            token: server.sessionToken,
            toolName: "list_scoped_windows",
            arguments: [:]
        )
        #expect(result.isError == true)
        #expect(result.payload["error"] as? String == "stale_generation")
    }
}
