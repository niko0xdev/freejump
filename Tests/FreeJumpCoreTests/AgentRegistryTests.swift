import Foundation
import Testing
@testable import FreeJumpCore

@Suite("AgentRegistry")
struct AgentRegistryTests {
    @Test("Extracts semantic versions and checks supported ranges")
    func versionParsing() {
        #expect(AgentRegistry.extractVersion(from: "2.1.347 (Claude Code)") == "2.1.347")
        #expect(AgentRegistry.extractVersion(from: "codex-cli 0.169.0") == "0.169.0")
        #expect(AgentRegistry.extractVersion(from: "opencode v2.4.1") == "2.4.1")
        #expect(AgentRegistry.isSupportedVersion("2.1.347", for: .claudeCode))
        #expect(!AgentRegistry.isSupportedVersion("1.0.0", for: .claudeCode))
        #expect(AgentRegistry.isSupportedVersion("0.169.0", for: .codex))
        #expect(!AgentRegistry.isSupportedVersion("0.50.0", for: .codex))
        #expect(AgentRegistry.isSupportedVersion("2.4.1", for: .openCode))
    }

    @Test("Reports missing CLIs with plain-language remediation hints")
    func missingCLI() async {
        let registry = AgentRegistry(
            searchDirectories: ["/nonexistent/freejump/bin"],
            versionRunner: { _, _ in (0, "1.0.0") }
        )
        let all = await registry.discoverAll()
        #expect(all.count == AgentKind.allCases.count)
        for desc in all {
            #expect(desc.status == .missing)
            #expect(desc.remediationHint?.isEmpty == false)
        }
    }

    @Test("Discovers fake executable via version probe without invoking a model")
    func fakeExecutableDiscovery() async throws {
        let temp = try IsolatedTempDirectory(prefix: "freejump-reg-test")
        defer { temp.cleanup() }
        let fakeClaude = temp.url.appendingPathComponent("claude")
        try "#!/bin/sh\necho '2.1.999 (Claude Code)'\n".write(to: fakeClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        let registry = AgentRegistry(searchDirectories: [temp.url.path])
        let desc = await registry.discover(.claudeCode)
        #expect(desc.status == .available)
        #expect(desc.executablePath == fakeClaude.path)
        #expect(desc.version == "2.1.999")
        #expect(desc.capabilities.mcp == true)
    }
}
