# FreeJump Project Rules

## Release Conventions
- **Patch-only version bumps by default**: When preparing a new release, increment only the **patch** version number (e.g., `0.7.1` -> `0.7.2`) unless the user explicitly asks for a minor or major version bump. Always keep `CFBundleShortVersionString`, `CFBundleVersion` (+1), `RouterSettings.swift`, `FreeJumpMCP/main.swift`, `FastGUIBackend.swift` User-Agent, `README.md`, and `CHANGELOG.md` in sync.
- **Version-only release title**: Keep GitHub Release titles clean and minimal — use **only the version number** as the title (e.g., `v0.7.2`), with no app name prefix or tagline/subtitle. Put the summary of changes in the release notes body.
