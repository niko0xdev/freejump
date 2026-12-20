import Foundation
import Darwin
import XCTest
@testable import FreeJumpCore

private final class Deltas: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ value: String) { lock.lock(); defer { lock.unlock() }; items.append(value) }
    func joined() -> String { lock.lock(); defer { lock.unlock() }; return items.joined() }
}

final class ClaudeRuntimeTests: XCTestCase {
    private func profile() throws -> RouterProfile {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("fixture")
        try #"""
        #!/usr/bin/python3
        import json, os, sys, time
        assert os.environ["ANTHROPIC_BASE_URL"] == "https://example.invalid/router"
        assert os.environ["ANTHROPIC_AUTH_TOKEN"] == "abc123"
        assert "ANTHROPIC_API_KEY" not in os.environ
        assert os.path.realpath(os.environ["HOME"]) == os.getcwd()
        assert os.environ["HOME"] == os.environ["CLAUDE_CONFIG_DIR"]
        assert os.environ["PATH"] == "/usr/bin:/bin"
        args = sys.argv[1:]
        assert args[args.index("--tools")+1] == ""
        assert args[args.index("--input-format")+1] == "stream-json"
        assert "--strict-mcp-config" in args and "--no-session-persistence" in args
        assert all("abc123" not in arg for arg in args)
        def write(event):
            print(json.dumps(event), flush=True)
        history = []
        for line in sys.stdin:
            event = json.loads(line)
            assert event["type"] == "user"
            prompt = event["message"]["content"][0]["text"]
            assert prompt not in args
            if prompt == "sleep": time.sleep(30)
            if prompt == "bad": print("{", flush=True); sys.exit()
            write({"type":"system", "subtype":"ui_invalidate"})
            write({"type":"system", "subtype":"init","tools":["Bash"] if prompt == "tool" else [],"mcp_servers":[]})
            write({"type":"system", "subtype":"status"})
            if prompt == "missing": sys.exit()
            if prompt.startswith("literal"): assert prompt == "literal $(exit 7); tiếng Việt"
            if prompt == "secret": parts = ["prefix abc", "123"]
            elif prompt == "pid": parts = [str(os.getpid())]
            elif prompt == "remember": parts = ["First"]
            elif prompt == "recall": parts = ["Remembered" if "remember" in history else "Empty"]
            else: parts = ["Xin ", "chào"]
            for part in parts:
                write({"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":part}}})
            write({"type":"assistant","message":{"content":[{"type":"text","text":"".join(parts)}]}})
            write({"type":"result","subtype":"success","is_error":False,"result":"".join(parts)})
            history.append(prompt)
        """#.appending("\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return RouterProfile(executablePath: executable.path, baseURL: URL(string: "https://example.invalid/router")!, model: "fixture", authMode: .bearer)
    }

    func testLiteralStdinAndNoDuplicateDeltas() async throws {
        let deltas = Deltas()
        let result = try await ClaudeRuntime().run(
            prompt: "literal $(exit 7); tiếng Việt", profile: profile(), secret: "abc123",
            onDelta: { deltas.add($0) })
        XCTAssertEqual(result, "Xin chào")
        XCTAssertEqual(deltas.joined(), result)
    }

    func testInvalidStreamsAndCredentialEcho() async throws {
        let cases: [(String, ClaudeRuntimeError)] = [
            ("bad", .malformedEvent), ("missing", .noTerminal), ("tool", .unexpectedTool), ("secret", .malformedEvent),
        ]
        let route = try profile()
        for (prompt, expected) in cases {
            let deltas = Deltas()
            do {
                _ = try await ClaudeRuntime().run(prompt: prompt, profile: route, secret: "abc123", onDelta: { deltas.add($0) })
                XCTFail("Expected \(expected)")
            } catch let error as ClaudeRuntimeError {
                XCTAssertEqual(error, expected)
            } catch { XCTFail("Unexpected error") }
            XCTAssertFalse(deltas.joined().contains("abc"))
        }
    }

    func testTimeoutAndStop() async throws {
        let route = try profile()
        do {
            _ = try await ClaudeRuntime(timeout: 0.2).run(prompt: "sleep", profile: route, secret: "abc123", onDelta: { _ in })
            XCTFail("Expected timeout")
        } catch let error as ClaudeRuntimeError { XCTAssertEqual(error, .timedOut) }
        let runtime = ClaudeRuntime()
        let task = Task { try await runtime.run(prompt: "sleep", profile: route, secret: "abc123", onDelta: { _ in }) }
        try await Task.sleep(nanoseconds: 300_000_000)
        await runtime.stop()
        do { _ = try await task.value; XCTFail("Expected stop") }
        catch let error as ClaudeRuntimeError { XCTAssertEqual(error, .stopped) }
    }

    func testSecondTurnRetainsChildWithoutReplayAndResetClearsIt() async throws {
        let runtime = ClaudeRuntime()
        let route = try profile()
        let first = try await runtime.run(prompt: "remember", profile: route, secret: "abc123", onDelta: { _ in })
        let second = try await runtime.run(prompt: "recall", profile: route, secret: "abc123", onDelta: { _ in })
        XCTAssertEqual(first, "First")
        XCTAssertEqual(second, "Remembered")
        await runtime.reset()
        let afterReset = try await runtime.run(prompt: "recall", profile: route, secret: "abc123", onDelta: { _ in })
        XCTAssertEqual(afterReset, "Empty")
    }

    func testStopWaitsForIdleChildTermination() async throws {
        let runtime = ClaudeRuntime()
        let route = try profile()
        let response = try await runtime.run(prompt: "pid", profile: route, secret: "abc123", onDelta: { _ in })
        let pid = try XCTUnwrap(Int32(response))
        XCTAssertEqual(kill(pid, 0), 0)
        await runtime.stop()
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testInvalidRouteFailsBeforeLaunch() async throws {
        let route = try profile()
        let invalid = RouterProfile(executablePath: route.executablePath, baseURL: URL(string: "http://example.invalid")!, model: "fixture", authMode: .bearer)
        do {
            _ = try await ClaudeRuntime().run(prompt: "sleep", profile: invalid, secret: "abc123", onDelta: { _ in })
            XCTFail("Expected invalid profile")
        } catch let error as ClaudeRuntimeError { XCTAssertEqual(error, .invalidProfile) }
    }
}
