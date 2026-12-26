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

Set<String> _styleNames(String genre) => {
      musicRecordingLabel(genre),
      ...?musicGenreEditorialAliases[genre],
    };

// A field that confirms a style must also count as a known style when
// checking another genre, including aliases and labels like "Jazz Music".
final _knownFields = {
  for (final genre in musicExploreGenres)
    for (final style in _styleNames(genre)) ...[style, '$style music'],
};

/// A Music category and verified uploader identify a recording, not its
/// style. Search keywords also often repeat the name of the single.
GenreSearchEvidence genreSearchEvidence(Video video, String genre) {
  final styles = _styleNames(genre);
  final fields = _genreField
      .allMatches(video.description ?? '')
      .expand((match) => match[1]!.split(RegExp(r'[,;|]')))
      .map(musicRecordingLabel)
      .where((field) => field.isNotEmpty)
      .toSet();
  bool musicPhrase(String value) =>
      styles.any((style) => value == '$style music');
  if (fields.any((value) => styles.contains(value) || musicPhrase(value))) {
    return GenreSearchEvidence.match;
  }
  if (fields.isNotEmpty && fields.every(_knownFields.contains)) {
    return GenreSearchEvidence.conflict;
  }

  final (title, artist) =
      musicRecordingIdentity(video.title ?? '', video.author ?? '');
  bool collision(String name) {
    final label = musicRecordingLabel(name);
    return genre == 'world'
        ? _world.hasMatch(label)
        : styles.contains(
            label.split(_qualifier).first.split(_separator).last.trim());
  }

  final metadata = video.musicMetadata;
  final nameOnly = collision(title) ||
      styles.contains(musicRecordingLabel(artist)) ||
      metadata != null &&
          (collision(metadata.title) ||
              styles.contains(musicRecordingLabel(metadata.artist)));
  for (final keyword in video.keywords.map(musicRecordingLabel)) {
    if ((!nameOnly && styles.contains(keyword)) || musicPhrase(keyword)) {
      return GenreSearchEvidence.match;
    }
  }
  return nameOnly ? GenreSearchEvidence.titleOnly : GenreSearchEvidence.unknown;
}
