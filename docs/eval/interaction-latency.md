# Click-to-verification benchmark

Run `FreeJumpEval --interaction-latency --pairs 30` after building FreeJumpEval. The benchmark uses local AppKit button target-actions with scripted Accessibility feedback and a 4 FPS frame source. It sends no system mouse events or model requests. The timer starts at the first click request and ends when the correct fixture result is verified. It includes any re-observation and retry. In the stale scenario, an old coordinate points at the other fixture button after its change has aged out of the frame ring. The animation is outside the target window.

On arm64 macOS 27.2, confirmation runs of 30 samples per scenario:

| Scenario | Baseline median / p95 | Candidate median / p95 | Wrong clicks | Re-observations | Verified |
| --- | ---: | ---: | ---: | ---: | ---: |
| Static UI | 119.11 / 120.64 ms | 84.76 / 105.73 ms | 0 → 0 | 0 → 0 | 30/30 both |
| Animated neighbouring window | 265.86 / 419.12 ms | 84.49 / 106.35 ms | 0 → 0 | 0 → 0 | 30/30 both |
| Stale image | 397.04 / 402.02 ms | 120.91 / 142.32 ms | 30 → 0 | 30 → 30 | 30/30 both |

These timings cover the fixture and the freshness and settle logic with controlled observation inputs. Native Accessibility IPC, live capture, provider latency and macOS event dispatch are outside the timing.

Desktop captures carry a conservative 4 FPS stream sequence from before capture when the stream covers the same display. A click carrying a sequence is checked again after any approval and pointer lead. Expired or incompatible frame history calls for re-observation. For a verified click window, the settle logic considers only that window's changed cells, waits for another sample when relying on pixels alone, and can accept a stable Accessibility reaction from the same window.
