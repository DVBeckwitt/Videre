import '../../network/http_request_cancellation.dart';
import '../../network/network_proxy.dart';
import '../models/ranked_music_chart.dart';
import 'amazon_music_chart_provider.dart';
import 'apple_music_chart_provider.dart';
import 'music_genre_recording.dart';
import 'music_recording_matcher.dart';
import 'spotify_music_chart_provider.dart';

export '../models/ranked_music_chart.dart';
export 'apple_music_chart_provider.dart' show AppleStoreSongChart;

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
  static const _lifetime = Duration(minutes: 10);
  static const _cacheLimit = 8;

  final Map<MusicChartProvider, RankedMusicChartProvider> _providers;
  final DateTime Function() _now;
  final _charts = <(MusicChartProvider, String, String?, int, bool),
      ({DateTime expires, List<MusicChartEntry> entries})>{};

  void clearCache() => _charts.clear();

  /// YouTube Music is loaded by the selected Invidious catalog.
  RankedMusicChartProvider? forProvider(MusicChartProvider provider) =>
      _providers[provider];

  bool supportsAppleGenreLookup(String countryCode) =>
      forProvider(MusicChartProvider.appleMusic)?.supportsMarket(countryCode) ??
      false;

  AppleStoreSongChart? get appleStore {
    final apple = forProvider(MusicChartProvider.appleMusic);
    return apple is AppleStoreSongChart ? apple as AppleStoreSongChart : null;
  }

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

  /// Browsing a chart and using it for classification share the same bounded
  /// snapshot. Never share a pending request tied to another view's lifetime.
  Future<List<MusicChartEntry>> fetchChart(
    MusicChartProvider provider,
    String countryCode, {
    String? genre,
    bool storeSongs = false,
    bool refresh = false,
    required bool Function() isCurrent,
  }) async {
    final country = countryCode.trim().toUpperCase();
    final source = forProvider(provider);
    if (source == null || !source.supportsMarket(country)) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedMarket);
    }
    final proxy = NetworkProxy.instance;
    final revision = proxy.revision;
    final key = (provider, country, genre, revision, storeSongs);
    bool current() =>
        isCurrent() && !proxy.isChanging && proxy.revision == revision;
    if (!current()) throw const HttpRequestCancelled();
    // iTunes sales and Apple Music rankings have the same market and genre.
    final store = storeSongs && provider == MusicChartProvider.appleMusic
        ? appleStore
        : null;
    if (storeSongs &&
        (genre == null || store?.storeFeed(country, genre) == null)) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedGenre);
    }
    final cached = _charts[key];
    if (!refresh && cached != null && _now().isBefore(cached.expires)) {
      return cached.entries;
    }
    final List<MusicChartEntry> entries;
    if (store != null && genre != null) {
      entries = await store.fetchStoreSongs(country, genre, isCurrent: current);
    } else if (genre == null) {
      entries = await source.fetch(country,
          limit: musicChartMaximumLimit, isCurrent: current);
    } else if (source is RankedMusicChartGenreProvider &&
        source.genresForMarket(country).contains(genre)) {
      entries = await source.fetchGenre(country, genre,
          limit: musicChartMaximumLimit, isCurrent: current);
    } else {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedGenre);
    }
    if (!current()) throw const HttpRequestCancelled();
    final now = _now();
    _charts.removeWhere(
        (key, entry) => key.$4 != revision || !now.isBefore(entry.expires));
    _charts.remove(key);
    // Preserve linked Spotify tracks even if a title resembles a set.
    // Genre views and unlinked listings still need the collection check.
    final snapshot = List<MusicChartEntry>.unmodifiable(genre != null
        ? entries
        : entries.where((entry) =>
            isGenreChartRecording(entry) ||
            provider == MusicChartProvider.spotify &&
                SpotifyMusicChartProvider.isPublishedTrack(entry)));
    if (snapshot.isEmpty) return const [];
    _charts[key] = (entries: snapshot, expires: now.add(_lifetime));
    if (_charts.length > _cacheLimit) _charts.remove(_charts.keys.first);
    return snapshot;
  }

  /// Only start after the user selects a genre. Deliver the first usable
  /// evidence while the other feed loads, including when one feed fails.
  Future<void> loadAppleGenres(
    String market, {
    String? genre,
    bool includeOverall = true,
    required bool Function() isCurrent,
    required void Function(MusicChartGenreIndex) onResults,
    bool refresh = false,
  }) async {
    final apple = forProvider(MusicChartProvider.appleMusic);
    if (!supportsAppleGenreLookup(market)) return;
    final hasGenreFeed = genre != null &&
        apple is RankedMusicChartGenreProvider &&
        apple.genresForMarket(market).contains(genre);
    List<MusicChartEntry> overall = const [], published = const [];
    Future<void> load(String? category) async {
      final entries = await fetchChart(MusicChartProvider.appleMusic, market,
          genre: category, refresh: refresh, isCurrent: isCurrent);
      if (!isCurrent()) throw const HttpRequestCancelled();
      if (entries.isEmpty) {
        if (category == null && hasGenreFeed) return;
        throw const MusicChartUnavailable(MusicChartFailure.unavailable);
      }
      if (category == null) {
        overall = entries;
      } else {
        published = entries;
      }
      onResults(MusicChartGenreIndex(overall, published));
    }

    final requests = [
      if (includeOverall) load(null),
      if (hasGenreFeed) load(genre),
    ];
    // Mark an unsupported supplement as settled even without a feed.
    if (requests.isEmpty && isCurrent()) {
      onResults(MusicChartGenreIndex(overall, published));
    }
    await Future.wait(requests);
  }
}

/// Preserve the publisher's original rank when skipping sets.
bool isGenreChartRecording(MusicChartEntry row) =>
    !hasGenreCollectionLabel(row.title, row.artist, row.durationSeconds);

/// Keep the evidence separate from the ranked rows. A later YouTube page
/// can add both new matches and new ambiguities without another Apple request.
final class MusicChartGenreIndex {
  MusicChartGenreIndex(
      List<MusicChartEntry> overall, List<MusicChartEntry> published)
      : _overall = _unique(overall, _identity),
        _genreRows = List.unmodifiable(published),
        _published = _unique(published, _identity);

  final Map<(String, String), MusicChartEntry?> _overall;
  final List<MusicChartEntry> _genreRows;
  final Map<(String, String), MusicChartEntry?> _published;

  bool get hasPublishedGenre => _genreRows.isNotEmpty;
  Iterable<String> get publishedIds => _genreRows.map((row) => row.id).nonNulls;

  /// Apple Music and iTunes can credit the same artists in different orders.
  /// Conservatively skip repeated titles as well as catalog IDs in the
  /// optional sales section. Other publishers have independent ID spaces.
  List<MusicChartEntry> storeAdditions(List<MusicChartEntry> matches,
      List<MusicChartEntry> appleRows, String genre,
      {Iterable<String> publishedIds = const [],
      Iterable<MusicChartEntry> hidden = const [],
      (String, String) Function(MusicChartEntry)? matchingIdentity}) {
    final remaining =
        musicChartMaximumLimit - matches.length - appleRows.length;
    if (remaining <= 0) return const [];
    final titles = {
      for (final row in matches.followedBy(hidden))
        musicRecordingLabel(matchingIdentity?.call(row).$1 ?? row.title),
      for (final row in appleRows) musicRecordingLabel(row.title),
    };
    final ids = {...publishedIds, ...appleRows.map((row) => row.id).nonNulls};
    return List.unmodifiable(_genreRows
        .where((row) =>
            row.genres.contains(genre) &&
            isGenreChartRecording(row) &&
            row.id != null &&
            ids.add(row.id!) &&
            titles.add(musicRecordingLabel(row.title)))
        .take(remaining));
  }

  /// The published genre feed is already available for classification. Keep
  /// extra songs in their own Apple section, with the original Apple ranks.
  List<MusicChartEntry> additionalGenreRows(
    List<MusicChartEntry> matches,
    String genre, {
    Iterable<MusicChartEntry> hidden = const [],
    (String, String) Function(MusicChartEntry)? matchingIdentity,
  }) {
    final remaining = musicChartMaximumLimit - matches.length;
    if (remaining <= 0 || _genreRows.isEmpty) return const [];
    final seen = {
      for (final row in matches.followedBy(hidden))
        _identity(row, alias: matchingIdentity),
    };
    final appleIds = <String>{};
    return List.unmodifiable(_genreRows.where((row) {
      if (!row.genres.contains(genre) || !isGenreChartRecording(row)) {
        return false;
      }
      if (row.id case final id? when !appleIds.add(id)) return false;
      return seen.add(_identity(row));
    }).take(remaining));
  }

  /// Keep each source entry intact. In-progress taps still refer to the same
  /// object when a second response adds other songs to this list.
  List<MusicChartEntry> matchingRows(
    List<MusicChartEntry> rows,
    String genre, {
    (String title, String artist) Function(MusicChartEntry)? matchingIdentity,
  }) {
    (String, String) identityFor(MusicChartEntry row) =>
        _identity(row, alias: matchingIdentity);
    final distinct = _unique(rows, identityFor);
    return List.unmodifiable(rows.where((row) {
      if (row.genres.isNotEmpty) return row.genres.contains(genre);
      final identity = identityFor(row);
      if (distinct[identity] == null) return false;
      final overall = _overall[identity];
      final published = _published[identity];
      if (overall == null && _overall.containsKey(identity)) return false;
      final sameRecording = published != null &&
          published.id != null &&
          published.id == overall?.id;
      if (overall != null && overall.genres.contains(genre)) {
        return _compatibleDuration(row, overall) &&
            (!sameRecording || _compatibleDuration(row, published));
      }
      return published != null &&
          published.genres.contains(genre) &&
          (overall == null || sameRecording) &&
          _compatibleDuration(row, published);
    }));
  }

  static (String, String) _identity(MusicChartEntry row,
      {(String, String) Function(MusicChartEntry)? alias}) {
    final (title, artist) = alias?.call(row) ?? (row.title, row.artist);
    return (musicRecordingLabel(title), musicRecordingLabel(artist));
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
      (a.durationSeconds! - b.durationSeconds!).abs() <= 3;
}
