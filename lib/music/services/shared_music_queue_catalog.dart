import '../../videos/models/video.dart';
import 'music_recommendation_playability.dart';
import 'music_video_match.dart';

Future<Video?> resolveSharedMusicQueueCandidate(
  Video candidate, {
  required MusicRecommendationPlayability playability,
  required bool Function() isCurrent,
}) async {
  bool admitted() =>
      isCurrent() &&
      candidate.canRoutePublicly &&
      automaticMusicCandidate(candidate) &&
      musicVideoAllowed(candidate);
  if (!admitted()) return null;
  // A guest selected this exact upload. The opening probe (or recent evidence
  // on this route) verifies it without substituting a similarly named upload.
  final verified = await playability.pickPreferred(
    [candidate],
    toVideo: (song) => song,
    isCurrent: admitted,
  );
  return admitted() ? verified : null;
}
