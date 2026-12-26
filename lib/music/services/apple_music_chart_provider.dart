import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

import '../../network/http_request_cancellation.dart';
import '../models/ranked_music_chart.dart';
import 'music_chart_http.dart';

/// The iTunes Store publishes a separate sales ranking for each genre.
abstract interface class AppleStoreSongChart {
  Uri? storeFeed(String countryCode, String genre);
  Future<List<MusicChartEntry>> fetchStoreSongs(
      String countryCode, String genre,
      {required bool Function() isCurrent});
}

/// Apple's public RSS generator supplies its ordered Top Songs by storefront.
/// https://performance-partners.apple.com/tools
final class AppleMusicChartProvider
    implements RankedMusicChartGenreProvider, AppleStoreSongChart {
  AppleMusicChartProvider({http.Client Function()? createClient})
      : _http = MusicChartHttp(
            allowedOrigins: const {'https://rss.marketingtools.apple.com'},
            createClient: createClient,
            maxBytes: 128 * 1024),
        _storeHttp = MusicChartHttp(
            allowedOrigins: const {'https://itunes.apple.com'},
            createClient: createClient,
            maxBytes: 512 * 1024),
        _genreHttp = MusicChartHttp(
            allowedOrigins: const {'https://music.apple.com'},
            createClient: createClient,
            maxBytes: 512 * 1024);

  final MusicChartHttp _http;
  final MusicChartHttp _genreHttp;
  final MusicChartHttp _storeHttp;

  @override
  Uri? storeFeed(String countryCode, String genre) {
    if (!genresForMarket(countryCode).contains(genre)) return null;
    final country = countryCode.trim().toLowerCase();
    return Uri.https('itunes.apple.com',
        '/$country/rss/topsongs/limit=100/genre=${_genreIdByName[genre]}/json');
  }

  @override
  Future<List<MusicChartEntry>> fetchStoreSongs(
      String countryCode, String genre,
      {required bool Function() isCurrent}) async {
    final source = storeFeed(countryCode, genre);
    if (source == null) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedGenre);
    }
    final body = await _storeHttp.read(source,
        accept: 'application/json',
        contentTypes: const {'application/json', 'text/javascript'},
        isCurrent: isCurrent);
    // This RSS endpoint serves JSON with a JavaScript media type. Decode
    // only strict JSON and never read the preview links or artwork.
    const invalid = MusicChartUnavailable(MusicChartFailure.invalidResponse);
    final Object? data;
    try {
      data = jsonDecode(body);
    } on FormatException {
      throw invalid;
    }
    if (data case {'feed': {'id': {'label': String uri}, 'entry': List rows}}
        when uri == source.toString() && rows.length <= 100) {
      final entries = <MusicChartEntry>[];
      for (final (index, row) in rows.indexed) {
        if (row
            case {
              'im:contentType': {
                'attributes': {'term': 'Music'},
                'im:contentType': {'attributes': {'term': 'Track'}},
              },
              'id': {'attributes': {'im:id': String id}},
              'category': {'attributes': {'im:id': String tag}},
              'im:name': {'label': String name},
              'im:artist': {'label': String credit},
            } when genreNames[tag] == genre && _catalogId.hasMatch(id)) {
          final title = _label(name);
          final artist = _label(credit);
          if (title == null || artist == null) continue;
          entries.add(MusicChartEntry(
              title: title,
              artist: artist,
              rank: index + 1,
              id: id,
              genres: {genre}));
        }
      }
      return List.unmodifiable(entries);
    }
    throw invalid;
  }

  // Names are localized in the feed. Apple supplies stable catalog genre IDs.
  // The generic Music ID (34) carries no track-category information.
  static const genreNames = {
    '2': 'blues',
    '4': 'children’s music',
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
    '22': 'christian',
    '24': 'reggae',
    '27': 'j-pop',
    '51': 'k-pop',
    '1153': 'metal',
    '1223': 'forró',
    '1228': 'sertanejo',
    '1229': 'baile funk',
  };

  // Apple publishes different genre menus by storefront. These IDs come from
  // the public Top Songs category pickers, intersected with the names above.
  static const _commonGenreIds = {'7', '14', '17', '18', '20', '21', '51'};
  static const _fullGenreMenu = {
    '2',
    '4',
    '5',
    '6',
    '8',
    '10',
    '11',
    '12',
    '15',
    '16',
    '19',
    '22',
    '24',
    '1153'
  };
  static const _australiaAndNewZealand = {
    '2',
    '4',
    '5',
    '6',
    '10',
    '15',
    '19',
    '24',
    '1153'
  };
  static const _britainAndIreland = {
    '2',
    '4',
    '5',
    '6',
    '10',
    '11',
    '15',
    '16',
    '19',
    '24',
    '1153'
  };
  static const _hongKongAndTaiwan = {'2', '5', '8', '10', '11', '15', '27'};
  static const _storefrontGenreIds = <String, Set<String>>{
    'AU': _australiaAndNewZealand,
    'BR': {
      '4',
      '8',
      '10',
      '11',
      '12',
      '15',
      '16',
      '19',
      '22',
      '24',
      '1153',
      '1223',
      '1228',
      '1229'
    },
    'CA': {
      '4',
      '5',
      '6',
      '8',
      '10',
      '12',
      '15',
      '16',
      '19',
      '22',
      '24',
      '1153'
    },
    'CN': {
      '2',
      '4',
      '5',
      '6',
      '8',
      '10',
      '11',
      '12',
      '15',
      '16',
      '22',
      '24',
      '1153'
    },
    'DE': {'2', '4', '5', '10', '11', '12', '15', '16', '19', '24', '1153'},
    'ES': _fullGenreMenu,
    'FR': {
      '2',
      '4',
      '5',
      '8',
      '10',
      '11',
      '12',
      '15',
      '16',
      '19',
      '24',
      '1153'
    },
    'GB': _britainAndIreland,
    'HK': _hongKongAndTaiwan,
    'IE': _britainAndIreland,
    'IN': {'5', '8', '11'},
    'IT': _fullGenreMenu,
    'JP': {'4', '5', '8', '11', '15', '16', '24', '27', '1153'},
    'KR': _fullGenreMenu,
    'MX': _fullGenreMenu,
    'NL': _fullGenreMenu,
    'NZ': _australiaAndNewZealand,
    'SE': _fullGenreMenu,
    'TR': {
      '2',
      '4',
      '5',
      '6',
      '10',
      '11',
      '12',
      '15',
      '16',
      '19',
      '24',
      '1153',
      '1223',
      '1228',
      '1229'
    },
    'TW': _hongKongAndTaiwan,
    'US': _fullGenreMenu,
    'ZA': {
      '2',
      '4',
      '5',
      '6',
      '10',
      '11',
      '12',
      '15',
      '16',
      '19',
      '22',
      '24',
      '1153'
    },
  };
  static final _genreIdByName = {
    for (final entry in genreNames.entries) entry.value: entry.key,
  };
  static final _genresByMarket = {
    for (final entry in _storefrontGenreIds.entries)
      entry.key: Set<String>.unmodifiable({
        for (final id in {..._commonGenreIds, ...entry.value}) genreNames[id]!,
      }),
  };

  static final _catalogId = RegExp(r'^[0-9]{1,24}$');
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f]');

  @override
  MusicChartProvider get provider => MusicChartProvider.appleMusic;

  @override
  bool supportsMarket(String countryCode) =>
      _genresByMarket.containsKey(countryCode.trim().toUpperCase());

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
  Set<String> genresForMarket(String countryCode) =>
      _genresByMarket[countryCode.trim().toUpperCase()] ?? const {};

  @override
  Uri? genreSourcePage(String countryCode, String genre) {
    final country = countryCode.trim().toLowerCase();
    final genreId = _genreIdByName[genre];
    if (genreId == null || !genresForMarket(country).contains(genre)) {
      return null;
    }
    return Uri(
        scheme: 'https',
        host: 'music.apple.com',
        pathSegments: [country, 'new', 'top-charts', 'songs', ''],
        queryParameters: {'genreId': genreId});
  }

  @override
  Future<List<MusicChartEntry>> fetchGenre(String countryCode, String genre,
      {int limit = musicChartDefaultLimit,
      required bool Function() isCurrent}) async {
    if (!supportsMarket(countryCode)) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedMarket);
    }
    final uri = genreSourcePage(countryCode, genre);
    if (uri == null) {
      throw const MusicChartUnavailable(MusicChartFailure.unsupportedGenre);
    }
    if (!isCurrent()) throw const HttpRequestCancelled();
    final count = limit.clamp(0, musicChartMaximumLimit);
    if (count == 0) return const [];
    final page = await _genreHttp.read(uri,
        accept: 'text/html',
        contentTypes: const {'text/html'},
        isCurrent: isCurrent);
    final entries = await compute(_parseGenreChart,
        (page: page, source: uri, genre: genre, limit: count));
    if (!isCurrent()) throw const HttpRequestCancelled();
    return List.unmodifiable(entries);
  }

  static List<MusicChartEntry> _parseGenreChart(
      ({String page, Uri source, String genre, int limit}) request) {
    const invalid = MusicChartUnavailable(MusicChartFailure.invalidResponse);
    // The unauthenticated chart renders these entries on the initial page.
    // Leave account, playback, tracking and pagination fields untouched.
    final script =
        html.parse(request.page).querySelector('script#serialized-server-data');
    if (script == null) throw invalid;
    final Object? json;
    try {
      json = jsonDecode(script.text);
    } on FormatException {
      throw invalid;
    }
    if (json
        case {
          'data': [
            {
              'data': {
                'canonicalURL': String canonical,
                'sections': [
                  {'itemKind': 'trackLockup', 'items': List rows},
                  ...
                ],
              }
            },
            ...
          ]
        } when Uri.tryParse(canonical) == request.source) {
      final entries = <MusicChartEntry>[];
      final country = request.source.pathSegments.first;
      var previousRank = 0;
      for (final row in rows.take(request.limit)) {
        final entry = _parseGenreRow(row, country, request.genre);
        if (entry == null) continue;
        if (entry.rank <= previousRank) throw invalid;
        entries.add(entry);
        previousRank = entry.rank;
      }
      if (entries.isNotEmpty) return entries;
    }
    throw invalid;
  }

  static MusicChartEntry? _parseGenreRow(
      Object? value, String country, String genre) {
    if (value
        case {
          'title': String rawTitle,
          'rankingText': String rawRank,
          'subtitleLinks': List credits,
          'contentDescriptor': {
            'kind': 'song',
            'identifiers': {'storeAdamID': String id},
          },
        }) {
      final title = _label(rawTitle);
      final rank = int.tryParse(rawRank);
      if (title == null ||
          rank == null ||
          rank <= 0 ||
          rank > 200 ||
          !_catalogId.hasMatch(id)) {
        return null;
      }
      final artists = [
        for (final credit in credits.take(32))
          if (credit case {'title': String title})
            if (_label(title) case final artist?) artist,
      ];
      if (artists.isEmpty || artists.length != credits.length) return null;
      final duration = (value as Map)['duration'];
      final details = value['contentDescriptor'] as Map;
      return MusicChartEntry(
          title: title,
          artist: artists.join(', '),
          rank: rank,
          id: id,
          durationSeconds:
              duration is int && duration > 0 && duration <= 86400000
                  ? (duration / 1000).round()
                  : null,
          sourceUrl: _trackPage(details['url'], country),
          genres: {genre});
    }
    return null;
  }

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
