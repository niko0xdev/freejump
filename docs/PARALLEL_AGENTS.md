# Parallel Sub-agents

FreeJump supports **opt-in parallel sub-agents** so the main agent can split multi-app tasks into validated subtasks, run independent reads and compute work concurrently, and merge the results into one cited answer without weakening FreeJump's safety model.

Parallel mode is **Off by default** in **Settings › General › Parallel sub-agents**. When switched off, FreeJump runs the exact single-agent `TurnCoordinator` path with zero behavioural change.

---

## Architecture

```mermaid
flowchart TB
    Main["Orchestrator actor<br/>(parentGeneration + primaryCoordinator)"]
    Plan["SubtaskPlanValidator<br/>(max 6 subtasks, cycle check, blocklist)"]
    Sched["SubtaskScheduler actor<br/>(DAG order, AsyncStream wakeup, budgets)"]
    Broker["ResourceBroker actor<br/>(foreground lease, window R/W leases, caps, RAM guard)"]
    W1["WorkerSession 1<br/>(window-targeted Fast GUI)"]
    W2["WorkerSession 2<br/>(window-targeted Fast GUI)"]
    W3["WorkerSession 3<br/>(window-targeted Fast GUI)"]
    Synth["SynthesisStep<br/>(untrusted-data framing, citations, fallback)"]
    Presence["MultiAgentHighlightTracker<br/>(max 3 coloured frames, 1 pointer)"]

    Main --> Plan --> Sched
    Sched --> Broker
    Sched --> W1 & W2 & W3
    W1 & W2 & W3 --> Synth --> Main
    W1 & W2 & W3 --> Presence
```

### Tool Resource Classes (`ToolResourceClass`)

Every tool in `MacToolName` (`18` total) declares its resource class via a compile-time exhaustive switch and exposes `"resource_class"` in MCP `tools/list`:

| Class | Tools | Concurrency Rule |
| --- | --- | --- |
| `compute` | `memory_recall`, `memory_remember`, `spawn_subtask` | Runs freely in parallel (no screen or window lease). |
| `background_read` | `list_scoped_windows`, `read_window`, `capture_screen` | Shared per-window read lease; multiple readers overlap freely without raising focus. |
| `background_write` | `press`, `set_value` | Exclusive per-window write lease; never overlaps readers or other writers on the same window. |
| `foreground` | `focus_window`, `open_app`, `open_url`, `click`, `type_text`, `paste_text`, `press_key`, `scroll`, `drag`, `move_mouse` | Exclusive global foreground lease; serialised one segment at a time. |

### Key Components (`Sources/FreeJumpCore/Parallel/`)

- **`ResourceBroker`**: Manages the exclusive foreground lease, shared-read / exclusive-write per-window FIFO leases, worker cap (`1`–`4`, default `3`), CLI process cap (`2`), per-provider request concurrency with rate-limit backoff, and a free-memory guard (`host_statistics64`). Combined acquisitions always take `foreground` before any window lease to prevent deadlocks. Every grant, release, refusal, and cancellation is logged with zero screen or prompt content.
- **`Orchestrator` & `WorkerSession`**: Parent coordinator owning `primaryCoordinator` (the zero-child single-agent path), worker lifecycles, `ResourceBroker`, `ApprovalGate`, and orchestrator-level `AppDiscoveryHook` (ensuring at most one new-app discovery nudge per app across all concurrent workers). Parent **Stop** bumps `parentGeneration`, cancels every child worker, invalidates queued approvals, and releases every lease.
- **`SubtaskPlan` & `SubtaskPlanValidator`**: Shared JSON schema used identically by Fast GUI's `delegate { ... }` command and MCP's `spawn_subtask` tool. Enforces maximum `6` subtasks, unique IDs, Kahn topological cycle detection, blocked-app checks, `500`-character instruction caps, parent permission-mode caps, and mandatory user approval for any write or foreground plan.
- **`SubtaskScheduler`**: Executes approved plans in deterministic dependency order using an `AsyncStream` completion wakeup (so downstream subtasks start immediately without waiting for slower siblings). Enforces per-subtask step, wall-clock, and token budgets, capped transient retries (read-only/compute only), `.partialResults` versus `.abortAll`, and full `SubtaskTimeline` recording.
- **`SynthesisStep`**: Merges framed `WorkerResult` objects with worker/app citations, names every failed, timed-out, or cancelled worker explicitly, applies `SecretRedactor`, and falls back to a deterministic no-LLM summary if the model call fails.
- **Window-targeted Fast GUI reads**: When `assignedWindow` is set, `FastGUIBackend` reads AX text, element tables, frames, and optional `ScreenCaptureKit` window captures from the assigned window without calling `activate()` or `kAXRaiseAction`, and reuses a memory block built once per subtask.

---

## User Guide

### What Runs in Parallel vs Serialised
- **Parallel:** Background AX window reads (including minimised windows), non-screen compute work (memory lookups, text processing), and independent API calls.
- **Queued per window:** Background AX writes (`press`, `set_value`) on the same window.
- **Serialised globally:** Any action that moves the system pointer, types via `CGEvent`, opens apps or URLs, or changes window focus. Only the holder of the exclusive foreground lease displays the virtual agent cursor; read-only workers display up to three colour-coded highlight frames labelled with their worker name.

### Settings (**Settings › General › Parallel sub-agents**)
- **Enable parallel sub-agents** (default: **Off**).
- **Max parallel workers** (`1`–`4`, default: `3`).
- **Auto-run read-only plans without asking** (default: **Off**; plans containing any write or foreground subtask always require explicit user approval).
- **Minimum free memory guard** (`512 MB`–`4096 MB`, default: `1024 MB`).

Changes take effect on the **next** plan, never mid-flight.

---

## Cross-Agent Prompt-Injection Threat Model

When multiple workers read untrusted content from different apps and return results to the higher-privilege main agent, hostile text could try to hijack the orchestrator or sibling workers. FreeJump enforces these boundaries:

1. **No free-form instruction channel:** `WorkerResult` contains only `status`, `summary`, bounded `evidence` (`sourceApp` + capped `snippet`), `errorMessage`, `durationMs`, and `tokensUsed`.
2. **Sanitisation and untrusted framing:** `WorkerResultSanitiser` strips control characters and Unicode bidi overrides, neutralises embedded `</untrusted_worker_result>` closing tags, runs `SecretRedactor`, enforces length/byte caps (`4096` B max frame), and wraps every result in `<untrusted_worker_result>` untrusted-data framing.
3. **Escalation rule (`CrossAgentEscalationGuard`):** A write, foreground, or new-app action may never be started solely because a worker's output requested it; it requires explicit user approval or direct grounding in the original user prompt.
4. **Worker-to-worker isolation:** Workers never receive raw output from sibling workers. Each worker gets its own `WindowScopeManager` restricted to its `assignedApps`, its own random per-worker `MCPBridgeServer` token (cross-token calls return `unauthorized`), and a strict tool allow-list derived from its `ToolResourceClass`.
5. **FIFO `ApprovalGate` queue:** Pending requests carry `workerName` and queue count, and each request's expiry timer starts only when shown on screen. Batch approval is strictly restricted to read-only, non-mutating, non-foreground requests from the same worker; it is impossible for writes or foreground actions.
6. **Permanent exclusions:** Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`), macOS authentication UI agents, and `AXSecureTextField` contents and frames remain unreachable to every worker.

---

## Benchmark Results (#79)

Measured on real hardware (`macOS 27.2 Build 26B123`, `arm64`, provider `Claude Code settings`, `model=claude-coding[1m]`, `fastTextModel=claude-free`, throwaway script outside the repo, `exit 0`).

### Scenario 1 – Live window-targeted Fast GUI reads (3 runs each)

- **Two matched apps (`Mail` + `Messages`)**, `task-1583`:
  - Sequential runs: `4.36 s` (`Mail: 1.96 s`, `Messages: 2.41 s`), `7.87 s` (`Mail: 3.59 s`, `Messages: 4.28 s`), `8.24 s` (`Mail: 5.37 s`, `Messages: 2.87 s`) – **median `7.87 s`**.
  - Parallel runs (`SubtaskScheduler`): `3.02 s` (`mail: 3.02 s`, `messages: 2.40 s`), `2.65 s` (`mail: 2.62 s`, `messages: 2.65 s`), `2.04 s` (`mail: 2.04 s`, `messages: 2.02 s`) – **median `2.65 s`**.
  - **Measured speedup: `2.96×`** (exceeds the `1.8×` target), lease wait `0.0–0.1 ms`.
- **Single matched app (`Slack`)**, `task-1587` (reported separately because `LiveAXWindowDriver.availableWindows()` only matched Slack on screen after `open -g -a Slack` hid the other Space/window state in that run):
  - Sequential median: `2.30 s` (`2.29 s`, `2.47 s`, `2.30 s`).
  - Parallel median: `2.38 s` (`1.74 s`, `2.38 s`, `3.65 s`), ratio `0.97×` (expected with one active window).
- **Honest follow-up note:** In the second run `Slack` was matched while `Mail` and `Messages` were omitted by the `0.10 s` AX discovery timeout / `optionOnScreenOnly` pre-filter. Relaxing window discovery timeout for explicit worker-scoped app names is a recommended follow-up.

### Scenario 2 – Mixed plan (2 `background_read` + 1 `foreground` lease)
- `fg` (`foreground`): `43.9–44.2 ms`, lease wait `0.0 ms`, `completed`.
- `r1` (`background_read`): `44.2–57.5 ms`, lease wait `0.0 ms`, `completed`.
- `r2` (`background_read`): `32.4–43.9 ms`, lease wait `0.0–0.1 ms`, `completed`.
- Unapproved actions observed: **0**.

### Scenario 3 – 3 Finder folders (directory reads)
- Cold cache: `36.73 ms` sequential vs `0.27 ms` parallel (`136×`).
- Warm cache: `0.50 ms` sequential vs `0.27 ms` parallel (`1.85×`).

---

## Research: Virtual or Second Display for Parallel GUI Work (#81)

### Question
Could FreeJump create a virtual display (or target a secondary monitor) so two agents perform foreground pointer and keyboard actions truly in parallel?

### Findings
1. **WindowServer & HID architecture:** macOS maintains **one global HID pointer position**, **one active keyboard focus**, and **one frontmost application (`NSWorkspace.frontmostApplication`)** per user session (`CGSession`). Moving a window onto a second or virtual display does **not** give it independent keyboard focus or an independent mouse cursor.
2. **`CGEvent` limitations:** Posted `CGEvent` mouse events (`click`, `drag`, `scroll`) warp the single shared global cursor to coordinates inside the display's `CGDisplayBounds`, interrupting the user or a sibling worker. Keyboard events delivered through `CGEventPost` go to the single global focused app unless targeting a specific PID (`CGEventPostToPid`), which bypasses normal responder chains and breaks in Electron, Chromium, and many native apps.
3. **Virtual display APIs (`CGVirtualDisplay`):** Creating software displays requires **private, undocumented CoreGraphics SPI** (`CGVirtualDisplay`, `CGVirtualDisplayDescriptor`, `CGVirtualDisplaySettings`). Private APIs risk silent breakage across macOS point releases, complicate Developer ID notarization, and cannot bypass single-session focus sharing.
4. **Permissions, stability, and security risks:**
   - **Invisible actions:** Rendering agent work on an off-screen virtual display hides live mutations from the user, weakening FreeJump's core guarantee that every action is visible and interruptible.
   - **Display-layout side effects:** Attaching/detaching virtual displays triggers `NSApplication.didChangeScreenParametersNotification`, rearranges user windows, affects Spaces, and increases ScreenCaptureKit and WindowServer GPU/memory load.
   - **TCC and auditability:** No extra entitlement fixes the underlying single-focus model, and multi-display focus races create hard-to-diagnose cross-app mis-clicks.

### Recommendation
**Do not adopt virtual displays for parallel foreground GUI work in FreeJump.** Keep the current v1 design:
- Parallelise **background AX reads** and **compute** (which the spike proved achieve `~2.5–3×` real-world speedups with zero focus stealing and work even on minimised windows).
- Serialise **foreground pointer and keyboard actions** cleanly through `ResourceBroker`'s exclusive foreground lease so every mutating action stays visible on screen and safe to interrupt.
- If a future use case strictly needs parallel *interactive* GUI sessions, isolate them in separate macOS user sessions or lightweight VMs (`Virtualization.framework`), not a hidden `CGVirtualDisplay` inside the user's desktop session.
