import 'dart:async';
import 'dart:convert';

import 'package:clipious/music/services/apple_music_chart_provider.dart';
import 'package:clipious/music/services/music_chart_http.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object value, {int status = 200}) =>
    http.Response(jsonEncode(value), status,
        headers: {'content-type': 'application/json; charset=utf-8'});

Map<String, Object> _feed(String country, List<Object> results) => {
      'feed': {'country': country, 'results': results},
    };

Map<String, Object> _track(String title, String artist,
        {String id = '585972803',
        String? url,
        List<Object> genres = const []}) =>
    {
      'name': title,
      'artistName': artist,
      'id': id,
      if (url != null) 'url': url,
      'genres': genres,
    };

Matcher _failure(MusicChartFailure reason) =>
    throwsA(isA<MusicChartUnavailable>()
        .having((error) => error.reason, 'reason', reason));

Future<String> _read(MusicChartHttp transport, {bool Function()? isCurrent}) =>
    transport.read(Uri.https('charts.example', '/top'),
        accept: 'application/json',
        contentTypes: const {'application/json'},
        isCurrent: isCurrent ?? () => true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('external registry leaves YouTube Music with the existing catalog', () {
    final providers = MusicChartProviders();
    expect(providers.forProvider(MusicChartProvider.youtubeMusic), isNull);
    for (final provider in [
      MusicChartProvider.spotify,
      MusicChartProvider.appleMusic,
      MusicChartProvider.amazonMusic,
    ]) {
      expect(providers.forProvider(provider)?.provider, provider);
    }
  });

  test('Apple admits an explicit storefront and preserves provider ranks',
      () async {
    final requests = <http.Request>[];
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              requests.add(request);
              return _json(_feed('us', [
                _track('All I Want for Christmas Is You', 'Mariah Carey',
                    url:
                        'https://music.apple.com/us/album/all-i-want-for-christmas-is-you/585972750?i=585972803',
                    genres: [
                      {'genreId': '14', 'name': 'Pop'},
                      {'genreId': '34', 'name': 'Music'},
                    ]),
                {'id': '2'},
                {
                  'name': 'Subject to missing metadata',
                  'artistName': 'Example Artist',
                  'url': 'https://not-apple.example/us/album/track',
                  'genres': [
                    {'genreId': '21', 'name': 'Rock'},
                  ],
                },
                _track('Outside the requested window', 'Example Artist'),
              ]));
            }));
    expect(apple.supportsMarket('US'), isTrue);
    expect(apple.supportsMarket('GLOBAL'), isFalse);
    expect(apple.supportsMarket('ZZ'), isFalse);
    expect(apple.sourcePage('US'),
        Uri.parse('https://music.apple.com/us/new/top-charts'));
    expect(apple.sourcePage('GLOBAL'), isNull);

    final rows = await apple.fetch(' Us ', limit: 3, isCurrent: () => true);
    expect(
        requests.single.url,
        Uri.parse(
            'https://rss.marketingtools.apple.com/api/v2/us/music/most-played/25/songs.json'));
    expect(requests.single.headers.keys, ['accept']);
    expect(requests.single.followRedirects, isFalse);
    expect(rows.map((row) => row.rank), [1, 3]);
    expect(rows.first.id, '585972803');
    expect(rows.first.sourceUrl?.host, 'music.apple.com');
    expect(rows.first.genres, {'pop'});
    expect(rows.first.album, isNull);
    expect(rows.first.durationSeconds, isNull);
    expect(rows.last.id, isNull);
    expect(rows.last.sourceUrl, isNull);
    expect(rows.last.genres, {'rock'});
  });

  test('Apple uses stable genre IDs on localized 50-track feeds', () async {
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              expect(request.url.path,
                  '/api/v2/jp/music/most-played/50/songs.json');
              return _json(_feed('jp', [
                _track('東京', '試験音楽', genres: [
                  {'genreId': '27', 'name': 'J-Pop'},
                  {'genreId': '14', 'name': 'ポップ'},
                  {'genreId': '34', 'name': 'ミュージック'},
                ]),
              ]));
            }));
    final rows = await apple.fetch('JP', limit: 999, isCurrent: () => true);
    expect(rows.single.title, '東京');
    expect(rows.single.genres, {'j-pop', 'pop'});
  });

  test('unsupported storefronts and retired selections dispatch no request',
      () async {
    final apple = AppleMusicChartProvider(createClient: () {
      fail('Should not create an HTTP client');
    });
    await expectLater(apple.fetch('GLOBAL', isCurrent: () => true),
        _failure(MusicChartFailure.unsupportedMarket));
    await expectLater(apple.fetch('US', isCurrent: () => false),
        throwsA(isA<HttpRequestCancelled>()));
  });

  test('Apple rejects different markets, bad payloads and unavailable charts',
      () async {
    for (final (response, reason) in [
      (
        _json(_feed('jp', [_track('Title', 'Artist')])),
        MusicChartFailure.invalidResponse
      ),
      (
        _json(_feed('us', [
          {'id': 'broken'}
        ])),
        MusicChartFailure.invalidResponse
      ),
      (_json({'feed': {}}), MusicChartFailure.invalidResponse),
      (
        http.Response('broken JSON', 200,
            headers: {'content-type': 'application/json'}),
        MusicChartFailure.invalidResponse
      ),
      (
        _json({'error': 'temporary'}, status: 503),
        MusicChartFailure.unavailable
      ),
    ]) {
      final apple = AppleMusicChartProvider(
          createClient: () => MockClient((_) async => response));
      await expectLater(
          apple.fetch('US', isCurrent: () => true), _failure(reason));
    }
  });

  test('chart HTTP refuses an unapproved redirect and caps body size',
      () async {
    final requested = <Uri>[];
    final redirect = MusicChartHttp(
        allowedOrigins: {'https://charts.example'},
        createClient: () => MockClient((request) async {
              requested.add(request.url);
              return http.Response('', 307,
                  headers: {'location': 'https://elsewhere.example/top'});
            }));
    await expectLater(
        _read(redirect), _failure(MusicChartFailure.invalidResponse));
    expect(requested, [Uri.parse('https://charts.example/top')]);

    final oversized = MusicChartHttp(
        allowedOrigins: {'https://charts.example'},
        maxBytes: 6,
        createClient: () => MockClient((_) async => _json({'large': true})));
    await expectLater(
        _read(oversized), _failure(MusicChartFailure.invalidResponse));
  });

  test('chart HTTP retires a slow request after switching providers', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    var current = true;
    final transport = MusicChartHttp(
        allowedOrigins: {'https://charts.example'},
        createClient: () => MockClient((_) {
              started.complete();
              return response.future;
            }));
    final pending = _read(transport, isCurrent: () => current);
    final checked = expectLater(pending, throwsA(isA<HttpRequestCancelled>()));
    await started.future;
    current = false;
    await checked;
    response.complete(_json({'late': true}));
  });

  test(
      'Apple genre evidence preserves another chart and needs unique exact matches',
      () async {
    var requests = 0;
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              requests++;
              expect(request.url.path,
                  '/api/v2/us/music/most-played/50/songs.json');
              return _json(_feed('us', [
                _track('Match (Live)', 'Example Artist', genres: [
                  {'genreId': '14'}
                ]),
                _track('Ambiguous', 'Example Artist', genres: [
                  {'genreId': '14'}
                ]),
                _track('Ambiguous', 'Example Artist', id: '123', genres: [
                  {'genreId': '21'}
                ]),
                _track('Separate', 'Other Artist', genres: [
                  {'genreId': '14'}
                ]),
              ]));
            }));
    final providers = MusicChartProviders(providers: [apple]);
    final href = Uri.https('open.spotify.com', '/track/example');
    final rows = [
      MusicChartEntry(
          title: 'Match (Live)',
          artist: 'example artist',
          rank: 11,
          id: 'spotify-11',
          sourceUrl: href),
      const MusicChartEntry(title: 'Match', artist: 'Example Artist', rank: 14),
      const MusicChartEntry(
          title: 'Ambiguous', artist: 'Example Artist', rank: 16),
      const MusicChartEntry(
          title: 'Separate', artist: 'Example Artist', rank: 22),
    ];
    expect(requests, 0);
    expect(providers.supportsAppleGenreLookup('GLOBAL'), isFalse);
    expect(providers.appleGenreMarket('GLOBAL', preferredMarket: ' jp '), 'JP');
    expect(providers.appleGenreMarket('GLOBAL', preferredMarket: 'ZZ'), 'US');
    expect(providers.appleGenreMarket('CA', preferredMarket: 'JP'), 'CA');
    expect(providers.appleGenreMarket('ZZ', preferredMarket: 'US'), isNull);
    expect(
        await providers.withAppleGenres('GLOBAL', rows, isCurrent: () => true),
        rows);
    expect(requests, 0);
    final classified =
        await providers.withAppleGenres('US', rows, isCurrent: () => true);
    expect(classified.map((row) => row.rank), [11, 14, 16, 22]);
    expect(classified.first.id, 'spotify-11');
    expect(classified.first.sourceUrl, href);
    expect(classified.first.genres, {'pop'});
    expect(classified.skip(1).every((row) => row.genres.isEmpty), isTrue);
    await providers.withAppleGenres('US', rows, isCurrent: () => true);
    expect(requests, 1);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await providers.withAppleGenres('US', rows, isCurrent: () => true);
    expect(requests, 2);
  });
}
