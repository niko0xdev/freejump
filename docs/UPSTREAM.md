# Upstream and clean import

FreeJump is a standalone private macOS application. The destination was an owner-created seed repository; it does not include the source project's Git history. We use Freefall's MIT-licensed deterministic SwiftUI search-fixture model as an adapted test reference, not its full desktop runtime.

- Upstream: https://github.com/walidboulanouar/freefall
- Reviewed/imported source revision: 67d375713405aab12cea4bc5eadab121d822af71
- Source for the fixture pattern: app/Sources/FixtureApp/main.swift
- Attribution: ThirdParty/Freefall-MIT.txt preserves the upstream MIT copyright and license; the existing top-level repository license is unchanged.
- Excluded: original product marks and icons, realtime voice, ScreenCaptureKit, global pointer/keyboard input, Python brain, upstream CLI/MCP, application updates, release workflows and signing identities.
- Claude Code is the user's existing installation and is not redistributed or packaged.
