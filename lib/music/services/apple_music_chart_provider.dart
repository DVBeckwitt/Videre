import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../network/http_request_cancellation.dart';
import '../models/ranked_music_chart.dart';
import 'music_chart_http.dart';

/// Apple's public RSS generator supplies its ordered Top Songs by storefront.
/// https://performance-partners.apple.com/tools
final class AppleMusicChartProvider implements RankedMusicChartProvider {
  AppleMusicChartProvider({http.Client Function()? createClient})
      : _http = MusicChartHttp(
            allowedOrigins: const {'https://rss.marketingtools.apple.com'},
            createClient: createClient,
            maxBytes: 128 * 1024);

  final MusicChartHttp _http;

  // Storefronts confirmed by their distinct, country-tagged public RSS feeds.
  static const _storefronts = {
    'AU',
    'BR',
    'CA',
    'CN',
    'DE',
    'ES',
    'FR',
    'GB',
    'HK',
    'IE',
    'IN',
    'IT',
    'JP',
    'KR',
    'MX',
    'NL',
    'NZ',
    'SE',
    'TR',
    'TW',
    'US',
    'ZA',
  };

  // Names are localized in the feed. Apple supplies stable catalog genre IDs.
  // The generic Music ID (34) carries no track-category information.
  static const genreNames = {
    '2': 'blues',
    '5': 'classical',
    '6': 'country',
    '7': 'electronic',
    '8': 'holiday',
    '10': 'singer-songwriter',
    '11': 'jazz',
    '12': 'latin',
    '14': 'pop',
    '15': 'r&b/soul',
    '16': 'soundtrack',
    '17': 'dance',
    '18': 'hip-hop/rap',
    '19': 'world',
    '20': 'alternative',
    '21': 'rock',
    '24': 'reggae',
    '27': 'j-pop',
    '51': 'k-pop',
    '1223': 'forró',
    '1228': 'sertanejo',
    '1229': 'baile funk',
  };

  static final _catalogId = RegExp(r'^[0-9]{1,24}$');
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f]');

  @override
  MusicChartProvider get provider => MusicChartProvider.appleMusic;

  @override
  bool supportsMarket(String countryCode) =>
      _storefronts.contains(countryCode.trim().toUpperCase());

  @override
  Uri? sourcePage(String countryCode) => supportsMarket(countryCode)
      ? Uri(
          scheme: 'https',
          host: 'music.apple.com',
          pathSegments: [countryCode.trim().toLowerCase(), 'new', 'top-charts'])
      : null;

  @override
  String? editionLabel(String countryCode) => null;

  @override
  Future<List<MusicChartEntry>> fetch(String countryCode,
      {int limit = musicChartDefaultLimit,
      required bool Function() isCurrent}) async {
    final country = countryCode.trim().toLowerCase();
    if (!supportsMarket(country)) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedMarket);
    }
    if (!isCurrent()) throw const HttpRequestCancelled();
    final count = limit.clamp(0, musicChartMaximumLimit);
    if (count == 0) return const [];
    final feedSize = count <= 25 ? 25 : 50;
    final uri = Uri(
        scheme: 'https',
        host: 'rss.marketingtools.apple.com',
        pathSegments: [
          'api',
          'v2',
          country,
          'music',
          'most-played',
          '$feedSize',
          'songs.json'
        ]);
    final body = await _http.read(uri,
        accept: 'application/json',
        contentTypes: const {'application/json'},
        isCurrent: isCurrent);
    Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
    }
    final feed = json is Map ? json['feed'] : null;
    if (feed case {'country': String countryField, 'results': List rows}
        when countryField.toLowerCase() == country) {
      final entries = [
        for (final (index, raw) in rows.take(count).indexed)
          if (_parse(raw, country, index + 1) case final row?) row,
      ];
      if (entries.isNotEmpty) return List.unmodifiable(entries);
    }
    throw const MusicChartUnavailable(MusicChartFailure.invalidResponse);
  }

  static MusicChartEntry? _parse(Object? value, String country, int rank) {
    if (value is! Map) return null;
    final title = _label(value['name']);
    final artist = _label(value['artistName']);
    if (title == null || artist == null) return null;
    final rawId = value['id'];
    final id = rawId is String && _catalogId.hasMatch(rawId) ? rawId : null;
    final tags = value['genres'];
    return MusicChartEntry(
        title: title,
        artist: artist,
        rank: rank,
        id: id,
        sourceUrl: _trackPage(value['url'], country),
        genres: Set.unmodifiable({
          if (tags is List)
            for (final tag in tags.take(32))
              if (tag is Map && genreNames[tag['genreId']] != null)
                genreNames[tag['genreId']]!,
        }));
  }

  static String? _label(Object? value) {
    if (value is! String || value.length > 1024 || _controls.hasMatch(value)) {
      return null;
    }
    final clean = value.trim();
    return clean.isEmpty ? null : clean;
  }

  static Uri? _trackPage(Object? value, String country) {
    if (value is! String || value.length > 2048) return null;
    final page = Uri.tryParse(value);
    if (page == null ||
        page.scheme != 'https' ||
        page.host != 'music.apple.com' ||
        page.port != 443 ||
        page.userInfo.isNotEmpty ||
        page.hasFragment ||
        page.pathSegments.firstOrNull != country ||
        !const {'album', 'song'}
            .contains(page.pathSegments.elementAtOrNull(1))) {
      return null;
    }
    return page;
  }
}
