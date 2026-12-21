# Voice

FreeJump drives agent CLIs that take text, so voice is an input method: what you say becomes a prompt in the composer and then goes through the same submit path, approval gate included, as anything you type.

## Push to talk

- Hold the talk shortcut (default **⌃⌥V**, change it in **Settings › Voice**) in any app, speak, and let go. **⌥ Space** still opens the panel; the two shortcuts are kept apart.
- Or click the mic button directly in the floating composer pill or the expanded chat window to start, and click it again to finish.
- The mic button shows an idle microphone, a subtle standby dot in hands-free mode, a spinner while starting or transcribing, a live inline 4-bar waveform while listening, and a speaker icon while reading a reply aloud.
- While voice is active, transcribing, speaking, hands-free, or reporting a note, a frosted voice status pill appears under the floating composer (or inline in the expanded composer). Press **Escape** or click the cancel button to discard a recording without transcribing.
- By default the text lands in the composer so you can read and edit it before sending. Turn on **Send right away** to submit it at once.
- Saying only "stop" (or "dừng", "dừng lại", "thôi", "huỷ") stops the running turn instead of starting a new one. "Stop the timer" stays a request.
- A recording with no sound louder than -55 dBFS is never transcribed or sent. Noise tags such as `[BLANK_AUDIO]` are dropped.
- Recordings longer than 120 seconds are dropped whole, so nothing of them is sent.
- The talk shortcut is a Carbon hotkey: it needs no Input Monitoring permission, and holding it types nothing into the front app. Shortcuts macOS already uses (Spotlight, input sources, app switching, screenshots, editing keys) are refused.

## Speech to text

| Engine | Where audio goes | Notes |
| --- | --- | --- |
| **On this Mac** (default) | Nowhere | Apple's speech recognition on device: SpeechAnalyzer's `DictationTranscriber` on macOS 26 and later, `SFSpeechRecognizer` with on-device recognition required on macOS 14 and 15. It never falls back to Apple's servers. |
| **Whisper here** | A server on this Mac | Any OpenAI-compatible Whisper server you run yourself (whisper.cpp, faster-whisper). Only `localhost`, `127.0.0.1`, or `::1` is accepted. |
| **Service** | The service you choose | Any OpenAI-compatible `/v1/audio/transcriptions` endpoint: OpenAI, Groq, or your router. https is required unless the host is loopback. The key is stored in the Keychain. |

When the chosen engine fails, FreeJump can try Apple's on-device speech next (on by default), and says so in the composer.

**Early transcription** starts transcribing in the pause before you let go of the keys, so the text is ready sooner. If you talk again, the early result is thrown away. The default, **When on this Mac**, only does this when audio stays on the Mac, because a service may otherwise be called twice for one request.

## Read replies aloud

Off by default. When on, a short summary of each finished turn (no code, links, or tables, at most a couple of sentences) is spoken with the Mac's own voices. The talk shortcut, or **Stop** in the composer, stops it.

## Hands-free

Off by default, and only available when speech to text stays on this Mac, so a service never hears the room.

- The microphone stays open and the composer shows that it is listening.
- Only speech that starts with the wake phrase (default "FreeJump") is used; everything else is dropped and never shown or kept.
- "FreeJump, open Safari and search for the weather" puts the request in the composer. "FreeJump, send" sends it, "FreeJump, clear" empties the composer, and "FreeJump, stop" stops the running turn.
- Hands-free pauses while you hold the talk keys and while a reply is being read aloud.

## Safety and privacy

- Audio is kept in memory only. It is never written to disk or to logs.
- Voice can fill, send, or clear the composer and stop a turn. It can never approve an action or a permission request: approvals always need a click, so a spoken "yes" from a video or a colleague does not count.
- Permissions: **Microphone** and **Speech Recognition** (the latter only for the on-device engine or the Apple fallback). Both use the system's own prompt.

## How it compares

The design follows ideas from two companions, reworked for agents that take text:

- **Freefall** (MIT) uses push to talk, a silence gate, noise tag cleanup, whole-utterance stop words, a chain of speech-to-text engines ending in Apple's on-device speech, and early transcription. FreeJump reimplements these in Swift; no Freefall code is vendored.
- **Skydive** runs an always-on realtime voice session with spoken replies. FreeJump keeps voice on the Mac by default and leaves realtime speech-to-speech out, since its agents are text CLIs.
