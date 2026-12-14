enum MusicChartProvider { youtubeMusic, spotify, appleMusic, amazonMusic }

const musicChartDefaultLimit = 25;
const musicChartMaximumLimit = 50;

class MusicChartEntry {
  final String title;
  final String artist;
  final int rank;
  final String? id;
  final Uri? sourceUrl;
  final String? album;
  final int? durationSeconds;
  final Set<String> genres;

  const MusicChartEntry({
    required this.title,
    required this.artist,
    required this.rank,
    this.id,
    this.sourceUrl,
    this.album,
    this.durationSeconds,
    this.genres = const {},
  });
}

/// Reads ranks from a single publisher. The UI resolves playback separately.
abstract interface class RankedMusicChartProvider {
  MusicChartProvider get provider;
  bool supportsMarket(String countryCode);
  Uri? sourcePage(String countryCode);
  String? editionLabel(String countryCode);
  Future<List<MusicChartEntry>> fetch(String countryCode,
      {int limit = musicChartDefaultLimit, required bool Function() isCurrent});
}

/// A publisher with separate, explicitly ranked genre charts.
abstract interface class RankedMusicChartGenreProvider
    implements RankedMusicChartProvider {
  Set<String> genresForMarket(String countryCode);
  Uri? genreSourcePage(String countryCode, String genre);
  Future<List<MusicChartEntry>> fetchGenre(String countryCode, String genre,
      {int limit = musicChartDefaultLimit, required bool Function() isCurrent});
}

enum MusicChartFailure {
  unsupportedMarket,
  unsupportedGenre,
  invalidResponse,
  unavailable,
}

class MusicChartUnavailable implements Exception {
  final MusicChartFailure reason;

  const MusicChartUnavailable(this.reason);
}
