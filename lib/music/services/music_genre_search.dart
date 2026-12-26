import '../../videos/models/video.dart';
import '../models/music_charts.dart';
import '../models/music_explore_genres.dart';
import 'music_recording_matcher.dart';

enum GenreSearchEvidence { match, unknown, titleOnly, conflict }

final _genreField = RegExp(r'^[ \t]*genres?:[ \t]*(.+)$',
    caseSensitive: false, multiLine: true);
final _world = RegExp(r'\bworld\b');
final _qualifier = RegExp(r'[\[(|]');
final _separator = RegExp(r'\s+[-–—]\s+');

/// A Music category and verified uploader identify a recording, not its
/// style. Search keywords also often repeat the name of the single.
GenreSearchEvidence genreSearchEvidence(Video video, String genre) {
  final styles = {
    musicRecordingLabel(genre),
    ...?musicGenreEditorialAliases[genre]
  };
  final fields = _genreField
      .allMatches(video.description ?? '')
      .expand((match) => match[1]!.split(RegExp(r'[,;|]')))
      .map(musicRecordingLabel)
      .toSet();
  bool musicPhrase(String value) =>
      styles.any((style) => value == '$style music');
  if (fields.any((value) => styles.contains(value) || musicPhrase(value))) {
    return GenreSearchEvidence.match;
  }
  if (fields.isNotEmpty && fields.every(musicExploreGenres.contains)) {
    return GenreSearchEvidence.conflict;
  }

  final (title, _) =
      musicRecordingIdentity(video.title ?? '', video.author ?? '');
  bool collision(String name) {
    final label = musicRecordingLabel(name);
    return genre == 'world'
        ? _world.hasMatch(label)
        : styles.contains(
            label.split(_qualifier).first.split(_separator).last.trim());
  }

  final titleOnly =
      collision(title) || collision(video.musicMetadata?.title ?? '');
  for (final keyword in video.keywords.map(musicRecordingLabel)) {
    if ((!titleOnly && styles.contains(keyword)) || musicPhrase(keyword)) {
      return GenreSearchEvidence.match;
    }
  }
  return titleOnly
      ? GenreSearchEvidence.titleOnly
      : GenreSearchEvidence.unknown;
}
