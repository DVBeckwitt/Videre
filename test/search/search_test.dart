import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/network/content_link.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/router.dart';
import 'package:clipious/search/models/db/search_history_item.dart';
import 'package:clipious/search/models/search_date.dart';
import 'package:clipious/search/models/search_duration.dart';
import 'package:clipious/search/models/search_results.dart';
import 'package:clipious/search/models/search_sort_by.dart';
import 'package:clipious/search/models/search_suggestion.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/search/states/search.dart';
import 'package:clipious/search/views/components/search_history_matching.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _PasteTrackingApp extends TestAppCubit {
  _PasteTrackingApp(super.initialState);

  final pastes = <String>[];

  @override
  Future<PastedLinkAction> submitPastedAppLink(String text,
      {bool music = false,
      Future<bool?> Function()? chooseOpen,
      bool Function()? isCurrent}) async {
    pastes.add(text);
    return PastedLinkAction.handled;
  }
}

class _SuggestionsService extends Service {
  final requests = <({String query, Completer<SearchSuggestion> response})>[];
  final searches = <(String, SearchType?)>[];

  @override
  Future<SearchSuggestion> getSearchSuggestion(String query) {
    final response = Completer<SearchSuggestion>();
    requests.add((query: query, response: response));
    return response.future;
  }

  void complete(int index) {
    final request = requests[index];
    request.response.complete(
        SearchSuggestion(request.query, ['${request.query} suggestion']));
  }

  @override
  Future<SearchResults> search(String query,
      {SearchType? type,
      int? page,
      SearchSortBy? sortBy,
      SearchDate date = SearchDate.any,
      SearchDuration duration = SearchDuration.any,
      Server? serverOverride,
      bool enrichResults = true}) async {
    searches.add((query, type));
    return SearchResults();
  }
}

void main() {
  late _SuggestionsService suggestions;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late SearchCubit search;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    service = suggestions = _SuggestionsService();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    search = SearchCubit(SearchState.init(query: 'cats'), settings);
  });

  tearDown(() async {
    if (!search.isClosed) await search.close();
    await settings.close();
    await app.close();
    RecommendationService.forgetProfile(db, db.profileId);
    await db.close();
  });

  test('search history remembers submitted queries by default', () async {
    await search.search('cats');
    final reopened = SearchCubit(SearchState.init(), settings);
    addTearDown(reopened.close);
    expect(reopened.state.searchHistory, ['cats']);

    await settings.setUseSearchHistory(false);
    search.state.queryController.text = 'birds';
    await search.search('birds');
    expect(search.state.searchHistory, isEmpty);
    expect(db.getSearchHistory(), ['cats']);
  });

  test('a routed search treats a URL-shaped query as search text', () async {
    const query = 'https://instance.example/watch?v=dQw4w9WgXcQ';
    final routeApp = _PasteTrackingApp(AppState(0, null, HomeLayout()));
    routeApp.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    final routeSettings = TestSettingsCubit(SettingsState.init(), routeApp);
    await routeSettings.setUseSearchHistory(false);
    final routed = SearchCubit(
        SearchState.init(query: query, searchNow: true), routeSettings);
    try {
      expect(routeApp.pastes, isEmpty);
      expect(routed.submittedQuery, query);
      expect(routed.state.showResults, isTrue);

      await routed.search(query);
      expect(routeApp.pastes, [query]);
    } finally {
      await routed.close();
      await routeSettings.close();
      await routeApp.close();
    }
  });

  test('typed history keeps prefix matches ahead of substring matches', () {
    final history = ['wild horses', 'Horse care', 'A horse', 'horses', 'cats'];
    expect(recentOrMatchingSearches(history, ' HORSE '),
        ['Horse care', 'horses', 'wild horses', 'A horse']);
    expect(recentOrMatchingSearches(history, ' '), history);
  });

  testWidgets('voice draft corrections stay local until submit, clear or Back',
      (tester) async {
    await tester.runAsync(() => search.search('cats'));
    final field = search.state.queryController;
    field.text = 'typed';
    search.fillVoiceDraft('river trail');
    expect(search.state.showResults, isFalse);
    field.text = 'river trails';
    await tester.pump(const Duration(seconds: 1));
    expect(suggestions.requests, isEmpty);
    expect(search.state.searchHistory, ['cats']);
    expect(search.restoreResults(), isTrue);
    expect(field.text, 'cats');
    field.text = 'dogs';
    await tester.pump(const Duration(seconds: 1));
    expect(suggestions.requests.single.query, 'dogs');
    search.fillVoiceDraft('new river');
    suggestions.complete(0);
    await tester.pump();
    expect(search.state.suggestions, isEmpty);
    search.searchCleared();
    field.text = 'owls';
    await tester.pump(const Duration(seconds: 1));
    expect(suggestions.requests.last.query, 'owls');
    suggestions.complete(1);
    await tester.pump();
    search.fillVoiceDraft('morning');
    await tester.runAsync(() => search.search(field.text));
    expect(search.submittedQuery, 'morning');
    field.text = 'evening';
    await tester.pump(const Duration(seconds: 1));
    expect(suggestions.requests.last.query, 'evening');
    suggestions.complete(2);
    await tester.pump();
  });

  testWidgets('moving the caret keeps submitted results visible',
      (tester) async {
    await tester.runAsync(() => search.search('cats'));
    search.state.queryController.selection =
        const TextSelection.collapsed(offset: 2);
    expect(search.state.showResults, isTrue);
    await tester.pump(const Duration(milliseconds: 500));
    expect(suggestions.requests, isEmpty);
  });

  testWidgets('older suggestions cannot replace the current query',
      (tester) async {
    search.state.queryController.text = 'dogs';
    await tester.pump(const Duration(milliseconds: 500));
    search.state.queryController.text = 'birds';
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(1);
    await tester.pump();
    suggestions.complete(0);
    await tester.pump();
    expect(search.state.suggestions, ['birds suggestion']);
  });

  testWidgets('pasted instance addresses do not become suggestion queries',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(
          const Server(url: 'https://instance.example/iv', inUse: true));
      await db.upsertServer(const Server(url: 'https://saved.example'));
      await app.initState();
    });
    for (final base in [
      'https://instance.example/iv',
      'https://saved.example',
      'https://foreign.example',
    ]) {
      search.state.queryController.text = '$base/watch?v=dQw4w9WgXcQ&t=42';
      await tester.pump(const Duration(milliseconds: 600));
      expect(suggestions.requests, isEmpty, reason: base);
    }
  });

  testWidgets('suggestion errors leave typing and submitting usable',
      (tester) async {
    search.state.queryController.text = 'dogs';
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.requests.single.response.completeError(Exception('offline'));
    await tester.pump();
    expect(search.state.suggestions, isEmpty);
    search.state.queryController.text = 'birds';
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(1);
    await tester.pump();
    expect(search.state.suggestions, ['birds suggestion']);
    await tester.runAsync(() => search.search('birds'));
    expect(search.state.showResults, isTrue);
  });

  testWidgets('Distraction Free cancels suggestions before the debounce fires',
      (tester) async {
    search.state.queryController.text = 'dogs';
    await tester.pump(const Duration(milliseconds: 250));
    await tester.runAsync(() => settings.setDistractionFreeMode(true));
    await tester.pump(const Duration(milliseconds: 250));
    expect(suggestions.requests, isEmpty);
  });

  testWidgets('a suggestion started before Distraction Free stays retired',
      (tester) async {
    search.state.queryController.text = 'dogs';
    await tester.pump(const Duration(milliseconds: 500));
    expect(suggestions.requests, hasLength(1));
    await tester.runAsync(() => settings.setDistractionFreeMode(true));
    await tester.pump();
    await tester.runAsync(() => settings.setDistractionFreeMode(false));
    await tester.pump();
    suggestions.complete(0);
    await tester.pump();
    expect(search.state.suggestions, isEmpty);
    expect(suggestions.requests, hasLength(1));
    search.state.queryController.text = 'birds';
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(1);
    await tester.pump();
    expect(search.state.suggestions, ['birds suggestion']);
  });

  for (final action in [
    'current',
    'clear',
    'edit',
    'submit',
    'close',
    'Distraction Free'
  ]) {
    testWidgets('suggestion retry honors the current draft ($action)',
        (tester) async {
      await tester.runAsync(() => db
          .upsertServer(const Server(url: 'https://inv.example', inUse: true)));
      final queries = <String>[];
      final client = MockClient((request) async {
        final query = request.url.queryParameters['q']!;
        queries.add(query);
        if (queries.length == 1) {
          return http.Response('', 429, headers: {'retry-after': '1'});
        }
        return http.Response(
            '{"query":"$query","suggestions":["$query suggestion"]}', 200);
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      search.state.queryController.text = 'dogs';
      await tester.pump(const Duration(milliseconds: 500));
      expect(queries, ['dogs']);
      switch (action) {
        case 'clear':
          search.searchCleared();
        case 'edit':
          search.state.queryController.text = 'birds';
        case 'submit':
          await tester.runAsync(() => search.search('dogs'));
        case 'close':
          await search.close();
        case 'Distraction Free':
          await tester.runAsync(() => settings.setDistractionFreeMode(true));
      }
      await tester.pump(const Duration(seconds: 1));
      final expected = switch (action) {
        'current' => 'dogs',
        'edit' => 'birds',
        _ => null,
      };
      expect(queries, ['dogs', if (expected != null) expected]);
      expect(search.state.suggestions,
          [if (expected != null) '$expected suggestion']);
    });
  }

  testWidgets('closing cancels suggestions that have not started',
      (tester) async {
    search.state.queryController.text = 'dogs';
    await search.close();
    await tester.pump(const Duration(milliseconds: 500));
    expect(suggestions.requests, isEmpty);
  });

  testWidgets('closing ignores suggestions already in flight', (tester) async {
    search.state.queryController.text = 'dogs';
    await tester.pump(const Duration(milliseconds: 500));
    await search.close();
    suggestions.complete(0);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('each search owns its pending suggestions', (tester) async {
    final second = SearchCubit(SearchState.init(), settings);
    addTearDown(second.close);
    search.state.queryController.text = 'dogs';
    second.state.queryController.text = 'birds';
    await tester.pump(const Duration(milliseconds: 500));
    expect(suggestions.requests.map((request) => request.query),
        ['dogs', 'birds']);
    suggestions.complete(0);
    suggestions.complete(1);
    await tester.pump();
  });

  testWidgets('clearing removes suggestions without requesting an empty query',
      (tester) async {
    search.state.queryController.text = 'dogs';
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(0);
    await tester.pump();
    expect(search.searchCleared(), isFalse);
    expect(search.state.suggestions, isEmpty);
    await tester.pump(const Duration(milliseconds: 500));
    expect(suggestions.requests, hasLength(1));
  });

  Future<void> mountSearch(WidgetTester tester) async {
    final router = RootStackRouter.build(routes: [
      AutoRoute(page: SearchRoute.page, path: '/', children: [
        AutoRoute(page: SearchVideoRoute.page),
        AutoRoute(page: SearchChannelRoute.page),
        AutoRoute(page: SearchPlaylistRoute.page),
      ]),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
      value: settings,
      child: MaterialApp.router(
        routerConfig: router.config(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('phone dispatches a new search before building results once',
      (tester) async {
    await tester.runAsync(() async {
      await settings.setUseSearchHistory(false);
      await db
          .upsertServer(const Server(url: 'https://inv.example', inUse: true));
    });
    final requests = <(String, String?, String?, String?)>[];
    final client = MockClient((request) async {
      final params = request.url.queryParameters;
      requests
          .add((request.url.path, params['q'], params['type'], params['page']));
      return http.Response('[]', 200);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    await mountSearch(tester);
    await tester.enterText(find.byType(TextField), 'first');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.idle();
    expect(requests, [(urlSearch, 'first', 'video', '1')],
        reason: 'The first page should already be loading before a frame.');
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Channels'));
    await tester.pumpAndSettle();
    requests.clear();

    await tester.enterText(find.byType(TextField), 'second');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.idle();
    expect(requests, [(urlSearch, 'second', 'channel', '1')]);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'second');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(requests, [(urlSearch, 'second', 'channel', '1')],
        reason: 'Submitting unchanged criteria retains the mounted list.');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone search loads new criteria only on the selected tab',
      (tester) async {
    await tester.runAsync(() => settings.setUseSearchHistory(false));
    await mountSearch(tester);
    Future<void> submit(String query) async {
      await tester.enterText(find.byType(TextField), query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    Future<void> select(String label) async {
      await tester.tap(find.widgetWithText(ChoiceChip, label));
      await tester.pumpAndSettle();
    }

    await submit('first');
    await select('Channels');
    await select('Playlists');
    await select('Videos');
    expect(suggestions.searches, [
      ('first', SearchType.video),
      ('first', SearchType.channel),
      ('first', SearchType.playlist),
    ]);
    suggestions.searches.clear();
    await submit('second');
    expect(suggestions.searches, [('second', SearchType.video)]);
    await select('Channels');
    await select('Videos');
    await select('Channels');
    expect(suggestions.searches, [
      ('second', SearchType.video),
      ('second', SearchType.channel),
    ]);
    suggestions.searches.clear();
    await submit('third');
    expect(suggestions.searches, [('third', SearchType.channel)]);
    await select('Playlists');
    suggestions.searches.clear();
    await tester.runAsync(() => settings.selectCountry('Germany'));
    await tester.pumpAndSettle();
    expect(suggestions.searches, [('third', SearchType.playlist)]);
    await select('Videos');
    suggestions.searches.clear();
    await tester.tap(find.byType(FilterChip));
    await tester.pumpAndSettle();
    expect(suggestions.searches, [('third', SearchType.video)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('turning on Distraction Free removes visible remote suggestions',
      (tester) async {
    await tester.runAsync(
        () => db.addToSearchHistory(SearchHistoryItem('dogs history', 1)));
    await mountSearch(tester);
    await tester.enterText(find.byType(TextField), 'dogs');
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(0);
    await tester.pumpAndSettle();
    expect(find.text('dogs suggestion'), findsOneWidget);
    await tester.runAsync(() => settings.setDistractionFreeMode(true));
    await tester.pumpAndSettle();
    expect(find.text('dogs suggestion'), findsNothing);
    expect(find.text('dogs history'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'dogs'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone builds matching history only while editing',
      (tester) async {
    const entry = 'dogs history';
    await tester
        .runAsync(() => db.addToSearchHistory(SearchHistoryItem(entry, 1)));
    await mountSearch(tester);
    await tester.enterText(find.byType(TextField), 'dogs');
    await tester.pump();
    expect(find.text(entry), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text(entry, skipOffstage: false), findsNothing);
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(find.text(entry), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone history follows edits when suggestions are disabled',
      (tester) async {
    const entry = 'saved history entry';
    await tester.runAsync(() async {
      await db.addToSearchHistory(SearchHistoryItem(entry, 1));
      await settings.setDistractionFreeMode(true);
    });
    await mountSearch(tester);
    expect(find.text(entry), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'cats');
    await tester.pumpAndSettle();
    expect(find.text(entry), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.text(entry), findsOneWidget);
    expect(suggestions.requests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'choosing a suggestion dismisses the keyboard and clearing refocuses',
      (tester) async {
    await mountSearch(tester);
    await tester.enterText(find.byType(TextField), 'dogs');
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('dogs suggestion'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isFalse);
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.controller.text, isEmpty);
    expect(field.focusNode.hasFocus, isTrue);

    await tester.enterText(find.byType(TextField), 'birds');
    await tester.pump(const Duration(milliseconds: 500));
    suggestions.complete(1);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Fill search field'));
    await tester.pumpAndSettle();
    expect(field.controller.text, 'birds suggestion');
    expect(field.focusNode.hasFocus, isTrue);
    expect(find.text('Videos'), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(field.controller.text, 'dogs suggestion');
    expect(field.focusNode.hasFocus, isFalse);
    expect(find.text('Videos'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
