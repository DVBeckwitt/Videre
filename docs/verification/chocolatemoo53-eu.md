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
