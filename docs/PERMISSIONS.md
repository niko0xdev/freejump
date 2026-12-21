# macOS Permissions & Privacy

FreeJump **never prompts for macOS permissions automatically on launch**. You can chat with installed agent CLIs immediately without granting any system permission.

## Permission Summary

| Permission | Tier | Why FreeJump uses it | Relaunch needed? |
| --- | --- | --- | :---: |
| **Accessibility** | Required *(for Mac control)* | Read bounded, non-secure UI trees from scoped app windows and execute actions (`focus_window`, `press`, `set_value`) after your explicit one-use confirmation. | No |
| **Screen Recording** | Recommended | Optional future visual screen context sharing. Not required for text chat or Accessibility-based window control. | Yes |
| **Input Monitoring** | Optional | Not required for the global `⌥ Space` shortcut (FreeJump uses a Carbon hotkey that does not need Input Monitoring). Reserved for optional future shortcuts. | Yes |
| **Microphone** | Optional | Push to talk and optional hands-free listening ([Voice](VOICE.md)). Audio stays in memory. | No |
| **Speech Recognition** | Optional | Turns speech into text with Apple's recognition on this Mac. Nothing is sent for it. | No |

## Why FreeJump Uses a Drag-and-Drop Helper

When running a freshly downloaded or local `.app` bundle (especially ad-hoc builds or bundles moved outside `/Applications`), macOS System Settings sometimes does not list the app automatically under **Privacy & Security**.

Whenever you click **Request** in **Settings → Permissions** (or **Doctor**), FreeJump opens a small floating helper window that stays docked beside System Settings:

1. Drag the **FreeJump.app** icon straight from the helper into the open **System Settings → Privacy & Security** list.
2. Toggle **FreeJump** **On**.
3. The helper polls status live and closes automatically once access is granted (or offers **Relaunch** for permissions that macOS only applies after restart).

## Built-in Protections

Even after Accessibility is granted:

- **Built-in secure app blocklist**: `1Password`, `Keychain Access`, `Passwords`, and `Bitwarden` are never listed or scoped.
- **Password field exclusion**: `AXSecureTextField` values and inner element frames are never read, written, or displayed on the presence overlay.
- **On-screen presence without extra permissions**: The virtual cursor and component highlight overlay uses non-activating, click-through `NSPanel` windows excluded from screen captures (`sharingType = .none`). It requires no additional macOS permission, never intercepts clicks, never reveals typed text or field values, shows generic labels (`Protected app` or `Secure field`) for excluded apps and password fields, and honours Reduce Motion, Increase Contrast, and VoiceOver settings. Three modes (`Off`, `Highlight only`, and `Cursor & highlight`) live in **Settings › General**.
- **No silent actions**: Every mutating action blocks on a native confirmation card showing the target app, window title, element role/label, operation, exact text, and (for parallel workers) worker attribution plus queue count. **Default is Deny**, expiry starts only when shown, and pressing **Return** never approves. Optional batch approval applies only to read-only requests of the same worker and is impossible for writes or foreground actions. See [Parallel Sub-agents](PARALLEL_AGENTS.md).
- **Honest verification**: After execution, FreeJump reads back AX state and reports `verified`, `refused`, or `uncertain` without auto-retrying.
- **In-memory transcripts only**: Chat history is never written to disk and clears on **New chat** or quit. Short reusable tips, safe shortcuts, and user-stated facts are stored locally in `~/Library/Application Support/FreeJump/memory.sqlite` (`0600`, unencrypted at rest beyond FileVault) and can be inspected, exported, disabled, or erased in **Settings › Memory** (see [Memory & Privacy](MEMORY.md)).
- **No global hotkey sniffing**: The `⌥ Space` hotkey uses macOS Carbon `RegisterEventHotKey`, requiring zero Input Monitoring permission.
