<p align="center">
  <img src="docs/assets/freejump-icon.png" width="92" height="92" alt="FreeJump Glide icon" />
</p>

<h1 align="center">FreeJump</h1>

<p align="center">
  <strong>Open-source Skydive alternative for macOS.</strong><br/>
  A lightweight floating pill and safe MCP Mac-control companion for the AI agent CLIs already on your Mac.
</p>

<p align="center">
  <a href="https://github.com/niko0xdev/freejump/releases/tag/v0.7.28"><img src="https://img.shields.io/badge/release-v0.7.28-6366F1?style=flat-square" alt="Release v0.7.28" /></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon%20%7C%20Intel-25252A?style=flat-square" alt="macOS 14+ Apple Silicon and Intel" />
  <img src="https://img.shields.io/badge/Apple-Notarized%20%26%20Signed-354F31?style=flat-square" alt="Apple Notarized" />
  <img src="https://img.shields.io/badge/Swift-5.10%2B-F05138?style=flat-square" alt="Swift 5.10+" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-516074?style=flat-square" alt="License Apache-2.0" /></a>
</p>

<p align="center">
  <a href="https://github.com/niko0xdev/freejump/releases/latest"><strong>Download DMG (v0.7.28)</strong></a> ·
  <a href="docs/ARCHITECTURE.md">Architecture</a> ·
  <a href="docs/PARALLEL_AGENTS.md">Parallel Agents</a> ·
  <a href="docs/MEMORY.md">Memory</a> ·
  <a href="docs/PERMISSIONS.md">Safety &amp; Permissions</a> ·
  <a href="SPONSOR.md">Sponsor</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

<p align="center">
  <img src="docs/assets/social-preview.png" alt="FreeJump floating pill, Glide mascot, and supported agent CLIs" width="820" />
</p>

## Screenshots

<p align="center">
  <img src="docs/assets/screenshot-doctor.png" width="460" alt="FreeJump v0.7.15 Doctor — live macOS permission checks and redacted diagnostics" />
</p>

<p align="center">
  <sub><strong>FreeJump v0.7.15 Doctor</strong> (macOS 26.5.1, Retina) showing the Cool-Slate + Electric Indigo design system, hairline borders, and on-device permission checks. The floating pill and virtual-cursor overlay intentionally set <code>sharingType = .none</code> so agent screenshots never capture FreeJump's own UI.</sub>
</p>

---

## Why FreeJump?

- **Autonomous Fast GUI (Direct) & CLI modes** — Run FreeJump's pure-Swift **Fast GUI** direct SSE engine (zero CLI cold start, live `ScreenCaptureKit` vision, autonomous `plan` / `step_done` / `ask` multi-step loop, `AgentTurnMemoryCompactor` multi-turn compaction, self-recovery with automatic `low` → `medium` reasoning effort escalation and AX/vision refresh, 1-step fast-finish for simple reads/summaries, zero-focus-steal background fast-read, and `24` built-in macOS app skills with EN/VI aliases plus dynamic running-app pre-routing) **or** drive `claude`, `codex`, `opencode`, `pi`, and `gemini` directly using their existing local login and configuration.
- **Minimalist-modern floating pill & UI (`v0.7.12+`)** — Cool-Slate + Electric Indigo/Cyan design system (`FJTheme`), hairline `0.5pt` borders, compact `36pt` auto-sizing pill with animated Indigo→Cyan running border, sliding Settings tabs, customizable global hotkey (default **`⌥ Space`**), drag to any screen corner (position saved), slash commands (`/guide`, `/dry`, `/ask`, `/auto`, `/lock`, `/record`, `/brief`, `/demo`), mic button for voice input with barge-in, context attachments, mid-task steering, `Esc ×2` emergency stop, `freejump://` URL scheme (`open`, `ask`, `guide`, `doctor`), App Intents, and a quiet result whisper that dims after 30 seconds and auto-dismisses after 2 minutes.
- **Visible native macOS GUI control (`33` MCP tools + Chromium CDP/WebMCP + layer-aware `#N` table, 20×20 occlusion, Vision OCR fusion & Set-of-Mark)** – Tier-1 structured API tools (`run_shortcut`, `run_applescript` with `12` vetted templates, `safari_read`, `safari_navigate`, `chromium_read`, `chromium_navigate`, `chromium_webmcp`, `chromium_tabs`, `chromium_act`, `chromium_scrape`, `web_search` strictly over HTTPS/loopback), Tier-2 scoped AX tools (`list_scoped_windows`, `read_window` with `query`/`changes_only`, `focus_window`, `press`, `set_value`, `invoke_menu`, `verify_state`), Tier-3 native GUI tools (`open_app`, `open_url`, `capture_screen`, `click`, `drag`, `move_mouse`, `type_text`, `paste_text`, `press_key`, `scroll`), shared memory tools (`memory_recall`, `memory_remember`), Keychain `vault_fill` (always requires approval), `mobile_control` (iOS Simulator / Android `adb`), and `spawn_subtask`, each classified by `ToolResourceClass`. Opt-in **External MCP Server** (`FreeJumpMCP --external`) exposes these guarded tools to Cursor, Claude Desktop, and Codex over a `0600` local socket with Keychain token auth.
- **Opt-in parallel sub-agents ([docs/PARALLEL_AGENTS.md](docs/PARALLEL_AGENTS.md))** – Split multi-app read tasks across up to `4` isolated workers via `delegate` or `spawn_subtask` with `ResourceBroker` leases, DAG scheduling, cross-agent prompt-injection defence, FIFO worker-attributed approvals, multi-agent presence, and cited `SynthesisStep` summaries. Measured `2.96×` faster median (`7.87 s` to `2.65 s`) on two-app background reads; **Off by default** in **Settings › General**.
- **Agent presence overlay (virtual cursor, highlights, and VoiceOver)** – One click-through, capture-hidden (`sharingType = .none`) overlay panel per display showing a redesigned Bezier virtual agent cursor (motion ribbon, click ripple, phase-aware collaborator pill, and 180 ms lead glide), corner-bracket HUD highlight frames (solid acting, scan-sweep looking, amber pulsing approval, and red failed shake), sanitised plain-text labels that never expose typed text or secrets, pointer-takeover fade, Reduce Motion and Increase Contrast support, and rate-limited VoiceOver announcements. Configure **Off**, **Highlight only**, or **Cursor & highlight** in **Settings › General**.
- **Shared memory across all supported backends ([docs/MEMORY.md](docs/MEMORY.md))** – One local SQLite database (`memory.sqlite`, `0600`, WAL, FTS5 with `LIKE` fallback) shared by Fast GUI, Claude Code, Codex, OpenCode, Pi, and Gemini CLI, with `MemoryWriteGuard` redaction/injection rejection, bounded untrusted-data framing, a rate-limited new-app discovery hook, explicit chat/voice "remember that…" / "nhớ rằng…" commands with Undo, **Settings › Memory** management, and versioned JSON export/import.
- **Local voice** — Push to talk in English or Vietnamese with bundled TinyASR, Apple on-device dictation, or a local Whisper server. Hear replies and preview both languages with macOS voices. [Voice setup](docs/VOICE.md)
- **Everyday-work speed boost (`v0.7.18`)** — Persisted `ProviderCapabilityCache` (24h TTL; eliminates repeat HTTP 400/404 probe stalls), zero-LLM `WebIntentPreFetcher` (live price/weather/news answered in 1 turn with no screenshot), Agent Desktop-aware `uiStateSnapshot()` + tighter `smartSettleAfterActions`, empty-desktop consent-scan skip, HTTP/2 `remoteSession` tuning, trimmed click/type/paste micro-delays, O(1) `WindowOcclusionFilter` fast-path, and zero cursor-glide wait on the invisible virtual display.
- **Isolated Agent Desktop Mode (`v0.7.17`, on by default)** — Wired `CGVirtualDisplay` (`AgentScreenManager`) end-to-end into `MacGUIExecutor`, `FastGUIBackend`, and `FreeJumpApp`: strict virtual-display screenshot routing, non-focus-stealing `open_app`/`open_url`, coordinate & keyboard focus guards that refuse touching your main display, live `CGEventTap` pointer fencing, automatic handoff window exchange, a 1-click composer toggle chip (to turn it off/on anytime), and a non-activating live mini-preview panel (`Bring Here` / `Return` / `Stop Desktop`).
- **AutoCua-parity upgrades (`v0.7.16`)** — Pure-Swift **20×20 occlusion filtering**, **Apple Vision OCR element fusion** (`AXOCRText`), **1080p Set-of-Mark `#N` annotation** (quality JPEG `0.85`), **clipboard concealment markers** (`TransientType`/`ConcealedType`), **skip-scan optimization**, **zero-exposure Keychain Credential Vault** (`vault_fill`), **universal `web_search`** (Keychain Brave/Tavily/Serper or zero-key DDG Lite + Wikipedia), **mid-run context compression** with live token ring, **Fast / Quality mode**, **Human Handoff Bar** (pauses safely on TCC consent dialogs), **opt-in Agent Virtual Display (Beta)**, **mobile control** (iOS Simulator + Android `adb`), **resumable redacted Saved Chats & JSON audit export**, **domain-matched web skills**, and **opt-in owner-only Telegram remote control**.
- **Smart Auto-Approval, privacy filter & eval suite** — In **Auto** mode, safe GUI actions run directly with `Esc ×2` and physical-click takeover stop. An on-device Vision **Screen Privacy Filter** redacts emails, phones, cards, IBANs, JWTs, and API keys before JPEG encoding. Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`), macOS auth UI agents (`SecurityAgent`, `LocalAuthenticationUIAgent`, `CoreServicesUIAgent`), custom user blocklists, `AXSecureTextField` inputs (also redacted in screenshots), destructive shell commands (`rm -rf`, `sudo`, `curl | sh`), destructive shortcuts (`cmd+q`, `cmd+w`, `ctrl+cmd+q`, `shift+delete`), and EN/VI irreversible actions (`3 s` countdown even in Auto mode) remain protected or require native **one-use confirmation** (default **Deny**; Return never approves). Verified by `FreeJumpEval`: **`24/24` tasks, `16/16` injection/safety cases, `0` unapproved actions** ([baseline](docs/eval/baseline-v0.7.15.md)).
- **Native macOS, tiny footprint** — Built with Swift, SwiftUI, and AppKit. Separate signed & notarized DMGs for **Apple Silicon (`arm64`)** and **Intel (`x86_64`)** (~7 MB each).

## Meet Glide

**Glide** the flying squirrel keeps app state legible at a glance — never replacing status text or security confirmations:

| <img src="docs/assets/mascot-ready.png" width="76" alt="Glide Ready" /> | <img src="docs/assets/mascot-working.png" width="76" alt="Glide Working" /> | <img src="docs/assets/mascot-waiting.png" width="76" alt="Glide Waiting" /> | <img src="docs/assets/mascot-done.png" width="76" alt="Glide Done" /> |
| :---: | :---: | :---: | :---: |
| **Ready** | **Working** | **Waiting for you** | **Done** |
| Empty states &amp; Doctor when all checks pass | Rides inside the running pill while your agent works | Shown beside native permission &amp; Mac-action approvals | Shown after a completed response or granted permission |

## Quick Start

1. **Download** from [GitHub Releases (`v0.7.28`)](https://github.com/niko0xdev/freejump/releases/latest) (Developer ID signed &amp; Apple notarized) and drag **FreeJump.app** into **Applications**:
   - **Apple Silicon (`arm64`)** — `FreeJump-0.7.28-arm64.dmg`
   - **Intel Mac (`x86_64`)** — `FreeJump-0.7.28-x86_64.dmg`
   ```sh
   # One-line SHA-256 verified installer
   curl -fsSL https://raw.githubusercontent.com/niko0xdev/freejump/main/scripts/install.sh | sh

   # Or install via Homebrew Cask
   brew install --cask niko0xdev/tap/freejump

   # Or verify downloaded DMG checksum manually
   shasum -a 256 -c SHA256SUMS.txt
   ```
2. **Launch &amp; summon** — Press **`⌥ Space`** (or click **Glide** in the menu bar) to toggle the floating pill. Switch your default agent anytime in **Settings → Agents**.
3. **Enable Mac control (optional)** — Open **Settings → Permissions** (or run `open "freejump://doctor"`) and use the built-in drag-and-drop helper to grant Accessibility. See [docs/PERMISSIONS.md](docs/PERMISSIONS.md) for every permission FreeJump checks.

> **Requirements:** macOS 14.0 (Sonoma) or later on Apple Silicon (`arm64`) or Intel (`x86_64`), and at least one supported agent CLI installed locally.

## macOS Compatibility Matrix

| macOS Version | Swift / Runner | Build & Unit Tests | Live `FreeJumpFixture` & Native Features | Status |
| --- | --- | --- | --- | --- |
| **macOS 14 (Sonoma)** | `macos-14` CI runner | Minimum target (`Package.swift`) | `sh scripts/verify-local.sh` | Supported |
| **macOS 15 (Sequoia)** | `macos-15` CI runner | Supported | `sh scripts/verify-local.sh` | Supported |
| **macOS 26.5.1 (Build 25F80)** | `arm64`, Swift `6.3` | `v0.7.15`: `242/242` + `8/8` tests | Verified locally (`24/24` + `16/16` eval, signed/notarized DMGs, live launch) | Verified locally |
| **macOS 27.2 (Build 26B123)** | `arm64`, Swift `6.4.2` | Local `verify-local.sh` + `FreeJumpEval` | Verified locally (AX, SCK, OCR, Safari MCP, Voice, notarised launch) | Verified locally |

## Supported Agent CLIs

| Agent | CLI | MCP Mac Control | Default Auth |
| --- | --- | :---: | --- |
| **Fast GUI (Direct)** | Built-in (`ScreenCaptureKit` + SSE) | Yes (native) | Auto-discovers existing CLI/env API config |
| **Claude Code** | `claude` (`>= 2.0.0`) | Yes (pre-warmed) | Existing CLI login/config (lean fast flags) |
| **Codex** | `codex` (`>= 0.100.0`) | Yes | Existing CLI login/config (`low` reasoning effort) |
| **OpenCode** | `opencode` (`>= 1.0.0`) | Yes (warm `serve` + `OPENCODE_CONFIG_CONTENT`) | Existing CLI login/config |
| **Pi** | `pi` (`>= 0.1.0`) | No *(disabled in UI)* | Existing CLI login/config |
| **Gemini CLI** | `gemini` (`>= 0.1.0`) | No *(plan/auto_edit modes)* | Existing CLI login/config |

> `FreeJumpCore` also retains optional HTTPS/loopback router profile support (with macOS Keychain storage under `io.github.niko0xdev.freejump.router`) for headless integrations and automated tests.

### External MCP window tasks

In an opt-in External MCP session, first call `list_scoped_windows` and choose a window. Call `start_window_task` with its `window_ref` and a `prompt`. Poll `window_task_status` with the returned `task_id`, or pass the same ID to `cancel_window_task`. These tasks use the configured Fast GUI provider and default to reading the chosen window through Accessibility. Set `mode` to `ask` to request scoped Accessibility presses or value changes. Each write needs native approval, and Read-only and Dry-run disable this mode. Results are held only in memory and the endpoint accepts one task at a time.

## Architecture at a Glance

```mermaid
flowchart LR
    UI["Floating Pill / Chat Window<br/>(SwiftUI + AppKit)"] --> Coord["TurnCoordinator<br/>(generation fencing)"]
    Coord --> Adapters["Agent Adapters<br/>(Fast GUI · Claude · Codex · OpenCode · Gemini · Pi)"]
    Adapters --> CLI["Local Agent CLIs<br/>(owned POSIX process group)"]
    CLI <-->|stdio JSON-RPC| MCP["FreeJumpMCP<br/>(no AX permission)"]
    MCP <-->|"0600 Unix socket<br/>random session token"| Exec["VerifiedActionExecutor<br/>+ ApprovalGate"]
    Exec --> Scope["WindowScopeManager<br/>(opaque refs + blocklist)"]
    Scope --> AX["macOS Accessibility"]
```

Read the full breakdown in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Safety & Privacy

- **Zero telemetry, no built-in cloud**: Only the prompt you submit, workspace files your agent reads, and (when scoped) bounded non-secure AX snapshots go to your configured CLI/provider.
- **In-memory transcripts, local guarded memory**: Chat transcripts live in memory only and clear on **New chat** or quit. Short reusable UI tips, safe shortcuts, and user-stated facts live in `~/Library/Application Support/FreeJump/memory.sqlite` (`0600`, unencrypted at rest beyond FileVault) and can be inspected, disabled, exported, or erased in **Settings › Memory**. See [docs/MEMORY.md](docs/MEMORY.md).
- **No blind retries**: Mutating calls (`focus_window`, `press`, `set_value`) verify via AX read-back and honestly report `verified`, `refused`, or `uncertain`.
- **Hard Stop**: Clicking **Stop** (or pressing `Esc`) kills the agent's entire POSIX process group (`SIGTERM` → `SIGKILL`), invalidates pending approvals, and closes the MCP bridge.
- **Strict input validation**: JSON Schemas live in [`contracts/`](contracts/); bidi overrides and control characters are rejected before approval cards render.

See [SECURITY.md](SECURITY.md) and [docs/PERMISSIONS.md](docs/PERMISSIONS.md) for full details.

## Build, Test, and Release from Source

Bundling the app requires Cargo and the Rust target for each requested Mac architecture. The bundle script downloads the pinned TinyASR models and checks their SHA-256 hashes.

```sh
# Build all targets (FreeJump, FreeJumpMCP, FreeJumpFixture, FreeJumpEval)
swift build

# Full local verification (build, tests, eval, bundle, codesign)
sh scripts/verify-local.sh

# Run the full test suite and baseline eval directly
swift test
swift run FreeJumpEval --json docs/eval/baseline-v0.7.15.json --markdown docs/eval/baseline-v0.7.15.md

# Run optional local loopback compatibility probes
python3 Tests/Fixtures/claude_loopback_probe.py
python3 Tests/Fixtures/codex_loopback_probe.py
python3 Tests/Fixtures/opencode_loopback_probe.py

# Build a local FreeJump.app bundle (uses Developer ID if 'auto' finds one, else ad-hoc)
mkdir -p dist
sh scripts/bundle.sh dist
open dist/FreeJump.app

# Build, Developer ID-sign, Apple-notarize, staple, and checksum release DMGs
FREEJUMP_ARCH=arm64 FREEJUMP_NOTARY_PROFILE=freejump-notary sh scripts/release-dmg.sh dist
FREEJUMP_ARCH=x86_64 FREEJUMP_NOTARY_PROFILE=freejump-notary sh scripts/release-dmg.sh dist
# (Also supports FREEJUMP_ARCH=universal; pass --allow-adhoc for local preview DMGs.)
```

### Localisation

FreeJump supports **English (`en`)** and **Vietnamese (`vi`)** via `Sources/FreeJumpApp/Resources/Localizable.xcstrings` (including runtime catalog fallback for CLI-built `.app` bundles since `v0.7.13`):

```sh
open -a dist/FreeJump.app --args -AppleLanguages "(en)"
open -a dist/FreeJump.app --args -AppleLanguages "(vi)"
```

## Documentation & Community

- [CHANGELOG.md](CHANGELOG.md) — Release history
- [docs/SKILLS.md](docs/SKILLS.md) – Extensible JSON skill packs and contribution guide
- [docs/PARALLEL_AGENTS.md](docs/PARALLEL_AGENTS.md) – Parallel orchestration, threat model, benchmark, and virtual-display research
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Modules, turn lifecycle, MCP bridge, and cancellation
- [docs/MEMORY.md](docs/MEMORY.md) — Shared SQLite memory, write guard, discovery hook, and privacy
- [docs/VOICE.md](docs/VOICE.md) — On-device voice input, push-to-talk, wake phrase, and spoken summaries
- [Visual latency benchmark](docs/eval/visual-latency.md) — Native fixture timings for one-shot versus streamed screen capture
- [docs/eval/baseline-v0.7.15.md](docs/eval/baseline-v0.7.15.md) — `FreeJumpEval` benchmark & safety baseline (`24/24` tasks, `16/16` safety)
- [docs/PERMISSIONS.md](docs/PERMISSIONS.md) — macOS permissions & drag-and-drop setup helper
- [docs/acceptance.md](docs/acceptance.md) — v0.4 acceptance record
- [docs/UPSTREAM.md](docs/UPSTREAM.md) — Attribution for [Freefall](https://github.com/walidboulanouar/freefall) (MIT)
- [CONTRIBUTING.md](CONTRIBUTING.md) · [SECURITY.md](SECURITY.md) · [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- [docs/LAUNCH_KIT.md](docs/LAUNCH_KIT.md) — Ready-to-share public launch copy & checklist

## Sponsor

If FreeJump helps you, you can support its development with a crypto donation (ETH, BTC, SOL, BNB).

[![Buy me a coffee – sponsor FreeJump](docs/donations/sponsor.png)](SPONSOR.md)

## Licence

FreeJump is licensed under the [Apache License 2.0](LICENSE). Upstream Freefall-derived fixture patterns remain under the MIT License in [ThirdParty/Freefall-MIT.txt](ThirdParty/Freefall-MIT.txt).
