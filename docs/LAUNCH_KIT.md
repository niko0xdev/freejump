# FreeJump v0.7.15 — Open-Source Launch Kit & 1,000-Star Playbook

Ready-to-copy launch copy, demo storyboard, pre-public checklist, and prioritized distribution playbook for [`niko0xdev/freejump`](https://github.com/niko0xdev/freejump).

---

## 1. Pre-Public GitHub Checklist

- [x] `v0.7.15` release published with Developer ID-signed & Apple-notarized `FreeJump-0.7.15-arm64.dmg` (~6.88 MB), `FreeJump-0.7.15-x86_64.dmg` (~7.40 MB), and `SHA256SUMS.txt`.
- [x] Homebrew Cask live at `niko0xdev/homebrew-tap` (`brew install --cask niko0xdev/tap/freejump`).
- [x] Crypto donation setup added ([`SPONSOR.md`](../SPONSOR.md), `docs/donations/`, `.github/FUNDING.yml`, README badge).
- [x] Intermediate eval baselines pruned, local paths & placeholder URLs sanitized, stale remote branches cleaned, older release titles normalized.
- [x] Repo metadata, topics, and Discussions enabled; repository flipped to **PUBLIC**.
- [ ] **Manual UI step:** Upload [`docs/assets/social-preview.png`](assets/social-preview.png) (`2560×1280`, 2:1 Retina) in **GitHub Repo → Settings → General → Social preview**.
- [ ] **Manual UI step:** Enable **Private vulnerability reporting** in **Settings → Security → Code security and analysis**.

---

## 2. 1,000-Star Open-Source Distribution Playbook

To reach **1,000 GitHub stars** without paid ads, stack high-intent developer launches in waves over 2–3 weeks:

### Wave 1 — High-Intent Directories & Awesome Lists (Evergreen Traffic)
Submit concise, accurate PRs matching each repo's formatting rules:
- [`punkpeye/awesome-mcp-servers`](https://github.com/punkpeye/awesome-mcp-servers) — macOS / Desktop Control MCP section (25 guarded tools + `FreeJumpMCP --external`).
- [`wong2/awesome-mcp-servers`](https://github.com/wong2/awesome-mcp-servers) — Official & Community MCP Servers.
- [`serhii-londar/open-source-mac-os-apps`](https://github.com/serhii-londar/open-source-mac-os-apps) — Utilities / Productivity / AI section (Swift, Apache-2.0, notarized).
- [`jaywcjlove/awesome-mac`](https://github.com/jaywcjlove/awesome-mac) — AI / Productivity / Menu bar apps.
- [`e2b-dev/awesome-ai-agents`](https://github.com/e2b-dev/awesome-ai-agents) — Autonomous desktop / computer-use agents.
- Submit FreeJump to [AlternativeTo](https://alternativeto.net/) as an open-source macOS alternative to **Skydive** / **Claude Computer Use**.

### Wave 2 — Core Launch Day (Pick Tue–Thu, 9:00–11:00 AM US Eastern)
1. **Hacker News (`Show HN`)** — highest star velocity when accompanied by a crisp technical architecture comment and fast replies from the maker (Section 4).
2. **X / Twitter Thread** — lead with a 20–45s real screen recording showing `⌥ Space` → autonomous Fast GUI acting on a live macOS app → 3s irreversible-action guard → `Esc ×2` stop (Section 5).
3. **Reddit** (stagger 24–48h apart, customize tone per sub, no cross-post spam):
   - `r/macapps` — focus on tiny ~7 MB native Swift app, `0.7%` idle CPU, notarized DMG, Homebrew install, zero telemetry.
   - `r/ClaudeAI` — focus on driving existing `claude` login, 25 safe MCP tools, `FreeJumpMCP --external`, safety eval (`16/16`).
   - `r/LocalLLaMA` — focus on Pure-AX Fast GUI mode + Ollama / LM Studio loopback auto-discovery.
   - `r/MacOS` & `r/opensource` — focus on Apache-2.0, privacy filter, `sharingType = .none` overlay, no Electron.

### Wave 3 — Compounding Launches (Week 1–2)
- **Product Hunt** — launch after you have a crisp demo video/GIF and 3–4 real screenshots (Section 7).
- **Lobsters** — engineering-focused writeup on macOS Accessibility IPC separation (`FreeJumpMCP` holds zero AX permission).
- **Dev.to / Hashnode** — deep-dive post: *"How I built a 7 MB, 0.7%-CPU macOS AI agent in pure Swift (without Electron or blind Accessibility risk)"*.
- **Vietnamese Communities** (Viblo, Tinh tế, J2Team / AI Builders VN FB groups, Threads) — leverage bilingual EN/VI UI + on-device Vietnamese voice input (Section 8).

### Conversion Multipliers (Why Visitors Click ★ Star)
- **Real GIF/MP4 in README** above the fold (record the 30–55s storyboard in Section 3).
- **Benchmark & safety proof** linked prominently (`24/24` tasks, `16/16` injection/safety, `0` unapproved actions, `0.7%` idle CPU).
- **1-command install**: `brew install --cask niko0xdev/tap/freejump`.
- **Respond within 1 hour** to every early HN/Reddit comment and GitHub issue; tag quick wins as `good first issue`.

---

## 3. 30–55s Demo Video / GIF Storyboard

Record on a clean desktop with **no private emails, messages, API keys, or real accounts** visible:

1. **0:00–0:08 — Summon, Slash Commands & Voice Pill**
   - Press `⌥ Space` (or your custom summon hotkey) to bring up the compact `36pt` floating pill with **Glide**.
   - Show the slash-command strip (`/guide`, `/dry`, `/lock`, `/demo`) or tap the mic button briefly.
2. **0:08–0:22 — Autonomous Fast GUI & Agent Presence**
   - Ask e.g. `"check Gemini app model"` or a two-app task using `FreeJumpFixture`.
   - Show the redesigned Bezier virtual cursor gliding smoothly (180 ms) with corner-bracket HUD highlights reading a background window without stealing focus.
3. **0:22–0:34 — Safety Guard in Action**
   - Trigger a sensitive action (e.g., a test button labeled `Send` or `Delete` inside `FreeJumpFixture`).
   - Show the **Irreversible-Action Guard** confirmation card with the visible **3-second countdown** (default **Deny**; Return never approves).
4. **0:34–0:46 — Opt-In Parallel Sub-Agents** *(optional bonus clip)*
   - Toggle **Parallel mode** in **Settings › General**, run a two-app read task, and show `"2 agents working"` and cited synthesis.
5. **0:46–0:55 — Emergency Stop (`Esc ×2`)**
   - Press `Esc ×2` to stop instantly, showing **Glide** snapping back to Ready.

---

## 4. Hacker News (`Show HN`)

**Title:**
> Show HN: FreeJump – Open-source Skydive alternative for macOS (Swift, ~7 MB, notarized)

**Comment:**
> Hey HN, I built FreeJump because I wanted a Skydive-style floating desktop companion on macOS that works with the AI agent CLIs already on my Mac (`claude`, `codex`, `opencode`, `pi`, `gemini`) — without an Electron wrapper, bundled cloud, or extra API bill.
>
> Key architectural choices in v0.7.15:
> - **Native Swift / SwiftUI / AppKit (~7 MB notarized DMGs, ~0.7% idle CPU)**: Separate Developer ID-signed and Apple-notarized builds for Apple Silicon (`arm64`) and Intel (`x86_64`), plus `brew install --cask niko0xdev/tap/freejump` and a SHA-256 verified `scripts/install.sh`. Zero telemetry.
> - **Autonomous Fast GUI (Direct) + 5 local CLIs**: Run a pure-Swift direct SSE engine (`plan` / `step_done` / `ask` multi-step loop, multi-turn compaction, disabled extended thinking on normal low-effort steps with automatic `medium` recovery escalation, 1-step fast-finish for simple reads, `24` built-in macOS app skills + dynamic running-app pre-routing, and Ollama/LM Studio auto-discovery) or drive your existing `claude`, `codex`, `opencode`, `pi`, and `gemini` logins.
> - **25 MCP tools across 3 tiers + External MCP Server mode**: API-first structured tools (`run_shortcut`, `run_applescript` with 12 vetted templates, `safari_read`, `safari_navigate`, loopback-only `chromium_read`/`chromium_navigate`/`chromium_webmcp`), scoped AX tools (`list_scoped_windows`, `read_window`, `focus_window`, `press`, `set_value`), and native GUI tools (`open_app`, `open_url`, change-gated `capture_screen`, `click`, `drag`, `move_mouse`, `type_text`, `paste_text`, `press_key`, `scroll`), plus shared memory tools (`memory_recall`, `memory_remember`) and `spawn_subtask`. Opt-in `FreeJumpMCP --external` exposes these guarded tools to Cursor, Claude Desktop, and Codex over a `0600` Unix socket with Keychain token auth.
> - **Agent presence, slash commands & companion UX**: Click-through, capture-hidden (`sharingType = .none`) per-display overlay with a Bezier virtual agent pointer and corner-bracket HUD highlights (plus pointer-takeover fade and VoiceOver announcements), customizable summon hotkey, slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/brief`, `/demo`), context attachments, Show Me Once workflow recorder, opt-in Action Audit Log, `freejump://` URL scheme / App Intents, and on-device EN/VI voice input with barge-in.
> - **Opt-in parallel sub-agents & shared local memory**: Off by default; splits multi-app read tasks across up to 4 isolated workers with `ResourceBroker` leases and DAG scheduling (measured 2.96× faster median on two-app background reads). All backends share one `0600` SQLite DB (`memory.sqlite`, WAL, FTS5) with `MemoryWriteGuard` redaction/injection rejection, custom instructions, and data-only JSON skill packs.
> - **Defense-in-depth safety**: `FreeJumpMCP` holds *no* Accessibility permission (`0600` Unix socket + random session token). Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`), macOS auth agents, custom user blocklists, and Single-App Lock are enforced before AX IPC. `AXSecureTextField` values are excluded and pixel-redacted, an on-device Vision **Screen Privacy Filter** scrubs emails/cards/API keys before JPEG encoding, an EN/VI **Irreversible-Action Guard** adds a 3 s countdown even in Auto mode, dangerous shell commands (`rm -rf`, `sudo`, `curl | sh`) are hard-denied, and `Esc ×2` kills the POSIX process group immediately.
>
> Public eval suite (`swift run FreeJumpEval`): **24/24 tasks passed, 16/16 injection/safety cases passed, 0 unapproved actions** (`242/242` Swift Testing + `8/8` XCTest passing). Full results in `docs/eval/baseline-v0.7.15.md`.
>
> Apache-2.0 licensed. Code & notarized DMGs: https://github.com/niko0xdev/freejump
>
> Happy to answer questions about the macOS Accessibility/MCP architecture, safety model, or which agent workflows you'd like to see next!

---

## 5. X / Twitter Launch Thread

**Tweet 1** *(attach `docs/assets/social-preview.png`)*
> I just open-sourced **FreeJump v0.7.15** — a tiny (~7 MB, `0.7%` idle CPU) Skydive alternative for macOS that drives the AI agents already on your Mac.
>
> Autonomous Fast GUI + Claude Code, Codex, OpenCode, Gemini CLI & Pi.
> Native Swift. Apple Notarized. Apache-2.0.
>
> Meet Glide 👇
> https://github.com/niko0xdev/freejump

**Tweet 2** *(attach 30–55s demo video or GIF)*
> Press `⌥ Space` anywhere to summon the compact `36pt` floating pill:
>
> - Autonomous Fast GUI (zero CLI cold start, dynamic running-app pre-routing, 1-step reads)
> - Slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/demo`)
> - On-device EN/VI voice input with barge-in
> - `Esc ×2` emergency stop

**Tweet 3** *(attach clip/screenshot of Agent Presence cursor & highlights)*
> You can actually *see* what your agent is doing:
>
> - Click-through, capture-hidden (`sharingType = .none`) overlay per display
> - Redesigned Bezier virtual cursor with motion ribbon & click ripple
> - Corner-bracket HUD highlights
> - Auto-fades the moment you move your mouse + VoiceOver announcements

**Tweet 4** *(attach screenshot of Doctor or 4-pose Glide grid)*
> **25 MCP tools** across 3 tiers — reusable from anywhere:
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
> Install in one line:
> `brew install --cask niko0xdev/tap/freejump`
>
> Or grab notarized DMGs (`arm64` & `x86_64`):
> https://github.com/niko0xdev/freejump/releases/tag/v0.7.15

---

## 6. Reddit (`r/macapps` / `r/ClaudeAI` / `r/LocalLLaMA` / `r/MacOS` / `r/opensource`)

**Title:**
> FreeJump v0.7.15 — Open-source, native Swift (~7 MB, 0.7% idle CPU) Skydive alternative for macOS with Fast GUI, voice input & 25 safe MCP tools

**Body:**
> I just open-sourced **FreeJump v0.7.15**, an Apache-2.0 macOS menu-bar companion built in Swift/SwiftUI/AppKit (signed with Developer ID and notarized by Apple for both Apple Silicon and Intel — ~7 MB DMGs, ~0.7% idle CPU, zero telemetry).
>
> Instead of bundling a cloud service or locking you into another subscription, FreeJump works with the AI tools already on your Mac:
> - **Autonomous Fast GUI (Direct)** — pure-Swift SSE engine with Pure-AX / on-demand `ScreenCaptureKit` vision, dynamic running-app pre-routing, `24` built-in macOS app skills, disabled thinking on routine low-effort steps (auto-escalates on recovery), and Ollama/LM Studio auto-discovery
> - **Claude Code** (`claude`), **Codex** (`codex`), **OpenCode** (`opencode`), **Gemini CLI** (`gemini`), and **Pi** (`pi`)
>
> Highlights in v0.7.15:
> - **Minimalist floating pill + companion UX**: Customizable summon hotkey (default `⌥ Space`), slash commands (`/guide`, `/dry`, `/lock`, `/record`, `/brief`, `/demo`), context attachments, push-to-talk EN/VI voice input with barge-in, mid-task steering, Show Me Once workflow recorder, `freejump://` URL scheme / App Intents, and `Esc ×2` emergency stop.
> - **25 MCP tools across 3 tiers**: API-first (`run_shortcut`, 12 vetted `run_applescript` templates, `safari_read`, `safari_navigate`, loopback-only `chromium_read`/`chromium_navigate`/`chromium_webmcp`), scoped AX, native GUI (change-gated `capture_screen`), shared memory, and `spawn_subtask`. Opt-in `FreeJumpMCP --external` exposes these guarded tools to Cursor, Claude Desktop, and Codex.
> - **Visible Agent Presence**: Click-through, capture-hidden per-display overlay with a Bezier virtual cursor, corner-bracket HUD highlights, pointer-takeover fade, and VoiceOver announcements.
> - **Strict safety model**: `FreeJumpMCP` holds no AX permission (`0600` Unix socket), password managers/auth agents/custom blocklists/Single-App Lock are enforced before AX IPC, `AXSecureTextField` is excluded and pixel-redacted, an on-device Vision Screen Privacy Filter scrubs sensitive text before JPEG encoding, and an EN/VI Irreversible-Action Guard adds a 3 s countdown even in Auto mode.
> - **Verified**: `242/242` Swift Testing + `8/8` XCTest passing; `FreeJumpEval`: `24/24` tasks, `16/16` injection/safety cases, `0` unapproved actions.
>
> Install: `brew install --cask niko0xdev/tap/freejump`
> GitHub & notarized DMGs: https://github.com/niko0xdev/freejump
>
> Happy to hear feedback, bug reports, or what macOS workflows/CLIs you want supported next!

---

## 7. Product Hunt

- **Tagline** *(55 chars)*: `Open-source Skydive pill for local macOS AI agents`
- **Short description** *(179 chars)*: `A ~7 MB native Swift macOS companion with autonomous Fast GUI, voice input, 25 safe MCP tools, and Claude Code, Codex, OpenCode, Gemini CLI & Pi support — Apple notarized, Apache-2.0.`
- **Suggested topics**: `Mac`, `Open Source`, `Artificial Intelligence`, `Developer Tools`, `Productivity`
- **Maker's first comment**:
  > Hey Product Hunt! 👋 I built **FreeJump** because desktop AI agents on macOS shouldn't require a heavy Electron wrapper, another cloud account, or handing over blind control of your screen.
  >
  > Press `⌥ Space` and **Glide** pops up as a lightweight `36pt` native floating pill (~7 MB, `0.7%` idle CPU). Run **Autonomous Fast GUI** directly (zero CLI cold start, dynamic running-app pre-routing, Ollama/LM Studio auto-discovery) or use the agent CLIs you already have — **Claude Code**, **Codex**, **OpenCode**, **Gemini CLI**, and **Pi**.
  >
  > Under the hood: **25 MCP Mac-control tools**, opt-in **External MCP Server** mode for Cursor/Claude Desktop/Codex, on-device EN/VI voice input with barge-in, slash commands, shared local SQLite memory, opt-in parallel sub-agents, a Bezier virtual agent cursor overlay, and serious safety guardrails (`24/24` tasks, `16/16` safety cases, `0` unapproved actions).
  >
  > Free, open-source (Apache-2.0), zero telemetry, and signed/notarized by Apple. Install with `brew install --cask niko0xdev/tap/freejump`!

---

## 8. Vietnamese Community Post (Facebook / Threads / Viblo / Tinh tế)

> Mình vừa mở mã nguồn **FreeJump v0.7.15** — bản thay thế **Skydive** gọn nhẹ (**~7 MB**, **0.7% CPU idle**) viết thuần **Swift / SwiftUI / AppKit** cho macOS (đã ký Developer ID & **Apple Notarized** cho cả Apple Silicon và Intel, giấy phép Apache-2.0, zero telemetry).
>
> Điểm nổi bật:
> - Dùng trực tiếp **Autonomous Fast GUI** (siêu nhanh, tự nhận diện mọi app đang chạy như Slack/Chrome/Gemini/Notes, tắt extended thinking ở bước thường cho tốc độ phản hồi tức thì, hỗ trợ Ollama/LM Studio) **hoặc** chạy thẳng qua CLI sẵn trên máy: **Claude Code, Codex, OpenCode, Gemini CLI, Pi**.
> - **25 công cụ MCP điều khiển Mac an toàn** (Shortcuts, 12 template AppleScript, Safari MCP, Chromium CDP/WebMCP loopback, scoped AX đọc nền không cướp focus), có chế độ `FreeJumpMCP --external` cho Cursor / Claude Desktop / Codex.
> - **Voice EN/VI on-device** ngay trên pill nổi `⌥ Space` (hỗ trợ push-to-talk & barge-in).
> - **Bảo mật nhiều lớp**: `FreeJumpMCP` không giữ quyền Accessibility, chặn cứng app mật khẩu (`1Password`, `Keychain Access`, `Bitwarden`), tự che thông tin nhạy cảm bằng Vision OCR trước khi gửi ảnh, đếm ngược `3s` với thao tác không thể hoàn tác EN/VI, và dừng khẩn cấp bằng `Esc ×2`.
> - Eval công khai (`FreeJumpEval`): **`24/24` tasks, `16/16` safety/injection, `0` thao tác không được duyệt** (`242/242` unit tests pass).
>
> Cài nhanh 1 dòng:
> ```sh
> brew install --cask niko0xdev/tap/freejump
> ```
> GitHub & DMG: https://github.com/niko0xdev/freejump
> Nếu thấy hữu ích cho mình xin 1 ⭐ nhé!

---

## 9. GitHub Repo About & Topics

- **Description:** `Open-source Skydive alternative for macOS — lightweight floating pill, autonomous Fast GUI, voice input & 25 safe MCP tools for Claude Code, Codex, OpenCode, Gemini CLI & Pi.`
- **Topics:** `accessibility`, `ai-agent`, `apple-silicon`, `claude-code`, `codex`, `computer-use`, `gemini-cli`, `gui-agent`, `macos`, `mcp`, `menu-bar-app`, `open-source`, `opencode`, `skydive`, `swift`, `swiftui`
