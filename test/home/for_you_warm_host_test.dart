import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/home/models/home_tabs_layout.dart';
import 'package:clipious/home/views/components/flow_video_home.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/services/watch_history.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _account =
    Server(url: 'https://example.test', inUse: true, authToken: 'fixture');
const _followed = 'UCaaaaaaaaaaaaaaaaaaaaaa';
const _other = 'UCbbbbbbbbbbbbbbbbbbbbbb';

class _WarmApi extends Service {
  final accounts = <String>[];
  bool retain = true;
  bool failMetadata = false;
  final requests = <Completer<List<Subscription>>>[];
  final discovery = <String>[];

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async {
    discovery.add('popular');
    return [];
  }

  @override
  Future<List<Video>> getTrending(
      {String? type, bool enrichResults = true}) async {
    discovery.add('trending');
    return [];
  }

  @override
  Future<({List<Subscription> follows, int rawCount})> getAccountFollows({
    required Server server,
    void Function(bool Function(), Duration?)? onCachePolicy,
    required Future<void> Function() beforeRequest,
  }) async {
    await beforeRequest();
    accounts.add(server.accountId);
    final reply = Completer<List<Subscription>>();
    requests.add(reply);
    final rows = await reply.future;
    onCachePolicy?.call(() => retain, null);
    return (follows: rows, rawCount: rows.length);
  }

  @override
  Future<List<Video>> getVideoRecommendationCandidates({
    required Server server,
    required Future<void> Function() beforeRequest,
    String? query,
    String? channelId,
    int page = 1,
  }) async {
    discovery.add(query ?? channelId ?? 'account feed');
    return [];
  }

  @override
  Future<Video> getDiscoveryVideoMetadata(String videoId,
      {required Server serverOverride,
      bool Function()? isCurrent,
      Future<void> Function()? beforeRequest,
      void Function(bool)? onAuthorVerified}) async {
    discovery.add(videoId);
    if (failMetadata) {
      throw InvidiousServiceError('Related videos unavailable',
          statusCode: 503);
    }
    return Video(videoId: videoId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;
  late _WarmApi api;
  late ValueNotifier<bool> home;
  final native = <Map>[];
  const bridge = MethodChannel('videre/recommendations');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    final previous = service;
    service = api = _WarmApi();
    addTearDown(() => service = previous);
    await db.upsertServer(_account);
    app = TestAppCubit(AppState(0, _account, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    app.setServer(_account);
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setHomeTabsLayout(
        HomeTabsLayout(enabledOrder: [HomeTabsLayout.forYou]));
    player = TestPlayerCubit(PlayerState.init(null), settings);
    home = ValueNotifier(false);
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache(
            'allowed0001', 'Eligible recommendation', 'Creator', '',
            authorId: _other));
    await db.recordPlaybackHistory(
        PlaybackHistoryOrigin.video,
        HistoryVideoCache('followed001', 'Subscribed creator', 'Creator', '',
            authorId: _followed));
    native.clear();
    messenger.setMockMethodCallHandler(bridge, (call) async {
      final arguments = call.arguments as Map;
      native.add(arguments);
      final events = (arguments['events'] as List).whereType<Map>();
      final learnedVideo = arguments['domain'] == 'video' &&
          events.any((event) => event['type'] == 'search');
      return {
        'state': learnedVideo
            ? {'schemaVersion': 1, 'domain': 'video', 'totalInteractions': 1}
            : <String, Object?>{},
        'ranked': [
          for (final candidate
              in (arguments['candidates'] as List).whereType<Map>())
            {
              'id': candidate['id'],
              'score': 1.0,
              'reason': 'Fixture recommendation'
            },
        ],
      };
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(bridge, null);
    RecommendationService.forProfile(db, db.profileId).dispose();
    home.dispose();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> show(WidgetTester tester, {bool settle = true}) async {
    final previous = tester.binding.lifecycleState;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(previous ?? AppLifecycleState.resumed));
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => ForYouWarmHost(child: child!),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: home,
            builder: (_, selected, __) =>
                selected ? const FlowVideoHome() : const Text('Subscriptions'),
          ),
        ),
      ),
    ));
    if (settle) await tester.pumpAndSettle();
  }

  Iterable<Map> candidateRanks() =>
      native.where((args) => (args['candidates'] as List).isNotEmpty);
  Iterable<String> rankedIds(Map args) => (args['candidates'] as List)
      .whereType<Map>()
      .map((row) => row['id'] as String);
  Iterable<Map> impressions() =>
      native.expand((args) => (args['events'] as List? ?? const [])
          .whereType<Map>()
          .where((event) => event['type'] == 'impression'));

  const video = Video(videoId: 'allowed0001', lengthSeconds: 3600);
  Future<void> showWithMiniPlayer(WidgetTester tester) async {
    await tester.runAsync(player.close);
    player = TestPlayerCubit(
        PlayerState.init(const [video])
            .copyWith(currentlyPlaying: video, isHidden: false, isMini: true),
        settings);
    await show(tester, settle: false);
    await tester.pump();
  }

  for (final visible in [true, false]) {
    testWidgets(
        'video first page releases Music after the initial follow lookup (visible: $visible)',
        (tester) async {
      const network = MethodChannel('videre/network');
      const updates = MethodChannel('videre/network_changes');
      messenger.setMockMethodCallHandler(network, (_) async => false);
      messenger.setMockMethodCallHandler(updates, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(network, null);
        messenger.setMockMethodCallHandler(updates, null);
      });
      home.value = visible;
      await show(tester, settle: false);
      await tester.pump();
      final element = tester.element(
          visible ? find.byType(FlowVideoHome) : find.text('Subscriptions'));
      final pending = ForYouWarmHost.initialPageOf(element);
      expect(pending, isNotNull);
      var released = false;
      unawaited(pending!.then((_) => released = true));
      await tester.pump(const Duration(seconds: 3));
      expect(released, isFalse);
      api.requests.single.complete([Subscription('Followed', _followed)]);
      await tester.pumpAndSettle();
      await tester.pump();
      expect(released, isTrue);
      expect(candidateRanks(), isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('expanded Watch defers a warm rank awaiting subscriptions',
      (tester) async {
    await showWithMiniPlayer(tester);
    player.showBigPlayer();
    await tester.pump();
    api.requests.single.complete([Subscription('Followed', _followed)]);
    await tester.pumpAndSettle();
    expect(candidateRanks(), isEmpty);

    player.showMiniPlayer();
    await tester.pumpAndSettle();
    expect(rankedIds(candidateRanks().single), [video.videoId]);
    expect(api.accounts, [_account.accountId]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mountedHome in [true, false]) {
    testWidgets(
        'expanded Watch defers history refresh until minimized (Home mounted: $mountedHome)',
        (tester) async {
      home.value = mountedHome;
      await showWithMiniPlayer(tester);
      api.requests.single.complete([Subscription('Followed', _followed)]);
      await tester.pumpAndSettle();
      expect(rankedIds(candidateRanks().last), ['allowed0001']);
      final before = candidateRanks().length;

      player.showBigPlayer();
      await tester.pumpAndSettle();
      await tester.runAsync(() => db.recordPlaybackHistory(
          PlaybackHistoryOrigin.video,
          HistoryVideoCache(
              'recent00001', 'New local recommendation', 'Creator', '',
              authorId: _other)));
      for (final seconds in [1, 5, 10]) {
        await tester
            .runAsync(() => player.onProgress(Duration(seconds: seconds)));
        await tester.pumpAndSettle();
        expect(db.getVideoPlaybackProgress(video.videoId).positionSeconds,
            seconds);
        expect(candidateRanks(), hasLength(before));
        if (mountedHome) {
          expect(find.text('Eligible recommendation'), findsOneWidget);
        }
      }
      final watch = WatchRepository.forDatabase(db)!;
      await tester.runAsync(() => watch.mark(video.videoId, true));
      await tester.pumpAndSettle();
      expect(watch.isWatched(video.videoId), isTrue);
      expect(db.getVideoPlaybackProgress(video.videoId).positionSeconds, 10);
      expect(candidateRanks(), hasLength(before));

      player.showMiniPlayer();
      await tester.pumpAndSettle();
      expect(candidateRanks(), hasLength(before + 1));
      expect(rankedIds(candidateRanks().last), ['recent00001']);
      home.value = true;
      await tester.pumpAndSettle();
      expect(find.text('Eligible recommendation'), findsNothing);
      expect(find.text('New local recommendation'), findsOneWidget);
      expect(api.accounts, [_account.accountId]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a hidden warm rank is reused when For You opens',
      (tester) async {
    await show(tester);
    expect(find.byType(FlowVideoHome), findsNothing);
    expect(api.accounts, [_account.accountId]);
    expect(candidateRanks(), isEmpty);
    api.requests.single.complete([Subscription('Followed', _followed)]);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    expect(rankedIds(candidateRanks().single), ['allowed0001']);
    expect(api.discovery, isEmpty);
    expect(impressions(), isEmpty);

    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(candidateRanks(), hasLength(1),
        reason: 'A progress tick with unchanged candidates keeps the rank.');

    home.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Eligible recommendation'), findsOneWidget);
    expect(find.text('Subscribed creator'), findsNothing);
    expect(candidateRanks(), hasLength(1));
    expect(api.accounts, [_account.accountId]);
    expect(api.discovery, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('only video learning refreshes the hidden For You rank',
      (tester) async {
    await show(tester);
    api.requests.single.complete([Subscription('Followed', _followed)]);
    await tester.pumpAndSettle();
    expect(rankedIds(candidateRanks().single), ['allowed0001']);

    final engine = RecommendationService.forCurrentProfile();
    final initialRank = engine.videoRankingRevision;
    final initialFeedback = engine.videoFeedbackRevision;
    Future<void> search(String query, RecommendationDomain domain) async {
      await tester.runAsync(() => engine.recordSearch(query, domain));
      await tester.pump();
      await tester.runAsync(RecommendationService.flushPending);
      await tester.pumpAndSettle();
    }

    await search('jazz songs', RecommendationDomain.music);
    expect(native.last['domain'], 'music');
    expect(engine.videoRankingRevision, initialRank);
    expect(candidateRanks(), hasLength(1));

    await search('astronomy', RecommendationDomain.video);
    expect(engine.videoRankingRevision, initialRank + 1);
    expect(engine.videoFeedbackRevision, initialFeedback);
    expect(candidateRanks(), hasLength(2));
    expect(rankedIds(candidateRanks().last), ['allowed0001']);
    expect(
        candidateRanks().last['state'], containsPair('totalInteractions', 1));
    expect(api.discovery, isEmpty);
    expect(impressions(), isEmpty);

    home.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Eligible recommendation'), findsOneWidget);
    expect(candidateRanks(), hasLength(2));
    expect(api.accounts, [_account.accountId]);
    expect(api.discovery, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('warm recommendations omit partially watched candidates',
      (tester) async {
    await tester.runAsync(() async {
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.video,
          HistoryVideoCache('partial0001', 'Partial playback', 'Creator', '',
              authorId: _other));
      await db.saveProgress(Progress(0.4, 'partial0001'));
    });
    await show(tester);
    api.requests.single.complete([Subscription('Followed', _followed)]);
    await tester.pumpAndSettle();
    expect(rankedIds(candidateRanks().single), ['allowed0001']);

    home.value = true;
    await tester.pumpAndSettle();
    expect(find.text('Partial playback'), findsNothing);
    expect(find.text('Eligible recommendation'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final failMetadata in [false, true]) {
    testWidgets(
        'an unavailable signed-in roster retries on pull (discovery failure: $failMetadata)',
        (tester) async {
      api.failMetadata = failMetadata;
      await tester.runAsync(() => db.recordPlaybackHistory(
          PlaybackHistoryOrigin.video,
          HistoryVideoCache(
              'noauthor001', 'Available local card', 'Creator', '')));
      home.value = true;
      await show(tester, settle: false);
      await tester.pump();
      api.requests.single.completeError(
          InvidiousServiceError('Temporarily unavailable', statusCode: 503));
      await tester.pumpAndSettle();
      expect(find.text('Available local card'), findsOneWidget);
      expect(find.text('Subscribed creator'), findsNothing);
      final refresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pump();
      expect(api.requests, hasLength(2),
          reason: 'An outage is not an empty follow list.');
      api.requests.last.complete([Subscription('Followed', _followed)]);
      await tester.pumpAndSettle();
      await refresh;
      expect(find.text('Eligible recommendation'), findsOneWidget);
      expect(find.text('Subscribed creator'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'opening Home revalidates a non-reusable warm roster before ranking',
      (tester) async {
    api.retain = false;
    await show(tester);
    api.requests.single.complete([Subscription('Old', _other)]);
    await tester.pumpAndSettle();
    expect(candidateRanks(), isEmpty);
    home.value = true;
    await tester.pump();
    expect(api.requests, hasLength(2));
    expect(find.text('Subscribed creator'), findsNothing);
    api.requests.last.complete([Subscription('Current', _followed)]);
    await tester.pumpAndSettle();
    expect(find.text('Eligible recommendation'), findsOneWidget);
    expect(find.text('Subscribed creator'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('new eligible playback updates the hidden shelf', (tester) async {
    await show(tester);
    api.requests.single.complete([Subscription('Followed', _followed)]);
    await tester.pumpAndSettle();
    expect(rankedIds(candidateRanks().single), ['allowed0001']);

    await tester.runAsync(() async {
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.video,
          HistoryVideoCache(
              'recent00001', 'New local recommendation', 'Creator', '',
              authorId: _other));
      await WatchRepository.forDatabase(db)!.beginPlayback('recent00001');
    });
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.byType(FlowVideoHome), findsNothing);
    expect(candidateRanks(), hasLength(2));
    expect(rankedIds(candidateRanks().last),
        unorderedEquals(['allowed0001', 'recent00001']));
    expect(api.accounts, [_account.accountId]);
    expect(api.discovery, isEmpty);
    expect(impressions(), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final pause in [false, true]) {
    testWidgets(
        'late membership is discarded after ${pause ? 'pause' : 'account switch'}',
        (tester) async {
      await show(tester);
      expect(api.accounts, [_account.accountId]);
      if (pause) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      } else {
        const second = Server(
            id: 'second', url: 'https://second.test', authToken: 'fixture-b');
        await tester.runAsync(() async {
          await db.upsertServer(second);
          await SubscriptionAccount.save(db, second.accountId);
        });
      }
      await tester.pump();
      api.requests.first.complete([Subscription('Obsolete follow', _other)]);
      await tester.pumpAndSettle();
      expect(candidateRanks(), isEmpty);
      if (pause) {
        expect(api.accounts, [_account.accountId]);
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
      }
      expect(api.accounts,
          [_account.accountId, pause ? _account.accountId : 'second']);
      api.requests.last.complete([Subscription('Current follow', _followed)]);
      await tester.pumpAndSettle();
      expect(rankedIds(candidateRanks().single), ['allowed0001']);
      expect(api.discovery, isEmpty);
      expect(impressions(), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
