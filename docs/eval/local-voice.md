# Local English and Vietnamese voice benchmark

FreeJump keeps macOS voices for text to speech and Apple's on-device recognizer as the default speech to text engine. On the benchmark Mac, Apple Dictation was installed for English. Vietnamese Dictation was available to download and the Linh synthesis voice was present. For a bilingual Whisper setup, keep multilingual Base Q5_1 with four threads, decoding width five and an explicit language.

## Results

Tested on an Apple M4 Mac with 24 GiB RAM and macOS 27.2, using whisper.cpp 1.9.4 in CPU mode. The [sweep](local-whisper-sweep.tsv) reports 100 configurations across two multilingual models, five thread counts, five decoding widths and explicit or automatically detected language. Each configuration transcribed one English and one Vietnamese clip synthesized by macOS with Samantha and Linh. Timings include process startup and loading the model. English error counts words. Vietnamese error counts characters after Unicode normalization and preserves accents. Peak RSS is the maximum reported for either language.

Round 99 had the lowest worst-language latency among configurations that matched or beat the baseline's error on the sweep clips. The [held-out clips](local-whisper-holdout.tsv) use two new phrases in each language. The held-out run included baseline round 1, round 99, the lowest-RSS configuration that met the baseline error on the sweep (69), and the best explicit-locale Tiny candidate (46). Timing and error figures below are medians across the two held-out clips per language.

| Round | Model | Threads | Width | Language | English time / WER | Vietnamese time / CER | Peak RSS |
| --- | --- | ---: | ---: | --- | ---: | ---: | ---: |
| 1 | Base Q5_1 | 4 | 5 | Explicit | 972 ms / 0% | 1,007 ms / 21.5% | 270 MiB |
| 99 | Base Q5_1 | 6 | 5 | Explicit | 877 ms / 0% | 1,137 ms / 21.5% | 273 MiB |
| 69 | Base Q5_1 | 2 | 4 | Auto | 2,960 ms / 0% | 2,753 ms / 24.9% | 260 MiB |
| 46 | Tiny Q5_1 | 6 | 3 | Explicit | 553 ms / 0% | 685 ms / 42.7% | 194 MiB |

Round 99 was about 10% faster for English and 13% slower for Vietnamese. Tiny reduced peak RSS by 28% and about doubled Vietnamese CER. Base remains the bilingual recommendation. These are synthesized clips on one Mac. The held-out sample is too small for a p95 estimate and contains no microphone recordings, background noise or measurements on a low-memory Mac.

## Local endpoint and synthesis checks

FreeJump's Swift STT client sent the two sweep clips to a running CPU-only `whisper-server` using the recommended model and settings. The English request took 802 ms with 0% WER, and the Vietnamese request took 1,041 ms with 10.9% CER. A separate loopback smoke test confirmed the client refused a 307 redirect.

Five `say` invocations per language rendered the sweep phrases to files without playing them. Samantha produced 4.02 seconds of English speech in a median 1,039 ms and Linh produced 4.65 seconds of Vietnamese speech in a median 578 ms. These times include CLI startup and rendering the whole file.

## Reproduce

Download the multilingual `ggml-tiny-q5_1.bin` and `ggml-base-q5_1.bin` from [the whisper.cpp model library](https://huggingface.co/ggerganov/whisper.cpp/tree/main). Place them in a model directory as `tiny-q5_1.bin` and `base-q5_1.bin`, respectively. Run the sweep with `whisper-cli` on PATH and the Samantha and Linh voices installed.

```sh
python3 scripts/bench-local-voice.py --work /path/to/scratch --models /path/to/models
```

Pass `--resume` to continue a partially completed run in the same scratch directory. The script records both languages before marking a round complete. The held-out run used these phrases.

| # | English | Tiếng Việt |
| --- | --- | --- |
| 1 | Switch to the second browser tab and summarize the settings on this page. | Kiểm tra lịch hẹn lúc ba giờ chiều và báo lại cho tôi. |
| 2 | Find the Accessibility menu and show me the display options. | Mở trình duyệt Safari rồi tìm tài liệu hướng dẫn sử dụng. |

## Design decisions

- Skydive's continuous screen and audio streams serve a realtime interaction loop with interruption. FreeJump gives push to talk priority over reply playback, and superseded transcriptions stop before reaching fallback or updating the draft. The FreeJump desktop stream stays at 4 FPS. [Skydive launch](https://openai.com/index/meet-skydive/)
- Freefall documents loopback Whisper, interruption, explicit languages and separate performance phases. FreeJump supports whisper.cpp's native endpoint while refusing loopback HTTP redirects. The CLI sweep uses cold process latency, so those numbers describe a different phase from a loaded server's inference time. [Freefall](https://github.com/walidboulanouar/freefall), [Freefall benchmarks](https://github.com/walidboulanouar/freefall/blob/main/BENCHMARKS.md)
- macOS provides local speech synthesis in both languages and reports the installation status of native dictation models. The two system voices avoid a separate TTS runtime and model download where the voices are installed. [Apple voice selection](https://developer.apple.com/documentation/avfaudio/avspeechsynthesisvoice), [Apple installed Dictation locales](https://developer.apple.com/documentation/speech/dictationtranscriber/installedlocales)
