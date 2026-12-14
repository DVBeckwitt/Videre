import '../music/models/music_track.dart';
import '../videos/models/video.dart';
import 'recommendation_models.dart';

final _word = RegExp(r'[\p{L}][\p{L}\p{M}\p{N}]*', unicode: true);
final _spaces = RegExp(r'\s+');
const _commonTitleWords = {
  'about',
  'and',
  'are',
  'best',
  'channel',
  'episode',
  'for',
  'from',
  'how',
  'into',
  'live',
  'new',
  'official',
  'part',
  'shorts',
  'that',
  'the',
  'this',
  'video',
  'watch',
  'what',
  'with',
  'you',
  'your',
};

String? _normalizedLabel(String value) {
  final label = value.trim().replaceAll(_spaces, ' ');
  if (label.isEmpty ||
      label.length > maximumRecommendationInterestLength ||
      !_word.hasMatch(label)) {
    return null;
  }
  return label;
}

List<String> musicSubscriptionInterestSuggestions(
    Map<String, String> channels, Iterable<MusicTrack> tracks) {
  final labels = <String, String>{};
  final names = [
    for (final track in tracks)
      if (channels.containsKey(track.uploaderChannelId) &&
          !track.toVideo().hasRestrictedWatchVisibility)
        for (final artist in track.artistCredits) artist.name,
    ...channels.values,
  ];
  for (final name in names.map(_normalizedLabel).nonNulls) {
    labels.putIfAbsent(name.toLowerCase(), () => name);
    if (labels.length == maximumRecommendationInterests) break;
  }
  return labels.values.toList(growable: false);
}

/// Candidate keywords shown for review before any of them are saved.
List<String> videoSubscriptionInterestSuggestions(
    Map<String, String> channels, Iterable<Video> uploads) {
  final labels = <String, String>{};
  final tags = <String, int>{};
  final titleWords = <String, int>{};
  final seenVideos = <String>{};
  String? remember(String value) {
    final label = _normalizedLabel(value);
    if (label == null) return null;
    final key = label.toLowerCase();
    labels.putIfAbsent(key, () => label);
    return key;
  }

  for (final video in uploads) {
    if (!channels.containsKey(video.authorId) ||
        video.hasRestrictedWatchVisibility ||
        !seenVideos.add(video.videoId)) {
      continue;
    }
    final metadata = [
      ...video.keywords.take(8),
      if (video.genre case final genre?) genre,
    ];
    for (final key in metadata.map(remember).nonNulls.toSet()) {
      tags.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
    final words = _word
        .allMatches(video.title ?? '')
        .take(24)
        .map((match) => match.group(0)!)
        .where((word) => word.runes.length >= 3)
        .map(remember)
        .nonNulls
        .where((key) => !_commonTitleWords.contains(key));
    for (final key in words.toSet()) {
      titleWords.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
  }
  // Prefer actual supplied tags and recurring title words. Channel names also
  // give a profile with few or no accessible uploads a useful starting point.
  final scores = <String, int>{...tags};
  for (final entry in titleWords.entries.where((entry) => entry.value >= 2)) {
    scores.update(entry.key, (count) => count + entry.value,
        ifAbsent: () => entry.value);
  }
  final ranked = scores.keys.toList()
    ..sort((a, b) {
      final byCount = scores[b]!.compareTo(scores[a]!);
      return byCount == 0 ? a.compareTo(b) : byCount;
    });
  final keys = {...ranked, ...channels.values.map(remember).nonNulls};
  return keys
      .take(maximumRecommendationInterests)
      .map((key) => labels[key]!)
      .toList(growable: false);
}
