import '../../recommendations/recommendation_service.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../models/music_track.dart';
import '../models/ranked_music_chart.dart';
import 'music_catalog_service.dart';
import 'music_recommendation_playability.dart';
import 'music_recording_matcher.dart';
import 'music_video_match.dart';

(String, String) stockChartRecordingIdentity(MusicChartEntry entry) =>
    musicRecordingIdentity(entry.title, entry.artist);

String musicChartCatalogQuery(MusicChartEntry entry) =>
    '${entry.title} ${entry.artist}'.trim();

typedef _ChartMatch = ({
  MusicRecoveryMatch identity,
  int edition,
  bool album,
  int? distance
});

int _compareFit(_ChartMatch a, _ChartMatch b) {
  if (a.identity != b.identity) {
    return b.identity.index.compareTo(a.identity.index);
  }
  if (a.edition != b.edition) return a.edition.compareTo(b.edition);
  if (a.album != b.album) return a.album ? -1 : 1;
  if (a.distance == b.distance) return 0;
  if (a.distance == null) return 1;
  if (b.distance == null) return -1;
  return a.distance!.compareTo(b.distance!);
}

/// Prefer the chart edition, then a verified version of the same song. An
/// external chart identifies a recording by credits, without a playable id.
Future<Video?> resolveRankedMusicChartEntry(MusicChartEntry entry,
    {required IDbClient database,
    required String profileId,
    required MusicCatalogService catalog,
    required bool Function() isCurrent}) async {
  final playability =
      MusicRecommendationPlayability.forProfile(database, profileId);
  final routeRevision = playability.routeFailureRevision;
  bool current() =>
      isCurrent() &&
      database.profileId == profileId &&
      playability.routeFailureRevision == routeRevision;
  final recording = MusicVideoRecording.fromArtistTitle(
      title: entry.title,
      artist: entry.artist,
      album: entry.album,
      durationSeconds: entry.durationSeconds);
  if (recording == null || !current()) return null;
  final recommendations = RecommendationService.forProfile(database, profileId);
  final query = musicChartCatalogQuery(entry);
  final attempted = <String>{};
  final album = musicRecordingLabel(entry.album ?? '');

  bool exact(MusicTrack track) => matchesMusicRecording(track,
      title: entry.title,
      artist: entry.artist,
      album: entry.album,
      durationSeconds: entry.durationSeconds);

  _ChartMatch fit(MusicTrack track, {required bool fullMetadata}) {
    final distance =
        track.durationSeconds != null && entry.durationSeconds != null
            ? (track.durationSeconds! - entry.durationSeconds!).abs()
            : null;
    return (
      identity: exact(track)
          ? MusicRecoveryMatch.preferred
          : recording.matchRecovery(track.toVideo(),
              fullMetadata: fullMetadata,
              verifiedPublisher: track.verifiedRecordingPublisher),
      edition: recording.recoveryEditionDistance(track.toVideo()),
      album: album.isNotEmpty &&
          album == musicRecordingLabel(track.albumTitle ?? ''),
      distance: distance
    );
  }

  // Keep the normal first lookup tight: a playable chart release needs no
  // detail requests for covers or live recordings. Search those only after
  // exhausting the preferred editions. Each query verifies at most eight rows.
  for (final (search, exactOnly) in [
    (query, true),
    ('$query Topic', true),
    (query, false),
    ('$query cover', false)
  ]) {
    if (!current()) return null;
    final tracks = await catalog.searchRankedChartCandidates(search, current,
        isPlausible: (track) =>
            !attempted.contains(track.videoId) &&
            track.toVideo().canRoutePublicly &&
            (exactOnly
                ? plausibleMusicRecordingTitle(track, entry.title)
                : plausibleMusicRecordingAlternate(track, entry.title) ||
                    fit(track, fullMetadata: false).identity.index >=
                        MusicRecoveryMatch.creditedCover.index),
        compare: (a, b) => _compareFit(
            fit(a, fullMetadata: false), fit(b, fullMetadata: false)));
    if (!current()) return null;
    final tiers = <_ChartMatch, List<MusicTrack>>{};
    for (final track in recommendations.eligibleMusic(tracks)) {
      final video = track.toVideo();
      if (attempted.contains(track.videoId) ||
          !video.canRoutePublicly ||
          !musicVideoAllowed(video) ||
          (exactOnly && !exact(track))) {
        continue;
      }
      final rank = fit(track, fullMetadata: true);
      if (rank.identity.index >= MusicRecoveryMatch.creditedCover.index) {
        (tiers[rank] ??= []).add(track);
      }
    }
    var remaining = 8;
    for (final rank in tiers.keys.toList()..sort(_compareFit)) {
      final copies = tiers[rank]!
          .where((track) => attempted.add(track.videoId))
          .take(remaining)
          .toList();
      if (copies.isEmpty) continue;
      remaining -= copies.length;
      final playable = await playability.pickPreferred(copies,
          toVideo: (track) => track.toVideo(), isCurrent: current);
      if (!current()) return null;
      if (playable != null) return playable.toVideo();
      if (remaining == 0) break;
    }
  }
  return null;
}
