# Music and Watch instance comparison

On December 1, 2026, anonymous HTTPS checks against the documented DVBeckwitt
instance and `https://eu.yt.chocolatemoo53.com` found failures in the upstream
catalog, recording details, and media responses. The probes used Videre
1.22.58 (`d7cab3e2`) as the reference for request and source selection. These
are representative public recordings. JD's recording ID, entry point, and
private instance configuration are still unknown.

| Public recording | Documented DVBeckwitt instance | ChocolateMoo EU |
| --- | --- | --- |
| `v5v7s24mkZg` · Toto Topic recording | Shared recording details returned a JSON HTTP 404 twice. Music and Watch both stop before source selection. Topic channel details and popular uploads returned HTTP 500. | Shared details returned HTTP 200 and four audio formats with the field types Videre requires. Each advertised same-origin `/companion/…` audio URL (itags 251, 140, 250, 249) returned HTTP 403 when requested as supplied. Watch DASH redirected to an operator companion and returned HTTP 403 there. Topic channel details and popular uploads returned HTTP 500. |
| `dQw4w9WgXcQ` · music and transport control | Shared details returned HTTP 200. The first Music audio source (itag 251) returned HTTP 206 with a WebM header. Watch's progressive source (itag 18) returned HTTP 206 with an MP4 header. The DASH route issued a same-origin redirect. | Shared details returned HTTP 200. The first Music audio source (itag 251) redirected to `eu.yt-comp6.chocolatemoo53.com`, which returned HTTP 403. A Watch HLS request returned HTTP 200 and a playlist. Its segments were outside the probe. This instance's Rick Astley details also lacked `genre: Music`, which the released verified Songs filter requires. |
| `jNQXAC9IVRw` · ordinary upload control | Shared details returned HTTP 200 without valid JSON on both attempts. The repeat confirmed a zero-byte body. Both modes require a details object before selecting media. | Shared details returned HTTP 200. The sampled audio source (itag 140) returned HTTP 403. Watch DASH redirected to `eu.yt-comp1.chocolatemoo53.com`; this redirect was recorded at the frontend. |

First-page search returned HTTP 200 JSON for all three queries on both
instances. The result pages contained the control IDs and omitted the exact
Toto Topic recording. On ChocolateMoo EU that recording was independently
reachable by its ID. The released Music Songs filter and Topic listing are
separate paths from opening a known recording ID. [Invidious API](https://docs.invidious.io/api/)

The comparison used the same `GET /api/v1/videos/{id}?local=true` request for
both playback modes, automatic audio ordering, and a Watch manifest or
progressive candidate as advertised. The requests used direct HTTPS from the
same host and let each instance choose its backend. The comparison used 40 GETs
across the two instances, including one repeat of each failing DVBeckwitt details
request. Audio and progressive requests read up to 512 bytes using
`Range: bytes=0-511`. Manifest
reads were capped at 64 KiB, metadata reads at 1 MiB, and individual socket
operations at six seconds. The first pass recorded redirects at the frontend.
The follow-up allowed one HTTPS hop to the same origin or a named ChocolateMoo
EU companion. The probes used no user credentials, saved profiles or app
settings, cached media, backups, or direct requests to Google media hosts.
The retained evidence consists of statuses, media types, public identifiers, and
the route and payload categories shown above.

## Operator follow-up

- **DVBeckwitt** can check the extraction/backend logs for anonymous requests
  to `/api/v1/videos/v5v7s24mkZg?local=true` (HTTP 404) and
  `/api/v1/videos/jNQXAC9IVRw?local=true` (HTTP 200 with zero response bytes).
  Compare with `/api/v1/videos/dQw4w9WgXcQ?local=true` (HTTP 200, with media
  URLs that returned HTTP 206 and recognizable container headers). Check
  `/api/v1/channels/UCewH1MBbYlEZMWx3ZUNywyg?local=true` and the same channel's
  `/videos?sort_by=popular&local=true` endpoint for the separate Topic HTTP 500.
  The initial check began at approximately 16:57 Central (22:57 UTC).
- **ChocolateMoo EU** can request fresh `/api/v1/videos/v5v7s24mkZg?local=true`,
  then send `Range: bytes=0-511` to the returned audio URLs on the frontend.
  Check why those `/companion/…` routes sent HTTP 403 while the details API
  advertised their renditions. Compare with the DASH request using `local=true`
  and its companion's HTTP 403. The frontend chose `eu.yt-comp2.chocolatemoo53.com`
  first and `eu.yt-comp6.chocolatemoo53.com` on the follow-up. Check the frontend
  and routed companion logs for the same request window. The Rick Astley
  control also supplies a companion 403 on a distinct route.
  [Earlier ChocolateMoo EU verification](chocolatemoo53-eu.md)

The same-ID failures occurred at the instance's shared details endpoint or
before the decoder could receive media. The verified change is this operator
report. Earlier Android verification recorded advancing Music at DVBeckwitt.
The current comparison measures HTTP responses and their container or playlist
headers.
[Earlier Android verification](bug-regression-pass.md#final-apk-android-acceptance)

To close JD's case, obtain the affected public ID and entry point privately,
then compare that recording with the configured backend and media-host
approvals. After any operator repair, verify the same selection on Android and
confirm the native playhead advances. This pass used no Android device or
emulator.

## December 2 follow-up on the DVBeckwitt instance

The public DVBeckwitt address served two distinct failures. For the Toto Topic
recording above, the upstream player returned `UNPLAYABLE` and supplied no
stream. The official TOTO upload `FTQbiNvZqaY` and the Daft Punk Topic control
`ARfJ55bUAw0` both delivered audio through the same instance.

For `jNQXAC9IVRw`, the upstream player returned eight audio renditions.
The frontend failed to serialize the details when optional storyboard data
was absent. Both public frontends were updated to build `2026.12.02-a57871aa`
after staging verification. Public HTTPS checks returned valid details and
HTTP 206 with recognizable WebM audio and MP4 video. The Toto Topic recording
continued to return HTTP 404. [Upstream storyboard issue](https://github.com/iv-org/invidious/issues/6018)

The separate, authenticated GigaDrive deployment also returned an empty
details response for the same short upload. Its patched frontend build
`2026.12.02-1063334` returned eight audio renditions, and the Rick Astley
control served valid WebM bytes. The media route still returned HTTP 403 for
the short upload and official TOTO video. The upstream player marked the Toto
and Daft Punk Topic controls unavailable at this deployment. Isolated routing
comparisons did not improve those results. Public access still requires
authentication.

A follow-up checked the original media URLs issued by GigaDrive's companion.
For the short upload and official TOTO video, the provider returned HTTP 403
with an empty body on a request for the first 512 bytes. The same request for
the Rick Astley control returned HTTP 206 with valid WebM bytes. The failed
URLs still had more than five hours before expiry, and the frontend preserved
the signed query fields. For the two unavailable Topic recordings, the
companion reported `UNPLAYABLE` and offered no stream. The provider supplied
no further reason. These checks reached the provider from the server. They
establish where those requests failed independently of the Android player.
