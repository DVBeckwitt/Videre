"""Check Android-output recordings of the audio-loop fixture against its audible second markers."""

import argparse
from dataclasses import dataclass
from fractions import Fraction
from itertools import groupby
import json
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
MIN_SILENCE_SAMPLES = round(0.015 * SAMPLE_RATE)


@dataclass
class Passage:
    marker: int
    start: float
    end: float


def decode_capture(path):
    pcm = subprocess.check_output(
        [
            "ffmpeg", "-v", "error", "-nostdin", "-t", str(MAX_CAPTURE_SECONDS),
            "-i", str(path), "-map", "0:a:0", "-t", str(MAX_CAPTURE_SECONDS),
            "-af", "asetpts=N/SR/TB",
            "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "s16le", "pipe:1",
        ],
        timeout=45,
    )
    return np.frombuffer(pcm, dtype="<i2")


def check_timestamps(path):
    """Check decoded frame presentation times independently of sample-based analysis."""
    data = json.loads(subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "a:0", "-read_intervals",
         f"%+{MAX_CAPTURE_SECONDS}", "-show_entries", "stream=time_base,sample_rate:frame=pts,nb_samples",
         "-of", "json", str(path)],
        timeout=45,
    ))
    frames = data.get("frames", [])
    if not data.get("streams") or not frames:
        return ["No audio frame timestamps were available to verify the capture clock."]
    stream = data["streams"][0]
    rate = int(stream["sample_rate"])
    tick = Fraction(stream["time_base"])
    # Compare in integer units. Rounding each true PTS to a container tick can
    # give a full tick of phase spread even in a perfectly continuous recording.
    units_per_tick = tick.numerator * rate
    units_per_second = tick.denominator * rate
    first_pts = frames[0].get("pts")
    min_phase = max_phase = prior_phase = total_samples = gaps = overlaps = 0
    for frame in frames:
        if "pts" not in frame or "nb_samples" not in frame:
            return ["Missing audio frame timestamp or sample count. Capture clock could not be verified."]
        phase = (frame["pts"] - first_pts) * units_per_tick - total_samples * tick.denominator
        gaps += phase - prior_phase > units_per_tick
        overlaps += prior_phase - phase > units_per_tick
        min_phase = min(min_phase, phase)
        max_phase = max(max_phase, phase)
        prior_phase = phase
        total_samples += frame["nb_samples"]
        if total_samples >= MAX_CAPTURE_SECONDS * rate:
            break
    spread = (max_phase - min_phase) / units_per_second
    if max_phase - min_phase > units_per_tick:
        return [f"Capture timestamp discontinuity: {gaps} frame gaps, {overlaps} overlaps beyond "
                f"one clock tick ({float(tick) * 1000:.3f} ms); timestamp drift spans {spread:.4f}s."]
    return []


def silent_intervals(samples):
    # Four PCM counts are about -78 dBFS. Fixture tones cross zero briefly,
    # including their fades; a sustained digital floor between them is audible evidence.
    quiet = (samples >= -4) & (samples <= 4)
    edges = np.flatnonzero(np.diff(np.r_[False, quiet, False]))
    return [(start / SAMPLE_RATE, end / SAMPLE_RATE) for start, end in edges.reshape(-1, 2)
            if end - start >= MIN_SILENCE_SAMPLES]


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


def check_passages(passages, duration, args, silences=()):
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
    # A classifier window can straddle a silent block and split one marker
    # into several passages. Keep its full span for hold detection; only a
    # change of marker is a transition. Coverage above still counts direct observations.
    for marker, group in groupby(passages, key=lambda row: row.marker):
        pieces = list(group)
        start, end = pieces[0].start, pieces[-1].end
        held = end - start
        if held > 1.6:
            held -= sum(max(0, min(end, b) - max(start, a)) for a, b in silences)
        if held > 1.6:
            failures.append(f"Marker {marker}s held across {held:.1f}s excluding silence at {start:.1f}s.")

    deliberate = []
    for before, after in zip(passages, passages[1:]):
        action = None
        if after.marker not in (before.marker, before.marker + 1) and remaining_seeks:
            seek_from, seek_to = remaining_seeks[0]
            same_direction = (after.marker > before.marker) == (seek_to > seek_from)
            if same_direction and near(before.marker, seek_from, 3) and near(after.marker, seek_to, 2):
                remaining_seeks.pop(0)
                action = "Seek"
        if action is None and args.loop:
            start, end = args.loop
            if near(before.marker, end) and near(after.marker, start):
                loops.append(after)
                action = "A-B jump"
        if action:
            # Passage times mark analysis window starts. Their centers bound
            # the interval between the last confident and next confident tones.
            center = WINDOW_SAMPLES / (2 * SAMPLE_RATE)
            deliberate.append((before.end - STEP_SECONDS + center, after.start + center, action))
            print(f"{action} {before.marker}s to {after.marker}s at sample time {after.start:.1f}s.")
        elif after.marker not in (before.marker, before.marker + 1):
            failures.append(f"Unexpected audio at sample time {after.start:.1f}s: {before.marker}s to {after.marker}s.")
        if after.start - before.end > 2:
            context = f" across {action}" if action else ""
            failures.append(f"Missing fixture audio for {after.start - before.end:.1f}s{context} at {before.end:.1f}s.")

    # A 200 ms analysis window can recognize a tone that starts or stops halfway
    # through it. Exclude silence touching a recording boundary. Keep internal
    # blocks throughout the full extent of the observed windows.
    last_window_end = passages[-1].end + (WINDOW_SAMPLES - STEP_SAMPLES) / SAMPLE_RATE
    interruptions = [(start, end) for start, end in silences
                     if start > 0 and end < duration and start >= passages[0].start and end <= last_window_end]
    # Attribute at most one pause to a declared jump. The midpoint between
    # marker observations is resolved only to the nearest analysis step.
    for lower, upper, action in deliberate:
        midpoint = (lower + upper) / 2
        candidates = [(max(start - midpoint, midpoint - end, 0), start, end)
                      for start, end in interruptions if lower <= start and end <= upper]
        if candidates:
            distance, start, end = min(candidates)
            if distance <= STEP_SECONDS / 2:
                interruptions.remove((start, end))
                print(f"Silent output across {action}: {(end - start) * 1000:.1f} ms at sample time {start:.3f}s.")
    if interruptions:
        examples = ", ".join(f"{(end - start) * 1000:.1f} ms at {start:.3f}s"
                             for start, end in interruptions[:5])
        failures.insert(0, f"Silent output during playback: {len(interruptions)} intervals "
                           f"(first {min(5, len(interruptions))}: {examples}).")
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
    failures = check_timestamps(args.capture)
    passages = detect_passages(samples)
    failures.extend(check_passages(passages, len(samples) / SAMPLE_RATE, args, silent_intervals(samples)))
    if failures:
        for failure in failures[:20]:
            print(failure)
        if len(failures) > 20:
            print(f"{len(failures) - 20} additional failures.")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
