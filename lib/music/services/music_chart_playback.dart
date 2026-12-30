import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../globals.dart' as globals;
import '../../network/http_request_cancellation.dart';
import '../../network/network_proxy.dart';
import '../../player/models/music_audio_quality.dart';
import '../../player/models/music_startup_priority.dart';
import '../../settings/models/instance_activity_preferences.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../recommendations/recommendation_service.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/db/progress.dart';
import '../../videos/models/video.dart';
import '../models/music_track.dart';
import '../models/ranked_music_chart.dart';
import 'music_catalog_service.dart';
import 'music_recommendation_playability.dart';
import 'music_recording_matcher.dart';
import 'music_video_match.dart';

(String, String) stockChartRecordingIdentity(MusicChartEntry entry) =>
    musicRecordingIdentity(entry.title, entry.artist);

(String, String) rankedChartRecordingIdentity(MusicChartEntry entry) => (
      chartSongTitle(entry.title),
      entry.primaryArtist ?? chartPrimaryArtist(entry.artist)
    );

String musicChartCatalogQuery(MusicChartEntry entry) {
  final (title, artist) = rankedChartRecordingIdentity(entry);
  return '$title $artist'.trim();
}

final _officialChartRelease = RegExp(
    r'\bofficial\s+(?:audio|(?:(?:music|lyric)\s+)?video|visuali[sz]er|lyrics?)\s*[\])]?$',
    caseSensitive: false);

bool _allowsSongMenu(Video video, MusicRecommendationPlayability playability,
        RecommendationService recommendations) =>
    video.canRoutePublicly &&
    video.musicMetadata != null &&
    !video.downloadPlaybackOnly &&
    video.explicitMusicDownload == null &&
    !playability.isCollectionUpload(video) &&
    !playability.isKnownUnplayable(video) &&
    recommendations.eligibleMusicVideos([video]).isNotEmpty;

typedef _ChartMatch = ({
  MusicRecoveryMatch identity,
  int edition,
  bool official,
  bool album,
  ChartRecordingSource source
});

int _compareFit(_ChartMatch a, _ChartMatch b) {
  if (a.identity != b.identity) {
    return b.identity.index.compareTo(a.identity.index);
  }
  if (a.edition != b.edition) return a.edition.compareTo(b.edition);
  if (a.official != b.official) return a.official ? -1 : 1;
  if (a.album != b.album) return a.album ? -1 : 1;
  return a.source.index.compareTo(b.source.index);
}

/// Prefer the chart edition, then a verified version of the same song. An
/// external chart identifies a recording by credits, without a playable id.
Future<MusicChartPreparationResult?> _matchRankedMusicChartEntry(
    MusicChartEntry entry,
    {required IDbClient database,
    required String profileId,
    required MusicCatalogService catalog,
    required bool Function() isCurrent,
    String? previousRecording,
    _ChartRequest? request,
    Duration Function()? timeRemaining,
    bool retry = false,
    bool includeAlternatives = false}) async {
  final playability =
      MusicRecommendationPlayability.forProfile(database, profileId);
  final routeRevision = playability.routeFailureRevision;
  bool current() =>
      isCurrent() &&
      database.profileId == profileId &&
      playability.routeFailureRevision == routeRevision;
  final (title, artist) = rankedChartRecordingIdentity(entry);
  final recording = MusicVideoRecording.fromArtistTitle(
      title: title, artist: artist, album: entry.album);
  if (!current()) return null;
  // A visible row retries cancelled work. Unusable credits are a final
  // no-match for this lookup, so the listener can search manually.
  if (recording == null) return MusicChartPreparationResult();
  final recommendations = RecommendationService.forProfile(database, profileId);
  final query = musicChartCatalogQuery(entry);
  final attempted = <String>{};
  final seenTracks = <String, MusicTrack>{};
  final equivalents = <Video>[];
  final alternatives = <Video>[];
  final album = musicRecordingLabel(entry.album ?? '');
  var probesRemaining = MusicRecommendationPlayability.maximumConcurrent;
  var unconfirmedAudio = false;
  var searchingExact = false;
  final directIds = <String>{};

  bool exact(MusicTrack track) => matchesMusicRecording(track,
      title: title,
      artist: artist,
      album: entry.album,
      requireAlbumEditionProof: true,
      rankedChart: true);

  bool studioRemaster(MusicTrack track) =>
      matchesUnspecifiedChartStudioRemaster(track,
          title: title, artist: artist, album: entry.album);

  bool equivalent(MusicTrack track) => exact(track) || studioRemaster(track);

  bool creditedAlternative(MusicTrack track, {required bool fullMetadata}) =>
      isCreditedChartAlternative(track, title, artist,
          fullMetadata: fullMetadata);

  Video chartVideo(MusicTrack track) {
    final video = track.toVideo();
    final music = video.musicMetadata!;
    final uploader = track.uploaderName;
    if (uploader == null ||
        music.artist != uploader ||
        track.isArtTrack ||
        music.artistNavigationCredits.any((credit) =>
            musicRecordingLabel(credit.songArtistName) ==
                musicRecordingLabel(artist) ||
            credit.id != null && !credit.inferredFromUploader) ||
        !(exact(track) || creditedAlternative(track, fullMetadata: true))) {
      return video;
    }
    // A label or VEVO channel is not the performer's navigation ID.
    return video.copyWith(musicMetadata: music.withUnlinkedArtist(artist));
  }

  bool offerMenuUpload(MusicTrack track) {
    if (request == null || !current()) return false;
    final topic =
        track.uploaderName?.trim().toLowerCase().endsWith(' - topic') == true;
    if (!track.verifiedRecordingPublisher ||
        track.uploaderChannelId == null ||
        track.discoveryPreview ||
        track.durationSeconds != 0 ||
        !topic &&
            !_officialChartRelease.hasMatch(chartSongTitle(track.title)) ||
        !exact(track)) {
      return false;
    }
    // A failed format lookup reports zero. Only the menu represents that
    // duration as unknown, without admitting the recording for playback.
    final video = chartVideo(track).copyWith(lengthSeconds: null);
    if (!_allowsSongMenu(video, playability, recommendations)) return false;
    request.menuRecording ??= video;
    return request.menuOnly;
  }

  final listings = MusicChartSearchPage(query,
      retry: retry,
      timeRemaining: timeRemaining,
      isSelected: request == null ? null : () => request.playbackSelected,
      firstSelection: request?.firstSelection.future,
      onVerifiedMenuUpload:
          request == null || includeAlternatives ? null : offerMenuUpload,
      canRecheck: (track) =>
          searchingExact &&
          !includeAlternatives &&
          exact(track) &&
          !playability.isKnownUnplayable(track.toVideo()));
  request?.listings = listings;

  _ChartMatch fit(MusicTrack track, {required bool fullMetadata}) {
    final video = track.toVideo();
    final sameRecording = exact(track);
    return (
      identity: sameRecording
          ? MusicRecoveryMatch.preferred
          : studioRemaster(track)
              ? MusicRecoveryMatch.exact
              : creditedAlternative(track, fullMetadata: fullMetadata)
                  ? MusicRecoveryMatch.artistVersion
                  : recording.matchRecovery(video,
                      fullMetadata: fullMetadata,
                      verifiedPublisher: track.verifiedRecordingPublisher),
      edition: sameRecording ? 0 : recording.recoveryEditionDistance(video),
      official: track.isArtTrack || track.verifiedRecordingPublisher,
      album: album.isNotEmpty &&
          album == musicRecordingLabel(track.albumTitle ?? ''),
      source: chartRecordingSource(track)
    );
  }

  MusicChartPreparationResult result({bool routeUnavailable = false}) =>
      MusicChartPreparationResult(
          menuRecording: request?.menuRecording,
          equivalents: equivalents,
          directRecordingIds: directIds,
          alternatives: alternatives,
          probeBudgetExhausted: probesRemaining <= 0,
          routeUnavailable: routeUnavailable,
          routeFailureTransient:
              routeUnavailable && playability.routeFailureTransient,
          routeRetryAfter:
              routeUnavailable ? playability.routeFailureRetryAfter : null);

  // Keep the normal first lookup tight: a playable chart release needs no
  // detail requests for covers or live recordings. Search those only after
  // exhausting the preferred editions. Each query verifies at most eight rows.
  for (final (search, exactOnly, replay) in [
    if (previousRecording != null) (query, true, previousRecording),
    if (!includeAlternatives) (query, true, null),
    if (!includeAlternatives) ('$query Topic', true, null),
    (query, false, null),
    ('$query cover', false, null)
  ]) {
    if (!current()) {
      return isCurrent() && database.profileId == profileId
          ? result(routeUnavailable: true)
          : null;
    }
    if (!exactOnly && request?.menuOnly == true) {
      return MusicChartPreparationResult(
          needsSelectedLookup: true, menuRecording: request?.menuRecording);
    }
    searchingExact = exactOnly;
    List<MusicTrack> tracks;
    var incomplete = false;
    bool likelyRelease(MusicTrack track) => likelyChartRelease(track, artist);
    bool preferred(MusicTrack track) {
      if (!(exactOnly
          ? exact(track)
          : equivalent(track) ||
              creditedAlternative(track, fullMetadata: true))) {
        return false;
      }
      final video = track.toVideo();
      return video.canRoutePublicly &&
          musicVideoAllowed(video) &&
          !playability.isKnownUnplayable(video) &&
          !playability.isCollectionUpload(video) &&
          recommendations.eligibleMusicVideos([video]).isNotEmpty;
    }

    if (replay != null) {
      final verified = await catalog.recheckChartRecording(replay, current);
      if (verified == null || verified.videoId != replay || !exact(verified)) {
        continue;
      }
      tracks = [verified];
    } else {
      try {
        tracks = await catalog.searchRankedChartCandidates(search, current,
            listings: listings,
            isPreferred: includeAlternatives ? null : preferred,
            isPlausible: (track) {
          if (seenTracks.containsKey(track.videoId)) return false;
          final video = track.toVideo();
          return video.canRoutePublicly &&
              (probesRemaining > 0 || playability.isKnownPlayable(video)) &&
              !playability.isCollectionUpload(video) &&
              (exactOnly
                  ? plausibleMusicRecordingTitle(track, title,
                          rankedChart: true) &&
                      (search != query || likelyRelease(track))
                  : plausibleMusicRecordingAlternate(track, title) ||
                      fit(track, fullMetadata: false).identity.index >=
                          MusicRecoveryMatch.creditedCover.index);
        }, compare: (a, b) {
          if (exactOnly && likelyRelease(a) != likelyRelease(b)) {
            return likelyRelease(a) ? -1 : 1;
          }
          return _compareFit(
              fit(a, fullMetadata: false), fit(b, fullMetadata: false));
        });
      } on MusicChartCandidatesIncomplete catch (error) {
        tracks = error.tracks;
        incomplete = true;
      }
      // Some instances intermittently return a public listing without formats.
      // A tap may refresh one exact artist upload before widening the search.
      if (exactOnly &&
          !incomplete &&
          request?.playbackSelected == true &&
          current() &&
          !tracks.any(preferred)) {
        final id = listings.claimIncompleteArtistUpload();
        if (id != null) {
          final fresh = await catalog.recheckChartRecording(
              id, () => current() && request?.playbackSelected == true,
              refreshBudget: listings.selectedBudget,
              alternateOnly:
                  listings.repeatedlyIncomplete || id == previousRecording);
          if (fresh != null &&
              fresh.videoId == id &&
              fresh.hasChartAudioSource &&
              exact(fresh)) {
            tracks = [fresh, ...tracks];
          }
        }
      }
    }
    if (!current()) {
      return isCurrent() && database.profileId == profileId
          ? result(routeUnavailable: true)
          : null;
    }
    for (final track in tracks) {
      seenTracks[track.videoId] = track;
    }
    final stopped = incomplete || !retry && listings.repeatedlyIncomplete;
    final tiers = <_ChartMatch, List<MusicTrack>>{};
    final eligible =
        recommendations.eligibleMusic(seenTracks.values).where((track) {
      final video = track.toVideo();
      return video.canRoutePublicly &&
          musicVideoAllowed(video) &&
          !playability.isCollectionUpload(video);
    }).toList();
    // The same public ID and admitted media formats used by normal playback
    // suffice for an exact artist release. A speculative byte check can be
    // inconclusive even when the selected player's request works.
    if (!includeAlternatives) {
      final matches = eligible
          .where((track) =>
              !track.discoveryPreview &&
              exact(track) &&
              !playability.isKnownUnplayable(track.toVideo()))
          .toList()
        ..sort((a, b) => _compareFit(
            fit(a, fullMetadata: true), fit(b, fullMetadata: true)));
      final direct = matches.where((track) =>
          track.hasChartAudioSource && track.verifiedRecordingPublisher);
      for (final track in direct.take(2)) {
        directIds.add(track.videoId);
        equivalents.add(chartVideo(track));
      }
      if (directIds.isNotEmpty) return result();
      if (request != null) {
        if (matches.isNotEmpty) {
          request.menuRecording = chartVideo(matches.first);
        }
        if (request.menuOnly) {
          if (request.menuRecording != null) {
            return MusicChartPreparationResult(
                needsSelectedLookup: true,
                menuRecording: request.menuRecording);
          }
          if (stopped) {
            return MusicChartPreparationResult.recordingFailure(
                incompleteMetadata: listings.repeatedlyIncomplete);
          }
          continue;
        }
      }
    }
    for (final track in eligible) {
      if (attempted.contains(track.videoId) ||
          (exactOnly && !stopped && !exact(track))) {
        continue;
      }
      final rank = fit(track, fullMetadata: true);
      if (rank.identity.index >= MusicRecoveryMatch.creditedCover.index) {
        (tiers[rank] ??= []).add(track);
      }
    }
    var remaining = 8;
    for (final rank in tiers.keys.toList()..sort(_compareFit)) {
      final batch = tiers[rank]!;
      final copies = batch
          .where((track) => attempted.add(track.videoId))
          .take(remaining)
          .toList();
      if (copies.isEmpty) continue;
      remaining -= copies.length;
      // Normal playback can use a ready runner-up without waiting for one.
      // Explicit Versions and alternative-only results need the full choice.
      for (final (destination, matchingCopies) in [
        (equivalents, copies.where(equivalent).toList()),
        (alternatives, copies.where((track) => !equivalent(track)).toList()),
      ]) {
        final checkingAudio = identical(destination, equivalents);
        final firstPlayable = !includeAlternatives && checkingAudio;
        while (destination.length < 2 && matchingCopies.isNotEmpty) {
          if (playability.waitingForSelectedPlayback) {
            await MusicStartupPriority.waitForBackground(
                checkCurrent: () async {
              if (!current()) throw const HttpRequestCancelled();
            });
          }
          final checked = <String>{};
          Future<MusicTrack?> pick([HttpRequestCancellation? optional]) =>
              playability.pickPreferred(matchingCopies,
                  toVideo: (track) => track.toVideo(),
                  isCurrent: () => optional?.isCancelled != true && current(),
                  stopAfterFirstPlayable: firstPlayable,
                  retryFailedProbes: retry &&
                      !includeAlternatives &&
                      probesRemaining > 0 &&
                      destination.isEmpty,
                  maximumUnknownProbes: firstPlayable && destination.isNotEmpty
                      ? 0
                      : probesRemaining,
                  onProbeConsidered: (id) {
                    probesRemaining--;
                    checked.add(id);
                    if (checkingAudio) request?.checkedAudio = true;
                  });
          final MusicTrack? playable;
          if (!includeAlternatives &&
              equivalents.isNotEmpty &&
              identical(destination, alternatives)) {
            // A live or cover version can accompany a studio match if it is
            // ready promptly. Leave slower checks to explicit Versions.
            final optional = HttpRequestCancellation();
            final detach =
                HttpRequestCancellation.current?.onCancel(optional.cancel);
            try {
              playable = await optional
                  .run(() => pick(optional))
                  .timeout(const Duration(milliseconds: 100), onTimeout: () {
                optional.cancel();
                return null;
              });
            } finally {
              detach?.call();
            }
          } else {
            playable = await pick();
          }
          if (!current()) {
            return isCurrent() && database.profileId == profileId
                ? result(routeUnavailable: true)
                : null;
          }
          if (playable == null) {
            if (checkingAudio &&
                matchingCopies.any((track) {
                  final video = track.toVideo();
                  return !playability.isCollectionUpload(video) &&
                      (playability.hasInconclusiveEvidence(video) ||
                          checked.contains(track.videoId) &&
                              !playability.isKnownUnplayable(video));
                })) {
              unconfirmedAudio = true;
            }
            break;
          }
          matchingCopies.remove(playable);
          final video = chartVideo(playable);
          // Its opening may have supplied a tracklist missing from search.
          if (!playability.isCollectionUpload(video)) destination.add(video);
        }
      }
      if (!includeAlternatives && equivalents.length >= 2) return result();
      if (remaining == 0) break;
    }
    if (stopped) {
      // Retain verified recordings within the original opening budget, but
      // never launch another metadata query after the failed verification.
      return equivalents.isNotEmpty || alternatives.isNotEmpty
          ? result()
          : MusicChartPreparationResult.recordingFailure(
              menuRecording: request?.menuRecording,
              incompleteMetadata: listings.repeatedlyIncomplete,
              unconfirmedAudio: unconfirmedAudio);
    }
    if (alternatives.isNotEmpty ||
        (!includeAlternatives && equivalents.isNotEmpty)) {
      return result();
    }
    if (replay == null &&
        attempted.isEmpty &&
        !listings.hasIncompleteMetadata &&
        request?.selected == false) {
      return MusicChartPreparationResult(
          needsSelectedLookup: true, menuRecording: request?.menuRecording);
    }
  }
  if ((listings.hasIncompleteMetadata || unconfirmedAudio) &&
      equivalents.isEmpty &&
      alternatives.isEmpty) {
    return MusicChartPreparationResult.recordingFailure(
        menuRecording: request?.menuRecording,
        incompleteMetadata: listings.repeatedlyIncomplete,
        unconfirmedAudio: unconfirmedAudio);
  }
  return result();
}

/// The metadata-only selection and verified choices from chart preparation.
class MusicChartPreparationResult {
  /// A verified exact match for song actions, independent of audio admission.
  final Video? menuRecording;
  final List<Video> equivalents;
  final Set<String> directRecordingIds;
  final List<Video> alternatives;
  final bool needsSelectedLookup;
  final bool probeBudgetExhausted;
  final bool routeUnavailable;
  // The current route could not verify this recording. Other rows may work.
  final bool recordingUnavailable;
  final bool incompleteMetadata;
  final bool unconfirmedAudio;
  bool get instanceUnavailable => routeUnavailable && !recordingUnavailable;
  final bool routeFailureTransient;
  final Duration? routeRetryAfter;

  MusicChartPreparationResult({
    this.menuRecording,
    Iterable<Video> equivalents = const [],
    Iterable<String> directRecordingIds = const [],
    Iterable<Video> alternatives = const [],
    this.needsSelectedLookup = false,
    this.probeBudgetExhausted = false,
    this.routeUnavailable = false,
    this.recordingUnavailable = false,
    this.incompleteMetadata = false,
    this.unconfirmedAudio = false,
    this.routeFailureTransient = false,
    this.routeRetryAfter,
  })  : equivalents = List.unmodifiable(equivalents),
        directRecordingIds = Set.unmodifiable(directRecordingIds),
        alternatives = List.unmodifiable(alternatives);

  MusicChartPreparationResult.recordingFailure(
      {Video? menuRecording,
      bool incompleteMetadata = false,
      bool unconfirmedAudio = false})
      : this(
            menuRecording: menuRecording,
            recordingUnavailable: true,
            incompleteMetadata: incompleteMetadata,
            unconfirmedAudio: unconfirmedAudio,
            routeUnavailable: true,
            routeFailureTransient: true);

  Video? get preferred => equivalents.firstOrNull;
}

Future<Video?> resolveRankedMusicChartEntry(
  MusicChartEntry entry, {
  required IDbClient database,
  required String profileId,
  required MusicCatalogService catalog,
  required bool Function() isCurrent,
}) async =>
    (await _matchRankedMusicChartEntry(entry,
            database: database,
            profileId: profileId,
            catalog: catalog,
            isCurrent: isCurrent))
        ?.preferred;

typedef _ChartKey = (String, String, String);
typedef _ChartScope = (int, int, int, MusicStreamingQuality, int);

enum _ChartPurpose { warm, menu, playback }

class _ChartRequest {
  final MusicChartEntry entry;
  // A visible row can still own a warm request after the user taps elsewhere.
  final _owners = <bool Function(), _ChartPurpose>{};
  Video? menuRecording;
  String? replay;
  final firstSelection = Completer<void>();
  final completion = Completer<MusicChartPreparationResult?>();
  MusicChartSearchPage? listings;
  bool checkedAudio = false;
  bool retry = false;
  bool includeAlternatives = false;

  _ChartRequest(this.entry);
  bool get current => _owners.keys.any((current) => current());
  bool _has(_ChartPurpose purpose) =>
      _owners.entries.any((owner) => owner.value == purpose && owner.key());
  bool get playbackSelected => _has(_ChartPurpose.playback);
  bool get selected => playbackSelected || _has(_ChartPurpose.menu);
  bool get menuOnly => _has(_ChartPurpose.menu) && !playbackSelected;

  void attach(bool Function() isCurrent, _ChartPurpose purpose) {
    _owners.removeWhere((current, _) => !current());
    final previous = _owners[isCurrent];
    if (previous == null || previous.index < purpose.index) {
      _owners[isCurrent] = purpose;
    }
    if (purpose == _ChartPurpose.playback && !firstSelection.isCompleted) {
      firstSelection.complete();
    }
  }
}

/// Shared between the compact shelf and the expanded chart. All preparation
/// requests use one worker, with selected rows ahead of queued visible rows.
/// Cache entries contain catalog metadata only, never signed audio URLs.
class MusicChartPreparation extends ChangeNotifier {
  static final _profiles = Expando<Map<String, MusicChartPreparation>>();
  static final _testClocks = Expando<Map<String, DateTime Function()>>();

  @visibleForTesting
  static void installClockForTesting(
      IDbClient database, DateTime Function() clock) {
    (_testClocks[database] ??= {})[database.profileId] = clock;
  }

  static const _maximumQueued = 6;
  static const _maximumResults = 100;
  static const _maximumPlaybackRecoveries = 32;
  static const _readyLifetime = Duration(minutes: 2);
  static const _retryLifetime = Duration(seconds: 30);
  static const _transientProbeDelay = Duration(seconds: 2);
  static const _lookupLimit = Duration(seconds: 10);
  // One chart lookup can fan out into search, details and playback checks.
  // Space background starts even when a fast server returns immediately.
  static const _warmSpacing = Duration(seconds: 1);

  factory MusicChartPreparation.forProfile(
      IDbClient database, String profileId, MusicCatalogService catalog) {
    final profiles = _profiles[database] ??= {};
    final existing = profiles[profileId];
    if (existing != null && identical(existing._catalog, catalog)) {
      return existing;
    }
    existing?._invalidate();
    return profiles[profileId] =
        MusicChartPreparation._(database, profileId, catalog);
  }

  MusicChartPreparation._(this._database, this._profileId, this._catalog);

  final IDbClient _database;
  final String _profileId;
  final MusicCatalogService _catalog;
  MusicRecommendationPlayability get _playability =>
      MusicRecommendationPlayability.forProfile(_database, _profileId);

  bool allowsRecording(Video video) => !_playability.isCollectionUpload(video);

  bool allowsSongMenu(Video video) =>
      _active &&
      _allowsSongMenu(video, _playability,
          RecommendationService.forProfile(_database, _profileId));

  final _requests = <_ChartKey, _ChartRequest>{};
  final _results = <_ChartKey,
      ({MusicChartPreparationResult result, DateTime until, String? replay})>{};
  final _selected = <_ChartKey, (Video, bool)>{};
  final _versionsChecked = <_ChartKey>{};
  DateTime? _routeRetryAt;
  bool _routeFailureTransient = false;
  bool _routeCanResume = false;
  DateTime? _nextWarmAt;
  Timer? _warmTimer;
  Timer? _handoffTimer;
  final _playbackRecoveries =
      <String, ({String videoId, List<Video> equivalents, DateTime until})>{};
  _ChartRequest? _running;
  HttpRequestCancellation? _cancellation;
  _ChartScope? _scope;
  bool _draining = false;
  bool _retired = false;

  DateTime _now() =>
      _testClocks[_database]?[_profileId]?.call() ?? DateTime.now();

  /// An equality-stable token for a row's current preparation lifetime.
  Object get warmScope => (this, _active ? _liveScope : null);

  _ChartScope get _liveScope => (
        NetworkProxy.instance.revision,
        InstanceActivityPreferences.revision.value,
        globals.service.sessionRevision,
        MusicStreamingQuality.forDatabase(_database.forProfile(_profileId)),
        identityHashCode(globals.service),
      );

  bool get _active =>
      !_retired &&
      _database.profileId == _profileId &&
      !NetworkProxy.instance.isChanging;

  _ChartKey _key(MusicChartEntry entry) {
    final (title, artist) = rankedChartRecordingIdentity(entry);
    return (
      musicRecordingLabel(title),
      musicRecordingLabel(artist),
      musicRecordingLabel(entry.album ?? '')
    );
  }

  final _played = <(String, String), String>{};
  int? _historyRevision;

  String? _previousRecording(MusicChartEntry entry) {
    if (!_active || _database.musicHistoryRecordingPaused) return null;
    (String, String) key(String title, String artist, {bool upload = false}) {
      final (song, artistName) = upload
          ? chartUploadIdentity(title, artist)
          : (chartSongTitle(title), artist);
      return (
        musicRecordingLabel(song),
        musicRecordingLabel(chartPrimaryArtist(artistName)),
      );
    }

    final revision = playbackHistoryRevision.membershipRevision;
    if (_historyRevision != revision) {
      _played.clear();
      for (final event in _database.recentCatalogListens(_maximumResults)) {
        final history = event.entry;
        final music = history.musicMetadata;
        if (music == null ||
            !history.publicRecording ||
            history.playedFromDownload) {
          continue;
        }
        _played.putIfAbsent(
            key(music.title, music.artist, upload: !music.isArtTrack),
            () => event.trackId);
      }
      _historyRevision = revision;
    }
    final (title, artist, _) = _key(entry);
    return _played[(title, artist)];
  }

  void _clear() {
    _cancellation?.cancel();
    _cancelDrainTimers();
    _nextWarmAt = null;
    _results.clear();
    _played.clear();
    _historyRevision = null;
    _selected.clear();
    _versionsChecked.clear();
    _routeRetryAt = null;
    _routeFailureTransient = false;
    _routeCanResume = false;
    _playbackRecoveries.clear();
    for (final request in _requests.values) {
      if (!request.completion.isCompleted) request.completion.complete(null);
    }
    _requests.clear();
  }

  void _invalidate() {
    _retired = true;
    _clear();
  }

  bool _refreshScope() {
    if (!_active) return false;
    final scope = _liveScope;
    if (_scope != scope) {
      _clear();
      _scope = scope;
    }
    return true;
  }

  MusicChartPreparationResult? resultFor(MusicChartEntry entry) {
    if (!_refreshScope()) return null;
    final key = _key(entry);
    final cached = _results[key];
    // A shared route pause says nothing about rows we have never checked.
    if (cached == null) return null;
    if (!_now().isBefore(cached.until) ||
        cached.replay != null && cached.replay != _previousRecording(entry)) {
      _results.remove(key);
      _versionsChecked.remove(key);
      return null;
    }
    final result = _individualRecordings(cached.result);
    if (!identical(result, cached.result) &&
        result.equivalents.isEmpty &&
        result.alternatives.isEmpty) {
      // A previously ready copy has since been identified as a set. The next
      // lookup can now check the singles it skipped on that successful pass.
      if (result.menuRecording != null && !result.instanceUnavailable) {
        return MusicChartPreparationResult(
            needsSelectedLookup: true, menuRecording: result.menuRecording);
      }
      _results.remove(key);
      _versionsChecked.remove(key);
      return null;
    }
    return result;
  }

  MusicChartPreparationResult _individualRecordings(
      MusicChartPreparationResult result) {
    final menu = result.menuRecording;
    final dropMenu = menu != null && !allowsRecording(menu);
    if (!dropMenu &&
        !result.equivalents
            .followedBy(result.alternatives)
            .any(_playability.isCollectionUpload)) {
      return result;
    }
    return MusicChartPreparationResult(
      menuRecording: dropMenu ? null : menu,
      needsSelectedLookup: result.needsSelectedLookup,
      equivalents: result.equivalents.where(allowsRecording),
      directRecordingIds: result.directRecordingIds,
      alternatives: result.alternatives.where(allowsRecording),
      probeBudgetExhausted: result.probeBudgetExhausted,
      routeUnavailable: result.routeUnavailable,
      recordingUnavailable: result.recordingUnavailable,
      incompleteMetadata: result.incompleteMetadata,
      unconfirmedAudio: result.unconfirmedAudio,
      routeFailureTransient: result.routeFailureTransient,
      routeRetryAfter: result.routeRetryAfter,
    );
  }

  bool isPending(MusicChartEntry entry) =>
      _refreshScope() && _requests.containsKey(_key(entry));

  /// A null Future means no request was queued. A null completion means the
  /// queued work was revoked, so a still-visible row may request it again.
  Future<MusicChartPreparationResult?>? warm(MusicChartEntry entry,
      {required bool Function() isCurrent}) {
    if (!isCurrent() || !_refreshScope()) return null;
    final key = _key(entry);
    if (_results.containsKey(key)) {
      final cached = resultFor(entry);
      if (cached != null) return Future.value(cached);
    }
    final pending = _requests[key];
    if (pending != null) {
      pending.attach(isCurrent, _ChartPurpose.warm);
      return pending.completion.future;
    }
    discardObsoleteRequests();
    if (_requests.length >= _maximumQueued || _routeCoolingDown) return null;
    return _enqueue(entry, isCurrent, purpose: _ChartPurpose.warm);
  }

  bool get _routeCoolingDown => _routeRetryAt?.isAfter(_now()) == true;

  /// Visible rows may resume after a transient failure or a server delay.
  /// Refusals without a retry window require an explicit action.
  Duration? get warmRetryDelay {
    final remaining = _routeRetryAt?.difference(_now());
    if (!_routeCanResume || remaining == null || remaining <= Duration.zero) {
      return null;
    }
    // Timer truncates fractional milliseconds. Round up to avoid waking
    // before the server window ends and consuming the row's only retry.
    return Duration(milliseconds: (remaining.inMicroseconds + 999) ~/ 1000);
  }

  /// An explicit retry can test a transient outage. A refusal or server
  /// cooldown continues to block all chart requests.
  bool get canRetryRoute => !_routeCoolingDown || _routeFailureTransient;

  bool canCheckVersions(MusicChartEntry entry) {
    final result = resultFor(entry);
    return result != null &&
        !result.instanceUnavailable &&
        canRetryRoute &&
        !_versionsChecked.contains(_key(entry));
  }

  Video? selectedFor(MusicChartEntry entry) {
    final selected = _selected[_key(entry)];
    if (selected == null) return null;
    final result = resultFor(entry);
    if (result == null) return null;
    return [...result.equivalents, ...result.alternatives]
        .where((video) => video.videoId == selected.$1.videoId)
        .firstOrNull;
  }

  void selectVersion(MusicChartEntry entry, Video video) {
    final result = resultFor(entry);
    if (result == null ||
        ![...result.equivalents, ...result.alternatives]
            .any((candidate) => candidate.videoId == video.videoId)) {
      return;
    }
    _selected[_key(entry)] = (
      video,
      result.alternatives
          .any((candidate) => candidate.videoId == video.videoId),
    );
    if (_selected.length > _maximumResults) {
      _selected.remove(_selected.keys.first);
    }
    notifyListeners();
  }

  Future<MusicChartPreparationResult?> versions(MusicChartEntry entry,
      {required bool Function() isCurrent}) async {
    final prepared = await prepare(entry, isCurrent: isCurrent);
    if (prepared == null ||
        !isCurrent() ||
        prepared.instanceUnavailable ||
        !canRetryRoute ||
        prepared.alternatives.isNotEmpty ||
        _versionsChecked.contains(_key(entry))) {
      return prepared;
    }
    return _enqueue(entry, isCurrent,
        purpose: _ChartPurpose.playback,
        includeAlternatives: true,
        retry: prepared.recordingUnavailable);
  }

  Future<MusicChartPreparationResult?> prepare(MusicChartEntry entry,
      {required bool Function() isCurrent,
      bool retry = false,
      bool forMenu = false}) async {
    if (!isCurrent() || !_refreshScope()) return null;
    final key = _key(entry);
    final cached = resultFor(entry);
    if (forMenu) {
      final pending = _requests[key];
      if (pending != null &&
          pending.current &&
          pending.menuRecording != null &&
          (pending.replay == null ||
              pending.replay == _previousRecording(entry))) {
        return MusicChartPreparationResult(
            needsSelectedLookup: true, menuRecording: pending.menuRecording);
      }
      if (cached != null &&
          !cached.instanceUnavailable &&
          cached.menuRecording != null) {
        return cached;
      }
    }
    final complete = cached != null && !cached.needsSelectedLookup;
    if (_routeCoolingDown && (!retry || !canRetryRoute)) {
      return complete
          ? cached
          : MusicChartPreparationResult(routeUnavailable: true);
    }
    if (!retry && complete) return cached;
    if (retry) {
      _results.remove(key);
      _versionsChecked.remove(key);
    }
    final scope = _scope;
    final result = await _enqueue(entry, isCurrent,
        purpose: forMenu ? _ChartPurpose.menu : _ChartPurpose.playback,
        retry: retry);
    return isCurrent() && _active && _liveScope == scope ? result : null;
  }

  void _discard(_ChartKey key, _ChartRequest request) {
    if (!identical(_requests[key], request)) return;
    _requests.remove(key);
    request.completion.complete(null);
    if (identical(request, _running)) _cancellation?.cancel();
  }

  void discardObsoleteRequests() {
    for (final item in _requests.entries.toList()) {
      if (!item.value.current) _discard(item.key, item.value);
    }
    if (_requests.isEmpty) _cancelDrainTimers();
  }

  void _cancelDrainTimers() {
    _cancelWarmTimer();
    _handoffTimer?.cancel();
    _handoffTimer = null;
  }

  void _cancelWarmTimer() {
    _warmTimer?.cancel();
    _warmTimer = null;
  }

  void _scheduleDrain() {
    if (_draining || _warmTimer != null || _handoffTimer != null) return;
    _draining = true;
    scheduleMicrotask(_drain);
  }

  Future<MusicChartPreparationResult?> _enqueue(
      MusicChartEntry entry, bool Function() isCurrent,
      {required _ChartPurpose purpose,
      bool includeAlternatives = false,
      bool retry = false}) {
    final selected = purpose != _ChartPurpose.warm;
    discardObsoleteRequests();
    final key = _key(entry);
    final running = _running;
    if (selected && running != null) {
      final runningKey = _key(running.entry);
      // A dispatched lookup has already chosen its cache and retry policy.
      if (runningKey == key ? retry && !running.retry : !running.selected) {
        _discard(runningKey, running);
      }
    }
    final newlyQueued = !_requests.containsKey(key);
    final request = _requests.putIfAbsent(key, () => _ChartRequest(entry));
    request.attach(isCurrent, purpose);
    request.retry |= retry;
    request.includeAlternatives |= includeAlternatives;
    if (selected) _cancelWarmTimer();
    _scheduleDrain();
    if (newlyQueued && _active) notifyListeners();
    return request.completion.future;
  }

  Future<void> _drain() async {
    var yieldAfterCancellation = false;
    try {
      while (_refreshScope() && _requests.isNotEmpty) {
        discardObsoleteRequests();
        if (_requests.isEmpty) break;
        final request = _requests.values.firstWhere(
            (request) => request.selected && request.current,
            orElse: () => _requests.values.first);
        final delay = _nextWarmAt?.difference(_now()) ?? Duration.zero;
        // Allow a cancelled lookup to unwind before its successor starts.
        // This timer can be retired if that successor also loses its owner.
        if (yieldAfterCancellation) {
          _handoffTimer = Timer(Duration.zero, () {
            _handoffTimer = null;
            _scheduleDrain();
          });
          return;
        }
        if (!request.selected && !_routeCoolingDown && delay > Duration.zero) {
          _warmTimer = Timer(delay, () {
            _warmTimer = null;
            _nextWarmAt = null;
            _scheduleDrain();
          });
          return;
        }
        final key = _key(request.entry);
        final scope = _scope;
        final cancellation = HttpRequestCancellation();
        _running = request;
        _cancellation = cancellation;
        bool current() =>
            _active &&
            _liveScope == scope &&
            identical(_requests[key], request) &&
            request.current &&
            (request.replay == null ||
                request.replay == _previousRecording(request.entry));
        MusicChartPreparationResult? result;
        var refusal = false;
        final deferred =
            _routeCoolingDown && (!request.retry || !canRetryRoute);
        try {
          if (current() && deferred) {
            result = MusicChartPreparationResult(routeUnavailable: true);
          } else if (current()) {
            _nextWarmAt = _now().add(_warmSpacing);
            final timeout = Completer<MusicChartPreparationResult>();
            final deadline = _now().add(_lookupLimit);
            final cancelTimeout =
                MusicStartupPriority.scheduleBackgroundTimeout(
              _lookupLimit,
              () {
                timeout.complete(MusicChartPreparationResult.recordingFailure(
                    menuRecording: request.menuRecording,
                    incompleteMetadata: !request.checkedAudio &&
                        request.listings?.hasIncompleteMetadata == true,
                    unconfirmedAudio: request.checkedAudio));
                cancellation.cancel();
              },
              now: _now,
            );
            try {
              request.replay = request.includeAlternatives
                  ? _results[key]?.replay
                  : request.retry
                      ? null
                      : _previousRecording(request.entry);
              // Revocation releases the worker even if the lookup never returns.
              result = await Future.any<MusicChartPreparationResult?>([
                request.completion.future,
                timeout.future,
                cancellation.run(() => _matchRankedMusicChartEntry(
                    request.entry,
                    database: _database,
                    profileId: _profileId,
                    catalog: _catalog,
                    isCurrent: () => !cancellation.isCancelled && current(),
                    previousRecording:
                        request.includeAlternatives ? null : request.replay,
                    retry: request.retry,
                    request: request,
                    timeRemaining: () => deadline.difference(_now()),
                    includeAlternatives: request.includeAlternatives)),
              ]);
            } finally {
              cancelTimeout();
            }
            yieldAfterCancellation = cancellation.isCancelled;
          }
        } on InvidiousServiceError catch (error) {
          if (current()) {
            refusal = error.retryAfterIsInvalid ||
                const {401, 403}.contains(error.statusCode) ||
                error.errorCode == 'Invalid scope' ||
                error.isGatewayAccessFailure && !error.isRateLimited;
            result = MusicChartPreparationResult(
                routeUnavailable: true,
                routeFailureTransient: !musicDiscoveryMustStop(error) &&
                    error.retryAfter == null &&
                    isMusicBrowseConnectionFailure(error),
                routeRetryAfter: error.retryAfter ??
                    (error.isRateLimited ? _retryLifetime : null));
          }
        } on Exception catch (error) {
          if (current()) {
            result = error is! TimeoutException &&
                    (isMusicBrowseConnectionFailure(error) ||
                        isMusicGatewayAccessFailure(error))
                ? MusicChartPreparationResult(
                    routeUnavailable: true,
                    routeFailureTransient:
                        isMusicBrowseConnectionFailure(error))
                : MusicChartPreparationResult.recordingFailure();
          }
        } on StateError {
          if (current()) {
            result = MusicChartPreparationResult.recordingFailure();
          }
        }
        // A cooldown is shared state, never a cached verdict on an
        // unattempted song. It may be cleared by a successful manual retry.
        if (!current()) {
          result = null;
        } else if (result != null && !deferred) {
          if (result.incompleteMetadata) {
            _nextWarmAt = _now().add(_retryLifetime);
          } else if (result.instanceUnavailable) {
            final delay = result.routeRetryAfter ?? Duration.zero;
            // Give one worker a prompt route probe. Repeated failures and
            // server-directed pauses retain the normal shared backoff.
            final transient = result.routeFailureTransient &&
                result.routeRetryAfter == null &&
                !refusal;
            final firstTransient = transient && _routeRetryAt == null;
            final minimum =
                firstTransient ? _transientProbeDelay : _retryLifetime;
            _routeRetryAt = _now().add(delay > minimum ? delay : minimum);
            _routeFailureTransient = firstTransient;
            _routeCanResume = !refusal && (transient || delay > Duration.zero);
          } else if (!result.recordingUnavailable && _routeRetryAt != null) {
            _results
                .removeWhere((_, cached) => cached.result.instanceUnavailable);
            _routeRetryAt = null;
            _routeFailureTransient = false;
            _routeCanResume = false;
          }
          final old = _results[key];
          if (request.includeAlternatives && old != null) {
            List<Video> merge(List<Video> initial, List<Video> next) => {
                  for (final video in [...initial, ...next])
                    video.videoId: video
                }.values.toList();
            result = MusicChartPreparationResult(
                menuRecording: old.result.menuRecording,
                equivalents: merge(old.result.equivalents, result.equivalents),
                directRecordingIds: {
                  ...old.result.directRecordingIds,
                  ...result.directRecordingIds
                },
                alternatives:
                    merge(old.result.alternatives, result.alternatives),
                probeBudgetExhausted: result.probeBudgetExhausted,
                routeUnavailable: result.routeUnavailable,
                recordingUnavailable: result.recordingUnavailable,
                incompleteMetadata: result.incompleteMetadata,
                unconfirmedAudio: result.unconfirmedAudio,
                routeFailureTransient: result.routeFailureTransient,
                routeRetryAfter: result.routeRetryAfter);
          }
          final selected = _selected[key];
          if (selected != null &&
              !result.needsSelectedLookup &&
              !result.routeUnavailable &&
              allowsRecording(selected.$1)) {
            final choices =
                selected.$2 ? result.alternatives : result.equivalents;
            if (!choices.any((video) => video.videoId == selected.$1.videoId)) {
              // Keep a listener's explicit recording identity. Its availability
              // is checked by the normal playback admission before opening it.
              result = MusicChartPreparationResult(
                  menuRecording: result.menuRecording,
                  directRecordingIds: result.directRecordingIds,
                  equivalents: selected.$2
                      ? result.equivalents
                      : [selected.$1, ...result.equivalents],
                  alternatives: selected.$2
                      ? [selected.$1, ...result.alternatives]
                      : result.alternatives);
            }
          }
          result = _individualRecordings(result);
          if (request.includeAlternatives && !result.routeUnavailable) {
            _versionsChecked.add(key);
          }
          // A failed search for extra versions does not invalidate a ready
          // recording or extend its lifetime. Instance failures still apply.
          final keepPrepared = request.includeAlternatives &&
              result.recordingUnavailable &&
              old?.result.preferred != null;
          if (!keepPrepared) {
            final replay = request.replay;
            _results[key] = (
              result: result,
              replay: replay != null &&
                      (result.menuRecording?.videoId == replay ||
                          result.equivalents
                              .any((video) => video.videoId == replay))
                  ? replay
                  : null,
              until: result.instanceUnavailable && _routeRetryAt != null
                  ? _routeRetryAt!
                  : _now().add(result.preferred != null
                      ? _readyLifetime
                      : _retryLifetime)
            );
          }
          if (_results.length > _maximumResults) {
            _selected.remove(_results.keys.first);
            _versionsChecked.remove(_results.keys.first);
            _results.remove(_results.keys.first);
          }
        }
        if (identical(_requests[key], request)) _requests.remove(key);
        if (!request.completion.isCompleted) {
          request.completion.complete(result);
        }
        _running = null;
        _cancellation = null;
        if (_active) notifyListeners();
      }
    } finally {
      _draining = false;
    }
  }

  static bool hasPlaybackBackup(IDbClient database, Video selected) {
    final chart = _profiles[database]?[database.profileId];
    if (chart == null ||
        !chart._playbackRecoveries.containsKey(selected.queueEntryId)) {
      return false;
    }
    return chart.recoveryEquivalents(selected)?.isNotEmpty == true;
  }

  List<Video>? recoveryEquivalents(Video selected) {
    if (!_refreshScope()) return null;
    final occurrence = selected.queueEntryId;
    if (occurrence == null) return null;
    _expirePlaybackRecoveries();
    final recovery = _playbackRecoveries[occurrence];
    if (recovery == null || recovery.videoId != selected.videoId) return null;
    return RecommendationService.forProfile(_database, _profileId)
        .eligibleMusicVideos(recovery.equivalents)
        .where((video) =>
            musicVideoAllowed(video) &&
            !_playability.isKnownUnplayable(video) &&
            allowsRecording(video))
        .toList();
  }

  void _expirePlaybackRecoveries() {
    final now = _now();
    _playbackRecoveries
        .removeWhere((_, recovery) => !now.isBefore(recovery.until));
  }

  Future<List<Video>> playbackCandidates(MusicChartEntry entry,
      {required bool Function() isCurrent, Video? preferred}) async {
    if (!isCurrent() || preferred != null && !allowsRecording(preferred)) {
      return [];
    }
    final result = await prepare(entry, isCurrent: isCurrent);
    if (result == null || !isCurrent() || !_active) return [];
    final scope = _scope;
    bool current() => isCurrent() && _active && _liveScope == scope;
    final chosen = preferred ?? selectedFor(entry);
    if (chosen != null && !allowsRecording(chosen)) return [];
    final explicitId = chosen?.videoId;
    final explicit = chosen != null &&
        result.alternatives.any((candidate) => candidate.videoId == explicitId);
    final candidates = explicit
        ? result.alternatives
            .where((candidate) => candidate.videoId == explicitId)
            .toList()
        : [
            if (chosen != null)
              ...result.equivalents
                  .where((candidate) => candidate.videoId == explicitId),
            ...result.equivalents
                .where((candidate) => candidate.videoId != explicitId),
          ];
    final eligible = RecommendationService.forProfile(_database, _profileId)
        .eligibleMusicVideos(candidates)
        .where((video) =>
            musicVideoAllowed(video) &&
            allowsRecording(video) &&
            (!result.directRecordingIds.contains(video.videoId) ||
                !_playability.isKnownUnplayable(video)))
        .toList();
    if (chosen == null &&
        eligible.length > 1 &&
        result.directRecordingIds.contains(eligible.first.videoId)) {
      final confirmed = eligible.indexWhere((video) =>
          result.directRecordingIds.contains(video.videoId) &&
          _playability.hasConfirmedPlayback(video));
      if (confirmed > 0) eligible.insert(0, eligible.removeAt(confirmed));
    }
    final ready = _playability.knownPlayable(eligible, toVideo: (v) => v);
    final admitted = eligible
        .where((video) =>
            ready.contains(video) ||
            !explicit &&
                result.directRecordingIds.contains(video.videoId) &&
                video.canRoutePublicly)
        .toList();
    final firstReady =
        admitted.isNotEmpty && identical(admitted.first, eligible.first);
    final verified = firstReady
        ? admitted
        : await _playability.filter(eligible,
            toVideo: (video) => video, isCurrent: current);
    if (!current() || chosen != null && !allowsRecording(chosen)) return [];
    final playable = verified.where(allowsRecording).toList();
    if (playable.isEmpty) return [];
    // Recovery belongs to a particular chart tap. Ordinary queue items with
    // the same YouTube id must continue using normal music recovery.
    final occurrence = 'music-chart:${const Uuid().v4()}';
    final selected = playable.first.copyWith(queueEntryId: occurrence);
    _expirePlaybackRecoveries();
    _playbackRecoveries[occurrence] = (
      videoId: selected.videoId,
      // Recovery loads fresh media for these matched copies if the selected
      // decoder actually fails. No media URLs are retained here.
      equivalents: List.unmodifiable(firstReady
          ? eligible.skip(1).where((v) => !_playability.isKnownUnplayable(v))
          : playable.skip(1)),
      until: _now().add(_readyLifetime),
    );
    if (_playbackRecoveries.length > _maximumPlaybackRecoveries) {
      _playbackRecoveries.remove(_playbackRecoveries.keys.first);
    }
    return [selected, ...playable.skip(1)];
  }
}
