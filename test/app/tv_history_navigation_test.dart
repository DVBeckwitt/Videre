import 'package:clipious/app/states/app.dart';
import 'package:clipious/app/views/components/session_focus_guard.dart';
import 'package:clipious/app/views/tv/screens/tv_home.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/home/views/components/flow_video_home.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app;
import 'package:clipious/player/states/player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/tv/screens/history.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../podcasts/fake_podcast_player.dart';
import '../test_settings_cubit.dart';
import '../home/regional_feeds.dart';

class _Player extends Cubit<PlayerState> implements PlayerCubit {
  _Player() : super(PlayerState.init(null));

  @override
  final podcasts = FakePodcastPlayer();

  @override
  bool canPlayVideoOnInstance(Video video) => false;

  @override
  Future<void> close() async {
    podcasts.dispose();
    await super.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _App extends Cubit<AppState> implements AppCubit {
  _App() : super(AppState(0, null, HomeLayout()));

  @override
  bool get isLoggedIn => false;

  void setSessionState(AppState value) => emit(value);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service extends Service {
  @override
  Future<bool> isLoggedIn() async => false;

  @override
  Future<List<Video>> getTrending(
          {String? type, bool enrichResults = true}) async =>
      [];

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Service originalService;
  late bool originalIsTv;
  late _App appCubit;
  late TestSettingsCubit settings;
  late _Player player;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('videre/recommendations'),
            (_) async => throw MissingPluginException());
    originalService = service;
    service = _Service();
    originalIsTv = app.isTv;
    app.isTv = true;
    db = await SembastSqfDb.createInMemory();
    appCubit = _App();
    settings = TestSettingsCubit(SettingsState.init(), appCubit);
    player = _Player();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('videre/recommendations'), null);
    await settings.close();
    await player.close();
    await appCubit.close();
    await db.close();
    service = originalService;
    app.isTv = originalIsTv;
  });

  Future<void> mount(WidgetTester tester, Size size,
      {AppRouter? router}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget guard(BuildContext context, Widget? child) =>
        BlocBuilder<AppCubit, AppState>(
          builder: (context, state) => SessionFocusGuard(
            blocked: state.globalLoading || state.sessionRecoveryRequired,
            restoreFocus: true,
            child: KeyedSubtree(
                key: ValueKey(state.sessionRevision), child: child!),
          ),
        );
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: appCubit),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: router != null
          ? MaterialApp.router(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: guard,
              routerConfig: router.config(),
            )
          : MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: guard,
              home: const TvHomeScreen(),
            ),
    ));
    await tester.pumpAndSettle();
    if (router != null) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
    }
  }

  testWidgets(
      'TV Home refreshes only Trending when the browsing country changes',
      (tester) async {
    final feeds = RegionalFeeds();
    service = feeds;
    await mount(tester, const Size(1280, 720));
    expect(find.text('Trending in US'), findsOneWidget);

    await tester.runAsync(() => settings.selectCountry('Canada'));
    await tester.pump();
    expect(feeds.countries, ['US', 'CA']);
    expect(find.text('Trending in US'), findsNothing);

    await tester.runAsync(() => settings.selectCountry('Germany'));
    await tester.pumpAndSettle();
    expect(find.text('Trending in DE'), findsOneWidget);
    feeds.canada.complete(const [
      Video(videoId: 'trending-CA', title: 'Trending in CA', author: 'Creator'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Trending in CA'), findsNothing);
    expect(find.text('Trending in DE'), findsOneWidget);

    await tester.runAsync(() => settings.setRememberVideoQuality(true));
    await tester.pumpAndSettle();
    expect(feeds.countries, ['US', 'CA', 'DE']);
    expect(feeds.popularRequests, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV remote opens History and Back returns to its menu item',
      (tester) async {
    await mount(tester, const Size(1280, 720));
    final historyIcon = find.byIcon(Icons.history);
    Focus.of(tester.element(historyIcon)).requestFocus();
    await tester.pumpAndSettle();
    expect(find.text('History'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(TvHistoryScreen), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TvHistoryScreen), findsNothing);
    expect(Focus.of(tester.element(historyIcon)).hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV remote opens local recommendations and Back restores focus',
      (tester) async {
    await mount(tester, const Size(1280, 720));
    final forYouIcon = find.byIcon(Icons.auto_awesome_outlined);
    final forYouFocus = Focus.of(tester.element(forYouIcon));
    forYouFocus.requestFocus();
    await tester.pumpAndSettle();
    final forYou =
        tester.getRect(find.byKey(const ValueKey('tv-home-for-you')));
    final profiles =
        tester.getRect(find.byKey(const ValueKey('tv-home-profiles')));
    expect(profiles.top - forYou.bottom, 8);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(FlowVideoHome), findsOneWidget);
    expect(tester.widget<FlowVideoHome>(find.byType(FlowVideoHome)).television,
        isTrue);
    expect(Focus.of(tester.element(find.byIcon(Icons.tune_rounded))).hasFocus,
        isTrue);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(FlowVideoHome), findsNothing);
    expect(Focus.of(tester.element(forYouIcon)), same(forYouFocus));
    expect(forYouFocus.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV sidebar remains navigable at a 720p TV logical size',
      (tester) async {
    await mount(tester, const Size(960, 540));
    Focus.of(tester.element(find.byIcon(Icons.search))).requestFocus();
    await tester.pumpAndSettle();
    for (final icon in [
      Icons.subscriptions,
      Icons.history,
      Icons.playlist_play,
      Icons.local_fire_department,
      Icons.trending_up,
      Icons.auto_awesome_outlined,
      Icons.account_circle_outlined,
      Icons.phonelink,
      Icons.settings,
    ]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      final item = find.byIcon(icon);
      expect(Focus.of(tester.element(item)).hasFocus, isTrue,
          reason: 'Each sidebar item must be reachable in order');
      expect(tester.getRect(item).bottom, lessThanOrEqualTo(540));
    }
    final settingsIcon = find.byIcon(Icons.settings);
    expect(Focus.of(tester.element(settingsIcon)).hasFocus, isTrue);
    expect(tester.getRect(settingsIcon).bottom, lessThanOrEqualTo(540));
    expect(tester.takeException(), isNull);
  });

  testWidgets('touch and remote can leave the forced TV interface',
      (tester) async {
    final router = AppRouter(hasServer: true);
    addTearDown(router.dispose);
    await tester.runAsync(() async {
      await db.upsertServer(const Server(url: 'https://focus.example'));
      await settings.setForceTvUi(true);
    });
    await mount(tester, const Size(1280, 720), router: router);
    final gear = find.byKey(const ValueKey('tv-home-settings'));
    await tester.ensureVisible(gear);
    await tester.pumpAndSettle();
    await tester.tap(gear);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-settings-search')), findsOneWidget);

    final label = find.text('Force TV interface');
    final tile = find.ancestor(of: label, matching: find.byType(ListTile));
    await tester.scrollUntilVisible(label, 340,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    final toggle = find.descendant(of: tile, matching: find.byType(Switch));
    Future<void> verify(bool enabled, Future<void> Function() action) async {
      await tester.runAsync(() async {
        final update =
            settings.stream.firstWhere((state) => state.forceTvUi == enabled);
        await action();
        await update.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(toggle).value, enabled);
      expect(SettingsState.init().forceTvUi, enabled);
    }

    await verify(false, () => tester.tap(label));
    await verify(true, () => tester.tap(toggle));
    Focus.of(tester.element(tile)).requestFocus();
    await tester.pumpAndSettle();
    await verify(false, () async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV profile rebuild restores remote navigation after loading',
      (tester) async {
    final router = AppRouter(hasServer: true);
    addTearDown(router.dispose);
    await tester.runAsync(
        () => db.upsertServer(const Server(url: 'https://focus.example')));
    await mount(tester, const Size(1280, 720), router: router);
    Focus.of(tester.element(find.byIcon(Icons.history))).requestFocus();
    await tester.pumpAndSettle();
    appCubit.setSessionState(appCubit.state.copyWith(globalLoading: true));
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.byIcon(Icons.history))).canRequestFocus,
        isFalse);
    appCubit.setSessionState(appCubit.state.copyWith(sessionRevision: 1));
    await tester.runAsync(() =>
        router.replaceAll([const TvHomeRoute()], updateExistingRoutes: false));
    await tester.pumpAndSettle();
    appCubit.setSessionState(appCubit.state.copyWith(globalLoading: false));
    await tester.pumpAndSettle();
    expect(
        Focus.of(tester.element(find.byIcon(Icons.search))).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.byIcon(Icons.subscriptions))).hasFocus,
        isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(TvHistoryScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV rollback restores previous focus only after recovery clears',
      (tester) async {
    await mount(tester, const Size(1280, 720));
    final history = find.byIcon(Icons.history);
    Focus.of(tester.element(history)).requestFocus();
    await tester.pumpAndSettle();
    appCubit.setSessionState(appCubit.state.copyWith(globalLoading: true));
    await tester.pumpAndSettle();
    appCubit.setSessionState(appCubit.state
        .copyWith(globalLoading: false, sessionRecoveryRequired: true));
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(history)).canRequestFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(TvHistoryScreen), findsNothing);

    appCubit.setSessionState(
        appCubit.state.copyWith(sessionRecoveryRequired: false));
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(history)).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(TvHistoryScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
