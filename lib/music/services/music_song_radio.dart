import 'dart:async';

import 'package:clipious/content_filter/community_models.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/videos/models/video.dart';

final _onlineSongId = RegExp(r'^[a-zA-Z0-9_-]{11}$');
const _relatedSongLimit = 6;
// Add one artist batch only when the verified related lane is less than half full.
const _minimumRelatedSongs = 3;

enum MusicSongRadioResult { started, empty, unavailable, superseded }

bool canUseOnlineMusicSong(Video song) =>
    _onlineSongId.stringMatch(song.videoId) == song.videoId &&
    song.musicMetadata != null &&
    song.explicitMusicDownload == null &&
    !song.downloadPlaybackOnly &&
    !song.filtered &&
    !song.filterHide &&
    song.paid != true &&
    musicVideoAvailable(song);

String? _publicArtistId(Video song) => [
      for (final credit in song.musicMetadata!.artistCredits)
        normalizeChannelId(credit.id),
      normalizeChannelId(song.authorId),
      channelIdFromAuthorUrl(song.authorUrl),
    ].nonNulls.firstOrNull;

Future<List<Video>> loadMusicSongRadio(
  Video seed, {
  required bool Function() isCurrent,
  required Iterable<MusicTrack> Function(Iterable<MusicTrack>) eligible,
  MusicCatalogService? catalog,
  void Function(List<Video>)? onPartialResults,
}) async {
  final songs = await loadMusicSongRadioCandidates(seed,
      excludeVideoIds: const {},
      isCurrent: isCurrent,
      eligible: eligible,
      catalog: catalog,
      onPartialResults: onPartialResults);
  return songs.isEmpty || !isCurrent() ? const [] : [seed, ...songs];
}

/// A bounded, verified batch to append after [seed]. Queue occurrence IDs
/// may differ for two copies of the same recording; exclude its video ID.
Future<List<Video>> loadMusicSongRadioCandidates(
  Video seed, {
  required Set<String> excludeVideoIds,
  required bool Function() isCurrent,
  required Iterable<MusicTrack> Function(Iterable<MusicTrack>) eligible,
  MusicCatalogService? catalog,
  void Function()? onInstanceFailure,
  void Function(Object error)? onInstanceError,
  void Function(List<Video>)? onPartialResults,
  void Function()? onProgress,
}) async {
  if (!isCurrent() || !canUseOnlineMusicSong(seed)) return const [];
  final source = catalog ?? musicCatalogService;
  final database = db;
  final profile = database.profileId;
  final api = service;
  final session = api.sessionRevision;
  final proxy = NetworkProxy.instance;
  final revision = proxy.revision;
  final routeRevision = InstanceActivityPreferences.revision.value;
  bool accountAvailable(Video song) =>
      song.watchSource == null || song.watchSource!.resolve(database) != null;
  var finished = false;
  bool current() =>
      !finished &&
      isCurrent() &&
      identical(db, database) &&
      database.profileId == profile &&
      identical(service, api) &&
      api.sessionRevision == session &&
      !proxy.isChanging &&
      proxy.revision == revision &&
      InstanceActivityPreferences.revision.value == routeRevision &&
      musicVideoAllowed(seed) &&
      accountAvailable(seed);
  if (!current()) return const [];

  final excluded = {seed.videoId, ...excludeVideoIds};
  final playability =
      MusicRecommendationPlayability.forProfile(database, profile);
  Iterable<Video> eligibleSongs(Iterable<MusicTrack> tracks) {
    final seen = <String>{};
    return eligible(tracks.where((track) =>
            !excluded.contains(track.videoId) &&
            automaticMusicCandidate(track.toVideo())))
        .map((track) => track.toVideo())
        .where((song) =>
            canUseOnlineMusicSong(song) &&
            accountAvailable(song) &&
            seen.add(song.videoId));
  }

  List<Video> known(Iterable<MusicTrack> tracks) => playability
      .knownPlayable(eligibleSongs(tracks),
          toVideo: (song) => song, preferEquivalentVersions: true)
      .take(_relatedSongLimit)
      .toList();

  final offered = <Video>[];
  final checked = <String>{};
  final checking = <String>{};
  Future<void> proof = Future<void>.value();

  void progress() {
    if (current()) onProgress?.call();
  }

  void publish(Iterable<MusicTrack> tracks) {
    final report = onPartialResults;
    if (report == null || !current()) return;
    final additions = <Video>[];
    for (final song in known(tracks)) {
      if (offered.length == _relatedSongLimit) break;
      if (offered.any((prior) =>
          prior.videoId == song.videoId ||
          playability.preferKnownCopies([prior, song],
                  toVideo: (item) => item).length ==
              1)) {
        continue;
      }
      offered.add(song);
      additions.add(song);
    }
    if (additions.isNotEmpty) report(additions);
  }

  Future<void> inspect(List<MusicTrack> tracks, bool Function() inScope) async {
    if (!inScope()) return;
    final candidates = eligibleSongs(tracks).toList();
    final fresh = {
      for (final song in candidates)
        if (!checked.contains(song.videoId) && checking.add(song.videoId))
          song.videoId,
    };
    try {
      if (fresh.isNotEmpty) {
        final attempted = <String>{};
        var preempted = playability.waitingForSelectedPlayback;
        void priorityChanged() {
          if (playability.waitingForSelectedPlayback) preempted = true;
        }

        MusicStartupPriority.active.addListener(priorityChanged);
        try {
          await playability.filter(
              candidates.where((song) =>
                  fresh.contains(song.videoId) ||
                  playability.isKnownPlayable(song)),
              toVideo: (song) => song,
              isCurrent: inScope,
              preferEquivalentVersions: true,
              onProbeConsidered: attempted.add,
              onProgress: onPartialResults == null
                  ? null
                  : (_) {
                      if (inScope()) publish(tracks);
                    });
        } finally {
          MusicStartupPriority.active.removeListener(priorityChanged);
        }
        if (!inScope()) return;
        final newlySettled = [
          for (final song in candidates)
            if (fresh.contains(song.videoId) &&
                (playability.isKnownPlayable(song) ||
                    playability.isKnownUnplayable(song)))
              song.videoId,
        ];
        checked.addAll(newlySettled);
        if (!preempted) checked.addAll(attempted);
        if (newlySettled.isNotEmpty) progress();
      }
      if (inScope()) publish(tracks);
    } finally {
      checking.removeAll(fresh);
    }
  }

  void inspectPartial(List<MusicTrack> tracks, bool Function() inScope) {
    // The catalog sends cumulative snapshots. Start only fresh candidates as
    // they arrive and let the shared media policy allocate its probe slots.
    proof = Future.wait([proof, inspect(tracks, inScope)]).then((_) {});
    unawaited(proof.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
  }

  List<Video> result(List<MusicTrack> tracks) {
    if (!current()) return const [];
    if (onPartialResults == null) return known(tracks);
    final allowed = eligibleSongs(tracks).map((song) => song.videoId).toSet();
    return offered
        .where((song) =>
            allowed.contains(song.videoId) && playability.isKnownPlayable(song))
        .toList();
  }

  var instanceRejected = false;
  void rejected() {
    if (instanceRejected) return;
    instanceRejected = true;
    if (current()) onInstanceFailure?.call();
  }

  void checkRefusal(Object error) {
    if (musicDiscoveryMustStop(error) || isMusicGatewayAccessFailure(error)) {
      rejected();
      onInstanceError?.call(error);
    }
  }

  try {
    final List<MusicTrack> related;
    try {
      related = await source.getRelatedToSong(seed,
          includePlaybackWindow: true,
          excludeVideoIds: excluded,
          isCurrent: current,
          onInstanceFailure: rejected,
          onProgress: progress,
          onPartialResults: onPartialResults == null
              ? null
              : (tracks) => inspectPartial(tracks, current));
    } catch (error) {
      if (!current()) return const [];
      checkRefusal(error);
      rethrow;
    }
    if (!current()) return const [];
    if (!instanceRejected) progress();
    await proof;
    await inspect(related, current);
    if (!current()) return const [];
    final songs = result(related);
    if (instanceRejected || songs.length >= _minimumRelatedSongs) return songs;
    final seedArtist = _publicArtistId(seed);
    final artist =
        seedArtist ?? songs.map(_publicArtistId).nonNulls.firstOrNull;
    if (artist == null) return songs;
    bool artistCurrent() =>
        current() &&
        (seedArtist != null ||
            known(related).any((song) => _publicArtistId(song) == artist));
    try {
      final supplemental = await source.getSongRadioArtistSongs(artist,
          seed: seed,
          excludeVideoIds: {
            ...excluded,
            ...related.map((song) => song.videoId)
          },
          isCurrent: artistCurrent,
          onInstanceFailure: rejected,
          onProgress: progress,
          onPartialResults: onPartialResults == null
              ? null
              : (tracks) =>
                  inspectPartial([...related, ...tracks], artistCurrent));
      if (!current()) return const [];
      if (!artistCurrent()) return result(related);
      if (!instanceRejected) progress();
      final combined = [...related, ...supplemental];
      await proof;
      await inspect(combined, artistCurrent);
      return result(artistCurrent() ? combined : related);
    } on MusicCatalogUnsupported {
      return result(related);
    } catch (error) {
      if (!current()) return const [];
      checkRefusal(error);
      final remaining = result(related);
      if (!artistCurrent() || remaining.isNotEmpty) return remaining;
      rethrow;
    }
  } finally {
    finished = true;
  }
}
