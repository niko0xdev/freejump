# FreeJump v0.5.1 — Open-Source Launch Kit

Ready-to-copy launch copy and checklist for taking [`niko0xdev/freejump`](https://github.com/niko0xdev/freejump) public.

---

## 1. Pre-Public GitHub Checklist

- [ ] Upload `docs/assets/social-preview.png` (`1280×640`) in **GitHub Repo → Settings → General → Social preview**.
- [ ] Verify release [`v0.5.1`](https://github.com/niko0xdev/freejump/releases/tag/v0.5.1) contains `FreeJump-0.5.1-arm64.dmg`, `FreeJump-0.5.1-x86_64.dmg` (both notarized), and `SHA256SUMS.txt`.
- [ ] Enable **Private vulnerability reporting** in **Settings → Security → Code security and analysis**.
- [ ] *(Optional)* Enable **Discussions** for Q&A and agent compatibility feedback.
- [ ] Check `git status` is clean, no private files or credentials exist in history.
- [ ] Flip visibility in **Settings → General → Danger Zone → Change repository visibility → Make public**.

---

## 2. Hacker News (`Show HN`)

**Title:**
> Show HN: FreeJump – Open-source Skydive alternative for macOS driving your local AI CLIs

**Comment:**
> Hey HN, I built FreeJump because I wanted a Skydive-style floating desktop companion on macOS that works with the agent CLIs I'm already paying for (`claude`, `codex`, `opencode`, `pi`) — without an Electron wrapper, bundled cloud, or extra API bill.
>
> A few design choices that shaped v0.4:
> - **Native Swift/AppKit (`~2.9 MB` DMG)**, signed with Developer ID and notarized by Apple.
> - **Minimal `320×40` floating pill**: `⌥ Space` via Carbon hotkey (no Input Monitoring needed), draggable anywhere, auto-wrapping input, inline Markdown/tool status while running, and a quiet result whisper that dims after 30 s and hides after 2 min.
> - **Lean CLI invocations**: By default FreeJump runs your CLI's existing login with `--safe-mode`, `--disable-slash-commands`, `--effort low`, and thinking disabled for snappy desktop tasks. In my local benchmark against a heavy `~/.claude` setup, `system.init` dropped from 1.61 s to 0.36 s and input tokens from 26.7k to 3.3k.
> - **Safe Mac control**: `FreeJumpMCP` is a separate stdio helper with *no* Accessibility permission. It talks to `FreeJump.app` over a `0600` Unix socket with a random per-session token. Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`) are blocked, `AXSecureTextField` is excluded, every mutating action requires a native one-use confirmation (Return never approves), and Stop kills the whole POSIX process group.
>
> Apache-2.0 licensed, zero telemetry, in-memory transcripts only. Code + notarized Apple Silicon DMG: https://github.com/niko0xdev/freejump
>
> Happy to answer questions or hear which agent CLI / workflow you'd want supported next!

---

## 3. X / Twitter Launch Thread

**Tweet 1** *(attach `docs/assets/social-preview.png`)*
> I open-sourced **FreeJump** — a tiny (~2.9 MB) Skydive alternative for macOS that drives the AI agent CLIs already on your Mac (`Claude Code`, `Codex`, `OpenCode`, `Pi`).
>
> Native Swift. Apple Notarized. Apache-2.0.
>
> Meet Glide 👇
> https://github.com/niko0xdev/freejump

**Tweet 2** *(attach screenshot/clip of the `320×40` floating pill)*
> Press `⌥ Space` to summon the `320×40` floating pill anywhere.
>
> - Auto-wrapping input
> - Inline Markdown & live tool line while running
> - Quiet result whisper that fades after 30s and hides after 2m
> - No extra API keys or router setup required

**Tweet 3** *(attach 4-pose Glide grid from `docs/assets/`)*
> Speed matters on desktop.
>
> FreeJump launches Claude Code in lean mode (skipping heavy plugins/hooks/skills for desktop tasks) and keeps `FreeJumpMCP` warm between turns:
> - `system.init`: 1.61s → 0.36s
> - Input tokens: 26,772 → 3,318
> - Batched AX reads (1 Mach IPC instead of 6/node)

**Tweet 4**
> Safety model:
> - `FreeJumpMCP` holds NO Accessibility permission (`0600` Unix socket)
> - 1Password / Keychain / Passwords / Bitwarden always blocked
> - `AXSecureTextField` never read or written
> - Every click/type waits for one-use native approval (Return never approves)
>
> Download v0.4.0 DMG: https://github.com/niko0xdev/freejump/releases/tag/v0.4.0

---

## 4. Reddit (`r/macapps` / `r/ClaudeAI`)

**Title:**
> FreeJump v0.4.0 — Open-source, native macOS (~2.9 MB) Skydive alternative for Claude Code, Codex, OpenCode & Pi

**Body:**
> I just shipped **v0.4.0** of FreeJump, an open-source (Apache-2.0) macOS menu-bar companion built in Swift/SwiftUI/AppKit and notarized by Apple.
>
> Instead of bundling a cloud service or asking for another API key, FreeJump runs the agent CLIs you already installed and logged into:
> - **Claude Code** (`claude`) — lean fast desktop mode, MCP Mac control
> - **Codex** (`codex`) — low reasoning effort, MCP Mac control
> - **OpenCode** (`opencode`) — MCP Mac control
> - **Pi** (`pi`) — chat mode (MCP disabled in UI)
>
> Highlights:
> - Minimal `320×40` floating pill (`⌥ Space`, draggable, auto-wrapping, Markdown streaming)
> - **Glide**, a flying-squirrel mascot reflecting Ready / Working / Waiting / Done
> - Drag-and-drop macOS permission helper for Accessibility
> - Safe MCP Mac control (`FreeJumpMCP` holds no AX permission, `AXSecureTextField` excluded, password managers blocked, one-use confirmation where Return never approves)
> - Bilingual UI (English & Vietnamese), zero telemetry, in-memory transcripts only
>
> GitHub & notarized Apple Silicon DMG: https://github.com/niko0xdev/freejump/releases/tag/v0.4.0

---

## 5. Product Hunt

- **Tagline** *(58 chars)*: `Open-source Skydive pill for your local macOS AI CLIs`
- **Short description**: `A ~2.9 MB native macOS menu-bar companion that drives Claude Code, Codex, OpenCode, and Pi with safe, confirmation-gated Mac control and zero telemetry.`

---

## 6. Vietnamese Community Post (Facebook / Threads / Viblo)

> Mình vừa mở mã nguồn **FreeJump v0.4.0** — một bản thay thế **Skydive** gọn nhẹ (~2.9 MB) viết thuần **Swift / AppKit** cho macOS Apple Silicon (đã ký Developer ID & Apple Notarized, giấy phép Apache-2.0).
>
> Điểm khác biệt:
> - **Dùng thẳng CLI đã cài & đăng nhập sẵn** (`Claude Code`, `Codex`, `OpenCode`, `Pi`) — không cần cấu hình thêm router hay trả tiền 2 lần.
> - **Floating pill `320×40` kiểu Skydive**: `⌥ Space` gọi mọi lúc, kéo đi bất kỳ đâu, tự xuống dòng khi gõ dài, stream Markdown gọn, kết quả xong tự dịu sau 30s và ẩn sau 2 phút.
> - **Tốc độ nhanh**: tối ưu flag gọn cho Claude Code (`init` giảm từ `1.61s` → `0.36s`, token giảm ~87%) + giữ MCP warm giữa các lượt.
> - **An toàn mặc định**: `FreeJumpMCP` không giữ quyền Accessibility, chặn sẵn `1Password`/`Keychain`/`Passwords`/`Bitwarden`, mọi thao tác click/gõ đều chờ bạn bấm xác nhận một lần (phím Return không bao giờ duyệt).
> - Có sẵn giao diện **Tiếng Việt & English** cùng bé sóc bay **Glide** 4 trạng thái.
>
> Tải DMG & xem source: https://github.com/niko0xdev/freejump
