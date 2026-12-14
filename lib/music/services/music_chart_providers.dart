import 'package:unorm_dart/unorm_dart.dart' as unicode;

import '../../network/http_request_cancellation.dart';
import '../../network/network_proxy.dart';
import '../models/ranked_music_chart.dart';
import 'amazon_music_chart_provider.dart';
import 'apple_music_chart_provider.dart';
import 'spotify_music_chart_provider.dart';

export '../models/ranked_music_chart.dart';

/// Instantiating the registry performs no requests. The selected screen owns
/// provider/current-market admission and the selected catalog owns playback.
final class MusicChartProviders {
  MusicChartProviders({
    Iterable<RankedMusicChartProvider>? providers,
    DateTime Function()? now,
  })  : _providers = {
          for (final adapter in providers ??
              [
                SpotifyMusicChartProvider(),
                AppleMusicChartProvider(),
                AmazonMusicChartProvider(),
              ])
            adapter.provider: adapter,
        },
        _now = now ?? DateTime.now;

  static final appleGenreCategories =
      Set<String>.unmodifiable(AppleMusicChartProvider.genreNames.values);
  static const _genreLifetime = Duration(minutes: 10);
  static const _genreCacheLimit = 8;
  static const _durationTolerance = 3;
  static final _spaces = RegExp(r'\s+');

  final Map<MusicChartProvider, RankedMusicChartProvider> _providers;
  final DateTime Function() _now;
  final _appleGenres =
      <(String, int), ({DateTime expires, List<MusicChartEntry> entries})>{};

  /// YouTube Music is loaded by the selected Invidious catalog.
  RankedMusicChartProvider? forProvider(MusicChartProvider provider) =>
      _providers[provider];

  bool supportsAppleGenreLookup(String countryCode) =>
      forProvider(MusicChartProvider.appleMusic)?.supportsMarket(countryCode) ??
      false;

  /// Select the storefront that supplies genre metadata. A global ranking
  /// stays global; the accompanying classification reports this storefront.
  String? appleGenreMarket(String chartMarket, {String? preferredMarket}) {
    final market = chartMarket.trim().toUpperCase();
    if (market != 'GLOBAL') {
      return supportsAppleGenreLookup(market) ? market : null;
    }
    final preferred = preferredMarket?.trim().toUpperCase();
    if (preferred != null && supportsAppleGenreLookup(preferred)) {
      return preferred;
    }
    return supportsAppleGenreLookup('US') ? 'US' : null;
  }

  /// Only invoke after a genre filter is requested on a ranked source.
  /// Apple supplies classifications, while every row keeps its own provider's
  /// rank, edition, identity and source URL.
  Future<List<MusicChartEntry>> withAppleGenres(
    String countryCode,
    Iterable<MusicChartEntry> entries, {
    required bool Function() isCurrent,
    (String title, String artist) Function(MusicChartEntry)? matchingIdentity,
  }) async {
    if (!isCurrent()) throw const HttpRequestCancelled();
    final rows = entries.take(musicChartMaximumLimit).toList(growable: false);
    final country = countryCode.trim().toUpperCase();
    final apple = forProvider(MusicChartProvider.appleMusic);
    if (rows.isEmpty ||
        rows.every((row) => row.genres.isNotEmpty) ||
        apple?.supportsMarket(country) != true) {
      return rows;
    }
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final key = (country, revision);
    bool current() =>
        isCurrent() && !proxy.isChanging && proxy.revision == revision;
    if (!current()) throw const HttpRequestCancelled();

    final cached = _appleGenres[key];
    final source = cached != null && _now().isBefore(cached.expires)
        ? cached.entries
        : await apple!
            .fetch(country, limit: musicChartMaximumLimit, isCurrent: current);
    if (!current()) throw const HttpRequestCancelled();
    if (!identical(source, cached?.entries)) {
      final now = _now();
      _appleGenres.removeWhere(
          (key, entry) => key.$2 != revision || !now.isBefore(entry.expires));
      _appleGenres[key] = (entries: source, expires: now.add(_genreLifetime));
      if (_appleGenres.length > _genreCacheLimit) {
        _appleGenres.remove(_appleGenres.keys.first);
      }
    }

    (String, String) identityFor(MusicChartEntry row) =>
        _identity(row, alias: matchingIdentity);
    final classifications = _unique(source, _identity);
    final distinct = _unique(rows, identityFor);
    return List.unmodifiable(rows.map((row) {
      final identity = identityFor(row);
      final match = classifications[identity];
      if (row.genres.isNotEmpty ||
          distinct[identity] == null ||
          match == null ||
          !_compatibleDuration(row, match)) {
        return row;
      }
      return MusicChartEntry(
          title: row.title,
          artist: row.artist,
          rank: row.rank,
          id: row.id,
          sourceUrl: row.sourceUrl,
          album: row.album,
          durationSeconds: row.durationSeconds,
          genres: match.genres);
    }));
  }

  static String _exact(String value) =>
      unicode.nfc(value.trim().toLowerCase().replaceAll(_spaces, ' '));

  static (String, String) _identity(MusicChartEntry row,
      {(String, String) Function(MusicChartEntry)? alias}) {
    final (title, artist) = alias?.call(row) ?? (row.title, row.artist);
    return (_exact(title), _exact(artist));
  }

  static Map<(String, String), MusicChartEntry?> _unique(
      Iterable<MusicChartEntry> rows,
      (String, String) Function(MusicChartEntry) identityFor) {
    final unique = <(String, String), MusicChartEntry?>{};
    for (final row in rows) {
      final key = identityFor(row);
      unique[key] = unique.containsKey(key) ? null : row;
    }
    return unique;
  }

  static bool _compatibleDuration(MusicChartEntry a, MusicChartEntry b) =>
      a.durationSeconds == null ||
      b.durationSeconds == null ||
      (a.durationSeconds! - b.durationSeconds!).abs() <= _durationTolerance;
}
