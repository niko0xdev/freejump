# FreeJump v0.7.0 GUI Agent Design & Reverse-Engineering Notes

This document records the clean-room architecture synthesis behind **FreeJump v0.7.0**, combining verified static findings from **Skydive** and **Freefall** into FreeJump's independent Apache-2.0 Swift implementation.

## Evidence Summary (Static Analysis Only)

Static metadata inspection was conducted on locally installed binaries using **REA (`rea-agents@6.7.0`)** and direct file inspection. No proprietary code or assets were copied, and static observations do not imply runtime execution traces.

### 1. Skydive (`com.openai.sky.dive`, `26.1217.1002610`)
- **Binary:** `/Applications/ChatGPT.app/Contents/Resources/Skydive.app/Contents/MacOS/Skydive`
  - **SHA-256:** `c879ad275dd42ac5b51829d4ad0408dcc3ef4e06bcd6af3d55c6af9bab18f4aa`
  - **REA Evidence IDs:**
    - `ev_10dbe142f9262a81b403b976fbfc156f07d7092fc8a35a0c498f457a988fd492` (`inspect-macho`: arm64, macOS 26.0 SDK)
    - `ev_8f9e57172cbb06d9937fafff503308f1c49cc9efb0b28809ea6b9d1d80c3d34c` (`inspect-native-dispatch-metadata`: 545 ObjC/Swift classes, 65 protocols, 1995 ivars)
- **Helper:** `/Applications/ChatGPT.app/Contents/Resources/Skydive.app/Contents/SharedSupport/SkydiveHelper.app/Contents/MacOS/SkydiveHelper`
  - **REA Evidence ID:** `ev_3e0c4b6679f95af073630b2760a1a34f2e372f0fc6a4dc0a4c0b67a5ce5612a6` (global Carbon hotkey & helper registration)
- **Native Node Bridge:** `/Applications/ChatGPT.app/Contents/Resources/native/sky.node`
  - **REA Evidence ID:** `ev_86c4fa83f747dd3d192414c5c9013c388f7e833f1633252c718cf453a597f628` (remote-hosted PIP & cursor presentation hooks)
- **Observed architectural patterns:**
  - Dedicated `AccessibilitySupport` layer with `AXEnablementAssertion` (`AXEnhancedUserInterface` + `AXManualAccessibility`), `UIElementTreeInvalidationMonitor`, `SyntheticAppFocusEnforcer`, and `SystemFocusStealPreventer`.
  - Dedicated `DesktopControl` layer with `ClickPacing`, `DesktopInput`, `RasterInkSurface` / `DesktopDrawingOverlay`, `DrawingLabelLayer`, `InkCursor`, and `GlassCloseSurface`.
  - `UserInputInterruption` + `PhysicalInputMonitor` for immediate human-takeover cancellation.
  - `@oai/cua` macOS contract documentation (`cua_node/lib/node_modules/@oai/cua/docs/`): element-index-first interaction, token-saving **AX tree diffing**, clipboard-backed `paste` with pasteboard restore, `performSecondaryAction`, and structured confirmation taxonomy.

### 2. Freefall (`0.3.0`, MIT)
- **Source inspected:** Bundled Python runtime (`brain/loop.py`, `brain/prompt.py`, `brain/stream_guard.py`, `elements.py`, `safety/gate.py`, `act/executor.py`, `act/quartz.py`) and Swift client metadata (`FreefallApp` / `FreefallClient`: 96 classes including `SecureFieldMask`, `KeyboardLayout`, `CGEventPoster`, `UserInputTap`, `DrawOverlayController`).
- **Observed architectural patterns:**
  - Layer-priority numbered `#N` AX element tables (`menu`, `popover`, `sheet`, `dialog` listed before background controls) with `stale_target` re-verification before dispatch.
  - `SecureFieldMask` opaque masking of `AXSecureTextField` regions in captured screenshots.
  - Dynamic `KeyboardLayout` probing (without posting events) and `localEventsSuppressionInterval = 0.0` on `CGEventSource`.
  - `StreamGuard` deduplication across retried/reconnected deltas, `stops_on_refused_line` inside a streamed turn, `_repeat_streak` stuck detection, and guaranteed `release_all()` (dragging held mouse back to press-down origin).
  - Hard-deny shell/injection rules, `Cf` invisible format-char stripping before safety matching, `dialog` context sensitivity with Cancel back-out exception, `ADOPT_NEVER` macOS auth UI agent blocklist, and **Guide mode** (read-only visual teaching overlays).

## Clean-Room FreeJump v0.7.0 Implementation

| Capability | FreeJump Module | Key Benefit |
| --- | --- | --- |
| Overlay-layer `#N` table + `Cf` hygiene + AX diffing + `stale_target` guard | `ActionableElementTable.swift`, `MacGUIExecutor.swift` | Token-efficient perception, prioritizes open menus/dialogs, blocks stale clicks |
| `AXEnhancedUserInterface` + `AXManualAccessibility` | `MacGUIExecutor.swift` | Reliable web/Electron AX trees (Chrome, Slack, VS Code, Arc) |
| Multi-display `CGDisplayBounds` capture & overlay mapping | `MacGUIExecutor.swift`, `ScreenMapping.swift`, `TargetOverlay.swift` | Accurate clicks and overlays across Retina, ultrawide, and secondary displays |
| `SecureFieldMasker` password redaction | `SecureFieldMask.swift` | Masks `AXSecureTextField` boxes directly in captured JPEG frames |
| Dynamic `KeyboardLayoutResolver` | `KeyboardLayoutResolver.swift` | Correct keycodes for non-US layouts without hardcoded ANSI guesses |
| Clipboard-backed `paste_text` with save/restore | `MacGUIExecutor.swift`, `contracts/paste_text.schema.json` | Clean multiline & Vietnamese/CJK input (immune to IME mangling) |
| Held-input safety & `releaseAllHeldInput()` | `MacGUIExecutor.swift`, `FastGUIBackend.swift`, `FreeJumpApp.swift` | Never leaves `cmd`/`shift` or mouse button stuck on stop/cancel/error |
| Hard shell deny-list + auth UI agent blocklist + dialog context | `MacToolContract.swift`, `WindowScope.swift`, `VerifiedActionExecutor.swift` | Blocks `rm -rf`, `sudo`, `curl | sh`, zero-width obfuscation, SecurityAgent |
| `StreamGuard` + transient SSE retry + stop-on-refused + stuck guard | `StreamGuard.swift`, `FastGUIBackend.swift` | Prevents duplicate execution, recovers from HTTP 503/429 and dead-end loops |
| Guide Mode (`.readOnly`) + `box`/`arrow`/`step`/`label`/`clear` overlays | `OverlayAnnotation.swift`, `TargetOverlay.swift`, `FastGUIBackend.swift` | Calm click-through visual guidance without mutating the desktop |
