# FreeJump v0.4 Acceptance Record

Date: 2026-12-20
Base commit before v0.4 implementation: `0092f2e`
Host environment:
- macOS: `27.2` (Build `26B123`, `arm64`)
- Swift: `6.4.2` (`swiftlang-6.4.2.1.9 clang-2100.4.1.1`)
- Installed agent CLIs:
  - Claude Code: `2.1.347 (Claude Code)` (`/opt/homebrew/bin/claude`)
  - Codex: `codex-cli 0.169.0` (`/opt/homebrew/bin/codex`)
  - OpenCode: `opencode v2.4.1` (`/Users/niko/.bun/bin/opencode`)
  - Pi: not installed on this machine

## Automated Verification Summary

| Check | Command | Exit Status | Result |
| --- | --- | --- | --- |
| Build all targets | `swift build` | `0` | Passed (`FreeJump`, `FreeJumpMCP`, `FreeJumpFixture`) with zero errors and zero warnings |
| Full test suite | `swift test` | `0` | Passed: 8 XCTests + 51 Swift Testing tests across 19 suites |
| Claude Code loopback probe | `python3 Tests/Fixtures/claude_loopback_probe.py` | `0` | Passed: two turns with history, inert JSON text, 401/404/429 rejected without fallback |
| Codex loopback probe | `python3 Tests/Fixtures/codex_loopback_probe.py` | `0` | Passed: turn 1 (`ONE`), turn 2 resume (`TWO-WITH-HISTORY`), wrong key rejected (exit 1) |
| OpenCode loopback probe | `python3 Tests/Fixtures/opencode_loopback_probe.py` | `0` | Passed: both Anthropic (`/v1/messages`) and OpenAI (`/v1/chat/completions`) returned exit 0 |
| `FreeJumpMCP` stdio smoke | JSON-RPC `initialize`, `tools/list`, invalid `tools/call` | `0` | Passed: all 5 contract tools listed, `click_at_xy` refused as `unknown_tool`, unconfigured bridge refused as `bridge_unconfigured` |
| Release bundle & signing | `sh scripts/bundle.sh "$out"` | `0` | Passed: `FreeJump`, `FreeJumpMCP`, `FreeJump_FreeJumpApp.bundle`, `Freefall-MIT.txt`, `FreeJump.icns` bundled |
| Signature verification | `codesign --verify --deep --strict "$out/FreeJump.app"` | `0` | Passed: ad-hoc signed, `io.github.niko0xdev.freejump`, arm64 (not notarized) |
| Checksum verification | `ditto -c -k --keepParent` + `shasum -a 256 -c` | `0` | Passed: `FreeJump-v0.4.0-arm64.zip: OK` |

## Issue Test Suites Covered

All issue `--filter` suites are present and green in `swift test`:
- `Composer` (#4)
- `TurnCoordinator` (#5)
- `RouterProfile` (#6)
- `ClaudeCodeAdapter` (#7)
- `WindowScope` (#9)
- `MacToolContract` (#10)
- `Approval` (#11)
- `VerifiedAction` (#12)
- `Cancellation` (#13)
- `AgentBackend`, `AgentRegistry` (#21)
- `CodexAdapter` (#22)
- `OpenCodeAdapter` (#23)
- `PiAdapter` (#24)
- `MCPServer` (#25)
- `PermissionPolicy` (#26)
- `SessionContinuity` (#31)

## Known Gaps & Manual-Only Items

The following items are **not** claimed as complete from automated tests alone and require manual or external-environment verification:

1. **Pi CLI live probe (#24)**: `pi-coding-agent` is not installed on this development Mac. Only unit tests against recorded protocol shapes were run. `capabilities.mcp` is set to `false` so Mac control is disabled for Pi sessions.
2. **Live GUI Accessibility pass (#9, #12, #15)**: Live Accessibility interaction with `FreeJumpFixture`, TextEdit (two identically titled windows, unsaved read-back), and macOS System Settings permission revocation require granting Accessibility to `FreeJump.app` interactively. Automated mock/contract tests passed.
3. **Manual Vietnamese Telex IME & VoiceOver pass (#4, #29)**: Automated tests cover `ComposerSubmitPolicy` marked-text blocking and both `en`/`vi` entries exist in `Sources/FreeJumpApp/Resources/Localizable.xcstrings`, but interactive Telex typing, VoiceOver announcement review, and `-AppleLanguages (en)` / `(vi)` screenshots require a human GUI session.
4. **Live external router smoke (#15)**: Intentionally skipped because it requires the owner's real credentials and explicit approval.
5. **Developer ID signing & notarization (#14)**: No Developer ID identity is present on this Mac; local/CI builds are ad-hoc signed and documented as not notarized.
6. **GitHub Actions CI run (#28)**: `.github/workflows/ci.yml` and `.github/workflows/release.yml` have been added; remote runner status should be confirmed after push.
7. **v2 epic (#32)**: Voice, screen capture stream, companion cursor, and pointer/keyboard input remain explicitly deferred to v2.
