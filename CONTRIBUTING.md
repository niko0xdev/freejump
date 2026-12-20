# Contributing to FreeJump

Thank you for your interest in contributing to FreeJump!

## Development Setup

Requirements:
- macOS 14.0 or later
- Swift 5.10+ (Xcode or Command Line Tools)
- Python 3 (optional, for loopback CLI probes)

Build and test:

```sh
swift build
swift test
```

You can also run targeted test suites:

```sh
swift test --filter TurnCoordinator
swift test --filter RouterProfile
swift test --filter AgentBackend
swift test --filter MacToolContract
swift test --filter Approval
```

## Principles

1. **Safety first**: Never execute a mutating Mac action without a native, one-use user confirmation. Never allow model output to mint approval.
2. **Honesty**: Report ambiguous outcomes as `uncertain`, never as success. Do not automatically retry mutating actions.
3. **Privacy**: Never include API keys, prompts, or document contents in logs, diagnostics, fixtures, or commits.
4. **Loopback fixtures**: Automated tests must use synthetic data and loopback fixtures, never live external APIs or real credentials.
5. **Localisation**: Add new user-facing strings to `Sources/FreeJumpApp/Resources/Localizable.xcstrings` with both English (`en`) and Vietnamese (`vi`) entries.

## Pull Requests

- Keep PRs focused and small.
- Describe what changed, which commands you ran, and their exit statuses.
- Ensure `swift build`, `swift test`, and `sh scripts/bundle.sh "$(mktemp -d)"` succeed on macOS.
- Follow the [Code of Conduct](CODE_OF_CONDUCT.md).
