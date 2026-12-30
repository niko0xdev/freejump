# Changelog

All notable changes to **FreeJump** are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.7.30] - 2026-12-31

### Changed
- Fast GUI can wait for exact Accessibility text to appear or disappear in the selected window. AX notifications trigger fresh reads with a bounded polling fallback. [FreeFall-inspired benchmark](docs/eval/freefall-v060-autoresearch.md)
- TinyASR continues to recognize English and Vietnamese offline using the models bundled in the app. The desktop stream stays at **4 FPS**.

### Fixed
- A failed window check blocks successful completion. Background app and URL actions restore focus only when their target still owns the foreground. [PR #116](https://github.com/niko0xdev/freejump/pull/116)

## [0.7.29] - 2026-12-31

### Changed
- **TinyASR replaces the local Whisper option** for English and Vietnamese dictation. Existing local Whisper preferences migrate to TinyASR. Both models ship in the DMG. [Voice setup](docs/VOICE.md)

## [0.7.28] - 2026-12-30

### Added
- **TinyASR for English and Vietnamese speech to text**. Select TinyASR in Voice settings to run the bundled models and optional language detection on the Mac. [Voice setup](docs/VOICE.md)

## [0.7.27] - 2026-12-29

### Added
- **Local English and Vietnamese voice**. Hear replies through the matching macOS voice and preview both languages in Settings. Speech recognition runs on-device with Apple's installed Dictation model or a loopback Whisper server. Settings shows when Apple Dictation needs a language download. [Voice setup](docs/VOICE.md)

### Changed
- The desktop stream stays at **4 FPS** for UI-change tracking. Fast GUI captures individual images for the model. [Visual latency](docs/eval/visual-latency.md)

### Fixed
- Revalidate stale click targets and verify UI changes within the acted-on window. [Interaction latency](docs/eval/interaction-latency.md)
- Cancel interrupted recognition and prevent stale results from reaching the composer. Loopback Whisper accepts the native `/inference` endpoint and refuses HTTP redirects.

## [0.7.26] - 2026-12-28

### Fixed
- **Round 3 FreeFall PR/Issue Audit Hardening**:
  - **Non-ASCII URL Support (`MacToolContract`)**: Percent-encodes UTF-8 non-ASCII bytes in `http`/`https` URLs (e.g. Vietnamese Wikipedia/search links) while preserving strict scheme, userinfo, port, and control-char validation (FreeFall PR `#3364`).
  - **Loopback Proxy Bypass (`SpeechToText`, `FastGUIBackend`)**: Bypasses environment proxies for loopback Whisper/STT servers and one-shot `freshConnection` SSE retries (FreeFall PR `#79`).
  - **Unknown `Authorization` Scheme Redaction (`RouterProfile`)**: Redacts `Authorization: <Scheme> <Token>` headers regardless of scheme name without over-redacting prose (FreeFall PR `#93`).
  - **Credential Name Floor (`MemoryWriteGuard`, `ProceduralSkillStore`)**: Blocks `passphrase`, `passcode`, `pass_word`, `pass-word`, `pass_phrase`, `pass-phrase`, `pass_code`, and `pass-code` (FreeFall Issue `#3254`).
  - **Localized Address Bar Return (`IrreversibleActionClassifier`)**: Recognizes Vietnamese and multilingual browser address bar labels (`địa chỉ`, `thanh địa chỉ`, `nhập địa chỉ`, `tìm kiếm`, `adresse`, `adressleiste`, `dirección`, `アドレス`, `地址`) so Return never falsely prompts for Send confirmation (FreeFall Issues `#2684`, `#2048`).
  - **Safe `readiness.json` Reader & MCP Stale-Click Check (`ReadinessStatus`, `MacToolContract`, `VerifiedActionExecutor`)**: Adds `lstat`-guarded `ReadinessStatusWriter.readSafe` rejecting FIFOs/non-regular/oversized files (FreeFall Issue `#3453`), returns `frame_seq` on `capture_screen`, and accepts optional `expected_frame_seq` on MCP `click` to refuse stale clicks via `FrameRing.isPointStale` (FreeFall Issue `#3494`).
  - **Invalid PID Guard (`WindowScope`, `MacGUIExecutor`)**: Rejects `pid <= 0` window rows (e.g. Device Hub `pid=-1`, FreeFall Issue `#2704`).

## [0.7.25] - 2026-12-28

### Added
- **FreeFall Parity & Hardening — Real-Time Screen Stream, Takeover Safety, Mid-Loop Decider & Partial Voice**:
  - **Native `ScreenStreamEngine` (`SCStream` 4 FPS) + `FrameGate` + `FrameRing`**: Continuous background screen stream on a dedicated serial queue (zero `@MainActor` blocking, idle auto-stop after 10s per PR `#1698`, bounded auto-restart per PR `#1847`), luma-grid change gate with blinking-caret suppression, inclusive small-crop `changedRect` (PR `#3388`), spinner detection, and cell-level `isPointStale` checks (PR `#2218` / Issues `#3212`, `#3496`).
  - **`SmartSettleEvaluator`**: Combines `FrameRing` pixel changes with Accessibility table changes for Background mode (PR `#3409`), captures post-confirmation baseline (PR `#3490`), waits on spinners / `AXBusyIndicator`, enforces hard bounds, and triggers fresh-frame refresh on timeout.
  - **`UserInputTakeoverMonitor` & `UserInputArbiter`**: Listen-only `CGEvent` tap ignoring `FreeJumpEventTag.userData` — **Esc × 2** within 0.65s triggers immediate emergency stop, while touching the mouse/keyboard on the active display pauses cleanly (and keeps main-display work uninterrupted when isolated on the virtual Agent Desktop).
  - **FreeFall PR Hardening**: Fresh ephemeral `URLSession` on retries after sleep/network drop (PR `#3501`), multi-line `SSEEventAccumulator` JSON reassembly (PR `#3462`), auto-promotion of bare `type`/`paste` to `type #N`/`paste #N` after focusing a listed field (PR `#3477`), friendly `#N` highlighting in Guide mode instead of hard refusals (PR `#3506`), stale-click frontmost-app recovery (PR `#3427`), and expanded `SecretRedactor` credential names (`passwd`, `passphrase`, `passcode`, `pwd` per Issue `#3254`) without over-redacting normal `@` links (PR `#3484`).
  - **Mid-Loop `OnDeviceFastDecider.evaluateMidLoop` & `VoiceEarlyClassifier`**: Fast `<1ms` mid-loop `pageLoading`/`sheetOpening`/`stepDone`/`riskScore` evaluation (optional macOS 26+ on-device refinement) plus live `partialTranscriptPreview` with early EN/VI stop-word detection and file/site imperative recognition (PR `#3487` / Issue `#3486`).

## [0.7.24] - 2026-12-28

### Added
- **Full Parallel Multi-Agent Control (`ParallelWorkerRunner`, `FastGUIBackend`, `VerifiedActionExecutor`, `Orchestrator`, `FreeJumpApp`)**:
  - **Enabled by Default**: `ParallelConfig.default`, `ParallelPreferences`, and Settings default to `isParallelEnabled = true`, `autoRunReadOnlyPlans = true`, and `maxWorkers = 3` (persisting explicit opt-outs safely).
  - **Autonomous `delegate` Prompting & Non-Blocking Handoff**: `FastGUIBackend` injects parallel delegation instructions when parallel mode is enabled (for non-guide, non-worker sessions), defers `spawn_subtask` execution until the SSE stream ends cleanly (zero blocking), refuses recursive worker delegation, and preserves synthesized results in the single continuous session history for follow-up turns.
  - **Full Worker Coverage**: `ParallelWorkerRunner` supports `.compute` workers (e.g. `web_search`, memory recall) alongside app-scoped `.backgroundRead`, `.backgroundWrite`, and `.foreground` workers, adds serialized auto-launch for missing apps (`ParallelAppLaunchSerializer`) without violating `ResourceBroker` foreground-before-window lock ordering, selects best-matching windows in multi-window apps, streams live tool calls & summaries into `Orchestrator`, and runs LLM-powered synthesis (12s timeout with deterministic fallback).
  - **Mode-Aware Approval & Pill UX**: `SubtaskPlan.requiresUserApproval(autoRunReadOnlyEnabled:parentPermissionMode:)` auto-runs write/foreground plans when the parent session is in `.auto` mode while preserving approval cards in `.ask` mode; the floating pill tracks `activeWorkerCount` / `runningPlanCount`, displays live multi-agent progress, and renders `SubtaskPlanCard` in compact mode.

## [0.7.23] - 2026-12-28

### Changed
- **Single Continuous Personal-Bot Session & Follow-Up Continuity (`FastGUIBackend`, `AgentTurnMemoryCompactor`, `ChatSessionStore`, `TurnCoordinator`, `FreeJumpApp`)**:
  - Persists one primary personal session (`ChatSessionStore.primaryPersonalSessionID`) with automatic restoration on app relaunch and seamless fallback migration from the most recent legacy chat.
  - Preserves restored/prior conversation history across `FastGUIBackend.start(session:)` (fixing the wipe on mode switch / relaunch / workspace change), retains 24 alternating messages (`12` turns), strips raw `<untrusted_web_result>` noise from compacted history, raises outcome retention to `1400` chars, and enforces strict `user → assistant` alternation.
  - Keeps 0ms instant commands and explicit memory commands inside the live session transcript and follow-up history (`TurnCoordinator.appendSyntheticTurn`, `FastGUIBackend.appendExternalTurn`).
  - Keeps the previous reply card (`CompletedWhisperCard`) visible while typing a follow-up in the floating pill, adds a turn counter badge (`Follow-up · N lượt`), and exposes a 1-click Reset Context button (`/clear`).

## [0.7.22] - 2026-12-28

### Added
- **Hermes-style Closed Learning Loop (`SelfLearningEngine`, `ProceduralSkillStore`, `SharedMemoryStore` schema v2)**:
  - **Episodic Session Memory (`session_episode` + `session_episode_fts`)**: Redacts secrets/PII, indexes completed sessions with FTS5 BM25 (plus LIKE fallback), retains the latest 500 episodes, and supports automatic recall (`recall_history`) when the user references earlier sessions.
  - **User Behavioral Modeling (`app_routine_bucket` + `app_transition`)**: Passively tracks time-of-day app routines (Morning / Afternoon / Evening / Night) and common app transition flows (`A → B`), synthesized into `[global/user_profile]` within the memory byte budget.
  - **Self-Distilling Markdown Procedural Skills (`SKILL.md`-style)**: Stores validated, human-readable YAML-frontmatter Markdown skills under `~/Library/Application Support/FreeJump/procedural-skills/` (`0600`) with executable/injection/secret blocking, progressive disclosure (`[skills/index]` + matched `[skill/procedure:<id>]`), `skill_load` / `skill_save`, optional approval staging (`pending/`), and outcome refinement (`## Learned Notes`).
  - **Automatic Correction Learning (`CorrectionDetector`)**: Detects explicit VI/EN preference and correction cues in prompts and mid-turn steering messages while strictly rejecting prompt-injection wrappers and secrets.
  - **Transparent Memory UI (`MemorySettingsPane`)**: Adds toggles for auto-learning and skill approval, Learned Routine Profile chips & flows, Learned Procedural Skills cards (Approve / Reject / Pause / Edit `.md` / Open Folder / Delete), and Recent Episodic Memory list.

## [0.7.21] - 2026-12-28

### Added
- **Learned Workspace Apps in Memory (`SharedMemoryStore`, `MemoryContextBuilder`, `MemorySettingsPane`, `FreeJumpApp`)**: Ranks non-blocked, non-internal frequent apps from `app_seen` (`topFrequentApps`), injects `[global/workspace_apps]` automatically into Step 1 memory context, displays learned workspace app chips in Settings → Memory, and passively records app activations (throttled 30s per app, gated on memory toggle & privacy filters).
- **Side-by-side Agent Desktop Tiling (`AgentScreenManager`)**: New `workspaceTileFrame(slotIndex:bounds:)` tiles slots 0 and 1 side-by-side on the virtual Agent Display and cascades subsequent windows cleanly inside bounds; `open_app` uses adaptive cold-launch polling (`5s` for cold launches, `600ms` fast check when already open on main display).
- **Zero-Key Google News RSS Fetching (`WebSearchTool`)**: News/reading queries (`tin tức`, `đọc báo`, `headlines`, `news`) fetch fresh Google News RSS headlines (Vietnamese/English locale-aware) via pure-Swift `XMLParser` before falling back to DuckDuckGo Lite or Wikipedia.

### Fixed
- **Broken `mail_recent_messages` AppleScript (`APITierExecutor`)**: Replaced invalid `min of {10, ...}` syntax with proper empty-inbox handling and `[UNREAD]` marking.
- **Background Electron/Web AX reading (`WindowScope`)**: Enabled `AXEnhancedUserInterface` and `AXManualAccessibility` (30s TTL cache) in `LiveAXWindowDriver.snapshotWindow` so background `read_window` reads Slack channels and browser content cleanly.
- **Multi-app workspace batch abort (`FastGUIBackend`)**: Keep executing remaining batch commands when one `open` reports `"already open on your main display"`, filter structural noise nodes in `read_window` output (cap raised to 65 lines), add `list_windows`/`read_window`/`verify_state` to `isNonVisualDigestOnly`, and guard `skipScan` for assigned/scoped views.
- **Internal app pollution (`AppDiscoveryHook`)**: Exclude `"Agent Desktop"`, `"fixture"`, and system/internal names from `app_seen`.
- **Smoother Live Preview (`AgentDesktopPreviewController`)**: Adaptive `220ms` refresh while busy (`850ms` idle) with live agent task status label in the preview footer.

## [0.7.20] - 2026-12-27

### Changed
- **Default Action Speed = `Fast` (`ActionSpeed`, `RouterSettings`)**: Unset installs now default to `.fast` (`0.55×` settle delays, `0.095 s` cursor glide). `ActionSpeed.balanced` keeps its exact `1.0×` / `0.18 s` multipliers unchanged.
- **Multi-action turn batching (`FastGUIBackend`)**: Expanded `systemPrompt` and `axOnlySystemPrompt` batching from `6` to up to `12` confident commands per turn on stable screens (e.g., Calculator key sequences, multi-field forms, parallel window reads) to cut multi-step LLM round-trips.

## [0.7.19] - 2026-12-27

Bug fixes uncovered by the 100-case non-intrusive full E2E test suite.

### Fixed
- **Multi-process `CGVirtualDisplay` collision (`AgentScreenManager`)**: Replaced hardcoded `serialNum = 0x0001` with PID-derived `serialNum` + 8-attempt retry so a second FreeJump instance or E2E harness can create its own isolated virtual display cleanly.
- **Zero-LLM `WebIntentPreFetcher` payload key (`FastGUIBackend`)**: Read `fetched.payload["output"]` (matching `VerifiedActionExecutor`'s `web_search` response contract) so live price/weather/news pre-fetch results actually inject into Step 1 for 1-turn answers.
- **False-positive approval on `"Format"` menu bar category (`VerifiedActionExecutor`)**: Pass leaf item `menuPath.last` as `elementLabel` for `invoke_menu` so benign actions like `Format → Make Plain Text` don't trigger disk-format confirmation while destructive leaf items (`Delete...`, `Format Disk`, `Quit`) remain strictly gated.
- **Unchanged `read_window(changes_only: true)` invalidated live `element_ref` handles (`WindowScope`)**: Re-key the fresh snapshot's live driver handles under the prior snapshot's `element_ref` strings when a diff check reports `unchanged`, so callers can act directly on existing refs without re-reading.
- **Finder desktop canvas raised on Agent Desktop (`AgentScreenManager`)**: Ignore non-standard/full-display Finder desktop windows in `raiseExistingWindowOnAgentScreen(pid:)` so `open_app("Finder")` never steals focus from the user's main display.

## [0.7.18] - 2026-12-27

Everyday-work latency optimization release focused on faster web lookups, Slack/Mail/Notes checks, and Isolated Agent Desktop responsiveness — zero safety or approval compromises.

### Added
- **`ProviderCapabilityCache` (`FastGUIBackend`)**: 24-hour `UserDefaults`-backed cache per `(baseURL, model)` remembering rejected `thinking.type=disabled`, Anthropic fast options, and `fastTextModel` flags so relaunched sessions never waste a 1.5–3s HTTP 400/404 probe round-trip.
- **`WebIntentPreFetcher` (`WebSearchTool`, `FastGUIBackend`)**: Zero-LLM pre-fetch for unambiguous VI/EN live price, weather, and web-search prompts (3s timeout guard, suppresses Step 1 screenshot so answers finish in 1 LLM call). Rejects compound, URL, and desktop-app prompts cleanly.

### Changed
- **Agent Desktop-aware settle & faster polling (`FastGUIBackend`, `MacGUIExecutor`)**: `uiStateSnapshot()` reads `topmostWindowOnAgentScreen()` when Agent Desktop is active; tightened `smartSettleAfterActions` (`75–420 ms` normal, `140–650 ms` `openApp`, `400–1600 ms` `openURL`); skipped `detectBlockingConsentDialog()` when no Agent Desktop apps are tracked; doubled `openApp` placement polling cadence (`50 ms`).
- **Low-latency input & rendering (`MacGUIExecutor`, `WindowOcclusionFilter`, `FreeJumpApp`)**: Trimmed synthetic click/type/paste micro-sleeps, pre-filtered `WindowOcclusionFilter` occluders against `owningWindowFrame` for an O(1) unoccluded fast-path, skipped `180 ms` cursor-glide lead delay on the invisible virtual display, tuned `remoteSession` (`httpMaximumConnectionsPerHost = 6`, `.reloadIgnoringLocalCacheData`), and capped normal Fast-mode `maxTokens` to `2048`.

## [0.7.17] - 2026-12-27

End-to-end **Isolated Agent Desktop Mode** powered by macOS `CGVirtualDisplay` (`AgentScreenManager`), keeping FreeJump's apps, clicks, typing, and screenshots strictly off the user's main working display.

### Added
- **Full virtual display isolation (`AgentScreenManager`, `MacGUIExecutor`, `FastGUIBackend`)**: Thread-safe `AgentScreenSnapshot` + `topmostWindowOnAgentScreen()` lookup, strict virtual-display screenshot capture (never falls back to the main screen), non-focus-stealing `open_app`/`open_url` with `createsNewApplicationInstance` and automatic user focus restoration, hard coordinate guards on `click`/`scroll`/`drag`/`moveMouse` with cursor save/restore, and keyboard focus guards (including per-character re-checks during `typeText`) that refuse to touch windows on the main display.
- **Live pointer fence event tap (`AgentScreenPointerFenceTap`)**: Dedicated-thread `CGEventTap` keeping the user's real cursor off the virtual Agent Display while allowing FreeJump's tagged injected events through; degrades gracefully if event tap creation is unavailable.
- **Isolated context & automatic handoff exchange (`FastGUIBackend`)**: Reads topmost Agent Desktop window (or empty-desktop status) without reading the user's frontmost window, checks `topmostWindowOnAgentScreen()` in the zero-LLM app pre-router, scopes consent dialog detection to tracked Agent Desktop PIDs, and moves Agent Desktop windows to the user's main screen (Quartz top-left coordinates) during `handoff` before returning them afterward.
- **1-click Agent Desktop toggle & live mini-preview panel (`AgentDesktopPreviewController`, `FreeJumpApp`, `AutoCuaParitySettingsSection`)**: **On by default** (falls back safely if `CGVirtualDisplay` is unavailable), with a composer toggle chip + eye icon, auto-resume on launch, synced Settings controls, and a non-activating floating preview panel (`sharingType = .none`) with **Bring Here**, **Return**, and **Stop Desktop** controls.

### Fixed
- Cleared the deprecated `NSWorkspace.fullPath(forApplication:)` warning in `AgentScreenManager` and the remaining Swift 6 `SendableClosureCaptures` warning on the Telegram `isBusy` handler in `FreeJumpApp`.

## [0.7.16] - 2026-12-27

Major AutoCua-parity feature release implemented natively in pure Swift (zero Python/Rust/Electron dependencies, keeping FreeJump's lightweight footprint and strict approval/Keychain/privacy invariants). Expands FreeJump to `33` validated MCP tools.

### Added
- **20×20 window occlusion filtering, Apple Vision OCR fusion & Set-of-Mark annotation (`WindowOcclusionFilter`, `VisionElementFusion`, `SetOfMarkAnnotator`)**: Filters hidden Accessibility elements via a 400-point z-order grid, fuses on-device OCR labels (`AXOCRText`) for canvas/Electron apps with secret redaction, renders crisp `#N` magenta-with-black-rim labels AFTER 1080p downscale, and encodes high-clarity JPEG (`0.85`).
- **Clipboard concealment & skip-scan optimization (`MacGUIExecutor`, `FastGUIBackend`)**: Tags pasted items with `org.nspasteboard.TransientType` + `org.nspasteboard.ConcealedType` so clipboard managers skip agent pastes/vault fills; skips redundant desktop scans immediately after non-visual digest steps (`web_search`, `recall`, `safari_read`, `browser_read`, `browser_scrape`, `index_read`).
- **Zero-exposure Keychain Credential Vault (`CredentialVault`, `vault_fill`)**: Stores metadata only in `vault-index.json` (`0600`) and secrets strictly in macOS Keychain (`io.github.niko0xdev.freejump.vault`). Supports password/field fill and PIN keypad digit matching; ALWAYS requires explicit approval even in Auto mode; redacts filled values via `VaultValueRedactor`.
- **Upgraded raw CDP browser engine & guardrailed scraper (`BrowserScriptGuardrails`, `ChromiumTierDriver`, `chromium_tabs`, `chromium_act`, `chromium_scrape`)**: Blocks Chrome Web Store and `chrome://`, enforces script exfiltration guardrails, adds tab management (`list`/`new`/`switch`/`close`), raw CDP `Accessibility.getFullAXTree` reads (zero `Runtime.enable`), trusted input/dialog actions, and persistent chunked scraping (`ScrapeIndexStore`, `0600`).
- **Universal HTTPS Web Search (`WebSearchTool`, `web_search`)**: Supports Brave, Tavily, and Serper via Keychain API keys plus zero-key DuckDuckGo Lite + Wikipedia summary fallback with `<untrusted_web_result>` framing.
- **Mid-run context compression, Fast/Quality mode, Human Handoff Bar & Consent Detection (`MidRunContextCompressor`, `HumanHandoffBar`)**: Generation-fenced in-place compaction with live token ring UI, `AgentQualityMode` (`.fast`/`.quality`), structural macOS TCC dialog detection that pauses safely via a non-activating floating **"Click when done"** bar (never auto-clicks Allow).
- **Opt-in Agent Virtual Display (Beta) (`AgentScreenManager`)**: Runtime `NSClassFromString("CGVirtualDisplay")` lookup (zero private framework links) with `AgentScreenPointerFence` clamping math; gracefully falls back if unavailable.
- **Mobile device control (`MobileDeviceDriver`, `mobile_control`)**: Argument-array-only `xcrun simctl` (+ optional WDA loopback) and `adb` control with XML UI tree parsing and strict validation (zero `/bin/sh -c`, zero auto-downloads).
- **Resumable Saved Chats & redacted audit export (`ChatSessionStore`)**: `0600` redacted local session storage with Resume and versioned JSON export.
- **Opt-in Telegram Remote Control (`TelegramRemoteBridge`)**: Keychain-only bot token, cryptographic 6-digit one-time pairing, fail-closed owner-only authorization, busy rejection, `/status`/`/stop`/`/unpair`, 2s throttled redacted replies, and visible `"Sent via: Telegram"` pill badge.
- **Domain-matched app skills & new slash commands (`AppSkills`, `AppSkillPacks`, `SlashCommands`)**: Added longest-suffix `matchDomain(hostOrURL:)` with built-in `google_sheets`, `github`, `gmail_web`, and `notion_web` skills, plus `/fast`, `/quality`, `/export`, `/chats`, `/vault`.
- **Cua-driver parity background tools (`WindowScope`, `MacGUIExecutor`, `VerifiedActionExecutor`)**: Extended `read_window` with `query` filtering and `changes_only` incremental diffs, added `invoke_menu` (`background_write`, destructive paths gated by `IrreversibleActionClassifier`), and added `verify_state` (`background_read` postcondition verification). Fixed `ApprovalTests` CI timeout flake and made `VerifiedActionPresenceTests` hermetic.

## [0.7.15] - 2026-12-22

Performance and responsiveness release eliminating 1–2 extra LLM turns on running desktop apps (including `Gemini.app`), disabling extended thinking on normal low-effort Fast GUI steps, and fixing a 40–51% Main-Thread CPU spin while running or after opening Doctor.

### Added
- **Built-in `Gemini` app skill & dynamic running-app pre-router (`AppSkills`)**: Added built-in skill for `Gemini` (`com.google.GeminiMacOS`, skipping `"gemini cli"`), and enhanced `AppIntentPreRouter.detectSingleTargetApp` to dynamically match any single non-blocked `.regular` running macOS app when an explicit action/check verb is used — saving 1–2 LLM round-trips before touching the target app.

### Changed
- **Disable extended thinking on normal low-effort Fast GUI steps (`FastGUIBackend`)**: Added `disableThinking` to `FastGUIModelRequest` and sent `"thinking": ["type": "disabled"]` on normal `"low"`-effort Anthropic requests (re-enabling thinking and `"medium"` effort on recovery). Added a layered HTTP 400 fallback that disables only `thinking.type=disabled` while keeping `effort` and `cache_control` enabled.
- **Avoid redundant `readiness.json` writes (`FreeJumpApp`)**: `refreshPermissions(forceWrite:)` now updates `permissionStatuses` and writes `readiness.json` only when permission statuses actually change (or when `forceWrite: true`).

### Fixed
- **Main-Thread 40–51% CPU spin during running pill & closed Doctor window (`Theme`, `AppSurfaces`)**: Replaced `FJRunningBorderOverlay`'s 30 fps `TimelineView` + dynamic `NSColor` gradient with a GPU-composited static sRGB `LinearGradient` opacity pulse, and cleared `DoctorWindowController`'s `contentViewController` on close (`willCloseNotification` and `close()`) so `DoctorView`'s 1-second polling `.task` cancels immediately.

## [0.7.14] - 2026-12-21

Performance release restoring Fast GUI responsiveness across the autonomous agent loop without sacrificing recovery or safety guarantees.

### Changed
- **Default `"low"` reasoning effort with recovery escalation (`FastGUIBackend`)**: Added `reasoningEffort` to `FastGUIModelRequest` (default `"low"` instead of forcing `"medium"` whenever `modelOverride == nil`), escalating to `"medium"` only on recovery steps (`previousStepHadError`, `repeatNoOpStreak >= 2`, or `consecutiveAllRefusedSteps >= 1`). Preserved `reasoningEffort` across all retry paths.
- **Keep `fastTextModel` on normal multi-step plans (`FastGUIBackend`)**: Stopped escalating away from `fastTextModel` merely because a `plan` exists or `step >= 3`; escalation now triggers only when vision (`stepImage != nil`), Guide mode, or recovery is needed.
- **Restored 1-step fast-finish rules & app playbooks (`FastGUIBackend`, `AppSkills`)**: Simple 1–2 step read/summary/open tasks skip `plan` and finish in 1 step when visible text answers the request; `plan` is reserved for 3+ step or cross-app goals and emitted alongside the first concrete action on the same turn.
- **Tightened premature-done suppression (`FastGUIBackend`)**: Avoids suppressing `done "..."` and burning an extra round-trip after real actions already ran when the model simply omitted `step_done N`, while still guarding empty plans or actively tracked plans.
- **Faster AX settle polling (`FastGUIBackend`)**: Reduced `frontmostWindowText` crawl length in `uiStateSignature()` and `uiStateSnapshot()` from `2400` back to `600` characters (aligning the `windowText.prefix(600).hashValue` signature slice in `captureContextIfAvailable` while still passing full text to the model).

## [0.7.13] - 2026-12-21

Critical hotfix resolving a launch-time crash in SwiftPM-packaged `.app` bundles (`Bundle.module` lookup), adding runtime `Localizable.xcstrings` fallback resolution, and fixing `/private/tmp` DMG detach handling in `scripts/install.sh`.

### Fixed
- **Crash on launch in packaged `.app` bundles (`Localization`, `Theme`)**: Replaced SwiftPM's fatal `Bundle.module` accessor with `FreeJumpResources.bundle`, which checks `Contents/Resources/FreeJump_FreeJumpApp.bundle` first (the standard macOS `.app` layout required by strict `codesign` and notarization), then the bundle/executable root, and finally `Bundle.main` instead of trapping with `SIGTRAP`.
- **Localized strings in CLI-built `.app` bundles (`Localization`)**: Because `swift build` copies `Localizable.xcstrings` raw into the resource bundle without compiling `.lproj/Localizable.strings`, `Localizer.string(_:)` now falls back to reading `Localizable.xcstrings` directly using `Locale.preferredLanguages` and `sourceLanguage`.
- **DMG unmount cleanup on macOS (`scripts/install.sh`)**: Resolved `TMPDIR_WORK` via `pwd -P` so `MOUNT_DIR` uses the canonical `/private/tmp/...` path and `hdiutil detach` always matches `mount`.

## [0.7.12] - 2026-12-21

Open-source launch polish release: refreshed `v0.7.12` launch kit and Retina social preview banner, updated `README.md`, `SECURITY.md`, and GitHub issue/release templates, neutral Fast GUI provider placeholder, Swift 6.3 `@Sendable` warning fix in `AppleSpeechTranscriber`, autonomous FJ agent loop (`#110`), and macOS `26.5.1` (`arm64`) Developer ID + Apple notarized release verification.

### Added
- **Autonomous FJ Agent Loop (`AgentTaskState`, `FastGUIBackend`, `FastGUICommandParser`, `AppSkills`, `AutonomousAgentTests`, `#110`)**: Added structured multi-step `plan` / `step_done` / `ask` task tracking with premature-done guard, `AgentTurnMemoryCompactor` for multi-turn context compaction, Tier-1 read/browser/AppleScript/memory commands (`windows`, `focus_window`, `read_window`, `applescript`, `safari_*`, `browser_*`, `recall`), self-recovery (full AX refresh, forced screenshot, primary-model escalation, auto-focus after background read), default `maxSteps = 24`, and Smart Auto + AX/Vision defaults for new installs.

### Changed
- **Minimalist-modern UI/UX overhaul (`Sources/FreeJumpApp/`)**: New Cool-Slate + Electric Indigo/Cyan design system (`FJTheme`, `FJMotion`), hairline `0.5pt` borders, zero drop shadows, compact auto-sizing composer (floating pill `46pt` → `36pt`), flat `FJTextFieldStyle`, hover/press micro-interactions, animated running-pill border, sliding Settings tabs, and a redesigned virtual agent cursor (Bezier pointer, motion ribbon, click ripple, phase-aware collaborator pill) with corner-bracket HUD highlights.
- **Neutral Fast GUI provider placeholder (`RouterSettings`, `FastGUITests`)**: Replaced the hardcoded legacy default placeholder URL/model with neutral placeholders (`https://api.example.com/v1` / `claude-sonnet-4-5`).
- **Open-source launch kit & docs (`docs/LAUNCH_KIT.md`, `docs/assets/social-preview.png`, `README.md`, `SECURITY.md`, `.github/`)**: Refreshed the `2560×1280` social preview banner, rewrote launch copy for `v0.7.12` (covering `25` MCP tools, Chromium Tier-1/WebMCP, Gemini CLI, Homebrew Cask, `scripts/install.sh`, and `24/24` + `16/16` eval baseline), added a 30–60s demo storyboard, updated `SECURITY.md` with `v0.7.x` safeguards, updated bug report template, aligned `.github/workflows/release.yml` to version-only release titles, and recorded macOS `26.5.1` (`arm64`, Swift `6.3`) verification.

### Fixed
- **MCPBridgeServer FD double-close (`MCPBridge`)**: `stop()` now only calls `shutdown(cfd, SHUT_RDWR)` to wake blocked handlers while `handleClient` exclusively owns calling `close(fd)`, preventing fatal `EXC_GUARD` (`GUARD_TYPE_FD` `CLOSE`) crashes when file descriptor numbers are reused concurrently.
- **OnDeviceFastDecider verdict parsing (`FastDecisionRouter`, `RoadmapV0710Tests`)**: Parsed the leading alphabetic word (`VISION` / `TEXT`) instead of substring `.contains("VISION")` so `FoundationModels` replies like `"TEXT — no vision needed"` are classified accurately, and added `allowFoundationModels` for deterministic unit tests.
- **Swift 6.3 `Sendable` warnings (`AppleSpeechTranscriber`)**: Switched to `@preconcurrency import Speech` and moved `SFSpeechRecognitionTask?` inside the locked `Once` helper so timeout and cancellation paths are concurrency-safe with zero warnings.

## [0.7.11] - 2026-12-21

Multi-app Accessibility speedups, zero-focus-steal background fast-read, crash fix, and expanded built-in macOS app skills.

### Fixed
- **Off-MainActor Permission Crash (`FreeJumpApp`)**: Replaced `MainActor.assumeIsolated` in `permissionModeProvider` with lock-protected `ActivePermissionModeBox` to prevent `SIGTRAP` crashes during background tool execution.
- **Background Fast-Read & Pre-Router Collision (`AppSkills`, `FastGUIBackend`)**: Fixed `"xem tin nhắn slack"` / `"check tin nhắn telegram"` matching Apple `Messages`, added unaccented `"tin nhan"` and messaging-app mutating verbs, eliminated duplicate `windowText` AX reads in background fast-path, and fixed `"Target window:"` header prefix.
- **Empty `AXWebArea` Fallback (`MacGUIExecutor`)**: When an Electron/Chromium `AXWebArea` returns `< 40` characters (e.g., `Antigravity`), `extractWindowText` falls back to walking the window directly so text is extracted reliably.
- **Multi-PID & Windowless App Handling (`MacGUIExecutor`)**: `runningAppPID` and `openApp` now prefer `.regular` processes with an open primary AX window, preventing empty helper selection and forcing macOS reopen for running apps with no open windows (`Safari`, `TextEdit`, `Xcode`).
- **Policy Blocklist Consistency (`MacGUIExecutor`)**: Switched all `LiveMacGUIDriver` checks to `WindowScopeManager.isBlockedByPolicyOrDefault` so Custom Blocklist and Single-App Lock apply uniformly across Fast GUI.
- **Transient `fastTextModel` Resilience (`FastGUIBackend`, `VerifiedActionExecutor`)**: Prevented permanently disabling `fastTextModel` on transient HTTP 400 errors and preserved `modelOverride` during empty-response retries.

### Changed
- **Native-App AX Optimizations (`MacGUIExecutor`)**: Added `shouldSearchForWebArea(bundleIdentifier:)` to skip `enableWebAccessibility` (now cached 30s per PID) and `AXWebArea` BFS on 25 native AppKit/SwiftUI apps; batched BFS attribute reads (`150` nodes / `60 ms`); and added adaptive wall-clock deadlines (including an empty-tree allowance for `System Settings`).
- **Expanded Built-In App Skills & Aliases (`AppSkills`, `MacGUIExecutor`)**: Added 12 built-in app skills (`Telegram`, `Discord`, `WhatsApp`, `Zalo`, `Notion`, `Reminders`, `System Settings`, `Cursor`, `Xcode`, `Zed`, `Activity Monitor`, `Spotify`) plus Vietnamese aliases (`cài đặt`, `lịch`, `ghi chú`, `nhắc nhở`, `tele`).

## [0.7.10] - 2026-12-21

Major desktop companion feature suite (`#95`–`#108` / `[FJ-93]`–`[FJ-106]`): customizable summon hotkey, slash commands & saved snippets, user app blocklist & single-app lock, context-aware pill attachments, standalone External MCP Server mode, Tier-1 Chromium CDP/WebMCP bridge (`25` MCP tools), Gemini CLI adapter, Ollama/LM Studio local auto-discovery, on-device `FoundationModels` fast decider, 12 vetted AppleScript templates, `freejump://` URL scheme & macOS App Intents, across-Spaces parallel window discovery fix, system interruption detector, offline zero-key Demo Mode, `readiness.json`, macOS 27.3+ TCC copy, Show Me Once workflow recorder, Dry-Run preview mode, opt-in sanitized Action Audit Log, full-duplex voice barge-in, linked Action/Reference displays, pure-Swift SHA-256 verified update checker, Homebrew Cask, `scripts/install.sh`, and expanded `FreeJumpEval` (`24` tasks + `16` safety/injection cases).

### Added
- **Custom Summon Hotkey, Slash Commands & Prompt Snippets (`SlashCommands`, `#95`)**: Recordable global summon hotkey (`SummonShortcutPreferences`) with collision/reserved validation, built-in `/guide`, `/dry`, `/ask`, `/auto`, `/lock`, `/unlock`, `/record`, `/brief`, `/demo`, `/clear` commands with inline autocomplete strip, and `0600` JSON snippet store.
- **User App Blocklist, Per-App Trust Overrides & Single-App Lock (`AppTrustPolicyStore`, `#96`)**: Immutable built-in password-manager & auth-agent protection combined with custom user blocklists, per-app permission overrides, and a one-click Single-App Lock pill toggle enforced before AX IPC.
- **Context-Aware Pill Attachments (`ComposerContext`, `#97`)**: Opt-in Selection, Finder, Clipboard (refusing concealed/password-manager pasteboard types), Region Snip (`ScreenPrivacyFilter`), and file/image drag-and-drop wrapped in bounded `<attached_context>` untrusted framing with secret redaction.
- **Standalone External MCP Server (`ExternalMCPBridge`, `FreeJumpMCP --external`, `#98`)**: Opt-in local `0600` Unix socket bridge with Keychain-stored bearer token rotation and one-click Cursor/Claude Desktop/Codex config copy, keeping all `ApprovalGate` & safety protections active.
- **Tier-1 Chromium CDP & WebMCP Bridge (`ChromiumTierDriver`, `25` MCP tools, `#99`)**: Adds `chromium_read`, `chromium_navigate`, and `chromium_webmcp` strictly enforcing loopback-only hosts (`127.0.0.1`, `localhost`, `::1`), password-field scrubbing, and JSON Schemas in `contracts/`.
- **Gemini CLI, Ollama/LM Studio Discovery & On-Device Fast Decider (`GeminiCLIAdapter`, `LocalProviderDiscovery`, `FastDecisionRouter`, `#100`)**: Added `AgentKind.geminiCLI`, loopback-only Ollama (`:11434`) & LM Studio (`:1234`) 1-click presets, and `OnDeviceFastDecider` (macOS 26+ `FoundationModels` with deterministic heuristic fallback).
- **12 Vetted AppleScript Templates, `freejump://` URL Scheme & macOS App Intents (`APITierExecutor`, `URLSchemeRouter`, `FreeJumpAppIntents`, `#101`)**: Expanded templates with `finder_selected_files`, `mail_recent_messages`, `notes_read_note`, `reminders_list_open`, `chrome_front_tab_info`, and `system_appearance_toggle`. External URLs and App Intents safely prefill the pill without auto-executing mutating actions.
- **Parallel Across-Spaces Fix, System Interruption Detector, Demo Mode, `readiness.json` & macOS 27.3+ Copy (`#102`)**: Relaxed off-screen timeout (`0.35 s`) for explicit worker apps, added `SystemInterruptionDetector`, zero-key offline `DemoFixtureBackend`, content-free `readiness.json` (`0600`), and macOS 27.3+ *System & App Protection Override* guidance.
- **Show Me Once Workflow Recorder (`WorkflowRecorder`, `#103`)**: Semantic AX recorder skipping secure fields & blocked apps, auto-parameterizing inputs (`{{input_1}}`), and converting recordings into validated `AppSkillPack` JSON files with a review sheet.
- **Dry-Run Mode & Opt-In Sanitized Action Audit Log (`PermissionMode.dryRun`, `ActionAuditLog`, `#104`)**: Pre-flight preview mode without mutations plus optional `audit.sqlite` (`0600`, FIFO 1,000-entry cap, zero typed text/secrets) with search, clear, and JSON export UI.
- **Full-Duplex Voice Barge-in & Multi-Display Linking (`VoiceBargeInDetector`, `LinkedDisplayContext`, `#105`, `#106`)**: Local RMS + onset-duration interruption detector with realtime voice preview config, plus distinct Action/Reference display linking.
- **Update Checker, Homebrew Cask & One-Line Installer (`UpdateChecker`, `Casks/freejump.rb`, `scripts/install.sh`, `#107`)**: Pure-Swift GitHub Releases checker with mandatory `CryptoKit.SHA256` verification against `SHA256SUMS.txt`.
- **Expanded Verification & Localisation (`RoadmapV0710Tests`, `FreeJumpEval`, `Localizable.xcstrings`, `#108`)**: Added 69 EN/VI keys (`473` total) and expanded `FreeJumpEval` to `24` tasks + `16` safety/injection cases (`docs/eval/baseline-v0.7.10.{json,md}`).

## [0.7.9] - 2026-12-21

Change-gated `capture_screen` stream (`frame_hash` and `previous_frame_hash` SHA-256 deduplication for `#32`), canonical local verification script (`scripts/verify-local.sh`), updated v2 threat-model documentation, and full macOS `27.2` live feature verification (`#94`, with GitHub Actions skipped per owner decision).

### Added
- **Change-gated `capture_screen` (`MacGUIExecutor`, `MacToolContract`, `VerifiedActionExecutor`, `#32`)**: Returns `frame_hash` (SHA-256) and `changed`; passing a matching `previous_frame_hash` returns `status: "unchanged"` without re-sending image bytes.
- **Local verification script (`scripts/verify-local.sh`)**: Runs `swift build`, `swift test`, `FreeJumpEval`, `scripts/bundle.sh`, and `codesign --verify --deep --strict` cleanly on macOS.
- **Updated documentation (`docs/PERMISSIONS.md`, `README.md`)**: Documented change-gated capture, v2 threat-model protections, and `sh scripts/verify-local.sh`.

## [0.7.8] - 2026-12-21

December 2026 desktop-agent roadmap features (`#83`–`#93`) plus macOS `14`/`26`/`27` compatibility matrix and CI updates (`#94`): action speed setting, EN/VI irreversible-action guard with countdown, custom instructions, extensible JSON skill packs, on-device Vision screen privacy filter, usage budget meter and pauses, mid-task steering, background AX/PID execution path, API-first tool tiers (`22` MCP tools), recurring read-only tasks, and the `FreeJumpEval` benchmark/safety suite.

### Added
- **Action Speed Setting (`ActionSpeed`, `#91`)**: `Deliberate` (`1.75×`, `0.30 s`), `Balanced` (`1.0×`, `0.18 s` default), and `Fast` (`0.55×`, `0.095 s`) controlling settle delays and virtual cursor glide speed immediately without relaunch.
- **Irreversible-Action Guard (`IrreversibleActionClassifier`, `#92`)**: Bilingual EN/VI classifier covering `send`, `delete`, `purchase`, `post`, `account_or_security`, and `shell_or_shortcut` with benign false-positive filtering, category badges, and a `3 s` visible countdown on confirmation cards even in Auto mode.
- **Custom Instructions (`MemoryKind.customInstruction`, `MemoryWriteGuard`, `MemoryContextBuilder`, `#89`)**: User-written global and per-app rules (`600`-char cap, control/bidi stripped, exempt from agent write rules) injected FIRST across all 5 backends.
- **Extensible Skill Packs (`AppSkillPack`, `AppSkillPackValidator`, `AppSkillPackStore`, `docs/SKILLS.md`, `#93`)**: Data-only JSON packs under `~/Library/Application Support/FreeJump/skills/`, validated against size, prompt-injection, secret, and executable markers, with Import/Export and `"Promote to skill"` in **Settings › Memory**.
- **On-Device Screen Privacy Filter (`ScreenPrivacyFilter`, `#86`)**: Vision OCR redaction for emails, phones, card numbers, IBANs, JWTs, and API keys (`Off`, `Sensitive patterns` default, `Strict`) with frame-fingerprint caching and zero OCR logging, applied to Fast GUI and `capture_screen` before JPEG encoding.
- **Task Usage Meter & Budget Limits (`UsageBudget`, `UsageTracker`, `#90`)**: Tracks token totals, model requests, steps, and optional cost caps per task/session with non-blocking threshold warnings and single Continue/Stop pauses (`FastGUIBackend` SSE usage parsing + CLI adapters).
- **Mid-Task Steering (`AgentBackend.steer`, `TurnCoordinator.steer`, `#85`)**: Keeps composer active while running; Fast GUI injects steering updates first in the next step prompt, while CLI adapters cleanly cancel and restart with combined context preserving single-terminal-event and generation-fencing guarantees.
- **Background GUI Actions (`ActionExecutionPath`, `CGEvent.postToPid`, `#83`)**: Attempts `background_ax` and `background_pid_event` before foreground fallback and reports `execution_path` and `fallback_reason` honestly.
- **API-First Tool Tiers (`APITierExecutor`, `22` MCP tools, `#84`)**: Adds `run_shortcut` (allow-listed Shortcuts), `run_applescript` (vetted `template_id` only; arbitrary script text refused), `safari_read`, and `safari_navigate` (`safaridriver --mcp`), with schemas in `contracts/`.
- **Recurring Read-Only Tasks (`RecurringTaskScheduler`, `#87`)**: Schedule read-only briefs (`compute` + `background_read` only), DST/wake catch-up, locked/asleep skip, edit re-approval, global pause switch, and content-free audit log.
- **Public Eval Suite (`FreeJumpEval`, `#88`)**: Single-command `15`-task + `10`-injection benchmark writing JSON and Markdown reports (`docs/eval/baseline-v0.7.8.{json,md}`).
- **Compatibility Matrix & CI (`.github/workflows/ci.yml`, `#94`)**: Added `macos-14` / `macos-15` matrix and documented macOS `14`/`26`/`27` verification status.

## [0.7.7] - 2026-12-21

Skydive-style voice microphone button on the floating composer pill, upgraded 4-state live waveform/spinner button across both surfaces, frosted floating voice status pill, Escape/button cancellation, and updated EN/VI localisation and unit tests.

### Added
- **Floating composer pill mic button (`FreeJumpApp`, `AppSurfaces`)**: Placed `VoiceMicButton(style: .pill)` directly in the trailing slot of `idlePillView` (widened pill from `344 pt` to `368 pt` for balanced spacing) with an active listening border highlight.
- **Skydive-style `VoiceMicButton` & `VoiceMiniWaveform` (`VoiceViews`, `VoiceMicButtonState`)**: Pure testable presentation model in `FreeJumpCore` supporting `idle`, `handsFreeStandby` (amber dot), `starting`/`transcribing` (spinner), `listening` (red circle, pulse ring honoring Reduce Motion, live 4-bar inline waveform), and `speaking` states across both `.pill` and `.card` styles.
- **Floating voice status pill (`VoiceFloatingStatusPill`) & Escape/button cancel (`VoiceController`)**: Displays the frosted voice status row below the floating pill while listening, transcribing, speaking, hands-free, or showing a voice note. Added `VoiceController.cancel()`, `isStarting`, `triggeredByButton`, button-click-specific empty-audio hint, and `Escape` dismissal.
- **Localisation & tests (`Localizable.xcstrings`, `VoiceTests`)**: Added EN/VI keys (`voice.action.cancel`, `voice.mic.cancel`, `voice.status.listening_click`), updated `docs/VOICE.md`, and added unit tests covering phase precedence and waveform meter bar clamping/emphasis.

### Fixed
- **VoiceOver accessibility in `VoiceStatusRow`**: Switched `.accessibilityElement(children: .combine)` to `.contain` so embedded **Stop** and **Cancel** buttons remain individually accessible to VoiceOver.

## [0.7.6] - 2026-12-21

Opt-in parallel sub-agents: resource classes (`18` MCP tools), `ResourceBroker` leases and caps, window-targeted background Fast GUI reads, `Orchestrator` and `WorkerSession`, per-worker scopes/tokens/allow-lists, FIFO `ApprovalGate` queue with worker attribution, `SubtaskPlan` validator (`delegate` and `spawn_subtask`), DAG `SubtaskScheduler`, cross-agent prompt-injection defence, `SynthesisStep`, multi-agent presence, parallel UI, benchmark, threat model, and virtual-display research.

### Added
- **Tool resource classes (`MacToolContract`, `FreeJumpMCP`)**: Classified all `18` tools via exhaustive `ToolResourceClass` (`compute`, `background_read`, `background_write`, and `foreground`), added `spawn_subtask` (`contracts/spawn_subtask.schema.json`), and exposed `"resource_class"` in `tools/list`.
- **`ResourceBroker` & `ParallelPreferences` (`FreeJumpCore/Parallel`)**: Exclusive foreground lease, shared-read / exclusive-write per-window FIFO leases, deadlock-free combined acquisition, worker/CLI/provider caps, rate-limit backoff, `host_statistics64` free-memory guard, and zero-content lease logs. Parallel mode is **Off by default** in **Settings › General**.
- **Window-targeted Fast GUI reads (`MacGUIExecutor`, `FastGUIBackend`)**: Added `windowAppInfo`, `windowFrame`, `windowText`, and `windowElementTable` (reading background and minimised windows without raising focus), plus `AssignedWindowTarget` (refusing blocked apps) and per-subtask `cachedMemoryBlock`.
- **Multi-session `Orchestrator`, `WorkerSession`, & worker isolation**: Single-agent runs remain a zero-child `Orchestrator` wrapping `TurnCoordinator`. Added `allowedAppNames` on `WindowScopeManager`, per-worker random tokens on `MCPBridgeServer`, tool allow-list enforcement in `VerifiedActionExecutor`, atomic orchestrator-level discovery-nudge dedupe, and parent-generation Stop fencing.
- **FIFO `ApprovalGate` queue**: Queues worker-attributed approval requests, starts per-request expiry only when shown, removes a cancelled worker's queued items, and restricts optional batch approval strictly to read-only non-mutating requests.
- **`SubtaskPlan`, DAG `SubtaskScheduler`, `WorkerResult`, & `SynthesisStep`**: Shared validator for Fast GUI `delegate` and MCP `spawn_subtask`, `AsyncStream`-woken deterministic DAG scheduler with budgets/retries/timelines, `<untrusted_worker_result>` framing with `CrossAgentEscalationGuard`, and cited final synthesis with deterministic no-LLM fallback.
- **Parallel UI & multi-agent presence (`ParallelViews`, `MultiAgentHighlightTracker`, `TargetOverlayController`)**: `SubtaskPlanCard`, expanded-chat `WorkerListView` with per-worker Cancel, `"N agents working"` floating pill summary, up to `3` colour-coded worker highlights (virtual pointer reserved for the foreground lease holder), and `363` EN/VI keys.
- **Documentation & research (`docs/PARALLEL_AGENTS.md`)**: Architecture, user guide, cross-agent prompt-injection threat model, real-Mac benchmark results (`2.96×` speedup, `7.87 s` to `2.65 s` median on `Mail` + `Messages`), and `#81` virtual-display research recommending against `CGVirtualDisplay` for parallel foreground GUI work.

## [0.7.5] - 2026-12-21

Agent presence across every backend: virtual agent cursor with backend chip, component and window highlight frames, pending-approval pulse, per-display capture-hidden overlay renderer, sanitised plain-text labels, pointer-takeover fade, accessibility support, and rate-limited VoiceOver announcements.

### Added
- **Typed `AgentPresenceEvent` pipeline (`FreeJumpCore/Presence`)**: Introduced `AgentPresenceEvent`, `AgentPresencePhase` (`thinking`, `looking`, `acting`, `awaitingApproval`, `done`, and `failed`), `AgentPresenceBackend`, `AgentPresenceSink`, `RecordingAgentPresenceSink`, and `AgentPresenceGenerationFence` with zero UI framework imports in `FreeJumpCore`.
- **`PresenceLabelSanitiser`**: Builds short, plain-text labels from action verb, role, and title only (never field values or typed text), strips control characters and Unicode bidi overrides, caps labels at 32 characters, redacts secret-shaped strings, and returns generic `Protected app` or `Secure field` labels while suppressing inner target rectangles for excluded apps and `AXSecureTextField` controls.
- **Multi-display overlay renderer (`TargetOverlayController`)**: Maintains one click-through, capture-hidden (`sharingType = .none`) `OverlayPanel` per `NSScreen`, rebuilt on `NSApplication.didChangeScreenParametersNotification`, with pure `DisplayCoordinateMapper` Quartz-to-local mapping (verified across six layouts including negative origins, Retina scaling, and spanning windows). Guide annotations are stored in global Quartz coordinates so they stay on the display they belong to.
- **Full presence emission**: Replaced `onVisualFeedback` with `AgentPresenceSink` in `VerifiedActionExecutor` (emitting ordered phases across all `17` `MacToolName` tools and Fast GUI `#N` element actions, plus `awaitingApproval` highlights tied to `ApprovalGate`), added turn-lifecycle events in `TurnCoordinator`, and added step-level `looking`, `thinking`, `hold_key`, and `release_key` events in `FastGUIBackend`.
- **Virtual agent cursor and pointer takeover (`PointerTakeoverClassifier`)**: Distinct accent-coloured pointer with `FreeJump · <backend>` chip, 180 ms lead glide (or fade under Reduce Motion), click ripple, subtle trailing dots, dimmed thinking state, and automatic fade when non-injected user pointer input is detected.
- **Component and window highlights**: Solid accent frames for `acting`, scan-sweep overlay for `looking`, pulsing amber frame for `awaitingApproval`, and red short-shake frame for `failed`, with clamped and top-edge-flipped safe labels.
- **Settings, migration, and accessibility (`AgentPresencePreferences`, `PresenceVoiceOverAnnouncer`)**: Three modes (`Off`, `Highlight only`, and `Cursor & highlight`) in **Settings › General**, idempotent one-time migration from `io.github.niko0xdev.freejump.show-target-outline`, live Reduce Motion and Increase Contrast support, and a toggleable rate-limited, deduplicated VoiceOver announcer. Full English and Vietnamese strings (`344` keys).

### Changed
- Added optional bounded Quartz `frame` geometry to `AXSnapshotNode`, `RawAXElementEntry`, and `WindowScopeManager.windowFrame(windowRef:)` (always `nil` for secure fields).
- Replaced the single boolean `show-target-outline` toggle in **Settings › Permissions** with the three-mode **Agent presence** picker and **VoiceOver announcements** toggle in **Settings › General**.

## [0.7.4] - 2026-12-21

Shared SQLite memory across all five agent backends (Fast GUI, Claude Code, Codex, OpenCode, and Pi), write guard with secret redaction and prompt-injection rejection, bounded untrusted-data framing, new-app discovery hook, MCP memory tools (`17` total), explicit chat/voice remember/forget commands, **Settings › Memory** pane, and JSON export/import.

### Added
- **SQLite `SharedMemoryStore` (`FreeJumpCore/Memory`)**: Replaces `app-memory.json` with `~/Library/Application Support/FreeJump/memory.sqlite` (`0600` on `.sqlite`, `-wal`, `-shm`) using system `libsqlite3` (WAL, FTS5 with `LIKE` fallback, `PRAGMA user_version` migrations, canonical bundle-ID/app-name aliasing, corrupt-DB quarantine, and idempotent v1 JSON import renamed to `app-memory.json.migrated`).
- **`MemoryWriteGuard`**: Single guarded write entry point enforcing redaction (active secrets, emails, phone numbers, JWTs, URL userinfo/token params, card-like digit runs, long opaque tokens), prompt-injection rejection, role/tool-call rejection, 140-character cap, control/bidi stripping, blocked password-manager and secure-field exclusion, and destructive shortcut blocking.
- **`MemoryContextBuilder`**: Produces deterministic, UTF-8 byte-bounded (1.5 KB session / 600 B per-step app) memory blocks with fixed untrusted-data framing, merged built-in app skills, and single-transaction `last_used_at` / `use_count` tracking.
- **Cross-backend memory injection**: Fast GUI (with step-start app attribution and `saved`/`duplicate`/`rejected` observations), Claude Code (`--append-system-prompt`), Codex (TOML-escaped `developer_instructions`), and OpenCode/Pi (verbatim prompt prefix on turn 1 and app-context change).
- **MCP memory tools (`memory_recall` & `memory_remember`)**: Expands `MacToolName` to `17` strict schema tools with JSON Schemas in `contracts/`, native `ApprovalGate` confirmation for agent-proposed global facts, and generation fencing in `MCPBridgeServer`.
- **New-app discovery hook (`AppDiscoveryHook`)**: Zero-extra-LLM-call hook with confirmed `DiscoveryPolicy` defaults (`<2` tips, 3 nudges/session, 7-day per-app cooldown, 60 s global cooldown) delivered via Fast GUI step prompt and MCP `memory_hint` tool-result text item.
- **Explicit EN/VI remember & forget commands**: Zero-LLM `LocalInstantCommandRouter.matchMemoryCommand` handling typed chat and voice requests ("remember that…", "nhớ rằng…", "forget that", "quên cái vừa nhớ") with inline **Undo** confirmation cards.
- **Settings › Memory pane & JSON export/import (`MemorySettingsPane`, `MemoryExportImport`)**: Master/hook/per-backend switches, one-time first-run notice, FTS5 search, pin/edit/delete/delete-all-for-app, pending global fact approval, per-app nudge suppression, **Forget everything**, and versioned JSON export/import with guard validation and preview.

### Changed
- Removed legacy `AppMemoryStore` facade in favour of `SharedMemoryStore`, `MemoryWriteGuard`, and `MemoryContextBuilder`.
- Updated `docs/MEMORY.md`, `docs/PERMISSIONS.md`, `docs/ARCHITECTURE.md`, and `README.md` to accurately document local SQLite memory persistence while keeping chat transcripts strictly in memory.

## [0.7.3] - 2026-12-21

Pure-AX Fast GUI CUA driver (~3–6s per app with zero screenshots), fast text model routing, coordinate-free scrolling, richer macOS Accessibility extraction, and on-device voice input.

### Added
- **Pure-AX (AX Only) Fast GUI Driver (`FastGUIBackend`, `RouterSettings`, `DoctorView`)**: Added `FastGUIPerceptionMode` (`axOnly` default in app, `axFirstVisionOnDemand` toggleable in **Settings → Agents**). Pure-AX mode operates strictly through macOS Accessibility elements and text with zero screenshot captures, dedicated concise `axOnlySystemPrompt` / `guideAXSystemPrompt` (omitting pixel coordinate instructions and `[x, y]` tokens), larger AX budgets (`3600` chars / `75` elements), and treats **Screen Recording** as optional in Settings and Doctor.
- **Coordinate-Free Scrolling (`FastGUICommandParser`, `MacGUIExecutor`)**: Added `scroll up|down|left|right [PX]` and `scroll #N up|down|left|right [PX]` targeting `frontmostWindowFrame()` center (with cursor fallback), keeping blocked-app and own-PID protections intact.
- **Fast Text Model Routing & On-Demand Vision (`LocalProviderDiscovery`, `FastGUIBackend`)**: Discovers `fastTextModel` from `ANTHROPIC_DEFAULT_HAIKU_MODEL` (with automatic HTTP 400/404 fallback to the primary model), adds non-mutating `look` / `screenshot` / `capture` command for Vision-on-Demand mode, and skips screenshots when AX text already suffices.
- **Voice input** ([`docs/VOICE.md`](docs/VOICE.md)):
  - Push to talk on its own shortcut (default ⌃⌥V, recordable in **Settings › Voice**), plus a mic button in the composer with a live waveform. The text lands in the composer to edit before sending, unless **Send right away** is on.
  - Speech to text on this Mac by default (SpeechAnalyzer on macOS 26 and later, on-device `SFSpeechRecognizer` earlier), a Whisper server on localhost, or any OpenAI-compatible transcription service with its key in the Keychain, with Apple's on-device speech as the fallback.
  - Silence gate, noise tag cleanup, a 120-second cap, whole-utterance stop words in English and Vietnamese, and early transcription in the pause before release.
  - Opt-in spoken summaries of finished turns, and opt-in hands-free listening gated by a wake phrase (on-device engines only).
  - **Speech Recognition** permission in Settings and Doctor.

### Improved
- **Richer macOS AX Text Extraction (`LiveMacGUIDriver`)**: Batched `kAXDescriptionAttribute` alongside `value`/`title`, extracted `AXTextArea`, `AXLink`, and non-empty `AXGroup.description` (capturing Apple Messages bubbles with sender and timestamp in `<15ms`), and raised per-item text length cap from `200` to `280` while strictly excluding `AXSecureTextField`. Live E2E across Slack (`4.78s`), Mail (`6.76s`), and Messages (`4.67s`) completes in `16.21s` total (~7.2× faster than `v0.7.1`).

## [0.7.2] - 2026-12-21

Major speed & polish patch: built-in per-app skills, persistent app memory, zero-LLM pre-routing (~3.5× faster end-to-end), softer rounded UI/UX, and fixes for premature `"Stopped before completion."` and misleading engine labels.

### Added
- **Built-in App Skills, Per-App Memory & Zero-LLM Pre-Router (`AppSkills`, `AppMemoryStore`)**: Bundled 11 macOS app skills (Slack, Mail, Messages, Chrome, Safari, Arc, Notes, Finder, Calendar, Terminal, VS Code) with shortcuts and 1-step playbooks; added persistent per-app memory (`~/Library/Application Support/FreeJump/app-memory.json`, `0600`) with `remember "tip"` command and safe secret/destructive filtering; added `AppIntentPreRouter` to activate unambiguous single-app targets locally before Step 1.

### Improved
- **3.5× Faster Fast GUI Execution (`FastGUIBackend`, `MacGUIExecutor`)**: Enabled Anthropic low-effort + ephemeral system prompt caching (`output_config: {effort: "low"}` + `cache_control`, with automatic HTTP 400 fallback), parallelized `960px` `.nominal` JPEG `0.62` screen capture with deeper AX text (`seenNodes: 900`, `2200` chars), pruned image history to `keepLast: 1`, tightened settle timers, and added `Step K/N` budget / `FINAL STEP` wrap-up prompts plus `imess`/`iMessage`/`tin nhắn`/`apple mail` aliases.
- **Softer, Rounder UI/UX (`Theme`, `FreeJumpApp`, `AppSurfaces`, `ChatComposer`, `ChatTranscript`, `PermissionSetupView`, `RouterSettings`)**: Larger continuous super-ellipse radii (`344×46` / `23pt` floating pill, `24pt` expanded composer card, `20pt` floating/user cards, `18pt` assistant cards), `Capsule()` buttons & context chips with subtle spring press/hover feedback, circular hover highlights (`fjHoverCircle`), soft borders/highlights/shadows, and wider composer text insets.

### Fixed
- **Premature `"Stopped before completion."` & Misleading Engine Label**: Removed stray global mouse-click abort from `GlobalTakeoverMonitor` (preserving `Esc ×2`, Stop button, and window `Esc`), fixed `activeAgentDisplayName` so Fast GUI never displays stale CLI labels like `OpenCode` in chat/permission/approval cards, added active engine chip, and blocked silent fallback from Fast GUI to CLI agents.

## [0.7.1] - 2026-12-21

Patch release fixing app activation for running apps like Slack, Electron AX window reading, Vietnamese instant routing, Fast GUI streaming/parsing with adaptive-thinking models, and macOS permission status & relaunch UX.

### Fixed
- **App Activation & Electron Window Reading (`LiveMacGUIDriver`)**: Reworked `openApp` and `openURL` to reliably raise/unminimize already-running apps (such as Slack) from an `LSUIElement` process using `NSWorkspace.openApplication`, AX unminimize/raise, RunLoop-safe frontmost polling, and `/usr/bin/open -a` fallback; added `primaryWindow(for:)` (`kAXFocusedWindowAttribute` → `kAXMainWindowAttribute` → `kAXWindowsAttribute`) so Electron apps with empty `AXWindows` still expose readable content.
- **Vietnamese Instant Routing & Main-Thread Safety (`LocalInstantCommandRouter`, `FreeJumpApp`)**: Strips trailing Vietnamese/English particles (`lên`, `ra`, `đi`, `nhé`, `giúp tôi`, etc.) and supports common phrasing (`mở`, `bật`, `vào`, `chuyển sang`), guarded by `defaultPermissionMode != .readOnly` and executed off `@MainActor`.
- **Fast GUI Streaming, Curly Quotes & Adaptive-Thinking Models (`FastGUIBackend`, `FastGUICommandParser`)**: Raised `maxTokens` (`4096` / `8192` retry), handled SSE `type: error` frames, replaced opaque empty-summary fallback with actual observations/`lastSayText`, suppressed premature `done` after failed mutating commands (except Guide mode), and fixed curly-quote (`“...”`) truncation inside multiline `done "..."` payloads.
- **macOS Permission Status & Relaunch Workflow (`MacPermissions`, `PermissionSetupView`, `DoctorView`, `RouterSettings`, `DraggableAppTile`)**: Un-gated the **Relaunch** button in `PermissionSetupView` for macOS relaunch-required permissions (`Screen Recording`, `Input Monitoring`), added `MacPermissionActionState` (`needsRelaunchToApply`), live 1s polling + `com.apple.accessibility.api` distributed notification refresh + **Recheck** & **Relaunch** actions in `DoctorView` and `Settings → Permissions`, stale-TCC troubleshooting guidance, and race-free single-instance relaunch.

## [0.7.0] - 2026-12-21

Major clean-room GUI agent architecture upgrade synthesizing REA static findings from **Skydive** (`26.1217.1002610`) and **Freefall** (`0.3.0`) — see [`docs/GUI_AGENT_DESIGN.md`](docs/GUI_AGENT_DESIGN.md).

### Added
- **Overlay-layer `#N` AX perception & token-saving AX diffing (`ActionableElementTable`)**: Scans open `menu`, `popover`, `sheet`, and `dialog` layers first so top-most controls receive the lowest `#N` IDs; includes `placeholder`, `help`, `dialogContext`, `isFocused`, and secondary AX actions (`AXShowMenu`, etc.); enables both `AXEnhancedUserInterface` and `AXManualAccessibility`; emits compact `@oai/cua`-style **AX diffs** (`+` / `~` / `-` or `AX elements unchanged`) on subsequent turns in the same window.
- **Stale-target re-verification (`stale_target`)**: Before dispatching `press`, `focus`, `type`, `paste`, or `action` on `#N`, `LiveMacGUIDriver` re-reads live AX role, label, position, size, and subrole and refuses if the element moved, changed, disappeared, or became secure.
- **Password field pixel redaction (`SecureFieldMasker`)**: Maps visible `AXSecureTextField` rectangles into screenshot pixel space and paints opaque dark redaction blocks before JPEG encoding so password dots never leave the Mac.
- **Multi-display exact capture & overlay mapping**: Selects the active `SCDisplay` containing the frontmost window (or cursor), uses exact `CGDisplayBounds(display.displayID)` origins (including negative coordinates for left/above monitors), and maps window-scoped captures from `targetWindow.frame`.
- **Dynamic keyboard layout resolver (`KeyboardLayoutResolver`)**: Probes the active macOS layout (without posting events) and caches by layout fingerprint; sets `localEventsSuppressionInterval = 0.0` on every `CGEventSource`.
- **Clipboard-backed `paste_text` (`15` MCP tools + `contracts/paste_text.schema.json`)**: Saves and restores `NSPasteboard` contents when unchanged; `typeText` automatically routes multiline, long (`>48` chars), and non-ASCII (Vietnamese/CJK) strings through paste-and-restore so IMEs never mangle text.
- **Hard shell deny-list, `Cf` hygiene, and auth UI agent blocklist**:
  - `ElementTextHygiene.clean` strips invisible Unicode format chars (`Cf`) before safety matching (`"Se\u{200B}nd"` reads as `"Send"`).
  - `MacToolContractValidator.containsDangerousShellText` unconditionally denies `rm -rf`, `sudo`, `mkfs`, `dd if=`, fork bombs, `curl|wget | sh/python/node/osascript`, `diskutil erase`, and `csrutil disable` even in `Auto` mode.
  - Expands `destructiveCombos` (`cmd+w`, `cmd+opt+w`, `cmd+shift+q`, `ctrl+cmd+q`, `cmd+opt+shift+esc`) and adds `dialogContext` sensitivity (with Cancel/Close/Hủy/Đóng back-out exception).
  - Blocks `com.apple.SecurityAgent`, `com.apple.CoreServicesUIAgent`, `com.apple.LocalAuthentication.UIAgent`, and `com.apple.UserNotificationCenter` in `WindowScopeManager`.
- **StreamGuard, stop-on-refused-line, stuck guard, held-input safety, and transient retry**:
  - `StreamGuard` prevents duplicate execution across reconnects/retries and detects divergent restarts.
  - Aborts remaining queued mutating lines in the same turn after a refusal while still letting `release` through.
  - Tracks repeated no-op action streaks (warning at 2, clean stop at 3), persists `note "..."` across steps, retries transient HTTP `429`/`502`/`503`/`504` and `URLError` (only before any mutating command ran), and always calls `releaseAllHeldInput()` on stop/cancel/completion.
- **Guide Mode (Read-Only) & Skydive-style visual overlays (`OverlayAnnotationCommand` + `TargetOverlayController`)**: In `Read-Only` mode, `FastGUIBackend` refuses all mutating commands and draws click-through, `sharingType = .none` gold `box`, curved Bezier `arrow`, numbered `step` badges, and `label` callouts directly over the target display.

## [0.6.0] - 2026-12-21

Major Skydive & FreeFall-grade native macOS GUI agent upgrade: exact HiDPI/ultrawide coordinate mapping, numbered actionable AX element table (`#1`..`#60`), drag/hover/inspect zoom, click-through visual action overlay, injected-event self-click immunity, human-takeover interrupt, smart screen-change settle, and Hardened Runtime entitlements.

### Added
- **Exact coordinate mapping (`ScreenMapping`)**: Bidirectional mapping between scaled `ScreenCaptureKit` screenshots and Quartz global logical screen points, eliminating click offsets on HiDPI and ultrawide displays (e.g. `2560×1050` scaled to `1280×525`).
- **Numbered actionable AX element table (`ActionableElementTable`)**: Scans actionable controls (`button`, `field`, `search`, `textarea`, `link`, `tab`, `menu`, `checkbox`, `row`, `cell`, etc.) with mapped `[x, y]` coordinates so Fast GUI executes `click #N`, `press #N`, `focus #N`, and `type #N "text"` deterministically (with automatic center-click fallback on Electron/Slack/Chrome and strict `AXSecureTextField` subtree exclusion).
- **Full pointer & vision vocabulary (`14` MCP tools)**: Added `drag`, `move_mouse` (with JSON Schemas in `contracts/`), plus `inspect X Y W H` 2× zoomed screenshot cropping in `FastGUIBackend` and a 3-step all-refused loop guard.
- **Click-through visual action overlay (`TargetOverlayController`)**: Transparent `.screenSaver`-level `NSPanel` (`sharingType = .none`, invisible to `ScreenCaptureKit`) rendering a subtle animated target ring + label wherever FreeJump clicks, presses, drags, or scrolls (respecting `show-target-outline` in Settings → Permissions).
- **Injected event tagging (`FreeJumpEventTag`) & human takeover (`GlobalTakeoverMonitor`)**: Tags every posted `CGEvent` (`0x464A554D`) so `FloatingComposerPanel` drops FreeJump's own injected events (cannot click its own approval card/pill) and physical human clicks outside FreeJump or **`Esc ×2`** immediately stop the turn and yield control.
- **Smart screen-change settle**: Polls frontmost app/title/AX text signature every `150 ms` after actions so fast native UI steps continue immediately while slow web loads settle up to `3.0 s`.
- **Hardened Runtime entitlements (`Resources/FreeJump.entitlements`)**: Declares `app-sandbox: false`, `automation.apple-events: true`, and `device.audio-input: true` on `FreeJump.app` (keeping `FreeJumpMCP` unprivileged with no entitlements).
- **macOS 27+ permission guidance**: Names `Device Control and Data Access` on macOS 27.2+ and reminds users to Quit & Reopen after updating permissions.

## [0.5.1] - 2026-12-21

Reliability and UX patch for the Fast GUI (Direct) engine, live browser reading without Screen Recording, and in-app API key management.

### Added
- **Fast `AXWebArea` live window text extraction (`LiveMacGUIDriver.frontmostWindowText`)**: Enables Chrome/Electron web AX trees and reads visible page content via batched `AXUIElementCopyMultipleAttributeValues` (~25 ms) so Fast GUI reads real-time browser pages (e.g. BTC price in Google Chrome) even when Screen Recording permission is not granted. Password managers and `AXSecureTextField` remain strictly excluded.
- **In-app Fast GUI API Key editor (`CustomFastGUIConfigStore` + `FastGUIProviderSheet`)**: Click **API Key…** on the **Fast GUI (Direct)** card in **Settings → Agents** to configure or update your custom Base URL, API key (stored in macOS Keychain), model, protocol, and auth mode, or reset to auto-detect.
- **`thinking_delta` live status forwarding**: Streams Anthropic thinking events into `TurnCoordinator` so the floating pill displays live status while extended-thinking models prepare their response.

### Fixed
- **Fixed missing response after opening Chrome on `"mở chrome và check giá BTC"`**:
  - Raised `FastGUIBackend` default `max_tokens` from `512` to `2048` (with one `4096` retry safeguard) so extended-thinking models like `claude-coding[1m]` never exhaust `max_tokens` before emitting `done "..."`.
  - Fixed `FastGUICommandParser.consume` so multiline `done "..."` / `say "..."` Markdown answers stay buffered until their closing quote instead of truncating after line 1.
  - Added smart polling settle (`1.0 s`–`3.0 s`) after `open_url` so the next step reads the loaded page reliably.
- **Fixed silent error collapse in `FloatingPillStatusFormatter`**: Empty assistant text with a non-empty `receipt` now renders in `CompletedWhisperCard` instead of hiding silently.

## [0.5.0] - 2026-12-21

Major speed and native GUI control upgrade inspired by Freefall and Skydive — adds a direct Swift Fast GUI engine, 7 new native GUI MCP tools, zero-lag submit, Smart Auto-Approval, `Esc ×2` emergency stop, and warm OpenCode / Claude Code execution.

### Added
- **Fast GUI (Direct) engine (`FastGUIBackend`)**: Pure-Swift Freefall-style direct SSE streaming mode that bypasses coding-CLI cold start, reads existing local CLI credentials/endpoints read-only (`~/.claude/settings.json`, env vars, `~/.config/opencode/opencode.json`), attaches live `ScreenCaptureKit` screenshots, and executes streamed line commands (`open`, `open_url`, `click`, `type`, `press`, `scroll`, `wait`, `say`, `done`) the instant each newline arrives.
- **Zero-latency local instant commands (`LocalInstantCommandRouter`)**: Single-step EN/VI commands (`open Chrome`, `mở chrome`, `mở google.com`, `scroll down`, `cuộn xuống`, `new tab`, `reload`, `go back`, `undo`) execute immediately without any LLM round-trip while multi-step requests (`mở chrome và check giá BTC`) always route to the AI loop.
- **7 new native macOS GUI MCP tools** (12 total, with JSON Schemas in `contracts/`): `open_app`, `open_url` (with strict `http`/`https`/`mailto` validation and optional target browser), `capture_screen` (`ScreenCaptureKit` JPEG excluding FreeJump and blocked password managers, forwarded as MCP `image` content blocks), `click`, `type_text`, `press_key`, and `scroll`.
- **Smart Auto-Approval in `Auto` mode**: Safe GUI actions (opening apps/URLs, navigation, safe clicks/typing) run directly without friction when `Permission Mode = Auto`. Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`), `AXSecureTextField` inputs, destructive shortcuts (`cmd+q`, `shift+delete`, `cmd+backspace`, `cmd+opt+esc`), and sensitive buttons (`Delete`, `Pay`, `Buy`, `Send`, `Submit`, `Xóa`, `Thanh toán`, `Mua`, `Gửi`) remain strictly protected.
- **Global `Esc ×2` emergency kill-switch (`GlobalEscapeKillSwitch`)**: Pressing Escape twice within `0.8 s` immediately stops any running turn from anywhere on macOS.
- **OpenCode warm server + MCP injection**: CLI-default `OpenCode` now injects `FreeJumpMCP` via `OPENCODE_CONFIG_CONTENT` and reuses a local password-protected `opencode serve` instance across turns instead of spawning `--standalone` per prompt.
- **Claude Code background pre-warming**: `ClaudeCodeAdapter.warmUp` pre-spawns the persistent CLI session after discovery when Claude Code is active so Turn 1 hits warm latency.

### Fixed
- **Eliminated `1.11 s` MainActor lag on submit**: Removed synchronous `windowScope.refreshAvailableWindows()` from `submit()`, pre-filtered apps with `CGWindowListCopyWindowInfo`, and skipped blocked password managers *before* any AX Mach IPC call (`1,109.9 ms` → `243.1 ms` lazy discovery; `0 ms` submit block).
- **Fixed headless fallback when asked to open Chrome/apps**: Added explicit anti-headless GUI instructions to `ClaudeCodeAdapter`, `CodexAdapter`, `OpenCodeAdapter`, and `FastGUIBackend` so requests like `"mở chrome và check giá BTC"` visibly open Google Chrome and inspect the real page instead of running headless `curl`.
- **Explicit `User-Agent: FreeJump/0.5.0`** on `FastGUIBackend` HTTP requests so strict WAF/proxy gateways accept direct SSE streaming cleanly.
- **Reduced SwiftUI streaming jank**: Added `33 ms` snapshot coalescing for rapid `.textDelta`/`.thinkingDelta` events in `TurnCoordinator` and removed per-token `.id(running.text)` view churn in `runningPillView`.
- **Larger `MCPBridgeServer` buffers**: Raised socket payload caps to support base64 JPEG screenshots (`8 MB` response buffer).

## [0.4.0] - 2026-12-20

First signed and Apple-notarized public release of FreeJump for macOS (**Apple Silicon `arm64`** and **Intel `x86_64`**).

### Added
- **Skydive-aligned floating pill (`320×40`)**: Global **`⌥ Space`** Carbon hotkey (no Input Monitoring required), AppKit drag-to-move with saved position (`acceptsFirstMouse`), auto-wrapping growing input (`28pt`–`140pt`), live single-line running status, and a quiet completed result whisper (dims after 30 s, auto-dismisses after 2 min, pauses on hover).
- **Official Glide brand & mascot**: Custom Figma-designed **Glide** flying-squirrel app icon (`Resources/FreeJump.icns`), monochrome menu-bar template glyph, and 4 expressive mascot poses (`Ready`, `Working`, `Waiting for you`, `Done`) wired across the running pill, approval cards, empty states, Doctor, and permission setup.
- **Native CLI-default execution**: Drives installed `claude`, `codex`, `opencode`, and `pi` CLIs directly using their existing local login and config — no manual router setup required.
- **Fast desktop execution**: Lean Claude Code flags (`--safe-mode`, `--disable-slash-commands`, `--effort low`, thinking disabled), Codex `model_reasoning_effort="low"`, warm persistent `FreeJumpMCP` bridge auto-attached when Accessibility is granted, and batched `AXUIElementCopyMultipleAttributeValues` reads.
- **Strict Mac control safety**: Unprivileged `FreeJumpMCP` stdio helper over a `0600` Unix domain socket authenticated by a random per-session token, strict JSON Schemas (`contracts/`), opaque window/element refs, built-in blocklist (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`), `AXSecureTextField` exclusion, native one-use confirmation (default Deny; Return never approves), verified AX read-back, and POSIX process-group **Stop**.
- **Drag-and-drop macOS permission helper**: Floating helper window (`PermissionSetupView`) that stays beside System Settings so users can drag `FreeJump.app` directly into Privacy & Security lists, with live status polling and Relaunch button.
- **Clean 3-tab Settings & standalone Doctor window**: Consolidated `Agents`, `Permissions`, and `General` (with `SMAppService.mainApp` Open at login).
- **Bilingual localisation**: Full English (`en`) and Vietnamese (`vi`) String Catalog (`184` keys).
- **Signed & notarized DMG release pipeline**: `scripts/bundle.sh` and `scripts/release-dmg.sh` support `FREEJUMP_ARCH=arm64|x86_64|universal`, Developer ID signing with Hardened Runtime & timestamp, Apple `notarytool` submission & stapling, `hdiutil` verification, and combined `SHA256SUMS.txt`.
- **Open-source documentation & launch kit**: `README.md`, `CHANGELOG.md`, `docs/ARCHITECTURE.md`, `docs/PERMISSIONS.md`, `docs/LAUNCH_KIT.md`, and `1280×640` GitHub social preview banner.

### Fixed
- Full-row clickable radio cards in **Settings → Agents** so switching the default agent works with one click everywhere on the row (and triggers discovery if empty).
- Broader CLI discovery covering `/opt/homebrew/bin`, `~/.bun/bin`, `~/.local/bin`, `~/.volta/bin`, `~/.npm-global/bin`, `~/Library/pnpm`, and `~/.nvm/versions/node/*/bin`.
- Balanced `NSCursor` push/pop inside `DraggableAppTile`.
- Markdown rendering for streaming status lines, result whispers, and assistant transcript cards, including graceful handling of partial fences and bullet-only lines.
- Non-collapsing `FloatingComposerPanel` sizing anchored at top-center.

### Verification
- `swift test`: `8` XCTests + `71` Swift Testing tests across `22` suites passed on macOS (`arm64`).
- `codesign --verify --deep --strict`: valid Hardened Runtime signature (`Developer ID Application: Luong Phung (ZTZ97MW6RM)`).
- `xcrun stapler validate` & `spctl`: `accepted` (`source=Notarized Developer ID`) on both `FreeJump-0.4.0-arm64.dmg` and bundled `FreeJump.app`.
