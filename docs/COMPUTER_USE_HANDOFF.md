# FreeJump computer-use handoff

The ongoing goal is to improve FreeJump's macOS desktop agent using observed Cua Driver behavior as a reference. The immediate benchmark is two windows of one app: the agent edits A while a person types in B. Measure focus, routing errors, and input that continues after takeover.

## What changed

- Background FastGUI turns use scoped Accessibility reads and writes. They cannot switch to foreground input automatically. If a background operation is unavailable, the agent can ask the user how to proceed.
- Agents can target a specific window with `assignedWindowRef`. App-only worker assignments require one eligible window. Workers have separate window scopes and held-input state, with a shared emergency stop fence.
- `read_window` produces snapshot-bound element references. `set_value` replaces a writable field, and `insert_text` inserts at the caret or replaces the selection. Both check exact ownership, exclude secure fields, and verify the field value through Accessibility. Read-back confirms the accessibility value at that moment. Saving a file or submitting a form requires separate verification.
- Cancellation reaches the scheduler task and its approval request. Double-Esc suspends input synchronously on recognition, then tears down the turn and its workers. A stopped parallel plan cannot publish its stale final answer.

Start with [FastGUIBackend](../Sources/FreeJumpCore/Adapters/FastGUIBackend.swift), [WindowScope](../Sources/FreeJumpCore/WindowScope.swift), [VerifiedActionExecutor](../Sources/FreeJumpCore/VerifiedActionExecutor.swift), [InputDispatchFence](../Sources/FreeJumpCore/InputDispatchFence.swift), and [SubtaskScheduler](../Sources/FreeJumpCore/Parallel/SubtaskScheduler.swift).

## Evidence collected

| Check | Observed result | Scope |
| --- | --- | --- |
| Swift tests | 269 passed | Local arm64 macOS 27.2. The live app matrix is opt-in. |
| FreeJumpEval | 24/24 task cases, 16/16 safety cases, zero unapproved actions | Scripted baseline. |
| TextEdit with A and B open | FreeJump and Cua Driver 0.86.0 both edited A in 3/3 trials and preserved B's text | FreeJump verified B's focus before and after each edit. Cua's observed window stacking was unchanged. No typing in B or continuous focus sampling in these trials. |
| FreeJump double-Esc | 100 simulated AppKit trials. Median 0.015 ms and p95 0.048 ms from the second event's timestamp to input suspension | App-local event delivery and fence revocation. Hardware delivery, global event routing, and full teardown latency remain unmeasured. |
| Cua MCP cancellation | The delayed write was absent in 3/3 cancelled scripts. An uncancelled control wrote successfully. | The cancellation notification produced no terminal reply in the observation window. The experiment does not yield a comparable stop latency. |

The signed local FreeJump build was installed in `/Applications` and a running process was verified. Cua Driver 0.86.0 was already installed and had Accessibility and Screen Recording permission on that Mac. Local installation and permissions are machine-specific.

## Next session

1. Recreate two disposable TextEdit documents on the same Mac. Confirm B is focused and keep all test input in those documents. Record document and window identities, application versions, and permissions.
2. While each driver writes unique marked text in A, type a known sequence into B. Use simulated input for a repeatable dry run and label it as simulated. For the physical trial, sample the focused window continuously and verify exact content in both documents, including dropped, duplicated, or misrouted characters.
3. Exercise takeover during an active input sequence. Record the trigger time, last delivered input, and time the turn ends separately. Measure FreeJump's double-Esc and Cua's MCP cancellation through their actual entry points. Use the same start and stop definitions for any direct latency comparison.
4. Repeat on accessibility-backed controls outside TextEdit. Record unsupported controls, whether the edited state persists on save, and whether each driver stays in the background. Compare web-backed fields separately.

To rerun the local suite without filling the system disk:

```sh
mkdir -p /Volumes/ssd1tb/tmp
scratch=$(mktemp -d /Volumes/ssd1tb/tmp/freejump-verify.XXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/tmp"
TMPDIR="$scratch/tmp" swift test --scratch-path "$scratch/build" --jobs 8 --no-parallel
TMPDIR="$scratch/tmp" swift run --scratch-path "$scratch/build" FreeJumpEval
```
