# Changelog

All notable changes to **FreeJump** are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
