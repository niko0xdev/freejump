import Foundation
import Darwin

/// Authenticated local Unix domain socket bridge between the running FreeJump app
/// (which owns Accessibility & native approval) and the unprivileged `FreeJumpMCP` helper.
public final class MCPBridgeServer: @unchecked Sendable {
    public typealias ToolHandler = @Sendable (_ name: String, _ arguments: [String: Any]) async -> (isError: Bool, payload: [String: Any])

    public let socketPath: String
    public let sessionToken: String
    private let handler: ToolHandler
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var activeClientFDs: Set<Int32> = []
    private var running = false
    private var acceptThread: Thread?
    private var expectedGeneration: UInt64?
    private let currentGenerationProvider: (@Sendable () async -> UInt64)?
    private struct WorkerRoute {
        let workerID: String
        let token: String
        let handler: ToolHandler
    }
    private var workerRoutesByID: [String: WorkerRoute] = [:]

    public init(
        socketPath: String? = nil,
        sessionToken: String? = nil,
        expectedGeneration: UInt64? = nil,
        currentGenerationProvider: (@Sendable () async -> UInt64)? = nil,
        handler: @escaping ToolHandler
    ) {
        self.socketPath = socketPath ?? "/tmp/fj-mcp-\(UUID().uuidString.prefix(12).lowercased()).sock"
        var tokenBytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, tokenBytes.count, &tokenBytes)
        self.sessionToken = sessionToken ?? tokenBytes.map { String(format: "%02x", $0) }.joined()
        self.expectedGeneration = expectedGeneration
        self.currentGenerationProvider = currentGenerationProvider
        self.handler = handler
    }

    public func updateExpectedGeneration(_ generation: UInt64?) {
        lock.lock()
        expectedGeneration = generation
        lock.unlock()
    }

    /// Registers an isolated worker route with its own random session token.
    /// Calls carrying this token can only reach this worker's handler (never the parent or sibling workers).
    public func registerWorker(workerID: String, handler: @escaping ToolHandler) -> String {
        var tokenBytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, tokenBytes.count, &tokenBytes)
        let token = tokenBytes.map { String(format: "%02x", $0) }.joined()
        lock.lock()
        workerRoutesByID[workerID] = WorkerRoute(workerID: workerID, token: token, handler: handler)
        lock.unlock()
        return token
    }

    public func unregisterWorker(workerID: String) {
        lock.lock()
        workerRoutesByID.removeValue(forKey: workerID)
        lock.unlock()
    }

    public func mcpServerConfig(executablePath: String, workerToken: String) -> MCPServerConfig {
        MCPServerConfig(
            name: "freejump",
            executablePath: executablePath,
            arguments: [],
            environment: [
                "FREEJUMP_MCP_SOCKET": socketPath,
                "FREEJUMP_MCP_TOKEN": workerToken
            ]
        )
    }

    public func start() throws {
        lock.lock()
        guard !running else {
            lock.unlock()
            return
        }
        lock.unlock()

        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "FreeJump.MCPBridge", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Failed to create Unix socket."])
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            close(fd)
            throw NSError(domain: "FreeJump.MCPBridge", code: -1, userInfo: [NSLocalizedDescriptionKey: "Socket path too long."])
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() {
                raw[i] = b
            }
            raw[pathBytes.count] = 0
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw NSError(domain: "FreeJump.MCPBridge", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "Failed to bind Unix socket."])
        }
        _ = chmod(socketPath, 0o600)
        guard listen(fd, 8) == 0 else {
            let err = errno
            close(fd)
            unlink(socketPath)
            throw NSError(domain: "FreeJump.MCPBridge", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "Failed to listen on Unix socket."])
        }

        lock.lock()
        listenFD = fd
        running = true
        lock.unlock()

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "freejump-mcp-bridge"
        thread.start()
        self.acceptThread = thread
    }

    public func stop() {
        lock.lock()
        running = false
        let lfd = listenFD
        listenFD = -1
        let clients = activeClientFDs
        activeClientFDs = []
        lock.unlock()

        if lfd >= 0 {
            _ = shutdown(lfd, SHUT_RDWR)
            close(lfd)
        }
        for cfd in clients {
            // Wake blocked poll/read in handleClient; handleClient owns closing the fd.
            _ = shutdown(cfd, SHUT_RDWR)
        }
        unlink(socketPath)
    }

    public func mcpServerConfig(executablePath: String) -> MCPServerConfig {
        MCPServerConfig(
            name: "freejump",
            executablePath: executablePath,
            arguments: [],
            environment: [
                "FREEJUMP_MCP_SOCKET": socketPath,
                "FREEJUMP_MCP_TOKEN": sessionToken
            ]
        )
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let active = running
            let lfd = listenFD
            lock.unlock()
            guard active, lfd >= 0 else { break }

            var pfd = pollfd(fd: lfd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 200)
            if pr <= 0 { continue }

            let clientFD = accept(lfd, nil, nil)
            if clientFD < 0 { continue }

            lock.lock()
            guard running else {
                lock.unlock()
                close(clientFD)
                break
            }
            activeClientFDs.insert(clientFD)
            lock.unlock()

            let bridgeHandler = handler
            let expectedToken = sessionToken
            Task.detached { [weak self] in
                guard let self else {
                    close(clientFD)
                    return
                }
                await self.handleClient(fd: clientFD, expectedToken: expectedToken, handler: bridgeHandler)
            }
        }
    }

    private func removeClientFD(_ fd: Int32) {
        lock.lock()
        activeClientFDs.remove(fd)
        lock.unlock()
    }

    private func isBridgeRunning() -> Bool {
        lock.lock()
        let active = running
        lock.unlock()
        return active
    }

    private func handleClient(fd: Int32, expectedToken: String, handler: @escaping ToolHandler) async {
        defer {
            removeClientFD(fd)
            close(fd)
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 200)
            if pr < 0 {
                if errno == EINTR { continue }
                break
            }
            if pr == 0 {
                if !isBridgeRunning() { break }
                continue
            }
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            buffer.append(contentsOf: chunk.prefix(n))
            if buffer.count > 1_048_576 { break }

            while let nl = buffer.firstIndex(of: 10) {
                let line = Data(buffer.prefix(upTo: nl))
                buffer.removeSubrange(...nl)
                guard !line.isEmpty else { continue }
                let response = await processRequestLine(line, expectedToken: expectedToken, handler: handler)
                guard var encoded = try? JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes]) else {
                    break
                }
                encoded.append(10)
                if !Self.writeAll(fd: fd, data: encoded) {
                    return
                }
            }
        }
    }

    private func processRequestLine(_ line: Data, expectedToken: String, handler: @escaping ToolHandler) async -> [String: Any] {
        guard let req = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return ["isError": true, "payload": ["status": "refused", "error": "invalid_request", "message": "Malformed JSON."]]
        }
        let provided = req["token"] as? String ?? ""
        let matchedWorker: WorkerRoute? = lock.withLock {
            for route in workerRoutesByID.values where Self.constantTimeEqual(provided, route.token) {
                return route
            }
            return nil
        }
        let activeHandler: ToolHandler
        if let matchedWorker {
            activeHandler = matchedWorker.handler
        } else if Self.constantTimeEqual(provided, expectedToken) {
            activeHandler = handler
        } else {
            return ["isError": true, "payload": ["status": "refused", "error": "unauthorized", "message": "Invalid session token."]]
        }
        guard let name = req["name"] as? String else {
            return ["isError": true, "payload": ["status": "refused", "error": "missing_name", "message": "Missing tool name."]]
        }
        let boundGen = lock.withLock { expectedGeneration }
        if matchedWorker == nil, let boundGen, let genProvider = currentGenerationProvider {
            let currentGen = await genProvider()
            if currentGen != boundGen {
                return ["isError": true, "payload": ["status": "refused", "error": "stale_generation", "message": "Session changed or stopped."]]
            }
        }
        if matchedWorker == nil,
           let reqGen = (req["generation"] as? NSNumber)?.uint64Value,
           let genProvider = currentGenerationProvider {
            let currentGen = await genProvider()
            if currentGen != reqGen {
                return ["isError": true, "payload": ["status": "refused", "error": "stale_generation", "message": "Call came from a stale session generation."]]
            }
        }
        let args = req["arguments"] as? [String: Any] ?? [:]
        let result = await activeHandler(name, args)
        return ["isError": result.isError, "payload": result.payload]
    }

    public static func callBridge(
        socketPath: String,
        token: String,
        toolName: String,
        arguments: [String: Any],
        timeoutSeconds: TimeInterval = 45
    ) -> (isError: Bool, payload: [String: Any]) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return (true, ["status": "refused", "error": "bridge_unavailable", "message": "FreeJump app channel is unavailable."])
        }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            return (true, ["status": "refused", "error": "bridge_unavailable", "message": "Socket path too long."])
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in pathBytes.enumerated() {
                raw[i] = b
            }
            raw[pathBytes.count] = 0
        }

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            return (true, ["status": "refused", "error": "bridge_unavailable", "message": "Could not connect to FreeJump app."])
        }

        let request: [String: Any] = ["token": token, "name": toolName, "arguments": arguments]
        guard var data = try? JSONSerialization.data(withJSONObject: request, options: [.withoutEscapingSlashes]) else {
            return (true, ["status": "refused", "error": "invalid_arguments", "message": "Could not serialize tool call."])
        }
        data.append(10)
        guard writeAll(fd: fd, data: data) else {
            return (true, ["status": "refused", "error": "bridge_disconnected", "message": "FreeJump app closed the channel."])
        }

        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, 200)
            if pr < 0 {
                if errno == EINTR { continue }
                break
            }
            if pr == 0 { continue }
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n <= 0 {
                return (true, ["status": "refused", "error": "bridge_disconnected", "message": "FreeJump app cancelled or exited."])
            }
            buf.append(contentsOf: chunk.prefix(n))
            if let nl = buf.firstIndex(of: 10) {
                let line = Data(buf.prefix(upTo: nl))
                if let resp = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                    let isError = resp["isError"] as? Bool ?? true
                    let payload = resp["payload"] as? [String: Any] ?? [:]
                    return (isError, payload)
                }
                break
            }
            if buf.count > 8_388_608 { break }
        }
        return (true, ["status": "refused", "error": "bridge_timeout", "message": "Timed out waiting for FreeJump app response."])
    }

    private static func writeAll(fd: Int32, data: Data) -> Bool {
        // A cancelled or timed-out peer can close the socket before the reply is ready.
        var noSignal: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            return false
        }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                offset += n
            }
            return true
        }
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= ab[i] ^ bb[i]
        }
        return diff == 0
    }

    deinit {
        stop()
    }
}
