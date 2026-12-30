import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/router.dart';
import 'package:clipious/search/models/search_date.dart';
import 'package:clipious/search/models/search_duration.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_sort_by.dart';
import 'package:clipious/search/models/search_suggestion.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/states/search.dart';
import 'package:clipious/search/states/search_filter.dart';
import 'package:clipious/search/views/components/search_filters.dart';
import 'package:clipious/search/views/screens/channel_tab.dart';
import 'package:clipious/search/views/screens/playlist_tab.dart';
import 'package:clipious/search/views/screens/search.dart';
import 'package:clipious/search/views/screens/video_tab.dart';
import 'package:clipious/search/views/components/search_channel_hero_card.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/views/tv/components/tv_horizontal_item_list.dart';
import 'package:clipious/videos/views/components/video_list.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:clipious/subscription_management/view/components/subscribe_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _SearchService extends Service {
  final requests =
      <({String label, int? page, Completer<SearchResults> result})>[];
  bool deferred = false;
  bool hideFirstPage = false;
  bool? requestedEnrichment;
  final branding = <String, Completer<DeArrow?>>{};

  @override
  Future<DeArrow?> getDeArrow(String videoId) =>
      (branding[videoId] ??= Completer<DeArrow?>()).future;

  @override
  Future<SearchSuggestion> getSearchSuggestion(String query) async =>
      SearchSuggestion(query, []);

  @override
  Future<SearchResults> search(String query,
      {SearchType? type,
      int? page,
      SearchSortBy? sortBy,
      SearchDate date = SearchDate.any,
      SearchDuration duration = SearchDuration.any,
      Server? serverOverride,
      bool enrichResults = true}) {
    requestedEnrichment = enrichResults;
    final result = Completer<SearchResults>();
    requests.add((
      label: '$query-${sortBy?.name}-${date.name}-${duration.name}',
      page: page,
      result: result
    ));
    if (!deferred) complete(requests.length - 1);
    return result.future;
  }

  void complete(int index, {String? title}) {
    final request = requests[index];
    if (hideFirstPage && request.page == 1) {
      final results = SearchResults()
        ..videos = List.generate(
          searchPageSize,
          (i) => Video(
              videoId: 'hidden-$i', title: 'Hidden result', filterHide: true),
        );
      request.result.complete(results);
      return;
    }
    final results = SearchResults()
      ..videos
          .add(Video(videoId: 'result-$index', title: title ?? request.label))
      ..channels.add(Channel(title ?? request.label, 'channel-$index', '', null,
          [], 0, null, null, false, null, '', null, null))
      ..playlists.add(Playlist(
          title: title ?? request.label,
          playlistId: 'PL-result-$index',
          author: '',
          videoCount: 0));
    request.result.complete(results);
  }
}

void main() {
  late _SearchService fakeService;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;
  late SearchCubit search;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(const Server(url: 'https://inv.example'));
    service = fakeService = _SearchService();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = TestPlayerCubit(PlayerState.init(null), settings);
    search = SearchCubit(
        SearchState.init(query: 'cats', showResults: true), settings);
  });

  tearDown(() async {
    await search.close();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> showTab(WidgetTester tester, SearchType type,
      {bool dark = false, Widget? body}) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SearchCubit>.value(value: search),
      ],
      child: MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: body ??
              switch (type) {
                SearchType.video => SearchVideoTab(),
                SearchType.channel => SearchChannelTab(),
                _ => SearchPlaylistTab(),
              },
        ),
      ),
    ));
    await tester.pump();
  }

  for (final tv in [false, true]) {
    testWidgets(
        'a short channel page retries its continuation and shows each upload once (TV: $tv)',
        (tester) async {
      final requests = <String?>[];
      final feed = ContinuationList<Video>((cursor) async {
        requests.add(cursor);
        if (requests.length == 2) throw StateError('Offline');
        return VideosWithContinuation([
          const Video(videoId: 'entry', title: 'Earlier upload'),
          if (cursor != null)
            const Video(videoId: 'new', title: 'Later upload'),
        ], 'next');
      });
      await showTab(tester, SearchType.video,
          body: tv
              ? TvHorizontalVideoList(paginatedVideoList: feed)
              : VideoList(paginatedVideoList: feed));
      await tester.pumpAndSettle();
      Future<void> activate(String name) async {
        final action = find.text(name);
        expect(action, findsOneWidget);
        if (tv) {
          Focus.of(tester.element(action)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(action);
        }
        await tester.pumpAndSettle();
      }

      await activate('Load more');
      expect(find.text('Earlier upload'), findsOneWidget);
      await activate('Retry');
      expect(requests, [null, 'next', 'next']);
      expect(find.text('Earlier upload'), findsOneWidget);
      expect(find.text('Later upload'), findsOneWidget);
      expect(find.text('Load more'), findsNothing);
      expect(find.text('Retry'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'search displays both cards while the first branding request stalls',
      (tester) async {
    final visibility = VisibilityDetectorController.instance;
    final previousInterval = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    addTearDown(() => visibility.updateInterval = previousInterval);
    await tester.runAsync(() => settings.setDearrow(true));
    fakeService.deferred = true;
    await showTab(tester, SearchType.video);
    expect(fakeService.requestedEnrichment, isFalse);
    fakeService.requests.single.result.complete(SearchResults()
      ..videos = [
        const Video(
            videoId: 'aaaaaaaaaaa', title: 'First result', isListed: true),
        const Video(
            videoId: 'bbbbbbbbbbb', title: 'Second result', isListed: true),
      ]);
    await tester.pumpAndSettle();
    expect(find.text('First result'), findsOneWidget);
    expect(find.text('Second result'), findsOneWidget);
    expect(fakeService.branding.keys,
        unorderedEquals(['aaaaaaaaaaa', 'bbbbbbbbbbb']));
    fakeService.branding['bbbbbbbbbbb']!.complete(DeArrow(titles: [
      DeArrowTitle(
          title: 'Second title updated',
          original: false,
          votes: 2,
          locked: false),
    ], thumbnails: []));
    await tester.pumpAndSettle();
    expect(find.text('Second title updated'), findsOneWidget);
    expect(find.text('First result'), findsOneWidget);
    fakeService.branding['aaaaaaaaaaa']!.complete(null);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'replaced and failed submissions before the first frame retry cleanly',
      (tester) async {
    await tester.runAsync(() => settings.setUseSearchHistory(false));
    fakeService.deferred = true;
    await search.search('old', selectedTab: SearchType.video);
    await search.search('new', selectedTab: SearchType.video);
    final requests = fakeService.requests;
    requests.first.result.completeError(StateError('Retired'));
    requests.last.result.completeError(StateError('Offline'));
    await tester.pump();
    await showTab(tester, SearchType.video);
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    await tester.tap(find.text('Could not fetch videos. Tap to try again.'));
    await tester.pump();
    expect(requests.map((r) => r.label), [
      'old-relevance-any-any',
      'new-relevance-any-any',
      'new-relevance-any-any'
    ]);
    expect(requests.map((r) => r.page), [1, 1, 1]);
    fakeService.complete(2, title: 'Recovered');
    await tester.pumpAndSettle();
    expect(find.text('Recovered'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('first page handoff discards results from a retired session',
      (tester) async {
    await tester.runAsync(() => settings.setUseSearchHistory(false));
    fakeService.deferred = true;
    await search.search('dogs', selectedTab: SearchType.video);
    fakeService.clearSessionCaches();
    await showTab(tester, SearchType.video);
    expect(fakeService.requests, hasLength(2));
    fakeService.complete(1, title: 'Fresh');
    fakeService.complete(0, title: 'Retired');
    await tester.pumpAndSettle();
    expect(find.text('Fresh'), findsOneWidget);
    expect(find.text('Retired'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a cache clear after handoff rejects the old page and allows retry',
      (tester) async {
    await tester.runAsync(() => settings.setUseSearchHistory(false));
    fakeService.deferred = true;
    await search.search('dogs', selectedTab: SearchType.video);
    await showTab(tester, SearchType.video);
    fakeService.clearSessionCaches();
    fakeService.complete(0, title: 'Retired result');
    await tester.pumpAndSettle();
    expect(find.text('Retired result'), findsNothing);
    expect(fakeService.requests, hasLength(1));
    await tester.tap(find.text('Could not fetch videos. Tap to try again.'));
    await tester.pump();
    expect(fakeService.requests.map((request) => request.page), [1, 1]);
    fakeService.complete(1, title: 'Retried result');
    await tester.pumpAndSettle();
    expect(find.text('Retried result'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a proxy change and return retires an in-flight search',
      (tester) async {
    await tester.runAsync(() => settings.setUseSearchHistory(false));
    fakeService.deferred = true;
    await search.search('dogs', selectedTab: SearchType.video);
    await showTab(tester, SearchType.video);
    final proxy = NetworkProxy.instance;
    final original = proxy.config;
    await tester.runAsync(() async {
      try {
        await proxy.apply(SocksProxyConfig(enabled: !original.enabled));
      } finally {
        await proxy.apply(original);
      }
    });
    fakeService.complete(0, title: 'Obsolete route');
    await tester.pumpAndSettle();
    expect(find.text('Obsolete route'), findsNothing);
    expect(fakeService.requests, hasLength(1));
    expect(search.state.showResults, isFalse);
    expect(search.canRestoreResults, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const firstServer = Server(url: 'https://inv.example', inUse: true);
  const nextServer = Server(url: 'https://next.example', inUse: true);
  for (final change in ['none', 'rename', 'account', 'proxy']) {
    test('search retry stays on the submitted connection ($change)', () async {
      await settings.setUseSearchHistory(false);
      await db.useServer(firstServer);
      app.setServer(firstServer);
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        return requests == 1
            ? http.Response('', 429, headers: {'retry-after': '1'})
            : http.Response('[]', 200);
      });
      addTearDown(client.close);
      service = Service(
          httpClient: client,
          wait: (_) async {
            if (change == 'rename') {
              await db.upsertServer(firstServer.copyWith(name: 'New label'));
            }
            if (change == 'account') await db.useServer(nextServer);
            if (change == 'proxy') {
              final proxy = NetworkProxy.instance;
              final original = proxy.config;
              try {
                await proxy.apply(SocksProxyConfig(enabled: !original.enabled));
              } finally {
                await proxy.apply(original);
              }
            }
          });
      await search.search('dogs', selectedTab: SearchType.video);
      final page =
          search.loadPage('dogs', SearchType.video, search.state.filters, 1);
      if (change == 'none' || change == 'rename') {
        await page;
        expect(requests, 2);
      } else {
        await expectLater(page, throwsA(isA<HttpRequestCancelled>()));
        expect(requests, 1);
      }
    });
  }

  for (final beforeMount in [true, false]) {
    for (final databaseOnly in [true, false]) {
      testWidgets(
          'an account switch never replays or accepts a pending query (before mount: $beforeMount, database only: $databaseOnly)',
          (tester) async {
        await tester.runAsync(() async {
          await settings.setUseSearchHistory(false);
          await db.useServer(firstServer);
          if (!databaseOnly) app.setServer(firstServer);
        });
        fakeService.deferred = true;
        await search.search('dogs', selectedTab: SearchType.video);
        await tester.idle();
        if (!beforeMount) await showTab(tester, SearchType.video);
        expect(fakeService.requests, hasLength(1));
        await tester.runAsync(() async {
          await db.useServer(nextServer);
          if (!databaseOnly) {
            app.setServer(nextServer);
            fakeService.clearSessionCaches();
          }
        });
        if (beforeMount) await showTab(tester, SearchType.video);
        expect(fakeService.requests, hasLength(1),
            reason: 'The replacement account did not receive a submission.');
        fakeService.complete(0, title: 'Retired result');
        await tester.pumpAndSettle();
        expect(find.text('Retired result'), findsNothing);
        expect(fakeService.requests, hasLength(1));
        search.editQuery();
        await tester.pump();
        await search.search('dogs', selectedTab: SearchType.video);
        await tester.idle();
        await tester.pump();
        expect(fakeService.requests.map((request) => request.page), [1, 1]);
        fakeService.complete(1, title: 'Resubmitted result');
        await tester.pumpAndSettle();
        expect(find.text('Resubmitted result'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('late results cannot retire a fresh submission of the same text',
      (tester) async {
    await tester.runAsync(() => settings.setUseSearchHistory(false));
    fakeService.deferred = true;
    await search.search('dogs', selectedTab: SearchType.video);
    await tester.idle();
    await tester.runAsync(() => db.useServer(nextServer));
    await search.search('cats', selectedTab: SearchType.video);
    await tester.idle();
    await search.search('dogs', selectedTab: SearchType.video);
    await showTab(tester, SearchType.video);
    expect(fakeService.requests, hasLength(3));
    fakeService.complete(0, title: 'Retired result');
    fakeService.complete(1, title: 'Intermediate result');
    await tester.pump();
    fakeService.complete(2, title: 'Fresh result');
    await tester.pumpAndSettle();
    expect(find.text('Retired result'), findsNothing);
    expect(find.text('Intermediate result'), findsNothing);
    expect(find.text('Fresh result'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<ScrollController> completeVideoPage(WidgetTester tester) async {
    fakeService.requests.single.result.complete(SearchResults()
      ..videos = [
        for (var i = 0; i < searchPageSize; i++)
          Video(videoId: 'video-$i', title: 'Match $i'),
      ]);
    await tester.pumpAndSettle();
    final controller =
        tester.widget<GridView>(find.byType(GridView)).controller!;
    expect(controller.position.maxScrollExtent, greaterThan(0));
    return controller;
  }

  Future<ScrollController> showFullVideoPage(WidgetTester tester,
      {Widget? body}) async {
    fakeService.deferred = true;
    await showTab(tester, SearchType.video, body: body);
    return completeVideoPage(tester);
  }

  for (final editing in [true, false]) {
    testWidgets(
        'returning to video results resumes a pending bottom page (edit: $editing)',
        (tester) async {
      await tester.runAsync(() => settings.setUseSearchHistory(false));
      final router = RootStackRouter.build(routes: [
        AutoRoute(page: SearchRoute.page, path: '/', children: [
          AutoRoute(page: SearchVideoRoute.page),
          AutoRoute(page: SearchChannelRoute.page),
          AutoRoute(page: SearchPlaylistRoute.page),
        ]),
      ]);
      addTearDown(router.dispose);
      fakeService.deferred = true;
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp.router(
          routerConfig: router.config(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'cats');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.idle();
      final controller = await completeVideoPage(tester);
      final requests = fakeService.requests;
      controller.jumpTo(controller.position.maxScrollExtent);
      if (editing) {
        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
        expect(requests, hasLength(1));
        await tester.tap(find.byType(BackButton));
      } else {
        await tester.tap(find.widgetWithText(ChoiceChip, 'Channels'));
        await tester.pump(Duration.zero);
        await tester.pump();
        expect(requests.map((r) => r.page), [1, 1]);
        fakeService.complete(1);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, 'Videos'));
      }
      await tester.pump();
      await tester.pump(Duration.zero);
      expect(requests.map((r) => r.page), editing ? [1, 2] : [1, 1, 2]);
      fakeService.complete(requests.length - 1);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('video search bottom starts one page on the next event turn',
      (tester) async {
    final controller = await showFullVideoPage(tester);
    final requests = fakeService.requests;
    final end = controller.position.maxScrollExtent;
    controller.jumpTo(end * .95);
    controller.jumpTo(end);
    await tester.pump(Duration.zero);
    final nextTurn = requests.length;
    await tester.pump(const Duration(milliseconds: 499));
    final beforeDeadline = requests.length;
    await tester.pump(const Duration(milliseconds: 1));
    expect([nextTurn, beforeDeadline, requests.length], [2, 2, 2]);
    expect(requests.map((request) => request.page), [1, 2]);
    requests.last.result.completeError(StateError('Offline'));
    await tester.pumpAndSettle();
    controller.jumpTo(0);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 501));
    expect(requests, hasLength(2));
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(requests.map((request) => request.page), [1, 2, 2]);
    fakeService.complete(2, title: 'Recovered');
    await tester.pumpAndSettle();
    expect(find.text('Recovered'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('video search bottom cancels on reversal and teardown',
      (tester) async {
    final controller = await showFullVideoPage(tester);
    final end = controller.position.maxScrollExtent;
    controller.jumpTo(end);
    controller.jumpTo(0);
    await tester.pump(const Duration(milliseconds: 501));
    expect(fakeService.requests, hasLength(1));
    controller.jumpTo(end);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 501));
    expect(fakeService.requests, hasLength(1));
  });

  testWidgets('video search near the bottom still debounces', (tester) async {
    final controller = await showFullVideoPage(tester);
    final end = controller.position.maxScrollExtent;
    controller.jumpTo(end);
    controller.jumpTo(end * .95);
    await tester.pump(const Duration(milliseconds: 499));
    expect(fakeService.requests, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    expect(fakeService.requests.map((request) => request.page), [1, 2]);
    fakeService.complete(1);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('video search rechecks the visible range after a resize',
      (tester) async {
    final controller = await showFullVideoPage(tester);
    final position = controller.position;
    final end = position.maxScrollExtent;
    controller.jumpTo(end * .95);
    position.applyContentDimensions(0, end * 2);
    await tester.pump(const Duration(milliseconds: 500));
    expect(fakeService.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a new video grid position can replace a pending bottom page',
      (tester) async {
    final controller = await showFullVideoPage(tester);
    final original = controller.position;
    controller.jumpTo(original.maxScrollExtent);
    controller.detach(original);
    final replacement = controller.createScrollPosition(
        original.physics, original.context, null);
    try {
      controller.attach(replacement);
      replacement.applyViewportDimension(original.viewportDimension);
      replacement.applyContentDimensions(0, original.maxScrollExtent);
      replacement.jumpTo(replacement.maxScrollExtent);
      await tester.pump(Duration.zero);
      expect(fakeService.requests.map((r) => r.page), [1, 2]);
      fakeService.complete(1);
    } finally {
      controller.detach(replacement);
      controller.attach(original);
      replacement.dispose();
    }
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final edit in [true, false]) {
    testWidgets('video search bottom cancels before rebuild (editing: $edit)',
        (tester) async {
      final controller = await showFullVideoPage(tester);
      controller.jumpTo(controller.position.maxScrollExtent);
      if (edit) {
        search.editQuery();
      } else {
        search.onFiltersChanged(
            search.state.filters.copyWith(date: SearchDate.week));
      }
      await tester.idle();
      expect(fakeService.requests, hasLength(1));
      await tester.pump(Duration.zero);
      final requests = fakeService.requests;
      expect(requests.map((r) => r.page), edit ? [1] : [1, 1]);
      if (!edit) {
        expect(requests.last.label, 'cats-relevance-week-any');
        fakeService.complete(1);
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('video search bottom gives way to a refresh', (tester) async {
    final controller = await showFullVideoPage(tester);
    controller.jumpTo(controller.position.maxScrollExtent);
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump(Duration.zero);
    expect(fakeService.requests.map((r) => r.page), [1, 1]);
    fakeService.complete(1);
    await tester.pumpAndSettle();
    await refresh;
    expect(fakeService.requests, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('other on-demand grids keep their delay at the bottom',
      (tester) async {
    final list = PageBasedPaginatedList<Video>.onDemand(
      maxResults: searchPageSize,
      getPage: (page) async {
        final result = await fakeService.search('cats', page: page);
        return result.pageOf(result.videos);
      },
    );
    final controller = await showFullVideoPage(tester,
        body: VideoList(paginatedVideoList: list));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 499));
    expect(fakeService.requests, hasLength(1));
    await tester.pump(const Duration(milliseconds: 1));
    expect(fakeService.requests.map((request) => request.page), [1, 2]);
    fakeService.complete(1);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pagination cannot send a submitted query to a new account',
      (tester) async {
    await tester.runAsync(() async {
      await settings.setUseSearchHistory(false);
      await db.useServer(firstServer);
    });
    fakeService.deferred = true;
    await search.search('dogs', selectedTab: SearchType.video);
    await showTab(tester, SearchType.video);
    fakeService.requests.single.result.complete(
        SearchResults(rawCount: searchPageSize)
          ..videos.add(const Video(videoId: 'first', title: 'First page')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => db.useServer(nextServer));
    await tester.tap(find.text('Load more'));
    await tester.pump();
    expect(fakeService.requests.map((request) => request.page), [1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('switching Search layouts keeps the loaded results controller',
      (tester) async {
    await showTab(tester, SearchType.video);
    await tester.pumpAndSettle();
    final controller =
        tester.widget<GridView>(find.byType(GridView)).controller;
    expect(find.byType(CompactVideo), findsNothing);

    await tester.runAsync(search.toggleResultLayout);
    await tester.pumpAndSettle();
    expect(find.byType(CompactVideo), findsOneWidget);
    expect(find.text('cats-relevance-any-any'), findsOneWidget);
    expect(fakeService.requests, hasLength(1));
    expect(
        tester.widget<GridView>(find.byType(GridView)).controller, controller);

    final reopened = SearchCubit(SearchState.init(), settings);
    expect(reopened.compactResults.value, isTrue);
    await reopened.close();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'video search pages past skipped rows and refreshes page one before requesting more',
      (tester) async {
    fakeService.deferred = true;
    await showTab(tester, SearchType.video);
    final requests = fakeService.requests;
    Iterable<int?> pages() => requests.map((request) => request.page);
    Future<void> completePage(String title, {bool full = true}) async {
      requests.last.result.complete(
          SearchResults(rawCount: full ? searchPageSize : 1)
            ..videos.add(Video(videoId: title, title: title)));
      await tester.pumpAndSettle();
    }

    await completePage('Original');
    await tester.tap(find.text('Load more'));
    await tester.pump();
    await completePage('Older', full: false);
    expect(pages(), [1, 2]);
    expect(find.text('Load more'), findsNothing);

    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    expect(pages(), [1, 2, 1]);
    expect(find.text('Original'), findsOneWidget);
    await completePage('Fresh');
    expect(pages(), [1, 2, 1]);
    await refresh;
    expect(find.text('Original'), findsNothing);
    expect(find.text('Older'), findsNothing);
    expect(find.text('Fresh'), findsOneWidget);

    await tester.tap(find.text('Load more'));
    await tester.pump();
    requests.last.result.completeError(StateError('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('Fresh'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(pages(), [1, 2, 1, 2, 2]);
    await completePage('Recovered', full: false);
    expect(find.text('Fresh'), findsOneWidget);
    expect(find.text('Recovered'), findsOneWidget);
    expect(find.text('Load more'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('video search can page past locally hidden results',
      (tester) async {
    fakeService.hideFirstPage = true;
    await showTab(tester, SearchType.video);
    await tester.pumpAndSettle();
    expect(find.text('Hidden result'), findsNothing);
    expect(fakeService.requests.map((request) => request.page), [1]);

    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();

    expect(fakeService.requests.map((request) => request.page), [1, 2]);
    expect(find.text('cats-relevance-any-any'), findsOneWidget);
    expect(find.text('Hidden result'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a failed video search page retains earlier matches and retries the same query and page',
      (tester) async {
    fakeService.deferred = true;
    await showTab(tester, SearchType.video);
    final requests = fakeService.requests;
    requests.single.result.complete(SearchResults()
      ..videos = [
        for (var i = 0; i < searchPageSize; i++)
          Video(
              videoId: 'result-$i',
              title: 'Previous match $i',
              filterHide: i != 0),
      ]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load more'));
    await tester.pump();
    requests.last.result.completeError(StateError('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('Previous match 0'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(requests.map((r) => r.page), [1, 2, 2]);
    expect(requests.map((r) => r.label).toSet(), {'cats-relevance-any-any'});
    requests.last.result.complete(SearchResults()
      ..videos = [
        const Video(videoId: 'result-0', title: 'Previous match 0'),
        const Video(videoId: 'result-new', title: 'New match'),
      ]);
    await tester.pumpAndSettle();
    expect(find.text('Previous match 0'), findsOneWidget);
    expect(find.text('New match'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final type in [SearchType.channel, SearchType.playlist]) {
    testWidgets('overlapping search pages keep one ${type.name} card per ID',
        (tester) async {
      fakeService.deferred = true;
      await showTab(tester, type);
      Future<void> complete(List<String> titles, {required int count}) async {
        final results = SearchResults(rawCount: count);
        for (final title in titles) {
          final id = title.split(' ').first;
          results.channels.add(Channel(title, 'channel-$id', '', null, [], 0,
              null, null, false, null, '', null, null));
          results.playlists.add(Playlist(
              title: title, playlistId: 'PL-$id', author: '', videoCount: 0));
        }
        fakeService.requests.last.result.complete(results);
        await tester.pumpAndSettle();
      }

      await complete(['First result'], count: searchPageSize);
      await tester.tap(find.text('Load more'));
      await tester.pump();
      await complete(['First repeated', 'Second result'], count: 2);
      expect(fakeService.requests.map((r) => r.page), [1, 2]);
      expect(find.text('First result'), findsOneWidget);
      expect(find.text('Second result'), findsOneWidget);
      expect(find.text('First repeated'), findsNothing);
      expect(find.text('Load more'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('overlapping search stops a repeated full page and resets on refresh',
      () async {
    final pages = <int>[];
    const a = Video(videoId: 'a');
    const b = Video(videoId: 'b');
    const c = Video(videoId: 'c');
    final list = PageBasedPaginatedList<Video>.onDemand(
      maxResults: 2,
      getPage: (page) async {
        pages.add(page);
        final rows = switch (page) {
          1 => [a, b],
          2 => <Video>[], // All rows skipped by the parser.
          3 => [b, c],
          _ => [c, b],
        };
        return (items: rows, rawCount: 2);
      },
    );
    expect(await list.getItems(), [a, b]);
    expect(await list.getMoreItems(), isEmpty);
    expect(list.getHasMore(), isTrue);
    expect(await list.getMoreItems(), [c]);
    expect(list.getHasMore(), isTrue);
    expect(await list.getMoreItems(), isEmpty);
    expect(list.getHasMore(), isFalse);
    expect(await list.refresh(), [a, b]);
    expect(list.getHasMore(), isTrue);
    expect(pages, [1, 2, 3, 4, 1]);
  });

  test('overlapping search retains IDs after a failed refresh and skipped rows',
      () async {
    const a = Video(videoId: 'a');
    const b = Video(videoId: 'b');
    var fail = false;
    final list = PageBasedPaginatedList<Video>.onDemand(
      maxResults: 2,
      getPage: (page) async {
        if (fail) throw StateError('offline');
        return switch (page) {
          1 => (items: [a, a], rawCount: 2),
          2 => (items: [a], rawCount: 2),
          _ => (items: [a, b], rawCount: 2),
        };
      },
    );
    expect(await list.getItems(), [a]);
    expect(list.getHasMore(), isTrue);
    expect(await list.getMoreItems(), isEmpty);
    expect(list.getHasMore(), isTrue);
    fail = true;
    await expectLater(list.refresh(), throwsStateError);
    fail = false;
    expect(list.page, 2);
    expect(await list.getMoreItems(), [b]);
  });

  testWidgets('creator search renders an actionable card without eager follows',
      (tester) async {
    await showTab(tester, SearchType.channel);
    await tester.pumpAndSettle();
    expect(find.byType(SearchChannelHeroCard), findsOneWidget);
    expect(find.text('Go to channel'), findsOneWidget);
    expect(find.byType(SubscribeButton), findsNothing);
    expect(fakeService.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('tapping a filter label selects it and confirmation applies it',
      (tester) async {
    SearchFiltersState? applied;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SearchFiltersButton(
          initialFilters: const SearchFiltersState(),
          onChanged: (filters) => applied = filters,
        ),
      ),
    ));
    final locals =
        AppLocalizations.of(tester.element(find.byType(SearchFiltersButton)))!;
    await tester.tap(find.byTooltip(locals.searchFilterOptions));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SearchDate.week.getLabel(locals)));
    await tester.pumpAndSettle();
    expect(applied, isNull);
    await tester.tap(find.text(locals.ok));
    await tester.pumpAndSettle();

    expect(applied?.date, SearchDate.week);
    expect(applied?.duration, SearchDuration.any);
    expect(applied?.sortBy, SearchSortBy.relevance);
  });

  for (final type in [
    SearchType.video,
    SearchType.channel,
    SearchType.playlist
  ]) {
    testWidgets('${type.name} results reload only when search criteria change',
        (tester) async {
      await showTab(tester, type);
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(1));
      expect(find.text('cats-relevance-any-any'), findsOneWidget);

      await showTab(tester, type, dark: true);
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(1),
          reason: 'A theme rebuild must preserve loaded results');
      expect(find.text('cats-relevance-any-any'), findsOneWidget);

      search.onFiltersChanged(
          search.state.filters.copyWith(sortBy: SearchSortBy.views));
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(2));
      expect(find.text('cats-views-any-any'), findsOneWidget);
      expect(find.text('cats-relevance-any-any'), findsNothing);

      search.onFiltersChanged(
          search.state.filters.copyWith(date: SearchDate.week));
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(3));
      expect(find.text('cats-views-week-any'), findsOneWidget);

      search.onFiltersChanged(
          search.state.filters.copyWith(duration: SearchDuration.long));
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(4));
      expect(find.text('cats-views-week-long'), findsOneWidget);

      search.state.queryController.text = 'dogs';
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(4),
          reason: 'Editing keeps the submitted results and scroll state');
      expect(find.text('cats-views-week-long'), findsOneWidget);

      await tester.runAsync(() => search.search('dogs'));
      await tester.pumpAndSettle();
      expect(fakeService.requests, hasLength(5));
      expect(find.text('dogs-views-week-long'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        '${type.name} restarts the current query when the browsing country changes',
        (tester) async {
      fakeService.deferred = true;
      await showTab(tester, type);
      expect(fakeService.requests, hasLength(1));
      fakeService.complete(0, title: 'Original country');
      await tester.pumpAndSettle();
      expect(find.text('Original country'), findsOneWidget);
      await tester.runAsync(() => settings.selectCountry('Canada'));
      await tester.pump();
      expect(fakeService.requests, hasLength(2));
      expect(fakeService.requests.last.page, 1);
      expect(find.text('Original country'), findsNothing);
      fakeService.complete(1, title: 'Canadian result');
      await tester.pumpAndSettle();
      expect(find.text('Canadian result'), findsOneWidget);
    });

    testWidgets('${type.name} ignores results for replaced criteria',
        (tester) async {
      fakeService.deferred = true;
      await showTab(tester, type);
      expect(fakeService.requests, hasLength(1));
      search.onFiltersChanged(
          search.state.filters.copyWith(date: SearchDate.week));
      await tester.pump();
      expect(fakeService.requests, hasLength(2));
      fakeService.complete(1);
      await tester.pumpAndSettle();
      expect(find.text('cats-relevance-week-any'), findsOneWidget);

      fakeService.complete(0);
      await tester.pumpAndSettle();
      expect(find.text('cats-relevance-any-any'), findsNothing);
      expect(find.text('cats-relevance-week-any'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
