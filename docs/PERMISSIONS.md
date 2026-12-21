# macOS Permissions & Privacy

FreeJump **never prompts for macOS permissions automatically on launch**. You can chat with installed agent CLIs immediately without granting any system permission.

## Permission Summary

| Permission | Tier | Why FreeJump uses it | Relaunch needed? |
| --- | --- | --- | :---: |
| **Accessibility** | Required *(for Mac control)* | Read bounded, non-secure UI trees from scoped app windows and execute actions (`focus_window`, `press`, `set_value`) after your explicit one-use confirmation. | No |
| **Screen Recording** | Recommended | Optional future visual screen context sharing. Not required for text chat or Accessibility-based window control. | Yes |
| **Input Monitoring** | Optional | Not required for the global `⌥ Space` shortcut (FreeJump uses a Carbon hotkey that does not need Input Monitoring). Reserved for optional future shortcuts. | Yes |
| **Microphone** | Optional | Push to talk and optional hands-free listening ([Voice](VOICE.md)). Audio stays in memory. | No |
| **Speech Recognition** | Optional | Turns speech into text with Apple's recognition on this Mac. Nothing is sent for it. | No |

## Why FreeJump Uses a Drag-and-Drop Helper

When running a freshly downloaded or local `.app` bundle (especially ad-hoc builds or bundles moved outside `/Applications`), macOS System Settings sometimes does not list the app automatically under **Privacy & Security**.

Whenever you click **Request** in **Settings → Permissions** (or **Doctor**), FreeJump opens a small floating helper window that stays docked beside System Settings:

1. Drag the **FreeJump.app** icon straight from the helper into the open **System Settings → Privacy & Security** list.
2. Toggle **FreeJump** **On**.
3. The helper polls status live and closes automatically once access is granted (or offers **Relaunch** for permissions that macOS only applies after restart).

## Built-in Protections

Even after Accessibility is granted:

- **Built-in & user-configurable app blocklist**: `1Password`, `Keychain Access`, `Passwords`, and `Bitwarden` (plus macOS auth UI agents) are immutably blocked. Users may add extra blocked apps (banking, crypto, private chat) or set per-app trust overrides / Single-App Lock in **Settings › General** (`AppTrustPolicyStore`).
- **macOS 27.3+ Accessibility naming**: On macOS 27.2, Accessibility is named *Device Control and Data Access*; on macOS 27.3+, *System & App Protection Override*.
- **External MCP & `freejump://` URL safety**: Opt-in **External MCP Server** (`FreeJumpMCP --external`) uses a `0600` Unix socket and Keychain-stored bearer token while routing every call through `ApprovalGate`. External `freejump://` URLs and App Intents only prefill the composer (never auto-execute mutating actions).
- **Sanitized opt-in Audit Log**: Disabled by default. When enabled, `audit.sqlite` (`0600`) records only tool, app, execution path, approval decision, and outcome — never typed text, passwords, or full prompts.
- **Password field exclusion**: `AXSecureTextField` values and inner element frames are never read, written, or displayed on the presence overlay.
- **On-screen presence without extra permissions**: The virtual cursor and component highlight overlay uses non-activating, click-through `NSPanel` windows excluded from screen captures (`sharingType = .none`). It requires no additional macOS permission, never intercepts clicks, never reveals typed text or field values, shows generic labels (`Protected app` or `Secure field`) for excluded apps and password fields, and honours Reduce Motion, Increase Contrast, and VoiceOver settings. Three modes (`Off`, `Highlight only`, and `Cursor & highlight`) live in **Settings › General**.
- **No silent actions**: Every mutating action blocks on a native confirmation card showing the target app, window title, element role/label, operation, exact text, and (for parallel workers) worker attribution plus queue count. **Default is Deny**, expiry starts only when shown, and pressing **Return** never approves. Optional batch approval applies only to read-only requests of the same worker and is impossible for writes or foreground actions. See [Parallel Sub-agents](PARALLEL_AGENTS.md).
- **Honest verification**: After execution, FreeJump reads back AX state and reports `verified`, `refused`, or `uncertain` without auto-retrying.
- **In-memory transcripts only**: Chat history is never written to disk and clears on **New chat** or quit. Short reusable tips, safe shortcuts, and user-stated facts are stored locally in `~/Library/Application Support/FreeJump/memory.sqlite` (`0600`, unencrypted at rest beyond FileVault) and can be inspected, exported, disabled, or erased in **Settings › Memory** (see [Memory & Privacy](MEMORY.md)).
- **No global hotkey sniffing**: The `⌥ Space` hotkey uses macOS Carbon `RegisterEventHotKey`, requiring zero Input Monitoring permission.

## macOS Compatibility & Privacy Indicators

| macOS Version | Accessibility & Drag-Helper | Screen Recording & On-Device Privacy Filter | AppleScript / `osascript` | `safaridriver --mcp` |
| --- | --- | --- | --- | --- |
| **macOS 14 (Sonoma)** | Minimum target (`Package.swift`) | `ScreenCaptureKit` + on-device Vision OCR filter | Isolated subprocess with timeout | Optional (availability varies) |
| **macOS 15 (Sequoia)** | Supported | `ScreenCaptureKit` + on-device Vision OCR filter | Isolated subprocess with timeout | Optional (availability varies) |
| **macOS 26 (Tahoe)** | Pending real hardware verification | Pending real hardware verification | Pending real hardware verification | Pending real hardware verification |
| **macOS 27.2 (Build 26B123)** | Verified locally on `FreeJumpFixture` | Verified locally (on-device Vision OCR, `ScreenPrivacyFilter`) | Verified locally (`osascript` `46 ms`, `NSAppleScript` `38 ms`, no 30 s stall) | Verified present (`Safari 1.0.0`, `17` MCP tools) |

Note: Hosted GitHub Actions runners are skipped per repository owner decision; run `sh scripts/verify-local.sh` locally to execute build, unit tests, `FreeJumpEval`, and bundle verification.

## Change-Gated Screen Capture & v2 Threat Model

`capture_screen` supports optional `previous_frame_hash` (SHA-256 of the prior frame) and returns `frame_hash` plus `changed`: when unchanged, FreeJump returns `status: "unchanged"` with no image payload, minimising data leaving the Mac. Every captured frame passes through:

- `WindowScopeManager` blocklist (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`, auth UI agents)
- `SecureFieldMasker` (`AXSecureTextField` regions masked before encoding)
- On-device Vision OCR `ScreenPrivacyFilter` (emails, phones, cards, IBANs, JWTs, and API keys masked; zero OCR text stored or logged)
- Native `ApprovalGate` confirmations for mutating pointer/keyboard actions (default **Deny**, Return never approves, `3 s` countdown for irreversible verbs)
