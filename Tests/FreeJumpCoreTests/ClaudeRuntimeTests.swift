import Foundation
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
        #!/bin/sh
        set -eu
        test "$ANTHROPIC_BASE_URL" = "https://example.invalid/router"
        test "$ANTHROPIC_AUTH_TOKEN" = "abc123"
        test -z "${ANTHROPIC_API_KEY:-}"
        test "$HOME" = "$CLAUDE_CONFIG_DIR"
        test "$(cd "$HOME" && pwd -P)" = "$(pwd -P)"
        test "$PATH" = "/usr/bin:/bin"
        while [ "$#" -gt 0 ]; do
          case "$1" in
            *abc123*) exit 20 ;;
            --tools) shift; test -z "$1"; tools=1 ;;
            --strict-mcp-config) strict=1 ;;
            --no-session-persistence) no_session=1 ;;
          esac
          shift
        done
        test "${tools:-}" = 1
        test "${strict:-}" = 1
        test "${no_session:-}" = 1
        prompt=$(cat)
        case "$prompt" in
          sleep) exec /bin/sleep 30 ;;
          bad) printf '{\n'; exit 0 ;;
          missing) printf '%s\n' '{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}'; exit 0 ;;
          tool) printf '%s\n' '{"type":"system","subtype":"init","tools":["Bash"],"mcp_servers":[]}'; exit 0 ;;
          literal*) test "$prompt" = 'literal $(exit 7); tiếng Việt' ;;
          secret)
            printf '%s\n' '{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}'
            printf '%s\n' '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"prefix abc"}}}'
            printf '%s\n' '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"123"}}}'
            exit 0 ;;
          *) exit 9 ;;
        esac
        printf '%s\n' '{"type":"system","subtype":"init","tools":[],"mcp_servers":[]}'
        printf '%s\n' '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Xin "}}}'
        printf '%s\n' '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"chào"}}}'
        printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"Xin chào"}]}}'
        printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"result":"Xin chào"}'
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

    func testInvalidRouteFailsBeforeLaunch() async throws {
        let route = try profile()
        let invalid = RouterProfile(executablePath: route.executablePath, baseURL: URL(string: "http://example.invalid")!, model: "fixture", authMode: .bearer)
        do {
            _ = try await ClaudeRuntime().run(prompt: "sleep", profile: invalid, secret: "abc123", onDelta: { _ in })
            XCTFail("Expected invalid profile")
        } catch let error as ClaudeRuntimeError { XCTAssertEqual(error, .invalidProfile) }
    }
}
