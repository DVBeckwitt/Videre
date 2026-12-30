import 'dart:convert';

import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/music/services/music_chart_http.dart';
import 'package:clipious/music/services/spotify_music_chart_provider.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _global = '37i9dQZEVXbMDoHDwVN2tF';
const _usa = '37i9dQZEVXbLRQDuF5jeBp';
const _first = 'aaaaaaaaaaaaaaaaaaaaaa';
const _second = 'bbbbbbbbbbbbbbbbbbbbbb';

const _rows = [
  {
    'uri': 'spotify:track:$_first',
    'title': 'Zéro & 東京',
    'subtitle': 'Ana María, 渡辺, B & C',
    'duration': 213456,
  },
  {
    'uri': 'spotify:track:$_second',
    'title': 'A new song',
    'subtitle': 'Second artist',
    'duration': 187630,
  }
];

String _embed({
  String playlist = _global,
  String publisher = 'Spotify',
  String name = 'Top 50 - Global',
  List<Object?> rows = _rows,
}) {
  final state = {
    'props': {
      'pageProps': {
        'state': {
          'data': {
            'entity': {
              'type': 'playlist',
              'uri': 'spotify:playlist:$playlist',
              'name': name,
              'subtitle': publisher,
              'trackList': rows,
            }
          }
        }
      }
    }
  };
  return '<script id="__NEXT_DATA__" type="application/json">'
      '${jsonEncode(state)}</script>';
}

SpotifyMusicChartProvider _provider(MockClientHandler handler) =>
    SpotifyMusicChartProvider(
      transport: MusicChartHttp(
        allowedOrigins: const {'https://open.spotify.com'},
        createClient: () => MockClient(handler),
      ),
    );

http.Response _page(String body, http.Request request, {int status = 200}) =>
    http.Response(body, status,
        request: request,
        headers: {'content-type': 'text/html; charset=utf-8'});

Matcher _fails(MusicChartFailure reason) => throwsA(isA<MusicChartUnavailable>()
    .having((error) => error.reason, 'reason', reason));

void main() {
  List<Map<String, Object>> top50() => [
        for (var rank = 1; rank <= 50; rank++)
          {
            'uri': 'spotify:track:${rank.toString().padLeft(22, '0')}',
            'title': rank == 17 ? 'Full Set' : 'Track $rank',
            'subtitle': 'Artist',
          }
      ];

  test('Spotify Top 50 retries a short listing and keeps all published ranks',
      () async {
    var reads = 0;
    final source = _provider((request) async =>
        _page(_embed(rows: ++reads == 1 ? _rows : top50()), request));
    final charts = MusicChartProviders(providers: [source]);
    Future<List<MusicChartEntry>> load() =>
        charts.fetchChart(MusicChartProvider.spotify, 'GLOBAL',
            isCurrent: () => true);
    final tracks = await load();
    expect(reads, 2);
    expect(tracks.map((e) => e.rank), List.generate(50, (i) => i + 1));
    expect(tracks[16].title, 'Full Set');
    expect(tracks.first.title, 'Track 1');
    expect(await load(), same(tracks));
    expect(reads, 2);
  });

  test('a short Spotify update never displaces or caches over a complete chart',
      () async {
    var reads = 0;
    final source = _provider((request) async =>
        _page(_embed(rows: ++reads == 1 ? top50() : _rows), request));
    final charts = MusicChartProviders(providers: [source]);
    Future<List<MusicChartEntry>> load({bool refresh = false}) =>
        charts.fetchChart(MusicChartProvider.spotify, 'GLOBAL',
            refresh: refresh, isCurrent: () => true);
    final original = await load();
    expect(original, hasLength(50));
    await expectLater(
        load(refresh: true), throwsA(isA<MusicChartUnavailable>()));
    expect(await load(), same(original));
    expect(reads, 3);
  });

  test('short editions stay retryable and a refused refresh stops immediately',
      () async {
    var reads = 0;
    final source = _provider((request) async {
      reads++;
      if (reads == 2 || reads == 3) return _page('Busy', request, status: 429);
      return _page(_embed(rows: reads == 1 ? _rows : top50()), request);
    });
    final charts = MusicChartProviders(providers: [source]);
    Future<List<MusicChartEntry>> load() =>
        charts.fetchChart(MusicChartProvider.spotify, 'GLOBAL',
            isCurrent: () => true);
    await expectLater(
        load(),
        throwsA(isA<MusicChartUnavailable>().having(
            (e) => e.partial.map((entry) => entry.id),
            'only published positions',
            [_first, _second])));
    expect(reads, 2);
    await expectLater(
        load(),
        throwsA(isA<MusicChartUnavailable>()
            .having((e) => e.partial, 'no partial', isEmpty)));
    expect(reads, 3);
    expect(await load(), hasLength(50));
    expect(reads, 4);
  });

  test('only a Spotify track link matching its published ID identifies a track',
      () {
    MusicChartEntry row(String? id, String link) => MusicChartEntry(
        title: 'Full Set',
        artist: 'Artist',
        rank: 1,
        id: id,
        sourceUrl: Uri.parse(link));
    const link = 'https://open.spotify.com/track/$_first';
    expect(
        SpotifyMusicChartProvider.isPublishedTrack(row(_first, link)), isTrue);
    for (final entry in [
      row(null, link),
      row(_second, link),
      row('short', 'https://open.spotify.com/track/short'),
      row(_first, 'https://open.spotify.com/playlist/$_first'),
      row(_first, 'https://example.invalid/track/$_first'),
    ]) {
      expect(SpotifyMusicChartProvider.isPublishedTrack(entry), isFalse);
    }
  });

  test('looks up a visible Spotify cover once, by exact public track ID',
      () async {
    const url =
        'https://image-cdn-ak.spotifycdn.com/image/ab67616d00001e028606848da949bbaddf447d87';
    final requests = <Uri>[];
    final chart = _provider((request) async {
      requests.add(request.url);
      if (request.url.path.startsWith('/embed/')) {
        return _page(_embed(), request);
      }
      expect(request.followRedirects, isFalse);
      expect(request.url.path, '/oembed');
      final first = request.url.queryParameters['url'] ==
          'https://open.spotify.com/track/$_first';
      return http.Response(
          jsonEncode({
            'type': 'rich',
            'provider_name': 'Spotify',
            'thumbnail_url':
                first ? url : 'https://attacker.test/image/something',
            'html': '<iframe></iframe>'
          }),
          200,
          headers: {'content-type': 'application/json'});
    });
    final rows = await chart.fetch('GLOBAL', isCurrent: () => true);
    expect(requests, hasLength(1));
    expect(await rows.first.lookupArtwork!(() => false), isNull);
    expect(requests, hasLength(1));
    expect((await rows.first.lookupArtwork!(() => true))?.url, url);
    expect((await rows.first.lookupArtwork!(() => true))?.url, url);
    expect(requests, hasLength(2));
    expect(await rows.last.lookupArtwork!(() => true), isNull);
    expect(requests, hasLength(3));
  });

  test('reads published ranks, artist credits and Spotify links', () async {
    final chart = _provider((request) async {
      expect(request.method, 'GET');
      expect(
        request.url,
        Uri.parse('https://open.spotify.com/embed/playlist/$_global'),
      );
      return _page(_embed(), request);
    });

    expect(chart.provider, MusicChartProvider.spotify);
    expect(chart.sourcePage('GLOBAL'),
        Uri.parse('https://open.spotify.com/playlist/$_global'));
    final rows = await chart.fetch('GLOBAL', isCurrent: () => true);
    expect(rows.map((row) => row.rank), [1, 2]);
    expect(rows.map((row) => row.title), ['Zéro & 東京', 'A new song']);
    expect(rows.first.artist, 'Ana María, 渡辺, B & C');
    expect(rows.first.id, _first);
    expect(rows.first.durationSeconds, 213);
    expect(rows.first.sourceUrl,
        Uri.parse('https://open.spotify.com/track/$_first'));
  });

  test('uses the selected market, refuses unrelated results and honors limit',
      () async {
    var document = _embed(playlist: _usa, name: 'Top 50 - USA');
    final chart = _provider((request) async {
      expect(
        request.url,
        Uri.parse('https://open.spotify.com/embed/playlist/$_usa'),
      );
      return _page(document, request);
    });
    expect(chart.supportsMarket(' us '), isTrue);
    expect(chart.sourcePage('us'),
        Uri.parse('https://open.spotify.com/playlist/$_usa'));
    final rows = await chart.fetch(' US ', limit: 1, isCurrent: () => true);
    expect(rows.single.rank, 1);

    document = _embed();
    await expectLater(chart.fetch('US', isCurrent: () => true),
        _fails(MusicChartFailure.invalidResponse));
  });

  test('rejects unsupported markets and revoked reads without a request',
      () async {
    final chart = _provider((_) async => fail('Unexpected Spotify request'));
    expect(chart.supportsMarket('ZZ'), isFalse);
    expect(chart.sourcePage('ZZ'), isNull);
    await expectLater(chart.fetch('ZZ', isCurrent: () => true),
        _fails(MusicChartFailure.unsupportedMarket));
    await expectLater(chart.fetch('GLOBAL', isCurrent: () => false),
        throwsA(isA<HttpRequestCancelled>()));
    expect(
        await chart.fetch('GLOBAL', limit: 0, isCurrent: () => true), isEmpty);
  });

  test('rejects another publisher and a broken ranked row', () async {
    for (final document in [
      _embed(publisher: 'Playlist fan'),
      _embed(name: 'Editor picks'),
      _embed(rows: []),
      _embed(rows: [
        _rows[0],
        {'title': 'No Spotify track identity'}
      ]),
    ]) {
      final chart = _provider((request) async => _page(document, request));
      await expectLater(chart.fetch('GLOBAL', isCurrent: () => true),
          _fails(MusicChartFailure.invalidResponse));
    }
  });

  test('a failed web response yields an unavailable chart', () async {
    final chart = _provider(
        (request) async => _page('Unavailable', request, status: 503));
    await expectLater(chart.fetch('GLOBAL', isCurrent: () => true),
        _fails(MusicChartFailure.unavailable));
  });
}
