# FreeJump Architecture

FreeJump is a native macOS Swift Package (`Package.swift`) split into four clean targets so core lifecycle, safety invariants, and protocol parsing stay thoroughly testable without launching UI or granting Accessibility permission.

## System Overview

```mermaid
flowchart LR
    subgraph App["FreeJump.app (Main Process · Holds Optional AX Permission)"]
        Pill["FloatingComposerPanel<br/>(320×40 pill + Whisper)"]
        Chat["Expanded Chat / Settings / Doctor<br/>(SwiftUI + AppKit)"]
        Coord["TurnCoordinator actor<br/>(monotonic generation fencing)"]
        Reg["AgentRegistry actor<br/>(PATH discovery + --version)"]
        Bridge["MCPBridgeServer<br/>(0600 Unix domain socket)"]
        Exec["VerifiedActionExecutor<br/>+ ApprovalGate (30 s TTL)"]
        Scope["WindowScopeManager<br/>(opaque refs + blocklist)"]
    end

    subgraph Child["Agent Child Process Group (POSIX pgid)"]
        CLI["claude / codex / opencode / pi"]
        MCP["FreeJumpMCP stdio helper<br/>(NO AX permission)"]
    end

    AX["macOS Accessibility API"]

    Pill --> Coord
    Chat --> Coord
    Chat --> Reg
    Coord --> CLI
    CLI <-->|"stdin/stdout JSON-RPC"| MCP
    MCP <-->|"random per-session token"| Bridge
    Bridge --> Exec
    Exec --> Scope
    Scope --> AX
```

## Targets

| Target | Type | Responsibility |
| --- | --- | --- |
| `FreeJumpCore` | Library | Agent backends (`FastGUIBackend`, `ClaudeCodeAdapter`, `CodexAdapter`, `OpenCodeAdapter`, `PiAdapter`), parallel orchestration (`Orchestrator`, `WorkerSession`, `ResourceBroker`, `SubtaskPlan`, `SubtaskScheduler`, `WorkerResult`, `SynthesisStep`, `ParallelPreferences`), shared SQLite memory (`SharedMemoryStore`, `MemoryPreferences`, `MemoryWriteGuard`, `MemoryContextBuilder`, `AppDiscoveryHook`, `MemoryExportImport`), agent presence (`AgentPresenceEvent`, `AgentPresenceSink`, `MultiAgentHighlightTracker`, `PresenceLabelSanitiser`, `DisplayCoordinateMapper`, `AgentPresencePreferences`, `PresenceAnnouncementLimiter`, `PointerTakeoverClassifier`), `BuiltInAppSkillRegistry`, `AppIntentPreRouter`, `ScreenMapping`, `SecureFieldMasker`, `KeyboardLayoutResolver`, `StreamGuard`, `OverlayAnnotationCommand`, `InjectedInputTracker`, `ActionableElementTable`, `LocalInstantCommandRouter`, `LocalProviderDiscovery`, `CustomFastGUIConfigStore`, `FastGUICommandParser`, `MacGUIExecutor`, `TurnCoordinator`, `AgentRegistry`, `WindowScopeManager`, `MacToolContractValidator` (`18` tools + `ToolResourceClass` + hard shell deny-list), `ApprovalGate` (FIFO queue with worker attribution), `VerifiedActionExecutor`, `MCPBridgeServer` (per-worker tokens + generation fencing), `MacPermissionService`, `FloatingPillStatusFormatter`, `RouterProfile`, `OwnedProcessGroup`, and `DoctorDiagnostics`. |
| `FreeJumpApp` | Executable (`FreeJump`) | macOS menu-bar UI (`MenuBarExtra`), `FloatingComposerPanel` (`NSPanel`), global Carbon hotkey (`⌥ Space`), multi-display `TargetOverlayController` (up to 3 coloured worker highlights, virtual cursor only for the foreground lease holder), `PresenceVoiceOverAnnouncer`, `ParallelViews` (`SubtaskPlanCard`, `WorkerListView`), `ChatComposer`, `MarkdownText`, 5-tab `SettingsView` (`Agents`, `Memory`, `Voice`, `Permissions`, `General`), standalone `DoctorWindowController`, drag-and-drop `PermissionSetupView`, **Glide** brand assets, and `en`/`vi` `Localizable.xcstrings` (`363` keys). |
| `FreeJumpMCP` | Executable (`FreeJumpMCP`) | Unprivileged stdio MCP server bundled at `FreeJump.app/Contents/MacOS/FreeJumpMCP` (supports internal per-session and opt-in `--external` mode for Cursor/Claude Desktop/Codex). Strictly validates all `25` tool schemas (`contracts/`) before forwarding calls over the authenticated `0600` Unix socket to `FreeJump.app`. |
| `FreeJumpFixture` | Executable | Deterministic macOS test fixture app adapted from Freefall's `FixtureApp` (MIT) for real-Mac AX verification. |
| `FreeJumpCoreTests` | Test target | `8` XCTests + `191` Swift Testing tests across `43` suites covering parallel orchestration, `ResourceBroker`, `SubtaskPlan`, `SubtaskScheduler`, `WorkerResult` prompt-injection defence, `SynthesisStep`, worker isolation, approval queues, shared-memory concurrency, multi-agent presence, single-agent presence, sanitisation, multi-display coordinate mapping, VoiceOver rate limiting, pointer takeover classification, shared SQLite memory, AX diffing/stale-target guard, `SecureFieldMasker`, `StreamGuard`, shell hard-deny, Fast GUI streaming, Guide Mode overlays, instant EN/VI commands, provider discovery, Smart Auto-Approval, turn fencing, cancellation, adapters, `18` MCP tool contracts, permissions, approval replay protection, voice, and UI policy helpers. |

## Core Lifecycle & Concurrency Guarantees

1. **Generation fencing (`TurnCoordinator`)**: Every session change or `Stop` bumps a monotonic `generation` counter. Late callbacks from prior processes or expired approvals are silently dropped.
2. **Single terminal event per turn**: Duplicate sends while running/stopping are rejected; every turn ends with exactly one terminal outcome (`success`, `cancelled`, or `failure`).
3. **Hard process-group cancellation (`OwnedProcessGroup`)**: Children are spawned in their own POSIX process group (`POSIX_SPAWN_SETPGROUP`). `Stop` sends `SIGTERM` to `-pgid`, waits briefly, then sends `SIGKILL` so child tool subprocesses never linger.
4. **Warm MCP reuse**: While Accessibility is granted and the agent supports MCP, `MCPBridgeServer` stays alive across turns so `TurnCoordinator.configureSession` retains the warm agent CLI process instead of cold-starting on every follow-up prompt.
5. **Batched Accessibility snapshots**: `LiveAXWindowDriver.snapshotWindow` uses `AXUIElementCopyMultipleAttributeValues` (1 Mach IPC call instead of 6 per node), skips `value`/`isSettable` on container-only roles, records bounded non-secure element frames (`AgentPresenceRect`), and enforces depth/node/text limits with a `0.25 s` messaging timeout.
6. **Agent presence pipeline**: `TurnCoordinator`, `FastGUIBackend`, and `VerifiedActionExecutor` emit typed `AgentPresenceEvent`s (phase, point, target rectangle, sanitised label, tool kind, backend, generation, monotonic sequence, and optional worker identity/colour/lease state) through `AgentPresenceSink`. `TargetOverlayController` maintains one click-through, capture-hidden (`sharingType = .none`) panel per `NSScreen`, projects coordinates via `DisplayCoordinateMapper`, fences stale generations with `AgentPresenceGenerationFence`, supports three modes (`Off`, `Highlight only`, and `Cursor & highlight`), hides the virtual cursor on non-injected user pointer takeover, and orders out every panel with zero idle timers or event monitors. `PresenceVoiceOverAnnouncer` posts concise, rate-limited, deduplicated Accessibility announcements when enabled.
7. **Parallel orchestration (`Orchestrator`, `ResourceBroker`, `SubtaskScheduler`)**: Single-agent turns run as a zero-child `Orchestrator` wrapping `TurnCoordinator`. Opt-in parallel plans (`delegate` or `spawn_subtask`) are validated by `SubtaskPlanValidator`, execute independent `compute` and `background_read` subtasks concurrently over window-targeted `FastGUIBackend` workers, guard `background_write` with exclusive per-window leases, serialise `foreground` actions under one exclusive foreground lease, isolate worker scopes/tokens/tool allow-lists, and merge sanitised `<untrusted_worker_result>` blocks through `SynthesisStep`. See [docs/PARALLEL_AGENTS.md](PARALLEL_AGENTS.md).

## Security Boundaries

- **Privilege separation**: `FreeJumpMCP` holds no Accessibility permission and cannot bypass `ApprovalGate` or `WindowScopeManager`. `MCPBridgeServer` enforces session-token authentication and rejects calls from stale generations.
- **Opaque references**: Internal PIDs and `AXUIElement` handles never leave `FreeJump.app`. Agents only receive short-lived opaque refs (`win_...`, `el_...`).
- **Shared memory guard**: `SharedMemoryStore` (`memory.sqlite`, `0600`) uses system `libsqlite3` with WAL and FTS5 (plus `LIKE` fallback). Every write passes through `MemoryWriteGuard` (redaction, injection rejection, blocked apps, secure-field exclusion), and `MemoryContextBuilder` wraps recalled entries in untrusted-data framing under strict UTF-8 byte budgets. Global facts proposed via `memory_remember` always require native `ApprovalGate` confirmation. See [docs/MEMORY.md](MEMORY.md).
- **One-use native approval**: Mutating tools (`focus_window`, `press`, `set_value`, `memory_remember` with `scope: "global"`, etc.) generate a bound approval request in `ApprovalGate` (default Deny, `30 s` expiry, Return never approves). Immediately before dispatch, `VerifiedActionExecutor` re-validates both `generation` and target window/element identity.
- **Built-in exclusions**: `1Password`, `Keychain Access`, `Passwords`, and `Bitwarden` are never offered in window scope; `AXSecureTextField` values are never read or written.
- **Secret redaction**: `SecretRedactor` scrubs credentials from streaming events and diagnostics; exported diagnostics never contain prompts, tokens, or document text.
- **Input hygiene**: `MacToolContractValidator` rejects unexpected fields, oversized text, control characters, and Unicode bidi overrides to prevent spoofed confirmation cards.

## Brand & Release Scripts

- `scripts/render-icon.swift`: Renders official Figma **Glide** SVGs (`Resources/Brand/*.svg`) into `Resources/FreeJump.icns` and bundled PNGs.
- `scripts/render-social-preview.swift`: Renders the `1280×640` Open Graph banner (`docs/assets/social-preview.png`).
- `scripts/bundle.sh`: Compiles release `FreeJump` + `FreeJumpMCP`, packages `FreeJump.app`, signs with `Developer ID Application` (Hardened Runtime + timestamp) or ad-hoc, and runs `codesign --verify --deep --strict`.
- `scripts/release-dmg.sh`: Builds, signs, optionally notarizes (`FREEJUMP_NOTARY_PROFILE`) and staples a compressed UDZO `.dmg` with `Applications` symlink, `.VolumeIcon.icns`, and `SHA256SUMS.txt`.
