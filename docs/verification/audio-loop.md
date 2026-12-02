# Android audio loop check

The fixture has a different two-tone signature for every second and a visible
clock in its low-resolution picture. Compare Android's captured sound with the
expected second sequence. The recording also shows whether the visible clock
moved when the sound changed.

## Set up the fixture

Use Python 3, NumPy, FFmpeg (including ffprobe) and scrcpy with Android audio capture. Start the
persistent test AVD with `tools/start_test_emulator.ps1` and use a separate
Videre test profile. The scrcpy `output` source captures Android's mixed audio
with the launcher's default host audio setting.

```powershell
$fixture = Join-Path ([IO.Path]::GetTempPath()) "videre-audio-loop-$([Guid]::NewGuid())"
python tools/audio_loop_fixture.py generate $fixture
python tools/audio_loop_fixture.py serve $fixture --port 18864 --stale-range-once
```

In another terminal, run `adb -s emulator-5596 reverse tcp:18864 tcp:18864` and
add `http://127.0.0.1:18864` as the first instance for Video and Music in the
test profile. Leave **Repeat off** and set speed to 1× with pitch unchanged.
Search for **Fixture Audio Loop** in each activity. The Watch URL is
`http://127.0.0.1:18864/watch?v=FxtAudio001`.

## Record and compare

Run this command for each scenario. Use `cold-watch`, `warm-watch`, or `music`
as `$case` and start playing as soon as scrcpy reports that recording has
started. An optional screen recording for visual comparison can use the same
command with `.mkv`, omitting `--no-video`.

```powershell
$capture = Join-Path $fixture "$case.mka"
scrcpy -s emulator-5596 --no-window --no-control --no-video --no-playback `
  --audio-source=output --require-audio --time-limit=620 "--record=$capture"
```

| Scenario | Actions during capture | Audio and request evidence |
| --- | --- | --- |
| Cold Watch | Play the picture from the beginning at 180p. Around 0:40, seek forward to 2:00 and then let playback continue. | Run `python tools/check_audio_loop_capture.py $capture --seek 40:120`. In `receipts.ndjson`, check that a `stale: true` response to a nonzero media request was followed by a `no_cache: true` response for those same requested bounds. The second response should start at the requested offset. If the fault was never served, record only ordinary playback coverage. |
| Warm Watch | Close and reopen the same clip on the same instance at the same quality. Return to 0:00 and pause before capture if the player resumes. At around 1:05, seek to 2:10, into a portion played in the cold run. | Run `python tools/check_audio_loop_capture.py $capture --seek 65:130`. Compare the media receipts with the first run. If the origin serves the seek again, report the observed transfer and leave warm-cache reuse unverified. |
| Music | Open the clip from Music Search from 0:00. Turn on **Show music video** if available. Mark A around 0:25 and B around 0:31, watch two or three rewinds, then choose **Exit A–B repeat** and let playback continue. | Run `python tools/check_audio_loop_capture.py $capture --loop 25:31`. Use the actual A and B timestamps shown in the app if they differ. The audible markers should return to A during the explicit loop and continue past B after clearing it. With paired video enabled, compare the visible clock at the same rewinds. |

Use the observed source and destination times if a deliberate seek lands away
from its target. Keep the original capture, the recorded action times and the
corresponding server receipts. Run the checker on the original container so its
frame timestamps are available. The checker examines up to the first 660 seconds.
The default ten-minute check requires markers spanning at least 600 seconds and
at least 528 seconds of directly identified tones.

- **Recorded frame timestamps.** The checker compares each frame's presentation
  time with the time implied by all preceding decoded samples. A variation larger
  than one tick of the container's audio clock fails the check, even if the drift
  disappears by the end. A WAV exported from another recording has sample-based
  timestamps and can only verify the samples retained in that export.
- **Decoded samples.** The checker reads the samples in order and preserves their
  pitch. It reports unexpected forward and backward marker jumps, markers held
  across more than 1.6 seconds, and gaps of more than two seconds between
  observations. Fragments of one marker count as one encounter. The hold check
  excludes measured silence, and the coverage calculation counts only directly
  identified fragments.
- **Silent output.** During audible fixture playback, the checker flags any
  interval of at least 15 ms within four counts of silence in the 16-bit mono
  analysis signal. It reports the pause spanning a declared seek or A–B jump
  separately. Nearby silent blocks and gaps over two seconds still count as
  failures. The checker excludes a digital floor extending to either end of the
  recording. It still checks for internal interruptions throughout the first
  and last windows that contain an identified tone.

An interrupted recording establishes a failure somewhere in the measured path.
To locate it, compare the same fixture and recording method in an independent
Android player and check Android's playback underrun counters. A flattened
audio export or an advancing player clock cannot recover missing capture timing.
Run `python tools/check_audio_loop_capture_test.py` to verify the checker against
generated audio and timestamp controls.

After the run, stop the fixture server and remove its reverse mapping with
`adb -s emulator-5596 reverse --remove tcp:18864`. The procedure does not clear
playback caches or account data.
