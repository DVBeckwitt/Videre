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

/// Resolve a compatible and playable recording on the selected Music
/// instance. If distinct copies cannot be tied to one release, leave that
/// choice in the catalog rather than resolving it by reachability alone.
Future<Video?> resolveRankedMusicChartEntry(MusicChartEntry entry,
    {required IDbClient database,
    required String profileId,
    required MusicCatalogService catalog,
    required bool Function() isCurrent}) async {
  bool current() => isCurrent() && database.profileId == profileId;
  if (!current()) return null;
  final recommendations = RecommendationService.forProfile(database, profileId);
  final playability =
      MusicRecommendationPlayability.forProfile(database, profileId);
  final query = musicChartCatalogQuery(entry);
  final attempted = <String>{};
  MusicTrack? release;
  // A failed copy can lead to the same release via a more specific search.
  // Keep the audio work bounded across both existing queries.
  const maximumCopies = 4;
  for (final search in [query, '$query Topic']) {
    if (!current() || attempted.length >= maximumCopies) return null;
    final List<MusicTrack> tracks;
    try {
      tracks = await catalog.searchChartRecordingCandidates(search, current,
          isPlausible: (track) =>
              plausibleMusicRecordingTitle(track, entry.title));
    } on MusicChartRecordingAmbiguous {
      return null;
    }
    if (!current()) return null;
    final matches = [
      for (final track in recommendations.eligibleMusic(tracks))
        if (matchesMusicRecording(track,
                title: entry.title,
                artist: entry.artist,
                album: entry.album,
                durationSeconds: entry.durationSeconds) &&
            musicVideoAllowed(track.toVideo()))
          track,
    ];
    if (matches.isEmpty) continue;

    final expectedAlbum = entry.album;
    final albumMatches = expectedAlbum == null
        ? const <MusicTrack>[]
        : matches
            .where((track) =>
                musicRecordingLabel(track.albumTitle ?? '') ==
                musicRecordingLabel(expectedAlbum))
            .toList();
    final preferred = albumMatches.isEmpty ? matches : albumMatches;
    final prior = release;
    final copies = prior == null
        ? preferred
        : preferred
            .where((track) => sameMusicRecordingRelease(prior, track))
            .toList();
    if (copies.isEmpty) continue;
    final first = copies.firstWhere((track) => track.albumPlaylistId != null,
        orElse: () => copies.first);
    if (copies.any((track) => !sameMusicRecordingRelease(first, track))) {
      return null;
    }
    if (release?.albumPlaylistId == null) release = first;

    final candidates = [
      for (final track in copies)
        if (attempted.length < maximumCopies && attempted.add(track.videoId))
          track,
    ];
    if (candidates.isEmpty) continue;
    final track = await playability.pickPreferred(candidates,
        toVideo: (track) => track.toVideo(), isCurrent: current);
    if (!current()) return null;
    if (track != null) return track.toVideo();
  }
  return null;
}
