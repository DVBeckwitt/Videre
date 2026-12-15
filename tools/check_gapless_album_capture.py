"""Generate split-album fixtures and measure a captured Android audio boundary."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import wave

import numpy as np


RATE = 48_000
JOIN = 386_173  # split deliberately outside a compressed frame boundary
WINDOW = RATE // 10
MIN_CORRELATION = 0.8
MAX_CONTROL_TOLERANCE = RATE // 500  # require control drift below 2 ms


def run_ffmpeg(*args):
    return subprocess.check_output([
        "ffmpeg", "-v", "error", "-nostdin", *map(str, args),
    ], timeout=45)


def generate(destination):
    destination.mkdir(parents=True, exist_ok=False)
    time = np.arange(2 * JOIN) / RATE
    noise = np.random.default_rng(8713).normal(0, 1, len(time))
    # Band-limit the timing reference so mixed-output capture remains alignable.
    kernel = np.sinc((np.arange(63) - 31) * 0.25) * np.hanning(63)
    samples = 0.22 * np.convolve(noise, kernel, mode="same")
    samples += 0.12 * np.sin(2 * np.pi * (373 * time + 4 * time**2))
    samples = np.clip(samples * 32767, -32768, 32767).astype("<i2")
    parts = [samples[:JOIN], samples[JOIN:], samples]
    with tempfile.TemporaryDirectory() as scratch:
        for index, part in enumerate(parts, 1):
            pcm = Path(scratch) / f"track{index}.wav"
            with wave.open(str(pcm), "wb") as output:
                output.setparams((1, 2, RATE, len(part), "NONE", "not compressed"))
                output.writeframes(part.tobytes())
            for extension, options in [("flac", ["-c:a", "flac"]),
                                       ("mp3", ["-c:a", "libmp3lame", "-q:a", "2"])]:
                album = destination / f"Gapless-{extension.upper()}"
                album.mkdir(exist_ok=True)
                split = index != 3
                title = f"Half {index}" if split else "Unsplit control"
                output = album / f"{index:02d} {title}.{extension}"
                run_ffmpeg("-i", pcm, *options, "-metadata", f"title={title}",
                           "-metadata", "artist=Videre Test Signals",
                           "-metadata", f"album={album.name}",
                           "-metadata", f"track={index}", output)
                if len(decode(output)) != len(part):
                    raise ValueError(f"Decoded sample count differs in {output}")
    print(f"Generated local FLAC and LAME MP3 albums with a join at sample {JOIN}.")


def decode(path):
    pcm = run_ffmpeg("-t", "60", "-i", path, "-map", "0:a:0", "-ac", "1",
                     "-ar", RATE, "-f", "s16le", "pipe:1")
    return np.frombuffer(pcm, dtype="<i2").astype(np.float64) / 32768


def align(reference, capture):
    reference = reference - reference.mean()
    count = len(reference)
    max_samples = len(capture) + count - 1
    fft_size = 1 << max_samples.bit_length()
    cross = np.fft.irfft(np.fft.rfft(capture, fft_size)
                        * np.conj(np.fft.rfft(reference, fft_size)), fft_size)
    sums = np.r_[0, np.cumsum(capture)]
    squares = np.r_[0, np.cumsum(capture * capture)]
    norm_squared = squares[count:] - squares[:-count]
    norm_squared -= (sums[count:] - sums[:-count])**2 / count
    norm = np.sqrt(np.maximum(norm_squared, 1e-9)) * np.linalg.norm(reference)
    similarity = cross[:len(norm)] / norm
    peak = int(np.argmax(similarity))
    correlation = float(similarity[peak])
    if correlation < MIN_CORRELATION:
        raise ValueError(f"No unambiguous match for a boundary anchor ({correlation:.3f}).")
    return peak, correlation


def evaluate(path, reference):
    capture = decode(path)
    if len(capture) < 2 * WINDOW:
        raise ValueError(f"Capture is too short: {path}")
    before = JOIN - 2 * WINDOW
    after = JOIN + WINDOW
    left, left_score = align(reference[before:before + WINDOW], capture)
    right, right_score = align(reference[after:after + WINDOW], capture)
    delta = (right - left) - (after - before)
    expected_join = left + 2 * WINDOW
    start = max(0, min(expected_join, expected_join + delta) - RATE // 100)
    end = min(len(capture), max(expected_join, expected_join + delta) + RATE // 100)
    boundary = capture[start:end]
    # Sustained output below 1% of the surrounding signal counts as silence.
    quiet_floor = 0.01 * np.sqrt(np.mean(capture[left:left + WINDOW]**2))
    total = np.r_[0, np.cumsum(boundary**2)]
    block = RATE // 1000
    quiet = (total[block:] - total[:-block]) < quiet_floor**2 * block
    edges = np.flatnonzero(np.diff(np.r_[False, quiet, False]))
    silence = max((end - begin + block - 1 for begin, end in edges.reshape(-1, 2)), default=0)
    return {
        "capture": str(path),
        "offsetSamples": delta,
        "offsetMilliseconds": delta * 1000 / RATE,
        "silenceSamples": int(silence),
        "anchorCorrelation": [left_score, right_score],
    }


def controls(reference, recordings, output):
    if len(recordings) < 3:
        raise ValueError("Measure at least three unsplit controls on the same route.")
    rows = [evaluate(path, reference) for path in recordings]
    offsets = [row["offsetSamples"] for row in rows]
    tolerance = max(abs(offset) for offset in offsets) + 1
    if tolerance > MAX_CONTROL_TOLERANCE:
        raise ValueError(f"Capture path is too variable: {offsets}")
    report = {"sampleRate": RATE, "joinSample": JOIN, "offsetToleranceSamples": tolerance,
              "silenceToleranceSamples": max(r["silenceSamples"] for r in rows) + 1,
              "controls": rows}
    with output.open("x", encoding="utf-8") as file:
        json.dump(report, file, indent=2)
    print(json.dumps(report, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("generate").add_argument("destination", type=Path)
    for action in ("controls", "split"):
        command = commands.add_parser(action)
        command.add_argument("reference", type=Path, help="generated 03 Unsplit control file")
        command.add_argument("tolerance", type=Path, help="controls JSON output / split JSON input")
        command.add_argument("captures", nargs="+", type=Path)
    arguments = parser.parse_args()
    if arguments.action == "generate":
        generate(arguments.destination)
        return
    reference = decode(arguments.reference)
    if len(reference) != 2 * JOIN:
        raise ValueError("Reference is missing decoded samples or is the wrong fixture.")
    if arguments.action == "controls":
        controls(reference, arguments.captures, arguments.tolerance)
        return
    limits = json.loads(arguments.tolerance.read_text(encoding="utf-8"))
    if limits["sampleRate"] != RATE or limits["joinSample"] != JOIN:
        raise ValueError("Control and split fixtures differ.")
    passed = True
    for capture in arguments.captures:
        row = evaluate(capture, reference)
        row["passed"] = (abs(row["offsetSamples"]) <= limits["offsetToleranceSamples"]
                         and row["silenceSamples"] <= limits["silenceToleranceSamples"])
        passed &= row["passed"]
        print(json.dumps(row, indent=2))
    if not passed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
