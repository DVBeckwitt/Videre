import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/services/browse_music_opening.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_queue_preparation.dart';
import 'package:clipious/music/views/components/music_browse_preload.dart';
import 'package:clipious/music/views/components/music_ranked_chart.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_selection_feedback.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart' show TestMusicRowSelection;
import '../test_settings_cubit.dart';

class _Service extends Service {
  final skipped = <String>{};
  final requested = <String>[];
  final completed = <String>[];
  final openingsAdmitted = <String>[];
  Completer<void>? hold;
  bool Function()? handoff;
  Video? openingResponse;

  @override
  Future<void> preloadMusicMetadata(Video entry,
      {required bool Function() isCurrent,
      bool Function()? onDispatch,
      bool Function()? canHandoff,
      void Function(Video, Server)? onPrepared,
      Listenable? admissionChanges}) async {
    assert(isCurrent());
    if (skipped.contains(entry.videoId) || onDispatch?.call() == false) return;
    requested.add(entry.videoId);
    if (onPrepared != null) {
      openingsAdmitted.add(entry.videoId);
      if (openingResponse case final response?) {
        onPrepared(response, response.playbackConnection!.server);
      }
    }
    handoff = canHandoff;
    await hold?.future;
    if (isCurrent()) completed.add(entry.videoId);
  }

  @override
  Future<void> syncHistory() async {}
}

class _Player extends Cubit<PlayerState>
    with TestMusicRowSelection
    implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  @override
  MusicPrefetchNetworkPolicy get musicPrefetchNetworkPolicy =>
      MusicPrefetchNetworkPolicy.instance;

  @override
  bool get isMusicPlaybackLoading => false;

  @override
  final ValueNotifier<Map<String, MusicPreparationStatus>>
      musicQueuePreparationStatuses =
      ValueNotifier<Map<String, MusicPreparationStatus>>({});

  @override
  Future<void> close() {
    musicQueuePreparationStatuses.dispose();
    return super.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Video _song(int id) => Video(
    title: 'Song $id',
    videoId: 'song${id.toString().padLeft(7, '0')}',
    isListed: true,
    musicMetadata: MusicMetadata(title: 'Song $id', artist: 'Artist'));

Widget _row(Video song,
        {int index = 0,
        FocusNode? focus,
        bool likelySearchResult = false,
        MusicSelectionOccurrence? occurrence,
        bool Function()? isCurrent}) =>
    MusicBrowsePreload(
        song: song,
        index: index,
        likelySearchResult: likelySearchResult,
        occurrence: occurrence,
        isCurrent: isCurrent,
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

  Future<void> show(WidgetTester tester, Widget body, {_Player? player}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(MultiBlocProvider(providers: [
      BlocProvider<AppCubit>.value(value: app),
      BlocProvider<SettingsCubit>.value(value: settings),
      if (player != null) BlocProvider<PlayerCubit>.value(value: player),
    ], child: MaterialApp(home: Scaffold(body: body))));
    await tester.pump();
  }

  testWidgets('ranked genre rows only preload opted-in public songs',
      (tester) async {
    final public = _song(1);
    final restricted = _song(2).copyWith(isListed: false);
    final songs = [public, restricted];
    var current = true;
    await show(tester, Builder(builder: (context) {
      return Localizations.override(
        context: context,
        delegates: AppLocalizations.localizationsDelegates,
        child: MusicRankedChartRows(
          entries: [
            for (final (index, song) in songs.indexed)
              MusicChartEntry(
                  title: song.title!,
                  artist: 'Artist',
                  rank: index + 1,
                  id: song.videoId)
          ],
          database: db,
          profileId: db.profileId,
          chartId: 'youtube:jazz',
          title: 'Jazz',
          isCurrent: () => current,
          catalogRecordings: {for (final song in songs) song.videoId: song},
        ),
      );
    }));
    await tester.pump(dwell);
    expect(api.requested, isEmpty);
    api.hold = Completer<void>();
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await tester.pumpAndSettle();
    await tester.pump(dwell);
    expect(api.requested, [public.videoId]);
    current = false;
    api.hold!.complete();
    await tester.pump();
    await tester.pump(dwell);
    expect(api.requested, [public.videoId]);
    expect(api.completed, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('only two visible rows and one request in flight',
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

  testWidgets('only a fully visible leading search song uses the early dwell',
      (tester) async {
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Column(children: [
          _row(_song(1), likelySearchResult: true),
          _row(_song(2), index: 1),
        ]));
    await tester.pump(const Duration(milliseconds: 299));
    expect(api.requested, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.requested, [_song(1).videoId]);
    await tester.pump(const Duration(milliseconds: 449));
    expect(api.requested, [_song(1).videoId]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.requested, [_song(1).videoId, _song(2).videoId]);
  });

  testWidgets('desktop focus gives one candidate the shorter dwell',
      (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Column(children: [
          _row(_song(1)),
          _row(_song(2), index: 1, focus: focus),
        ]));
    focus.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 299));
    expect(api.requested, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.requested, [_song(2).videoId]);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('a desktop hover must remain on the same row', (tester) async {
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Column(children: [
          _row(_song(1)),
          _row(_song(2), index: 1),
        ]));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('Song 1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await mouse.moveTo(tester.getCenter(find.text('Song 2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 299));
    expect(api.requested, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.requested, [_song(2).videoId]);
    await mouse.removePointer();
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets(
      'opening via browse requires Wi-Fi, separate consent, and idle work',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    network.update((online: true, wifi: true), wifiOnly: false);
    await show(tester, _row(_song(1)), player: player);
    await tester.pump(dwell);
    expect(api.requested, [_song(1).videoId]);
    expect(api.openingsAdmitted, isEmpty);

    await tester
        .runAsync(() => settings.setPreloadMusicOpeningsWhileBrowsing(true));
    network.update((online: true, wifi: false), wifiOnly: false);
    await show(tester, _row(_song(2)), player: player);
    await tester.pump(dwell);
    expect(api.requested.last, _song(2).videoId);
    expect(api.openingsAdmitted, isEmpty);

    network.update((online: true, wifi: true), wifiOnly: false);
    player.musicQueuePreparationStatuses.value = {
      'queue': MusicPreparationStatus.preparing
    };
    await show(tester, _row(_song(3)), player: player);
    await tester.pump(dwell);
    expect(api.requested.last, _song(3).videoId);
    expect(api.openingsAdmitted, isEmpty);

    player.musicQueuePreparationStatuses.value = {};
    await show(tester, _row(_song(4)), player: player);
    await tester.pump(dwell);
    expect(api.openingsAdmitted, [_song(4).videoId]);
  });

  for (final search in [false, true]) {
    final surface =
        search ? 'The leading search result' : 'The first shelf song';
    testWidgets('$surface can prepare Wi-Fi audio at fast dwell',
        (tester) async {
      final player = _Player();
      addTearDown(player.close);
      await tester.runAsync(() async {
        await settings.setPreloadMusicWhileBrowsing(true);
        await settings.setPreloadMusicOpeningsWhileBrowsing(true);
      });
      network.update((online: true, wifi: true), wifiOnly: false);
      // Use the production visibility batching interval.
      visibility.updateInterval = const Duration(milliseconds: 500);
      await show(
          tester,
          Column(children: [
            _row(_song(1), likelySearchResult: search),
            _row(_song(2), index: search ? 1 : 0),
          ]),
          player: player);
      await tester.pump(const Duration(milliseconds: 99));
      expect(api.requested, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(api.openingsAdmitted, [_song(1).videoId]);
      await tester.pump(const Duration(milliseconds: 600));
      expect(api.requested, [_song(1).videoId]);
    });
  }

  testWidgets(
      'an inactive app releases a retained unclaimed companion response',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    final calls = <MethodCall>[];
    const channel = MethodChannel('videre/proxy');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'probeCompanionMusicOpening' ? Uint8List(64) : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final song = _song(1);
    final token = PreparedMusicSource();
    await tester.runAsync(() async {
      const fixture = Server(url: 'https://songs.example', id: 'fixture');
      await db.upsertServer(fixture);
      await db.useServer(fixture);
      final account = await db.setMediaCompanionOrigin(
          await db.getCurrentlySelectedServer(), 'https://edge.example',
          enabled: true);
      final route = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: false, originatingAccount: account);
      api.openingResponse = song.copyWith(
          playbackSourceId: token,
          playbackConnection: BackendPlayback(account, activityRoute: route),
          lengthSeconds: 60,
          adaptiveFormats: [
            AdaptiveFormat(
                null,
                '128000',
                null,
                'https://songs.example/videoplayback?itag=140',
                '140',
                'audio/mp4',
                '550310',
                null,
                'RECTANGULAR',
                'm4a',
                'aac',
                null,
                null),
          ]);
      await settings.setPreloadMusicWhileBrowsing(true);
      await settings.setPreloadMusicOpeningsWhileBrowsing(true);
      await settings.setPreloadMusicCompanionOpeningsWhileBrowsing(true);
    });
    network.update((online: true, wifi: true), wifiOnly: false);
    await show(tester, _row(song), player: player);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    final probe = calls
        .singleWhere((call) => call.method == 'probeCompanionMusicOpening');
    final release =
        BrowseMusicOpening.instance.retain(token, isCurrent: () => true);
    expect(release, isNotNull);
    addTearDown(() => release?.call());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(
        calls
            .singleWhere((call) => call.method == 'cancelMusicOpening')
            .arguments,
        {'requestId': (probe.arguments as Map)['requestId']});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the early opening yields when the player needs the queue',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    await tester.runAsync(() async {
      await settings.setPreloadMusicWhileBrowsing(true);
      await settings.setPreloadMusicOpeningsWhileBrowsing(true);
    });
    network.update((online: true, wifi: true), wifiOnly: false);
    await show(tester, _row(_song(1), likelySearchResult: true),
        player: player);
    player.musicQueuePreparationStatuses.value = {
      'queue': MusicPreparationStatus.preparing,
    };
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.requested, isEmpty);
    await tester.pump(dwell);
    expect(api.requested, [_song(1).videoId]);
    expect(api.openingsAdmitted, isEmpty);
  });

  for (final (queueSize, count) in [(1, 1), (3, 2)]) {
    testWidgets('only the first $count visible openings get the Wi-Fi budget',
        (tester) async {
      final player = _Player();
      addTearDown(player.close);
      await tester.runAsync(() async {
        await settings.setMusicQueuePrefetchCount(queueSize);
        await settings.setPreloadMusicWhileBrowsing(true);
        await settings.setPreloadMusicOpeningsWhileBrowsing(true);
      });
      network.update((online: true, wifi: true), wifiOnly: false);
      await show(
          tester,
          Column(children: [
            for (var i = 0; i < 4; i++)
              _row(_song(i), index: i, likelySearchResult: i == 0),
          ]),
          player: player);
      await tester.pump(const Duration(milliseconds: 320));
      expect(api.openingsAdmitted, [_song(0).videoId]);
      await tester.pump(dwell);
      expect(api.openingsAdmitted,
          [for (var i = 0; i < count; i++) _song(i).videoId]);
    });
  }

  testWidgets('a settled viewport can prepare deeper visible rows',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: 192,
            child: ListView.builder(
              controller: scroll,
              itemExtent: 64,
              itemCount: 100,
              itemBuilder: (_, index) => _row(_song(index), index: index),
            ),
          ),
        ));
    await tester.pump(const Duration(milliseconds: 650));
    scroll.jumpTo(64 * 12);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(api.requested, isEmpty);
    await tester.pump(dwell);
    expect(api.completed, [_song(12).videoId, _song(13).videoId]);
    await tester.pump(dwell);
    expect(api.requested, hasLength(2));
  });

  testWidgets('sustained explicit focus takes the one-row budget',
      (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await tester.runAsync(() => settings.setMusicQueuePrefetchCount(1));
    await show(
        tester,
        Column(children: [
          _row(_song(0)),
          _row(_song(1), index: 1),
          _row(_song(2), index: 2, focus: focus),
        ]));
    await tester.pump(const Duration(milliseconds: 650));
    focus.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(api.requested, isEmpty);
    await tester.pump(dwell);
    expect(api.completed, [_song(2).videoId]);
    expect(focus.hasPrimaryFocus, isTrue);
  });

  testWidgets('focus changes can reprioritize the remaining allowance',
      (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    api.hold = Completer<void>();
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Column(children: [
          _row(_song(0)),
          _row(_song(1), index: 1),
          _row(_song(2), index: 2, focus: focus),
        ]));
    await tester.pump(dwell);
    expect(api.requested, [_song(0).videoId]);
    focus.requestFocus();
    await tester.pump();
    api.hold!.complete();
    await tester.pump();
    expect(api.completed, [_song(0).videoId]);
    await tester.pump(dwell);
    expect(api.completed, [_song(0).videoId, _song(2).videoId]);
  });

  testWidgets('skipped details leave room for other visible rows',
      (tester) async {
    api.skipped.addAll([_song(0).videoId, _song(1).videoId]);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        Column(children: [
          for (var i = 0; i < 5; i++) _row(_song(i), index: i),
        ]));
    await tester.pump(dwell);
    expect(api.completed, [_song(2).videoId, _song(3).videoId]);
    await tester.pump(dwell);
    expect(api.requested, hasLength(2));
  });

  testWidgets('only candidates with remaining allowance validate their source',
      (tester) async {
    final checked = <int>[];
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await tester.runAsync(() => settings.setMusicQueuePrefetchCount(1));
    Widget list() => Column(children: [
          for (var i = 0; i < 6; i++)
            _row(_song(i), index: i, isCurrent: () {
              checked.add(i);
              return i != 0;
            }),
        ]);
    await show(tester, list());
    await tester.pump(const Duration(milliseconds: 500));
    await show(tester, list());
    expect(checked, isEmpty);
    await tester.pump(dwell);
    expect(api.completed, [_song(1).videoId]);
    expect(checked.toSet(), {0, 1});
    expect(checked.where((row) => row == 0), hasLength(1));
  });

  testWidgets('a vetoed source does not repeat its check at a settled view',
      (tester) async {
    var checks = 0;
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(
        tester,
        _row(_song(1), isCurrent: () {
          checks++;
          return false;
        }));
    for (var i = 0; i < 3; i++) {
      await tester.pump(dwell);
    }
    expect(checks, 1);
    expect(api.requested, isEmpty);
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

  testWidgets('a transient dialog makes queued candidates dwell again',
      (tester) async {
    api.hold = Completer<void>();
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(tester, Column(children: [_row(_song(1)), _row(_song(2))]));
    await tester.pump(dwell);
    expect(api.requested, [_song(1).videoId]);
    final context = tester.element(find.text('Song 1'));
    unawaited(showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('Dialog'))));
    await tester.pumpAndSettle();
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    api.hold!.complete();
    await tester.pump();
    expect(api.completed, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.requested, [_song(1).videoId]);
    await tester.pump(const Duration(milliseconds: 400));
    expect(api.completed, [_song(2).videoId]);
  });

  testWidgets('only an eligible matching selection can take a sent result',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    final song = _song(1);
    final occurrence = MusicSelectionOccurrence(
        source: 'browse', id: (song.videoId, 1), title: song.title!);
    api.hold = Completer<void>();
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    await show(tester, _row(song, occurrence: occurrence), player: player);
    await tester.pump(dwell);
    expect(api.handoff!(), isFalse);
    player.musicSelectionFeedback.value = MusicSelectionStatus(occurrence);
    expect(api.handoff!(), isTrue);
    network.value = MusicPrefetchAdmission.waitingForWifi;
    expect(api.handoff!(), isFalse);
    network.value = MusicPrefetchAdmission.allowed;
    player.musicSelectionFeedback.value = MusicSelectionStatus(
        MusicSelectionOccurrence(
            source: 'browse', id: (song.videoId, 2), title: song.title!));
    expect(api.handoff!(), isFalse);
    api.hold!.complete();
    await tester.pump();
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
          child: Column(children: [
            _row(_song(1), likelySearchResult: true),
            const SizedBox(height: 1200),
          ]),
        ));
    visibility.notifyNow();
    await tester.pump(const Duration(milliseconds: 250));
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
    await tester.pump(const Duration(milliseconds: 250));
    last.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 299));
    expect(api.requested, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(api.completed, [_song(12).videoId]);
    expect(last.hasPrimaryFocus, isTrue);
  });

  testWidgets('changing results cannot exceed six dispatches per minute',
      (tester) async {
    api.skipped.addAll([for (var i = 0; i < 3; i++) _song(i).videoId]);
    await tester.runAsync(() => settings.setPreloadMusicWhileBrowsing(true));
    for (var i = 0; i < 11; i++) {
      await show(tester, _row(_song(i)));
      await tester.pump(dwell);
    }
    expect(api.requested, [for (var i = 3; i < 9; i++) _song(i).videoId]);
  });
}
