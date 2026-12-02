"""End-to-end regressions for the Android fixture recording checker."""

import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import wave

import numpy as np


CHECKER = Path(__file__).with_name("check_audio_loop_capture.py")
RATE = 48000


def tone(marker, seconds=1.0):
    """Use the fixture's independent low and high tones at native capture rate."""
    t = np.arange(round(seconds * RATE)) / RATE
    low = 320 + 20 * (marker % 32)
    high = 1120 + 25 * (marker // 32)
    return np.rint(6000 * (np.sin(2 * np.pi * low * t) + np.sin(2 * np.pi * high * t))).astype("<i2")


def unidentified(seconds):
    # This tone is audible but carries neither fixture frequency.
    t = np.arange(round(seconds * RATE)) / RATE
    return np.rint(6000 * np.sin(2 * np.pi * 2000 * t)).astype("<i2")


def sequence(markers):
    return np.concatenate([tone(marker) for marker in markers])


class AudioCaptureTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)

    def record(self, samples):
        path = self.directory / "capture.wav"
        with wave.open(str(path), "wb") as stream:
            stream.setparams((1, 2, RATE, 0, "NONE", ""))
            stream.writeframes(samples.tobytes())
        return path

    def packet_capture(self, samples, frame_size, pts="PTS"):
        source = self.record(samples)
        capture = self.directory / "capture.mka"
        subprocess.run(
            ["ffmpeg", "-v", "error", "-nostdin", "-i", str(source),
             "-af", f"asetnsamples=n={frame_size}:p=0,asetpts={pts}",
             "-c:a", "pcm_s16le", str(capture)],
            check=True, timeout=30,
        )
        frames = json.loads(subprocess.check_output(
            ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_frames",
             "-show_entries", "frame=pts_time,nb_samples", "-of", "json", str(capture)],
            timeout=30,
        ))["frames"]
        starts = np.array([float(frame["pts_time"]) for frame in frames])
        sizes = np.array([int(frame["nb_samples"]) for frame in frames])
        offsets = starts - starts[0] - (np.cumsum(sizes) - sizes) / RATE
        raw = subprocess.check_output(
            ["ffmpeg", "-v", "error", "-nostdin", "-i", str(capture), "-map", "0:a:0",
             "-c:a", "copy", "-f", "s16le", "pipe:1"],
            timeout=30,
        )
        self.assertTrue(raw == samples.tobytes(), "Container changed the audio samples")
        return capture, offsets

    def check(self, path, *options, succeeds):
        result = subprocess.run(
            [sys.executable, str(CHECKER), str(path), "--minimum-seconds", "5", *options],
            capture_output=True, text=True, timeout=45,
        )
        details = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0 if succeeds else 1, details)
        self.assertNotIn("Traceback", details)
        return details.lower()

    def test_continuous_markers(self):
        self.check(self.record(sequence(range(8))), succeeds=True)

    def test_fixture_with_leading_and_trailing_silence(self):
        # At these two offsets the classifier window overlaps a digital floor
        # at its leading or trailing edge, respectively.
        for prefix in (0.214375, 0.294):
            with self.subTest(prefix=prefix):
                samples = np.concatenate((np.zeros(round(prefix * RATE), dtype="<i2"),
                                          sequence(range(8)), np.zeros(RATE // 3, dtype="<i2")))
                self.check(self.record(samples), succeeds=True)

    def test_silent_blocks_inside_first_and_last_fixture_windows(self):
        samples = sequence(range(8))
        samples[RATE // 20:RATE // 20 + 1024] = 0
        samples[-RATE // 20 - 1024:-RATE // 20] = 0
        report = self.check(self.record(samples), succeeds=False)
        self.assertIn("silent output during playback: 2 intervals", report)

    def test_silence_between_other_recorded_sound_and_fixture(self):
        pause = np.zeros(round(0.8 * RATE), dtype="<i2")
        samples = np.concatenate((unidentified(0.214375), pause, sequence(range(8)),
                                  pause, unidentified(0.2)))
        self.check(self.record(samples), succeeds=True)

    def test_too_short_for_requested_coverage(self):
        report = self.check(self.record(sequence(range(3))), succeeds=False)
        self.assertRegex(report, r"insufficient|too short|minimum")

    def test_declared_seek(self):
        samples = np.concatenate((sequence(range(5)), np.zeros(RATE // 4, dtype="<i2"),
                                  sequence(range(32, 39))))
        self.check(self.record(samples), "--seek", "4:32", succeeds=True)

    def test_extra_silent_block_near_declared_seek(self):
        samples = np.concatenate((sequence(range(5)), np.zeros(1024, dtype="<i2"),
                                  unidentified(0.12), np.zeros(RATE // 3, dtype="<i2"),
                                  sequence(range(32, 39))))
        report = self.check(self.record(samples), "--seek", "4:32", succeeds=False)
        self.assertIn("silent output across seek", report)
        self.assertIn("silent output during playback: 1 interval", report)

    def test_two_explicit_repeats_then_clear(self):
        seek_pause = np.zeros(RATE // 3, dtype="<i2")
        samples = np.concatenate((sequence(range(7)), seek_pause, sequence(range(2, 7)),
                                  seek_pause, sequence(range(2, 18))))
        self.check(self.record(samples), "--loop", "2:6", succeeds=True)

    def test_unexpected_backwards_transition(self):
        samples = sequence([*range(7), *range(2, 9)])
        report = self.check(self.record(samples), succeeds=False)
        self.assertRegex(report, r"6s? to 2s?|6\s*(?:->|→)\s*2")

    def test_split_overlong_marker(self):
        samples = np.concatenate((sequence(range(3)), tone(3, 1.05), unidentified(0.30),
                                  tone(3, 1.05), sequence(range(4, 9))))
        report = self.check(self.record(samples), succeeds=False)
        self.assertRegex(report, r"held|too long")

    def test_short_split_within_one_marker(self):
        samples = sequence(range(8))
        start = 3 * RATE + round(0.38 * RATE)
        gap = unidentified(0.24)
        samples[start:start + len(gap)] = gap
        self.check(self.record(samples), succeeds=True)

    def test_one_silent_output_block(self):
        samples = sequence(range(8))
        offset = 3 * RATE + RATE // 4
        samples = np.concatenate((samples[:offset], np.zeros(1024, dtype="<i2"), samples[offset:]))
        report = self.check(self.record(samples), succeeds=False)
        self.assertRegex(report, r"silence|silent|zero")

    def test_long_silence_within_one_marker_is_not_a_hold(self):
        samples = sequence(range(8))
        offset = 3 * RATE + RATE // 2
        samples = np.concatenate((samples[:offset], np.zeros(2 * RATE, dtype="<i2"), samples[offset:]))
        report = self.check(self.record(samples), succeeds=False)
        self.assertIn("silent output during playback", report)
        self.assertNotRegex(report, r"unexpected audio|held")

    def test_packet_timestamp_jump_preserves_pcm(self):
        capture, offsets = self.packet_capture(sequence(range(8)), 960, r"PTS+gte(T\,4)*0.25/TB")
        self.assertAlmostEqual(max(np.diff(offsets)), 0.25, places=3)
        report = self.check(capture, succeeds=False)
        self.assertRegex(report, r"timestamp|packet clock|pts")
        self.assertNotRegex(report, r"unexpected audio|marker [0-9]+s held")

    def test_matroska_timestamp_rounding(self):
        capture, offsets = self.packet_capture(sequence(range(8)), 1024)
        self.assertAlmostEqual(np.ptp(offsets), 2 / 3000, places=6)
        self.check(capture, succeeds=True)

    def test_temporary_packet_clock_drift(self):
        # Gradually introduce 20 ms of drift from t=2 to 3, then remove it by t=4.
        capture, offsets = self.packet_capture(
            sequence(range(8)), 960, r"PTS+max(0\,0.020-0.020*abs(T-3))/TB",
        )
        self.assertAlmostEqual(max(offsets), 0.020, places=3)
        self.assertLessEqual(max(abs(np.diff(offsets))), 0.0010001)
        self.assertAlmostEqual(offsets[-1], 0, places=6)
        report = self.check(capture, succeeds=False)
        self.assertRegex(report, r"timestamp|packet clock|pts")
        self.assertNotRegex(report, r"unexpected audio|marker [0-9]+s held")


if __name__ == "__main__":
    unittest.main()
