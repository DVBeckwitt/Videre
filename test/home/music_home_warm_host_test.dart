import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_artwork_cache.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/views/components/music_home_warm_host.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/recommendations/candidate_sources.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/invidious_image.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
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

class _Player extends Cubit<PlayerState> implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  int prepared = 0;
  int released = 0;

  void openWatch() => emit(state.copyWith(
      isHidden: false,
      isMini: false,
      mediaEvent: const MediaEvent(state: MediaState.loading)));

  @override
  MusicPrefetchNetworkPolicy get musicPrefetchNetworkPolicy =>
      MusicPrefetchNetworkPolicy.instance;

  @override
  bool get isMusicPlaybackLoading => false;

  @override
  VoidCallback prepareDiscoveryPlayer() {
    prepared++;
    return () => released++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _ArtCache extends Fake
    implements MusicArtworkCache, cache.BaseCacheManager {
  final requests = <String>[];
  Completer<void>? blocked;
  @override
  cache.BaseCacheManager catalogManager(String profile) {
    expect(profile, db.profileId);
    return this;
  }

  @override
  Stream<cache.FileResponse> getFileStream(String url,
      {String? key,
      Map<String, String>? headers,
      bool withProgress = false}) async* {
    requests.add(url);
    expect(headers, invidiousImageHeaders(url, _server));
    expect(key, 'music-artwork:${invidiousImageCacheKey(url, _server)}');
    await blocked?.future;
  }
}

class _Catalog extends MusicCatalogService {
  final requests = <Completer<List<MusicTrack>>>[];
  final guards = <bool Function()>[];
  void Function(List<MusicTrack>)? publish;
  int Function(List<MusicTrack>)? slots;

  @override
  Future<List<MusicTrack>> getDiscoverySongs({
    String? artist,
    Set<String> excludeVideoIds = const {},
    bool includePlaybackWindow = false,
    int Function(List<MusicTrack>)? gridSlotsNeeded,
    bool Function()? isCurrent,
    void Function(InvidiousServiceError)? onInstanceFailure,
    void Function(List<MusicTrack>)? onPartialResults,
  }) {
    expect(artist, isNull);
    slots = gridSlotsNeeded;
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
  late VoidCallback navigate;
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
          {bool foreground = true,
          bool enabled = true,
          _Player? player,
          _ArtCache? cache,
          List<Future<void>>? initialFeeds}) =>
      tester.pumpWidget(MultiBlocProvider(
          providers: [
            if (cache != null)
              RepositoryProvider<MusicArtworkCache>.value(value: cache),
            BlocProvider<AppCubit>.value(value: app),
            BlocProvider<SettingsCubit>.value(value: settings),
            if (player != null) BlocProvider<PlayerCubit>.value(value: player),
          ],
          child: MusicHomeWarmHost(
              enabled: enabled,
              initialFeeds: initialFeeds,
              foreground: foreground,
              child: Builder(builder: (context) {
                seed = MusicHomeWarmHost.maybeOf(context);
                navigate =
                    () => MusicHomeWarmHost.prepareForNavigation(context);
                return const SizedBox.shrink();
              }))));

  Future<void> wait(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 3));

  for (final videoFirst in [true, false]) {
    testWidgets(
        'idle Discover waits for both initial feeds (video first: $videoFirst)',
        (tester) async {
      final videos = Completer<void>();
      final subs = Completer<void>();
      final feeds = [videos.future, subs.future];
      await mount(tester, initialFeeds: feeds);
      await wait(tester);
      expect(catalog.requests, isEmpty);
      (videoFirst ? videos : subs).complete();
      await wait(tester);
      expect(catalog.requests, isEmpty);
      (videoFirst ? subs : videos).complete();
      await tester.pump(Duration.zero);
      await tester.pump(Duration.zero);
      expect(catalog.requests, hasLength(1));
      final joined = seed!.takeDiscovery();
      catalog.requests.single.complete([_song]);
      await tester.pump(Duration.zero);
      expect(await joined, [_song]);
      expect(catalog.requests, hasLength(1));
    });
  }

  testWidgets(
      'opening Music bypasses pending video feeds and joins exactly once',
      (tester) async {
    final feeds = Completer<void>();
    await mount(tester, initialFeeds: [feeds.future]);
    navigate();
    expect(catalog.requests, hasLength(1));
    final joined = seed!.takeDiscovery();
    feeds.complete();
    await wait(tester);
    catalog.requests.single.complete([_song]);
    await tester.pump(Duration.zero);
    expect(await joined, [_song]);
    expect(catalog.requests, hasLength(1));
  });

  testWidgets('retired feeds never start a lookup for the new session',
      (tester) async {
    final first = Completer<void>();
    final current = Completer<void>();
    await mount(tester, initialFeeds: [first.future]);
    await mount(tester, initialFeeds: [current.future]);
    first.complete();
    await wait(tester);
    expect(catalog.requests, isEmpty);
    await mount(tester, initialFeeds: [current.future], foreground: false);
    current.complete();
    await wait(tester);
    expect(catalog.requests, isEmpty);
    await mount(tester, initialFeeds: [current.future]);
    await tester.pump(Duration.zero);
    expect(catalog.requests, hasLength(1));
    catalog.requests.single.complete([]);
    await tester.pump(Duration.zero);
  });

  testWidgets('an idle shelf prepares no player until Music navigation',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    await mount(tester, player: player);
    await wait(tester);
    expect(player.prepared, 0);
    navigate();
    navigate();
    expect(player.prepared, 1);
    final release = seed!.takeDiscoveryPlayer(player);
    expect(release, isNotNull);
    expect(seed!.takeDiscoveryPlayer(player), isNull);
    catalog.requests.single.complete([]);
    await wait(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(player.released, 0);
    release!();
    expect(player.released, 1);
  });

  testWidgets('abandoned Music navigation releases the unclaimed player',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    await mount(tester, player: player);
    network.suspend();
    navigate();
    expect(player.prepared, 0);
    network.update((online: true, wifi: true), wifiOnly: true);
    navigate();
    expect(player.prepared, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(player.released, 1);
    expect(seed!.takeDiscoveryPlayer(player), isNull);
    navigate();
    expect(player.prepared, 2);
    await mount(tester, player: player, foreground: false);
    expect(player.released, 2);
    expect(seed!.takeDiscoveryPlayer(player), isNull);
    for (final request in catalog.requests) {
      request.complete([]);
    }
    await tester.pump();
  });

  testWidgets('Music navigation starts one search before the next frame',
      (tester) async {
    await mount(tester);
    expect(catalog.requests, isEmpty);
    navigate();
    expect(catalog.requests, hasLength(1));
    navigate();
    await wait(tester);
    expect(catalog.requests, hasLength(1));
    final snapshots = <List<MusicTrack>>[];
    final songs = seed!.takeDiscovery(onPartialResults: snapshots.add);
    catalog.publish!([_song]);
    expect(snapshots.single, [_song]);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    expect(await songs, [_song]);
    expect(verified, isEmpty);
    navigate();
    await wait(tester);
    expect(catalog.requests, hasLength(1));
  });

  testWidgets('navigation rechecks permission before the host rebuilds',
      (tester) async {
    await mount(tester);
    network.update((online: true, wifi: false), wifiOnly: true);
    navigate();
    expect(catalog.requests, isEmpty);
    network.update((online: true, wifi: true), wifiOnly: true);
    final owner = Object();
    final request = Object();
    MusicStartupPriority.begin(owner, request);
    try {
      navigate();
      expect(catalog.requests, isEmpty);
    } finally {
      MusicStartupPriority.end(owner, request);
    }
    await tester.pump();
    await tester.runAsync(() => db.setMusicHistoryRecordingPaused(true));
    navigate();
    expect(catalog.requests, isEmpty);
    await tester.pump();
    expect(seed, isNull);
  });

  testWidgets('opening Music joins one warm request and reuses its proof',
      (tester) async {
    await mount(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(catalog.requests, isEmpty);
    await wait(tester);
    expect(catalog.requests, hasLength(1));
    navigate();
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

  List<MusicTrack> publicSongs(int count) => [
        _song,
        for (var i = 2; i <= count; i++)
          MusicTrack(
              videoId: 'warmsong${i.toString().padLeft(3, '0')}',
              title: 'Song $i',
              isListed: true),
      ];

  List<MusicTrack> songsWithArt() => [
        for (final song in publicSongs(14))
          MusicTrack(
              videoId: song.videoId,
              title: song.title,
              isListed: song.videoId != 'warmsong001',
              watchSource: song.videoId == 'warmsong002'
                  ? WatchVideoAccount.fromServer(_server)
                  : null,
              videoThumbnails: [
                ImageObject(
                    null,
                    'https://i.ytimg.com/vi/${song.videoId}/hqdefault.jpg',
                    480,
                    360),
                ImageObject(
                    null,
                    'https://i.ytimg.com/vi/${song.videoId}/mqdefault.jpg',
                    320,
                    180),
              ]),
      ];

  testWidgets(
      'preloads one visible grid of public pictures in the profile cache through the Music instance',
      (tester) async {
    final cache = _ArtCache();
    final songs = songsWithArt();
    await mount(tester, cache: cache);
    await wait(tester);
    catalog.publish!(songs.take(4).toList());
    await tester.pump();
    expect(cache.requests, hasLength(2));
    catalog.requests.single.complete(songs);
    await tester.pump();
    expect(cache.requests, [
      for (final song in songs.skip(2).take(9))
        'https://music.example/vi/${song.videoId}/hqdefault.jpg'
    ]);
    expect(await seed!.takeDiscovery(), songs);
  });

  for (final change in ['mobile', 'visit', 'background']) {
    testWidgets('stops queuing pictures on $change and never delays handoff',
        (tester) async {
      final cache = _ArtCache()..blocked = Completer<void>();
      final songs = songsWithArt();
      await mount(tester, cache: cache);
      await wait(tester);
      catalog.requests.single.complete(songs);
      await tester.pump();
      expect(cache.requests, hasLength(1));
      if (change == 'mobile') {
        network.update((online: true, wifi: false), wifiOnly: false);
      } else if (change == 'background') {
        await mount(tester, cache: cache, foreground: false);
      } else {
        expect(await seed!.takeDiscovery(), songs);
      }
      cache.blocked!.complete();
      await tester.pump();
      expect(cache.requests, hasLength(1));
    });
  }

  testWidgets('Wi-Fi warms one grid of eligible public songs as details arrive',
      (tester) async {
    await mount(tester);
    await wait(tester);
    final songs = publicSongs(12);
    final rows = [
      const MusicTrack(
          videoId: 'unlisted001', title: 'Hidden', isListed: false),
      MusicTrack(
          videoId: 'boundrow001',
          title: 'Bound',
          isListed: true,
          watchSource: WatchVideoAccount.fromServer(_server)),
      ...songs,
    ];
    catalog.publish!(rows.take(3).toList());
    await tester.pump();
    expect(verified, [_song.videoId]);
    expect(catalog.requests.single.isCompleted, isFalse);
    catalog.publish!(rows.take(5).toList());
    catalog.publish!(rows);
    await tester.pump();
    expect(verified, songs.take(9).map((song) => song.videoId));
    expect(catalog.slots!(songs.take(9).toList()), 0);
    catalog.requests.single.complete(rows);
    await tester.pump();
    expect(await seed!.takeDiscovery(), rows);
    expect(verified, hasLength(9));
  });

  testWidgets('a fresh cached shelf warms exactly its first nine on Wi-Fi',
      (tester) async {
    final rows = publicSongs(15);
    await tester.runAsync(() async {
      await MusicDiscoverCache.forProfile(db, db.profileId,
              source: _server,
              country: 'US',
              filters: MusicDiscoverCache.filterFingerprint(db),
              proxy: NetworkProxy.instance.config)
          .writeSongs(null, rows, isCurrent: () => true);
    });
    await mount(tester);
    await wait(tester);
    expect(catalog.requests, isEmpty);
    expect(verified, rows.take(9).map((song) => song.videoId));
    expect(await seed!.takeDiscovery(), isNull);
  });

  testWidgets('mobile prewarm retains the two-song limit when permitted',
      (tester) async {
    network.update((online: true, wifi: false), wifiOnly: false);
    await mount(tester);
    await wait(tester);
    final songs = publicSongs(9);
    catalog.requests.single.complete(songs);
    await tester.pump();
    expect(await seed!.takeDiscovery(), songs);
    expect(verified, songs.take(2).map((song) => song.videoId));
  });

  for (final reason in ['mobile data', 'paused history', 'selected playback']) {
    testWidgets('$reason cancels running and queued extra audio checks',
        (tester) async {
      final cancelled = <String>[];
      MusicRecommendationPlayability.installForTesting(db, primary: _server,
          preflight: (video, server, current) async {
        verified.add(video.videoId);
        if (verified.length <= 2) return true;
        final held = Completer<bool>();
        HttpRequestCancellation.current!.onCancel(() {
          cancelled.add(video.videoId);
          held.complete(false);
        });
        return held.future;
      });
      await mount(tester);
      await wait(tester);
      final songs = publicSongs(9);
      catalog.publish!(songs);
      await tester.pump();
      expect(verified, songs.take(4).map((song) => song.videoId));
      final owner = Object();
      final request = Object();
      try {
        switch (reason) {
          case 'mobile data':
            network.update((online: true, wifi: false), wifiOnly: false);
          case 'paused history':
            await tester
                .runAsync(() => db.setMusicHistoryRecordingPaused(true));
          case 'selected playback':
            MusicStartupPriority.begin(owner, request);
        }
        await tester.pump();
        expect(cancelled, unorderedEquals(verified.skip(2)));
        expect(verified, hasLength(4));
        catalog.requests.single.complete(songs);
        await tester.pump();
        if (reason == 'mobile data') {
          expect(await seed!.takeDiscovery(), songs);
        } else {
          expect(catalog.guards.single(), isFalse);
          expect(seed?.takeDiscovery(), isNull);
        }
      } finally {
        MusicStartupPriority.end(owner, request);
      }
    });
  }

  testWidgets(
      'handoff stops queued warm checks and shares the two running ones',
      (tester) async {
    final held = Completer<bool>();
    MusicRecommendationPlayability.installForTesting(db, primary: _server,
        preflight: (video, server, current) {
      verified.add(video.videoId);
      return held.future;
    });
    await mount(tester);
    await wait(tester);
    final songs = publicSongs(9);
    catalog.publish!(songs);
    await tester.pump();
    expect(verified, songs.take(2).map((song) => song.videoId));
    final snapshots = <List<MusicTrack>>[];
    final pending = seed!.takeDiscovery(onPartialResults: snapshots.add);
    expect(snapshots.single, songs);
    expect(catalog.slots!(songs), 0);
    catalog.requests.single.complete(songs);
    await tester.pump();
    expect(await pending, songs);
    held.complete(true);
    await tester.pump();
    expect(verified, hasLength(2));
  });

  testWidgets('a partial opening can be joined without a duplicate check',
      (tester) async {
    final held = Completer<bool>();
    final proof = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: (video, server, current) {
      verified.add(video.videoId);
      return held.future;
    });
    await mount(tester);
    await wait(tester);
    catalog.publish!([_song]);
    await tester.pump();
    expect(verified, [_song.videoId]);
    final checks = <Future<List<MusicTrack>>>[];
    final pending = seed!.takeDiscovery(onPartialResults: (rows) {
      expect(HttpRequestCancellation.current, isNull);
      checks.add(proof.filter(rows, toVideo: (song) => song.toVideo()));
    });
    expect(catalog.slots!([_song]), 8,
        reason: 'a pending song is already visible');
    await tester.pump();
    expect(checks, hasLength(1));
    held.complete(true);
    await tester.pump();
    expect(await checks.single, [_song]);
    expect(verified, [_song.videoId]);
    expect(catalog.slots!([_song]), 8);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    expect(await pending, [_song]);
  });

  testWidgets('losing Wi-Fi cancels each active speculative opening',
      (tester) async {
    final held = Completer<bool>();
    final proof = MusicRecommendationPlayability.installForTesting(db,
        primary: _server, preflight: (video, server, current) {
      verified.add(video.videoId);
      HttpRequestCancellation.current!.onCancel(() => held.complete(false));
      return held.future;
    });
    await mount(tester);
    await wait(tester);
    catalog.publish!([_song]);
    await tester.pump();
    expect(verified, [_song.videoId]);
    network.update((online: true, wifi: false), wifiOnly: true);
    await tester.pump();
    expect(held.isCompleted, isTrue);
    expect(proof.isKnownUnplayable(_song.toVideo()), isFalse);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    expect(seed!.takeDiscovery(), isNull);
  });

  testWidgets('opening Watch cancels an idle Music read during rebuild',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    final stopped = <String>[];
    MusicRecommendationPlayability.installForTesting(db, primary: _server,
        preflight: (video, server, current) async {
      verified.add(video.videoId);
      final request = HttpRequestCancellation.current!;
      final source = StreamController<bool>(sync: true);
      request.onCancel(() => unawaited(source.close()));
      final result = StreamController<bool>();
      final release = request.onCancel(() {
        result.addError(const HttpRequestCancelled());
        unawaited(result.close());
      });
      source.stream.listen(result.add, onDone: () {
        release();
        stopped.add(video.videoId);
        unawaited(result.close());
      });
      await result.stream.drain<void>();
      return null;
    });
    await mount(tester, player: player);
    await wait(tester);
    catalog.publish!(publicSongs(4));
    await tester.pump();
    expect(verified, isNotEmpty);
    expect(stopped, isEmpty);

    player.openWatch();
    // Deliver the player's Cubit stream event, then build the updated host.
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(stopped, unorderedEquals(verified));
    expect(catalog.guards.single(), isFalse);
    expect(seed!.takeDiscovery(), isNull);
    catalog.requests.single.complete([]);
    await tester.pump();
  });

  testWidgets('idle restarts share the allowance for one grid', (tester) async {
    await mount(tester);
    await wait(tester);
    final songs = publicSongs(12);
    catalog.publish!(songs.take(2).toList());
    await tester.pump();
    expect(verified, [_song.videoId, 'warmsong002']);
    network.update((online: true, wifi: false), wifiOnly: true);
    await tester.pump();
    catalog.requests.single.complete([]);
    network.update((online: true, wifi: true), wifiOnly: true);
    await tester.pump();
    await wait(tester);
    expect(catalog.requests, hasLength(2));
    catalog.publish!(songs.reversed.toList());
    catalog.requests.last.complete(songs);
    await tester.pump();
    expect(await seed!.takeDiscovery(), songs);
    expect(verified.toSet(), hasLength(9));
    expect(verified, hasLength(9));
  });

  testWidgets('a progressing grid can finish past the first deadline',
      (tester) async {
    await mount(tester);
    await wait(tester);
    final songs = publicSongs(9);
    catalog.publish!(songs.take(4).toList());
    await tester.pump(const Duration(seconds: 15));
    expect(catalog.guards.single(), isTrue);
    catalog.requests.single.complete(songs);
    await tester.pump();
    expect(verified, songs.map((song) => song.videoId));
    expect(await seed!.takeDiscovery(), songs);
  });

  testWidgets('an incomplete idle search expires without publishing a catalog',
      (tester) async {
    await mount(tester);
    await wait(tester);
    catalog.publish!([_song]);
    await tester.pump();
    expect(verified, [_song.videoId]);
    await tester.pump(const Duration(seconds: 15));
    expect(catalog.guards.single(), isFalse);
    final snapshots = <List<MusicTrack>>[];
    expect(await seed!.takeDiscovery(onPartialResults: snapshots.add), isNull);
    catalog.publish!([_song]);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    expect(snapshots, isEmpty);
  });

  for (final delay in [Duration.zero, const Duration(seconds: 16)]) {
    testWidgets('incomplete discovery replays eligible previews after $delay',
        (tester) async {
      await mount(tester);
      await wait(tester);
      catalog.publish!([_song]);
      catalog.requests.single.completeError(MusicDiscoveryIncomplete());
      await tester.pump();
      await tester.pump(delay);
      final snapshots = <List<MusicTrack>>[];
      final pending = seed!.takeDiscovery(onPartialResults: snapshots.add);
      if (delay == Duration.zero) {
        await expectLater(pending, throwsA(isA<MusicDiscoveryIncomplete>()));
        expect(snapshots.single, [_song]);
      } else {
        expect(await pending, isNull);
        expect(snapshots, isEmpty);
      }
      expect(catalog.requests, hasLength(1));
    });
  }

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
    List<MusicTrack>? delivered;
    unawaited(pending!.then((songs) => delivered = songs));
    await tester.pump();
    expect(delivered, [_song], reason: 'a slow opening cannot block handoff');
    held.complete(true);
    await tester.pump();
    expect(await pending, [_song]);
  });

  testWidgets('a visible reader can finish the search past the idle deadline',
      (tester) async {
    await mount(tester);
    await wait(tester);
    final snapshots = <List<MusicTrack>>[];
    final pending = seed!
        .takeDiscovery(isCurrent: () => true, onPartialResults: snapshots.add);
    await tester.pump(const Duration(seconds: 15));
    expect(catalog.guards.single(), isTrue);
    catalog.publish!([_song]);
    expect(snapshots.single, [_song]);
    catalog.requests.single.complete([_song]);
    await tester.pump();
    expect(await pending, [_song]);
    expect(catalog.requests, hasLength(1));
    expect(verified, isEmpty, reason: 'the visible page owns verification');
  });

  for (final current in [false, true]) {
    testWidgets('a joined search is bounded when current is $current',
        (tester) async {
      await mount(tester);
      await wait(tester);
      var active = true;
      final snapshots = <List<MusicTrack>>[];
      final pending = seed!.takeDiscovery(
          isCurrent: () => active, onPartialResults: snapshots.add);
      active = current;
      await tester.pump(const Duration(seconds: 15));
      expect(catalog.guards.single(), current);
      if (current) await tester.pump(const Duration(seconds: 15));
      expect(catalog.guards.single(), isFalse);
      catalog.publish!([_song]);
      catalog.requests.single.complete([_song]);
      await tester.pump();
      expect(await pending, isNull);
      expect(snapshots, isEmpty);
      expect(verified, isEmpty);
    });
  }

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

  testWidgets('a joined local timeout retains its recovery and remaining delay',
      (tester) async {
    await mount(tester);
    await wait(tester);
    catalog.requests.single
        .completeError(MusicDiscoveryBackoff(const Duration(seconds: 10)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await expectLater(
        seed!.takeDiscovery(),
        throwsA(isA<MusicDiscoveryBackoff>().having((error) => error.retryAfter,
            'remaining pause', const Duration(seconds: 7))));
    expect(catalog.requests, hasLength(1));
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
    navigate();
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
    navigate();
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
