# Music selection acceptance for 1.22.71 Beta 3

The comparison starts at `a3bf41bf73c0fe8d783dd290625cd9e0c8e2d971`. The
baseline already includes the 1.22.71 feed repairs. The candidate adds the
following checks to the offline regression suite.

| Area | Behavior exercised |
| --- | --- |
| MUS-01 · Diagnostics | A selection ending before native advancement records cancellation or failure. READY and first progress are separate events. Tests check redaction, session changes and late callbacks. |
| MUS-02 · Original recording | After a structured missing response on A, an eligible search-verified B gets the original ID. Tests cover revoked authority, cooldown, playback-only grants and ambiguous HTTP 404. |
| MUS-03 · Alternate recordings | An open failure can advance to the next confident candidate from the same search. The tests cover direct selection and queue playback, recording-specific failures, route-wide failures and uncertain matches. |
| MUS-04 · Stream admission | Integer bitrate, absent modification time and relative same-instance media URLs are accepted where permitted. Repeated signed query fields retain their order. Separate checks exercise download identity and native transport. |
| MUS-05 · Startup | Tests hold a native open, then hold READY with the playhead at zero. They exercise recovery, pause, buffering, focus changes, cancellation and retention of the previous decoder. |
| MUS-06 · Automatic selection | Search, voice, Discover and radio tests exercise restricted, zero-length and upcoming rows, version identity and recording evidence. |
| MUS-07 · Recording identity | Conflicting distributor credits override an apparent Topic-channel match. Tests cover album and collaborator evidence, version changes and two- and five-second duration boundaries. |
| MUS-08 · Availability | A definitively missing replacement can recover its original. Tests exercise manual pins, duplicate playlist occurrences, profile scope, saved songs and transient failures. An older playlist or saved song that discarded the original ID before this release cannot reconstruct it. |
| MUS-09 · Shared retry budget | Metadata reads and decoder opens share a deadline and operation limit. Cases include repeated HTTP 503, explicit Retry-After, a refused media source and a subsequent format or route. |
| MUS-10 · Previews | An eligible format of the same recording can recover preview playback. Tests check decoder retirement, cancellation, and the handoff from preview to full-song playback. |

The matched selection experiment reports first simulated progress, correct
recording starts, requests, opens and abstentions. Its p50 and p95 times include
Windows scheduling and scripted transport delays. [Fixture and comparison](music-selection-comparison.md)

## Live Invidious comparison

The candidate passed all 10 catalog tests against the documented anonymous
DVBeckwitt instance. Localhost passed 10 of 16 tests on both the unchanged
baseline and the candidate. The same six cases failed in both runs. The local
server answered search but returned HTTP 500 on recording details and playlist
insertion. Both runs logged Companion proof-of-origin token validation failures.

Each localhost run started a fresh Docker setup using Invidious
`2.20261114.0`, PostgreSQL 14, stock Companion, the repository configuration
and the repository's test-user seed. The public suite ran with both media-proxy
preferences. These tests exercise metadata and playlist endpoints. Android
audio-output checks use the persistent test device.

## Android setup and observation

The persistent `Videre_NerdVPN_Test` Android 16 phone emulator kept its
existing account, library and settings. Its previous Videre installation used
the local QA certificate. Android rejected the official update because the
installed certificate differed. The published beta.1 and the official beta.3
APK passed verification against the same release certificate.

For the data-preserving update, the test copy used the installed QA signer.
Payload verification compared the length, compression method and SHA-256 of
every ZIP entry apart from signing records, including the manifest, Flutter
assets and native libraries. The official APK remained available separately for
signature, package, alignment and artifact checks.

The deterministic Android driver uses distinguishable tones and opening
markers, held catalog replies, the app's player and a real Media3 decoder.
A lossless capture of the emulator output measures the signal from each
recording. A rapid-tap control also records a tap during a missing-song request
to distinguish Android's tap sound from the selected audio. Settings and
ordinary browse, background and media actions are exercised in the installed
release payload.

The local universal APK had Android version code `610320` and SHA-256
`82637a3f38681fda921f157f8d3a4591d9691b80ea856e90f99472dd9e76f454`. Its
QA-signed copy matched all 776 payload entries, including 44 native libraries
and 138 assets. The QA copy had SHA-256
`a170f8891fa1fa234db260b79b2d507fcc36185871adf494da7665a718d0dccc`.
Hosted release artifacts are built separately.

On the phone emulator, a selected on-device song kept playing after an immediate
Back while the library remained visible. On the TV fixture, a D-pad press chose
the focused History entry. Android Back arrived 129 ms later. History stayed
visible during another 5.13 seconds of held metadata and after playback began.
The capture measured 4.9 seconds of audible overlap and consecutive opening
markers 0 through 36. The TV fixture set TV mode before creating the player,
as production does. The screen and audio device for both runs were the phone
AVD.

Two online selections on the signed-in Music route returned HTTP 200 without
an admitted audio source. One selection had three HTTP 200 responses across
the configured playback routes. This led to a regression test that reproduces
the responses and checks that the final diagnostic reports no playable
rendition. On the separate anonymous DVBeckwitt route, the documented public
transport control yielded four audio renditions and a same-origin HTTP 206
WebM range response. The isolated Android driver then played the public
control anonymously. The active audio output advanced from 7,616 to 65,280
frames. The signed-in Music route and the anonymous origin are separate
measurements.

## Release-payload results

The production phone UI preserved separate ready and loading durations of
three and six seconds across restart. Both settings started at Off and were
restored to Off after testing. In the installed release payload, Back was sent
34 ms after choosing an existing on-device song. The library remained visible
and the same output track advanced from 11,968 to 53,312 frames. A second
selection with Off changed the recording, retired the previous audio track
and kept one output track active. Audio continued in the background. Android
media pause and resume were acknowledged, and frames advanced after resume.
Home, For You, Subscriptions refresh, Manage subscriptions and Downloads
opened successfully.

| Android audio case | Observed result |
| --- | --- |
| Ready at tap, three-second crossfade | Both tones exceeded 10% of their reference level for 2.4 s. The mix had no silent gap. |
| Loading at tap, six-second crossfade | The previous recording stayed audible through the held response. Both tones exceeded 10% for 4.9 s. |
| Both durations Off | Audio switched directly with no measured overlap or gap. |
| Immediate phone Back during held metadata | Back was sent 78 ms after the tap. Results remained visible and the previous song continued through the fetch and native startup. The incoming markers started at zero and remained consecutive. |
| Structured HTTP 410 and HTTP 200 with no usable stream | Each kept the current song audible. Android traces ended with `missingRecording` and `noRendition`, respectively. |
| Rapid second selection | The cancelled song made no media request and never became the active recording. Its carrier residual after calibration was 0.12%, below the 2.5% threshold. The newer selection played. |
| Background media pause and resume | On the quiet-host repeat, system controls produced 2.0 seconds of silence matching the pause interval, with consecutive recording markers after resume. |

TV D-pad editing and tablet two-pane Settings search also passed on the phone
AVD using the corresponding presentation modes.

All 11 playback and layout cases passed. The Android test runner reported 80
method starts and finishes across six suites. It recorded 78 passes and two
skipped real-Orbot cases that require external configuration. The adb wrapper
expired after 160 seconds on the combined repeat. Method-level runner events
and the device's completion record provided the final counts.

The overlap times use 100 ms analysis windows and a 10% amplitude threshold.
They measure the portion of each ramp with both sources above that threshold.
The recordings use the phone emulator's audio output. Physical headset, HDMI
and loudspeaker behavior were outside this acceptance run.

## Host checks

The Windows candidate used the locked dependencies, the pinned Flutter 3.35.3
SDK and JDK 21. Three profile APKs and the signed universal release APK built
locally. Verification checked the universal signing certificate, package,
version, each ABI, compressed JNI entries, FFmpeg libraries, 16 KiB alignment,
notification resources and bundled release notes. The local FFmpeg files used
the repository's locked source list.

All 541 native JVM tests passed across the app, proxy, recommendations and
audio plugin. The Windows release helper passed 16 checks, the signing
verifier 10, the feedback service 52, the test emulator launcher 11 and the
Dart validation helper five.

The final `dart tools/validate.dart` run checked formatting for 1,321 files
with zero changes. Source analysis reported 225 nonfatal diagnostics. Strict
regression analysis was clean. The offline suite passed 7,970 tests and
skipped six opt-in catalog cases. The live catalog results are reported above.

At the default Windows concurrency, two repeat runs hit file operation
deadlines in the recap image and two download tests. Each passed on its own.
The final full run used a process-local Dart test configuration with two
workers and the original test targets and deadlines.
