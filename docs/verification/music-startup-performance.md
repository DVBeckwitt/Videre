# Music startup performance and Android regression checks

December 13, 2026 · Candidate based on Videre `0ce3ab62` (1.22.71 Beta 3)

On the Android 16 `Videre_NerdVPN_Test` emulator, a controlled tap that reused
finished song details reached player readiness in 0.30 s. A tap with a fresh
lookup reached readiness in 2.49 s with a 2.15 s server delay. A complete audio
cache hit reached readiness in 0.20 s and made no recording or audio request at
the tap. In the same fixture, a stalled audio open retried after 12.07–13.13 s
from the first open. A transfer still receiving data once a second reached
playback on its first attempt.

## Controlled Android playback

The test app used Videre's Music UI and player, Android's Media3 decoder, and a
loopback server with scripted metadata and audio delays. The runner checked
server requests, advancing native playback, and captured synthetic tones at the
emulator's audio output. Readiness refers to the player event. Retry intervals
come from the server's clock, measured from the first audio request to the next.

| Scenario | Observed result |
| --- | --- |
| Fresh lookup and ready details | The fresh tap took 2.49 s to ready. Preparing another song's details took 2.15 s before the tap, then 0.30 s to ready with one lookup in total. A response marked `private, no-store` caused a fresh lookup on tap and took 2.47 s to ready. |
| Complete cached audio | The first play took 0.24 s to ready on this fast fixture. After verifying the cache was complete and playing another song, a normal replay took 0.20 s to ready. The server counted one metadata lookup and one audio open across the first play and replay, and both emitted the expected tone. |
| Two formats, first one stalled | The second format opened after 12.07 s, without another metadata request. An in-progress queue preload promoted to a selection used the second format after 12.11 s, also with one lookup. |
| One format stalled | A tap using prepared details refreshed the same song once and opened the new stream after 12.13 s. The cold player refreshed once and opened it after 13.13 s. Tap-to-ready times were 12.48 s and 14.22 s, respectively. |
| Slow transfer and retry disabled | The slow transfer delivered 17 chunks of 384 bytes about a second apart. It reached ready in 17.28 s using one lookup and one open. With automatic retry disabled, a stalled stream waited for the fixture to release it and reached ready in 18.91 s using one lookup and one open. |

All 13 scripted scenarios passed across the two fixture builds. Other checks
covered a buffered queue handoff (0.03 s to ready), crossfade continuity, rapid
selection while an earlier open stalled, background media pause and resume,
and selection through the Music collection on both phone and TV layouts. On
the TV layout, D-pad focus on the play control left the song lookup idle. Moving
focus to the song prepared its details before selection. The phone and TV
selections each reused one completed lookup and opened audio only after
selection. Both layouts ran on the phone emulator.

The main run used source manifest `03`. Build `04` added a redundant mounted
check before the audio-quality message and reran Back and quality selection. The
original Back assertion expected the collection page to close. The corrected
check pressed Back 289 ms after the tap while metadata was held. The opening
player dismissed, the collection stayed visible, and the chosen song advanced
in the mini player. A second Back left the collection. Selecting a different
quality after cached playback opened the requested format with a 0.4 s gap in
captured audio during the switch.

## Anonymous live sample

Eight distinct public songs played through the anonymous DVBeckwitt Invidious
instance on the same emulator. Four taps requested details at selection. For the
other four, the fixture prepared the intended song immediately before tapping
and waited for its details. All eight advanced at the native player with one
successful recording lookup and one audio open each. All four prepared taps
reused those details. The sample measured the native playhead, with subsequent
advancement of at least 400 ms confirming the first observed progress.

| Case | Songs | Mean preparation before tap | Mean tap to ready (range) | Mean tap to observed progress (range) |
| --- | ---: | ---: | ---: | ---: |
| Details requested at tap | 4 | — | 3.71 s (2.73–5.86 s) | 4.27 s (3.26–6.35 s) |
| Prepared details reused | 4 | 1.99 s (1.69–2.14 s) | 0.78 s (0.71–0.84 s) | 1.47 s (1.36–1.71 s) |

The first tap started a cold player. The remaining fresh taps averaged 2.99 s to
ready. The two groups used different songs, with the server cache left in place.
The prepared group deliberately selected the prepared result. The measured
1.99 s is pre-tap work that can overlap browsing. Typical savings and the
likelihood of preparing a user's eventual choice remain unmeasured. The public
sample used native progress as its playback measure. Audio output was captured
only for synthetic tones.

Earlier Beta 3 measurements on the same AVD found a mean 2.40 s recording lookup
and 3.40 s to ready over 12 ordinary public taps. About 71% of the time to
readiness was spent on the recording lookup. In a separate early-lookup
experiment, four of 17 taps were still opening audio at the 24 s cutoff. All
four later played on ordinary retry. The time between runs, player restart, and
possible server caching limit what that earlier recheck can establish.

## Admission and validation

- Flutter tests exercised opt-in, the queue-buffering switch, paused Music
  history, Wi-Fi-only admission, public eligibility, visibility, foreground
  state, scrolling, TV focus, and the limits of one active lookup and six
  starts per minute. Service tests exercised cache policy and expiry, session
  changes, unfinished preparation, instance cooldowns, and cross-origin
  redirects.
- Playback tests exercised incomplete or incompatible cached audio, eviction
  during open, and route changes before prepared or cached audio becomes
  audible. Native instrumentation passed 58 checks across playback cache,
  media ranges, and audio error position. The separate JVM suite passed 541
  checks.
- The canonical offline suite passed 8,015 tests, with six skipped. Format
  checked 1,324 files. Strict analysis reported zero issues. The 225 nonfatal
  library diagnostics matched the baseline. The Android emulator launcher
  (11), release script (16), signing (10), feedback (52), and validation helper
  (5) checks also passed.
- The three Windows profile APK builds passed for `armeabi-v7a`, `arm64-v8a`,
  and `x86_64` using JDK 21, NDK 28, and existing FFmpeg outputs whose locked
  sources matched. The opt-in public Invidious catalog suite passed all 10
  cases. The localhost Invidious suite requires the repository's Nix setup and
  was unavailable on the Windows host and its Ubuntu WSL environment.

## Reproduction and scope

Use the repository-pinned Flutter SDK and Android prerequisites in the
[README](../../README.md). The ordinary local checks are run with
`submodules/flutter/bin/dart.bat tools/validate.dart` on Windows. For the native
fixture, start the persistent AVD with `tools/start_test_emulator.ps1` and use
the isolated x86-64 debug fixture, Python with NumPy, platform-tools ADB,
scrcpy, FFmpeg, and the synthetic tones and helpers in `build/music-native-beta3`.
Build, installation, and instrumentation commands are in the local
`build/music-perf-acceptance/README.md`. With the isolated fixture installed and
the production app idle, run the cases from the checkout using new output
directory names.

```powershell
python -B build/music-perf-acceptance/run.py repeat-local
python -B build/music-perf-acceptance/run.py repeat-public live
```

The fixture used an in-memory profile and a temporary ADB reverse port. The
production app's signed-in account and paused playback position were preserved,
and the runner restored the foreground app and removed its port.

Local evidence is in `build/music-perf-acceptance/frozen` (build `03`) and
`build/music-perf-acceptance/finalchecks` (build `04`). The `source-*.json` and
`hash-*.json` files record source and installed artifact fingerprints. The
offline suite and profile builds are recorded in `build/music-perf-final.log`
and `build/music-perf-profile.log`. The two earlier timing reports are in
`build/music-native-beta3`. The fixture results cover Android 16 emulator
playback and D-pad behavior. Physical phones and TVs, signed-in streaming
performance, and playback latency in the production APK remain outside these
measurements.
