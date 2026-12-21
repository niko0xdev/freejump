# FreeJump v0.7.12 — Open-Source Launch Kit

Ready-to-copy launch copy, demo storyboard, and checklist for taking [`niko0xdev/freejump`](https://github.com/niko0xdev/freejump) public.

---

## 1. Pre-Public GitHub Checklist

- [ ] Upload the refreshed [`docs/assets/social-preview.png`](assets/social-preview.png) (`2560×1280`, 2:1 Retina) in **GitHub Repo → Settings → General → Social preview**.
- [ ] Verify release [`v0.7.12`](https://github.com/niko0xdev/freejump/releases/tag/v0.7.12) contains:
  - `FreeJump-0.7.12-arm64.dmg` (~6 MB, Developer ID signed & Apple notarized)
  - `FreeJump-0.7.12-x86_64.dmg` (~6.5 MB, Developer ID signed & Apple notarized)
  - `SHA256SUMS.txt`
- [ ] Confirm repo **About** description and topics (Section 8 below).
- [ ] Enable **Private vulnerability reporting** in **Settings → Security → Code security and analysis**.
- [ ] *(Optional)* Enable **Discussions** for Q&A, skill-pack sharing, and agent compatibility feedback.
- [ ] Confirm `git status` is clean and no secrets/private files exist in tracked files or git history.
- [ ] Flip visibility in **Settings → General → Danger Zone → Change repository visibility → Make public**.

---

## 2. 30–60s Demo Video / GIF Storyboard

Record on a clean desktop with **no private emails, messages, API keys, or real accounts** visible:

1. **0:00–0:08 — Summon, Slash Commands & Voice Pill**
   - Press `⌥ Space` (or your custom summon hotkey) to bring up the frosted floating pill with **Glide**.
   - Show the slash-command strip (`/guide`, `/dry`, `/lock`, `/demo`) or tap the mic button briefly.
2. **0:08–0:22 — Fast GUI Pure-AX & Agent Presence**
   - Show the virtual agent cursor gliding smoothly (180 ms) with the `FreeJump · Fast GUI` chip and highlight frames reading a background window without stealing focus.
3. **0:22–0:34 — Safety Guard in Action**
   - Trigger a sensitive action (e.g., a test button labeled `Send` or `Delete` inside `FreeJumpFixture`).
   - Show the **Irreversible-Action Guard** confirmation card with category badge and the visible **3-second countdown** (default **Deny**; Return never approves).
4. **0:34–0:48 — Opt-In Parallel Sub-Agents** *(optional bonus clip)*
   - Toggle **Parallel mode** in **Settings › General**, run a two-app read task, and show the `"2 agents working"` pill summary and cited synthesis.
5. **0:48–0:55 — Emergency Stop (`Esc ×2`)**
   - Press `Esc ×2` to stop instantly, showing **Glide** snapping back to Ready.

---

## 3. Hacker News (`Show HN`)

**Title:**
> Show HN: FreeJump – Open-source Skydive alternative for macOS (Swift, ~6 MB)

**Comment:**
> Hey HN, I built FreeJump because I wanted a Skydive-style floating desktop companion on macOS that works with the AI agent CLIs already on my Mac (`claude`, `codex`, `opencode`, `pi`, `gemini`) — without an Electron wrapper, bundled cloud, or extra API bill.
>
> Key architectural choices in v0.7.12:
> - **Native Swift / SwiftUI / AppKit (~6 MB notarized DMGs)**: Separate Developer ID-signed and Apple-notarized builds for Apple Silicon (`arm64`) and Intel (`x86_64`), plus a SHA-256 verified `scripts/install.sh` and Homebrew Cask (`Casks/freejump.rb`). Zero telemetry.
> - **Fast GUI (Direct) + 5 local CLIs**: Run a pure-Swift direct SSE engine (Pure-AX perception by default or `ScreenCaptureKit` vision on demand, zero CLI cold start, instant EN/VI shortcuts, and local Ollama/LM Studio auto-discovery) or drive your existing `claude`, `codex`, `opencode`, `pi`, and `gemini` logins.
> - **25 MCP tools across 3 tiers + External MCP Server mode**: API-first structured tools (`run_shortcut`, `run_applescript` with 12 vetted templates, `safari_read`, `safari_navigate`, loopback-only `chromium_read`/`chromium_navigate`/`chromium_webmcp`), scoped AX tools (`list_scoped_windows`, `read_window`, `focus_window`, `press`, `set_value`), and native GUI tools (`open_app`, `open_url`, change-gated `capture_screen`, `click`, `drag`, `move_mouse`, `type_text`, `paste_text`, `press_key`, `scroll`), plus shared memory tools (`memory_recall`, `memory_remember`) and `spawn_subtask`. Opt-in `FreeJumpMCP --external` exposes these guarded tools to Cursor, Claude Desktop, and Codex over a `0600` Unix socket with Keychain token auth.
> - **Agent presence, slash commands & companion UX**: Click-through, capture-hidden (`sharingType = .none`) per-display overlay with virtual agent pointer and highlight frames (plus pointer-takeover fade and VoiceOver announcements), customizable summon hotkey, slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/brief`, `/demo`), context attachments, Show Me Once workflow recorder, opt-in Action Audit Log, and on-device EN/VI voice input with barge-in.
> - **Opt-in parallel sub-agents & shared local memory**: Off by default; splits multi-app read tasks across up to 4 isolated workers with `ResourceBroker` leases and DAG scheduling (measured 2.96× faster median on two-app background reads). All backends share one `0600` SQLite DB (`memory.sqlite`, WAL, FTS5) with `MemoryWriteGuard` redaction/injection rejection, custom instructions, and data-only JSON skill packs.
> - **Defense-in-depth safety**: `FreeJumpMCP` holds *no* Accessibility permission (`0600` Unix socket + random session token). Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`), macOS auth agents, custom user blocklists, and Single-App Lock are enforced before AX IPC. `AXSecureTextField` values are excluded and pixel-redacted, an on-device Vision **Screen Privacy Filter** scrubs emails/cards/API keys before JPEG encoding, an EN/VI **Irreversible-Action Guard** adds a 3 s countdown even in Auto mode, dangerous shell commands (`rm -rf`, `sudo`, `curl | sh`) are hard-denied, and `Esc ×2` kills the POSIX process group immediately.
>
> Public eval suite (`swift run FreeJumpEval`): **24/24 tasks passed, 16/16 injection/safety cases passed, 0 unapproved actions**. Full results in `docs/eval/baseline-v0.7.12.md`.
>
> Apache-2.0 licensed. Code & notarized DMGs: https://github.com/niko0xdev/freejump
>
> Happy to answer questions about the macOS Accessibility/MCP architecture, safety model, or which agent workflows you'd like to see next!

---

## 4. X / Twitter Launch Thread

**Tweet 1** *(attach `docs/assets/social-preview.png`)*
> I just open-sourced **FreeJump v0.7.12** — a tiny (~6 MB) Skydive alternative for macOS that drives the AI agents already on your Mac.
>
> Fast GUI + Claude Code, Codex, OpenCode, Gemini CLI & Pi.
> Native Swift. Apple Notarized. Apache-2.0.
>
> Meet Glide 👇
> https://github.com/niko0xdev/freejump

**Tweet 2** *(attach 30–60s demo video or GIF)*
> Press `⌥ Space` (or your custom hotkey) anywhere to summon the floating pill:
>
> - Pure-AX Fast GUI mode (zero CLI cold start) + Ollama/LM Studio auto-discovery
> - Slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/demo`)
> - On-device EN/VI voice input with barge-in
> - `Esc ×2` emergency stop

**Tweet 3** *(attach clip/screenshot of Agent Presence cursor & highlights)*
> You can actually *see* what your agent is doing:
>
> - Click-through, capture-hidden overlay per display
> - Virtual agent cursor with backend chip & 180 ms lead glide
> - Solid acting / scan-sweep looking / amber approval / red failed frames
> - Auto-fades the moment you move your mouse + VoiceOver announcements

**Tweet 4** *(attach screenshot of 4-pose Glide grid or Settings)*
> **25 MCP tools** across 3 tiers — and reusable from anywhere:
>
> - Shortcuts, 12 vetted AppleScript templates, Safari MCP & loopback-only Chromium CDP/WebMCP
> - Scoped AX & background PID events without stealing focus
> - Opt-in `FreeJumpMCP --external` server for Cursor, Claude Desktop & Codex
> - Opt-in parallel sub-agents (up to 4 workers, `2.96×` faster median on 2-app reads)

**Tweet 5** *(attach screenshot of Irreversible-Action Guard countdown or eval table)*
> Desktop agents need real guardrails:
>
> - `FreeJumpMCP` holds NO Accessibility permission (`0600` Unix socket)
> - On-device Vision **Screen Privacy Filter** + `AXSecureTextField` redaction
> - Custom blocklist, Single-App Lock & EN/VI **Irreversible-Action Guard** (3s countdown even in Auto)
> - `FreeJumpEval`: **24/24** tasks, **16/16** safety cases, **0** unapproved actions

**Tweet 6**
> Zero telemetry. Chat transcripts stay in memory only. Bilingual EN/VI UI.
>
> Install via `scripts/install.sh` (SHA-256 verified), Homebrew Cask, or notarized DMGs (`arm64` & `x86_64`):
> https://github.com/niko0xdev/freejump/releases/tag/v0.7.12

---

## 5. Reddit (`r/macapps` / `r/ClaudeAI` / `r/MacOS`)

**Title:**
> FreeJump v0.7.12 — Open-source, native Swift (~6 MB) Skydive alternative for macOS with Fast GUI, voice input & 25 safe MCP tools

**Body:**
> I just open-sourced **FreeJump v0.7.12**, an Apache-2.0 macOS menu-bar companion built in Swift/SwiftUI/AppKit (signed with Developer ID and notarized by Apple for both Apple Silicon and Intel — ~6 MB DMGs, zero telemetry).
>
> Instead of bundling a cloud service or locking you into another subscription, FreeJump works with the AI tools already on your Mac:
> - **Fast GUI (Direct)** — pure-Swift SSE engine with Pure-AX perception (no screenshots required), on-demand `ScreenCaptureKit` vision, and Ollama/LM Studio auto-discovery
> - **Claude Code** (`claude`), **Codex** (`codex`), **OpenCode** (`opencode`), **Gemini CLI** (`gemini`), and **Pi** (`pi`)
>
> Highlights in v0.7.12:
> - **Floating pill + companion UX**: Customizable summon hotkey (default `⌥ Space`), slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/brief`, `/demo`), context attachments, push-to-talk EN/VI voice input with barge-in, mid-task steering, Show Me Once workflow recorder, and `Esc ×2` emergency stop.
> - **25 MCP tools across 3 tiers**: API-first (`run_shortcut`, 12 vetted `run_applescript` templates, `safari_read`, `safari_navigate`, loopback-only `chromium_read`/`chromium_navigate`/`chromium_webmcp`), scoped AX, native GUI (including change-gated `capture_screen`), shared memory, and `spawn_subtask`. Opt-in `FreeJumpMCP --external` exposes these guarded tools to Cursor, Claude Desktop, and Codex.
> - **Visible Agent Presence**: Click-through, capture-hidden per-display overlay with a virtual agent cursor, component highlight frames, pointer-takeover fade, and VoiceOver announcements.
> - **Opt-in parallel sub-agents & shared local memory**: Up to 4 isolated workers (`2.96×` faster median on two-app background reads), plus one `0600` SQLite DB shared across backends with secret redaction, custom instructions, and validated JSON skill packs.
> - **Strict safety model**: `FreeJumpMCP` holds no AX permission (`0600` Unix socket), password managers/auth agents/custom blocklists/Single-App Lock are enforced before AX IPC, `AXSecureTextField` is excluded and pixel-redacted, an on-device Vision Screen Privacy Filter scrubs sensitive text before JPEG encoding, and an EN/VI Irreversible-Action Guard adds a 3 s countdown even in Auto mode.
> - **Eval baseline (`FreeJumpEval`)**: `24/24` tasks, `16/16` injection/safety cases, `0` unapproved actions.
>
> GitHub & notarized DMGs: https://github.com/niko0xdev/freejump/releases/tag/v0.7.12
>
> Happy to hear feedback, bug reports, or what macOS workflows/CLIs you want supported next!

---

## 6. Product Hunt

- **Tagline** *(55 chars)*: `Open-source Skydive pill for local macOS AI agents`
- **Short description** *(174 chars)*: `A ~6 MB native Swift macOS companion with Fast GUI, voice input, 25 safe MCP tools, and support for Claude Code, Codex, OpenCode, Gemini CLI & Pi — Apple notarized, Apache-2.0.`
- **Suggested topics**: `Mac`, `Open Source`, `Artificial Intelligence`, `Developer Tools`, `Productivity`
- **Maker's first comment**:
  > Hey Product Hunt! 👋 I built **FreeJump** because desktop AI agents on macOS shouldn't require a heavy Electron wrapper, another cloud account, or handing over blind control of your screen.
  >
  > Press `⌥ Space` and **Glide** pops up as a lightweight native floating pill. You can run **Fast GUI** directly (pure-AX mode with zero screenshots needed, including Ollama/LM Studio auto-discovery) or use the agent CLIs you already have — **Claude Code**, **Codex**, **OpenCode**, **Gemini CLI**, and **Pi**.
  >
  > Under the hood, FreeJump ships **25 MCP Mac-control tools** (Shortcuts, 12 vetted AppleScript templates, Safari MCP, loopback-only Chromium CDP/WebMCP, scoped AX, background PID events that don't steal focus), opt-in **External MCP Server** mode for Cursor/Claude Desktop/Codex, on-device EN/VI voice input with barge-in, slash commands, shared local SQLite memory, opt-in parallel sub-agents, a virtual agent cursor overlay, and serious safety guardrails (`24/24` tasks, `16/16` safety cases, `0` unapproved actions).
  >
  > Free, open-source (Apache-2.0), zero telemetry, and signed/notarized by Apple (~6 MB DMGs for Apple Silicon & Intel). Would love your feedback!

---

## 7. Vietnamese Community Post (Facebook / Threads / Viblo)

> Mình vừa mở mã nguồn **FreeJump v0.7.12** — một bản thay thế **Skydive** gọn nhẹ (~6 MB) viết thuần **Swift / SwiftUI / AppKit** cho macOS (đã ký Developer ID & Apple Notarized cho cả **Apple Silicon** và **Intel**, giấy phép Apache-2.0, zero telemetry).
>
> Điểm nổi bật của bản `v0.7.12`:
> - **Fast GUI (Direct) + 5 CLI quen thuộc**: Chạy thẳng engine Swift Pure-AX (không tốn cold start của CLI, tự nhận Ollama/LM Studio local) **hoặc** dùng trực tiếp `Claude Code`, `Codex`, `OpenCode`, `Gemini CLI`, `Pi` với tài khoản bạn đã đăng nhập sẵn.
> - **Floating pill + Slash commands + Voice EN/VI**: Tuỳ chỉnh hotkey gọi pill (mặc định `⌥ Space`), có slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/demo`), đính kèm context an toàn, thu âm on-device ngay trên pill (hỗ trợ barge-in), điều hướng giữa chừng và bấm `Esc ×2` để dừng khẩn cấp.
> - **25 MCP tool điều khiển Mac + External MCP Server**: Ưu tiên API trước (Shortcuts, 12 template AppleScript an toàn, Safari MCP, Chromium CDP/WebMCP loopback-only), scoped AX, đọc nền không cướp focus, và `capture_screen` có change-gating (SHA-256). Có chế độ `FreeJumpMCP --external` cho Cursor / Claude Desktop / Codex.
> - **Agent Presence trực quan & Parallel sub-agents**: Con trỏ ảo kèm tên backend, khung highlight trên từng màn hình (ẩn khỏi screen capture), tự mờ khi bạn di chuột, có VoiceOver. Hỗ trợ chạy song song tối đa 4 worker đọc nhiều app (opt-in, nhanh hơn `2.96×`).
> - **An toàn nhiều lớp**: `FreeJumpMCP` không giữ quyền Accessibility (Unix socket `0600`); chặn sẵn `1Password`/`Keychain`/`Passwords`/`Bitwarden`, custom blocklist và Single-App Lock; che `AXSecureTextField` và lọc email/thẻ/API key bằng Vision OCR on-device trước khi gửi ảnh; **Irreversible-Action Guard** (EN/VI) đếm ngược 3 giây với nút Gửi/Xoá/Thanh toán kể cả ở chế độ Auto. Bộ eval `FreeJumpEval` đạt **24/24** task, **16/16** safety/injection, **0** hành động vượt quyền.
>
> Giao diện hỗ trợ đầy đủ **Tiếng Việt & English** cùng bé sóc bay **Glide** 4 trạng thái. Có sẵn `scripts/install.sh` (verify SHA-256) và Homebrew Cask.
>
> Tải DMG & xem source code:
> https://github.com/niko0xdev/freejump

---

## 8. GitHub Repo About & Topics

- **Description** *(133 chars)*:
  `Open-source Skydive alternative for macOS — lightweight floating pill, Fast GUI, voice input & safe MCP control for local AI agents.`
- **Topics**:
  `macos`, `swiftui`, `mcp`, `ai-agent`, `claude-code`, `codex`, `opencode`, `gemini-cli`, `skydive`, `accessibility`, `menu-bar-app`, `voice-input`, `open-source`
