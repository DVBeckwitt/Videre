import 'dart:async';

import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store extends Fake
    implements RankedMusicChartProvider, AppleStoreSongChart {
  @override
  MusicChartProvider get provider => MusicChartProvider.appleMusic;
  @override
  bool supportsMarket(String countryCode) =>
      const {'US', 'GB'}.contains(countryCode);
  @override
  Uri? storeFeed(String countryCode, String genre) =>
      enabled ? Uri.https('chart.example', '/$countryCode/$genre') : null;

  bool enabled = true;
  bool held = true;
  final requests = <Completer<List<MusicChartEntry>>>[];
  @override
  Future<List<MusicChartEntry>> fetchStoreSongs(
      String countryCode, String genre,
      {required bool Function() isCurrent}) {
    final reply = Completer<List<MusicChartEntry>>();
    requests.add(reply);
    if (!held) {
      reply.complete(
          [MusicChartEntry(title: genre, artist: countryCode, rank: 1)]);
    }
    return reply.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Store supplement shares completed snapshots only within the same scope',
      () async {
    final store = _Store();
    final charts = MusicChartProviders(providers: [store]);
    Future<List<MusicChartEntry>> load(
            {String market = 'US',
            String genre = 'pop',
            bool Function()? current}) =>
        charts.fetchChart(store.provider, market,
            genre: genre, storeSongs: true, isCurrent: current ?? () => true);
    var active = true;
    final retired = load(current: () => active);
    active = false;
    final visible = load();
    expect(store.requests, hasLength(2));
    const row = MusicChartEntry(title: 'Visible', artist: 'Artist', rank: 1);
    store.requests.last.complete([row]);
    final snapshot = await visible;
    store.requests.first.complete([]);
    await expectLater(retired, throwsA(isA<HttpRequestCancelled>()));
    store.held = false;
    expect(await load(market: ' us '), same(snapshot));
    expect(snapshot.single, row);
    expect(snapshot.clear, throwsUnsupportedError);
    await expectLater(
        load(current: () => false), throwsA(isA<HttpRequestCancelled>()));
    store.enabled = false;
    await expectLater(load(), throwsA(isA<MusicChartUnavailable>()));
    store.enabled = true;

    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    expect((await load()).single.title, 'pop');
    expect((await load(market: 'GB')).single.artist, 'GB');
    expect((await load(genre: 'rock')).single.title, 'rock');
    expect(store.requests, hasLength(5));
  });
}
