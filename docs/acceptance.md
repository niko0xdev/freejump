# FreeJump v0.4 Acceptance Record

Date: 2026-12-20
Base commit before v0.4 implementation: `0092f2e`
Host environment:
- macOS: `27.2` (Build `26B123`, `arm64`)
- Swift: `6.4.2` (`swiftlang-6.4.2.1.9 clang-2100.4.1.1`)
- Accessibility trusted (`AXIsProcessTrusted()`): `true`
- Agent CLIs verified:
  - Claude Code: `2.1.347 (Claude Code)` (`/opt/homebrew/bin/claude`)
  - Codex: `codex-cli 0.169.0` (`/opt/homebrew/bin/codex`)
  - OpenCode: `opencode v2.4.1` (`/Users/niko/.bun/bin/opencode`)
  - Pi (`@mariozechner/pi-coding-agent`): `0.73.1` (verified via temporary isolated npm install, then removed)

## Automated & Live Local Mac Verification Summary

| Check | Command / Harness | Exit Status | Result |
| --- | --- | --- | --- |
| Build all targets | `swift build` | `0` | Passed (`FreeJump`, `FreeJumpMCP`, `FreeJumpFixture`) |
| Full unit test suite | `swift test` | `0` | Passed: 8 XCTests + 52 Swift Testing tests across 19 suites |
| Claude Code loopback probe | `python3 Tests/Fixtures/claude_loopback_probe.py` | `0` | Passed: two turns with history, inert JSON text, 401/404/429 rejected without fallback |
| Codex loopback probe | `python3 Tests/Fixtures/codex_loopback_probe.py` | `0` | Passed: turn 1 (`ONE`), turn 2 resume (`TWO-WITH-HISTORY`), wrong key rejected (exit 1) |
| OpenCode loopback probe | `python3 Tests/Fixtures/opencode_loopback_probe.py` | `0` | Passed: both Anthropic (`/v1/messages`) and OpenAI (`/v1/chat/completions`) returned exit 0 |
| Pi loopback probe | `PI_BIN=<tmp>/pi python3 Tests/Fixtures/pi_loopback_probe.py` | `0` | Passed: turn 1, turn 2 history (`PI-TWO-WITH-HISTORY`), 401 emitted error event (`stopReason: "error"`), isolated `models.json` |
| `FreeJumpMCP` stdio smoke | JSON-RPC `initialize`, `tools/list`, invalid `tools/call` | `0` | Passed: all 5 contract tools listed, `click_at_xy` refused as `unknown_tool`, unconfigured bridge refused as `bridge_unconfigured` |
| Live AX — `FreeJumpFixture` | `WindowScopeManager(LiveAXWindowDriver)` + `VerifiedActionExecutor` | `0` | Passed: `AXSecureTextField` redacted & refused, `set_value` (`hello-ax`) `verified`, `press` (`Check fixture`) `verified`, `Checks: 1` read back |
| Live AX — TextEdit (2 windows) | `WindowScopeManager(LiveAXWindowDriver)` + `VerifiedActionExecutor` | `0` | Passed: two unsaved windows distinguished with no PID leakage, `set_value` on `AXTextArea` `verified`, closed without saving |
| Localisation bundle (`en` / `vi`) | `Localizable.xcstrings` + `FreeJump_FreeJumpApp.bundle` + launch with `-AppleLanguages (en)` & `(vi)` | `0` | Passed: 72/72 keys present in both `en.lproj` and `vi.lproj`; both launches succeeded |
| Release bundle & signing | `sh scripts/bundle.sh "$out"` + `codesign --verify --deep --strict` + `shasum -a 256 -c` | `0` | Passed: ad-hoc signed arm64 bundle containing `FreeJump`, `FreeJumpMCP`, `FreeJump_FreeJumpApp.bundle`, `Freefall-MIT.txt`, `FreeJump.icns` |

## Real-Mac Bugs Caught & Fixed During Acceptance

1. **`LiveAXWindowDriver` bare-executable `launchDate`**: Bare SwiftPM executables like `FreeJumpFixture` report `NSRunningApplication.launchDate == nil`. Fixed in `Sources/FreeJumpCore/WindowScope.swift` with a `sysctl` (`KERN_PROC_PID` `kp_proc.p_starttime`) fallback, preserving strict `(pid, startTime)` process-instance identity.
2. **`FreeJumpFixture` activation policy**: Added `FixtureAppDelegate` setting `NSApp.setActivationPolicy(.regular)` so it appears as a normal window target in Accessibility pickers.
3. **`codex exec resume` flags**: `codex-cli 0.169.0` rejects `-s` and `-C` on `resume`; updated `CodexAdapter` to use `cwd` and `-c sandbox_mode=...`.
4. **`PiAdapter` real `pi-coding-agent` config**: Verified against `pi 0.73.1`; updated `PiAdapter` to write isolated `models.json` in `PI_CODING_AGENT_DIR`, pass `--provider freejump --offline` flags, and surface `stopReason: "error"` as `.failure(.modelFailure, ...)`.

## Remaining External / Deferred Items

1. **GitHub Actions CI (#28)**: `.github/workflows/ci.yml` is committed and triggers on push/PR, but GitHub-hosted runner execution is currently blocked by account billing/spending limit (`The job was not started because recent account payments have failed or your spending limit needs to be increased`).
2. **v2 Epic (#32)**: Voice, screen capture stream, companion cursor, and pointer/keyboard input are explicitly out of scope for v0.4.
3. **Optional live external router smoke & Developer ID notarization**: Not run automatically because they require owner credentials / Apple Developer ID identity.
