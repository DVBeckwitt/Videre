# Videre discovery and playback implementation plan

This plan covers eight additions to local Videre 1.22.72-beta.2, commit `fea1799c4cee`. Each milestone produces a usable feature in a local build. The first deliverable is an offline Discover mix that survives an interrupted refresh.

## Delivery order

| Milestone | Features | Dependency and ownership |
| --- | --- | --- |
| 1. Offline discovery and taste controls | 1 and 2 | Downloads owns file replacement and scheduling. Recommendations owns the learning migration. They can proceed independently. |
| 2. Bring an existing library to Videre | 3 and 4 | Music import reuses recording matching from Top Charts. Podcast import uses the existing RSS subscription path. Neither needs the new learning format. |
| 3. Continuous playback and resume | 5 and 6 | The audio player owns track transitions. History owns checkpoint storage and merging. Prove the audio boundary and two-device sync separately before integrating their events. |
| 4. TV output and shared queues | 7 and 8 | Casting owns the active output. The Music queue remains the sole writer for guest additions. Test both with the existing TV remote and rolling queue. |

Start three small feasibility checks alongside milestone 1. Read one genuine export from each music service, measure one split-audio boundary on Android, and determine whether each receiver can play and seek a Videre-resolved stream. These checks can change the design before their respective UIs are built.

## 1. Automatically refresh offline recommendations

Add **Refresh automatically on Wi-Fi** beside **Update offline selection**, with the storage limit and last successful refresh visible. Use the existing profile’s Discover picks, download policies, and playback checks. Register unique Android WorkManager work independently of notification permission. Check the actual network preference when work starts and when it resumes. Android schedules periodic work on a best-effort basis. [Android background work](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)

The current download manager saves the new IDs and runs cleanup before queuing replacements. Give manual and automatic updates the same recoverable operation. Persist a pending selection, budget staging space under the cap for a replacement batch, download and open-check the replacements, commit the new selection, then release superseded files. Reuse overlapping tracks and preserve files owned by manual downloads or kept playlists. Reserve refresh headroom when sizing automatic mixes. If an existing mix fills its cap and there is no room to stage even one replacement, retain it and show the space needed. If no suitable track downloads successfully, retain the current mix. Resume or discard pending work safely after restart, opt-out, or profile change. [Download manager](../lib/downloads/states/download_manager.dart) · [Background task dispatcher](../lib/workmanager.dart)

**Acceptance.** Interrupt a refresh halfway through, restart in airplane mode, and play the old selection from the shelf. Restore Wi-Fi and verify the completed selection also plays in airplane mode. Repeat under the storage cap, with an overlapping kept playlist, and with two refresh requests.

## 2. Ignore a song for recommendation learning

Add **Ignore for recommendations** to Music song actions, with an undo action and an **Ignored songs** list. Apply the choice to the recording across verified equivalent uploads. Keep editions such as studio, live, and cover recordings distinct. The song stays playable and its listening history stays visible.

Store the minimum data needed to replay consented listening signals in the order they were learned. Include recording identity, playlist context where applicable, the learning inputs, and event sequence. Rebuild from a versioned baseline while omitting ignored listens. Use the existing profile, consent, deduplication, and pending-playback guards. Preserve explicit interests and deliberate ratings. Keep the record bounded and clear it when learning data is reset. Existing snapshots combine artist and genre weights, so the UI must show the earliest point from which exact undo is available. Preserve older learning unless the user chooses a reset. [Recommendation snapshot](../lib/recommendations/recommendation_snapshot.dart) · [Learning service](../lib/recommendations/recommendation_service.dart)

**Acceptance.** Replay a controlled listening sequence with one song omitted and compare its scores with the scores after ignoring that song. Undo should restore the original result within the retained window. Cover an old snapshot, alternate uploads, two profiles, disabled learning, and a listen in flight when the user taps Ignore.

## 3. Import Spotify and Apple Music playlists

Add **Music Library → Import playlist**. Support Spotify account-data playlist JSON and Apple Music playlist XML from the document picker first. Show how to obtain either export. Preserve the source order and intentional repeats. Apple’s playlist-item sequence refers to a separate track dictionary. Present separate counts for matched, needs review, and unavailable. A user can choose an alternate, retry an unresolved row, or explicitly skip it before saving. [Spotify data export](https://support.spotify.com/us/article/understanding-your-data/) · [Apple playlist export](https://support.apple.com/en-za/guide/music/mus27cd5060f/mac)

Extract the recording matcher used by Top Charts. Match artist, title, and edition, with album, duration, and identifiers as supporting evidence when present. Verify a playable upload on the active route and retain the source row for review when evidence conflicts. Keep probes bounded and show progress for long playlists. Save accepted occurrences once with the existing profile-guarded playlist writer. Later, add direct account import where provider authorization and distribution access permit it. Keep export import available to everyone. [Chart recording resolution](../lib/music/services/music_chart_playback.dart) · [Playlist writer](../lib/service.dart) · [Spotify developer policy](https://developer.spotify.com/policy)

**Acceptance.** Import real-format fixtures for both providers containing repeats, a studio/live collision, two artists with the same title, and a failed first upload with a playable equivalent. Check the saved order and play the selected recordings on Android. Cancellation, repeated confirmation, and a profile change during matching must leave zero partial or duplicate playlists.

## 4. Find podcasts by name and import subscriptions

Offer **Search shows**, **Paste RSS link**, and **Import OPML** from **Add podcast**. Start with one named directory, such as Apple’s podcast search. Send a query on user action through the configured network route. Show publisher and feed details before subscribing. For OPML, handle nested folders, preview the selected feeds, identify existing subscriptions, and show individual failures with retry. Route every addition through Videre’s existing feed validation, URL rules, limits, and profile guard. [RSS subscription service](../lib/podcasts/services/podcast_library_service.dart) · [Apple search API](https://performance-partners.apple.com/search-api) · [OPML specification](https://opml.org/spec2.opml)

**Acceptance.** Find two shows with the same name and subscribe to the intended publisher. Import a nested OPML file through Android’s document picker with duplicates, a broken feed, and an existing subscription. Retrying adds each successful feed once. Switching profiles mid-import must keep writes with their originating profile.

## 5. Play album tracks gaplessly

Prove a natural track change with two local, compatible files first. The Music player currently loads individual sources. Its bundled `just_audio` can append a source to the active Media3 player. Append one eligible successor after the current source opens. Map an automatic native transition to the specific Videre queue occurrence and revision, without pausing or reopening it. Prove that a failure while preloading the next item leaves the current one playing. Advance history, Now Playing, notifications, and the rolling queue exactly once. Reconcile skips, reorder, repeat, and an unavailable next song with the existing recovery path. Preserve the user’s crossfade choices and distinguish natural album transitions from manual skips. Start with compatible formats and equal output settings. Per-track gain changes need to take effect at the audio boundary. Expand to different gain settings, downloads, and warm network sources as each passes the same measurement. [Audio player](../lib/player/states/audio_player.dart) · [Bundled audio library](../packages/just_audio/lib/just_audio.dart) · [Media3 playlists](https://developer.android.com/media/media3/exoplayer/playlists)

**Acceptance.** Split a known continuous waveform at a known sample, then capture Android audio while playing both halves and an unsplit control. Align the captures and measure inserted silence, missing samples, or overlap at the join. Define the tolerance from repeated control captures before testing the split. Record exactly which formats and routes pass, including a compressed fixture with valid encoder-delay metadata. Rerun crossfade, failed-next-track recovery, manual skip, and ten-song refill cases.

## 6. Resume at the same timestamp on another device

Add **Sync playback position** per profile, with a connection test and a device-pairing flow. The proposed first transport is a user-configured HTTPS WebDAV store with conditional writes. It works while the two devices are online at different times and requires no Videre-operated service. Pair devices to the same sync profile. Store credentials using Android-backed secure storage and pair the devices with a shared profile encryption key. Verify the WebDAV server honors ETags and conditional writes before enabling sync. Start with videos and subscribed RSS episodes whose identities and timelines match on both devices. [Watch history](../lib/videos/services/watch_history.dart) · [Podcast progress](../lib/podcasts/services/podcast_progress_store.dart) · [HTTP conditional writes](https://www.rfc-editor.org/rfc/rfc9110.html#name-if-match)

Persist position, media identity, duration, completion or reset intent, and revision. Write on pause, seek, completion, and a bounded interval during playback. Reconcile offline writes on reconnect. Preserve intentional rewinds and reset markers. Offer both positions if two sessions independently changed the same item. Apply incoming progress when the user opens or resumes the item. Honor history settings and profile deletion. Invidious watched membership continues to use its existing API.

**Acceptance.** Pause a known video at 12:34 on one device and resume within one second on a second device. Repeat with a podcast available on both. Test offline rewinds, concurrent plays, completion, deletion, clock skew, and switching profiles. A late sync must never seek an actively playing item.

## 7. Cast to FCast and Chromecast

Add one Watch output picker with **This device**, **Videre TV**, and discovered receivers. Implement FCast and Google Cast as separate senders. Start with receiver-reachable progressive streams. Validate actual formats and routing, then support compatible adaptive streams, captions, and tracks that require authenticated upstream requests. When a phone relay is necessary, scope it to the receiver, session, and selected media. Keep credentials on the phone and honor the selected proxy route. Show the reason when a source cannot be cast. [Watch media sources](../lib/player/media_source.dart) · [FCast protocol](https://docs.fcast.org/protocol/v3/) · [Google Cast media requirements](https://developers.google.com/cast/docs/media)

**Acceptance.** On one FCast receiver and one Chromecast, verify visible picture, audible sound, seeking, and return to the phone at the receiver’s position. Exercise separate audio/video streams, proxy use, failed handoff, and a disconnected receiver. Keep local playback available until the receiver reports progress. Verify the existing Videre TV remote still pairs and plays.

## 8. Let guests add songs to a shared queue

Add **Share queue** to an active Music queue. The host shows a QR code and an address/code fallback. Guests use a same-network browser page, search the host’s music catalog, and append a playable song. Keep transport, reorder, removal, and end-session controls with the host. Give the guest page its own expiring invitation and revocable guest sessions. Keep its browser requests separate from Videre TV’s paired controller. Publish only the queue information guests need and keep searches and additions out of the host’s explicit recommendation signals. [Music queue menu](../lib/music/views/components/music_queue_options.dart) · [Host queue](../lib/player/states/player.dart) · [Existing TV remote](../lib/player/remote_control.dart)

Resolve candidates on the host and enqueue through the existing occurrence-aware append operation. Bind sharing to the selected local network and bound search traffic so guests cannot starve current playback. Deduplicate retries by request ID so an intentional second add stays valid. Maintain the shared session with active background playback through screen lock. Revoke it on stop or profile change and discard pending results from ended sessions.

**Acceptance.** Join with two guest phones. Add songs concurrently, retry after a lost acknowledgement, and intentionally add one song twice. Verify the resulting order, uninterrupted host audio, Play Next priority, and ten-song radio refill. Lock the host screen, revoke a guest mid-search, and confirm that guests cannot control playback or see private device paths.

## Regression and local beta handoff

Use each feature’s fixtures and entry points before integrating milestones. On the combined candidate, run the pinned `dart.bat tools/validate.dart`, affected Android unit and device tests, the release-helper checks, and a profile APK build. Repeat the prior beta’s 16 local Invidious cases, 30 public Music cases, three rolling-queue cases, chart-source and recording-fallback tests, and relevant startup, Watch timestamp, manual-skip, and recommendation checks. Test upgrades with existing profile data. Use the persistent signed-in Android AVD without clearing it.

Keep results by commit, fixture, route, and device. Use a second playback device for resume, real receivers for casting, browser guests for sharing, and recorded audio for gapless acceptance. Mark a missing device or failing local Invidious run as pending. The intended handoff is a locally installable APK with the feature results and remaining limits. GitHub publication requires separate authorization.
