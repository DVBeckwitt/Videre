import '../../l10n/generated/app_localizations.dart';
import '../services/apple_music_chart_provider.dart';

const _additionalStyles = [
  'african',
  'afrobeats',
  'amapiano',
  'ambient',
  'arabic',
  'bluegrass',
  'bollywood',
  'bossa nova',
  'c-pop',
  'caribbean',
  'celtic',
  'dancehall',
  'disco',
  'drum and bass',
  'dubstep',
  'edm',
  'flamenco',
  'folk',
  'funk',
  'gospel',
  'grunge',
  'hard rock',
  'house',
  'indian classical',
  'indie',
  'instrumental',
  'latin pop',
  'lo-fi',
  'musical theatre',
  'new age',
  'opera',
  'punk',
  'reggaeton',
  'salsa',
  'samba',
  'ska',
  'soca',
  'techno',
  'trance',
  'trap',
];

/// All chart genres recognized by Videre, across storefronts, plus styles
/// available through ordinary Music catalog search. Keep the first four
/// indices stable for existing collections.
final List<String> musicExploreGenres = List.unmodifiable({
  'pop',
  'jazz',
  'classical',
  'electronic',
  ...([...AppleMusicChartProvider.genreNames.values, ..._additionalStyles]
    ..sort()),
});

String musicExploreGenreLabel(String genre, AppLocalizations locals) =>
    switch (genre) {
      'pop' => locals.musicGenrePop,
      'jazz' => locals.musicGenreJazz,
      'classical' => locals.musicGenreClassical,
      'electronic' => locals.musicGenreElectronic,
      'c-pop' => 'C-Pop',
      'edm' => 'EDM',
      'hip-hop/rap' => 'Hip-Hop/Rap',
      'j-pop' => 'J-Pop',
      'k-pop' => 'K-Pop',
      'lo-fi' => 'Lo-Fi',
      'r&b/soul' => 'R&B/Soul',
      _ => '${genre[0].toUpperCase()}${genre.substring(1)}',
    };

/// The preview and collection start on the same shelf. Preserve the other
/// searches for pagination when the first one does not supply enough songs.
List<String> musicExploreGenreQueries(String genre) {
  final style = switch (genre) {
    'hip-hop/rap' => 'hip hop',
    'r&b/soul' => 'r&b soul',
    'children’s music' => "children's",
    _ => genre,
  };
  // Removing "music" here returns songs with "World" in their title.
  if (style == 'world') {
    return const [
      'world music',
      '"world music" songs',
      '"world music" official audio'
    ];
  }
  final general = '$style music';
  final singles = '$style official music video';
  // General searches for these styles often start with full-length DJ sets.
  if (const {'techno', 'trance', 'dubstep', 'ska', 'drum and bass'}
      .contains(style)) {
    return [singles, '$style songs', general];
  }
  return [general, '$style songs', singles];
}

String musicExploreGenreQuery(String genre) =>
    musicExploreGenreQueries(genre).first;
