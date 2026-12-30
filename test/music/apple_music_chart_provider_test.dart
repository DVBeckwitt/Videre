import 'dart:async';
import 'dart:convert';

import 'package:clipious/music/services/apple_music_chart_provider.dart';
import 'package:clipious/music/services/music_chart_http.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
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

http.Response _genrePage(Uri canonical, List<Object> rows,
    {String itemKind = 'trackLockup'}) {
  final data = jsonEncode({
    'data': [
      {
        'data': {
          'canonicalURL': canonical.toString(),
          'sections': [
            {'itemKind': itemKind, 'items': rows},
          ],
        },
      },
    ],
  });
  return http.Response(
      '<script id="serialized-server-data" type="application/json">$data</script>',
      200,
      headers: {'content-type': 'text/html; charset=utf-8'});
}

Map<String, Object> _rankedSong(String rank, String song, List<String> artists,
        {String country = 'us', String kind = 'song'}) =>
    {
      'rankingText': rank,
      'title': song,
      'subtitleLinks': [
        for (final artist in artists) {'title': artist},
      ],
      'contentDescriptor': {
        'kind': kind,
        'identifiers': {'storeAdamID': '1484999360'},
        'url':
            'https://music.apple.com/$country/album/song/1484997755?i=1484999360',
      },
      'duration': 272396,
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

  test('uses only publisher covers on Apple charts and genre pages', () async {
    const path =
        'https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/da/82/42/release/file.jpg';
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              if (request.url.host == 'music.apple.com') {
                return _genrePage(request.url, [
                  _rankedSong('1', 'Song', ['Artist'])
                    ..['artwork'] = {
                      'dictionary': {'url': '$path/{w}x{h}bb.{f}'}
                    },
                ]);
              }
              return _json(_feed('us', [
                _track('Song', 'Artist')
                  ..['artworkUrl100'] = '$path/100x100bb.jpg',
                for (final invalid in [
                  'https://is1-ssl.mzstatic.com.evil.test',
                  '$path/..',
                  '$path/%2e%2e',
                  '$path?url=',
                  '$path#',
                  '$path/https://evil.test'
                ])
                  _track('No cover', 'Artist')
                    ..['artworkUrl100'] = '$invalid/100x100bb.jpg',
              ]));
            }));
    final rows = await apple.fetch('US', isCurrent: () => true);
    expect(rows.map((row) => row.artwork).nonNulls.single.url,
        '$path/100x100bb.jpg');
    final genre = await apple.fetchGenre('US', 'pop', isCurrent: () => true);
    expect(genre.single.artwork?.url, '$path/160x160bb.jpg');
  });

  test('chart covers use image-only reads and reject redirects', () async {
    const url =
        'https://is1-ssl.mzstatic.com/image/thumb/Music1/v4/album/100x100bb.jpg';
    for (final status in [200, 302]) {
      var calls = 0;
      await expectLater(
          MusicChartHttp.readCover(url,
              isCurrent: () => true,
              createClient: () => MockClient((request) async {
                    calls++;
                    expect(request.headers.keys, ['accept']);
                    expect(request.followRedirects, isFalse);
                    return http.Response('bad image', status, headers: {
                      'location': 'https://is1-ssl.mzstatic.com/other',
                      'content-type': 'text/html',
                    });
                  })),
          _failure(MusicChartFailure.invalidResponse));
      expect(calls, 1);
    }
  });

  test('the first linked Apple artist can be a group with punctuation',
      () async {
    final apple = AppleMusicChartProvider(
        createClient: () =>
            MockClient((request) async => _genrePage(request.url, [
                  _rankedSong('1', 'Song', ['North, South & West', 'Guest'])
                ])));
    final chart = await apple.fetchGenre('US', 'rock', isCurrent: () => true);
    expect(chart.single.artist, 'North, South & West, Guest');
    expect(musicChartCatalogQuery(chart.single), 'Song North, South & West');
  });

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
                  {'genreId': 21, 'name': 'Rock'},
                  {'genreId': '021', 'name': 'Rock'},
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
    await expectLater(apple.fetchGenre('GB', 'holiday', isCurrent: () => true),
        _failure(MusicChartFailure.unsupportedGenre));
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

  test('Apple Pop and Rock use the pages own published ranks and credits',
      () async {
    final requests = <Uri>[];
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              requests.add(request.url);
              expect(request.headers.keys, ['accept']);
              expect(request.headers['accept'], 'text/html');
              final genre = request.url.queryParameters['genreId'];
              return _genrePage(request.url, [
                _rankedSong(
                    '1',
                    genre == '14' ? 'Step into Christmas' : 'Run Rudolph Run',
                    [genre == '14' ? 'Elton John' : 'Chuck Berry']),
                _rankedSong('2', 'A video row', ['Artist'], kind: 'musicVideo'),
                _rankedSong(
                    '3', 'Other Song', ['First Artist', 'Second Artist']),
                _rankedSong('4', 'Past limit', ['Artist']),
              ]);
            }));
    final RankedMusicChartGenreProvider filtered = apple;
    expect(
        filtered.genresForMarket('US'), containsAll(['pop', 'rock', 'jazz']));
    expect(filtered.genresForMarket('GLOBAL'), isEmpty);
    expect(filtered.genresForMarket('JP'), contains('j-pop'));
    expect(filtered.genresForMarket('GB'), isNot(contains('holiday')));
    expect(filtered.genreSourcePage('GB', 'holiday'), isNull);
    expect(filtered.genreSourcePage('US', 'made-up'), isNull);
    for (final (genre, id, title) in [
      ('pop', '14', 'Step into Christmas'),
      ('rock', '21', 'Run Rudolph Run'),
    ]) {
      final chart = await filtered.fetchGenre('US', genre,
          limit: 3, isCurrent: () => true);
      expect(
          requests.last,
          Uri.parse(
              'https://music.apple.com/us/new/top-charts/songs/?genreId=$id'));
      expect(chart.map((row) => row.rank), [1, 3]);
      expect(chart.first.title, title);
      expect(chart.first.durationSeconds, 272);
      expect(chart.first.sourceUrl?.host, 'music.apple.com');
      expect(chart.last.artist, 'First Artist, Second Artist');
      expect(musicChartCatalogQuery(chart.last), 'Other Song First Artist');
      expect(
          chart.every(
              (row) => row.genres.length == 1 && row.genres.contains(genre)),
          isTrue);
    }
  });

  test('Apple genre lookup rejects mismatched market, category and order',
      () async {
    for (final (canonical, ranks, kind) in [
      (
        'https://music.apple.com/jp/new/top-charts/songs/?genreId=14',
        ['1'],
        'trackLockup'
      ),
      (
        'https://music.apple.com/us/new/top-charts/songs/?genreId=21',
        ['1'],
        'trackLockup'
      ),
      (
        'https://music.apple.com/us/new/top-charts/songs/?genreId=14',
        ['1', '1'],
        'trackLockup'
      ),
      (
        'https://music.apple.com/us/new/top-charts/songs/?genreId=14',
        ['2', '1'],
        'trackLockup'
      ),
      (
        'https://music.apple.com/us/new/top-charts/songs/?genreId=14',
        ['1'],
        'unknownSection'
      ),
    ]) {
      final apple = AppleMusicChartProvider(
        createClient: () => MockClient((_) async => _genrePage(
            Uri.parse(canonical),
            [
              for (final rank in ranks) _rankedSong(rank, 'Song', ['Artist'])
            ],
            itemKind: kind)),
      );
      await expectLater(apple.fetchGenre('US', 'pop', isCurrent: () => true),
          _failure(MusicChartFailure.invalidResponse));
    }
  });

  test('the Apple genre chart cap never reads more than fifty positions',
      () async {
    final apple = AppleMusicChartProvider(
      createClient: () =>
          MockClient((request) async => _genrePage(request.url, [
                for (var i = 1; i <= 53; i++)
                  _rankedSong(i.toString(), 'Song', ['Artist'])
              ])),
    );
    final chart =
        await apple.fetchGenre('US', 'jazz', limit: 999, isCurrent: () => true);
    expect(chart, hasLength(50));
    expect(chart.last.rank, 50);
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
    Future<MusicChartGenreIndex?> load(String market) async {
      MusicChartGenreIndex? result;
      await providers.loadAppleGenres(market,
          isCurrent: () => true, onResults: (index) => result = index);
      return result;
    }

    expect(await load('GLOBAL'), isNull);
    expect(requests, 0);
    final index = (await load('US'))!;
    final classified = index.matchingRows(rows, 'pop');
    expect(rows.map((row) => row.rank), [11, 14, 16, 22]);
    expect(classified.single, same(rows.first));
    expect(classified.first.id, 'spotify-11');
    expect(classified.first.sourceUrl, href);
    expect(index.matchingRows(rows, 'rock'), isEmpty);
    const decorated = MusicChartEntry(
        title: 'Example Artist - Match (Live) (Official Video)',
        artist: 'Example Artist',
        rank: 32);
    (String, String) alias(MusicChartEntry row) => row == decorated
        ? ('Match (Live)', row.artist)
        : (row.title, row.artist);
    final matchedAlias =
        index.matchingRows([decorated], 'pop', matchingIdentity: alias);
    expect(matchedAlias.single, same(decorated));
    expect(matchedAlias.single.title, decorated.title);
    expect(matchedAlias.single.rank, decorated.rank);
    final ambiguousSource = index
        .matchingRows([decorated, rows.first], 'pop', matchingIdentity: alias);
    expect(ambiguousSource, isEmpty);
    await load('US');
    expect(requests, 1);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await load('US');
    expect(requests, 2);
  });

  test('genre additions keep Apple rank, skip duplicates and stop at 50', () {
    final published = [
      for (var i = 1; i <= 50; i++)
        MusicChartEntry(
            rank: i,
            id: '$i',
            title: 'Song $i',
            artist: 'A',
            genres: const {'pop'}),
    ];
    final index = MusicChartGenreIndex(const [], [
      const MusicChartEntry(
          rank: 1,
          title: 'White Noise 90 Minutes',
          artist: 'White Noise',
          genres: {'pop'},
          durationSeconds: 5416),
      published.first,
      ...published,
    ]);
    const matches = [
      MusicChartEntry(rank: 23, title: 'Elsewhere', artist: 'B', id: '2'),
      MusicChartEntry(rank: 89, title: 'Song 1 (Official Video)', artist: 'A'),
    ];
    final extra = index.additionalGenreRows(matches, 'pop',
        matchingIdentity: (row) => (row.title.split(' (').first, row.artist));
    expect(extra, hasLength(48));
    expect(extra.first, same(published[1]));
    expect(extra.last.rank, 49);
    expect(index.additionalGenreRows(const [], 'pop'), published);
    expect(index.additionalGenreRows(matches, 'jazz'), isEmpty);
    expect(index.additionalGenreRows(published, 'pop'), isEmpty);
    expect(index.additionalGenreRows(const [], 'pop', hidden: [matches.first]),
        hasLength(50));
    expect(
        index.additionalGenreRows(const [], 'pop', hidden: [published.first]),
        published.skip(1).toList());
  });

  test('iTunes fills only remaining slots from matching storefront and genre',
      () async {
    var wrongMarket = false;
    Map<String, Object> song(String id, String name,
            {String tag = '19', String kind = 'Track'}) =>
        {
          'im:name': {'label': name},
          'im:artist': {'label': 'Artist'},
          'id': {
            'attributes': {'im:id': id}
          },
          'category': {
            'attributes': {'im:id': tag}
          },
          'im:contentType': {
            'attributes': {'term': 'Music'},
            'im:contentType': {
              'attributes': {'term': kind}
            }
          }
        };
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              expect(request.url.toString(),
                  'https://itunes.apple.com/us/rss/topsongs/limit=100/genre=19/json');
              return http.Response(
                  jsonEncode({
                    'feed': {
                      'id': {
                        'label': wrongMarket
                            ? request.url
                                .toString()
                                .replaceFirst('/us/', '/gb/')
                            : request.url.toString()
                      },
                      'entry': [
                        song('1', 'Same ID'),
                        song('2', 'Same title'),
                        song('3', 'Nonstop House Mix'),
                        song('4', 'Other genre', tag: '7'),
                        song('5', 'Collection', kind: 'Album'),
                        song('6', 'Hidden'),
                        song('7', 'Single'),
                        song('7', 'Duplicate'),
                        song('8', 'Another song'),
                        song('9', 'Over cap'),
                      ]
                    }
                  }),
                  200,
                  headers: {'content-type': 'text/javascript; charset=UTF-8'});
            }));
    final rows =
        await apple.fetchStoreSongs('US', 'world', isCurrent: () => true);
    final index = MusicChartGenreIndex(const [], rows);
    final extra = index.storeAdditions(
        [
          for (var i = 0; i < 47; i++)
            MusicChartEntry(
                title: 'Song $i', artist: 'Artist', rank: i + 1, id: '7')
        ],
        const [
          MusicChartEntry(
              title: 'Same title', artist: 'Other credit', rank: 4, id: '1')
        ],
        'world',
        hidden: const [
          MusicChartEntry(title: 'Hidden', artist: 'Artist', rank: 26)
        ]);
    expect(extra.map((row) => row.rank), [7, 9]);
    expect(extra.map((row) => row.title), ['Single', 'Another song']);
    expect(apple.storeFeed('ZZ', 'world'), isNull);
    wrongMarket = true;
    await expectLater(
        apple.fetchStoreSongs('US', 'world', isCurrent: () => true),
        _failure(MusicChartFailure.invalidResponse));
    await expectLater(
        apple.fetchStoreSongs('US', 'world', isCurrent: () => false),
        throwsA(isA<HttpRequestCancelled>()));
  });

  test('Published genre evidence reaches rank 100 and respects editions', () {
    final index = MusicChartGenreIndex(const [], const [
      MusicChartEntry(
          title: 'We’re Here',
          artist: 'Artist',
          rank: 1,
          durationSeconds: 220,
          genres: {'pop'}),
      MusicChartEntry(
          title: 'Short version',
          artist: 'Artist',
          rank: 2,
          durationSeconds: 150,
          genres: {'pop'}),
    ]);
    final rows = [
      for (var rank = 1; rank < 99; rank++)
        MusicChartEntry(title: 'Song $rank', artist: 'Artist', rank: rank),
      const MusicChartEntry(
          title: 'Short version',
          artist: 'Artist',
          rank: 99,
          durationSeconds: 171),
      const MusicChartEntry(
          title: "We're Here",
          artist: 'Artist',
          rank: 100,
          id: 'youtube-id',
          durationSeconds: 223),
    ];
    final classified = index.matchingRows(rows, 'pop');
    expect(classified.single, same(rows.last));
    expect(classified.last.id, 'youtube-id');
    expect(classified.last.rank, 100);
    expect(index.matchingRows([...rows, rows.last], 'pop'), isEmpty);
  });

  test('Overall tags respect the published duration for the same Apple ID', () {
    const overall = MusicChartEntry(
        title: 'Song', artist: 'Artist', rank: 9, id: '123', genres: {'pop'});
    const published = MusicChartEntry(
        title: 'Song',
        artist: 'Artist',
        rank: 2,
        id: '123',
        durationSeconds: 220,
        genres: {'pop'});
    MusicChartEntry spotify(int seconds) => MusicChartEntry(
        title: 'Song',
        artist: 'Artist',
        rank: 7,
        id: 'spotify-id',
        durationSeconds: seconds);

    for (final index in [
      MusicChartGenreIndex(const [], const [published]),
      MusicChartGenreIndex(const [overall], const [published]),
    ]) {
      final miss = index.matchingRows([spotify(216)], 'pop');
      expect(miss, isEmpty);
      expect(index.additionalGenreRows(miss, 'pop').single, same(published));

      final source = spotify(217);
      final matches = index.matchingRows([source], 'pop');
      expect(matches.single, same(source));
      expect(index.additionalGenreRows(matches, 'pop'), isEmpty);
    }
  });

  test('Chart cache shares an Apple feed, separates genres and expires',
      () async {
    var now = DateTime.utc(2026);
    var requests = 0;
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              requests++;
              if (request.url.host == 'music.apple.com') {
                return _genrePage(request.url, [
                  _rankedSong('1', 'Genre song', ['Artist']),
                ]);
              }
              return _json(_feed('us', [_track('Overall song', 'Artist')]));
            }));
    final providers = MusicChartProviders(providers: [apple], now: () => now);
    Future<List<MusicChartEntry>> fetch(
            {String? genre, bool refresh = false}) =>
        providers.fetchChart(MusicChartProvider.appleMusic, 'us',
            genre: genre, refresh: refresh, isCurrent: () => true);
    expect((await fetch()).single.title, 'Overall song');
    MusicChartGenreIndex? index;
    await providers.loadAppleGenres('US',
        genre: 'pop',
        isCurrent: () => true,
        onResults: (result) => index = result);
    expect(
        index!
            .matchingRows(const [
              MusicChartEntry(title: 'Genre song', artist: 'Artist', rank: 33),
            ], 'pop')
            .single
            .rank,
        33);
    expect((await fetch(genre: 'pop')).single.title, 'Genre song');
    expect(requests, 2);
    await fetch(refresh: true);
    expect(requests, 3);
    now = now.add(const Duration(minutes: 10));
    await fetch();
    expect(requests, 4);
    await expectLater(
        providers.fetchChart(MusicChartProvider.appleMusic, 'US',
            isCurrent: () => false),
        throwsA(isA<HttpRequestCancelled>()));
  });

  test('A slow or broken overall feed preserves published matches', () async {
    final overall = Completer<http.Response>();
    final classified = Completer<MusicChartGenreIndex>();
    final apple = AppleMusicChartProvider(
        createClient: () => MockClient((request) async {
              if (request.url.host == 'music.apple.com') {
                return _genrePage(request.url, [
                  _rankedSong('1', 'Genre song', ['Artist']),
                ]);
              }
              return overall.future;
            }));
    final providers = MusicChartProviders(providers: [apple]);
    final loading = providers.loadAppleGenres('US',
        genre: 'pop', isCurrent: () => true, onResults: classified.complete);
    final index = await classified.future.timeout(const Duration(seconds: 3));
    expect(
        index
            .matchingRows(const [
              MusicChartEntry(title: 'Genre song', artist: 'Artist', rank: 33),
            ], 'pop')
            .single
            .rank,
        33);
    final failed =
        expectLater(loading, _failure(MusicChartFailure.unavailable));
    overall.complete(_json({}, status: 503));
    await failed;
  });
}
