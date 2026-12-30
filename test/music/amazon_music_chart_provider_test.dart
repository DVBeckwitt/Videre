import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/services/amazon_music_chart_provider.dart';
import 'package:clipious/music/services/music_chart_http.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _id = '11e82616-455f-c088-9d6f-aa1c026db3d8';
const _week = 'Week of December 14, 2026';
const _global = 'https://soundcharts.com/en/charts/amazon/worldwide';

String _song(int id) => id == 1
    ? '/en/song/$_id'
    : '/en/song/11e82616-455f-c088-9d6f-${id.toString().padLeft(12, '0')}';

String _row(int rank,
        {String title = 'Café &amp; 東京',
        String artist = 'A &amp; B',
        String? href}) =>
    '<a class="rank" href="${href ?? _song(rank)}"><span class="rank__position">$rank</span>'
    '<span class="rank__name">$title</span>'
    '<span class="rank__artists">$artist</span></a>';

String _chart(String rows,
        {String heading = 'Amazon Charts - Global', String week = _week}) =>
    '<div class="chart-hero__body"><h1>$heading</h1>'
    '<p class="chart-page__subtitle">$week</p></div>'
    '<div class="chart-panel__list">$rows</div>';

AmazonMusicChartProvider _provider(MockClientHandler handler) =>
    AmazonMusicChartProvider(
      transport: MusicChartHttp(
        allowedOrigins: const {'https://soundcharts.com'},
        createClient: () => MockClient(handler),
      ),
    );

http.Response _page(String body) => http.Response(body, 200,
    headers: {'content-type': 'text/html; charset=utf-8'});

Matcher _fails(MusicChartFailure reason) => throwsA(isA<MusicChartUnavailable>()
    .having((error) => error.reason, 'reason', reason));

void main() {
  test('Amazon uses only the cover for the ranked Soundcharts song', () async {
    const url = 'https://assets.soundcharts.com/song/0/3/d/$_id.jpg';
    String withCover(int n) => _row(n)
        .replaceFirst('</a>', '<img class="rank__image" src="$url"></a>');
    final chart = _provider(
        (request) async => _page(_chart(withCover(1) + withCover(2))));
    final rows = await chart.fetch('GLOBAL', isCurrent: () => true);
    expect(rows.first.artwork?.url, url);
    expect(rows.last.artwork, isNull);
  });

  test(
      'preserves published ranks, distinct editions with identical credits and week',
      () async {
    var week = _week;
    final chart = _provider((request) async {
      expect(request.url.toString(), _global);
      expect(request.method, 'GET');
      return _page(_chart(_row(1) + _row(2), week: week));
    });
    expect(chart.provider, MusicChartProvider.amazonMusic);
    expect(chart.sourcePage('global').toString(), _global);
    expect(chart.editionLabel('GLOBAL'), 'via Soundcharts');
    final rows = await chart.fetch(' global ', isCurrent: () => true);
    expect(rows.map((r) => (r.rank, r.title, r.artist)),
        [(1, 'Café & 東京', 'A & B'), (2, 'Café & 東京', 'A & B')]);
    expect(rows.first.id, isNot(rows.last.id));
    expect(rows.first.sourceUrl.toString(),
        'https://soundcharts.com/en/song/$_id');
    expect(rows.first.genres, isEmpty);
    expect(chart.editionLabel('GLOBAL'), '$_week · via Soundcharts');
    week = 'Week of December 21, 2026';
    await chart.fetch('GLOBAL', isCurrent: () => true);
    expect(chart.editionLabel('GLOBAL'), '$week · via Soundcharts');
  });

  const duplicates = {30: 10, 38: 8, 42: 22};
  final firstFifty = [
    for (var rank = 1; rank <= 50; rank++)
      _row(rank, title: 'Row $rank', href: _song(duplicates[rank] ?? rank)),
  ].join();
  final originalRanks = [
    for (var rank = 1; rank <= 50; rank++)
      if (!duplicates.containsKey(rank)) rank,
  ];

  test('Amazon fills exact ID repeats from later public ranks in one request',
      () async {
    var calls = 0;
    final chart = _provider((request) async {
      calls++;
      expect(request.url.toString(), _global);
      return _page(
          _chart(firstFifty + _row(51) + _row(52) + _row(53) + _row(54)));
    });
    final rows = await chart.fetch('GLOBAL', limit: 50, isCurrent: () => true);
    expect(rows.map((row) => row.rank), [...originalRanks, 51, 52, 53]);
    expect(rows.map((row) => row.id).toSet(), hasLength(50));
    expect(rows[9].title, 'Row 10');
    expect(rows.last.sourceUrl?.path, _song(53));
    expect(calls, 1);
  });

  test('Amazon replaces a set with the next public song without renumbering',
      () async {
    var calls = 0;
    final chart = _provider((_) async {
      calls++;
      return _page(_chart([
        _row(1, title: 'Evening (Club Mix)'),
        _row(2, title: 'Nonstop House Mix'),
        for (var rank = 3; rank <= 50; rank++) _row(rank, title: 'Song $rank'),
        _row(51, title: '???'),
        _row(52, title: 'Song 52'),
      ].join()));
    });

    final rows = await chart.fetch('GLOBAL', limit: 50, isCurrent: () => true);
    expect(rows.map((row) => row.rank), [
      1,
      for (var rank = 3; rank <= 50; rank++) rank,
      52,
    ]);
    expect(rows.first.title, 'Evening (Club Mix)');
    expect(rows.last.sourceUrl?.path, _song(52));
    expect(calls, 1);
  });

  test('Amazon keeps the disclosed ranks when extra rows are unusable',
      () async {
    var calls = 0;
    final chart = _provider((_) async {
      calls++;
      return _page(_chart(firstFifty +
          _row(51, title: '????') +
          _row(52, href: '/en/private') +
          _row(53, artist: '') +
          _row(54, href: _song(10)) +
          _row(55, href: 'https://example.org${_song(55)}') +
          _row(56).replaceFirst('<a ', '<a hidden ') +
          _row(20)));
    });
    final rows = await chart.fetch('GLOBAL', limit: 50, isCurrent: () => true);
    expect(rows.map((row) => row.rank), originalRanks);
    expect(calls, 1);
  });

  test('Amazon skips masked extra rows before a distinct public recording',
      () async {
    final chart = _provider((_) async => _page(_chart(
        _row(1) + _row(2, href: _song(1)) + _row(3, artist: '???') + _row(4))));
    final rows = await chart.fetch('GLOBAL', limit: 2, isCurrent: () => true);
    expect(rows.map((row) => row.rank), [1, 4]);
  });

  test(
      'rejects substituted charts, gaps, undisclosed rows and unsafe song links',
      () async {
    var page = _chart(_row(1));
    final chart = _provider((_) async => _page(page));
    await chart.fetch('GLOBAL', isCurrent: () => true);
    for (final malformed in [
      _chart(_row(1), heading: 'Amazon Charts - United States'),
      _chart(_row(1), heading: 'Spotify Charts - Global'),
      _chart(_row(1), week: 'Week of February 30, 2026'),
      _chart(_row(1) + _row(3)),
      _chart(_row(1, artist: '')),
      _chart(_row(1, title: '???????')),
      _chart(_row(1, href: 'https://example.org/en/song/$_id')),
      _chart('') + _row(1),
    ]) {
      page = malformed;
      await expectLater(chart.fetch('GLOBAL', isCurrent: () => true),
          _fails(MusicChartFailure.invalidResponse));
      expect(chart.editionLabel('GLOBAL'), '$_week · via Soundcharts');
    }
  });

  test(
      'clamps reads to public positions and does not request unsupported markets',
      () async {
    var calls = 0;
    final chart = _provider((_) async {
      calls++;
      return _page(_chart(List.generate(51, (i) => _row(i + 1)).join()));
    });
    expect(chart.sourcePage('US'), isNull);
    expect(chart.editionLabel('US'), isNull);
    expect(chart.supportsMarket('GB'), isFalse);
    await expectLater(chart.fetch('US', isCurrent: () => true),
        _fails(MusicChartFailure.unsupportedMarket));
    await expectLater(chart.fetch('GLOBAL', isCurrent: () => false),
        throwsA(isA<HttpRequestCancelled>()));
    expect(
        await chart.fetch('GLOBAL', limit: 0, isCurrent: () => true), isEmpty);
    expect(calls, 0);
    final rows = await chart.fetch('GLOBAL', limit: 70, isCurrent: () => true);
    expect(rows.map((r) => r.rank), List.generate(50, (i) => i + 1));
    expect(calls, 1);
  });
}
