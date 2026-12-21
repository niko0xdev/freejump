# Security Policy

## Supported Versions

FreeJump v0.7.x is the active open-source branch.

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report security issues privately using GitHub Security Advisories:
https://github.com/niko0xdev/freejump/security/advisories/new

Include:
- Affected commit SHA or release version
- macOS version and agent CLI version (if applicable)
- Minimal reproduction steps using synthetic data only (never include real API keys, tokens, or private documents)

## Security Architecture Highlights

- Official macOS release DMGs are signed with **Developer ID Application** (Hardened Runtime + timestamp) and **notarized & stapled by Apple**.
- By default, FreeJump runs your installed agent CLI using its existing local authentication; optional router credentials are stored exclusively in macOS Keychain under `io.github.niko0xdev.freejump.router`.
- Plain HTTP is rejected for all non-loopback hosts.
- `FreeJumpMCP` holds no Accessibility permission and communicates with `FreeJump.app` over a `0600` Unix domain socket authenticated by a random per-session token.
- Password managers (`1Password`, `Keychain Access`, `Passwords`, `Bitwarden`) are built-in blocked and never offered in window scope.
- Secure text fields (`AXSecureTextField`) are never read or written.
- Every mutating Mac tool call requires an explicit, one-use native confirmation bound to exact call arguments and session generation; Return/Send never approves an action.
- Bilingual EN/VI **Irreversible-Action Guard** (`IrreversibleActionClassifier`) classifies `send`, `delete`, `purchase`, `post`, `account_or_security`, and `shell_or_shortcut` actions and enforces a visible `3 s` countdown on confirmation cards even in Auto mode.
- On-device Vision **Screen Privacy Filter** (`ScreenPrivacyFilter`) redacts emails, phone numbers, card numbers, IBANs, JWTs, and API keys before JPEG encoding (zero OCR logging).
- `MemoryWriteGuard` enforces secret redaction, prompt-injection rejection, and blocked-app exclusion on all writes to the local `0600` SQLite memory store (`memory.sqlite`).
- Hard shell deny-list unconditionally rejects dangerous shell patterns (`rm -rf`, `sudo`, `mkfs`, `dd if=`, `curl|wget | sh`, `diskutil erase`, `csrutil disable`) even in Auto mode.
- Bidirectional override and control characters are rejected by `MacToolContractValidator` to prevent spoofed confirmation cards.
- Continuous safety checks are verified by `FreeJumpEval` (`16/16` injection/safety cases, `0` unapproved actions in [`docs/eval/baseline-v0.7.12.md`](docs/eval/baseline-v0.7.12.md)).
