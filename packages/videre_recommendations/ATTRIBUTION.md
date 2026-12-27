# Flow recommendation extraction

This package contains code from **Flow Android Client**, copyright 2025–2026
Flow / A-EDev, originally imported at revision
[`565d1f7a3da4ca8e54463b029f151ef87415858a`](https://github.com/Flow-Tube/Flow/tree/565d1f7a3da4ca8e54463b029f151ef87415858a).
Flow's GPL v3 text is retained in `LICENSE`; original source notices remain in
the derived Kotlin files. Videre's adapters do not imply endorsement by Flow.

## Music Discover and local listening review, December 26, 2026

The [Flow comparison](https://github.com/Flow-Tube/Flow/compare/80a3ee129d3cf5d5430fe126bce706181b06736b...d1d48ef7fd7fca6efae2729e61a7549479972959)
leaves the Music Home interest feed, search paging and song ranker unchanged.
Videre now resumes each restored interest with its own exclusion list and
reapplies the current artist cooldown to retained songs.

The listening summary adapts the credit matching in
[LocalListenArtist](https://github.com/Flow-Tube/Flow/blob/d1d48ef7fd7fca6efae2729e61a7549479972959/app/src/main/java/io/github/aedev/flow/data/recommendation/music/LocalListenArtist.kt).
Videre already counted device plays. It now combines a device artist tag with
a channel only when the selected profile and period identify a single artist.
Missing or ambiguous credits never create a channel link. This change stays
in `music_listening_rankings.dart` and leaves recommendation learning alone.

Two existing Flow behaviors also inform Videre's Music Home.

- [MusicQuickPicks](https://github.com/Flow-Tube/Flow/blob/d1d48ef7fd7fca6efae2729e61a7549479972959/app/src/main/java/io/github/aedev/flow/data/recommendation/music/MusicQuickPicks.kt)
  limits how often one artist appears across the shelf. Videre favors up to
  three songs per credited artist in the general Quick Picks row. When fewer
  than twelve qualify, it restores deferred songs in their original order.
- [MusicHomeRefresh](https://github.com/Flow-Tube/Flow/blob/d1d48ef7fd7fca6efae2729e61a7549479972959/app/src/main/java/io/github/aedev/flow/ui/screens/music/MusicHomeRefresh.kt)
  tracks whether any requested section succeeded. Videre offers one retry
  when both Discover and the requested saved-artist releases fail. It keeps
  usable rows visible and respects the server's retry delay.

## Upstream recommendation changes through December 2, 2026

The comparison with Flow `main` at `bcddece4` covers the video scorer,
MusicBrain learning, ranking and mix code, and their bundled language data.
The original import remains the source for the files listed below. [Upstream comparison](https://github.com/Flow-Tube/Flow/compare/565d1f7a3da4ca8e54463b029f151ef87415858a...bcddece44b836b995f85df02d3c530603d68cbd1)

- `NeuroScoring.isMusicTrack` now follows Flow's typed music classification
  for the video rewatch penalty. After the duration check it honors an explicit
  Art Track flag, then the Invidious upload category. When both are missing,
  Videre matches whole keywords and common inflections in titles and channel
  names, so "photography" cannot match "rap". Videre's stock Music
  search also returns ordinary uploads, so catalog labels alone carry no type
  information. [Flow change and fixtures](https://github.com/Flow-Tube/Flow/commit/6865339bb42f08c79cfdcfbb27245ce655d1ad38)
- Flow's MusicBrain learning, ranking and mix code and the bundled Snowball
  and language resources were unchanged over this interval. Flow also limited
  database reads for its history bootstrap. Videre learns from its own
  profile-scoped playback events. [Flow history change](https://github.com/Flow-Tube/Flow/commit/b94a1a4702ac052c101b79cc262139486c926e0e)
- Flow filters related playlists and a watched Shorts shelf on its watch page.
  Videre receives a single list of related videos from Invidious and applies
  its existing video filters there. [Flow related-content change](https://github.com/Flow-Tube/Flow/commit/41c45ca449ccacb4c45cc4e4b5f4c2dd5125cff9)

## Similar songs in Music radio

The radio provider and candidate selection use Flow revision
[`80a3ee129d3cf5d5430fe126bce706181b06736b`](https://github.com/Flow-Tube/Flow/tree/80a3ee129d3cf5d5430fe126bce706181b06736b)
from December 15, 2026. The implementation is derived from Flow / A-EDev
under the package's GPL v3 license.

- `lib/music/services/music_similarity_provider.dart` adapts Flow's first
  nonempty answer, six-hour bounded cache, shared in-flight requests, recording
  search, artist spreading and three-candidate radio selection. Last.fm uses
  a Videre build's own optional API key. The open fallback resolves public
  artist and song names to a MusicBrainz recording ID in ListenBrainz Labs.
  [MusicSimilarity](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/music/similarity/MusicSimilarity.kt) · [SimilarityCache](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/music/similarity/SimilarityCache.kt) · [OpenMusicSource](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/music/similarity/OpenMusicSource.kt) · [OpenMusicParsing](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/music/similarity/OpenMusicParsing.kt) · [OpenMusicClient](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/music/similarity/OpenMusicClient.kt) · [Last.fm client](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/scrobble/AudioscrobblerClient.kt)
- `lib/music/services/similar_radio_songs.dart` resolves the proposed names
  through the active Music instance. Videre checks the selected profile's
  opt-in, filters, public origin, recording identity and decoder opening
  before a candidate can enter the queue. The radio planner mixes a matched
  song after three ordinary songs. [SimilarRadioSongs](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/music/similarity/SimilarRadioSongs.kt) · [MusicRadioPlanner](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/player/MusicRadioPlanner.kt)

## Source mapping

### Music Discover interest paging at Flow revision 80a3ee12

Flow keeps a continuation for each Music Home chip, consumes it on load-more,
and keeps the visible sections if a refresh fails. Music Search deduplicates
successive pages by recording ID. Videre adapts these behaviors to numbered
Invidious search pages. Explicit refresh advances the selected interest's
page. A failed request retries that page, and an empty source page keeps
the visible songs and starts the next refresh at page one. The cursor lives
in the current Discover session and resets when the connection or interest
settings change. [MusicHomeChipFeed](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/ui/screens/music/MusicHomeChipFeed.kt#L82-L150) · [MusicSearchViewModel](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/ui/screens/music/MusicSearchViewModel.kt#L259-L292)

### Video Home and discovery at Flow revision 80a3ee12

The Video For You feed uses Flow's subject keys, two-card run, twelve-card
lookahead and ten-channel spacing window. The keys come from the originating
search, related seed and strongest topic in the candidate's existing feature
vector. During an append Videre supplies up to ten admitted cards from the end
of the visible feed, in order. This preserves the spacing window when the feed
has grown beyond a single ranking batch. Flow's source
implementations and fixtures are in
[HomeSubjectSpacing.kt](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/ui/screens/home/HomeSubjectSpacing.kt),
[HomeFeedAssembly.kt](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/ui/screens/home/HomeFeedAssembly.kt),
[HomeLoadMorePages.kt](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/ui/screens/home/HomeLoadMorePages.kt)
and [HomeSubjectSpacingTest.kt](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/test/java/io/github/aedev/flow/ui/screens/home/HomeSubjectSpacingTest.kt).
Videre assembles its own bounded Invidious pool and credits distinct, admitted
video IDs across already-fetched pages before applying the shared limit.

The discovery engine uses Flow's search and exploration evidence rules for
learned topics. Videre also checks an exact automatic proposal before balancing
so a high cluster score cannot reintroduce the same unearned bare word.
Positive playback evidence preserves prior negative signals when updating a
topic's counts. Videre also checks evidence before preparing a learned Home
topic tab in the background. Users can still enable that tab in the Home editor.
Chosen interests and manual queries retain their separate input paths.
[NeuroQueryEvidence.kt](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/recommendation/NeuroQueryEvidence.kt),
[NeuroDiscovery.kt](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/recommendation/NeuroDiscovery.kt)
and [the introducing change with fixtures](https://github.com/Flow-Tube/Flow/commit/4424dec9c34b0dec901c4109237194069fd44b81)
document these rules.

### Original extraction

The destination source prefix below is
`android/src/main/kotlin/com/github/dvbeckwitt/videre/recommendations/`.
The upstream prefix is
`app/src/main/java/io/github/aedev/flow/data/recommendation/`.

| Upstream source | Destination | Adaptation |
|---|---|---|
| `NeuroModels.kt` | `video/NeuroModels.kt` | Package changed; UI resource references removed from persona enum; supplied clock added to time buckets; Videre schema and counted-document IDs made explicit. |
| `NeuroScoring.kt`, `NeuroVectorMath.kt`, `NeuroCategories.kt`, `NeuroFormats.kt`, `NeuroClusters.kt`, `NeuroPhrases.kt`, `NeuroKeySpec.kt`, `NeuroChunker.kt`, `NeuroTopicCatalog.kt`, `NeuroLanguages.kt`, `NeuroSpecificity.kt`, `NeuroSearchLearning.kt`, `RankTrace.kt`, `InterestChips.kt` | Corresponding `video/` files | Videre adapts package names and imports, applies creator limits only to known channel IDs and counts title overlap without building temporary sets. Scoring weights retain the original values, including the `0.04` co-watch coefficient. |
| `NeuroTokenizer.kt`, `NeuroText.kt`, `NeuroStemmer.kt` | Corresponding `video/` files | Original multilingual processing and data retained; `ThreadLocal.get()` values explicitly checked for the pinned Kotlin/JDK nullability contract. |
| `NeuroDiscovery.kt` | `video/NeuroDiscovery.kt` | Supplied time also determines year and time bucket; query proposals never execute network requests. |
| `NeuroDisplayForms.kt` | `video/NeuroDisplayForms.kt` | Serialization annotations removed; Videre serializes primitive state maps. |
| `ChannelMemory.kt` | `video/ChannelMemory.kt` | Flow's database-specific history projection removed. Pure rejection/memory rules retained; retrieval remains a Dart concern. |
| `FlowNeuroEngine.kt`, event learning, persona, rejection and rank orchestration | `video/VideoLearning.kt`, `video/VideoEvaluator.kt` | State/clock/event identity passed in; Android singletons, persistence, jobs and remote providers removed. Actual upstream vector, IDF, channel, topic, category, format and language rules retained. |
| `FlowNeuroEngine.interestChips`, `NeuroCategoryStore.kt`; `ui/screens/home/chips/HomeChipPolicies.interestQueries` | `video/VideoDiscovery.kt` | Pinned cluster evidence, stable chip selection, category confidence, and chip query composition. Dart controls when selected queries become Invidious requests. |
| `FlowNeuroEngine.bootstrapFromSubscriptions`, `music/MusicBrainLearn.setFavouriteArtist` | `video/VideoSubscriptionPrior.kt`, `music/MusicEvaluator.kt` | Flow's capped name and pair weights plus the music favorite-artist affinity floor calculate in temporary ranking views. Dart supplies admitted current follows and verifies Music metadata. Blocks and genuine learning survive changes to follows. |
| `NeuroCoWatchStore.kt` | `video/NeuroCoWatchStore.kt` | Original pair confirmation, decay and strongest-neighbour scoring. Related channel IDs come from existing admitted Invidious metadata after a strong signal. The indexes stay in device-local Videre profile storage and are omitted from backups. |
| `ui/screens/player/WatchSessionTracker.kt` (`watchSignalFor`) | `video/VideoEvaluator.kt` | Flow's 20% watched threshold and 10-second navigation-noise floor grade deliberate departures using confirmed elapsed time. Videre preserves neutral handling of interrupted playback. |
| `music/MusicBrainModels.kt`, `MusicBrainLearn.kt`, `MusicBrainRanker.kt`, `MusicBrainMixes.kt` | Corresponding `music/` files | Videre changes the package name, exposes scores internally for diagnostics and retains novelty composition. Artist cooldowns apply before the On Repeat limit and suppressed songs stay last during artist spreading. |
| `music/MusicBrainEngine.kt`, `MusicBrainShelves.kt` | `music/MusicEvaluator.kt` | New pure adapter uses upstream learning/ranking/shelf functions. No automatic history backfill, media URLs or Android state stores. |
| `app/src/main/java/org/tartarus/snowball/` | `android/src/main/java/org/tartarus/snowball/` | Snowball 3.1.1, pinned by Flow to `cd195b51e948a902a4312f023f4a14392516a543`. Generated stemmers/tables are unchanged; unused callback support in `Among`/`SnowballProgram` removed for API 24 compatibility, as detailed below. |
| `app/src/main/resources/neuro/` | `android/src/main/resources/neuro/` | Unmodified stop lists, word frequencies, key lists, Han conversion and topical data. |

`THIRD_PARTY_NOTICES.txt` is copied from Flow's
`app/src/main/assets/licenses/notices.txt`. It includes Snowball's BSD notice,
stopwords-iso's MIT notice, FrequencyWords/OpenSubtitles CC BY-SA 4.0 attribution,
and OpenCC Apache 2.0 attribution. Notices and GPL text are also packaged as Android
assets; the Dart API registers attribution/data notices with Flutter's license UI.

Implementation adaptations are explicit:

- Video and music state remain independent. No Flow extractor, InnerTube client,
  media service, HTTP client, DataStore or repository is part of this package.
- All 1,059 `Among` entries in the seven pinned generated stemmers use the
  three-argument constructor and no callback. The unused `MethodHandle` callback
  constructor/branches are removed from the Snowball support classes because
  Android only supports `invokeExact` from API 26. This preserves Videre's API 24
  floor without changing generated stemming rules; adding callback-based upstream
  tables later requires an explicitly compatible implementation.
- Candidates carry metadata only. Missing artist identity is not inferred from
  an uploader; missing video creator identity does not train a shared empty key.
- Invidious publication timestamps are projected to Flow's relative-age bands.
  Unknown publication dates remain unknown. Genre remains optional.
- Actual playing time determines listen fractions; unknown/zero video durations
  do not create negative feedback. One event describes a finalized occurrence.
  Videre uses the cumulative occurrence semantics in Flow
  `service/Media3MusicService.finalizeListenSession` and
  `MusicBrainEngine.onListenSession` / `awaitWrites`.
  Muzza's pinned `playback/MusicService.kt` uses a periodic queue save and another
  save at service teardown. Videre adapts that cadence to its own elapsed-time
  recommendation journal in `lib/recommendations/playback_checkpoint.dart`.
  Only the finalized or recovered event enters Flow's milestone logic.
- Stable event IDs deduplicate retries within a bounded 1,000-ID history.
  Native evaluation has no durable effects before Dart accepts and saves its result.
- Session state is passed through the caller and expires. The caller clears
  `session` / `sessionAnchor` at process start and profile switches.
- Co-watch and category-channel priors use original rules with the metadata
  Videre already received. Missing related lists and categories remain neutral.
  Flow's remote graph backfill and Android full-video metadata store are outside
  this extraction.
- Permanent manual blocks are bounded, explicit state. Video's **Not interested**
  excludes the specific upload and keeps Flow's channel affinity and topic
  rejection signals in the score. Older snapshots retain their channel
  cooldown timestamps for compatibility.
- Dart applies existing content-filter decisions before supplying candidates.
  Native rankers still apply their own preference blocks, suppression and seen gates.
- Music save/search/skip events do not invent upstream preference weights.
  Likes and elapsed listens use actual MusicBrain functions; repeated listening
  is rewarded independently of video seen suppression.
- Flow `HomeViewModel.recordImpressions`, `FeedImpressionLedger.kt` and
  `PlaybackSessionApplier.recordWatchClick` guide Videre's viewport and
  confirmed explicit watch inputs. Videre retains the 30-minute recount window
  and resets expired impression counts before recording a new view at 14 days
  or later. An automatically advanced or restored occurrence
  does not create a click.
- Creator controls in Flow `ui/screens/settings/taste/HiddenContentScreen.kt`
  remove a single hard block through `FlowNeuroEngine.unblockChannel` or
  `MusicBrainLearn.unblockArtist`. Videre applies those set removals to the
  native and profile snapshot together and keeps the remaining feedback.
- Music metadata excludes artwork URLs. Its session anchor is serialized only
  for stateless calls; genre/time-bucket collections and import sizes are bounded.
- State codecs are Videre-specific and are not an import promise for arbitrary
  Flow Android/desktop backup formats or later upstream schema versions.

Tests retain or adapt pinned upstream scoring, IDF, learning and Android
segmentation fixtures, alongside Videre DTO/isolation/retry tests. They establish
specified behavior, not identical end-to-end recommendations: the candidate
sources, metadata availability and excluded app services differ intentionally.
The upstream Android Chinese segmentation fixture predates its current key-spec
3 rules. Its adapted assertions require Simplified `新闻` for Traditional `新聞`,
matching upstream `NeuroHanRunsTest` and `key_spec_golden.json`; `教学` is required
as the `tutorial` format instead of a topic, matching `NeuroFormats`, and the
Chinese stop-list removal of `入门` is asserted separately.

### Music playback credit

Flow pins the playing track for each listening session, finalizes it when the
performance changes, and keeps the session across equivalent Song/Video
switches and same-track retries. MusicBrain takes the primary artist from the
pinned track and applies the listening milestones to that artist.
[Media3MusicService transitions](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/service/Media3MusicService.kt#L701-L719),
[session finalization](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/service/Media3MusicService.kt#L939-L1043),
[MusicBrainEngine artist selection](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/recommendation/music/MusicBrainEngine.kt#L621-L630),
and [MusicBrainLearn milestones](https://github.com/Flow-Tube/Flow/blob/80a3ee129d3cf5d5430fe126bce706181b06736b/app/src/main/java/io/github/aedev/flow/data/recommendation/music/MusicBrainLearn.kt#L55-L75).

Videre measures each performance using advancing decoder positions. A cover
chosen in the versions picker receives selected-play credit. Automatic
substitution receives autoplay credit. An equivalent upload keeps the original
recording's clock. For a different performance, the local checkpoint and replay
also retain the requested recording's identity so ignoring either recording
excludes this particular listen. Independent plays of the cover keep their own
identity.
