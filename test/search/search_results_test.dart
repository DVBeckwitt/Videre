import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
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
