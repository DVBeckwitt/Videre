# Profiles, watched history, and protected servers

Videre separates a person on the device from an account on an Invidious instance.
Changing accounts within a person keeps that person's local library. Changing
people changes the library, saved accounts, playback queue, and download list.

## Manage profiles

Open **Settings → Profiles**, or use the profile button on the home screen, on
phone, tablet, or TV. The **Profiles** button on Welcome is also available before
adding a server, so an empty profile can be managed or left immediately.
**Add profile** creates a separate local library. The edit button renames a
profile without changing its identity or saved data.

The delete button asks for confirmation before removing that person's saved
accounts, history, playlists, subscriptions, settings, and download records.
Downloaded media files are kept in their existing storage location. At least one
profile must remain; add another before deleting the only profile. The original
Default profile can also be deleted when another profile exists.

Deleting the active profile first stops its playback and download work and opens
a remaining profile. Saved sign-ins and background notification data are retired
before local records are removed. Other profiles and device-wide settings are
preserved. If cleanup fails, the profile remains listed so deletion can be retried.

## Instances and subscription accounts

Open **Settings → Instances** on phone, tablet, or TV to see your current
instance, manage saved accounts, and choose a first instance and backups for
**Video playback**, **Music**, and **Downloads**. **Use current instance**
follows the profile's selected account. Choosing a saved account pins that
activity to the specific account, including when multiple accounts share one
address. If you use Back after editing a first choice, the backup order, or an
account's backend, choose **Save**, **Discard**, or **Keep editing**. An editor
with no pending changes closes immediately. Saved choices apply to the next
operation.

The **Video playback** first choice applies to public Watch playback and to
Listen within that session. Video browsing stays with the current instance.
Public Music search, artist pages, discovery, and playback use the **Music**
first choice. Both activities use their configured backups for eligible playback
failures. These settings also apply when starting or resuming an eligible public
recording from a saved playlist.
Downloads choices apply to new eligible video and Music jobs. Existing jobs
retain their saved source and completed files remain available.

In Watch and Music, select the instance beside the current title or use
**Switch instance** in the player controls. When switching is available, you
can choose a saved account in the active profile for this queue entry and keep
your position and play or pause state. **Choose backend** selects a backend
within an instance. Before playback, choose **Play on another instance…** by
an eligible Watch title or in the item's actions. On TV, focus the video and
hold Select to open its playback options. Subsequent entries follow the
activity's first choice and backup order.

In **Settings → Instances**, open Music or Video and choose **Add backup**.
Use **Best saved instance** for a single automatic choice. To let Videre try
several eligible servers from your profile, select **Try multiple saved
instances** and save. Videre ranks them by playback reliability and tries each
server at most once within the retry limit. Each server tried receives the
public recording ID. For a fixed order, add individual accounts instead.

After saving, choose **Test all backups** to check a public sample. The test
times the lookup and opens a small audio sample without playing it. Even for
Video backups, it tests audio only. A successful check cannot guarantee that
a particular recording or video stream will work.

Primary choices, Music catalog requests, and downloads use the active person's
own saved accounts. To let another profile use your saved instances as Video or
Music playback backups, open **Instances → Playback recovery** in your profile
and enable **Share instances for playback retries**. Turning it off withdraws
the grant. An unavailable backup stays visible in its activity editor, where
you can replace or remove it.

**Instances → Playback recovery** holds **Alternate backend attempts**, with
a limit of zero to four and a default of two. These attempts try alternative
backends within an instance. **Playback reliability** shows successful starts
and retry-eligible failures for saved instances and their configured backends.
Videre keeps the counts in the active profile and uses them to rank eligible
choices for both automatic backup modes.

Automatic Video and Music backup rotation applies to eligible temporary
playback failures on public recordings, for example a connection failure or
HTTP 502, 503 or 504 without a positive Retry-After delay. A rate limit
(HTTP 429) stops automatic backup rotation for that selection, including when
the server supplies no Retry-After header. A reported wait can delay a retry
on the original instance. Requests stay subject to access and cooldown rules.

In **Settings → Profiles**, **Subscription account** sets which saved sign-in
provides channel follows and the subscription feed. **Use the selected
instance** follows the profile's current account. Background subscription
alerts are available when the subscription account is also the current
instance account.

On a channel or video, the Subscribe button shows **Device**, **Account**, or
**Both** when you follow that channel. Device follows belong to the current
Videre profile. You can change them while the instance is checking your
account. When signed in, open the button to add or remove either follow
independently. When signed out, pressing it toggles the on-device follow.

## Storage and migration

The existing library stays in its original stores and becomes the `default`
profile. Migration adds profile metadata without copying or deleting that data.
Other people use scoped stores in the same database. Legacy server records keep
their URL as their account ID; newly added accounts have independent IDs, so two
accounts may use the same URL. Credentials stay attached to their person and
account. Network proxy, certificate policy, download folder, and TV-mode settings
remain device settings.

Identity-sensitive operations require the original account ID. Deleting a legacy
account cannot redirect its downloads, pending authentication, or settings edits
to another account at the same server address.

On upgrade, Video and Music follow the current instance and keep any named,
shared, or **Best saved instance** playback backup from the old Profiles
setting. Downloads start with **Use current instance** and **No backups**.
Each activity follows that upgrade default until you save its editor. Saving
**No backups** overrides the old choice for that activity. Upgrading leaves
existing download jobs and completed files with their original owners and
sources.

Asynchronous writes and downloads capture their originating person and account.
A switch pauses playback, drains active download operations, refreshes the worker
snapshot, reloads the library, and resets navigation. If that fails, Videre restores
the previous selection. If restoration also fails, a blocking Retry screen keeps
the wrong library from becoming interactive. Downloads from other people remain
on disk; switching does not delete them. Worker notifications carry their owner,
and old notification actions cannot navigate into a different person's library.
Notifications are dismissed before switching and after the worker snapshot changes,
including notifications published by a worker during the transition.

Portable backup version 1 remains readable. Its optional `watchState` section
adds manual watched decisions. Restore affects the current person. Account
credentials, gateway cookies, remote history observations, and pending sync
operations are not portable library data.

## Saved playlists and resume

Playlist rows start playback at the selected occurrence, keeping the surrounding
playlist in the queue. Duplicate videos remain separate entries. Further pages
continue loading while either the detail screen or player owns the playlist;
partial failures keep loaded entries available and offer Retry.

Use **Play on another instance…** in a saved playlist row's actions to start
that entry on a saved instance while keeping the playlist in the queue. For
eligible public playlist rows with missing visibility, Videre checks the
recording on the account that supplied it. Other instances become available
when that account confirms the exact recording is public. Private, unlisted,
paid, and other account-bound recordings keep their original account, as do
recordings whose visibility the check cannot confirm.

Each person has a separate checkpoint for each playlist. **Resume playlist**
uses that occurrence and the video's saved timestamp. **Play from beginning**
starts the first available entry at zero. Music selections normally start at
zero; explicit Resume uses the saved timestamp. Resume also retains the
playlist's last audio/video playback mode. The existing watched badge at
90% does not discard the exact resume time or advance the playlist checkpoint.
Actual playback completion advances it. When the last entry is no longer
available, continuing with a known successor requires an explicit choice.

**Save playlist** keeps a reference and cached display metadata on this device.
It does not copy the videos or create an editable playlist. In Videos, public
bookmark pages load through the browsing instance and follow its network
policy. Account-owned playlists retain their original profile, account, and
instance. The Invidious token API does not expose the website's external
playlist subscription action, so this save action does not promise account sync.

Portable version 1 backups include an optional `savedPlaylists` section for
public bookmarks and optional exact seconds in existing progress records.
Older backups still import. Credentials, private/account playlist references,
and playlist checkpoints are excluded; imported public bookmarks belong to the
receiving person. New backups also preserve the two local playback histories.
Entries from backups made before the split remain available under **All history
on this device**.

## Watched status and synchronization

Each person has separate **Video history** and **Music history** lists. Removing
an entry or clearing one of these lists affects only that list. **All history on
this device** provides the combined view. Deleting from that view also clears
the corresponding local progress and playlist checkpoint. A signed-in
Invidious account has one history list for both sections. Video history opens
that server list by default and keeps a device view you select during the
visit. Music history continues to open the device's Music list.

Manual watched state is separate from playback position. Marking a video watched
does not replace its saved resume position; marking it unwatched resets resume
position and rejects late progress events from the old playback session. Starting
playback again can establish new progress.

The local change is immediate. When an account is signed in, its pending change
is persisted in an account-specific queue. Repeated toggles coalesce to the newest
choice, and an acknowledgement only removes the revision actually sent. Manual
changes, login, app resume, and explicit Retry can flush pending work.
Authentication failures pause automatic attempts until sign-in or explicit retry.
Account settings show pending or sign-in-required status.

Deleting or clearing server history is serialized with that account's pending
uploads. Successful deletion retires older queued changes while preserving newer
manual choices and local playback data. If an earlier upload remains unsettled,
deletion returns a retryable failure instead of reporting success while that upload
can still finish afterward.

Invidious history is membership, not a cross-device playback-position protocol.
Imported history can supply a watched badge when no local decision or playback
state is available; it does not invent a local seek position. A local manual
decision takes priority over imported history. Each sync pass is bounded: up to
50 pending mutations and 10 pages of 200 history entries. An incomplete pull does not treat
unseen entries as deleted. Exact cross-device last-writer ordering is unavailable
because the server API does not supply a comparable mutation timestamp.
See the [Invidious authenticated API contract](https://docs.invidious.io/api/authenticated-endpoints/).

### Resume videos and podcasts across devices

Open **Settings → Sync playback position** in the profile you want to pair.
Enter an existing HTTPS WebDAV folder and its login details, then test the
connection. Once enabled, **Pair another device** displays the folder and
private pairing key. Enter those on the second device in the matching Videre
profile. The WebDAV server must support ETags and conditional writes.

When you open the same video or subscribed podcast episode, Videre checks
for a matching saved position. If devices played independently, open the sync
settings to choose which position to use. Changes apply on the next open.
**Disconnect this device** ends sync for that profile on the device.

## Private HTTPS instances

Enter your HTTPS address, open **Advanced Configuration → Instance certificate**
and choose a public certificate file (PEM or DER) or paste a single PEM
certificate. Use your private CA's public certificate or the server's self-signed
certificate. Never import a private key. Verify the SHA-256 fingerprint with
the server administrator through a separate trusted channel before confirming.

Use **Log in with cookie** for username and password sign-in. The imported
certificate is an additional trust anchor for Videre's requests, including
playback and downloads. Normal certificate and hostname checks still apply.
Browser sign-in requires a certificate Android's WebView already accepts.

Trust applies to every profile and path at that exact HTTPS host and port on
this device. Separate media hosts need their own valid certificates. Videre
keeps these choices outside profile exports and Android backup. Older settings
that skipped SSL verification no longer disable checks.

Open the saved instance or **Instance certificates** in instance settings to
replace or remove trust, including after deleting an account. Changes take
effect immediately and interrupt active playback and downloads.

## Authentik and other browser gateways

Protected sign-in uses an HTTPS browser flow and then Invidious token
authorization. Gateway cookies and the Invidious API token are separate. Cookies
remain in an account-specific native WebView profile, while transports resolve
them for each same-origin URL. They are not attached to external video, image, or
redirect origins. TLS certificate errors are not bypassed by the login browser.
An Android WebView without isolated-profile support reports that limitation.
Embedded pages disable JavaScript and service-worker networking. This prevents
WebRTC and other page-script protocols from bypassing the protected HTTP route.
HTML form-based authentication remains supported; JavaScript-dependent gateways
are unsupported. A saved working session is preserved when a new sign-in fails.

API requests, images, captions, native video/audio streams, downloads, and worker
requests use the same account context. Session expiry requires sign-in; partial
downloads remain available for explicit retry afterward. Logout revokes the
account's session and late responses cannot restore its cookies. Internal context
headers are transport metadata and are removed before requests reach the server.
Gateway data is excluded from Android backup and device transfer.

Local fixtures cover protocol failures and session isolation, including Android
CookieManager behavior. They do not establish compatibility with every deployed
Authentik policy, MFA flow, or proxy configuration. A deployment must allow
Invidious token authorization and preserve its bearer authorization through the
gateway. Live deployment acceptance remains a separate check.
For Authentik, review [header authentication](https://docs.goauthentik.io/add-secure-apps/providers/proxy/header_authentication):
its optional interception of `Authorization` must not consume the Invidious token.

## NerdVPN API access

The canonical `https://invidious.nerdvpn.de` instance and its official onion
address support managed API keys. Clearnet browser sign-in uses PKCE and the
`:api_key` scope, and fetches the account's API key after the code exchange.
Existing clearnet accounts can sign in again to grant this scope, or enter a
manual key in account settings.

For an ordinary HTTPS NerdVPN account, open **Settings → Instances →
Manage saved accounts**, select the account, and choose **Sign in to NerdVPN**.
The same sign-in grants playback access and automatically syncs subscriptions,
watch history, and owned playlists. Reuse the same login to sync pending watch
history changes. Add a separate saved account for a different NerdVPN login.
With Videre's network
proxy off, the sign-in dialog offers **Sign in with browser**. This opens Android's default browser, or its
browser chooser when no default is set, so NerdVPN's JavaScript check can run.
The browser uses its own cookies, network settings, and destination policy;
Videre does not apply its SOCKS proxy to that browser. The choice is explicit
and never disables the app's proxy. Protected gateway accounts, onion addresses,
and accounts using Videre's proxy retain the protected-browser flow.

The same choice also offers **Sign in in app**. This temporary session enables
JavaScript only for direct sign-in at the canonical HTTPS NerdVPN origin. Its
browser connection rejects other origins, and file access, popups, mixed content,
and service-worker networking remain disabled. Proxy/onion sessions and persistent
gateway sessions do not receive this exception: page scripts can make WebRTC
connections outside an HTTP proxy.

After authorization, Android returns to Videre. A pending, single-use PKCE
attempt binds the callback to the requested account and origin. Videre exchanges
the code directly with that origin without following redirects. External-browser
exchange imports no browser cookies; in-app exchange uses only its temporary
same-origin cookies, which are cleared afterward. Cancelled, expired, duplicate,
or unrelated callbacks cannot
replace the saved login. If Android closes the app during sign-in, start again;
the app does not restore a verifier from an incoming link.

If the final token exchange fails, the message identifies a connection failure,
a timeout, a rate limit (HTTP 429), or an unavailable service (HTTP 503).
After a 429, Videre ends that attempt and displays the server's retry guidance
when available. Pressing Retry starts a fresh request to the same server.
A 503 from the key service can pause key checks until its retry time. If a content endpoint returns 503, other endpoints can still use the saved key.

The HTTPS add-server screen also offers manual API-key setup. Copy the
preferences address and open it yourself in a browser, sign in, enable API
access, and paste the key into Videre. This preferences action remains copy-only.
Manual setup validates and saves the key for browsing and playback. To sync
the library later, choose **Sign in to NerdVPN** in the saved account’s
settings. Canceling that sign-in keeps the saved instance and key. Other
protected-browser sessions keep page scripts disabled.

For a saved key, **Check again** requests instance statistics and sample video
metadata through the account’s configured connection. A failure identifies
the request that failed and shows the HTTP status when available. Videre
checks a replacement key before saving it. If the check fails, the previous
key stays in place. These checks cover the video API. Starting playback also
requires the instance to serve the media.

The supported onion host is
`nerdvpneaggggfdiurknszkbmhvjndks5z5k3g5yp4nhphflh3n3boad.onion`,
on HTTP port 80 or HTTPS port 443. Enable Orbot or another Tor-capable SOCKS5
endpoint in **Network proxy** before using it. Copy the preferences address from
the onion setup and open it yourself in the separately installed Tor Browser.
Sign in there, wait for API eligibility if required, enable API access,
and enter the key in Videre.
Videre does not bundle Tor Browser. Its own proxy must be configured separately;
opening Tor Browser does not route Videre's requests. HTTP and HTTPS onion
requests are blocked before DNS or connection
when the app's SOCKS setting is off. HTTPS certificate checks remain mandatory.
Other HTTP hosts, ports, and onion aliases do not gain managed API-key access.

The onion preferences button shows a copyable public address and guidance.
It does not launch another browser or application. On a TV, the address can
be opened in Tor Browser on another device. API keys are obscured during entry.
Adding an onion server
checks authenticated statistics and video metadata through Videre's configured
transport before saving it; a failed check clears the unsaved credential.
This grants API access for browsing and playback without importing browser
cookies or linking an Invidious account token for remote library synchronization.
The server must permit authenticated API and media requests from Videre;
the app cannot override eligibility restrictions or a gateway blocking the API.

A live check on November 9, 2026 reached the HTTP onion through Tor on Android
16 with the normal Android WebView, but Gandalf stopped before the login form
with "Web Crypto API is disabled". Chromium restricts Web Crypto to
[secure origins](https://chromium.googlesource.com/chromium/src/+/main/docs/security/faq.md).
This browser/gateway compatibility failure is separate from account eligibility.
The same test account subsequently signed in successfully through the separately
installed Tor Browser 16.0 on Android. Its onion preferences reported a six-hour
minimum account age.

A later check that day used a supplied, enabled API key on an isolated Android 16
emulator with Tor 0.4.9.15. Tor's check API confirmed the route. Authenticated HTTP
onion statistics, search, and video metadata returned HTTP 200. Videre added the
server, rendered video, and continued audio in the background with advancing
playback position and no media-session error. These playback checks used
**Proxy videos** off with **Network proxy** on. A transient connection close
during setup cleared after one explicit retry.

The HTTPS onion connection failed, and the HTTPS public instance timed out
through the same Tor setup. Later HTTP onion requests also timed out, including
an independent client; the attempt with **Proxy videos** on could not load fresh
metadata. These are bounded observations, not availability guarantees. Certificate
verification remained enabled. Public YouTube Music discovery uses a separate
endpoint and can be unavailable in the Tor exit's region even while onion
playback works.

A further bounded check late on November 9, 2026 (November 10 UTC) verified Tor
routing with separate US and DE exit constraints. On the US route, HTTP and
HTTPS onion probes failed to connect, while an independent authenticated HTTPS
public-instance statistics request returned HTTP 200 in 14.07 seconds. This
does not establish native account setup or playback. On the DE route,
independent public-instance statistics and video probes reached their 20-second
connection deadlines, and Videre's setup reached its 15-second request deadline.
No fresh playback was established. These results describe those routes and
attempts, not a universal onion-service outage; the earlier HTTP onion playback
success remains valid.

API keys and the native recovery credential are encrypted with Android Keystore
and scoped to the local profile, account, and exact origin (scheme, host, port).
Clearnet, HTTP onion, and HTTPS onion credentials are never shared automatically.
Transports resolve
the key for each API, image, media, download, and worker request. Legacy custom
header keys migrate into this store. The store is excluded from Android backup.

Settings retain the server's eligibility date and disabled-access state. The
account remains saved while its requests are paused. Users can check eligibility,
enable access in NerdVPN preferences, or choose another instance. Concurrent key
failures share one recovery attempt. Reads can retry once after recovery, while
writes require an explicit retry. A 429 leaves valid credentials usable on the next explicit
request. A key-service outage can temporarily pause key checks. A rejected key stays
discarded if its replacement lookup fails. Ambiguous token errors prompt reauthorization
while preserving the saved login.

Android acceptance against an isolated SOCKS/onion fixture verified PKCE
sign-in, API-key retrieval, manual-key storage, restart persistence, one-request
key recovery, native video playback, and recovery after disabling/re-enabling
the proxy. This verifies client behavior, not live NerdVPN account eligibility
or compatibility with its currently deployed onion gateway.

## Verification

The canonical offline helper includes profile migration/isolation, account
switch recovery, late callbacks, watched queue retries, download resume, worker
ownership, and phone/TV widget regressions. Native transport tests run with
`:videre_proxy:testDebugUnitTest`. The additional Android device test
`GatewaySessionDeviceTest` exercises the real WebView cookie store; run it with
`:videre_proxy:connectedDebugAndroidTest` on an emulator/device with a current
WebView. Neither widget nor native cookie tests replace end-to-end playback and
sign-in checks against a configured protected instance.
