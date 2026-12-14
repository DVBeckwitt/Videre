# Music startup on Android

December 13, 2026 · Based on `ad5ba832` · Android 16 x86-64 emulator

This pass keeps the 2.5-second initial buffer from the
[previous trials](music-startup-followup.md). The new audio option starts
off. The [Music guide](../music.md) describes the controls and data use.

## Method

The isolated debug app used the production Music player and transport on
the persistent Android test emulator. A loopback server controlled the
timing of song details and AAC audio independently. Each trial used fresh
song IDs. The server logged request order and byte ranges. Flutter traces
measured selection to decoder readiness. Positive native position and
captured output tones provided separate checks that playback advanced and
the intended recording was audible. The audio analysis used 100 ms windows
and flagged at least 300 ms of silence after playback started. The first
positive position is a sample, so it can lag audible onset.

The audio comparison required at least 150 ms saved with no new gap. The
stall test required at least a second saved, one extra range at most, and
no interruption when the original recovered first. These tests measure
specific delays under controlled conditions. The share of actual taps that
hit a preload, the cost of incorrect predictions and real server delays
will affect the average change for listeners.

## Preloading the opening

In three matched pairs on build r2, the server delayed the first media
range by 1.15 seconds. Both modes had prepared details. The runner
selected the prepared song after its preload completed, alternating which
mode ran first. All times below are milliseconds from selection.

| Measurement | Details only | Details and opening |
| --- | ---: | ---: |
| Ready, by pair | 2410, 2340, 2340 | 1110, 1280, 1070 |
| Mean time to ready | 2363 | 1153 |
| Median time to ready | 2340 | 1110 |
| First observed positive native position, by pair | 2753, 2628, 2632 | 1311, 1712, 1315 |
| Mean time to first observed positive position | 2671 | 1446 |

Mean time to ready fell by 1.21 seconds (51%). All six runs used one
metadata request, played the expected tone and had no detected gap after
audio began. With the option off, no audio arrived before selection. With
it on, every run fetched bytes 0–262143 before selection, then started the
next request at 262144. The app moved the first transfer before the tap.
These savings depend on predicting the right song with enough lead time.

## Visible results

In the TV layout, the time from focus to the app's request trace was
435 ms on r2 and 444 ms on r4. Only the focused row qualified. In the phone
search test, an initial tap at the center of the accessibility group hit
the artist byline. Tapping the song title on the same r2 build used the
preloaded details, reached ready in 1.12 seconds and played the expected
tone with one details request. On r4, the app's request trace followed
the first fully visible leading song by 867 ms. That interval includes
visibility detection and admission as well as the 300 ms dwell. The
selected song reached ready in 1.09 seconds. A row below the initial
viewport triggered no lookup until the runner scrolled it into view.
Selecting that row used its one prepared response and reached ready in
1.72 seconds.

## Contested lookups

The server held the first lookup for a visible song until it received the
second, foreground request. It then returned one response after 80 ms
and the other after 1.65 s. Distinct generation markers on the media URLs
identified which response supplied playback. A successful handoff can save
time when the first request finishes soon after the 200 ms join window,
but both metadata requests have already been sent.

In build r2 both reply orders played the correct song. The foreground-win
test failed because a retired preload produced an unknown-fault trace.
Both runs also created a silent player, released it while it was still
starting up, and created a second player. Build r4 distinguishes a retired
browse response from a failure. It defers silent initialization for 200 ms
after dispatch when there is still competition. Ordinary requests retain
the 60 ms grace period. Neither timer blocks a response from reaching the
player. A response just after the grace period can still race initialization.

On r4, both response orders created one native player and played exactly
one stream, with no fault in either trace. When the original lookup won,
the player used generation 1 and counted one joined preload used. When the
foreground lookup won, the player used generation 2 and counted one unused
preload. The earlier valid reply supplied the media URL in each case.
Build r3 stopped at a compile error in the test driver's visibility probe.
The driver was corrected before r4.

## Stalled opens

On r2, with the first format delivering zero bytes and Wi-Fi openings enabled,
the first request for an allowed alternate began 4.08 seconds after the
original media open. It fetched bytes 0–262143. The foreground reader
continued at byte 262144 at 4.76 seconds. The alternate was ready 5.12
seconds after selection and the incoming tone reached the output. In a
second trial the original recovered after 5.3 seconds while the alternate
was still waiting for headers. Only the original format played. When the
alternate server later tried to write, the socket had closed.

With preloading off and a proven partial alternate already in the cache,
Videre switched after 4.56 seconds and requested only the suffix starting
at byte 295000. There was no speculative network request in this case.
The eight-second zero-byte fallback remains available when the early
check finds no usable alternate. A stream that has delivered payload is
ineligible for both early paths.

| Matched zero-byte scenario | First alternate request after media open | Ready after selection | First observed positive position |
| --- | ---: | ---: | ---: |
| Option off, uncached alternate, r4 | 8.09 s | 8.44 s | 8.94 s |
| Option on, uncached alternate, r4 | 4.10 s | 4.78 s | 5.13 s |

Each r4 condition ran once with another song already playing. The
opted-in run used an additional bounded range, resumed at byte 262144
after 4.41 seconds and saved 3.66 seconds to ready. The existing song
played through the wait in both cases.

With the option on, sending even one byte on the first stream prevented
the early probe. The ordinary idle fallback opened the second format at
12.19 seconds. A separate slow stream delivered 384 bytes per second for
17 seconds. Videre stayed on the original request and reached ready at
17.37 seconds.

## Returning to a partially cached song

The first rapid A → B → A trial switched away before Videre recorded native
advancement for A. That tap required a second lookup. In the confirmed trial
with a two-minute public cache lifetime, the server delivered the first
295,000 bytes of A. The runner waited for the player's progress check, played
B and returned to A. The cache reported a partial opening. Videre reused A's
details 20 ms after selection, requested bytes 295000–550309 and played the
second A tone. Each song needed one details request. The first open and
repeat also differed in decoder state, so their timings cannot isolate the
effect of metadata reuse.

## Cancelling a visible-song preload

The first scroll test missed its 1.3-second limit measured from launching a
host swipe command. It included the delay before the app started scrolling.
The repeat measured from Flutter's scroll-start event and retained the
2.5-second hard cutoff from the host action. The server wrote 32 KiB, made
its last successful write 1.248 seconds after scroll start, and observed a
closed connection 1.605 seconds after the host action. Only the replacement
song was audible. Server writes through ADB forwarding can include bytes in
transit. This check cannot measure exactly how many bytes reached the app.

On unmetered Wi-Fi with both options enabled, a private, no-store details
response produced zero audio before the tap. Selecting the song triggered
a new details request and one media open, followed by native advancement. A
separate run supplied the app with an online, non-Wi-Fi signal while the
audio option was on. No audio was requested before the tap. The JVM tests
also changed the worker's route predicate during a request. Neither test
physically switched a device from Wi-Fi to cellular. Sockets follow system
routing to respect proxy and VPN settings, so cancellation can lag a
route change until Android reports it.

## Fallback selection

A deterministic Dart test gave two automatic fallback backends equally
good health and reliability, with simulated response times of 1,200 and
300 ms. After three qualifying observations per backend, Music selected
the faster fallback. Both orderings made two requests, starting with the
same saved choice. Watch kept its original order. The timing difference
is a test input. This test establishes the selection logic only.

## Regression checks and reproduction

The final ordinary cold-start case reused the silently initialized player
and reached ready at 3.24 seconds with a 2.15-second details delay. The
queue test played the expected two tones with 1.7 seconds of overlap and
no gap. The rapid selection and background controls test paused and
resumed the selected song and verified that output frames advanced.
Manually changing quality on a cached recording produced a
0.6-second gap, also seen in the previous pass. The paired preload and
stall tests did not change quality mid-playback.

The canonical offline run passed 8,095 tests with six skipped. It started
before the final lookup and initialization changes. After those edits,
the pinned Flutter SDK checked formatting for 1,330 files, passed strict
analysis and passed 764 focused tests including both new decoder timing
cases. All 225 nonfatal library diagnostics matched the baseline after
removing line numbers. All ten opt-in public Invidious catalog checks
passed. They exercise a live catalog, while the startup timings above
use a controlled media server.

The final Android instrumentation run passed 64 tests covering playback
cache (42), media ranges (14), audio error position (2) and native
player disposal (6). All 16 r4 app scenarios passed. The installed test
APKs matched the build hashes. The runner stopped the test app, removed
its port mapping and restored the signed-in app at its original paused
position.

Windows with JDK 21 passed 546 JVM tests and produced profile APKs for
`armeabi-v7a`, `arm64-v8a` and `x86_64`. Each APK contained the expected
Flutter and FFmpeg libraries for its architecture. The existing FFmpeg
build's source lock matched the repository lock. Validation helper (5),
emulator launcher (11), release helper (16), signing (10) and feedback
relay tests (52 on Node 24.22.1) also passed. The localhost Invidious
suite requires `nix-shell`, unavailable here. Hosted Linux checks and a
fresh FFmpeg source build were outside this local run.

Local evidence is under `build/music-startup-pass3`, with reproduction
commands in its `README.md`. The `early` directory retains exploratory
results. The `frozen` and `correctedSearch` runs used r2. The directories
starting with `final` used r4. Each scenario records server requests,
player traces and analysis of captured synthetic audio. The tests used
the app's TV layout on an Android phone emulator. Physical devices,
signed-in service performance and real-world average startup times
remain unmeasured.
