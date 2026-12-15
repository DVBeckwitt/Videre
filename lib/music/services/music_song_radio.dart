import 'package:clipious/content_filter/community_models.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_video_match.dart';
import 'package:clipious/network/network_proxy.dart';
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
}) async {
  final songs = await loadMusicSongRadioCandidates(seed,
      excludeVideoIds: const {},
      isCurrent: isCurrent,
      eligible: eligible,
      catalog: catalog);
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
  bool current() =>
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

  Future<List<Video>> admit(Iterable<MusicTrack> tracks) async {
    await playability.filter(eligibleSongs(tracks),
        toVideo: (song) => song,
        isCurrent: current,
        preferEquivalentVersions: true);
    return current() ? known(tracks) : const [];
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

  final List<MusicTrack> related;
  try {
    related = await source.getRelatedToSong(seed,
        includePlaybackWindow: true,
        excludeVideoIds: excluded,
        isCurrent: current,
        onInstanceFailure: rejected);
  } catch (error) {
    if (!current()) return const [];
    checkRefusal(error);
    rethrow;
  }
  if (!current()) return const [];
  final songs = await admit(related);
  if (!current()) return const [];
  if (instanceRejected || songs.length >= _minimumRelatedSongs) return songs;
  final seedArtist = _publicArtistId(seed);
  final artist = seedArtist ?? songs.map(_publicArtistId).nonNulls.firstOrNull;
  if (artist == null) return songs;
  bool artistCurrent() =>
      current() &&
      (seedArtist != null ||
          known(related).any((song) => _publicArtistId(song) == artist));
  try {
    final supplemental = await source.getSongRadioArtistSongs(artist,
        seed: seed,
        excludeVideoIds: {...excluded, ...related.map((song) => song.videoId)},
        isCurrent: artistCurrent,
        onInstanceFailure: rejected);
    if (!current()) return const [];
    return artistCurrent()
        ? await admit([...related, ...supplemental])
        : known(related);
  } on MusicCatalogUnsupported {
    return current() ? known(related) : const [];
  } catch (error) {
    if (!current()) return const [];
    checkRefusal(error);
    final remaining = known(related);
    if (!artistCurrent() || remaining.isNotEmpty) return remaining;
    rethrow;
  }
}
