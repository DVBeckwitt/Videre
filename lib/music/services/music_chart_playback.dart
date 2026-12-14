import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../../recommendations/recommendation_service.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/models/video.dart';
import '../models/music_catalog_search.dart';
import 'music_catalog_service.dart';
import 'music_chart_providers.dart';
import 'music_recommendation_playability.dart';
import 'music_video_match.dart';

String _label(String text) => unicode.nfc(text
    .trim()
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll('’', "'")
    .toLowerCase());

/// External IDs are display metadata. Resolve only a compatible recording
/// on the selected Music instance after the listener asks to play it.
Future<Video?> resolveRankedMusicChartEntry(MusicChartEntry entry,
    {required IDbClient database,
    required String profileId,
    required MusicCatalogService catalog,
    required bool Function() isCurrent}) async {
  if (!isCurrent() || database.profileId != profileId) return null;
  final page = await catalog.searchVerifiedSongsPage(
      '${entry.title} ${entry.artist}', 1,
      isCurrent: isCurrent);
  if (!isCurrent()) return null;
  final candidates = RecommendationService.forProfile(database, profileId)
      .eligibleMusic(
          page.hits.whereType<MusicCatalogSongHit>().map((hit) => hit.track));
  final matches = [
    for (final track in candidates)
      if (track.isArtTrack &&
          _label(track.title) == _label(entry.title) &&
          _label(track.artists.join(', ')) == _label(entry.artist) &&
          (entry.album == null ||
              track.albumTitle != null &&
                  _label(track.albumTitle!) == _label(entry.album!)) &&
          (entry.durationSeconds == null ||
              track.durationSeconds != null &&
                  (track.durationSeconds! - entry.durationSeconds!).abs() <=
                      2) &&
          musicVideoAllowed(track.toVideo()))
        track.toVideo(),
  ];
  // Multiple distinct catalog recordings with the same surviving metadata
  // are ambiguous. Playback availability alone cannot establish identity.
  if (matches.length != 1) return null;
  final verified =
      await MusicRecommendationPlayability.forProfile(database, profileId)
          .filter(matches, toVideo: (video) => video, isCurrent: isCurrent);
  return isCurrent() ? verified.singleOrNull : null;
}
