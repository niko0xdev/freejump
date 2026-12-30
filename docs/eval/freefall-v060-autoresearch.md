# Scoped interaction verification autoresearch

The candidate keeps the desktop stream at 4 FPS. Fast GUI supports scoped `wait_for` and `wait_gone`, and AX notifications trigger fresh checks without serving as evidence themselves. A failed explicit postcondition blocks a successful completion. Focus restoration requires the foreground PID to belong to the operation that activated it.

## Click request to verified result

Timings are in milliseconds. The baseline uses a fixed 145 ms wait for the same expected state. The candidate waits for the state itself. The scripted planner uses the real Fast GUI backend and scoped action executor, with controlled save, tab, dropdown and failed-save states. The AppKit smoke sends native AX presses to a separate fixture process and reads its native Accessibility state. The 12-run p95 is the slowest sample.

| Scenario | Trials per build | Baseline median / p95 | Candidate median / p95 |
| --- | ---: | ---: | ---: |
| Save | 30 | 155.92 / 156.75 | 80.81 / 120.29 |
| Tab | 30 | 155.88 / 156.03 | 76.53 / 112.40 |
| Dropdown | 30 | 155.91 / 156.17 | 88.72 / 111.40 |
| Live AppKit | 12 | 268.68 / 287.33 | 122.25 / 128.26 |

Across the 90 successful scripted cases, median/p95 improved from **155.89 / 156.16 ms** to **80.67 / 114.55 ms**. Across all 120 scripted trials, wrong clicks were **0 → 0**, incorrect focus restorations in the simulated three-PID race were **120 → 0**, and false completions were **30 → 0**. The native AppKit smoke verified all 12 actions on both builds and observed zero foreground PID changes before/after input. [Autoresearch results](freefall-v060-autoresearch.tsv)

The existing 4 FPS interaction fixture separately verified all 90 static, animated-neighbor and stale-image cases with zero wrong clicks. The final run passed 353 Swift Testing tests, 8 XCTest tests and 40 FreeJumpEval cases. The bundled TinyASR smoke was enabled. FreeJumpEval reported zero unapproved actions.

## Reproduce the scripted run

```sh
FREEJUMP_RESEARCH_PAIRS=30 FREEJUMP_RESEARCH_OUTPUT="$research_output/sample.json" \
  swift test --scratch-path "$build_dir" --filter PostconditionResearchTests
```

Run with baseline instrumentation commit `97b6736bcd` and the final candidate. `research_output` and `build_dir` should point at scratch directories on the configured SSD. The scripted planner chooses the existing fixed wait on the baseline and `wait_for` on the candidate. The failed-save scenario tests explicit verification on both builds.
