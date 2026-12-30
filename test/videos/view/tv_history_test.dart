import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/views/screens/music_history.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/models/named_music_queue.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/states/video_in_list.dart';
import 'package:clipious/videos/states/history.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:clipious/videos/views/components/history_video.dart';
import 'package:clipious/videos/views/components/history.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';
import 'package:clipious/videos/views/tv/screens/history.dart';
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';

import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout()));

  @override
  void initState() {}

  @override
  void onReady() {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }
}

class _HistoryService extends Service {
  @override
  Future<void> syncHistory() async {}

  final serverPages = <int, List<String>>{};
  final historyRequests = <int>[];
  final localRequests = <(int, int)>[];
  final metadataRequests = <String>[];
  final failingPages = <int>{};
  final failingVideos = <String>{};
  final removedVideos = <String>[];
  int clearCalls = 0;
  Future<List<String>> Function(int page)? historyResponse;
  Future<Video> Function(String videoId)? metadataResponse;

  @override
  Future<void> clearUserHistory() async {
    clearCalls++;
    serverPages.clear();
  }

  @override
  Future<void> deleteFromUserHistory(String videoId) async {
    removedVideos.add(videoId);
    for (final page in serverPages.values) {
      page.remove(videoId);
    }
  }

  @override
  Future<List<String>> getUserHistory(int page, int maxResults) async {
    historyRequests.add(page);
    if (failingPages.contains(page)) throw StateError('History unavailable');
    return await historyResponse?.call(page) ?? serverPages[page] ?? [];
  }

  @override
  Future<List<String>> getPlaybackHistoryPage(
      PlaybackHistoryOrigin origin, int page, int maxResults) {
    localRequests.add((page, maxResults));
    return super.getPlaybackHistoryPage(origin, page, maxResults);
  }

  @override
  Future<List<String>> getServerHistoryPage(
          Server account, int page, int maxResults) =>
      getUserHistory(page, maxResults);

  @override
  Future<Video> getServerHistoryVideo(String videoId, Server account) =>
      getVideo(videoId, serverOverride: account);

  @override
  Future<void> deleteServerHistory(Server expected, {String? videoId}) =>
      videoId == null ? clearUserHistory() : deleteFromUserHistory(videoId);

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      VideoLoadObserver? loadObserver,
      void Function(BackendPlayback request)? onBackendRequest}) async {
    metadataRequests.add(videoId);
    if (failingVideos.contains(videoId)) throw StateError('Video unavailable');
    return await metadataResponse?.call(videoId) ??
        Video(
            videoId: videoId,
            title: 'Video $videoId',
            author: 'A channel',
            lengthSeconds: 100);
  }
}

class _CacheManager implements cache.BaseCacheManager {
  @override
  Stream<cache.FileResponse> getFileStream(String url,
      {String? key,
      Map<String, String>? headers,
      bool withProgress = false}) async* {
    yield cache.FileInfo(const LocalFileSystem().file('assets/icon.png'),
        cache.FileSource.Cache, DateTime.utc(2100), url);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends Cubit<PlayerState>
    with TestMusicRowSelection
    implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  final calls = <({List<Video> videos, bool? audio, Duration? startAt})>[];
  bool failPlayback = false;
  final offline = <({String id, bool music})>[];
  final instanceRequests = <String>[];
  final instancePlays = <({String id, Server choice, bool audio})>[];
  List<Server> instanceChoices = const [];

  @override
  bool canPlayVideoOnInstance(Video video) => video.canRoutePublicly;

  @override
  int get playbackInstanceChoiceGeneration => 0;

  @override
  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) async {
    instanceRequests.add(video.videoId);
    return instanceChoices;
  }

  @override
  Future<void> playVideoOnInstance(Video video, Server choice,
      {required int expectedGeneration,
      bool audio = false,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() == false) return;
    instancePlays.add((id: video.videoId, choice: choice, audio: audio));
  }

  @override
  Future<void> playOfflineVideos(List<DownloadedVideo> videos,
      {int startIndex = 0,
      bool fromMusic = false,
      bool songTap = false}) async {
    offline.add((id: videos[startIndex].videoId, music: fromMusic));
  }

  @override
  Future<void> playMusicResultSong(Video song,
      {Duration? startAt,
      String? queueTitle,
      MusicCardOrigin? cardOrigin,
      bool Function()? isCurrent}) async {
    if (isCurrent?.call() == false) return;
    await playVideo([song],
        audio: true,
        startAt: startAt,
        queueTitle: queueTitle,
        fromMusic: true,
        songTap: true);
  }

  @override
  Future<void> playVideo(List<Video> videos,
      {bool? audio,
      Duration? startAt,
      bool? playing,
      int? startIndex,
      String? queueTitle,
      PlaylistReference? recommendationSource,
      bool fromMusic = false,
      bool songTap = false,
      bool collectionDetail = false}) async {
    if (failPlayback) throw StateError('Playback unavailable');
    calls.add((videos: videos, audio: audio, startAt: startAt));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HeldHistoryPlayer extends TestPlayerCubit {
  _HeldHistoryPlayer(SettingsCubit settings)
      : super(PlayerState.init(null), settings);
  final ready = Completer<void>();
  final selected = <String>[];
  String? committed;
  @override
  bool get ownsAudioDecoder => true;

  Future<void> _hold(String id, {bool Function()? current}) async {
    expect(ownsOriginatingMusicSelection, isTrue);
    selected.add(id);
    await ready.future;
    if (ownsOriginatingMusicSelection && current?.call() != false) {
      committed = id;
    }
  }

  @override
  Future<void> playMusicResultSong(Video song,
      {Duration? startAt,
      String? queueTitle,
      MusicCardOrigin? cardOrigin,
      bool Function()? isCurrent}) {
    expect(startAt, Duration.zero);
    expect(queueTitle, 'History');
    return _hold(song.videoId, current: isCurrent);
  }

  List<String>? collection;
  int? selectedIndex;
  @override
  Future<void> playMusicCollectionQueue(List<Video> tracks,
      {required String queueTitle,
      int? startIndex,
      bool shuffle = false,
      bool songTap = false,
      bool collectionDetail = false,
      bool Function()? isCurrent,
      List<PlaylistReference?>? recommendationSources}) {
    collection = tracks.map((track) => track.videoId).toList();
    selectedIndex = startIndex;
    return _hold(tracks[startIndex!].videoId, current: isCurrent);
  }

  @override
  Future<void> playOfflineVideos(List<DownloadedVideo> videos,
      {int startIndex = 0, bool fromMusic = false, bool songTap = false}) {
    expect(fromMusic, isTrue);
    expect(startIndex, 0);
    expect(videos.single.accountId, 'history-owner');
    return _hold(videos.single.videoId);
  }
}

class _Router extends AppRouter {
  _Router() : super(hasServer: true);

  final pushed = <PageRouteInfo>[];

  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) {
    pushed.add(route);
    return Future<T?>.value();
  }
}

// Capture the TV player route without starting a native decoder in this test.
class _Navigator extends Navigator {
  const _Navigator({super.key, required super.onGenerateRoute});

  @override
  NavigatorState createState() => _NavigatorState();
}

class _NavigatorState extends NavigatorState {
  final pushed = <Route<dynamic>>[];
  bool failPlayback = false;
  bool showDialogs = false;

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (showDialogs && route is DialogRoute<T>) return super.push(route);
    if (failPlayback) {
      return Future<T?>.error(StateError('Playback unavailable'));
    }
    pushed.add(route);
    return Completer<T?>().future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CachedNetworkImageProvider.defaultCacheManager = _CacheManager();
  late Service originalService;
  late _HistoryService history;
  late _App app;

  setUp(() async {
    originalService = service;
    service = history = _HistoryService();
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    app = _App();
  });

  tearDown(() async {
    await app.close();
    await db.close();
    service = originalService;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  Future<void> seed(String id,
      {double progress = 0, DateTime? watchedAt, String? title}) async {
    final cached = HistoryVideoCache(
        id, title ?? 'Video $id', 'A channel', 'https://instance.example/image',
        lengthSeconds: 100);
    if (watchedAt != null) cached.created = watchedAt;
    await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, cached);
    if (progress > 0) {
      await db.saveProgress(Progress.named(videoId: id, progress: progress));
    }
  }

  Future<void> mount(WidgetTester tester,
      {Future<void> Function(BuildContext, Video)? onOpenVideo,
      Size viewport = const Size(1280, 720)}) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: TvHistoryScreen(onOpenVideo: onOpenVideo),
      ),
    ));
    await settle(tester);
  }

  Future<void> selectControl(WidgetTester tester, String key) async {
    final button = find.byKey(ValueKey(key));
    final align =
        find.descendant(of: button, matching: find.byType(Align)).first;
    Focus.of(tester.element(align)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
  }

  Finder card(String id) => find.byWidgetPredicate(
      (widget) => widget is TvVideoItem && widget.video.videoId == id);

  BuildContext cardContext(WidgetTester tester, String id) =>
      tester.element(find
          .descendant(of: card(id), matching: find.byType(GestureDetector))
          .first);

  Future<void> focusCard(WidgetTester tester, String id) async {
    Focus.of(cardContext(tester, id)).requestFocus();
    await tester.pump();
  }

  for (final tv in [false, true]) {
    for (final chooseDevice in [false, true]) {
      testWidgets(
          '${tv ? "TV" : "phone"} account grant refreshes history, explicit device source: $chooseDevice',
          (tester) async {
        const keyOnly = Server(
            url: 'https://invidious.nerdvpn.de',
            id: 'managed-key-account',
            inUse: true);
        await tester.runAsync(() async {
          await db.upsertServer(keyOnly);
          await seed('local');
        });
        app.setServer(keyOnly);
        history.serverPages[1] = ['remote'];
        if (tv) {
          await mount(tester);
        } else {
          await tester.pumpWidget(BlocProvider<AppCubit>.value(
              value: app,
              child: const MaterialApp(
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  home: Scaffold(body: HistoryView()))));
          await settle(tester);
        }
        expect(find.text('Video local'), findsOneWidget);
        expect(history.historyRequests, isEmpty);
        if (chooseDevice) {
          if (tv) {
            await selectControl(tester, 'tv-history-device');
          } else {
            await tester.tap(find.byKey(const ValueKey('history-source')));
            await settle(tester);
            await tester.tap(find
                .text(HistorySource.device.label(AppLocalizations.of(
                    tester.element(find.byType(HistoryView)))!))
                .last);
            await settle(tester);
          }
        }
        final granted = keyOnly.copyWith(authToken: 'fixture-account-grant');
        await tester.runAsync(() => db.upsertServer(granted));
        app.setServer(granted);
        await settle(tester);
        expect(find.text(chooseDevice ? 'Video local' : 'Video remote'),
            findsOneWidget);
        expect(history.historyRequests, chooseDevice ? isEmpty : [1]);
        expect(history.metadataRequests, chooseDevice ? isEmpty : ['remote']);
        expect(db.getLocalHistory().map((row) => row.videoId), ['local']);
      });
    }
  }

  testWidgets('an empty phone history can refresh after a new play',
      (tester) async {
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: HistoryView()),
      ),
    ));
    await settle(tester);
    await tester.runAsync(() => seed('first'));
    await tester.tap(find.byTooltip('Refresh'));
    await settle(tester);
    expect(find.byKey(const ValueKey('first')), findsOneWidget);
  });

  Future<void> mountPhoneServerHistory(WidgetTester tester,
      {Future<void> Function()? beforeOpen}) async {
    const server = Server(
        url: 'https://instance.example', authToken: 'test-token', inUse: true);
    await tester.runAsync(() => db.upsertServer(server));
    app.setServer(server);
    await beforeOpen?.call();
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: HistoryView()),
      ),
    ));
    await settle(tester);
  }

  testWidgets('phone History offers an instance only for a stored public video',
      (tester) async {
    const server = Server(
        url: 'https://instance.example', authToken: 'test-token', inUse: true);
    const public = Video(videoId: 'public00001', isListed: true);
    final rows = [
      (public, false),
      (const Video(videoId: 'unknown0001'), false),
      (
        WatchVideoSelection.bind(
            const Video(videoId: 'bound000001', isListed: true), server),
        false,
      ),
      (const Video(videoId: 'offline0001', isListed: true), true),
    ];
    await tester.runAsync(() async {
      await db.upsertServer(server);
      for (final (video, downloaded) in rows) {
        final cached = HistoryVideoCache(video.videoId, video.videoId, null, '',
            playedFromDownload: downloaded, downloadAccountId: server.accountId)
          ..rememberPlaybackSource(video, profileId: db.profileId);
        await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, cached);
      }
    });
    final player = _Player();
    addTearDown(player.close);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: HistoryView()),
      ),
    ));
    await settle(tester);

    final instanceAction = find.byTooltip('Play on another instance…');
    for (final (video, _) in rows) {
      final row = find.byKey(ValueKey(video.videoId));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: instanceAction),
          video == public ? findsOneWidget : findsNothing);
    }
    await tester.tap(instanceAction);
    await settle(tester);
    expect(player.instanceRequests, [public.videoId]);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester);

    await tester.longPress(find.byKey(ValueKey(public.videoId)));
    await settle(tester);
    expect(find.widgetWithText(TextButton, 'Delete'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester);

    history.serverPages[1] = [public.videoId];
    app.setServer(server);
    await settle(tester);
    expect(find.byKey(ValueKey(public.videoId)), findsOneWidget);
    expect(instanceAction, findsNothing);
  });

  for (final tv in [false, true]) {
    testWidgets('${tv ? 'TV' : 'phone'} History routes a public song as Music',
        (tester) async {
      const source = HistorySource.music;
      const songId = 'historySong';
      const incompleteId = 'noSongLabel';
      const choice = Server(url: 'https://playback.example');
      const music = MusicMetadata(title: 'Public song', artist: 'Artist');
      await tester.runAsync(() async {
        for (final (id, metadata) in [(songId, music), (incompleteId, null)]) {
          await db.recordPlaybackHistory(
              PlaybackHistoryOrigin.music,
              HistoryVideoCache(id, id, null, '', musicMetadata: metadata)
                ..rememberPlaybackSource(Video(videoId: id, isListed: true),
                    profileId: db.profileId));
        }
      });
      final player = _Player()..instanceChoices = [choice];
      final navigator = GlobalKey<_NavigatorState>();
      addTearDown(player.close);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: _Navigator(
            key: navigator,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => tv
                    ? const TvHistoryScreen(music: true)
                    : const Scaffold(body: HistoryView(music: true))),
          ),
        ),
      ));
      await settle(tester);
      navigator.currentState!.showDialogs = true;

      if (tv) {
        await focusCard(tester, incompleteId);
        await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        await focusCard(tester, songId);
        await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      } else {
        final instanceAction = find.byTooltip('Play on another instance…');
        expect(instanceAction, findsOneWidget);
        expect(
            find.descendant(
                of: find.byKey(const ValueKey(songId)),
                matching: instanceAction),
            findsOneWidget);
        await tester.tap(instanceAction);
      }
      await settle(tester);
      expect(player.instanceRequests, [songId]);
      await tester
          .tap(find.byKey(const ValueKey(('playback-instance-choice', 0))));
      await settle(tester);

      if (tv) {
        expect(player.instancePlays, isEmpty);
        final route =
            navigator.currentState!.pushed.single as MaterialPageRoute<void>;
        final dynamic screen = route.builder(cardContext(tester, songId));
        final videos = screen.videos as List<Video>;
        final song = videos.single;
        expect(song.videoId, songId);
        expect(song.musicMetadata?.title, music.title);
        expect(song.musicMetadata?.artist, music.artist);
        expect(screen.playbackInstance, choice);
        route.dispose();
      } else {
        expect(
            player.instancePlays, [(id: songId, choice: choice, audio: true)]);
      }
      expect(source.cached(incompleteId)?.publicRecording, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  for (final tv in [false, true]) {
    testWidgets(
        '${tv ? "TV" : "phone"} reauthorization does not disclose the old private title',
        (tester) async {
      const old = Server(
          url: 'https://instance.example', authToken: 'old-fixture-token');
      final record =
          HistoryVideoCache('remote', 'Former user private title', 'Owner', '')
            ..rememberPlaybackSource(
                WatchVideoSelection.bind(const Video(videoId: 'remote'), old),
                profileId: db.profileId);
      await tester.runAsync(() => db.upsertHistoryVideo(record));
      history.serverPages[1] = ['remote'];
      if (tv) {
        app.setServer(old.copyWith(authToken: 'test-token'));
        await mount(tester);
      } else {
        await mountPhoneServerHistory(tester);
      }
      expect(find.text('Former user private title'), findsNothing);
      expect(find.text('Video remote'), findsOneWidget);
      expect(history.metadataRequests, ['remote']);
      if (!tv) {
        await tester.longPress(find.byKey(const ValueKey('remote')));
        await settle(tester);
        expect(
            find.descendant(
                of: find.byType(AlertDialog),
                matching: find.text('Video remote')),
            findsOneWidget);
        expect(find.text('Former user private title'), findsNothing);
      }
      expect(db.getLocalHistory().single.title, 'Former user private title');
    });
  }

  for (final tv in [false, true]) {
    testWidgets(
        '${tv ? "TV" : "phone"} cannot open a row from a retired history grant',
        (tester) async {
      const original = Server(
          url: 'https://instance.example', authToken: 'first', inUse: true);
      await tester.runAsync(() => db.upsertServer(original));
      app.setServer(original);
      history.serverPages[1] = ['old-user-video'];
      final router = _Router();
      addTearDown(router.dispose);
      final selected = <String>[];
      if (tv) {
        await mount(tester,
            onOpenVideo: (_, video) async => selected.add(video.videoId));
      } else {
        await tester.pumpWidget(BlocProvider<AppCubit>.value(
            value: app,
            child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: StackRouterScope(
                    controller: router,
                    stateHash: 0,
                    child: const Scaffold(body: HistoryView())))));
        await settle(tester);
      }
      expect(find.text('Video old-user-video'), findsOneWidget);
      // Credentials have committed; AppCubit has not published its new state yet.
      await tester.runAsync(
          () => db.upsertServer(original.copyWith(authToken: 'second')));
      if (tv) {
        await focusCard(tester, 'old-user-video');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.longPress(find.byKey(const ValueKey('old-user-video')));
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.tap(find.text('Video old-user-video'));
      }
      await settle(tester);
      expect(selected, isEmpty);
      expect(router.pushed, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('server History lets the original account confirm a public video',
      (tester) async {
    const account = Server(
        url: 'https://instance.example', authToken: 'test-token', inUse: true);
    const id = 'public00001';
    await tester.runAsync(() => db.upsertServer(account));
    app.setServer(account);
    history.serverPages[1] = [id];
    final router = _Router();
    addTearDown(router.dispose);
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: StackRouterScope(
                controller: router,
                stateHash: 0,
                child: const Scaffold(body: HistoryView())))));
    await settle(tester);
    await tester.tap(find.text('Video $id'));
    await settle(tester);
    final selection = (router.pushed.single.args as VideoRouteArgs).selection!;
    expect(selection.source, WatchVideoAccount.fromServer(account));
    const public = Video(videoId: id, isListed: true);
    expect(selection.applyTo(public).canRoutePublicly, isTrue);
    for (final restricted in [
      public.copyWith(isListed: null),
      public.copyWith(isListed: false),
      public.copyWith(paid: true),
      public.copyWith(videoId: 'different01'),
      public.copyWith(downloadPlaybackOnly: true),
    ]) {
      expect(selection.applyTo(restricted).watchSource, selection.source);
    }
  });

  testWidgets('the server history tab cannot display local fallback records',
      (tester) async {
    await tester.runAsync(() => db.upsertHistoryVideo(HistoryVideoCache(
        'device-only', 'Video device-only', 'A channel', '')));
    await mountPhoneServerHistory(tester, beforeOpen: () async {
      await tester.runAsync(() async {
        final account = await db.getCurrentlySelectedServer();
        await db.upsertServer(account.copyWith(authToken: null));
      });
      service = Service();
    });

    expect(find.text('Video device-only'), findsNothing);
    expect(find.text('Could not fetch data'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone history retries only the failed video metadata',
      (tester) async {
    history.serverPages[1] = ['missing', 'available'];
    history.failingVideos.add('missing');
    await mountPhoneServerHistory(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Video available'), findsOneWidget);
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(retry, findsOneWidget);

    history.failingVideos.clear();
    await tester.tap(retry);
    await settle(tester);

    expect(find.text('Video missing'), findsOneWidget);
    expect(find.text('Video available'), findsOneWidget);
    expect(history.historyRequests, [1]);
    expect(history.metadataRequests, ['missing', 'available', 'missing']);
    expect(db.getHistoryVideoByVideoId('missing'), isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deleting a server history row keeps other metadata requests',
      (tester) async {
    history.serverPages[1] = ['remove', 'pending', 'ready'];
    final pending = Completer<Video>();
    history.metadataResponse = (id) async => id == 'pending'
        ? await pending.future
        : Video(videoId: id, title: 'Video $id', author: 'A channel');
    await mountPhoneServerHistory(tester);
    expect(find.text('Video ready'), findsOneWidget);
    expect(history.metadataRequests, ['remove', 'pending', 'ready']);

    await tester.longPress(find.byKey(const ValueKey('remove')));
    await settle(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await settle(tester);
    expect(history.historyRequests, [1, 1]);
    expect(history.metadataRequests, ['remove', 'pending', 'ready']);
    expect(find.text('Video remove'), findsNothing);
    expect(find.text('Video ready'), findsOneWidget);
    pending.complete(const Video(
        videoId: 'pending', title: 'Finished loading', author: 'A channel'));
    await settle(tester);
    expect(find.text('Finished loading'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone history keeps rows and retries the failed next page',
      (tester) async {
    history.serverPages[1] = List.generate(20, (index) => 'page-$index');
    history.serverPages[2] = ['page-19', 'tail'];
    history.failingPages.add(2);
    await mountPhoneServerHistory(tester);
    final scrollable = find.descendant(
        of: find.byType(ListView), matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    expect(history.historyRequests, [1, 2]);
    expect(find.byKey(const ValueKey('page-19')), findsOneWidget);
    final retry = find.widgetWithText(TextButton, 'Retry');
    expect(retry, findsOneWidget);

    history.failingPages.clear();
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await settle(tester);
    expect(history.historyRequests, [1, 2, 2]);
    expect(find.byKey(const ValueKey('page-19')), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const ValueKey('tail')), 150,
        scrollable: scrollable);
    expect(find.byKey(const ValueKey('tail')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone history discards a late page from the previous account',
      (tester) async {
    final previous = Completer<List<String>>();
    history.historyResponse = (_) => previous.future;
    await mountPhoneServerHistory(tester);
    expect(history.historyRequests, [1]);
    history.historyResponse = null;
    history.serverPages[1] = ['new-account'];
    const next = Server(
        url: 'https://instance.example',
        authToken: 'new-test-token',
        inUse: true);
    await tester.runAsync(() => db.upsertServer(next));
    app.setServer(next);
    await settle(tester);
    previous.complete(['old-account']);
    await settle(tester);

    expect(history.historyRequests, [1, 1]);
    expect(find.text('Video new-account'), findsOneWidget);
    expect(find.text('Video old-account'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final clearAll in [false, true]) {
    final action = clearAll ? 'clear' : 'delete';
    testWidgets(
        'server history $action preserves local history after authentication disappears',
        (tester) async {
      history.serverPages[1] = ['shared-entry'];
      await tester.runAsync(() => db.upsertHistoryVideo(HistoryVideoCache(
          'shared-entry', 'Video shared-entry', 'A channel', '')));
      await mountPhoneServerHistory(tester);
      if (clearAll) {
        await tester.tap(find.byType(FloatingActionButton));
      } else {
        await tester.longPress(find.byKey(const ValueKey('shared-entry')));
      }
      await settle(tester);
      // Credentials can change in persistent storage before the route's app
      // snapshot is published. A server action must never fall back locally.
      await tester.runAsync(() async {
        final account = await db.getCurrentlySelectedServer();
        await db.upsertServer(account.copyWith(authToken: null));
      });
      service = Service();
      await tester
          .tap(find.widgetWithText(TextButton, clearAll ? 'OK' : 'Delete'));
      await settle(tester);

      expect(db.getHistoryVideoByVideoId('shared-entry'), isNotNull);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('phone history swipes preserve rows and holding offers deletion',
      (tester) async {
    await tester.runAsync(() async {
      await seed('keep');
      await seed('held');
    });
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: HistoryView()),
      ),
    ));
    await settle(tester);
    final row = find.byKey(const ValueKey('held'));
    await tester.drag(row, const Offset(-700, 0));
    await settle(tester);
    await tester.drag(row, const Offset(700, 0));
    await settle(tester);
    expect(db.getHistoryVideoByVideoId('held'), isNotNull);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.longPress(row);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(db.getHistoryVideoByVideoId('held'), isNotNull);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester);
    expect(db.getHistoryVideoByVideoId('held'), isNotNull);

    await tester.longPress(row);
    await settle(tester);
    // Inserting another item cannot retarget the held row's delete action.
    await tester.runAsync(() => seed('newest'));
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await settle(tester);
    expect(db.getHistoryVideoByVideoId('held'), isNull);
    expect(db.getHistoryVideoByVideoId('keep'), isNotNull);
    expect(db.getHistoryVideoByVideoId('newest'), isNotNull);
    expect(row, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'video history keeps legacy entries in the combined view and deletes only video plays',
      (tester) async {
    await tester.runAsync(() async {
      await seed('both', progress: 0.4, title: 'Watched as a video');
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.music,
          HistoryVideoCache('both', 'Played from Music', '', ''));
      await db.upsertHistoryVideo(
          HistoryVideoCache('legacy', 'Earlier history', '', ''));
    });
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: HistoryView()),
        )));
    await settle(tester);
    expect(find.text('Watched as a video'), findsOneWidget);
    expect(find.text('Played from Music'), findsNothing);
    expect(find.byKey(const ValueKey('legacy')), findsNothing);
    await tester.longPress(find.byKey(const ValueKey('both')));
    await settle(tester);
    expect(
        find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('Watched as a video')),
        findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await settle(tester);
    expect(find.byKey(const ValueKey('both')), findsNothing);
    expect(db.getVideoProgress('both'), 0.4);
    await tester.tap(find.byKey(const ValueKey('history-source')));
    await settle(tester);
    await tester.tap(find.text('All history on this device').last);
    await settle(tester);
    expect(find.text('Played from Music'), findsOneWidget);
    expect(find.byKey(const ValueKey('legacy')), findsOneWidget);
    expect(history.removedVideos, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final changeAccount in [false, true]) {
    testWidgets(
        'phone pending history hold guards account change: $changeAccount',
        (tester) async {
      const server = Server(
          url: 'https://instance.example',
          authToken: 'test-token',
          inUse: true);
      await tester.runAsync(() => db.upsertServer(server));
      app.setServer(server);
      history.serverPages[1] = ['pending'];
      final pending = Completer<Video>();
      history.metadataResponse = (_) => pending.future;
      await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: HistoryView()),
        ),
      ));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('history-source')));
      await settle(tester);
      await tester.tap(find.text('All history on your server').last);
      await settle(tester);
      await tester.longPress(find.byKey(const ValueKey('pending')));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('pending'), findsOneWidget);
      if (changeAccount) {
        app.setServer(const Server(
            url: 'https://instance.example', authToken: 'other-test-token'));
        await settle(tester);
      }
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await settle(tester);
      expect(history.removedVideos, changeAccount ? isEmpty : ['pending']);
      expect(find.byKey(const ValueKey('pending')),
          changeAccount ? findsOneWidget : findsNothing);
      pending.complete(const Video(videoId: 'pending', title: 'Late metadata'));
      await settle(tester);
      expect(db.getHistoryVideoByVideoId('pending'), isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final changeAccount in [false, true]) {
    testWidgets(
        'phone bulk history confirmation guards account change: $changeAccount',
        (tester) async {
      const server = Server(
          url: 'https://instance.example',
          authToken: 'test-token',
          inUse: true);
      await tester.runAsync(() => db.upsertServer(server));
      app.setServer(server);
      history.serverPages[1] = ['pending-clear'];
      await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: HistoryView()),
        ),
      ));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('history-source')));
      await settle(tester);
      await tester.tap(find.text('All history on your server').last);
      await settle(tester);
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(history.clearCalls, 0);

      if (changeAccount) {
        app.setServer(const Server(
            url: 'https://instance.example', authToken: 'other-test-token'));
        await settle(tester);
      }
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await settle(tester);
      expect(history.clearCalls, changeAccount ? 0 : 1);
      expect(history.serverPages.isEmpty, !changeAccount);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final transition in ['unchanged', 'profile', 'disposed']) {
    testWidgets('phone bulk local history confirmation guards $transition',
        (tester) async {
      final originalProfile = db.profileId;
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await tester.runAsync(() => seed('original-history'));
      await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (context, showHistory, _) =>
                  showHistory ? const HistoryView() : const SizedBox.shrink(),
            ),
          ),
        ),
      ));
      await settle(tester);
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);

      if (transition == 'profile') {
        await tester.runAsync(() async {
          final next = await db.createProfile('Next person');
          await db.useProfile(next.id);
          await seed('next-history');
        });
      } else if (transition == 'disposed') {
        visible.value = false;
      }
      await settle(tester);
      // A dialog can remain on its Navigator after the originating history
      // list has been removed or the active person's database has changed.
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await settle(tester);

      expect(
          db
              .forProfile(originalProfile)
              .getHistoryVideoByVideoId('original-history'),
          transition == 'unchanged' ? isNull : isNotNull);
      if (transition == 'profile') {
        expect(db.getHistoryVideoByVideoId('next-history'), isNotNull);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final tv in [false, true]) {
    for (final selection in [
      'Music',
      'video',
      'account-bound video',
      'unavailable Music',
      'saved Music',
      'saved video'
    ]) {
      testWidgets('${tv ? 'TV' : 'phone'} history opens $selection selection',
          (tester) async {
        final originalIsTv = app_main.isTv;
        app_main.isTv = tv;
        addTearDown(() => app_main.isTv = originalIsTv);
        const music = MusicMetadata(
            title: 'Saved song', artist: 'Artist', album: 'Album');
        final musicSource = !selection.endsWith('video');
        final saved = selection.startsWith('saved');
        final opensWatchRoute = !musicSource && !saved;
        const origin =
            Server(url: 'https://source.example', id: 'account-bound-history');
        if (selection == 'account-bound video') {
          await tester.runAsync(() => db.upsertServer(origin));
        }
        if (saved) {
          await tester.runAsync(() => db.upsertDownload(const DownloadedVideo(
              videoId: 'song',
              title: 'Saved file',
              lengthSeconds: 105,
              quality: 'audio',
              accountId: 'source-account',
              audioOnly: true,
              downloadComplete: true)));
        }
        await tester.runAsync(() => db.recordPlaybackHistory(
            musicSource
                ? PlaybackHistoryOrigin.music
                : PlaybackHistoryOrigin.video,
            HistoryVideoCache('song', 'Saved song', 'Artist', '',
                musicMetadata: musicSource ? music : null,
                playedFromDownload: saved,
                downloadAccountId: saved ? 'source-account' : null)
              ..rememberPlaybackSource(
                  selection == 'account-bound video'
                      ? WatchVideoSelection.bind(
                          const Video(videoId: 'song'), origin)
                      : null,
                  profileId: db.profileId)));
        final player = _Player()
          ..failPlayback = selection == 'unavailable Music';
        final router = _Router();
        final navigator = GlobalKey<_NavigatorState>();
        addTearDown(player.close);
        addTearDown(router.dispose);
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AppCubit>.value(value: app),
            BlocProvider<PlayerCubit>.value(value: player),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: StackRouterScope(
              controller: router,
              stateHash: 0,
              child: _Navigator(
                key: navigator,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => tv
                      ? TvHistoryScreen(music: musicSource)
                      : Scaffold(
                          body: HistoryVideoView(
                              videoId: 'song',
                              source: musicSource
                                  ? HistorySource.music
                                  : HistorySource.video)),
                ),
              ),
            ),
          ),
        ));
        await settle(tester);
        navigator.currentState!.failPlayback = selection == 'unavailable Music';
        final artwork = find.descendant(
            of: find.byType(VideoThumbnailView),
            matching: find.byType(Thumbnail));
        expect(tester.widget<Thumbnail>(artwork).musicArtwork, musicSource);

        if (tv) {
          await focusCard(tester, 'song');
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          tester.widget<CompactVideo>(find.byType(CompactVideo)).onTap!();
        }
        await settle(tester);

        if (saved) {
          expect(player.calls, isEmpty);
          expect(router.pushed, isEmpty);
          if (tv) {
            final route = navigator.currentState!.pushed.single
                as MaterialPageRoute<void>;
            final screen = route.builder(cardContext(tester, 'song'));
            expect(screen, isA<TvPlayerScreen>());
            route.dispose();
          } else {
            expect(player.offline, [(id: 'song', music: musicSource)]);
          }
        } else if (opensWatchRoute) {
          expect(router.pushed.single.routeName,
              tv ? TvVideoRoute.name : VideoRoute.name);
          if (selection == 'account-bound video') {
            final route = router.pushed.single;
            final provenance = tv
                ? (route.args as TvVideoRouteArgs).selection
                : (route.args as VideoRouteArgs).selection;
            expect(
                provenance?.source?.resolve(db)?.accountId, origin.accountId);
            expect(provenance?.publicContent, isFalse);
          }
          expect(player.calls, isEmpty);
          expect(navigator.currentState!.pushed, isEmpty);
        } else if (selection == 'unavailable Music') {
          final context = tv
              ? cardContext(tester, 'song')
              : tester.element(find.byType(HistoryVideoView));
          expect(find.text(AppLocalizations.of(context)!.musicPlaybackError),
              findsOneWidget);
          expect(router.pushed, isEmpty);
        } else if (tv) {
          expect(navigator.currentState!.pushed, hasLength(1));
          final route =
              navigator.currentState!.pushed.single as MaterialPageRoute<void>;
          final dynamic screen = route.builder(cardContext(tester, 'song'));
          final videos = screen.videos as List<Video>;
          expect(videos.single.musicMetadata?.album, 'Album');
          expect(player.calls, isEmpty);
          route.dispose();
        } else {
          expect(player.calls, hasLength(1));
          expect(
              player.calls.single.videos.single.musicMetadata?.album, 'Album');
          expect(player.calls.single.audio, isTrue);
          expect(player.calls.single.startAt, Duration.zero);
        }
        if (!opensWatchRoute) expect(router.pushed, isEmpty);
        expect(history.metadataRequests, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final saved in [false, true]) {
    testWidgets(
        'TV History Back keeps a pending ${saved ? 'download' : 'online song'} on the shared player',
        (tester) async {
      final originalIsTv = app_main.isTv;
      app_main.isTv = true;
      addTearDown(() => app_main.isTv = originalIsTv);
      app_main.darkColorScheme = const ColorScheme.dark();
      const id = 'history-song';
      await tester.runAsync(() async {
        await db.saveSetting(SettingsValue(
            namedMusicQueuesSetting, NamedMusicQueue.encodeAll(const [])));
        if (saved) {
          await db.upsertDownload(const DownloadedVideo(
              videoId: id,
              title: 'History download',
              lengthSeconds: 100,
              quality: 'audio',
              audioOnly: true,
              downloadComplete: true,
              accountId: 'history-owner'));
        }
        await db.recordPlaybackHistory(
            PlaybackHistoryOrigin.music,
            HistoryVideoCache(id, 'History song', 'Artist', '',
                playedFromDownload: saved,
                downloadAccountId: saved ? 'history-owner' : null,
                musicMetadata: const MusicMetadata(
                    title: 'History song', artist: 'Artist')));
      });
      final settings = TestSettingsCubit(SettingsState.init(), app);
      final player = _HeldHistoryPlayer(settings);
      final navigator = GlobalKey<NavigatorState>();
      addTearDown(settings.close);
      addTearDown(player.close);
      await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AppCubit>.value(value: app),
            BlocProvider<SettingsCubit>.value(value: settings),
            BlocProvider<PlayerCubit>.value(value: player),
          ],
          child: MaterialApp(
              navigatorKey: navigator,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const TvHistoryScreen(music: true))));
      await settle(tester);
      await focusCard(tester, id);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      // Back arrives during the push animation while the engine is waiting.
      await tester.pump();
      expect(player.selected, [id]);
      expect(navigator.currentState!.canPop(), isTrue);
      expect(player.committed, isNull);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(card(id), findsOneWidget);
      expect(player.musicSelectionFeedback.value, isNull);
      player.ready.complete();
      await settle(tester);
      expect(player.committed, id);
      expect(card(id), findsOneWidget);
      expect(player.selected, [id]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'TV Music History menu keeps the selected listen and queue after Back',
      (tester) async {
    final originalIsTv = app_main.isTv;
    app_main.isTv = true;
    addTearDown(() => app_main.isTv = originalIsTv);
    await tester.runAsync(() async {
      await db.saveSetting(SettingsValue(
          namedMusicQueuesSetting, NamedMusicQueue.encodeAll(const [])));
      for (final (order, id)
          in ['historySong', 'otherSong01', 'historySong'].indexed) {
        final metadata = MusicMetadata(title: id, artist: 'Artist');
        await db.beginMusicListening(id)!.record(
            HistoryVideoCache(id, id, 'Artist', '', musicMetadata: metadata)
              ..created = DateTime.utc(2025, 1, 1, 0, order));
      }
    });
    final olderListen = db.getMusicListeningEvents().last;
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = _HeldHistoryPlayer(settings);
    addTearDown(settings.close);
    addTearDown(player.close);
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
                body: Builder(
                    builder: (context) => TextButton(
                        onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => const MusicHistoryScreen())),
                        child: const Text('Open history')))))));
    await tester.tap(find.text('Open history'));
    await settle(tester);
    await tester.tap(find.text('Every listen'));
    await settle(tester);
    final tile = find.descendant(
        of: find.byKey(ValueKey(olderListen.id)),
        matching: find.byType(ListTile));
    await tester.ensureVisible(tile);
    await tester.longPress(tile);
    await settle(tester);
    expect(player.selected, isEmpty);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(player.selected, isEmpty);
    await tester.longPress(tile);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('music-song-play')));
    await settle(tester);
    expect(player.collection, ['historySong', 'otherSong01', 'historySong']);
    expect(player.selectedIndex, 2);
    expect(player.musicSelectionFeedback.value?.occurrence.id, olderListen.id);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tile, findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Open history'), findsOneWidget);
    player.ready.complete();
    await settle(tester);
    expect(player.committed, olderListen.trackId);
    expect(player.selected, [olderListen.trackId]);
    expect(find.text('Open history'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'TV refresh reads local history once and resumes at the next page',
      (tester) async {
    await tester.runAsync(() async {
      for (var index = 0; index < 61; index++) {
        await seed('row-$index',
            watchedAt: DateTime.utc(2026, 1, 1, 0, -index));
      }
    });
    await mount(tester);
    await selectControl(tester, 'tv-history-more');
    await selectControl(tester, 'tv-history-more');
    expect(history.localRequests, [(1, 20), (2, 20), (3, 20)]);
    await tester
        .runAsync(() => seed('newest', watchedAt: DateTime.utc(2026, 2)));
    history.localRequests.clear();
    await selectControl(tester, 'tv-history-refresh');
    expect(history.localRequests, [(1, 60)]);
    expect(card('newest'), findsOneWidget);
    await selectControl(tester, 'tv-history-more');
    expect(history.localRequests.last, (4, 20));
    expect(find.byKey(const ValueKey('tv-history-more')), findsNothing);
    await tester.runAsync(() async {
      await db.clearPlaybackHistory(PlaybackHistoryOrigin.video);
      await seed('remaining');
    });
    history.localRequests.clear();
    await selectControl(tester, 'tv-history-refresh');
    await selectControl(tester, 'tv-history-refresh');
    expect(history.localRequests, [(1, 80), (1, 20)]);
    expect(card('remaining'), findsOneWidget);
    expect(card('newest'), findsNothing);
    expect(history.historyRequests, isEmpty);
    expect(history.metadataRequests, isEmpty);
  });

  test('server history refresh keeps the account page boundaries', () async {
    history.serverPages[1] = List.generate(20, (index) => 'server-$index');
    history.serverPages[2] = ['tail'];
    final pages = HistoryPages(HistorySource.server,
        account: await db.getCurrentlySelectedServer());
    await pages.getItems();
    await pages.getMoreItems();
    expect((await pages.refresh()).last, 'tail');
    expect(history.historyRequests, [1, 2, 1, 2]);
    expect(history.localRequests, isEmpty);
  });

  testWidgets('guest TV history uses cached videos and opens with the remote',
      (tester) async {
    await tester.runAsync(() => seed('offline', progress: 0.37));
    final opened = <String>[];
    await mount(tester,
        onOpenVideo: (_, video) async => opened.add(video.videoId));

    expect(find.text('All history on your server'), findsNothing);
    expect(card('offline'), findsOneWidget);
    expect(history.metadataRequests, isEmpty);
    expect(history.historyRequests, isEmpty);
    expect(
        cardContext(tester, 'offline').read<VideoInListCubit>().state.progress,
        0.37);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(Focus.of(cardContext(tester, 'offline')).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);

    expect(opened, ['offline']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow TV history fits a two-line title and channel name',
      (tester) async {
    const title = 'A long video title that wraps across two lines on TV';
    await tester.runAsync(() => seed('long-title', title: title));
    final opened = <String>[];
    await mount(tester,
        viewport: const Size(720, 360),
        onOpenVideo: (_, video) async => opened.add(video.videoId));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(Focus.of(cardContext(tester, 'long-title')).hasFocus, isTrue);
    expect(tester.getRect(find.text('A channel')).bottom,
        lessThanOrEqualTo(tester.getRect(card('long-title')).bottom));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(opened, ['long-title']);
    expect(tester.takeException(), isNull);
  });

  Widget tightCard(Video video,
          {void Function(BuildContext, Video)? onSelect,
          Video? Function(BuildContext, Video)? playbackInstanceVideo}) =>
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            // Simulate a 1.5-pixel line-metric shortfall with test fonts.
            child: SizedBox(
              width: 208,
              height: 183,
              child: TvVideoItem(
                  video: video,
                  autoFocus: true,
                  onSelect: onSelect,
                  playbackInstanceVideo: playbackInstanceVideo),
            ),
          ),
        ),
      );

  testWidgets('TV card keeps Select and opens the chooser on a held Select',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    final selected = <String>[];
    const video = Video(
        videoId: 'playback-card',
        title: 'Public video',
        author: 'A channel',
        isListed: true,
        filtered: true,
        lengthSeconds: 148);
    await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
        value: player,
        child: tightCard(video,
            onSelect: (_, video) => selected.add(video.videoId),
            playbackInstanceVideo: (_, video) => video)));
    await settle(tester);
    expect(find.text('Hold Select for playback options'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(selected, isEmpty);
    expect(find.text('Hold Select for playback options'), findsOneWidget);
    final focus = Focus.of(cardContext(tester, video.videoId));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    expect(player.instanceRequests, isEmpty);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(player.instanceRequests, [video.videoId]);
    expect(selected, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(focus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(selected, [video.videoId]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV card refresh keeps focus and uses the displayed Watch source',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    final selected = <Video>[];
    const original =
        Video(videoId: 'same-id', title: 'First listing', isListed: true);
    final updated = WatchVideoSelection.bind(
        original.copyWith(title: 'Updated listing'),
        const Server(url: 'https://instance.example'));
    Future<void> showCard(Video video) async {
      await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
          value: player,
          child: tightCard(video,
              onSelect: (_, row) => selected.add(row),
              playbackInstanceVideo: (_, row) => row)));
      await settle(tester);
    }

    await showCard(original);
    final focus = Focus.of(cardContext(tester, original.videoId));
    expect(find.text('Hold Select for playback options'), findsOneWidget);
    await showCard(updated);
    expect(find.text(updated.title!), findsOneWidget);
    expect(focus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(selected.single.watchSource, updated.watchSource);
    expect(selected.single.title, updated.title);
    expect(find.text('Hold Select for playback options'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await settle(tester);
    expect(player.instanceRequests, isEmpty);

    // A newly masked row must first be revealed. Subsequent metadata changes
    // for that occurrence should keep the reveal, not the stale recording.
    await showCard(updated.copyWith(filtered: true));
    expect(find.text(updated.title!), findsNothing);
    await focusCard(tester, updated.videoId);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(selected, hasLength(1));
    expect(find.text(updated.title!), findsOneWidget);
    await showCard(updated.copyWith(filtered: true, title: 'Latest title'));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(selected.last.title, 'Latest title');
    expect(selected.last.filtered, isFalse);
  });

  testWidgets('TV card hides the chooser for an account-bound recording',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    final selected = <String>[];
    final video = WatchVideoSelection.bind(
        const Video(
            videoId: 'private-card',
            title: 'Account recording',
            isListed: true),
        const Server(url: 'https://instance.example'));
    await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
        value: player,
        child: tightCard(video,
            onSelect: (_, video) => selected.add(video.videoId),
            playbackInstanceVideo: (_, video) => video)));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await settle(tester);
    expect(find.text('Hold Select for playback options'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(player.instanceRequests, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(selected, [video.videoId]);
  });

  testWidgets('TV picker accepts rebuilt metadata for the same public song',
      (tester) async {
    final player = _Player();
    addTearDown(player.close);
    const video =
        Video(videoId: 'public-song', title: 'Public song', isListed: true);
    await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
        value: player,
        child: tightCard(video,
            onSelect: (_, __) {},
            playbackInstanceVideo: (_, row) => row.copyWith(
                musicMetadata:
                    MusicMetadata(title: 'Song', artist: 'Artist')))));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(player.instanceRequests, [video.videoId]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV card fits mixed-script metadata when line metrics run tall',
      (tester) async {
    await tester.pumpWidget(tightCard(const Video(
      videoId: '9bZkp7q19f0',
      title: 'PSY - GANGNAM STYLE(강남스타일) M/V',
      author: 'officialpsy',
      lengthSeconds: 253,
    )));
    await settle(tester);

    final bounds = tester.getRect(find.byType(TvVideoItem));
    expect(tester.getRect(find.text('officialpsy')).bottom,
        lessThanOrEqualTo(bounds.bottom));
    expect(tester.getSize(find.byType(VideoThumbnailView)).aspectRatio,
        closeTo(16 / 9, 0.0001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV card shows duration for an expired premiere', (tester) async {
    await tester.pumpWidget(tightCard(const Video(
      videoId: 'expired-premiere',
      title: 'An earlier premiere',
      author: 'Channel',
      lengthSeconds: 253,
      isUpcoming: true,
      premiereTimestamp: 1,
    )));
    await settle(tester);

    expect(find.text('04:13'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('server browsing never adds unwatched videos to device history',
      (tester) async {
    await tester.runAsync(() => seed('local', progress: 0.42));
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    history.serverPages[1] = ['remote'];
    await mount(tester);

    await selectControl(tester, 'tv-history-server');
    expect(card('remote'), findsOneWidget);
    expect(card('local'), findsNothing);
    expect(db.getLocalHistory().map((video) => video.videoId), ['local']);
    expect(db.getVideoProgress('local'), 0.42);
    expect(db.getVideoProgress('remote'), 0);

    await selectControl(tester, 'tv-history-local');
    expect(card('local'), findsOneWidget);
    expect(card('remote'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('history request failure offers a working remote retry',
      (tester) async {
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    history.serverPages[1] = ['recovered'];
    history.failingPages.add(1);
    await mount(tester);
    await selectControl(tester, 'tv-history-server');

    expect(find.text('Could not fetch data'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    history.failingPages.clear();
    final retry =
        find.ancestor(of: find.text('Retry'), matching: find.byType(TvButton));
    final align =
        find.descendant(of: retry, matching: find.byType(Align)).first;
    Focus.of(tester.element(align)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);

    expect(history.historyRequests, [1, 1]);
    expect(card('recovered'), findsOneWidget);
    expect(find.text('Could not fetch data'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one unavailable video does not block its playable neighbors',
      (tester) async {
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    history.serverPages[1] = ['missing', 'available'];
    history.failingVideos.add('missing');
    await mount(tester);
    await selectControl(tester, 'tv-history-server');

    expect(card('available'), findsOneWidget);
    expect(card('missing'), findsNothing);
    expect(find.byKey(const ValueKey('tv-history-video-retry-missing')),
        findsOneWidget);
    history.failingVideos.clear();
    await selectControl(tester, 'tv-history-video-retry-missing');

    expect(card('available'), findsOneWidget);
    expect(card('missing'), findsOneWidget);
    expect(history.metadataRequests.where((id) => id == 'available').length, 1);
    expect(db.getLocalHistory(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('revisited video moves to the front without losing focus',
      (tester) async {
    await tester.runAsync(() async {
      await seed('resume', progress: 0.25, watchedAt: DateTime.utc(2026, 1, 1));
      await seed('recent', watchedAt: DateTime.utc(2026, 1, 2));
    });
    final returned = Completer<void>();
    await mount(tester, onOpenVideo: (_, video) => returned.future);
    await focusCard(tester, 'resume');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.runAsync(() =>
        seed('resume', progress: 0.61, watchedAt: DateTime.utc(2026, 1, 3)));
    returned.complete();
    await settle(tester);

    final context = cardContext(tester, 'resume');
    expect(
        tester
            .widgetList<TvVideoItem>(find.byType(TvVideoItem))
            .map((item) => item.video.videoId),
        ['resume', 'recent']);
    expect(context.read<VideoInListCubit>().state.progress, 0.61);
    expect(Focus.of(context).hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'returning to a deeply scrolled video keeps its new position visible',
      (tester) async {
    await tester.runAsync(() async {
      for (var index = 0; index < 24; index++) {
        await seed('entry-$index',
            progress: 0.25, watchedAt: DateTime.utc(2026, 1, 24 - index));
      }
    });
    final returned = Completer<void>();
    await mount(tester, onOpenVideo: (_, video) => returned.future);
    await tester.scrollUntilVisible(find.text('Video entry-15'), 400,
        scrollable: find.descendant(
            of: find.byType(GridView), matching: find.byType(Scrollable)));
    await settle(tester);
    await focusCard(tester, 'entry-15');
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.runAsync(() =>
        seed('entry-15', progress: 0.61, watchedAt: DateTime.utc(2026, 2, 1)));
    returned.complete();
    await settle(tester);

    final viewport = tester.getRect(find.byType(GridView));
    final selected = tester.getRect(card('entry-15'));
    expect(selected.top, greaterThanOrEqualTo(viewport.top));
    expect(selected.bottom, lessThanOrEqualTo(viewport.bottom));
    final context = cardContext(tester, 'entry-15');
    expect(Focus.of(context).hasFocus, isTrue);
    expect(context.read<VideoInListCubit>().state.progress, 0.61);
    expect(db.getLocalHistory().first.videoId, 'entry-15');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'a failed next page retries that page without losing earlier videos',
      (tester) async {
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    history.serverPages[1] = List.generate(20, (index) => 'page1-$index');
    history.serverPages[2] = ['tail'];
    history.failingPages.add(2);
    await mount(tester);
    await selectControl(tester, 'tv-history-server');
    await selectControl(tester, 'tv-history-more');

    expect(history.historyRequests, [1, 2]);
    expect(card('page1-0'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    history.failingPages.clear();
    await selectControl(tester, 'tv-history-more');
    expect(history.historyRequests, [1, 2, 2]);
    expect(card('page1-0'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await tester.scrollUntilVisible(find.text('Video tail'), 400,
        scrollable: find.descendant(
            of: find.byType(GridView), matching: find.byType(Scrollable)));
    await settle(tester);

    expect(card('tail'), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-history-more')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'overlapping history pages keep unique cards and continue pagination',
      (tester) async {
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    history.serverPages[1] = List.generate(20, (index) => 'page-$index');
    // A newly watched video on another device can shift the page boundary.
    history.serverPages[2] = List.generate(20, (index) => 'page-${index + 19}');
    history.serverPages[3] = ['tail'];
    await mount(tester);
    await selectControl(tester, 'tv-history-server');
    await selectControl(tester, 'tv-history-more');
    await tester.scrollUntilVisible(find.text('Video page-18'), 400,
        scrollable: find.descendant(
            of: find.byType(GridView), matching: find.byType(Scrollable)));
    await settle(tester);

    expect(card('page-19'), findsOneWidget);
    expect(history.historyRequests, [1, 2]);
    expect(find.byKey(const ValueKey('tv-history-more')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await selectControl(tester, 'tv-history-more');
    await tester.scrollUntilVisible(find.text('Video tail'), 400,
        scrollable: find.descendant(
            of: find.byType(GridView), matching: find.byType(Scrollable)));
    await settle(tester);
    expect(history.historyRequests, [1, 2, 3]);
    expect(card('tail'), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-history-more')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'changing accounts does not show a late response from the old account',
      (tester) async {
    app.setServer(const Server(
        url: 'https://instance.example', authToken: 'test-account-a'));
    final pending = Completer<List<String>>();
    history.historyResponse = (_) => pending.future;
    await mount(tester);
    await selectControl(tester, 'tv-history-server');
    history.historyResponse = (_) async => ['account-b'];
    app.setServer(const Server(
        url: 'https://instance.example', authToken: 'test-account-b'));
    await settle(tester);
    pending.complete(['account-a']);
    await settle(tester);

    expect(card('account-b'), findsOneWidget);
    expect(card('account-a'), findsNothing);
    expect(history.metadataRequests, ['account-b']);
    expect(db.getLocalHistory(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing source discards a late server response',
      (tester) async {
    await tester.runAsync(() => seed('local'));
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    final pending = Completer<List<String>>();
    history.historyResponse = (_) => pending.future;
    await mount(tester);
    await selectControl(tester, 'tv-history-server');
    await selectControl(tester, 'tv-history-local');
    pending.complete(['stale']);
    await settle(tester);

    expect(card('local'), findsOneWidget);
    expect(card('stale'), findsNothing);
    expect(history.metadataRequests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('signing out while history loads restores device history',
      (tester) async {
    await tester.runAsync(() => seed('local'));
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    final pending = Completer<List<String>>();
    history.historyResponse = (_) => pending.future;
    await mount(tester);
    await selectControl(tester, 'tv-history-server');
    app.setServer(const Server(url: 'https://instance.example'));
    await settle(tester);
    pending.complete(['private']);
    await settle(tester);

    expect(find.text('All history on your server'), findsNothing);
    expect(card('local'), findsOneWidget);
    expect(card('private'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'closing history while metadata loads does not update disposed UI',
      (tester) async {
    app.setServer(
        const Server(url: 'https://instance.example', authToken: 'test-token'));
    history.serverPages[1] = ['pending'];
    final pending = Completer<Video>();
    history.metadataResponse = (_) => pending.future;
    await mount(tester);
    await selectControl(tester, 'tv-history-server');
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(const Video(videoId: 'pending', title: 'Late response'));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(db.getLocalHistory(), isEmpty);
  });
}

Future<void> settle(WidgetTester tester) async {
  // Bounded pumping also handles intentionally unresolved requests in race tests.
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}
