import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/views/components/music_browse_preload.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _Service extends Service {
  final requested = <String>[];
  final completed = <String>[];
  Completer<void>? hold;

  @override
  Future<void> preloadMusicMetadata(Video entry,
      {required bool Function() isCurrent}) async {
    assert(isCurrent());
    requested.add(entry.videoId);
    await hold?.future;
    if (isCurrent()) completed.add(entry.videoId);
  }

  @override
  Future<void> syncHistory() async {}
}

Video _song(int id) => Video(
    title: 'Song $id',
    videoId: 'song${id.toString().padLeft(7, '0')}',
    isListed: true,
    musicMetadata: MusicMetadata(title: 'Song $id', artist: 'Artist'));

Widget _row(Video song, {int index = 0, FocusNode? focus}) =>
    MusicBrowsePreload(
        song: song,
        index: index,
        child:
            ListTile(title: Text(song.title!), onTap: () {}, focusNode: focus));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final visibility = VisibilityDetectorController.instance;
  final interval = visibility.updateInterval;
  final network = MusicPrefetchNetworkPolicy.instance;
  late Service oldService;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _Service api;
  const dwell = Duration(seconds: 1);

  setUp(() async {
    isTv = false;
    visibility.updateInterval = Duration.zero;
    oldService = service;
    service = api = _Service();
    network.value = MusicPrefetchAdmission.allowed;
    db = await SembastSqfDb.createInMemory();
    const server = Server(url: 'https://songs.local');
    await db.upsertServer(server);
    await db.useServer(server);
    app = TestAppCubit(AppState(0, server, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
  });

  tearDown(() async {
    await settings.close();
    await app.close();
    await db.close();
    visibility.updateInterval = interval;
    network.suspend();
    isTv = false;
    service = oldService;
  });

  Future<void> show(WidgetTester tester, Widget body) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MultiBlocProvider(providers: [
      BlocProvider<AppCubit>.value(value: app),
      BlocProvider<SettingsCubit>.value(value: settings),
    ], child: MaterialApp(home: Scaffold(body: body))));
    await tester.pump();
  }

  testWidgets('only two leading rows and one request in flight',
      (tester) async {
    final list = Column(
        children: [for (var i = 0; i < 4; i++) _row(_song(i), index: i)]);
    await show(tester, list);
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    api.hold = Completer<void>();
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await tester.pumpAndSettle();
    await tester.pump(dwell);
    expect(api.requested, hasLength(1));
    api.hold!.complete();
    await tester.pump();
    expect(
        api.completed, unorderedEquals([_song(0).videoId, _song(1).videoId]));
    await show(tester, list);
    await tester.pump(dwell);
    expect(api.requested, hasLength(2));
  });

  testWidgets('queue Off, history pause, Wi-Fi and background block browsing',
      (tester) async {
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await tester.runAsync(() => settings.setMusicQueuePrefetchCount(0));
    await show(tester, _row(_song(1)));
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    await tester.runAsync(() => settings.setMusicQueuePrefetchCount(1));
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(true));
    await show(tester, _row(_song(2)));
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(false));
    network.value = MusicPrefetchAdmission.waitingForWifi;
    await show(tester, _row(_song(3)));
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    network.value = MusicPrefetchAdmission.allowed;
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(dwell);
    expect(api.completed, [_song(3).videoId]);
  });

  testWidgets('covered, offscreen and non-public entries cannot dispatch',
      (tester) async {
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    final body = SingleChildScrollView(
        child: Column(children: [
      TickerMode(enabled: false, child: _row(_song(1))),
      _row(_song(2).copyWith(isListed: false)),
      _row(_song(3).copyWith(isListed: null)),
      _row(_song(4).copyWith(isUpcoming: true)),
      _row(_song(5).copyWith(playbackSourceId: Object())),
      _row(_song(7).copyWith(explicitMusicDownload: 'saved')),
      _row(_song(8).copyWith(videoId: 'device:1234')),
      const SizedBox(height: 1200),
      _row(_song(6))
    ]));
    await show(tester, body);
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    await tester.ensureVisible(find.text('Song 6'));
    await tester.pump();
    await tester.pump(dwell);
    expect(api.completed, [_song(6).videoId]);
  });

  testWidgets('a covered route retires held and queued reads', (tester) async {
    api.hold = Completer<void>();
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(tester, Column(children: [_row(_song(1)), _row(_song(2))]));
    await tester.pump(dwell);
    expect(api.requested, hasLength(1));
    final navigator = Navigator.of(tester.element(find.text('Song 1')));
    unawaited(navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Overlay')))));
    await tester.pumpAndSettle();
    api.hold!.complete();
    await tester.pump();
    expect(api.requested, hasLength(1));
    expect(api.completed, isEmpty);
  });

  testWidgets('a scroll jump just before dispatch cannot leak a hidden row',
      (tester) async {
    visibility.updateInterval = const Duration(milliseconds: 500);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        SingleChildScrollView(
          controller: scroll,
          child:
              Column(children: [_row(_song(1)), const SizedBox(height: 1200)]),
        ));
    visibility.notifyNow();
    await tester.pump(const Duration(milliseconds: 700));
    scroll.jumpTo(400);
    await tester.pump();
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    scroll.jumpTo(0);
    await tester.pump();
    visibility.notifyNow();
    await tester.pump(dwell);
    expect(api.completed, [_song(1).videoId]);
  });

  testWidgets('TV demands sustained focus but can prepare deeper rows',
      (tester) async {
    isTv = true;
    final first = FocusNode();
    final last = FocusNode();
    addTearDown(first.dispose);
    addTearDown(last.dispose);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Column(children: [
          _row(_song(0), focus: first),
          _row(_song(12), index: 12, focus: last)
        ]));
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    first.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    last.requestFocus();
    await tester.pump();
    await tester.pump(dwell);
    expect(api.completed, [_song(12).videoId]);
    expect(last.hasPrimaryFocus, isTrue);
  });

  testWidgets('changing results cannot exceed six attempts per minute',
      (tester) async {
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    for (var i = 0; i < 9; i++) {
      await show(tester, _row(_song(i)));
      await tester.pump(dwell);
    }
    expect(api.requested, hasLength(6));
  });
}
