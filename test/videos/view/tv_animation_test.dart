import 'dart:async';

import 'package:flutter/services.dart';

import 'package:clipious/router.dart';

import 'package:clipious/home/models/db/home_layout.dart';

import 'package:clipious/app/states/app.dart';

import 'package:auto_route/auto_route.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/channels/models/channel_playlists.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/channels/states/tv_channel.dart';
import 'package:clipious/channels/views/tv/screens/channel.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/tv/components/tv_horizontal_item_list.dart';
import 'package:clipious/videos/models/dislike.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/states/tv_video.dart';
import 'package:clipious/videos/views/components/recommended_videos.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';
import 'package:clipious/videos/views/tv/screens/video.dart';
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';

class _Service extends Service {
  final List<ImageObject>? banners;
  final List<Video> recommendations;

  final votes = Completer<Dislike>();
  final voteRequests = <String>[];

  _Service({this.banners, this.recommendations = const []});

  @override
  Future<Dislike> getDislikes(String videoId) {
    voteRequests.add(videoId);
    return votes.future;
  }

  @override
  Future<bool> isLoggedIn() async => false;

  @override
  Future<bool> isSubscribedToChannel(String channelId) async => false;

  @override
  Future<Channel> getChannel(String channelId,
          {bool saveLastSeen = true, Server? serverOverride}) async =>
      Channel(
          'A channel',
          channelId,
          '/channel/$channelId',
          banners ?? [ImageObject(null, '/banner', 1060, 175)],
          [],
          100,
          1000,
          0,
          false,
          true,
          List.filled(40, 'Channel description.').join(' '),
          [],
          []);

  @override
  Future<VideosWithContinuation> getChannelVideos(
          String channelId, String? continuation,
          {bool saveLastSeen = true,
          bool enrichResults = true,
          Future<void> Function()? beforeRequest,
          Server? serverOverride,
          ChannelSortBy sortBy = ChannelSortBy.newest}) async =>
      VideosWithContinuation([], null);

  @override
  Future<VideosWithContinuation> getChannelShorts(
          String channelId, String? continuation) async =>
      VideosWithContinuation([], null);

  @override
  Future<VideosWithContinuation> getChannelStreams(
          String channelId, String? continuation) async =>
      VideosWithContinuation([], null);

  @override
  Future<ChannelPlaylists> getChannelPlaylists(String channelId,
          {String? continuation}) async =>
      ChannelPlaylists([], null);

  @override
  Future<Video> getVideo(String videoId,
          {Server? serverOverride,
          VideoLoadObserver? loadObserver,
          void Function(BackendPlayback request)? onBackendRequest}) async =>
      Video(
          videoId: videoId,
          title: 'A video',
          author: 'A channel',
          authorId: 'channel',
          lengthSeconds: 30,
          description: 'A video description.',
          recommendedVideos: recommendations);
}

class _Router extends AppRouter {
  _Router() : super(hasServer: true);

  TvVideoRouteArgs? watch;
  TvPlayerRouteArgs? playback;
  int replacements = 0;

  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    if (route is TvVideoRoute) {
      watch = route.args;
    } else {
      playback = route.args as TvPlayerRouteArgs;
    }
    return null;
  }

  @override
  Future<T?> replace<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    replacements++;
    playback = route.args as TvPlayerRouteArgs;
    return null;
  }
}

class _CacheManager implements cache.BaseCacheManager {
  final requests = <String>[];

  @override
  Stream<cache.FileResponse> getFileStream(String url,
      {String? key,
      Map<String, String>? headers,
      bool withProgress = false}) async* {
    requests.add(url);
    yield cache.FileInfo(const LocalFileSystem().file('assets/icon.png'),
        cache.FileSource.Cache, DateTime.utc(2100), url);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  _Downloads() : super(const DownloadManagerState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends Fake implements SettingsCubit {
  final bool autoplay;
  final bool distractionFree;
  final bool hideSuggested;
  final bool? playOnLoad;
  @override
  final AppCubit appCubit;

  _Settings(this.appCubit,
      {this.autoplay = false,
      this.distractionFree = false,
      this.hideSuggested = false,
      this.playOnLoad});
  @override
  Stream<SettingsState> get stream => const Stream.empty();

  @override
  SettingsState get state {
    final current = SettingsState.init();
    return current.copyWith(settings: {
      ...current.settings,
      playRecommendedNextSettingName:
          SettingsValue(playRecommendedNextSettingName, '$autoplay'),
      distractionFreeModeSettingName:
          SettingsValue(distractionFreeModeSettingName, '$distractionFree'),
      hideSuggestedVideosSettingName:
          SettingsValue(hideSuggestedVideosSettingName, '$hideSuggested'),
      if (playOnLoad != null)
        playerAutoplayOnLoad:
            SettingsValue(playerAutoplayOnLoad, '$playOnLoad'),
    });
  }
}

class _Player extends Fake implements PlayerCubit {
  @override
  PlayerState get state => PlayerState.init(null);

  @override
  Stream<PlayerState> get stream => const Stream.empty();

  @override
  bool canPlayVideoOnInstance(Video video) => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Set the test cache before reading this lazily initialized static; the real
  // default creates platform directories unavailable in a widget test.
  CachedNetworkImageProvider.defaultCacheManager = _CacheManager();
  late Service originalService;
  late cache.BaseCacheManager originalCache;
  late _CacheManager imageCache;
  late _Downloads downloads;
  late TestAppCubit app;

  setUp(() async {
    originalService = service;
    service = _Service();
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(const Server(url: 'https://instance.example'));
    originalCache = CachedNetworkImageProvider.defaultCacheManager;
    CachedNetworkImageProvider.defaultCacheManager =
        imageCache = _CacheManager();
    downloads = _Downloads();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
  });

  tearDown(() async {
    debugOnRebuildDirtyWidget = null;
    CachedNetworkImageProvider.defaultCacheManager = originalCache;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await downloads.close();
    await app.close();
    RecommendationService.forgetProfile(db, db.profileId);
    await db.close();
    service = originalService;
  });

  Future<void> mount(WidgetTester tester, Widget screen, Size size,
      {bool useDislikes = false, _Settings? settings}) async {
    if (useDislikes) {
      await tester.runAsync(() => db.saveSetting(
          SettingsValue(useReturnYoutubeDislikeSettingName, 'true')));
    }
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
        BlocProvider<SettingsCubit>.value(value: settings ?? _Settings(app)),
        BlocProvider<PlayerCubit>.value(value: _Player()),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen,
      ),
    ));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  Future<void> expectStableContentDuringBlur(WidgetTester tester) async {
    // Let the new Cubit state rebuild the content once. Only animation ticks
    // after this point should be limited to the backdrop filter itself.
    await tester.pump();
    // Bloc notification delivery can schedule the content rebuild for the next
    // frame; flush it before measuring the independent animation ticks.
    await tester.pump();
    var listBuilds = 0;
    var animationBuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is TvHorizontalVideoList ||
          element.widget is RecommendedVideos) {
        listBuilds++;
      }
      if (element.widget is TweenAnimationBuilder<double>) animationBuilds++;
    };
    for (var i = 0; i < 4; i++) {
      await tester.pump(animationDuration ~/ 5);
    }
    debugOnRebuildDirtyWidget = null;
    expect(animationBuilds, greaterThan(1));
    expect(listBuilds, 0,
        reason: 'Changing blur must not rebuild independent video lists');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  for (final preference in <bool?>[null, false, true]) {
    testWidgets('TV card Select respects autoplay preference $preference',
        (tester) async {
      const recording =
          Video(videoId: 'video', title: 'Public video', isListed: true);
      final router = _Router();
      addTearDown(router.dispose);
      final settings = _Settings(app, playOnLoad: preference);
      const size = Size(1280, 900);
      await mount(
        tester,
        StackRouterScope(
          controller: router,
          stateHash: 0,
          child: const Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 270,
                child: TvVideoItem(video: recording, autoFocus: true),
              ),
            ),
          ),
        ),
        size,
        settings: settings,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      final watch = router.watch!;
      expect(watch.videoId, recording.videoId);
      expect(watch.playNow, isTrue);
      expect(watch.selection?.publicContent, isTrue);

      // Mount the actual Watch page using the route emitted by the card.
      await mount(
        tester,
        StackRouterScope(
          controller: router,
          stateHash: 0,
          child: TvVideoScreen(
              videoId: watch.videoId,
              selection: watch.selection,
              playNow: watch.playNow),
        ),
        size,
        settings: settings,
      );
      if (preference == false) {
        expect(router.replacements, 0);
        expect(router.playback, isNull);
        expect(find.byIcon(Icons.play_arrow).hitTestable(), findsOneWidget);
      } else {
        expect(router.replacements, 1);
        expect(router.playback?.videos.single.videoId, recording.videoId);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (autoplay, distractionFree, hideSuggested) in [
    (false, false, false),
    (true, false, false),
    (true, true, false),
    (true, false, true),
  ]) {
    testWidgets(
        'TV Watch observes related-video settings ($autoplay, $distractionFree, $hideSuggested)',
        (tester) async {
      service = _Service(recommendations: const [
        Video(videoId: 'nextVideo01', title: 'Recommended video'),
        Video(
            videoId: 'filtered001', title: 'Filtered video', filterHide: true),
        Video(videoId: 'short', title: 'Invalid recording ID'),
      ]);
      final router = _Router();
      addTearDown(router.dispose);
      await mount(
        tester,
        StackRouterScope(
          controller: router,
          stateHash: 0,
          child: const TvVideoScreen(
              videoId: 'video', startAt: Duration(seconds: 12)),
        ),
        autoplay ? const Size(1280, 900) : const Size(720, 360),
        settings: _Settings(app,
            autoplay: autoplay,
            distractionFree: distractionFree,
            hideSuggested: hideSuggested),
      );

      final play = find.byIcon(Icons.play_arrow);
      expect(play.hitTestable(), findsOneWidget);
      expect(find.text('A video').hitTestable(), findsOneWidget);
      final visible = !distractionFree && !hideSuggested;
      expect(find.byType(RecommendedVideos),
          visible ? findsOneWidget : findsNothing);
      expect(find.text('Recommended'), visible ? findsOneWidget : findsNothing);
      expect(router.playback, isNull,
          reason: 'An explicit Details route does not auto-start.');
      expect(router.replacements, 0);
      Focus.of(tester.element(play)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(router.playback?.startAt, const Duration(seconds: 12));
      expect(router.playback?.videos.map((video) => video.videoId),
          ['video', if (autoplay && visible) 'nextVideo01']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final ranked in [false, true]) {
    testWidgets(
        'TV Recommended dismisses a recording with the D-pad (ranked: $ranked)',
        (tester) async {
      const first = Video(videoId: 'related0001', title: 'Hide this recording');
      const other =
          Video(videoId: 'related0002', title: 'Another recommendation');
      const channel = MethodChannel('videre/recommendations');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (!ranked) throw MissingPluginException();
        final candidates = (call.arguments as Map)['candidates'] as List;
        return {
          'state': <String, Object?>{},
          'ranked': [
            for (final row in candidates)
              {'id': row['id'], 'score': 1.0, 'reason': 'Related'},
          ],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      service = _Service(recommendations: const [first, other]);
      final router = _Router();
      addTearDown(router.dispose);
      await mount(
        tester,
        StackRouterScope(
          controller: router,
          stateHash: 0,
          child: const TvVideoScreen(videoId: 'video'),
        ),
        const Size(1280, 900),
      );

      final card = find.byKey(const ValueKey('video-item-related0001'));
      final action =
          find.byKey(const ValueKey('video-not-interested-related0001'));
      expect(card, findsOneWidget);
      await tester.ensureVisible(card);
      final title =
          find.descendant(of: card, matching: find.text(first.title!));
      Focus.of(tester.element(title)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      if (ranked) {
        expect(action, findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        final menu = find.descendant(
            of: find.byKey(ValueKey(first.videoId)),
            matching: find.byIcon(Icons.tune_rounded));
        expect(Focus.of(tester.element(menu)).hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      expect(action, findsOneWidget);
      final label =
          find.descendant(of: action, matching: find.text('Not interested'));
      expect(Focus.of(tester.element(label)).hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(
          find.byKey(const ValueKey('video-item-related0002')), findsOneWidget);
      expect(router.playback, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('TV reveals masked related videos without ranking them',
      (tester) async {
    const masked = Video(videoId: 'related0001', title: 'Masked recording');
    const hidden = Video(videoId: 'related0002', title: 'Hidden recording');
    const dismissed = Video(videoId: 'related0003', title: 'Masked dismissal');
    const visible = Video(videoId: 'related0004', title: 'Visible recording');
    await tester.runAsync(() async {
      await db.saveFilter(VideoFilter(value: 'Masked'));
      await db.saveFilter(VideoFilter(value: 'Hidden')..hideFromFeed = true);
      await RecommendationService.forCurrentProfile().feedback(dismissed,
          RecommendationDomain.video, RecommendationFeedback.notInterested);
      service = _Service(
          recommendations: await VideoFilter.filterVideos(
              const [masked, hidden, dismissed, visible]));
    });
    const channel = MethodChannel('videre/recommendations');
    final messenger = tester.binding.defaultBinaryMessenger;
    final received = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      final ids = (args['candidates'] as List).cast<Map>().map((c) => c['id']);
      received.addAll(ids.cast<String>());
      expect(args['events'], isEmpty);
      return {
        'state': <String, Object?>{},
        'ranked': [
          for (final id in ids) {'id': id, 'score': 1.0, 'reason': 'Related'},
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await mount(
        tester, const TvVideoScreen(videoId: 'video'), const Size(1280, 900));

    final card = find.byKey(const ValueKey('video-item-related0001'));
    expect(card, findsOneWidget);
    expect(find.text(masked.title!), findsNothing);
    expect(find.text(visible.title!), findsOneWidget);
    expect(find.byKey(const ValueKey('video-item-related0002')), findsNothing);
    expect(find.byKey(const ValueKey('video-item-related0003')), findsNothing);
    expect(find.byKey(const ValueKey('video-not-interested-related0001')),
        findsNothing);
    await tester.ensureVisible(card);
    final mask = find.descendant(of: card, matching: find.text('**********'));
    Focus.of(tester.element(mask)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text(masked.title!), findsOneWidget);
    expect(received, isNotEmpty);
    expect(received.toSet(), {visible.videoId});
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV channel blur preserves its content between animation ticks',
      (tester) async {
    await mount(tester, const TvChannelScreen(channelId: 'channel'),
        const Size(1280, 280));
    final context = tester.element(find.byType(TvHorizontalVideoList).first);
    final tv = context.read<TvChannelCubit>();
    expect(tv.scrollController.position.maxScrollExtent, greaterThan(0));
    tv.scrollController.jumpTo(tv.scrollController.position.maxScrollExtent);
    expect(tv.state.showBackground, isTrue);
    await expectStableContentDuringBlur(tester);
    expect(find.text('A channel'), findsOneWidget);
    tv.scrollController.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tv.state.showBackground, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'TV banner skips unsupported artwork and retains instance headers',
      (tester) async {
    service = _Service(banners: [
      ImageObject(null, 'https://yt4.ggpht.com/unsupported', 2000, 400),
      ImageObject(null, 'https://yt3.ggpht.com/banner=s1000', 1000, 200),
    ]);
    await tester.runAsync(() => db.upsertServer(const Server(
        url: 'https://instance.example',
        customHeaders: {'X-Image-Access': 'fixture-access'})));
    await mount(tester, const TvChannelScreen(channelId: 'channel'),
        const Size(1280, 900));

    expect(find.byType(CachedNetworkImage), findsOneWidget);
    final image =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
    expect(image.imageUrl, 'https://instance.example/ggpht/banner=s1000');
    expect(image.httpHeaders?['X-Image-Access'], 'fixture-access');
    expect(
        imageCache.requests, ['https://instance.example/ggpht/banner=s1000']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final banners in <List<ImageObject>>[
    [],
    [ImageObject(null, '', 1000, 200)],
    [ImageObject(null, 'https://yt4.ggpht.com/unsupported', 1000, 200)],
  ]) {
    testWidgets(
        'TV omits missing or unsupported banner (${banners.firstOrNull?.url})',
        (tester) async {
      service = _Service(banners: banners);
      await mount(tester, const TvChannelScreen(channelId: 'channel'),
          const Size(1280, 900));

      expect(find.byType(CachedNetworkImage), findsNothing);
      expect(imageCache.requests, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('TV Watch shows a delayed estimate alongside dislikes',
      (tester) async {
    final source = _Service();
    service = source;
    await mount(
        tester, const TvVideoScreen(videoId: 'video'), const Size(1280, 900),
        useDislikes: true);
    expect(source.voteRequests, ['video']);
    final estimate = '${compactCurrency.format(123)} (estimated)';
    expect(find.text(estimate), findsNothing);
    source.votes.complete(Dislike(71, likes: 123));
    await tester.pumpAndSettle();
    expect(find.text(estimate), findsOneWidget);
    expect(find.text(compactCurrency.format(71).replaceAll('.00', '')),
        findsOneWidget);
    expect(source.voteRequests, ['video']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV video blur preserves its content between animation ticks',
      (tester) async {
    await mount(
        tester, const TvVideoScreen(videoId: 'video'), const Size(1280, 900));
    final context = tester.element(find.byType(RecommendedVideos));
    final tv = context.read<TvVideoCubit>();
    tv.scrollDown();
    expect(tv.state.showImage, isFalse);
    await expectStableContentDuringBlur(tester);
    expect(find.text('A video'), findsOneWidget);
    tv.scrollUp();
    await tester.pumpAndSettle();
    expect(tv.state.showImage, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
