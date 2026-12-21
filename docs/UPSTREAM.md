# Upstream Attribution

FreeJump is an independent open-source macOS app licensed under the Apache License 2.0 (see [LICENSE](../LICENSE)).

## Freefall (MIT)

FreeJump takes inspiration from and adapts specific test-fixture patterns from [Freefall](https://github.com/walidboulanouar/freefall) (MIT License):

- `Sources/FreeJumpFixture/main.swift` adapts the deterministic search/check fixture model and accessible query/result controls from Freefall's `FixtureApp`.
- The full Freefall MIT license notice is preserved in [ThirdParty/Freefall-MIT.txt](../ThirdParty/Freefall-MIT.txt) and bundled inside `FreeJump.app/Contents/Resources/Freefall-MIT.txt`.

FreeJump does not vendor Freefall's model runtime, voice stack, or screen capture engine. FreeJump's voice input (see [VOICE.md](VOICE.md)) follows ideas from Freefall's push to talk, written fresh in Swift.
