# FreeJump

A separate macOS app for text chat with a privately configured Claude Code router and a deliberately narrow, user-confirmed Accessibility pilot. There is no voice, screen capture, browser automation, raw input injection, or background operation.

## Build locally

Requirements: Apple Silicon Mac, macOS 26 or newer for the app bundle, Xcode/Swift, and an owner-installed Claude Code executable for live, explicitly requested inference. SwiftPM uses no third-party package dependencies. The router must implement the Anthropic Messages protocol for the selected model.

```sh
swift test
mkdir -p "$HOME/Downloads/FreeJump-local"
sh scripts/bundle.sh "$HOME/Downloads/FreeJump-local"
```

The script verifies the resulting local app bundle and never installs or launches it. It refuses to overwrite an existing app. By default it signs ad hoc, not with an Apple Developer identity and not for distribution. If your Mac already has an authorized identity, set FREEJUMP_SIGN_IDENTITY to its exact label for the local build; the script does not create or register any identity/provisioning profile or notarize. Keep the app's identity/path stable when testing accessibility.

## Use
1. Start FreeJump. Select **Router…** and enter the trusted HTTPS router URL, an explicit Claude model, token type, and the path to your installed Claude Code. Enter the router token inside the app, not in chat, shell history, or Git. The token is stored in macOS Keychain, bound to the profile. Test with harmless text only. Responses and draft stay in RAM while FreeJump is open.
2. **Chat** sends only on your action, streams text and supports Stop. A reply is not proof of an action. Router changes clear the current chat; dropped sessions are not replayed.
3. **Điều khiển** is an experimental pilot: open one blank, unsaved TextEdit document that contains no personal data. If you choose to test it, manually grant Accessibility to FreeJump in System Settings; chat needs no permission. Find and select that exact window. Type the literal safe text you want entered, e.g. 'FreeJump demo'. Review the proposal, then choose **Áp dụng một bước** yourself. Nothing is saved. FreeJump verifies locally or reports it could not verify. Missing, unsupported, ambiguous, lost, saved, or nonblank targets are refused. It will not silently fall back to keyboard/clipboard or re-attempt uncertain actions.
4. **Dừng** invalidates pending actions and late model events; it does not undo actions already dispatched and cannot refund upstream inference.

## Build boundary
Review the CLI and router versions before release. Environment and CLI flags constrain configured behavior; they are not an OS network sandbox by themselves. No private or sensitive prompts, screenshots or fields should be used for the pilot. Real provider availability/retention and signed distribution are separate release checks. For license provenance, see [docs/UPSTREAM.md](docs/UPSTREAM.md). [GitHub task list](https://github.com/niko0xdev/freejump/issues).
