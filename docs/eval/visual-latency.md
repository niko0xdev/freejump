# Click-to-filtered-frame benchmark

Run on a Mac with Screen Recording permission. Build once, then use the same binary for each rate. Choose a build directory on the workspace's configured scratch volume.

```sh
swift build --product FreeJumpEval --scratch-path "$build_dir"
eval_bin="$(swift build --scratch-path "$build_dir" --show-bin-path)/FreeJumpEval"
"$eval_bin" --visual-latency --pairs 30 --fps 4
"$eval_bin" --visual-latency --pairs 30 --fps 15
"$eval_bin" --visual-latency --pairs 30 --fps 30
```

The command opens a real AppKit window owned by the benchmark and fires its button's target-action locally. It captures only that window. The button changes a visual marker, and a frame counts only after the new marker appears, the shared strict OCR filter detects and masks the fixture's synthetic email, and the JPEG is encoded. The JSON includes per-pair timings for click to UI-ready, UI-ready to the matching capture, and privacy filtering plus JPEG. Median and nearest-rank p95 are calculated over total click-to-filtered-frame time. The working stream is warm at click time. The capture order alternates by pair. The OCR cache is disabled in both paths.

On arm64 macOS 27.2 (26B123), with 30 pairs per row:

| Stream rate | Run | Snapshot median / p95 | Stream median / p95 | Stream faster |
| --- | --- | ---: | ---: | ---: |
| 4 FPS | Initial | 49.47 / 63.15 ms | 141.41 / 248.28 ms | 3/30 |
| 15 FPS | Initial | 54.96 / 72.73 ms | 67.24 / 95.79 ms | 10/30 |
| 30 FPS | Initial | 62.30 / 94.91 ms | 45.06 / 68.35 ms | 25/30 |
| 4 FPS | Confirmation | 44.39 / 65.99 ms | 153.91 / 249.27 ms | 3/30 |
| 30 FPS | Confirmation | 45.19 / 67.18 ms | 30.44 / 45.92 ms | 29/30 |

30 FPS improved both percentiles in both runs on the warm scoped fixture. Keep it available as a benchmark mode. Fast GUI continues to use one-shot capture for model images. The desktop stream supplies UI-change metadata only. Production promotion needs measurements for cold starts, resource use and more window types. The benchmark ends before model transport and excludes system input dispatch.

For actual Fast GUI turns, enabling the existing action audit setting enables content-free latency events in the macOS unified log. The `Latency` category reports observation, first model delta, stream duration, dispatch and settle per turn and step. Stream duration includes the handling of streamed commands.

```sh
log show --last 15m --info --predicate 'subsystem == "io.github.niko0xdev.freejump" && category == "Latency"'
```
