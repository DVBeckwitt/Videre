# ChocolateMoo53 EU compatibility

Checked November 20, 2026 against the Videre profile build installed on the
existing Android 16 NerdVPN test emulator. The test used a disposable profile
and the exact operator-listed French endpoint, `https://eu.yt.chocolatemoo53.com`.
Videre's advanced setup test accepted the instance. [Operator announcement](https://www.chocolatemoo53.com/eu-server/)

| Check | Result |
| --- | --- |
| Public stats, search, and three sampled metadata requests | HTTP 200 with valid JSON. Stats identified the software as Invidious. |
| Setup test video `dQw4w9WgXcQ` | Metadata returned nine thumbnail variants on the selected host and 27 adaptive formats. |
| Local DASH requests for `tV5UilNUYRY` and `jNQXAC9IVRw` | HTTP 302 to separate `eu.yt-comp*` subdomains on the operator's domain. |
| Audio samples | One proxied audio request redirected to a Companion host with HTTP 307. Another returned HTML. |
| Native Watch for `tV5UilNUYRY` | Title, artwork, recommendations and comments loaded. By 14.58 seconds after Play, Videre showed “Could not load the video” and Retry with the playhead at 00:00. |
| Native Music | Search returned a PSY result. The bounded test did not confirm advancing audio after selection. |

The public probes stopped before following cross-origin redirects and retained
no signed media URLs. The build tested restricted media to the selected Invidious origin.
The EU instance delegates media to separate Companion origins, a documented
Invidious deployment option. Serving the media and manifest at the selected
frontend's origin is one way to support players with a same-origin policy.
The EU instance remains outside the built-in picker. [Invidious Companion deployment](https://docs.invidious.io/installation/#advanced-improve-performance)

The emulator returned to the original Default profile with NerdVPN selected
and the saved playback record byte-for-byte intact. The temporary custom
entry exists only in the disposable acceptance profile.

Materialious 1.18.35 uses the selected instance's advertised DASH URL with
Invidious selected and YouTube fallback off. In its Android proxy path,
Materialious fetches the manifest with `local=true`, then supplies it to
Shaka and preserves absolute media addresses. This lets the player use the
operator's Companion route. Serving media nearby and the different startup
path can affect startup time. No matched Materialious timing comparison ran.
[Materialious player](https://github.com/Materialious/Materialious/blob/1.18.35/materialious/src/lib/components/player/Player.svelte#L689-L759) · [Manifest handling](https://github.com/Materialious/Materialious/blob/1.18.35/materialious/src/lib/player/manifest.ts#L4-L32)

## Issue 48 playback check

In a separate guest profile on the Android 16 x86_64 emulator, the issue 48
candidate loaded the metadata and comments for `tV5UilNUYRY`. With the default
empty companion list, the player showed the separate-host error at 00:00.
The manifest and sampled audio and video tracks all redirected to
`https://eu.yt-comp5.chocolatemoo53.com` during this check.

After that exact address was added in the account's **Media companion hosts**
settings, the same video played. The Android media session reported 2.527
seconds and then 6.476 seconds, and the visible player reached 00:08. The
operator can direct other videos to different hosts. The reporter’s instance
remains unknown. [Issue 48](https://github.com/DVBeckwitt/Videre/issues/48)

A controlled Android test also exercised an instance with a usable alternative
on its own server. Its DASH endpoint redirected to a second listening port,
but its audio and video tracks stayed on the original port. With no companion
approved, the player opened those tracks, reached 00:24 of the 30-second
video, and made zero requests to the second port.

The Android setup check also found different hosts for the same test video
(`dQw4w9WgXcQ`) on different runs. The prompt listed the exact addresses with
every box unchecked. Continuing without allowing any host saved an empty list.
In another run the prompt offered `eu.yt-comp4.chocolatemoo53.com` and
`eu.yt-comp5.chocolatemoo53.com`. After approval for only the first host,
the Android media session advanced from 4.463 to 16.120 seconds for that video.

On the final build, the first account in a fresh profile was offered
`eu.yt-comp1.chocolatemoo53.com` and `eu.yt-comp4.chocolatemoo53.com`.
Only the second host was approved. Adding another account for the same EU
instance completed without a second prompt. Both account settings showed
exactly the approved host.

A second profile received its own prompt for the same instance. This time
setup continued with no hosts approved. After restarting Videre, adding
another account in that profile completed without another prompt. Both
accounts in that profile showed an empty list.

After the playback and account-lifecycle regression fixes, the existing EU
guest account played the setup video with its previously approved host.
On the updated Android x86_64 build, the media session advanced from 1.583
to 7.833 seconds.

## December 5, 2026 media delivery check

The earlier [instance-switch check](instance-switch-and-sharing.md) reported eight HTTP 403 responses while sampling audio for `jNQXAC9IVRw` (“Me at the zoo”). A fresh comparison exercised that recording on the main and EU instances. The following are direct HTTPS observations from the Windows test host, independent of Videre. The metadata request used `local=true`, the selected companion and its matching preference cookie. Each media request used the URL returned by the API and each redirect used the server's Location. Account headers were confined to the frontend.

| UTC on Dec 5 | Frontend and request | Last public hop |
| --- | --- | --- |
| 16:49:30 | EU video details, companion 1 → 200 JSON. First 128 bytes of audio format 140 requested from the advertised delivery URL. | `eu.yt-comp1.chocolatemoo53.com` → 403 HTML |
| 16:49:31 | EU DASH manifest, ordinary GET → 302. | `eu.yt-comp2.chocolatemoo53.com/companion/api/manifest/dash/id/jNQXAC9IVRw` → 403 HTML |
| 16:49:33 | Main video details, companion 2 → 200 JSON. First 128 bytes of audio format 139 requested from the advertised `/videoplayback` URL → 307. | `yt-comp2.chocolatemoo53.com/videoplayback` → 403 HTML |
| 16:49:35 | Main DASH manifest, ordinary GET → 302. | `yt-comp4.chocolatemoo53.com/companion/api/manifest/dash/id/jNQXAC9IVRw` → 403 HTML |

All four refusals had `Server: nginx`, `Content-Type: text/html` and the same 146-byte stock nginx “403 Forbidden” page (recorded SHA-256 prefix `32f2fa940d4b4fe1`). The main audio URL's advertised expiry was still 17,962 seconds away. The DASH requests used no Range header. The signed URLs, account data and response bodies are excluded from the local receipt in `build/chocolatemoo-delivery/public-http.json`.

The visible failure for these requests is at the delivery hostname, after successful metadata extraction and before any media bytes. No application-specific refusal reason or request ID appeared in the sampled response headers or body. To identify which layer produced it, an operator can correlate the UTC times, host, route and recording above with the nginx access and error logs, including final and upstream status, and then the companion logs if nginx received an upstream 403. The public frontend and reference companion can forward upstream responses. [ChocolateMoo proxy](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/routes/companion.cr#L28-L42) · [Companion media proxy](https://github.com/iv-org/invidious-companion/blob/2476628b772d7a91322fe0a903ce577ba830e289/src/routes/videoPlaybackProxy.ts#L145-L165)

**Browser control.** In fresh anonymous Edge sessions, both watch pages returned HTTP 200 with a human-verification prompt. Neither page loaded a video element or requested media. This is a different response from the 146-byte media refusal. ChocolateMoo documents the website check and separately lists Videre as a supported API client. [Operator FAQ](https://www.chocolatemoo53.com/faq/)

**Android Watch.** The installed Videre 1.22.62 Beta 2 candidate played the same recording on the persistent API 36 emulator. A fresh profile used the EU instance, Backend 1, no instance backups and only the `eu.yt-comp1.chocolatemoo53.com` media host approval. Video details returned HTTP 200. Videre selected a DASH source on the EU frontend, displayed frames of the recording and advanced from 2.267 to 7.080 seconds while the Android audio track produced frames. The desktop DASH comparison followed the bare manifest advertised in JSON. Videre requests a local manifest from the frontend and may select different tracks. These observations do not identify which request attribute, route or upstream rule caused the desktop refusal. [Videre media URL handling](../../lib/player/media_source.dart) · [ChocolateMoo manifest routing](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/routes/api/manifest.cr#L1-L12)

**Android Listen.** After closing the player, disabling the playback cache and reopening the same recording, Listen opened a fresh 44.1 kHz audio track. Android reported 5,997 frames and then 650,739 on that track, about 14.6 seconds of audio. The EU profile had zero downloads. The app did not expose the HTTP status of each successful audio request.

**Android main/US.** With playback cache disabled and no backup instance, Watch attempted HLS and then played DASH on `yt.chocolatemoo53.com`. Media3 reported that it could not find a transport-stream sync byte in the HLS payload. The log did not give the HTTP status for that payload. During DASH playback the playhead advanced from 8.437 to 9.637 seconds and Android audio track 91 advanced from 349,248 to 439,552 frames.

**Client checks.** All 32 selected Flutter media-URL and redirect tests and all 50 selected Android JVM companion and byte-range tests passed. These checks cover signed query handling, redirect scoping, byte ranges and propagation of HTTP refusals. The Android playback results above came from the installed app. This investigation changed no playback code.

The local evidence directory `build/chocolatemoo-delivery/` contains `android.md` with screenshots, APK identity and cache conditions, `android-media-observations.json` with device samples, and `public-http.json` with the HTTP hops. The native log did not identify the final successful segment URLs or individual HTTP statuses. The emulator returned to its original Default profile and cache setting, and the isolated EU test profile was retained for replay.

## Tracing the persistent HTTP 500 on Beta 3

On December 5, 2026, we kept ChocolateMoo EU and Backend 1 selected in a guest QA profile, disabled playback caching, and used no backup instances. Before opening either recording, we selected the first ordinary video result for “NASA Artemis I launch” (`zctTKdQcmVA`) and “Blender Big Buck Bunny” (`aqz-KE-bpKQ`). “Me at the zoo” (`jNQXAC9IVRw`) served as a known control.

The method follows search, channel details, recording details, manifest, and media separately. Record the first failed operation and its actual status on Android. Repeat an HTTP failure once with the same selection, then compare the same public API call outside the app. For a manifest redirect, record the destination hostname and whether Android accepted it. A destination refused before a network request has no HTTP response from that host.

### Reproduced channel 500

In an unmodified Beta 3 Android build, searching for **Toto - Topic** and opening the channel `UCewH1MBbYlEZMWx3ZUNywyg` produced **Could not fetch data**. Channel details returned HTTP 500 twice, including a same-screen Retry. Between 19:33 and 19:36 UTC, the standalone channel-details and popular-uploads calls also returned HTTP 500, both with server default and with the Backend 1 preference. Every standalone error body had the same SHA-256. ChocolateMoo's JSON identified an upstream YouTube API response with status 500. The channel's own recording `v5v7s24mkZg` returned HTTP 200 for video details. The Artemis uploader's channel also returned 200.

The EU stats endpoint identified build `2026.12.05-957d725`. In this release, the channel listing calls the upstream browse endpoint. On a failed response, the HTTP helper includes the upstream status in its error. Operator-side logs are needed to explain why the upstream browse call failed for this channel. [Channel listing](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/routes/api/v1/channels.cr#L165-L172) · [Upstream response handling](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/yt_backend/youtube_api.cr#L603-L616)

### Routing during video startup

The EU video-details API returned HTTP 200 with format metadata for the two search results and the zoo control. All 30 Artemis adaptive-format URLs and all 40 Blender adaptive-format URLs named companion 1. A frontend-only GET for each DASH manifest with the Backend 1 preference returned HTTP 302. The Artemis redirect named companion 3, the Blender redirect named companion 5, and the zoo redirect named companion 4. The comparison stopped at the frontend response.

The deployed middleware returns early for `/api/manifest/` before applying the companion preference. In the absence of a selected companion, the DASH handler samples one from the configured list. The server-side correction is to carry the selected companion through to the manifest redirect. A regression check can assert that the same recording's metadata and manifest both use the chosen companion over repeated requests. [Early return](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/routes/before_all.cr#L48-L59) · [Companion selection](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/routes/before_all.cr#L98-L107) · [DASH redirect](https://github.com/chocolatemoo53/invidious/blob/957d7250175e74f99ac42a663ebdb972ddbe1815/src/invidious/routes/api/manifest.cr#L11-L13)

For a positive playback control, the same native tracing build opened the zoo recording on the main/US account with the playback cache disabled. The frontend returned 307 on its media route, and the native client received HTTP 200 and 206 from the approved US companion 3. The playhead advanced from 11,000 to 13,968 ms while the same Android audio track advanced from 15,993 to 127,948 frames. On EU, the first diagnostic runs of Artemis and Blender remained paused at zero and emitted no native media requests in the capture window.

A second local diagnostic build recorded the Dart decisions for the same EU Artemis search result. At 19:47 UTC, Android opened Watch, admitted the recording to its queue, and requested the DASH manifest. The frontend returned 302 to companion 2. Only companion 1 was approved. Videre rejected the redirect before contacting companion 2. The fallback found at least one advertised track on an approved companion, but its URL filter requires tracks to be on the frontend itself. It rejected that track, produced no manifest, and reported a separate-host failure before handing the source to Media3. A second Play on the same screen received 302 to companion 3 and reached the same failure. Neither playback attempt returned HTTP 500. [Manifest redirect handling](../../lib/player/dash_manifest_resolver.dart) · [Fallback track selection](../../lib/player/states/video_player.dart)

On the client, a potential repair is to accept already-approved companion tracks when building the Android fallback and keep the existing permission checks on each media request. A repair would need to demonstrate that a complete audio/video pair plays while unapproved hosts remain unreachable. The traced recording and channel are public test cases. The reporter's own failing request was unavailable.

The local evidence in `build/trace-500/` includes `public-api.jsonl`, `toto-search-events.json`, `dart-artemis-stages.txt`, `android-report.md`, and the two temporary trace overlays. The overlays recorded status, route category, and allowlisted host labels. For the standalone comparison, `compare_public.py` supports `choose`, `details`, `channel`, and frontend-only `manifest` operations. Afterward, the original Beta 3 APK was restored and verified by hash. The emulator returned to its Default profile with playback stopped and the cache re-enabled.

## Beta 4 playback and channel verification

On December 5, 2026, an independent guest session selected Backend 1 on `eu.yt.chocolatemoo53.com` and reproduced both Toto - Topic errors outside Videre. The two JSON responses reported an upstream YouTube API 500 and had the same SHA-256 `a187eeef1b43ece4fd5149d22d65b5e23ea944860f8f80db863f36fcd63d67d2`. These timestamps and the channel ID identify the requests for comparison with the operator's frontend and upstream logs.

| UTC | Frontend GET | Status |
| --- | --- | --- |
| 20:10:06 | `/api/v1/channels/UCewH1MBbYlEZMWx3ZUNywyg?local=true` | 500 |
| 20:10:07 | `/api/v1/channels/UCewH1MBbYlEZMWx3ZUNywyg/videos?sort_by=popular&local=true` | 500 |

On Beta 3, controlled playback tests reproduced a second frontend request after an approved redirect and an empty player source after a blocked redirect with a usable approved track pair. With the candidate fix, the native player receives the exact approved signed manifest or a manifest containing the instance's permitted audio and video tracks. An absent grant or an incomplete track pair still prevents that fallback. [Redirect tests](../../test/player/dash_manifest_resolver_test.dart) · [Player tests](../../test/player/video_quality_test.dart)

The stock Android profile build of `1.22.62-beta.4+60990` ran on the existing API 36 x86_64 emulator with the playback cache disabled. On EU, the guest profile selected Backend 1, had no instance backups and approved only `eu.yt-comp1.chocolatemoo53.com`. The tester opened each public search result and tapped Watch once. Both recordings resumed and rendered changing images while Android's 48 kHz audio track advanced.

| Recording | Playhead | Audio frames on the same track | Visible change |
| --- | --- | --- | --- |
| Artemis, `zctTKdQcmVA` | 17.941 to 29.012 s | 101,184 to 609,280 | Rocket engines ignited |
| Big Buck Bunny, `aqz-KE-bpKQ` | 23.144 to 33.441 s | 79,424 to 971,584 | Bird on a branch to sunlit tree and burrow |

The same stock build and first-tap test also passed on the main/US profile, with no backup instance and its existing companion approvals. Artemis advanced from 1.132 to 11.445 seconds with 496,128 additional audio frames. Big Buck Bunny advanced from 1.247 to 11.269 seconds with 484,160 additional audio frames. The US frontend's HLS source produced a parser error during both runs. The Big Buck Bunny log identified the succeeding DASH source on `yt-comp2.chocolatemoo53.com`.

During US search and navigation, the client recorded a video-details 500 at 20:22:24 UTC, followed by a 200 at 20:22:26 without a manual retry. The log redacts the recording ID. Independent guest requests for Artemis and Big Buck Bunny at 20:24:26 and 20:24:28 returned 200 with the matching IDs. Attribution of the earlier US 500 remains open.

## Distinguishing Watch and Music audio replay

On December 10, 2026, the published DASH stream for Big Buck Bunny
(`aqz-KE-bpKQ`) on EU Companion 1 replayed earlier audio at the 10- and
20-second boundaries in Watch. The same recording's adaptive audio file
contained the expected passage at those offsets. Videre uses the audio and
video files' byte indexes when both are available for this Watch route.

Music opens an adaptive audio file from the selected instance's
`local=true` recording metadata. It preserves permitted signed media URLs
and honors the selected companion. Materialious 1.18.35's Android playback
also preserves the instance's delivery URLs, by rewriting its local manifest
for Shaka. The earlier Materialious comparison exercised Watch.
[Materialious Android playback](https://github.com/Materialious/Materialious/blob/1.18.35/materialious/src/lib/components/player/Player.svelte#L689-L759) · [Videre Music sources](../../lib/player/audio_playback_sources.dart)

A separate Music regression opens a prepared source and simulates Android
reporting a blocked redirect ten seconds into playback. Recovery previously
identified sources by URL alone. The prepared source and the source allowed
to follow the redirect shared that URL, so recovery selected the failed
source again. The regression checks that the next attempt uses the existing
approval, resumes at the native player's last position, and stops retrying
when those choices have been exhausted. A second case rewinds from 37
seconds and verifies that recovery resumes at the measured one-second
position after the seek.
[Music recovery tests](../../test/player/audio_backend_playback_recovery_test.dart)

An Android API 36 instrumentation test loads a ten-second audio prefix
from Media3's disk cache, then requests the next bytes. The restricted
source hits the redirect denial on both attempts. The companion-enabled
source reads the exact requested bytes, and the decoder renders audio
past 11 seconds after opening at 10 seconds.
[Android transport fixture](../../packages/videre_proxy/android/src/androidTest/kotlin/com/github/dvbeckwitt/videre/proxy/SocksPlaybackDeviceTest.kt)

Companion 1 also handled a seek differently on the public Rick Astley
control (`dQw4w9WgXcQ`, Opus 251). It returned its entire 3,433,755-byte
file for a request beginning at byte 329,635. Skipping that prefix produced
the expected bytes. The first 26 seconds of decoded audio matched Companion
2 exactly. This response increases transfer cost when seeking.

On the saved Android API 36 emulator, the exact Big Buck Bunny Music link
opened the full Music player with Repeat off, automatic quality and EU
Companion 1 selected. The Beta 3 and patched APKs both played the expected
passage through source seconds 10 and 20, first from zero and then after a
deliberate seek back to zero. Two matchers independently located the
passages in the recorded Android audio. On the patched APK, the ordinary
matcher bracketed the post-seek boundaries at 9.92–10.09 and 19.95–20.12
seconds. Neither matcher found an uncommanded return to earlier audio.

Opening the official Rick Astley song from Music Search also passed all
four crossings on both APKs. On the patched build, Android decoded Opus
for Rick Astley and AAC for Big Buck Bunny. Each recording retained more
than 41 seconds of audible output after its seek. The original Music loop
report supplied no recording ID or audio sample, so these public controls
and the controlled recovery failure bound the result.

## Local replay checks on December 26, 2026

An Android 16 emulator reproduced a repeat at 11 seconds with a deliberately
incorrect disk entry. The position advanced through the affected interval.
The test put the opening tone at a later offset using the previous cache
format (`r5`). It counted positive crossings in one second of decoded audio
starting at 11.25 seconds.

| Ordinary playback | Previous cache | Fresh profile |
| --- | ---: | ---: |
| Before separating the cache formats | 200 Hz | 1,000 Hz |
| After separating the cache formats | 1,000 Hz | 1,000 Hz |

Online playback now reads and writes the new format. Older complete songs
remain available for explicit offline selection. A listener can still hear
an error already present in an old offline copy. The separate HTTP fixture
tests shortened responses labeled `application/mp4` and `application/webm`
on resume. It requires the requested four bytes after revalidation.
[Disk and decoder test](../../packages/videre_proxy/android/src/androidTest/kotlin/com/github/dvbeckwitt/videre/proxy/PlaybackCacheDeviceTest.kt) ·
[Range test](../../packages/videre_proxy/android/src/androidTest/kotlin/com/github/dvbeckwitt/videre/proxy/MediaRangePlaybackDeviceTest.kt)

In a separate Music run, the [local fixture](audio-loop.md) produced 619.9
seconds of samples accepted by the Media3 audio sink. The checker identified
615.4 seconds of markers. The only whole-second jumps matched deliberate
seeks from about 26 seconds to zero and from 41 seconds to 120. During AAC
decoder recovery, the final and replacement buffers started at 343.595
seconds, a possible one-frame overlap. The animated clock briefly reached
349.267 seconds. A regression now checks that a confirmed decoder error
corrects the displayed time without issuing a seek.

The independent player control had gaps in the emulator's output recording.
The sample comparison therefore covers the decoder before Android mixes
the sound. It cannot establish continuous speaker output or identify which
failure occurred on the reported phone.

## US and EU Music regression pass

On December 10, 2026, Android API 36 ran Dart `4fe54be4` with the installed
Videre `1.22.66-beta.3+61020` native player. Each isolated guest session used
the selected US or EU frontend, its Companion 1, and no backup instance.
Repeat was off and the existing playback cache was enabled. Each trial
started at zero and sought from about 24 seconds back to 4 seconds once.
Two waveform matchers compared the captured Android audio with the
retained 26-second references. Both detected the known 10- and 20-second
replays in the earlier published-DASH control.

| Frontend | Recording | Android source | Initial 10 s and 20 s | After seek 10 s and 20 s |
| --- | --- | --- | --- | --- |
| US | Rick Astley | Opus 251 | Passed | Passed |
| US | Big Buck Bunny | Opus 251 | Passed | Passed |
| EU | Rick Astley | Opus 251 | Passed | Passed |
| EU | Big Buck Bunny | AAC 140 | Passed | Passed |

The two matchers found the expected passages at all 16 crossings and no
unintended jump back to earlier audio in the matched portions. This pass
exercised the Music player. The Watch follow-up used Flutter regression
tests for same-instance comment pagination, comment avatar routing, and
artwork approval changes while a pinned Watch remained open.

## December 18, 2026 companion routing review

ChocolateMoo's operator lists Videre as a supported public API client,
subject to the service's rate limits, and suggests changing backend or
trying later when playback fails. Invidious distinguishes its private
companion connection from the public address serving media. Its
metadata cache can retain the selected companion until expiry. ChocolateMoo's
fork honors a valid one-based `companion` parameter on API requests as an
explicit selection. Ordinary selection instead consults the working-companion
list and can switch a failed backend. Its health check tests a configured
backend endpoint and reported status, so a working backend does not establish
that an individual recording's audio URL returns media. The DASH and
latest-version routes can redirect to the selected public companion, and the
companion proxy passes through upstream responses. Videre should preserve
the signed media URLs from the selected response and respect approved media
hosts, access refusals and server retry delays when refreshing playback.
[Operator FAQ](https://www.chocolatemoo53.com/faq/) ·
[Upstream companion configuration](https://github.com/iv-org/invidious/blob/1ee5530ccedf75aa52080643df472249d0807105/config/config.example.yml#L56-L74) ·
[Explicit API selection](https://github.com/chocolatemoo53/invidious/blob/dd7f4dfaaeaa1955f677a4b825f8c28528375add/src/invidious/routes/before_all.cr#L185-L235) ·
[Health-aware selection](https://github.com/chocolatemoo53/invidious/blob/dd7f4dfaaeaa1955f677a4b825f8c28528375add/src/invidious/routes/before_all.cr#L294-L334) ·
[Companion health check](https://github.com/chocolatemoo53/invidious/blob/dd7f4dfaaeaa1955f677a4b825f8c28528375add/src/invidious/helpers/companion_status.cr#L107-L140) ·
[DASH route](https://github.com/chocolatemoo53/invidious/blob/dd7f4dfaaeaa1955f677a4b825f8c28528375add/src/invidious/routes/api/manifest.cr#L2-L14) ·
[Latest-version route](https://github.com/chocolatemoo53/invidious/blob/dd7f4dfaaeaa1955f677a4b825f8c28528375add/src/invidious/routes/video_playback.cr#L270-L281) ·
[Companion proxy](https://github.com/chocolatemoo53/invidious/blob/dd7f4dfaaeaa1955f677a4b825f8c28528375add/src/invidious/routes/companion.cr#L30-L42)

Two anonymous EU `local=true` metadata requests with automatic companion
selection returned HTTP 200 JSON. The returned audio URL (itag 251) was
requested with `Range: bytes=0-1023`, with at most one permitted HTTPS
redirect and a 1,024-byte media read limit.

| UTC | Public recording | Audio response | Watch manifest sample |
| --- | --- | --- | --- |
| 14:40:06 | Rick Astley, `dQw4w9WgXcQ` | Frontend 307 to Companion 3, then HTTP 206 `audio/webm`, range 0–1023 of 3,433,755 bytes. The sampled bytes had a WebM header. | EU HLS HTTP 200, recognizable playlist. |
| 14:40:11 | Big Buck Bunny, `aqz-KE-bpKQ` | Companion 1 HTTP 200 `audio/webm`, range ignored. The sampled 1,024 bytes had a WebM header. | EU DASH 302 to Companion 1, then HTTP 200, recognizable MPD. |

Neither response advertised a combined progressive stream in the metadata.
No `Retry-After` header was observed. The checks sampled manifest text and
audio prefixes; no manifest segments were read. Compared with the earlier
HTTP 403 observations in this document, the two controls establish that some
audio delivery succeeded at the time of this check. They do not establish
uninterrupted playback, request-specific causes of the earlier failures, or an
instance-wide success rate. The sanitized local receipt, transcribed from
the probe outputs, is `chocolatemoo-eu-bounded-probe-20261218.json` (SHA-256
`57af0de6beb678a48b3c1b8da98b06e899dd6f3e13fb4ad4fe1e1521532b2c19`).
