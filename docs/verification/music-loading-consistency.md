# Music loading and consistency

December 13, 2026 · Baseline `027d187f` · Android 16 x86-64 emulator

The first usable search result and the time to finish the entire page are
different measurements. This change makes the first song available sooner.
It also cuts the wait for an allowed alternate when the primary backend
fails. The [2.5-second initial audio buffer](music-startup-openings.md) is
unchanged.

## Search and playback

An isolated debug app used the Music screen, player, and synthetic AAC audio
on the persistent test emulator. The loopback server returned six candidates
and held the sixth detail response for 3.35 seconds. Each run used fresh IDs.
The screen observer recorded the first visible song and the last result built
on the same device clock. In these six trials the runner waited for the full
page before tapping. Each issued one search, six detail GETs and one media
GET. Positive native position and the recording's output tone confirmed play.

| Elapsed from opening the screen | Original | Revised |
| --- | ---: | ---: |
| First visible song, three runs | 5,139 / 4,799 / 4,934 ms | 1,272 / 1,912 / 1,551 ms |
| Mean time to first song | 4,957 ms | 1,578 ms |
| Median time to first song | 4,934 ms | 1,551 ms |
| Median time to last row | 4,946 ms | 5,134 ms |

The old screen waited for the whole page. Its first-row observer used the
original row layout with the default Dart transport. The revised run used
Videre's HTTP overrides. The test driver changed because the row keys changed.
Three additional old-build trials with production HTTP overrides recorded
the completed page at 4,939, 4,814 and 4,853 ms. The legacy screen published
all six rows together. Those trials used the accessibility label for the
tap after the new row-key observer could not find the old key.
The last row was slightly slower in the revised trials.
These small samples illustrate a deliberately slow final result. They do
not establish the real-world mean or P95.

In a separate early-tap run on the final build, the first song appeared in
1,537 ms. The server observed its audio request 1,428 ms before the last
verification response. The initial request for the last song closed
when playback took priority. Once playback advanced, the still-visible page
retried that one unfinished check. This took seven detail requests and one
media request. The page finished in 4,445 ms.
The extra GET is a possible cost of prioritizing playback.

Reopening the same Music-only query in the same session displayed the prior
song in 272 ms. The server held the live refresh for 2,701 ms. The updated
last row appeared after 3,230 ms. A separate early-tap run displayed the
cached song after 265 ms and selected it before refresh. Only the intended
recording played. Public collection and artist preview controls were checked
in Flutter tests.

## Automatic recovery on Android

Both builds used the production HTTP overrides, one instance and two allowed
backends. The same instance always received the first request on saved
backend A. The table gives one controlled run per case per build. Dispatch
uses server elapsed time from the first detail GET to the start of B. Playback
uses the app's elapsed time from selection to positive native position.

| Primary behavior | Dispatch before | Dispatch after | Playback before | Playback after |
| --- | ---: | ---: | ---: | ---: |
| HTTP 503 after about 400 ms | 2,260 ms | 476 ms | 4,624 ms | 2,469 ms |
| 7.4-second stall after three healthy starts | 15,013 ms | 3,014 ms | 16,520 ms | 4,314 ms |

In both cases the original tried A twice and then B. The revision tried A
once and then B. In the stall case the server observed the primary socket
close at 2,996 ms, before the alternate arrived. The correct recording played
in each run. The [Music guide](../music.md) describes when these fallbacks
are available.

For a rapid change of selection, the original request stayed open through
the server's response after 7,403 ms. The revision closed the abandoned
request 466 ms after dispatch, 62 ms before the replacement GET arrived. Only
the replacement opened media. The runner checked for connection closure on
the server and separately calibrated its observer with a deliberate close.
A direct DNS, TCP or TLS open can still finish in the underlying shared client.
If cancelled during that phase, the late request handle is aborted before
sending the GET.

## Queue preparation and playback progress

The original Music watchdog polled every two seconds. Waiting for two such
samples could make a cached successor wait about four seconds. This was
reproducible in the cached crossfade tests. The revised Android startup
checks the native playhead at about 200 and 750 ms, then uses the regular
watchdog. The same source and progress checks still apply. A new test holds
the first native position at zero, checks that prefetch remains paused, then
advances it and requires the cached successor to be staged within three
seconds.

For a separate stress case the runner waited for playback of A and for a
pending metadata request for B. It invoked either manual selection or the
automatic Next path, then released B's details 30 ms later. This is a forced
advance while B is unprepared. Each path used exactly one B detail request
and one B media open. Both recordings advanced in order.

- Manual selection had no detected gap. The ordinary already-buffered queue
  also passed the no-gap check.
- Forced automatic Next with fades disabled failed the no-gap check. Captured
  output showed 0.4 seconds of silence in the final run and 0.5–0.6 seconds
  across three runs before early sampling. Silence was measured in 100 ms
  windows, with three consecutive quiet windows counted as a gap.
- In that automatic case, the interval between the runner's first native
  output observation and the app confirming progress fell from a median of
  3,710 ms over three runs to 498 ms in one final run. This moves the point
  at which optional work can resume. Earlier sampling itself does not make
  a decoder produce sound sooner.

### Natural end of a song

In a separate control the first song ran to its actual 6.016-second end.
The server held B's details until after that point. Neither build received
a queue command. The original measured gaps of 1.0 and 1.0 seconds. The
revision measured 0.9 and 1.1 seconds. Both averaged 1.0 second at 100 ms
resolution. Each trial sent two B detail requests and opened B's audio once.
The runner's check for a buffered successor timed out after B was already
playing. The native playhead, automatic selection and recorded tones showed
that both songs played. These trials show a remaining wait when the next
song is unavailable at the end of the current one.

## Reproducible metadata comparison

The same Flutter test exercised the original and revised `Service` with an
in-memory profile and a scripted HTTP client. This experiment measures modeled
metadata wait alone. It excludes the search screen, decoder, network variability
and playback. The six failures in 40 starts are a test input. The mix of actual
server responses determines the savings for listeners.

The test issued 40 distinct public Music selections with a new activity route
and startup budget per selection, starting at index zero. Both backends belonged
to one instance, with A preferred and B allowed. Each response advanced the
injected clock, as did the service's normal retry delay.

- A normally responded in `750 + (137 * index) % 501` milliseconds.
- At indices 7, 17, 27 and 37, A always returned HTTP 503 after 1,100 ms.
  At indices 12 and 32 only its first request returned that error.
- B returned the requested song after 800 ms. No response directed the client
  to wait. Each case checked the first route, returned video ID and final route.

| Metric | Original | Revised |
| --- | ---: | ---: |
| Correct songs | 40/40 | 40/40 |
| HTTP requests | 50 | 46 |
| Mean | 1,383 ms | 1,113 ms |
| Median | 1,026 ms | 1,026 ms |
| P95, nearest rank | 4,000 ms | 1,900 ms |

The 34 healthy selections followed the same path. Four persistent failures
went from A → A → B to A → B. Two transient failures went from A → A to
A → B, which means a healthy alternate can be used even when the preferred
route would have recovered on a second attempt. The saved preference stays
unchanged.

For real-world measurements, the opt-in [Music startup summary](../music.md)
shows mean, median and P95 for decoder readiness and confirmed playback
progress. Review failed and abandoned starts alongside successful times.

## Remote and revision checks

An early TV trial retained focus on the song but did not activate it with a
synthetic Center press after programmatic focus. A widget regression now
checks Select and the exact song in the routed player after an artist inserts
above the row. The final Android test navigated away and back using the
direction keys, checked the focused song button, then pressed Center once.
Flutter received Select down and up. One media request opened, native
playback advanced after 2,592 ms and the capture contained only the expected
tone. The original query ran once. A second catalog lookup used a different
query.

The Android QA package was isolated from the installed app. SHA-256 prefixes
identify the old build with the app's normal HTTP client (`af7628bd6c35`),
the preview and cache trials (`41cf6d88e7d0`), the queue checks before early
sampling (`cbe021656f86`) and the final build (`a11c04fd3493`). The 1,081
tracked inputs matched the Music optimization snapshot. The timing runs
preceded the release review of access errors, backup eligibility, queue
cancellation and the stable version update. The device timing tests use the
controlled server above.
The separate public Invidious catalog test checks functionality only.
