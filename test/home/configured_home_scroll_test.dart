import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/home/models/home_tabs_layout.dart';
import 'package:clipious/home/views/components/home.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';
import 'regional_feeds.dart';

class _Feeds extends Service {
  final historyPages = <int>[];
  int syncs = 0;
  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async => [
        const Video(
            videoId: 'popular0001', title: 'Popular today', author: 'A'),
      ];
  @override
  Future<List<Video>> getTrending({String? type, bool enrichResults = true}) =>
      getPopular();
  @override
  Future<List<String>> getPlaybackHistoryPage(
      PlaybackHistoryOrigin origin, int page, int maxResults) {
    historyPages.add(page);
    return super.getPlaybackHistoryPage(origin, page, maxResults);
  }

  @override
  Future<void> syncHistory() async {
    syncs++;
  }
}

class _RecoveringPublicFeeds extends Service {
  int popularRequests = 0;
  int trendingRequests = 0;

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async {
    popularRequests++;
    if (popularRequests == 1) {
      const reason = 'Administrator has disabled this endpoint.';
      throw InvidiousServiceError(reason, statusCode: 403, errorCode: reason);
    }
    if (popularRequests == 2) return [];
    return const [
      Video(videoId: 'popular0001', title: 'Popular again', author: 'Creator')
    ];
  }

  @override
  Future<List<Video>> getTrending(
      {String? type, bool enrichResults = true}) async {
    trendingRequests++;
    if (trendingRequests == 2) {
      throw InvidiousServiceError('Busy', statusCode: 503);
    }
    return const [
      Video(videoId: 'trending001', title: 'Trending now', author: 'Creator')
    ];
  }
}

class _SubscriptionFeed extends Service {
  final pages = <int>[];
  int popularRequests = 0;

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async {
    popularRequests++;
    return List.generate(
        10,
        (index) => Video(
            videoId: 'popular${index.toString().padLeft(4, '0')}',
            title: 'Popular video $index',
            author: 'Creator'));
  }

  @override
  Future<UserFeed> getUserFeed({
    int? maxResults,
    int? page,
    bool saveLastSeen = true,
    bool enrichResults = true,
    Server? serverOverride,
    Future<void> Function(Server)? beforeRequest,
  }) async {
    final number = page ?? 1;
    pages.add(number);
    final count = maxResults ?? 50;
    return UserFeed([], [
      for (var i = 0; i < (number == 1 ? count : 1); i++)
        Video(
            videoId:
                'sub${((number - 1) * count + i).toString().padLeft(8, '0')}',
            title: number == 1 ? 'Subscription $i' : 'Second page video',
            author: 'Creator',
            published: 10000 - (number - 1) * count - i),
    ]);
  }
}

Future<void> _pumpConfiguredHome(
    WidgetTester tester, Service feeds, HomeLayout layout,
    {Server? server,
    bool continueWatching = false,
    List<HistoryVideoCache> history = const [],
    Size viewport = const Size(360, 480)}) async {
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;
  await tester.runAsync(() async {
    db = await SembastSqfDb.createInMemory();
    for (final entry in history) {
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, entry);
    }
    if (server != null) await db.upsertServer(server);
    service = feeds;
    await db.upsertHomeLayout(layout);
    app = TestAppCubit(AppState(0, null, layout));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setHomeTabsLayout(HomeTabsLayout(
        enabledOrder: [HomeTabsLayout.yourFeeds],
        continueWatching: continueWatching));
    player = TestPlayerCubit(PlayerState.init(null), settings);
  });
  addTearDown(() async {
    RecommendationService.forProfile(db, db.profileId).dispose();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MultiBlocProvider(
    providers: [
      BlocProvider<AppCubit>.value(value: app),
      BlocProvider<SettingsCubit>.value(value: settings),
      BlocProvider<PlayerCubit>.value(value: player),
    ],
    child: const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: HomeView()),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  test('saved phone feed layouts skip unsupported and repeated sources', () {
    final layout = HomeLayout.fromJson({
      'showBigSource': true,
      'dbBigSource': 'home',
      'dbSmallSources': [
        'unknown',
        'popular',
        'home',
        'history',
        'popular',
        'search'
      ],
    });
    expect(layout.bigSource, HomeDataSource.trending);
    expect(
        layout.smallSources, [HomeDataSource.popular, HomeDataSource.history]);
    layout.dbSmallSources = [];
    expect(layout.smallSources, isEmpty);
  });

  testWidgets('Your feeds updates Trending and keeps Popular on country change',
      (tester) async {
    final feeds = RegionalFeeds();
    await _pumpConfiguredHome(tester, feeds, HomeLayout(),
        viewport: const Size(390, 800));
    expect(find.text('Trending in US'), findsOneWidget);
    final settings =
        tester.element(find.byType(HomeView)).read<SettingsCubit>();
    await tester.runAsync(() => settings.selectCountry('Germany'));
    await tester.pumpAndSettle();
    expect(find.text('Trending in DE'), findsOneWidget);
    expect(find.text('Trending in US'), findsNothing);
    expect(feeds.popularRequests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('compact History replaces removed videos and keeps Popular',
      (tester) async {
    final feeds = RegionalFeeds();
    final layout = HomeLayout()
      ..showBigSource = false
      ..smallSources = [HomeDataSource.history, HomeDataSource.popular];
    final first =
        HistoryVideoCache('history0001', 'Previously watched', 'A', '');
    final next = HistoryVideoCache('history0002', 'Just watched', 'B', '');
    await _pumpConfiguredHome(tester, feeds, layout,
        history: [first], viewport: const Size(390, 800));
    expect(find.text(first.title), findsOneWidget);
    final history =
        tester.element(find.text(first.title)).read<ItemListCubit<Video>>();
    final initial = history.state;
    await tester.runAsync(() async {
      await db.saveProgress(Progress(0.4, first.videoId));
    });
    await tester.pumpAndSettle();
    expect(history.state, same(initial));

    await tester.runAsync(() async {
      await db.deletePlaybackHistory(
          PlaybackHistoryOrigin.video, first.videoId);
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, next);
      playbackHistoryRevision.value++;
    });
    await tester.pumpAndSettle();
    expect(find.text(next.title), findsOneWidget);
    expect(find.text(first.title), findsNothing);
    expect(feeds.popularRequests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Popular recovers independently of Trending on Your feeds',
      (tester) async {
    final feeds = _RecoveringPublicFeeds();
    await _pumpConfiguredHome(tester, feeds, HomeLayout(),
        viewport: const Size(390, 800));

    final disabled =
        find.text('The administrator has disabled Popular on this instance.');
    final empty = find.text('There are no videos to show in Popular.');
    final trending = find.text('Trending now').hitTestable();
    expect(disabled, findsOneWidget);
    expect(trending, findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pumpAndSettle();
    expect(disabled, findsNothing);
    expect(empty, findsOneWidget);
    expect(trending, findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Refresh'));
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    expect(find.text('Popular again').hitTestable(), findsOneWidget);
    expect(trending, findsOneWidget);
    expect(feeds.popularRequests, 3);
    expect(feeds.trendingRequests, 1);

    final refresh = tester.widget<RefreshIndicator>(find
        .ancestor(of: trending, matching: find.byType(RefreshIndicator))
        .first);
    await refresh.onRefresh();
    await tester.pumpAndSettle();
    expect(trending, findsOneWidget);
    expect(find.text('Trending is temporarily unavailable. Try again later.'),
        findsOneWidget);
    await tester.tap(find.widgetWithText(SnackBarAction, 'Retry'));
    await tester.pumpAndSettle();
    expect(trending, findsOneWidget);
    expect(feeds.trendingRequests, 3);
    expect(feeds.popularRequests, 3);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'subscription page and position survive Continue watching updates',
      (tester) async {
    final feeds = _SubscriptionFeed();
    final layout = HomeLayout()
      ..showBigSource = true
      ..bigSource = HomeDataSource.subscription
      ..smallSources = [HomeDataSource.popular];
    await _pumpConfiguredHome(tester, feeds, layout,
        server: const Server(
            url: 'https://subscriptions.example', authToken: 'fixture'),
        continueWatching: true);
    final subscriptionGrid = find.byWidgetPredicate((widget) =>
        widget is GridView && widget.scrollDirection == Axis.vertical);
    final popularGrid = find.descendant(
        of: find.byKey(const ValueKey(HomeDataSource.popular),
            skipOffstage: false),
        matching: find.byType(GridView, skipOffstage: false),
        skipOffstage: false);
    ScrollableState gridState(Finder grid) => tester.state<ScrollableState>(find
        .descendant(
            of: grid,
            matching: find.byType(Scrollable, skipOffstage: false),
            skipOffstage: false)
        .first);
    final popularState = gridState(popularGrid);
    await tester.drag(popularGrid, const Offset(-220, 0));
    await tester.pumpAndSettle();
    final popularOffset = popularState.position.pixels;
    expect(popularOffset, greaterThan(0));
    expect(feeds.popularRequests, 1);
    expect(feeds.pages, [1]);
    final position = gridState(subscriptionGrid).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(feeds.pages, [1, 2]);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final secondPage = find.text('Second page video').hitTestable();
    expect(secondPage, findsOneWidget);
    final offset = position.pixels;
    final rowTop = tester.getTopLeft(secondPage).dy;
    final shelf = find.descendant(
        of: find.byType(NestedScrollView),
        matching: find.byKey(PageStorageKey('flow-resume-${db.profileId}'),
            skipOffstage: false),
        skipOffstage: false);
    expect(shelf, findsNothing);
    expect(offset, greaterThan(0));
    const id = 'resume00001';
    for (final showShelf in [true, false]) {
      await tester.runAsync(() async {
        if (showShelf) {
          await db.recordPlaybackHistory(
              PlaybackHistoryOrigin.video,
              HistoryVideoCache(id, 'Resume me', 'Creator', '',
                  lengthSeconds: 200));
          await db.saveProgress(Progress(0.5, id));
        } else {
          await db.deleteLocalHistory(id);
        }
      });
      playbackHistoryRevision.value++;
      await tester.pumpAndSettle();
      expect(feeds.pages, [1, 2], reason: 'shelf visible: $showShelf');
      expect(feeds.popularRequests, 1, reason: 'shelf visible: $showShelf');
      expect(gridState(popularGrid), same(popularState));
      expect(gridState(popularGrid).position.pixels, closeTo(popularOffset, 1));
      expect(shelf, showShelf ? findsOneWidget : findsNothing);
      expect(gridState(subscriptionGrid).position, same(position));
      expect(position.pixels, closeTo(offset, 1));
      expect(secondPage, findsOneWidget);
      expect(tester.getTopLeft(secondPage).dy, closeTo(rowTop, 1));
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mainFeed in [true, false]) {
    testWidgets(
        'Your feeds scrolls the full resume shelf away and back '
        'with a ${mainFeed ? "paged" : "compact-only"} layout', (tester) async {
      final feeds = _Feeds();
      final layout = HomeLayout()
        ..showBigSource = mainFeed
        ..bigSource = HomeDataSource.history
        ..smallSources = mainFeed
            ? []
            : [
                HomeDataSource.popular,
                HomeDataSource.trending,
                HomeDataSource.history
              ];
      late TestAppCubit app;
      late TestSettingsCubit settings;
      late TestPlayerCubit player;
      await tester.runAsync(() async {
        db = await SembastSqfDb.createInMemory();
        service = feeds;
        await db.upsertHomeLayout(layout);
        for (var i = 0; i < 22; i++) {
          final id = 'video${i.toString().padLeft(6, "0")}';
          await db.recordPlaybackHistory(
              PlaybackHistoryOrigin.video,
              HistoryVideoCache(id, 'History item $i', 'Creator', '',
                  lengthSeconds: 200));
          if (i < 2) await db.saveProgress(Progress(0.5, id));
        }
        app = TestAppCubit(AppState(0, null, layout));
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        await app.initState();
        settings = TestSettingsCubit(SettingsState.init(), app);
        await settings.setHomeTabsLayout(HomeTabsLayout(
            enabledOrder: [HomeTabsLayout.yourFeeds], continueWatching: true));
        player = TestPlayerCubit(PlayerState.init(null), settings);
      });
      addTearDown(() async {
        RecommendationService.forProfile(db, db.profileId).dispose();
        await player.close();
        await settings.close();
        await app.close();
        await db.close();
      });
      tester.view.physicalSize = const Size(360, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: HomeView()),
        ),
      ));
      await tester.pumpAndSettle();
      final heading = find.text('Continue watching').hitTestable();
      final removal = find.byTooltip('Remove from local history').hitTestable();
      final tabs = find.byKey(const ValueKey('video-home-your-feeds'));
      expect(heading, findsOneWidget);
      final carousel =
          find.byKey(PageStorageKey('flow-resume-${db.profileId}'));
      final position = tester
          .state<ScrollableState>(
              find.descendant(of: carousel, matching: find.byType(Scrollable)))
          .position;
      await tester.drag(carousel, const Offset(-260, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(heading, findsOneWidget);

      await tester.dragFrom(const Offset(140, 453), const Offset(0, -410));
      await tester.pumpAndSettle();
      expect(heading, findsNothing);
      expect(removal, findsNothing);
      expect(tabs.hitTestable(), findsOneWidget);
      if (mainFeed) {
        // Hit the end of the first real history page via touch.
        for (var i = 0; i < 6 && !feeds.historyPages.contains(2); i++) {
          await tester.dragFrom(const Offset(140, 453), const Offset(0, -410));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 550));
        }
        expect(feeds.historyPages, contains(2));
      }

      for (var i = 0; i < 10 && heading.evaluate().isEmpty; i++) {
        await tester.dragFrom(const Offset(140, 95), const Offset(0, 440));
        await tester.pumpAndSettle();
      }
      expect(heading, findsOneWidget);
      if (mainFeed) {
        // Pull from the list, where the existing refresh control is attached.
        final previousSyncs = feeds.syncs;
        await tester.dragFrom(const Offset(140, 454), const Offset(0, 420));
        await tester.pumpAndSettle();
        expect(feeds.syncs, previousSyncs + 1);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
