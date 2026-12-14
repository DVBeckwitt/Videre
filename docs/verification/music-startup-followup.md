# Music startup follow-up

December 13, 2026 · Candidate based on `e4b4a049` · Android 16 x86-64 emulator

Videre can now set up Android's audio player while a fresh details request is
in progress and switch earlier from a stream that delivers zero bytes when
another audio-only format is available. The trials retained the full Music
details request and the 2.5-second initial audio buffer. See the
[earlier startup report](music-startup-performance.md) for the first pass.

## Recording details and the initial buffer

Six public recordings were requested with and without a proposed `fields`
list, alternating request order on one anonymous Invidious instance. All 12
responses were HTTP 200. All six projected responses failed the combined check
for a playable recording response containing only requested top-level fields.
Five pairs had identical compressed and decoded body sizes. Across six pairs,
the compressed payload fell from 65,370 to 65,101 bytes, a 0.41% reduction.
Waiting for response headers accounted for over 97% of the summed request time.
Reading the response body took 0–33 ms per request. Existing filtering and
playback-only requests remain in use. One instance and six recordings give
limited coverage of how other servers handle field selection.

The buffer fixture used fresh Android players, one progressive AAC recording,
and the same forward, back, and rebuffer settings. Its decision criterion was
at least 150 ms saved on paced media with no additional interruptions.

| Scripted delivery | 2.5 s initial buffer | 1.25 s initial buffer |
| --- | --- | --- |
| 0.4 s of audio about every 0.33 s | Ready at 2.27 and 2.39 s. No dropout. | Ready at 1.40 s in both runs. No dropout. |
| 1.7 s of audio, followed by a 3 s pause | Ready at 3.39 and 3.42 s. No dropout. | Ready at 0.67 and 0.64 s. Both runs rebuffered after starting, with 0.8 and 1.0 s of captured silence. |

The first 2.5 s paced run took 8.72 s to ready. The server logged a 6.37 s gap
before its first payload burst, outside the scripted delivery pattern. That
result remains in the evidence and was excluded from the paced comparison. The
matched repeat took 2.39 s. The pause case reproduced actual dropouts with the
shorter threshold and zero audio underruns with 2.5 s, so the app keeps 2.5 s.

## Cold player setup

Each build started five fresh app processes on the same AVD. The loopback
server held song details for 2.15 s and the player opened the same synthetic
audio in each run. Reported times are medians in milliseconds.

| Fixture build | Tap to native player creation | Request to details response | Details response to ready | Tap to ready | Tap to first positive native position |
| --- | ---: | ---: | ---: | ---: | ---: |
| Earlier build 04 | 2,836 | 2,230 | 1,030 | 3,440 | 3,844 |
| Follow-up build 05 | 388 | 2,250 | 770 | 3,310 | 3,725 |
| Follow-up build 06 | 382 | 2,280 | 890 | 3,330 | 3,656 |
| Final build 07 | 365 | 2,240 | 940 | 3,340 | 3,626 |

Build 05 began creating the player before the details request in these trials.
Build 06 began after the request and reused the prepared player in all five.
The short successful browse join exposed a remaining issue. Build 06 initialized
a player while waiting for an already-sent lookup, then discarded it and
initialized a second when the reply arrived. Build 07 schedules silent
initialization only after a fresh foreground details request is sent. A 60 ms
delay lets a quick response cancel setup. If a joined request exceeds its
200 ms wait, the fresh request can still take the normal preparation path.

Build 07 reused the prepared player in all five cold trials. Compared with
build 04, it created the player about 2.47 s earlier. Mean time to ready went
from 3.49 s to 3.31 s and the median went from 3.44 s to 3.34 s. The ranges
overlapped (3.31–3.85 s and 3.21–3.42 s) with five runs per build. The median
first positive native position came 0.22 s earlier. The player setup overlapped
the held response. A matched tap-to-sound timing was outside this trial.

## Browse preloading, recovery, and measurement

- The build 06 runner selected a song after scrolling to a deeper row and
  tested phone and TV selection. The completed details were reused once.
  On build 07, a successful join used one metadata request and initialized one
  player. It reached ready in 1.22 s. A late join made a fresh foreground
  request, initialized one player, and reached ready in 1.40 s using the newer
  reply. The counters recorded one joined reply used in the first case and one
  unused preload in the second. The runner deliberately tapped after the
  fixture lookup started and released the successful reply after observing the
  join to control timing. Build 07 repeated the scroll and TV checks. Changing
  songs during cold setup released the first player's allocation, and only the
  replacement song's tone reached the captured output.
- With a second allowed audio-only format, the requests for the replacement
  format began after 8.12 s when headers were held on build 07. The same
  two-format scenario took 12.07 s in the earlier pass. Headers without a
  body led to a replacement after 8.10 s. Sending one byte before the stall shifted
  the replacement to 12.21 s. With automatic reconnect off, the original source
  played when the fixture released it, with one audio open. The cold
  single-format case opened a refreshed stream after 13.10 s. The build 06 slow
  transfer that kept receiving data reached readiness on one open in 17.32 s.
- The opt-in measurement summary records ready and confirmed progress times
  on the device for manual starts and automatic Music queue transitions. The
  fixture also polled the native playhead and captured only synthetic tones.
  The app checks progress about every 2 s. A quick tap can close an attempt as
  abandoned before that check confirms advancement even when the track briefly
  emitted audible sound. Ready, positive position, and confirmed progress are
  distinct observations.

## Anonymous public playback

Six of eight attempted selections advanced on the same anonymous public
Invidious instance. All four ordinary selections played. One first-format open
stalled. The player tried the next format 8.25 s after starting that open.
Another played after a metadata retry returned HTTP 200 following HTTP 503.
Two of four selections with attempted preloads played and reused their prepared
details. The other two received HTTP 500 or 503 during the selection and never
opened audio. Separate details requests for both original recording IDs also
returned HTTP 500. Search on the same instance found matching official uploads
under different IDs. The eight attempts above count the exact IDs used in the
original run.

Among the starts, ordinary selections reached ready in 3.01–13.23 s and
first positive native position in 3.69–13.89 s. The two preloads that played
took 1.91–2.22 s before the tap. They reached ready in 0.81–1.36 s after the
tap and first positive native position in 1.59–2.12 s. The fixture deliberately
selected the song it had prepared, and the groups used different recordings.
These ranges describe the successful starts in this small sample. The runner
observed native playback position and recorded no public audio.

A separate two-song control used the build 07 application source and selected
the matching official uploads. Both reused prepared details, made one metadata
request and one audio open each, and advanced. They reached ready in 2.53 s and
1.33 s after selection. The original eight-attempt result and the later control
are recorded separately in `live07` and `live08`.

## Validation and reproduction

Builds 06 and 07 covered 20 distinct controlled scenarios in addition to
the five-run cold timing series. All 16 build 07 fixture cases passed. The
build 06 regression batch covered complete cache replay, quality changes,
queue handoff, fades, Back, and background controls. Explicitly switching the
quality of a cached song produced a 0.6 s gap in the captured audio. The final
native instrumentation passed all 58 playback cache, media range, and audio
error position checks. The fixture runner restored the signed-in production
app in the foreground with the same paused position and removed its test port.

Windows profile builds passed for `armeabi-v7a`, `arm64-v8a`, and `x86_64` with
JDK 21. The existing FFmpeg build matched the locked source hash, and the native
libraries in the APKs were verified. Formatting checked 1,326 files. Strict
analysis passed and the 225 nonfatal library diagnostics matched `e4b4a049`.
The canonical offline suite passed 8,053 tests with six skipped. The fresh
JVM suite passed 541 checks and the opt-in anonymous Invidious catalog suite
passed all 10 cases. The feedback tests (52, Node 24.22.1), release helper (16),
signing (10), emulator launcher (11), and validation helper (5) passed. The
localhost Invidious check requires `nix-shell`, which was unavailable on Windows
and WSL.

The local evidence is under `build/music-fields-optimization` and
`build/music-startup-pass2`. The latter contains the runner instructions in
`README.md`, the cold summaries, the native results, and the source and APK
fingerprints. Build 07's installed app and instrumentation APKs matched those
fingerprints. Reproduction uses the pinned Flutter SDK, an isolated debug app
on the Android 16 AVD, synthetic tones, scrcpy audio capture, and FFmpeg analysis.
The D-pad scenario used the app's TV layout on the phone emulator. Physical
devices and signed-in service latency remain outside these measurements.
