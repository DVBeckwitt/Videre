"""Check Android-output recordings of the audio-loop fixture against its audible second markers."""

import argparse
from dataclasses import dataclass
from itertools import groupby
import math
from pathlib import Path
import subprocess

import numpy as np


SAMPLE_RATE = 8000
WINDOW_SAMPLES = SAMPLE_RATE // 5
STEP_SAMPLES = SAMPLE_RATE // 10
STEP_SECONDS = STEP_SAMPLES / SAMPLE_RATE
LOW_BINS = np.arange(320, 960, 20) // 5
HIGH_BINS = np.arange(1120, 1720, 25) // 5
MAX_CAPTURE_SECONDS = 660


@dataclass
class Passage:
    marker: int
    start: float
    end: float


def decode_capture(path):
    pcm = subprocess.check_output(
        [
            "ffmpeg", "-v", "error", "-nostdin", "-i", str(path), "-map", "0:a:0",
            "-t", str(MAX_CAPTURE_SECONDS), "-af", f"aresample={SAMPLE_RATE}:async=1000",
            "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "s16le", "pipe:1",
        ],
        timeout=45,
    )
    return np.frombuffer(pcm, dtype="<i2")


def band_markers(spectrum, bins, frame_rms):
    band = spectrum[:, bins]
    strongest = np.argmax(band, axis=1)
    second, peak = np.partition(band, -2, axis=1)[:, -2:].T
    # Each fixture tone should dominate its own band and be audible above noise.
    good = (peak > 0.5 * frame_rms) & (peak > 1.8 * second)
    return strongest, good


def identify_markers(windows, hann):
    windows = windows / 32768
    frame_rms = np.sqrt(np.mean(windows ** 2, axis=1))
    spectrum = 2 * np.abs(np.fft.rfft(windows * hann, axis=1)) / hann.sum()
    low, low_good = band_markers(spectrum, LOW_BINS, frame_rms)
    high, high_good = band_markers(spectrum, HIGH_BINS, frame_rms)
    markers = low + 32 * high
    stable = low_good & high_good & (frame_rms >= 0.001) & (markers < 750)
    return np.where(stable, markers, -1)


def detect_passages(samples):
    if len(samples) < WINDOW_SAMPLES:
        return []
    windows = np.lib.stride_tricks.sliding_window_view(samples, WINDOW_SAMPLES)[::STEP_SAMPLES]
    hann = np.hanning(WINDOW_SAMPLES)
    markers = np.concatenate([
        identify_markers(windows[start:start + 200], hann) for start in range(0, len(windows), 200)
    ])
    passages = []
    for marker, group in groupby(enumerate(markers), key=lambda item: item[1]):
        indices = [index for index, _ in group]
        if marker == -1 or len(indices) < 3:
            continue
        start, end = indices[0] * STEP_SECONDS, (indices[-1] + 1) * STEP_SECONDS
        passages.append(Passage(marker, start, end))
    return passages


def near(actual, expected, tolerance=1):
    return abs(actual - expected) <= tolerance


def position_pair(value):
    try:
        first, second = map(int, value.split(":"))
        if not (0 <= first < 750 and 0 <= second < 750 and first != second):
            raise ValueError()
    except ValueError as error:
        raise argparse.ArgumentTypeError("use two distinct fixture seconds from 0 through 749, e.g. 40:120") from error
    return first, second


def check_passages(passages, duration, args):
    failures = []
    if not passages:
        return ["No fixture audio markers decoded."]
    recognized = sum(row.end - row.start for row in passages)
    # Up to one analysis step per marker can straddle two tones and be discarded.
    if recognized < args.minimum_seconds * 0.88 or passages[-1].end - passages[0].start < args.minimum_seconds:
        failures.append(f"Insufficient fixture output ({recognized:.1f}s identified in {duration:.1f}s).")
    if not near(passages[0].marker, args.start, 2):
        failures.append(f"First audible marker was {passages[0].marker}s, expected near {args.start}s.")

    remaining_seeks = list(args.seek)
    loops = []
    for before, after in zip(passages, passages[1:]):
        if before.end - before.start > 1.6:
            failures.append(f"Marker {before.marker}s held for {before.end - before.start:.1f}s at {before.start:.1f}s.")
        if after.start - before.end > 2:
            failures.append(f"Missing fixture audio for {after.start - before.end:.1f}s at {before.end:.1f}s.")
        if after.marker == before.marker + 1:
            continue
        if remaining_seeks:
            seek_from, seek_to = remaining_seeks[0]
            if near(before.marker, seek_from, 3) and near(after.marker, seek_to, 2):
                remaining_seeks.pop(0)
                print(f"Seek {before.marker}s to {after.marker}s at capture {after.start:.1f}s.")
                continue
        if args.loop:
            start, end = args.loop
            if near(before.marker, end) and near(after.marker, start):
                loops.append(after)
                print(f"A-B jump {before.marker}s to {after.marker}s at capture {after.start:.1f}s.")
                continue
        failures.append(f"Unexpected audio at capture {after.start:.1f}s: {before.marker}s to {after.marker}s.")
    if passages[-1].end - passages[-1].start > 1.6:
        failures.append(f"Last marker {passages[-1].marker}s held for more than 1.6 seconds.")
    if remaining_seeks:
        failures.append(f"Expected seeks were not heard: {remaining_seeks}.")
    if args.loop:
        if not 2 <= len(loops) <= args.max_loops:
            failures.append(f"A-B repeat occurred {len(loops)} times, expected 2 to {args.max_loops}.")
        elif not any(row.marker >= args.loop[1] + 10 and row.start > loops[-1].start for row in passages):
            failures.append("The recording never continued at least 10 seconds beyond B after repeat was cleared.")
    print(f"Decoded {recognized:.1f}s of fixture markers in {duration:.1f}s, "
          f"first marker {passages[0].marker}s and last {passages[-1].marker}s.")
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("--start", type=int, default=0, help="Expected first audible fixture second")
    parser.add_argument("--minimum-seconds", type=float, default=600)
    parser.add_argument("--seek", type=position_pair, action="append", default=[],
                        help="Expected deliberate seek FROM:TO, in order; repeat for multiple seeks")
    parser.add_argument("--loop", type=position_pair, help="Expected explicit A:B repeat and then clear")
    parser.add_argument("--max-loops", type=int, default=8)
    args = parser.parse_args()
    if not math.isfinite(args.minimum_seconds) or not 0 < args.minimum_seconds <= MAX_CAPTURE_SECONDS:
        parser.error("--minimum-seconds must be between 0 and the maximum capture length (660)")
    if not 0 <= args.start < 750:
        parser.error("--start must be a fixture second from 0 through 749")
    if args.loop and args.loop[1] - args.loop[0] < 4:
        parser.error("--loop must mark an interval at least four seconds long")
    if args.max_loops < 2:
        parser.error("--max-loops must be at least 2")

    samples = decode_capture(args.capture)
    failures = check_passages(detect_passages(samples), len(samples) / SAMPLE_RATE, args)
    if failures:
        for failure in failures[:20]:
            print(failure)
        if len(failures) > 20:
            print(f"{len(failures) - 20} additional failures.")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
