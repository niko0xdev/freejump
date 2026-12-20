<p align="center">
  <img src="docs/assets/freejump-icon.png" width="96" height="96" alt="FreeJump Glide icon" />
</p>

<h1 align="center">FreeJump</h1>

<p align="center">
  Open-source macOS menu-bar companion for local AI coding agents, featuring <strong>Glide</strong> the flying squirrel.
</p>

<p align="center">
  <img src="docs/assets/mascot-ready.png" width="72" alt="Glide Ready" />
  <img src="docs/assets/mascot-working.png" width="72" alt="Glide Working" />
  <img src="docs/assets/mascot-waiting.png" width="72" alt="Glide Waiting for you" />
  <img src="docs/assets/mascot-done.png" width="72" alt="Glide Done" />
</p>

FreeJump is inspired by [Freefall](https://github.com/walidboulanouar/freefall) (MIT).

Instead of bundling a model brain, FreeJump drives the agent CLIs already installed on your Mac and routes them to your own Anthropic- or OpenAI-compatible router. Agents keep their native tools scoped to the workspace folder you choose, and can observe or act on explicitly scoped macOS windows through FreeJump's MCP server — always behind a native, one-use user confirmation.

## Supported Agent CLIs

| Agent | CLI | Protocols | MCP Mac Control |
| --- | --- | --- | --- |
| Claude Code | `claude` | Anthropic Messages | Yes |
| Codex | `codex` | OpenAI Responses, OpenAI Chat Completions | Yes |
| OpenCode | `opencode` | Anthropic Messages, OpenAI Chat Completions, OpenAI Responses | Yes |
| Pi | `pi` | Anthropic Messages, OpenAI Chat Completions, OpenAI Responses | No (disabled in UI) |

FreeJump isolates each CLI session inside a temporary per-session config/home directory so your global CLI configs (`~/.codex/config.toml`, OpenCode config, etc.) and history are never modified.

## Router Profiles

Configure one or more router profiles in **Router profiles** (gear icon):

- **Protocols**: Anthropic Messages, OpenAI Chat Completions, OpenAI Responses
- **URL rules**: `https://` for any host; `http://` is permitted **only** for loopback hosts (`127.0.0.1`, `localhost`, `::1`). Userinfo, query strings, and fragments are rejected.
- **Auth modes**: `None`, `Bearer`, or `x-api-key`. Tokens are stored exclusively in macOS Keychain under `io.github.niko0xdev.freejump.router`, keyed by profile UUID.
- **Compatibility**: Incompatible agent + protocol combinations are blocked before sending.
- **Permission mode**: `read-only`, `ask` (default), or `auto`, mapped to each CLI's native flags.

## Mac Control & Safety Model

- Mac control is exposed to compatible agents through the bundled `FreeJumpMCP` stdio helper executable.
- `FreeJumpMCP` holds **no Accessibility permission** of its own; it forwards calls over a per-session Unix domain socket (`0600`) authenticated with a random token.
- Strict JSON Schemas live in [`contracts/`](contracts/):
  - Read tools: `list_scoped_windows`, `read_window`
  - Mutating tools: `focus_window`, `press`, `set_value`
- Secure text fields (`AXSecureTextField`) are never read or written.
- Every mutating call blocks on a native confirmation card showing the app, window, element role/label, operation, and exact text. **Default is Deny**; pressing Return or the Send shortcut never confirms a Mac action.
- Executed actions are verified by Accessibility read-back and reported honestly as `verified`, `refused`, or `uncertain` (with no automatic retries).
- **Stop** terminates the agent's entire POSIX process group (`SIGTERM` → `SIGKILL`), invalidates pending approvals, closes the MCP bridge socket, and ignores late events.

## Privacy: What Leaves the Machine

- Only the prompt you submit, the workspace context the agent's native tools read, and (when you explicitly grant a window scope and the agent calls `read_window`) bounded non-secure AX snapshots are sent to the router endpoint you configured.
- FreeJump sends zero telemetry, has no built-in cloud service, and never writes prompts, secrets, or document contents to logs or exported diagnostics.
- Transcripts live in memory only and are discarded on **New chat** or quit.

## Requirements

- macOS 14.0 (Sonoma) or later
- Swift 5.10+ / Xcode Command Line Tools
- At least one supported agent CLI installed locally (optional for building and running unit tests)

## Build, Test, and Run

```sh
# Build all targets (FreeJump, FreeJumpMCP, FreeJumpFixture)
swift build

# Run the unit test suite (no real CLI or Accessibility permission required)
swift test

# Run optional local loopback compatibility probes against installed CLIs
python3 Tests/Fixtures/claude_loopback_probe.py
python3 Tests/Fixtures/codex_loopback_probe.py
python3 Tests/Fixtures/opencode_loopback_probe.py

# Build an ad-hoc-signed local FreeJump.app bundle (includes FreeJumpMCP)
mkdir -p dist
sh scripts/bundle.sh dist
open dist/FreeJump.app
```

### Signed & Notarized DMG Releases

Official GitHub Releases ship a macOS Apple Silicon (`arm64`) `.dmg` signed with **Developer ID Application** (Hardened Runtime) and notarized by Apple:

```sh
# Build, sign, notarize, and verify a release DMG locally
FREEJUMP_NOTARY_PROFILE=freejump-notary sh scripts/release-dmg.sh dist
shasum -a 256 -c dist/SHA256SUMS.txt
```

Open-source builds created without a Developer ID identity can pass `--allow-adhoc` to produce a local unnotarized preview DMG. On first open of an ad-hoc build, right-click `FreeJump.app` → **Open**, or allow it in **System Settings → Privacy & Security**.

### Accessibility Permission

FreeJump never prompts for Accessibility automatically. To enable Mac window control, grant Accessibility permission to `FreeJump.app` in **System Settings → Privacy & Security → Accessibility**.

## Localisation

FreeJump defaults to English (`en`) and ships a Vietnamese (`vi`) String Catalog at `Sources/FreeJumpApp/Resources/Localizable.xcstrings`.

To preview a specific language:

```sh
open -a dist/FreeJump.app --args -AppleLanguages "(en)"
open -a dist/FreeJump.app --args -AppleLanguages "(vi)"
```

## Contributing & Security

- See [CONTRIBUTING.md](CONTRIBUTING.md) for development workflow and PR expectations.
- See [SECURITY.md](SECURITY.md) to report vulnerabilities privately.
- See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) for community standards.
- See [docs/UPSTREAM.md](docs/UPSTREAM.md) for attribution and licence details.
- See [docs/acceptance.md](docs/acceptance.md) for the v0.4 acceptance record.

## Licence

FreeJump is licensed under the [Apache License 2.0](LICENSE). Upstream Freefall-derived portions remain under the MIT License in [ThirdParty/Freefall-MIT.txt](ThirdParty/Freefall-MIT.txt).
