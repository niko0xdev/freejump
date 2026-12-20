# Security Policy

## Supported Versions

FreeJump v0.4.x is the active open-source branch.

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Instead, report security issues privately using GitHub Security Advisories:
https://github.com/niko0xdev/freejump/security/advisories/new

Include:
- Affected commit SHA or release version
- macOS version and agent CLI version (if applicable)
- Minimal reproduction steps using synthetic data only (never include real API keys, tokens, or private documents)

## Security Architecture Highlights

- Router credentials are stored in macOS Keychain under `io.github.niko0xdev.freejump.router`.
- Plain HTTP is rejected for all non-loopback hosts.
- `FreeJumpMCP` holds no Accessibility permission and communicates with `FreeJump.app` over a `0600` Unix domain socket authenticated by a random per-session token.
- Secure text fields (`AXSecureTextField`) are never read or written.
- Every mutating Mac tool call requires an explicit, one-use native confirmation bound to exact call arguments and session generation; Return/Send never approves an action.
- Bidirectional override and control characters are rejected by `MacToolContractValidator` to prevent spoofed confirmation cards.
