import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/views/components/music_home_warm_host.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/recommendations/candidate_sources.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

const _server = Server(url: 'https://music.example', inUse: true);
const _song = MusicTrack(
    videoId: 'warmsong001',
    title: 'Warm song',
    artists: ['Artist'],
    isListed: true,
    durationSeconds: 150);

class _Catalog extends MusicCatalogService {
  final requests = <Completer<List<MusicTrack>>>[];
  final guards = <bool Function()>[];
  void Function(List<MusicTrack>)? publish;

  @override
  Future<List<MusicTrack>> getDiscoverySongs({
    String? artist,
    Set<String> excludeVideoIds = const {},
    bool includePlaybackWindow = false,
    bool Function()? isCurrent,
    void Function(InvidiousServiceError)? onInstanceFailure,
    void Function(List<MusicTrack>)? onPartialResults,
  }) {
    expect(artist, isNull);
    publish = Zone.current.bindUnaryCallback(onPartialResults!);
    guards.add(isCurrent!);
    final pending = Completer<List<MusicTrack>>();
    requests.add(pending);
    return pending.future;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final network = MusicPrefetchNetworkPolicy.instance;
  late _Catalog catalog;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late MusicHomeSeed? seed;
  late List<String> verified;
  const bridge = MethodChannel('videre/recommendations');
  var rankings = 0;

  setUp(() async {
    final previous = service;
    final previousCatalog = musicCatalogService;
    final lifecycle = binding.lifecycleState;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    network.update((online: true, wifi: true), wifiOnly: true);
    db = await SembastSqfDb.createInMemory();
    service = Service();
    musicCatalogService = catalog = _Catalog();
    await db.upsertServer(_server);
    app = TestAppCubit(AppState(0, _server, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    app.setServer(_server);
    settings = TestSettingsCubit(SettingsState.init(), app);
    verified = [];
    MusicRecommendationPlayability.installForTesting(db, primary: _server,
        preflight: (video, server, current) async {
      verified.add(video.videoId);
      return current();
    });
    rankings = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge,
        (call) async {
      rankings++;
      return {
        'ranked': [
          for (final row in (call.arguments as Map)['candidates'] as List)
            {'id': row['id'], 'score': 1.0, 'reason': 'Fixture'}
        ]
      };
    });
    addTearDown(() async {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge, null);
      network.suspend();
      binding.handleAppLifecycleStateChanged(
          lifecycle ?? AppLifecycleState.resumed);
      RecommendationService.forProfile(db, db.profileId).dispose();
      await settings.close();
      await app.close();
      await db.close();
      service = previous;
      musicCatalogService = previousCatalog;
    });
  });

  Future<void> mount(WidgetTester tester,
          {bool foreground = true, bool enabled = true}) =>
      tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AppCubit>.value(value: app),
            BlocProvider<SettingsCubit>.value(value: settings),
          ],
          child: MusicHomeWarmHost(
              enabled: enabled,
              foreground: foreground,
              child: Builder(builder: (context) {
                seed = MusicHomeWarmHost.maybeOf(context);
                return const SizedBox.shrink();
              }))));

  Future<void> wait(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 3));

  testWidgets('opening Music joins one warm request and reuses its proof',
      (tester) async {
    await mount(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(catalog.requests, isEmpty);
    await wait(tester);
    expect(catalog.requests, hasLength(1));
    seed!.visit();
    final songs = seed!.takeDiscovery();
    expect(songs, isNotNull);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    expect(await songs, [_song]);
    expect(verified, [_song.videoId]);
    expect(seed!.takeDiscovery(), isNull);
    await mount(tester);
    await wait(tester);
    expect(catalog.requests, hasLength(1));
  });

  testWidgets('opening Music replays and streams metadata while warming',
      (tester) async {
    await mount(tester);
    await wait(tester);
    const later =
        MusicTrack(videoId: 'warmsong002', title: 'Later', isListed: true);
    final snapshots = <List<MusicTrack>>[];
    catalog.publish!([_song]);
    expect(verified, isEmpty);
    final pending = seed!.takeDiscovery(onPartialResults: (rows) {
      expect(HttpRequestCancellation.current, isNull);
      snapshots.add(rows);
    });
    expect(snapshots.single, [_song]);
    catalog.publish!([_song, later]);
    expect(snapshots.last, [_song, later]);
    expect(catalog.requests.single.isCompleted, isFalse);
    catalog.requests.single.complete([_song, later]);
    await tester.pump();
    expect(await pending, [_song, later]);
    expect(verified, isEmpty,
        reason: 'the visible page now verifies the songs');
    catalog.publish!([_song]);
    expect(snapshots, hasLength(2));
  });

  testWidgets('joining during proof gets the entire catalog immediately',
      (tester) async {
    final held = Completer<bool>();
    MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: (video, server, current) => held.future);
    await mount(tester);
    await wait(tester);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    final snapshots = <List<MusicTrack>>[];
    final pending = seed!.takeDiscovery(onPartialResults: snapshots.add);
    expect(snapshots.single, [_song]);
    held.complete(true);
    await tester.pump();
    expect(await pending, [_song]);
  });

  testWidgets(
      'only starts when the tab, foreground, network and player permit it',
      (tester) async {
    await mount(tester, enabled: false);
    await wait(tester);
    expect(seed, isNull);
    await mount(tester, foreground: false);
    await wait(tester);
    network.update((online: true, wifi: false), wifiOnly: true);
    await mount(tester);
    await wait(tester);
    final owner = Object();
    final request = Object();
    MusicStartupPriority.begin(owner, request);
    network.update((online: true, wifi: true), wifiOnly: true);
    await tester.pump();
    await wait(tester);
    expect(catalog.requests, isEmpty);
    MusicStartupPriority.end(owner, request);
    // Priority release happens in a microtask before the next idle frame.
    await tester.pumpAndSettle();
    expect(MusicStartupPriority.active.value, isFalse);
    await wait(tester);
    expect(catalog.requests, hasLength(1));
    final pending = seed!.takeDiscovery();
    await mount(tester, foreground: false);
    expect(catalog.guards.single(), isFalse);
    catalog.requests.single.complete([_song]);
    expect(await pending, isNull);
    expect(verified, isEmpty);
  });

  testWidgets('a visit before the idle window cancels the optional lookup',
      (tester) async {
    await mount(tester);
    expect(seed!.takeDiscovery(), isNull);
    await wait(tester);
    expect(catalog.requests, isEmpty);
  });

  testWidgets('an interrupted warm request can restart after Wi-Fi returns',
      (tester) async {
    await mount(tester);
    await wait(tester);
    network.update((online: true, wifi: false), wifiOnly: true);
    await tester.pump();
    expect(catalog.guards.single(), isFalse);
    network.update((online: true, wifi: true), wifiOnly: true);
    await tester.pump();
    await wait(tester);
    expect(catalog.requests, hasLength(2));
    catalog.requests.first.complete([]);
    catalog.requests.last.complete([_song]);
    await tester.pump();
    expect(await seed!.takeDiscovery(), [_song]);
    expect(verified, [_song.videoId]);
  });

  for (final seconds in [20, 80]) {
    testWidgets(
        'a warm refusal ages for $seconds seconds before the first visit',
        (tester) async {
      await mount(tester);
      await wait(tester);
      catalog.requests.single.completeError(InvidiousServiceError('Wait',
          statusCode: 429, retryAfter: const Duration(minutes: 1)));
      await tester.pump();
      await tester.pump(Duration(seconds: seconds));
      final handoff = seed!.takeDiscovery();
      if (seconds >= 60) {
        expect(await handoff, isNull);
      } else {
        await expectLater(
            handoff,
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', 429)
                .having((error) => error.retryAfter, 'remaining cooldown',
                    Duration(seconds: 60 - seconds))));
      }
      expect(catalog.requests, hasLength(1));
    });
  }

  testWidgets('cooldowns are respected even when the network is available',
      (tester) async {
    service.rememberMusicMediaCooldown(_server, const Duration(minutes: 1));
    await mount(tester);
    await wait(tester);
    expect(catalog.requests, isEmpty);
  });

  testWidgets(
      'the visible tab receives a warm instance refusal without retrying',
      (tester) async {
    await mount(tester);
    await wait(tester);
    final error = InvidiousServiceError('Wait', statusCode: 429);
    catalog.requests.single.completeError(error);
    await tester.pump();
    seed!.visit();
    await expectLater(seed!.takeDiscovery(), throwsA(same(error)));
    expect(catalog.requests, hasLength(1));
  });

  testWidgets('does not send saved interests or search past a fresh shelf',
      (tester) async {
    final engine = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => engine.setInterests(RecommendationDomain.music,
        explicitInterests: ['Artist']));
    await mount(tester);
    await wait(tester);
    expect(catalog.requests, isEmpty);
    await tester.runAsync(() async {
      await engine
          .setInterests(RecommendationDomain.music, explicitInterests: []);
      await MusicDiscoverCache.forProfile(db, db.profileId,
              source: _server,
              country: 'US',
              filters: MusicDiscoverCache.filterFingerprint(db),
              proxy: NetworkProxy.instance.config)
          .writeSongs(null, [_song], isCurrent: () => true);
    });
    await mount(tester);
    await wait(tester);
    expect(catalog.requests, isEmpty);
    expect(verified, [_song.videoId]);
  });

  testWidgets('paused history disables preloading even before the first visit',
      (tester) async {
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(true));
    await mount(tester);
    await wait(tester);
    expect(seed, isNull);
    expect(catalog.requests, isEmpty);
  });

  testWidgets(
      'an offline local ranking is ready before the first visit and reused',
      (tester) async {
    network.suspend();
    await tester.runAsync(() => db.recordPlaybackHistory(
        PlaybackHistoryOrigin.music,
        HistoryVideoCache('listenagain', 'Listened song', 'Artist', '',
            musicMetadata:
                const MusicMetadata(title: 'Listened song', artist: 'Artist'))
          ..created = DateTime.utc(2026, 1, 2)));
    await mount(tester);
    await wait(tester);
    expect(rankings, 1);
    final tracks = RecommendationCandidates(db).localMusic();
    expect((await seed!.rank(tracks, const {})).items.single.item.videoId,
        'listenagain');
    expect(rankings, 1);
    expect(catalog.requests, isEmpty);
  });
}
