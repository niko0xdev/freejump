#!/usr/bin/env python3
"""Measure a 100-configuration local Whisper sweep with synthetic EN/VI speech."""

import argparse
import csv
import itertools
import re
import subprocess
import time
import unicodedata
from pathlib import Path

PROMPTS = {
    "en": "Open the settings window. Find the voice tab and read the first option.",
    "vi": "Mở cửa sổ cài đặt. Tìm mục giọng nói và đọc tùy chọn đầu tiên.",
}
VOICES = {"en": "Samantha", "vi": "Linh"}


def units(text, language):
    words = re.findall(r"[^\W_]+", unicodedata.normalize("NFC", text).casefold())
    return words if language == "en" else list("".join(words))


def distance(reference, hypothesis):
    previous = list(range(len(hypothesis) + 1))
    for i, expected in enumerate(reference, 1):
        current = [i]
        for j, actual in enumerate(hypothesis, 1):
            current.append(min(current[-1] + 1, previous[j] + 1,
                               previous[j - 1] + (expected != actual)))
        previous = current
    return previous[-1]


def make_audio(work):
    for language, phrase in PROMPTS.items():
        source = work / f"{language}.aiff"
        audio = work / f"{language}.wav"
        audio.unlink(missing_ok=True)
        subprocess.run(["say", "-v", VOICES[language], "-o", source, phrase], check=True)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source, audio], check=True)


def transcribe(work, model, threads, beam, locale, language):
    output = work / "transcript"
    text_file = output.with_suffix(".txt")
    text_file.unlink(missing_ok=True)
    # Include process startup and model load so the measurement represents cold invocation.
    start = time.monotonic()
    process = subprocess.run(
        ["/usr/bin/time", "-l", "whisper-cli", "-m", model, "-f", work / f"{language}.wav",
         "-ng", "-t", str(threads), "-bs", str(beam), "-bo", str(beam),
         "-l", language if locale == "explicit" else "auto",
         "-nt", "-otxt", "-of", output],
        check=True, capture_output=True, text=True, timeout=90,
    )
    elapsed_ms = (time.monotonic() - start) * 1_000
    peak = re.search(r"(\d+)\s+maximum resident set size", process.stderr)
    expected = units(PROMPTS[language], language)
    actual = units(text_file.read_text(encoding="utf-8").strip(), language)
    return round(elapsed_ms, 2), round(distance(expected, actual) / len(expected), 4), int(peak[1]) if peak else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", required=True, type=Path, help="Existing scratch directory on the external disk")
    parser.add_argument("--models", required=True, type=Path, help="Directory containing tiny-q5_1.bin and base-q5_1.bin")
    args = parser.parse_args()
    make_audio(args.work)
    options = list(itertools.product(("tiny", "base"), (1, 2, 3, 4, 6), (1, 2, 3, 4, 5), ("explicit", "auto")))
    baseline = ("base", 4, 5, "explicit")
    options.remove(baseline)
    options.insert(0, baseline)
    fields = ("round", "model", "threads", "beam", "locale", "en_ms", "en_wer", "en_peak_bytes",
              "vi_ms", "vi_cer", "vi_peak_bytes")
    with (args.work / "trials.tsv").open("w", newline="", encoding="utf-8") as file:
        writer = csv.writer(file, delimiter="\t")
        writer.writerow(fields)
        for index, (model, threads, beam, locale) in enumerate(options, 1):
            path = args.models / f"{model}-q5_1.bin"
            en = transcribe(args.work, path, threads, beam, locale, "en")
            vi = transcribe(args.work, path, threads, beam, locale, "vi")
            writer.writerow((index, model, threads, beam, locale, *en, *vi))
            file.flush()


if __name__ == "__main__":
    main()
