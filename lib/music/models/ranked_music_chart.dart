enum MusicChartProvider { youtubeMusic, spotify, appleMusic, amazonMusic }

const musicChartDefaultLimit = 25;
const musicChartMaximumLimit = 50;

/// Public, display-only artwork. Never pass a publisher URL to playback,
/// downloaded tracks or media notifications.
final class MusicChartArtwork {
  const MusicChartArtwork._(this.url);
  final String url;

  static final _apple = RegExp(
      r'^https://is[1-9]-ssl\.mzstatic\.com/image/thumb/Music[A-Za-z0-9]*/(?:[A-Za-z0-9_-][A-Za-z0-9_.-]*/){1,12}[0-9]{2,3}x[0-9]{2,3}bb\.(?:jpg|png)$');
  static final _amazon = RegExp(
      r'^https://assets\.soundcharts\.com/song/(?:[a-f0-9]/){3}([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\.jpg$');
  static final _spotify = RegExp(
      r'^https://(?:i\.scdn\.co|image-cdn-(?:ak|fa|wg)\.spotifycdn\.com)/image/[a-f0-9]{40}$');

  static MusicChartArtwork? apple(Object? value) {
    if (value is! String || value.length > 512) return null;
    final url = value.replaceFirst('{w}x{h}bb.{f}', '160x160bb.jpg');
    return _apple.hasMatch(url) ? MusicChartArtwork._(url) : null;
  }

  static MusicChartArtwork? soundcharts(String id, String? value) =>
      value != null && _amazon.firstMatch(value)?[1] == id
          ? MusicChartArtwork._(value)
          : null;

  static MusicChartArtwork? spotify(Object? value) =>
      value is String && _spotify.hasMatch(value)
          ? MusicChartArtwork._(value)
          : null;

  static bool isCoverUrl(String url) =>
      url.length <= 512 &&
      (_apple.hasMatch(url) || _spotify.hasMatch(url) || _amazon.hasMatch(url));
}

class MusicChartEntry {
  final String title;
  final String artist;
  final String? primaryArtist;
  final int rank;
  final String? id;
  final Uri? sourceUrl;
  final String? album;
  final MusicChartArtwork? artwork;
  final Future<MusicChartArtwork?> Function(bool Function() isCurrent)?
      lookupArtwork;
  final int? durationSeconds;
  final Set<String> genres;

  const MusicChartEntry({
    required this.title,
    required this.artist,
    this.primaryArtist,
    required this.rank,
    this.id,
    this.sourceUrl,
    this.album,
    this.artwork,
    this.lookupArtwork,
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
  final List<MusicChartEntry> partial;

  const MusicChartUnavailable(this.reason, {this.partial = const []});
}
