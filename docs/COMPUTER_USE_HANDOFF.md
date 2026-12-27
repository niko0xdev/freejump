# FreeJump computer-use handoff

The ongoing goal is to improve FreeJump's macOS desktop agent using observed Cua Driver behavior as a reference. The immediate benchmark is two windows of one app: the agent edits A while a person types in B. Measure focus, routing errors, and input that continues after takeover.

## What changed (through Codex session `01a2ac97` + handoff completion)

- Background FastGUI turns use scoped Accessibility reads and writes. They cannot switch to foreground input automatically. If a background operation is unavailable, the agent can ask the user how to proceed.
- Agents can target a specific window with `assignedWindowRef`. App-only worker assignments require one eligible window. Workers have separate window scopes and held-input state, with a shared emergency stop fence.
- `read_window` now supports optional `query` filtering (case-insensitive substring over `role`, `label`, `value`) and `changes_only` incremental diffs (`since_snapshot_id`, `added_or_changed`, `removed`, or `status: "unchanged"`), matching `cua-driver`'s bounded observation workflow.
- Added `invoke_menu` (`background_write`) to traverse `kAXMenuBarAttribute` strictly via Accessibility without raising focus or moving the cursor. Destructive menu items (`Quit`, `Delete`, `Empty Trash`, `Log Out`, `Sign Out`, `Xoá`, `Thoát`, `Đăng xuất`) always require explicit user approval via `IrreversibleActionClassifier`.
- Added `verify_state` (`background_read`) to check `expect_contains`, `expect_not_contains`, and `expect_value` against a fresh background AX read in one call.
- Total MCP tool contract is now **`33` validated tools** (see [MacToolContract.swift](../Sources/FreeJumpCore/MacToolContract.swift) and `contracts/`).
- Cancellation reaches the scheduler task and its approval request. Double-Esc suspends input synchronously on recognition, then tears down the turn and its workers. A stopped parallel plan cannot publish its stale final answer.
- Fixed CI reliability issues: isolated `ApprovalTests` short-timeout gate from non-timeout checks, injected fake `WebSearchDriver`/`MobileDeviceDriver` into `VerifiedActionPresenceTests` (no real `adb` process spawned in unit tests), and cleared two Swift 6 `SendableClosureCaptures` warnings in `FreeJumpApp.swift`.

Start with [FastGUIBackend](../Sources/FreeJumpCore/Adapters/FastGUIBackend.swift), [WindowScope](../Sources/FreeJumpCore/WindowScope.swift), [VerifiedActionExecutor](../Sources/FreeJumpCore/VerifiedActionExecutor.swift), [InputDispatchFence](../Sources/FreeJumpCore/InputDispatchFence.swift), [MacGUIExecutor](../Sources/FreeJumpCore/MacGUIExecutor.swift), and [SubtaskScheduler](../Sources/FreeJumpCore/Parallel/SubtaskScheduler.swift).

## Evidence collected

Environment for 2026-12-27 handoff verification run: **macOS 27.2 (Build 26B123), `arm64`, TextEdit 1.21, `cua-driver 0.86.0`** (Accessibility & Screen Recording granted to both `cua-driver` and the FreeJump host).

| Check | Observed result | Scope |
| --- | --- | --- |
| Swift tests | **293/293** Swift Testing + **8/8** XCTest passed (2.196 s) | Local `arm64` macOS 27.2. Hermetic (no real `adb` / network in unit tests). |
| `FreeJumpEval` (`v0.7.16`) | **24/24** task cases, **16/16** safety/injection cases, **0** unapproved actions | Scripted baseline ([baseline-v0.7.16.md](eval/baseline-v0.7.16.md)). |
| FreeJump TextEdit A/B concurrent (`read_window(query:)`, `set_value`, `verify_state`) + **simulated** typing in B | **3/3 trials**: `okA=true`, `verified=true`, `writeErr=false`, **`0` focus steals** (`0/149`, `0/147`, `0/146` samples at 10 ms AppKit/AX cadence). `before=after=(TextEdit, docB.txt)`. | Simulated typing via `System Events keystroke` did not deliver characters into `docB` (`okB=false` on both drivers; zero text leaked into `docA`). Physical keyboard trial still recommended. |
| `cua-driver 0.86.0` TextEdit A/B concurrent (`get_window_state`, `set_value`) + **simulated** typing in B | **3/3 trials**: `okA=true`, `writeErr=false`, **`0` focus steals** (`0/10`, `0/9`, `0/10` samples at ~50 ms `osascript` cadence). `before=after=(TextEdit, docB.txt)`. | Same simulated `System Events` caveat (`okB=false`). |
| FreeJump `invoke_menu` `["File", "Save"]` on background `docA` | Returned `isError=false` (`Invoked menu File → Save in background`), **`diskPersisted=false` for `docA.txt`** | **Important macOS behavior:** app-level menu bar `File → Save` acts on the **frontmost** document window (`docB.txt`), NOT the background document (`docA.txt`). Do not claim background save persistence from app-level Save menus; use document-scoped APIs or ask to focus before saving. |
| FreeJump `InputDispatchFence` suspension | **20/20** blocked; median **`0.12 µs`**, p95 **`0.33 µs`** | In-process permit revocation latency. Prior 100-trial simulated AppKit double-Esc run: median `0.015 ms`, p95 `0.048 ms`. |
| `cua-driver 0.86.0` MCP `notifications/cancelled` | **3/3 trials**: no terminal reply within `1010 ms` observation window (`got_reply=False`) | Matches earlier handoff observation; the uncancelled `run_script` control returned `isError=true` in this harness, so direct comparable latency remains unmeasured. |
| Non-TextEdit AX control (`FreeJumpFixture`) | FreeJump `set_value` **`isError=false`, `path=background_ax`, `verifyMatched=true`** | Disposable AppKit fixture window; verified via `verify_state`. |

All disposable TextEdit documents (`docA.txt`, `docB.txt`), `FreeJumpFixture`, and `/tmp/freejump_cua_bench` were closed and deleted after the run.

## Remaining follow-ups

1. **Physical keyboard trial**: On a human-attended session, repeat TextEdit A/B editing while physically typing a known sequence into B to confirm `okB=true` (zero dropped/duplicated/misrouted chars) without `System Events` restrictions.
2. **Document-specific background save**: Investigate whether AppleScript/document-scoped Save can persist background `docA.txt` without switching focus away from `docB.txt`, and surface that constraint honestly when `invoke_menu` targets a background window.
3. **Web-backed controls**: Run the same concurrent background-edit comparison separately on Chromium/Electron web-backed inputs (`chromium_act` vs AX).

To rerun the local suite without filling the system disk:

```sh
mkdir -p /Volumes/ssd1tb/tmp
scratch=$(mktemp -d /Volumes/ssd1tb/tmp/freejump-verify.XXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/tmp"
TMPDIR="$scratch/tmp" swift test --scratch-path "$scratch/build" --jobs 8 --no-parallel
TMPDIR="$scratch/tmp" swift run --scratch-path "$scratch/build" FreeJumpEval
```
