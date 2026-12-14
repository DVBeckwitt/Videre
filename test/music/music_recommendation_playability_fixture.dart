import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/video.dart';

/// Provides playable media behind tests whose catalog contains synthetic IDs.
/// Catalog metadata is still routed through production recommendation surfaces.
void usePlayableMusicFixtures(IDbClient database,
    {Future<bool?> Function(Video candidate)? verify,
    DateTime Function()? clock}) {
  MusicRecommendationPlayability.installForTesting(database,
      primary: const Server(url: 'https://music-fixture.example'),
      respectStartupPriority: false,
      clock: clock, preflight: (candidate, _, isCurrent) async {
    if (!isCurrent()) return null;
    return verify == null ? true : await verify(candidate);
  });
}
