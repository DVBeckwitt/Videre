# Videre local recommendations

Android and Linux share the extracted Flow video and music algorithms.
See `ATTRIBUTION.md` for the exact upstream revision and adaptation ledger.

Android uses method `evaluate` on the `videre/recommendations` channel. Linux
uses a single stateless worker over private standard input and output pipes.
The Linux build compiles the same Kotlin evaluators, Snowball stemmers and
language resources and bundles a minimal Java 21 runtime. Linux uses the ICU4J
word dictionaries for unspaced text, where Android provides ICU through
`java.text.BreakIterator`. The worker exits on EOF or after one idle minute.

The Linux bundle includes the [ICU4J 76.1 notices](https://github.com/unicode-org/icu/blob/release-76-1/LICENSE)
and [Apache 2.0 license](https://www.apache.org/licenses/LICENSE-2.0.txt) for
Kotlin stdlib, JetBrains annotations, Gson and Error Prone annotations in
`lib/recommendations/licenses`. Java notices are in `lib/recommendations/runtime/legal`.

The request contains `domain`, `state`, `candidates`, `events`, `nowMs`, `seed`, and `surface`,
with optional `subscriptionChannels`, `explicitInterests`, and
`subscriptionInterests`. The domain can be `video` or `music`. An empty state
starts cold. The result is `{schemaVersion, domain, state, ranked, summary}`.
Ranked rows contain `id`, `score`, and `reason`. Retain the returned order because
diversity composition follows numeric scoring.

Candidates use `id`, `title`, `author`, `authorId`, `durationSeconds`, `keywords`,
`description`, `category`, `genre`, `publishedMs`, `isLive`, `isShort`, `isUpcoming`,
`viewCount`, `likeCount`, `isSubscribed`, `artistKey`, and `artist` as applicable.
There are no media or artwork URLs. Missing metadata is allowed. The host sends
`isShort: true` when Watch has explicit Shorts metadata or opens the video from
a Shorts listing or supported Shorts link. It preserves that flag in local
history and playback checkpoints. The evaluator defaults to regular video when
the flag is absent.

`subscriptionChannels` is an optional batch of up to 200 `{id, name}` rows from
the current admitted subscription source. IDs must be canonical channel IDs
and names can be at most 300 UTF-16 units. Video evaluates the actual Flow name
bootstrap in a temporary ranking view and applies its ordinary current-follow
boost. Music accepts only the host's verified Music creators and uses Flow's
favorite-artist floor in its temporary ranking view. Returned durable learning,
play counts and saved interest chips exclude these inferred priors. The host
can change or remove a follow without replaying or reversing listening events.

`explicitInterests` and `subscriptionInterests` are optional lists on ranking requests.
Each holds up to 32 user-reviewed phrases of up to 80 UTF-16 code units for the
active domain. The host stores these preferences per profile. It can edit or
clear them independently of learned playback history. Subscription suggestions
enter these lists only when the user saves them.

Events use a unique occurrence `id`, `type`, and `timeMs`. Playback carries
`candidate`, `playedMs`, and `durationMs`. Searches carry `query`. Both domains
accept `listen`, `like`, `dislike`, `skip`, `save`, `search`, `notInterested`,
`block`, and `unblock`. Video also accepts actual `impression`, `click`, and
`favorite` actions. Music also accepts `playlistAdd` with a candidate and
`genreListen` with a supported genre and playback timing. A listen is finalized
once using elapsed playing time. Duplicate event IDs are ignored.

Music playback can carry `source: selected` or `source: autoplay`. Autoplay
listens have reduced affinity weight. `save` and `playlistAdd` contribute
bounded ranking adjustments for up to 90 days. Repeated eligible searches at
least a minute apart match whole normalized artist, title, or verified genre
labels. Search digests expire after 14 days and stay out of portable backups.
Clearing or disabling Search History removes them. An intentional skip qualifies
after 1–30 seconds and before 15% of the selected track. Repeated qualifying skips
lower that track's rank and expire after 21 days. Saves, playlist adds, searches,
and early skips leave play counts and dislike cooldowns unchanged.

A `genreListen` supplies a supported genre and playback timing from a qualifying
device listen. The host uses the resulting `genrePreferences` to order existing
Explore tiles while Music history and recommendation learning are enabled.

Video departures explicitly initiated by the viewer use the pinned classifier
with confirmed elapsed playing time. At 20% or more the occurrence teaches a
watch. A shorter departure teaches a skip after 10 seconds and otherwise
carries no skip signal. A rewind keeps the current occurrence. Feed
impressions record actual viewport exposure using the native recount window,
and confirmed explicit watch selections record one click per occurrence.

The host checkpoints an active occurrence after each 15 seconds of confirmed
playing time and when playback pauses or the app moves to the background.
The checkpoint carries the same event ID and cumulative elapsed time. It does
not change the native model. A normal finish sends the latest cumulative
event. After a process restart, the host can send the saved checkpoint as an
interrupted listen. The model, event deduplication ID and journal retirement
commit together in the profile's settings row. The last unsaved interval can
be lost on process termination. Learning toggles and reset clear the journal
and rotate the local consent epoch. Backups omit the journal and epoch.

Music surfaces are `quick_picks`, `heavy_rotation`, `radio`, `similar`, `discover`,
and `daily_discover`. Its summary exposes actual local `onRepeat`, `rediscover`,
`timeOfDay` track IDs and `dailyMixes` seeds; a ranker cannot invent candidates.
Video summary includes learned topics and bounded discovery-query proposals.
It also exposes Flow's stable interest chips and each chip's search queries.
Refreshing For you uses those queries or a seed video to fetch more candidates
through the selected Invidious instance. A viewer can enter a topic when no
seed is available. Enabled topic chips can prepare their own results while
Video Home is visible. Video watch, like and save events may
carry up to ten existing `relatedChannels` IDs. Flow's strong-signal gate
and pair confirmation govern whether those relationships affect ranking.
Co-watch and channel category indexes are private to the local profile.

**For You** leaves out watched videos and uploads from channels you follow.
Watch history can still guide topic and related-video suggestions. Choose
**Not interested** on a recommendation in For You or Watch to hide that video
for the current profile. When learning is enabled, this feedback influences
future rankings on the device. **Block channel** hides the entire channel.

The channel executes on Flutter's background task queue. The caller serializes
events per profile, stamps async work with its profile/session generation, saves
returned state atomically, and discards stale replies. The plugin owns no files,
preferences, HTTP clients or native playback state. Clear the ephemeral video
`session` and music `sessionAnchor` at process start and profile switches.
The host applies learning and history settings before sending and committing
events. A pending learning change or reset retires earlier ranking work and
pauses interest discovery. The host applies queued changes in order for the
active profile. Reset discards that domain's state and learning starts with
subsequent events when enabled.

State uses schema 1 and bounded primitive maps. Unknown schema, wrong domain,
malformed values, nonfinite numbers and oversized batches are rejected. A call
returns an error without mutating the input. Each batch permits at most 1,000
candidates and 1,000 events; event deduplication retains the latest 1,000 IDs.

From `android/`, use the repository-pinned JDK and Gradle wrapper:

```
./gradlew :videre_recommendations:testDebugUnitTest
./gradlew :videre_recommendations:connectedDebugAndroidTest
```

The Android tests exercise platform ICU segmentation and bundled language data.
Use Videre's persistent test AVD without wiping accounts or application data.
