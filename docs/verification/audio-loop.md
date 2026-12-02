# Android audio loop check

The fixture has a different two-tone signature for every second and a visible
clock in its low-resolution picture. Compare Android's captured sound with the
expected second sequence. The recording also shows whether the visible clock
moved when the sound changed.

## Set up the fixture

Use Python 3, NumPy, FFmpeg and scrcpy with Android audio capture. Start the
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
corresponding server receipts. The checker requires a ten-minute span of
identified fixture sound. It reports unexpected backwards or forwards jumps,
long holds and gaps between markers. An advancing UI clock alone cannot pass
this check.

After the run, stop the fixture server and remove its reverse mapping with
`adb -s emulator-5596 reverse --remove tcp:18864`. The procedure does not clear
playback caches or account data.
