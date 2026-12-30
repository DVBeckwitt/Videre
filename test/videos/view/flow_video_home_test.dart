import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/home/models/home_tabs_layout.dart';
import 'package:clipious/home/views/components/flow_video_home.dart';
import 'package:clipious/home/views/components/home.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/search/models/db/search_history_item.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/services/watch_history.dart';
import 'package:clipious/videos/states/video_in_list.dart';
import 'package:clipious/videos/views/components/community_browse.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../music/support/community_filter_fixture.dart';
import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class _ProgressReads extends SembastSqfDb {
  _ProgressReads(SembastSqfDb source, this.reads,
      {List<String>? cardReads, this.bound = false})
      : cardReads = cardReads ?? [],
        super(source.db);

  final List<String> cardReads;

  final List<String> reads;
  final bool bound;

  @override
  SembastSqfDb forProfile(String id) => !bound && id == profileId
      ? _ProgressReads(this, reads, cardReads: cardReads, bound: true)
      : super.forProfile(id);

  @override
  Future<void> upsertServer(Server server) async => super.upsertServer(server);

  @override
  double getVideoProgress(String videoId) {
    cardReads.add(videoId);
    return super.getVideoPlaybackProgress(videoId).progress;
  }

  @override
  Progress getVideoPlaybackProgress(String videoId) {
    reads.add(videoId);
    return super.getVideoPlaybackProgress(videoId);
  }
}

class _FeedService extends Service {
  int requests = 0;
  int localReads = 0;
  int historyDeletes = 0;
  final queries = <String?>[];
  final pages = <int>[];
  final metadataSeeds = <String>[];
  final relatedBySeed = <String, List<Video>>{};
  FutureOr<List<Video>> Function(String?)? discoveryResults;
  FutureOr<DeArrow?> Function(String)? branding;
  final brandedIds = <String>[];
  List<Subscription> follows = [];
  bool retainFollows = true;
  int followReads = 0;
  Future<List<Subscription>>? pendingFollows;

  @override
  List<Playlist> getLocalPlaylists({IDbClient? database}) {
    localReads++;
    return super.getLocalPlaylists(database: database);
  }

  @override
  Future<DeArrow?> getDeArrow(String videoId) async {
    brandedIds.add(videoId);
    return branding?.call(videoId);
  }

  @override
  Future<void> deleteFromUserHistory(String videoId) async {
    historyDeletes++;
  }

  @override
  Future<({List<Subscription> follows, int rawCount})> getAccountFollows({
    required Server server,
    void Function(bool Function(), Duration?)? onCachePolicy,
    required Future<void> Function() beforeRequest,
  }) async {
    await beforeRequest();
    followReads++;
    final rows = await pendingFollows ?? follows;
    onCachePolicy?.call(() => retainFollows, null);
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
    await beforeRequest();
    requests++;
    queries.add(query);
    pages.add(page);
    return discoveryResults?.call(query) ?? const <Video>[];
  }

  @override
  Future<Video> getDiscoveryVideoMetadata(String videoId,
      {required Server serverOverride,
      bool Function()? isCurrent,
      Future<void> Function()? beforeRequest,
      void Function(bool)? onAuthorVerified}) async {
    await beforeRequest?.call();
    metadataSeeds.add(videoId);
    return Video(
        videoId: videoId, recommendedVideos: relatedBySeed[videoId] ?? []);
  }

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async {
    requests++;
    return [];
  }

  @override
  Future<List<Video>> getTrending(
      {String? type, bool enrichResults = true}) async {
    requests++;
    return [];
  }
}

class _HomeAppCubit extends TestAppCubit {
  _HomeAppCubit(super.initialState);

  void changeProfile(String id) {
    emit(state.copyWith(
        profileId: id, sessionRevision: state.sessionRevision + 1));
  }
}

class _HomePlayerCubit extends TestPlayerCubit {
  _HomePlayerCubit(super.initialState, super.settings);

  final playedDownloads = <DownloadedVideo>[];

  @override
  Future<void> playOfflineVideos(List<DownloadedVideo> offlineVids,
      {int startIndex = 0,
      bool fromMusic = false,
      bool songTap = false}) async {
    expect(fromMusic, isFalse);
    playedDownloads.add(offlineVids[startIndex]);
  }
}

// Inspect the TV route without starting a decoder in a widget test.
class _PlaybackNavigator extends Navigator {
  const _PlaybackNavigator({super.key, required super.onGenerateRoute});

  @override
  NavigatorState createState() => _PlaybackNavigatorState();
}

class _PlaybackNavigatorState extends NavigatorState {
  final pushed = <Route<dynamic>>[];

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    pushed.add(route);
    return Future<T?>.value();
  }
}

class _OfflinePlatform {
  static const _network = MethodChannel('videre/network');
  static const _networkEvents = MethodChannel('videre/network_changes');
  static const _storage = MethodChannel('videre/download_storage');
  static const _codec = StandardMethodCodec();

  final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final files = <String>{};
  final probes = <({String profile, List<String> ids})>[];
  bool? online;
  Future<void> Function(String profile)? beforeProbe;

  _OfflinePlatform({this.online = false}) {
    _messenger.setMockMethodCallHandler(_network, (call) async {
      expect(call.method, 'isNetworkConnected');
      return online;
    });
    _messenger.setMockMethodCallHandler(_networkEvents, (_) async => null);
    _messenger.setMockMethodCallHandler(_storage, (call) async {
      expect(call.method, 'probeMusicFiles');
      final args = call.arguments as Map<Object?, Object?>;
      final profile = args['profileId'] as String;
      final ids = [
        for (final entry in args['files'] as List<Object?>)
          (entry as Map<Object?, Object?>)['videoId'] as String,
      ];
      probes.add((profile: profile, ids: ids));
      await beforeProbe?.call(profile);
      return {
        for (final id in ids)
          if (files.contains(id)) id: {'identity': 'a' * 64, 'byteLength': 10},
      };
    });
    addTearDown(() {
      _messenger.setMockMethodCallHandler(_network, null);
      _messenger.setMockMethodCallHandler(_networkEvents, null);
      _messenger.setMockMethodCallHandler(_storage, null);
    });
  }

  Future<void> changeConnection(bool value) async {
    online = value;
    final delivered = Completer<void>();
    unawaited(_messenger.handlePlatformMessage(
        _networkEvents.name,
        _codec.encodeSuccessEnvelope({'wifi': false, 'connected': value}),
        (_) => delivered.complete()));
    await delivered.future;
  }
}

DownloadedVideo _download(String id, String title,
        {bool ready = true, bool audio = false}) =>
    DownloadedVideo(
        videoId: id,
        title: title,
        lengthSeconds: 42,
        quality: audio ? 'audio' : '720p',
        storageUri: 'content://downloads/tree/videos/document/$id',
        folderUri: 'content://downloads/tree/videos',
        downloadComplete: ready,
        audioOnly: audio);

Finder _downloadCard(String id) =>
    find.byKey(ValueKey('flow-offline-video-$id'));

final _reconnectRefresh =
    find.byKey(const ValueKey('video-home-refresh-online'));

bool _hasPrimaryFocus(WidgetTester tester, Finder finder) {
  final target = tester.element(finder);
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((element) {
    found = identical(element, target);
    return !found;
  });
  return found;
}

void main() {
  late _HomeAppCubit app;
  late TestSettingsCubit settings;
  late _HomePlayerCubit player;
  late _FeedService api;
  final calls = <MethodCall>[];
  List<String> discoveryQueries = [];
  List<Map<String, Object>> interestChips = [];
  Future<void> Function()? holdRank;
  const channel = MethodChannel('videre/recommendations');

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    service = api = _FeedService();
    app = _HomeAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _HomePlayerCubit(PlayerState.init(null), settings);
    calls.clear();
    discoveryQueries = [];
    interestChips = [];
    holdRank = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final arguments = call.arguments as Map;
      if (arguments['surface'] == 'test' && holdRank != null) {
        await holdRank!();
      }
      final candidates = arguments['candidates'] as List;
      final events = arguments['events'] as List? ?? const [];
      return {
        'state': <String, Object?>{},
        'summary': {
          'discoveryQueries':
              arguments['explicitInterests'] ?? discoveryQueries,
          'interestChips': interestChips,
          // The viewport tests exercise admission to the bridge. The native
          // engine can reject duplicate sightings without writing a snapshot.
          if (events
              .whereType<Map>()
              .any((event) => event['type'] == 'impression'))
            'appliedEvents': 0,
        },
        'ranked': [
          for (final candidate in candidates.reversed)
            {
              'id': (candidate as Map)['id'],
              'score': 1.0,
              'reason': 'Matches your local video interests.'
            },
        ],
      };
    });
  });

  tearDown(() async {
    RecommendationService.forProfile(db, db.profileId).dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> connect() async {
    const server = Server(url: 'https://invidious.example');
    await db.upsertServer(server);
    await db.useServer(server);
    app.setServer(server);
  }

  Future<void> remember(String id, String title, double progress,
      {bool music = false, String? authorId}) async {
    await db.recordPlaybackHistory(
        music ? PlaybackHistoryOrigin.music : PlaybackHistoryOrigin.video,
        HistoryVideoCache(id, title, 'Creator', '',
            authorId: authorId,
            lengthSeconds: 300,
            musicMetadata: music
                ? MusicMetadata(title: title, artist: 'Artist', thumbnails: [])
                : null));
    await db.saveProgress(Progress(progress, id));
  }

  Future<void> show(WidgetTester tester,
      {double scale = 1,
      bool active = true,
      bool settle = true,
      bool television = false,
      bool disableAnimations = false,
      Widget? content,
      Widget? configuredFeed,
      Key? homeKey,
      GlobalKey<_PlaybackNavigatorState>? playbackNavigator,
      ValueChanged<List<RecommendationInterest>>? onEdit}) async {
    tester.view.physicalSize =
        television ? const Size(1280, 800) : const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final home = Scaffold(
        body: content ??
            FlowVideoHome(
                key: homeKey,
                active: active,
                television: television,
                configuredFeed: configuredFeed == null
                    ? null
                    : (shelf) => Column(children: [
                          if (shelf != null) shelf,
                          configuredFeed,
                        ]),
                onEdit: onEdit));
    final surface = television
        ? Shortcuts(
            shortcuts: <LogicalKeySet, Intent>{
              LogicalKeySet(LogicalKeyboardKey.select): const ActivateIntent(),
            },
            child: home,
          )
        : home;

    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              disableAnimations: disableAnimations),
          child: child!,
        ),
        home: playbackNavigator == null
            ? surface
            : _PlaybackNavigator(
                key: playbackNavigator,
                onGenerateRoute: (_) =>
                    MaterialPageRoute<void>(builder: (_) => surface),
              ),
      ),
    ));
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> refreshHome(WidgetTester tester) async {
    final refresh =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final refreshed = refresh.onRefresh();
    await tester.pumpAndSettle();
    await refreshed;
  }

  testWidgets(
      'Home reads each local candidate progress once per history change',
      (tester) async {
    const ids = ['video000001', 'video000002'];
    await tester.runAsync(() async {
      for (final id in ids) {
        await remember(id, 'Local $id', 0);
      }
    });
    final reads = <String>[];
    db = _ProgressReads(db as SembastSqfDb, reads);
    await show(tester);
    reads.clear();
    playbackHistoryRevision.value++;
    expect(reads, unorderedEquals(ids));
    reads.clear();
    await tester.pump();
    expect(reads, unorderedEquals(ids));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Music position ticks leave visible and warming Home feeds alone',
      (tester) async {
    const track = 'song0000001';
    const card = 'video000001';
    final watch = WatchRepository.forDatabase(db)!;
    final revision = (await tester.runAsync(() async {
      await remember(track, 'A song', 0.2, music: true);
      await remember(card, 'Local recommendation', 0);
      return watch.beginPlayback(track);
    }))!;
    final reads = <String>[];
    final traced = _ProgressReads(db as SembastSqfDb, reads);
    db = traced;
    await show(tester, content: const ForYouWarmHost(child: FlowVideoHome()));
    expect(find.text('Local recommendation'), findsOneWidget);
    final picker = find.byKey(const ValueKey('video-home-for-you'));
    final before = tester.widget(picker);
    reads.clear();
    traced.cardReads.clear();
    final current = playbackHistoryRevision.value;
    await tester.runAsync(() => watch.recordPlayback(track, 0.3, revision,
        positionSeconds: 90, durationSeconds: 300));
    await tester.pumpAndSettle();
    expect(playbackHistoryRevision.value, greaterThan(current));
    expect(reads, isEmpty);
    expect(traced.cardReads, isNot(contains(card)));
    expect(tester.widget(picker), same(before));
    expect(db.getVideoPlaybackProgress(track).positionSeconds, 90);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Continue watching updates one card between membership changes',
      (tester) async {
    const id = 'resume00001';
    final watch = WatchRepository.forDatabase(db)!;
    final revision = (await tester.runAsync(() async {
      await settings.setHomeTabsLayout(HomeTabsLayout(continueWatching: true));
      await remember('other000001', 'Another video', 0);
      await remember(id, 'Resume me', 0);
      return watch.beginPlayback(id);
    }))!;
    Future<void> save(double progress) async {
      await tester.runAsync(() => watch.recordPlayback(id, progress, revision,
          positionSeconds: (300 * progress).round(), durationSeconds: 300));
      await tester.pumpAndSettle();
    }

    final card = find.byKey(const ValueKey('resume-$id'));
    await show(tester);
    expect(card, findsNothing);
    await save(0.25);
    expect(card, findsOneWidget);
    final initial = tester.widget(card);
    await save(0.4);
    final indicator = find.descendant(
        of: card,
        matching: find.byType(BlocBuilder<VideoInListCubit, VideoInListState>));
    expect(
        tester.element(indicator).read<VideoInListCubit>().state.progress, 0.4);
    expect(tester.widget(card), same(initial));
    await save(0);
    expect(card, findsNothing);
    await save(0.5);
    expect(card, findsOneWidget);
    await save(watchedProgressThreshold);
    expect(card, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('returning to Home checks local admission once before display',
      (tester) async {
    await tester.runAsync(() => remember('video000001', 'Local video', 0));
    Future<void> visit(bool active, {bool settle = true}) => show(tester,
        settle: settle,
        content: ForYouWarmHost(child: FlowVideoHome(active: active)));
    await visit(true);
    expect(find.text('Local video'), findsOneWidget);
    await visit(false);
    api.localReads = 0;
    await visit(true);
    expect(find.text('Local video'), findsOneWidget);
    expect(api.localReads, 0);

    await visit(false);
    await tester.runAsync(() async {
      await db.saveSetting(SettingsValue(localPlaylistsSetting, '[]'));
    });
    await visit(true);
    expect(find.text('Local video'), findsOneWidget);
    final reads = api.localReads;

    await visit(false);
    await tester
        .runAsync(() => db.saveFilter(VideoFilter(value: 'Local video')));
    await visit(true, settle: false);
    expect(find.text('Local video'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('Local video'), findsNothing);
    expect(reads, 1);
  });

  const publicVideo =
      Video(videoId: 'public00001', title: 'Original title', isListed: true);
  Future<void> rememberPublicVideo() => db.recordPlaybackHistory(
      PlaybackHistoryOrigin.video,
      HistoryVideoCache(publicVideo.videoId, publicVideo.title!, 'Creator', '')
        ..rememberPlaybackSource(publicVideo, profileId: db.profileId));

  void reportVisibilityEachFrame() {
    final visibility = VisibilityDetectorController.instance;
    final savedInterval = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    addTearDown(() => visibility.updateInterval = savedInterval);
  }

  testWidgets('Home retains public cards until branding is enabled',
      (tester) async {
    reportVisibilityEachFrame();
    await tester.runAsync(rememberPublicVideo);
    await show(tester);
    final card = find.byKey(const ValueKey('flow-video-public00001'));
    final original = tester.element(card);
    await show(tester, active: false);
    await show(tester);
    expect(tester.element(card), same(original));

    await show(tester, active: false);
    await tester.runAsync(() => settings.setDearrow(true));
    await tester.pumpAndSettle();
    VisibilityDetectorController.instance.notifyNow();
    await tester.pump();
    expect(api.brandedIds, isEmpty);
    await show(tester);
    VisibilityDetectorController.instance.notifyNow();
    await tester.pump();
    expect(api.brandedIds, [publicVideo.videoId]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final change in ['stable order', 'removed peer', 'pending roster']) {
    testWidgets('Home rebinds a retained public card before display ($change)',
        (tester) async {
      reportVisibilityEachFrame();
      const other = 'video000002';
      const account =
          Server(url: 'https://account.example', authToken: 'test-only');
      final source = WatchVideoAccount.fromServer(account);
      final removeOther = change == 'removed peer';
      final gate =
          change == 'pending roster' ? Completer<List<Subscription>>() : null;
      await tester.runAsync(() async {
        if (gate != null) {
          await db.upsertServer(account);
          await db.useServer(account);
          app.setServer(account);
          api.retainFollows = false;
        }
        await rememberPublicVideo();
        await remember(other, 'Another video', 0);
      });
      await show(tester);
      List<String> ids() => tester
          .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
          .items
          .map((video) => video.videoId)
          .toList();
      final original = ids();
      expect(original, unorderedEquals([other, publicVideo.videoId]));
      await show(tester, active: false);
      await tester.runAsync(() async {
        await db.recordPlaybackHistory(
            PlaybackHistoryOrigin.video,
            HistoryVideoCache(
                publicVideo.videoId, 'Account title', 'Creator', '')
              ..rememberPlaybackSource(
                  publicVideo.copyWith(isListed: false, watchSource: source),
                  profileId: db.profileId));
        if (removeOther) await db.deleteLocalHistory(other);
        await settings.setDearrow(true);
      });
      final reads = api.followReads;
      api.pendingFollows = gate?.future;
      await show(tester, settle: false);
      final card = find.byKey(const ValueKey('flow-video-public00001'));
      final video = tester.widget<VideoListItem>(card).video!;
      final selection = WatchVideoSelection.fromVideo(video);
      expect(selection.source, source);
      expect(selection.publicContent, isFalse);
      expect(video.title, 'Account title');
      expect(ids(), original.where((id) => !removeOther || id != other));
      if (gate != null) {
        await tester.pump();
        expect(api.followReads, greaterThan(reads));
        gate.complete([]);
      }
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      expect(tester.widget<VideoListItem>(card).video?.watchSource, source);
      expect(api.brandedIds, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final television in [false, true]) {
    testWidgets(
        'For You shows DeArrow as each preview finishes (TV: $television)',
        (tester) async {
      reportVisibilityEachFrame();
      final branding = Completer<DeArrow>();
      api.branding = (_) => branding.future;
      await tester.runAsync(() async {
        await settings.setDearrow(true);
        await rememberPublicVideo();
      });
      await show(tester, television: television);
      final title = find.text('Original title');
      expect(title, findsOneWidget);
      await tester.ensureVisible(title);
      await tester.pump();
      VisibilityDetectorController.instance.notifyNow();
      await tester.pump();
      expect(api.brandedIds, [publicVideo.videoId]);

      branding.complete(DeArrow(
          titles: [DeArrowTitle(title: 'Community title')], thumbnails: []));
      await tester.pumpAndSettle();
      expect(find.text('Community title'), findsOneWidget);
      expect(find.text('Original title'), findsNothing);

      await tester.runAsync(() => settings.setDearrow(false));
      await tester.pumpAndSettle();
      expect(find.text('Original title'), findsOneWidget);
      expect(find.text('Community title'), findsNothing);
      expect(api.brandedIds, [publicVideo.videoId]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('offline Home offers only readable completed video downloads',
      (tester) async {
    final platform = _OfflinePlatform();
    final readable = _download('saved000001', 'Readable download').copyWith(
      chapters: const [VideoChapter(title: 'Intro', start: Duration.zero)],
    );
    final deleted = _download('saved000002', 'Deleted after opening Home');
    final missing = _download('missing0001', 'Missing download');
    final pending = _download('pending0001', 'Pending download', ready: false);
    final audio = _download('audio000001', 'Audio download', audio: true);
    platform.files.addAll(
        [readable.videoId, deleted.videoId, pending.videoId, audio.videoId]);
    await tester.runAsync(() async {
      for (final download in [readable, deleted, missing, pending, audio]) {
        await db.upsertDownload(download);
      }
    });

    await show(tester);

    expect(find.text('You’re offline'), findsOneWidget);
    expect(_downloadCard(readable.videoId), findsOneWidget);
    expect(_downloadCard(deleted.videoId), findsOneWidget);
    expect(_downloadCard(missing.videoId), findsNothing);
    expect(_downloadCard(pending.videoId), findsNothing);
    expect(_downloadCard(audio.videoId), findsNothing);
    expect(platform.probes.expand((batch) => batch.ids),
        unorderedEquals([readable.videoId, deleted.videoId, missing.videoId]));
    expect(_reconnectRefresh, findsNothing);

    await tester.tap(_downloadCard(readable.videoId));
    await tester.pumpAndSettle();
    expect(player.playedDownloads.map((video) => video.toJson()),
        [readable.toJson()]);

    platform.files.remove(deleted.videoId);
    await tester.tap(_downloadCard(deleted.videoId));
    await tester.pumpAndSettle();
    expect(player.playedDownloads.map((video) => video.toJson()),
        [readable.toJson()]);
    expect(_downloadCard(deleted.videoId), findsNothing);
    expect(_downloadCard(readable.videoId), findsOneWidget);

    final delayedProbe = Completer<void>();
    addTearDown(() {
      if (!delayedProbe.isCompleted) delayedProbe.complete();
    });
    platform.beforeProbe = (_) => delayedProbe.future;
    await tester.tap(_downloadCard(readable.videoId));
    await tester.pump();
    final homeContext = tester.element(find.byType(FlowVideoHome));
    unawaited(showDialog<void>(
      context: homeContext,
      builder: (_) => const AlertDialog(content: Text('Other action')),
    ));
    await tester.pumpAndSettle();
    delayedProbe.complete();
    await tester.pumpAndSettle();
    expect(find.text('Other action'), findsOneWidget);
    expect(player.playedDownloads.map((video) => video.toJson()),
        [readable.toJson()]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline Home opens the same download after Watch found chapters',
      (tester) async {
    final platform = _OfflinePlatform();
    final download = _download('saved000001', 'Saved video');
    platform.files.add(download.videoId);
    await tester.runAsync(() => db.upsertDownload(download));
    await show(tester);
    const chapters = [VideoChapter(title: 'Intro', start: Duration.zero)];
    await tester
        .runAsync(() => db.backfillDownloadChapters(download, chapters));
    await tester.tap(_downloadCard(download.videoId));
    await tester.pumpAndSettle();
    final opened = player.playedDownloads.single;
    expect(opened.videoId, download.videoId);
    expect(opened.chapters?.single.title, 'Intro');
    expect(opened.chapters?.single.start, Duration.zero);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline Home recovers from an unknown connectivity snapshot',
      (tester) async {
    final platform = _OfflinePlatform(online: null);
    final download = _download('saved000001', 'Saved video');
    platform.files.add(download.videoId);
    await tester.runAsync(() => db.upsertDownload(download));
    await show(tester);

    final card = _downloadCard(download.videoId);
    expect(card, findsNothing);
    expect(platform.probes, isEmpty);

    await platform.changeConnection(false);
    await tester.pumpAndSettle();

    expect(card, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline Home holds its download cards until a manual refresh',
      (tester) async {
    final platform = _OfflinePlatform();
    final download = _download('saved000001', 'Download in view');
    platform.files.add(download.videoId);
    await tester.runAsync(() => db.upsertDownload(download));
    await show(tester);

    final card = _downloadCard(download.videoId);
    expect(card, findsOneWidget);
    final originalElement = tester.element(card);
    final originalBounds = tester.getRect(card);

    await platform.changeConnection(true);
    await tester.pumpAndSettle();
    expect(find.text('Back online'), findsOneWidget);
    expect(_reconnectRefresh, findsOneWidget);
    expect(tester.element(card), same(originalElement));
    expect(tester.getRect(card), originalBounds);

    await tester
        .runAsync(() => remember('cached00001', 'Available feed video', 0));
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(find.text('Available feed video'), findsNothing);
    expect(tester.element(card), same(originalElement));
    expect(tester.getRect(card), originalBounds);

    await tester.tap(_reconnectRefresh);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(find.text('Available feed video'), findsOneWidget);
    expect(_reconnectRefresh, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('offline Home keeps cached feed cards in place across reconnect',
      (tester) async {
    final platform = _OfflinePlatform(online: true);
    final download = _download('saved000001', 'Unneeded fallback');
    platform.files.add(download.videoId);
    await tester.runAsync(() async {
      await db.upsertDownload(download);
      await remember('cached00001', 'Cached feed video', 0);
    });
    await show(tester);

    final card = find.byKey(const ValueKey('flow-video-cached00001'));
    expect(card, findsOneWidget);
    expect(_downloadCard(download.videoId), findsNothing);
    expect(platform.probes, isEmpty);
    final originalElement = tester.element(card);
    final originalBounds = tester.getRect(card);

    await platform.changeConnection(false);
    await tester.pumpAndSettle();
    expect(_reconnectRefresh, findsNothing);
    expect(tester.element(card), same(originalElement));
    expect(tester.getRect(card), originalBounds);

    await platform.changeConnection(true);
    await tester.pumpAndSettle();
    expect(_reconnectRefresh, findsOneWidget);
    expect(tester.element(card), same(originalElement));
    expect(tester.getRect(card), originalBounds);
    expect(platform.probes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a profile switch discards an in-flight download shelf',
      (tester) async {
    final platform = _OfflinePlatform();
    final originalProfile = db.profileId;
    final download = _download('saved000001', 'Previous profile download');
    final oldProbe = Completer<void>();
    platform.files.add(download.videoId);
    platform.beforeProbe = (_) => oldProbe.future;
    addTearDown(() {
      if (!oldProbe.isCompleted) oldProbe.complete();
      RecommendationService.forProfile(db, originalProfile).dispose();
    });
    final nextProfile = (await tester.runAsync(() async {
      await db.upsertDownload(download);
      return db.createProfile('Next profile');
    }))!
        .id;

    await show(tester, settle: false);
    for (var frame = 0; frame < 8 && platform.probes.isEmpty; frame++) {
      await tester.pump();
    }
    expect(platform.probes.single.profile, originalProfile);
    expect(_downloadCard(download.videoId), findsNothing);

    await tester.runAsync(() => db.useProfile(nextProfile));
    app.changeProfile(nextProfile);
    oldProbe.complete();
    await tester.pumpAndSettle();
    expect(_downloadCard(download.videoId), findsNothing);

    await show(tester, homeKey: ValueKey(nextProfile));
    expect(find.text('You’re offline'), findsOneWidget);
    expect(find.text('No downloaded videos are available to play.'),
        findsOneWidget);
    expect(_downloadCard(download.videoId), findsNothing);
    expect(platform.probes.map((batch) => batch.profile), [originalProfile]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV D-pad opens an offline Home item in the TV player',
      (tester) async {
    final platform = _OfflinePlatform();
    final download = _download('saved000001', 'Remote-friendly download');
    final navigator = GlobalKey<_PlaybackNavigatorState>();
    platform.files.add(download.videoId);
    await tester.runAsync(() => db.upsertDownload(download));
    await show(tester, television: true, playbackNavigator: navigator);

    final card = _downloadCard(download.videoId);
    expect(card, findsOneWidget);
    for (var move = 0; move < 6 && !_hasPrimaryFocus(tester, card); move++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(_hasPrimaryFocus(tester, card), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final route =
        navigator.currentState!.pushed.single as MaterialPageRoute<void>;
    expect(route.builder(tester.element(card)), isA<TvPlayerScreen>());
    expect(platform.probes.last.ids, [download.videoId]);
    expect(player.playedDownloads, isEmpty);
    route.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('Continue watching excludes music, completed and manually watched items',
      () async {
    await remember('resume00001', 'Resume me', 0.4);
    await remember('complete001', 'Completed', 0.95);
    await remember('manual00001', 'Marked watched', 0.3);
    await remember('song0000001', 'A song', 0.2, music: true);
    await WatchRepository.forDatabase(db)!.mark('manual00001', true);
    expect(continuingVideos(db).map((video) => video.videoId), ['resume00001']);
    expect(api.requests, 0);
  });

  test('Continue watching stays in the owning profile', () async {
    await remember('resume00001', 'First person', 0.4);
    final other = await db.createProfile('Other');
    expect(continuingVideos(db.forProfile(other.id)), isEmpty);
    expect(continuingVideos(db).single.title, 'First person');
  });

  testWidgets(
      'Continue watching removes local history for the active profile only',
      (tester) async {
    await tester.runAsync(() =>
        settings.setHomeTabsLayout(HomeTabsLayout(continueWatching: true)));
    const id = 'resume00001';
    const server =
        Server(url: 'https://invidious.example', authToken: 'test-only');
    final other = await tester.runAsync(() async {
      await db.upsertServer(server);
      await db.useServer(server);
      await remember(id, 'One recording', 0.4);
      final profile = await db.createProfile('Other');
      final owner = db.forProfile(profile.id);
      await owner.recordPlaybackHistory(PlaybackHistoryOrigin.video,
          HistoryVideoCache(id, 'Same recording', 'Creator', ''));
      await owner.saveProgress(Progress(0.6, id));
      return owner;
    });
    app.setServer(server);
    await show(tester);
    final remove = find.byTooltip('Remove from local history');
    await tester.ensureVisible(remove);
    expect(tester.getSize(remove).shortestSide, greaterThanOrEqualTo(48));

    final revision = playbackHistoryRevision.value;
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(playbackHistoryRevision.value, greaterThan(revision));
    expect(remove, findsNothing);
    expect(db.getLocalHistory(), isEmpty);
    expect(db.getVideoProgress(id), 0.4);
    expect(other!.getVideoProgress(id), 0.6);
    expect(other.getLocalHistory().single.videoId, id);
    expect(api.historyDeletes, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV Continue watching refreshes metadata for the same recording',
      (tester) async {
    const id = 'resume00001';
    await tester.runAsync(() async {
      await settings.setHomeTabsLayout(HomeTabsLayout(continueWatching: true));
      await remember(id, 'Old resume title', 0.4);
    });
    await show(tester, television: true);
    final card = find.byKey(const ValueKey('video-item-resume00001'));
    final oldTitle =
        find.descendant(of: card, matching: find.text('Old resume title'));
    expect(oldTitle, findsOneWidget);
    final focus = Focus.of(tester.element(oldTitle));
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.runAsync(() => remember(id, 'Updated resume title', 0.5));
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(continuingVideos(db).single.title, 'Updated resume title');
    expect(
        find.descendant(of: card, matching: find.text('Updated resume title')),
        findsOneWidget);
    expect(oldTitle, findsNothing);
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Continue watching is opt-in and can be added back live',
      (tester) async {
    await tester.runAsync(() => remember('resume00001', 'Resume me', 0.4));
    await show(tester);
    expect(find.text('Continue watching'), findsNothing);
    expect(find.byTooltip('Remove from local history'), findsNothing);
    await tester.runAsync(() =>
        settings.setHomeTabsLayout(HomeTabsLayout(continueWatching: true)));
    await tester.pumpAndSettle();
    expect(find.text('Continue watching'), findsOneWidget);
    await tester.runAsync(
        () => settings.setHomeTabsLayout(const HomeTabsLayout.defaults()));
    await tester.pumpAndSettle();
    expect(find.text('Continue watching'), findsNothing);
    expect(db.getHistoryVideoByVideoId('resume00001'), isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('all Home tabs disabled is blank and does not rank or warm',
      (tester) async {
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [])));
    await tester.runAsync(() => remember('video000001', 'Local video', 0));
    var edited = false;
    await show(tester,
        configuredFeed: const Text('Configured feed'),
        onEdit: (_) => edited = true);
    expect(find.text('Local video'), findsNothing);
    expect(find.text('Configured feed'), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.byKey(const ValueKey('video-home-search-topic')), findsNothing);
    expect(calls, isEmpty);
    expect(api.requests, 0);
    await tester.tap(find.byKey(const ValueKey('home-tabs-edit')));
    await tester.pumpAndSettle();
    expect(edited, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final configured in [false, true]) {
    testWidgets('Continue watching can stand alone: configured=$configured',
        (tester) async {
      await tester.runAsync(() => settings.setHomeTabsLayout(HomeTabsLayout(
          enabledOrder: configured ? [HomeTabsLayout.yourFeeds] : [],
          continueWatching: true)));
      await tester.runAsync(() => remember('resume00001', 'Resume me', 0.4));
      await show(tester, configuredFeed: const Text('Configured feed'));
      expect(find.text('Continue watching'), findsOneWidget);
      if (configured) expect(find.text('Configured feed'), findsOneWidget);
      expect(calls, isEmpty);
      expect(api.requests, 0);
      await tester.tap(find.byTooltip('Remove from local history'));
      await tester.pumpAndSettle();
      expect(find.text('Continue watching'), findsNothing);
      expect(db.getHistoryVideoByVideoId('resume00001'), isNull);
      expect(calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Home chips follow saved order and disabled feeds stop learning',
      (tester) async {
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
              HomeTabsLayout.yourFeeds,
              HomeTabsLayout.forYou,
            ])));
    await tester.runAsync(() => remember('video000001', 'Local video', 0));
    await show(tester, configuredFeed: const Text('Configured feed'));
    final yourFeeds = find.byKey(const ValueKey('video-home-your-feeds'));
    final forYou = find.byKey(const ValueKey('video-home-for-you'));
    expect(find.text('Configured feed'), findsOneWidget);
    expect(api.requests, 0);
    expect(tester.getTopLeft(yourFeeds).dx,
        lessThan(tester.getTopLeft(forYou).dx));
    await tester.ensureVisible(forYou);
    await tester.tap(forYou);
    await tester.pumpAndSettle();
    expect(find.text('Local video'), findsOneWidget);
    expect(calls, isNotEmpty);
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [])));
    await tester.pumpAndSettle();
    final ranked = calls.length;
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(calls, hasLength(ranked));
    expect(find.text('Local video'), findsNothing);
    expect(find.text('Configured feed'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('refreshing a topic changes only that topic and favors new cards',
      (tester) async {
    await tester.runAsync(connect);
    await tester.runAsync(() => remember('local000001', 'Main feed', 0));
    interestChips = [
      for (final id in ['science', 'nature', 'empty'])
        {
          'id': id,
          'label': id,
          'queries': ['$id query']
        },
    ];
    var reload = false;
    api.discoveryResults = (query) => switch (query) {
          'science query' => [
              if (reload) const Video(videoId: 'science0002', title: 'New'),
              const Video(videoId: 'science0001', title: 'Existing')
            ],
          'nature query' => const [
              Video(videoId: 'nature00001', title: 'Nature card')
            ],
          _ => const <Video>[],
        };
    await show(tester);
    Future<void> select(String key) async {
      final chip = find.byKey(ValueKey(key));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    await select('flow-interest-science');
    expect(find.text('Existing'), findsOneWidget);
    expect(api.requests, 3);
    reload = true;
    await tester.tap(find.byKey(const ValueKey('video-home-refresh-shelf')));
    await tester.pumpAndSettle();
    expect(api.queries.last, 'science query');
    final cards = tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items;
    expect(cards.map((video) => video.title), ['New', 'Existing']);
    await select('flow-interest-nature');
    expect(find.text('Nature card'), findsOneWidget);
    await select('video-home-for-you');
    expect(find.text('Main feed'), findsOneWidget);
    await select('flow-interest-science');
    expect(find.text('New'), findsOneWidget);
    expect(api.requests, 4);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You prepares only learned topics before they are opened',
      (tester) async {
    await tester.runAsync(connect);
    discoveryQueries = ['discover query'];
    interestChips = [
      for (final id in ['science', 'nature', 'books', 'space', 'art'])
        {
          'id': id,
          'label': id,
          'queries': ['$id query']
        },
    ];
    final gate = Completer<void>();
    api.discoveryResults = (query) async {
      await gate.future;
      return switch (query) {
        'science query' => const [
            Video(videoId: 'science0001', title: 'Ready science')
          ],
        'space query' => const [
            Video(videoId: 'spaces00001', title: 'Ready space')
          ],
        _ => const <Video>[],
      };
    };
    await show(tester, settle: false);
    await tester.pump();
    await tester.pump();
    final science = find.byKey(const ValueKey('flow-interest-science'));
    expect(api.queries, isNotEmpty);
    expect(science, findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(
        api.queries,
        unorderedEquals(
            ['science query', 'nature query', 'books query', 'space query']));
    expect(find.byKey(const ValueKey('flow-interest-nature')), findsNothing);
    expect(find.byKey(const ValueKey('flow-interest-books')), findsNothing);
    expect(find.byKey(const ValueKey('flow-interest-space')), findsOneWidget);
    expect(find.byKey(const ValueKey('flow-interest-art')), findsNothing);
    expect(find.byKey(const ValueKey('video-home-discover')), findsNothing);
    expect(find.text('Ready science'), findsNothing);

    final preparedRanks = calls.length;
    await tester.ensureVisible(science);
    await tester.tap(science);
    await tester.pumpAndSettle();
    expect(find.text('Ready science'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(calls, hasLength(preparedRanks));
    expect(api.requests, 4);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'For You blends fresh results once per ID and keeps them on return',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await remember('local000001', 'Local video', 0);
    });
    discoveryQueries = ['new videos'];
    api.discoveryResults = (_) => [
          const Video(
              videoId: 'local000001', title: 'Remote copy of local video'),
          Video(
              videoId: 'found00000${api.pages.last}', title: 'Suggested video'),
        ];
    await show(tester, configuredFeed: const Text('Configured feed'));
    List<String> ids() => tester
        .widgetList<VideoListItem>(find.byType(VideoListItem))
        .map((card) => card.video!.videoId)
        .toList();
    expect(ids(), ['local000001']);
    expect(api.queries, isEmpty);

    await refreshHome(tester);
    final initial = ids();
    expect(initial, unorderedEquals(['local000001', 'found000001']));
    final ranks = calls.length;
    final feeds = find.byKey(const ValueKey('video-home-your-feeds'));
    await tester.ensureVisible(feeds);
    await tester.tap(feeds);
    await tester.pumpAndSettle();
    expect(find.text('Configured feed'), findsOneWidget);
    final forYou = find.byKey(const ValueKey('video-home-for-you'));
    await tester.ensureVisible(forYou);
    await tester.tap(forYou);
    await tester.pumpAndSettle();
    expect(ids(), initial);
    expect(calls, hasLength(ranks));
    expect(api.pages, [1]);

    await refreshHome(tester);
    expect(api.queries, ['new videos', 'new videos']);
    expect(api.pages, [1, 2]);
    expect(ids(), unorderedEquals(['local000001', 'found000002']));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  final account = WatchVideoAccount.fromServer(
      const Server(url: 'https://account.example'));
  Future<void> linkAccount() => db.recordPlaybackHistory(
      PlaybackHistoryOrigin.video,
      HistoryVideoCache(publicVideo.videoId, 'Account title', 'Creator', '')
        ..created = DateTime.utc(2000)
        ..rememberPlaybackSource(
            publicVideo.copyWith(isListed: false, watchSource: account),
            profileId: db.profileId));

  Video listedSource(WidgetTester tester) => tester
      .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
      .items
      .singleWhere((v) => v.videoId == publicVideo.videoId);

  for (final resume in [true, false]) {
    testWidgets(
        resume
            ? 'Resuming Home refreshes public cards before the first frame'
            : 'Uncovering Home refreshes public cards before the first frame',
        (tester) async {
      reportVisibilityEachFrame();
      final binding = tester.binding;
      final lifecycle = binding.lifecycleState;
      addTearDown(() => binding.handleAppLifecycleStateChanged(
          lifecycle ?? AppLifecycleState.detached));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.runAsync(rememberPublicVideo);
      await show(tester);
      final card = find.byKey(const ValueKey('flow-video-public00001'));
      expect(
          tester.widget<VideoListItem>(card).video!.canRoutePublicly, isTrue);
      final navigator = Navigator.of(tester.element(card));
      if (resume) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      } else {
        unawaited(navigator.push(MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Cover')))));
      }
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await linkAccount();
        await settings.setDearrow(true);
      });
      if (resume) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else {
        navigator.pop();
      }
      await tester.pump();
      final video = tester.widget<VideoListItem>(card).video!;
      expect(video.watchSource, account);
      expect(video.canRoutePublicly, isFalse);
      expect(video.title, 'Account title');
      await tester.pumpAndSettle();
      expect(api.brandedIds, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('For You respects a restricted Watch Later duplicate offline',
      (tester) async {
    await tester.runAsync(rememberPublicVideo);
    await show(tester);
    expect(listedSource(tester).canRoutePublicly, isTrue);

    await tester.runAsync(() async {
      await api.appendLocalPlaylistEntries(localWatchLaterId, [
        publicVideo.copyWith(
            title: 'Watch later', isListed: false, watchSource: account),
      ]);
    });
    await tester.pumpAndSettle();
    final saved = listedSource(tester);
    expect(saved.watchSource, account);
    expect(saved.canRoutePublicly, isFalse);
    expect(saved.title, 'Watch later');

    await tester.runAsync(() async {
      await db.saveSetting(SettingsValue(localPlaylistsSetting, '[]'));
    });
    await tester.pumpAndSettle();
    final restored = listedSource(tester);
    expect(restored.title, publicVideo.title);
    expect(restored.watchSource, isNull);
    expect(restored.canRoutePublicly, isTrue);
    expect(api.requests, 0);
    expect(api.metadataSeeds, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'For You keeps the page when a private placeholder hides all hits',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await db.recordPlaybackHistory(
          PlaybackHistoryOrigin.video,
          HistoryVideoCache(
              publicVideo.videoId, Video.privatePlaceholderTitle, '', ''));
    });
    discoveryQueries = ['science'];
    const published = Video(videoId: 'published01', title: 'Published story');
    api.discoveryResults =
        (_) => api.requests == 1 ? const [published] : const [publicVideo];
    await show(tester);
    await refreshHome(tester);
    expect(find.text('Published story'), findsOneWidget);

    await refreshHome(tester);
    expect(api.pages, [1, 2]);
    expect(find.text(publicVideo.title!), findsNothing);
    expect(find.text(Video.privatePlaceholderTitle), findsNothing);
    expect(find.text('Published story'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You binds older matches outside the local ranking pool',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await linkAccount();
      for (var i = 0; i < 80; i++) {
        await remember('item${i.toString().padLeft(7, '0')}', 'New $i', 0);
      }
    });
    discoveryQueries = ['science'];
    api.discoveryResults = (_) => const [publicVideo];
    await show(tester);
    await refreshHome(tester);
    final row = listedSource(tester);
    expect(row.title, 'Account title');
    expect(row.watchSource, account);
    expect(row.canRoutePublicly, isFalse);
    expect(api.queries, ['science']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You keeps new restrictions over a public history copy',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await rememberPublicVideo();
    });
    discoveryQueries = ['science'];
    api.discoveryResults = (_) => [
          publicVideo.copyWith(isListed: false, watchSource: account),
        ];
    await show(tester);
    await refreshHome(tester);
    final row = listedSource(tester);
    expect(row.watchSource, account);
    expect(row.canRoutePublicly, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final saved in [true, false]) {
    testWidgets(
        'a prepared topic rechecks its Watch source on selection (saved: $saved)',
        (tester) async {
      await tester.runAsync(() async {
        await connect();
        await remember('other000001', 'Local only', 0);
      });
      interestChips = [
        {
          'id': 'science',
          'label': 'Science',
          'queries': ['science query']
        },
      ];
      api.discoveryResults = (_) => const [publicVideo];
      await show(tester);
      expect(api.queries, ['science query']);
      if (saved) {
        await tester.runAsync(() async {
          await api.appendLocalPlaylistEntries(localWatchLaterId, [
            publicVideo.copyWith(
                title: 'Watch later', isListed: false, watchSource: account),
          ]);
        });
      } else {
        await tester.runAsync(linkAccount);
      }
      final chip = find.byKey(const ValueKey('flow-interest-science'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(api.queries, ['science query']);
      expect(find.text('Local only'), findsNothing);
      final row = listedSource(tester);
      expect(row.watchSource, account);
      expect(row.title, saved ? 'Watch later' : 'Account title');
      expect(row.canRoutePublicly, isFalse);
      if (saved) {
        await tester.runAsync(() async {
          await db.saveSetting(SettingsValue(localPlaylistsSetting, '[]'));
        });
        await tester.pumpAndSettle();
        final removed = listedSource(tester);
        expect(removed.title, publicVideo.title);
        expect(removed.watchSource, isNull);
        expect(removed.canRoutePublicly, isTrue);
        expect(api.queries, ['science query']);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a prepared topic forgets a removed Watch Later title',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await api.appendLocalPlaylistEntries(localWatchLaterId, [
        publicVideo.copyWith(
            title: 'Old saved title', isListed: false, watchSource: account),
      ]);
    });
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science query']
      },
    ];
    api.discoveryResults = (_) => const [publicVideo];
    await show(tester);
    final chip = find.byKey(const ValueKey('flow-interest-science'));
    expect(chip, findsOneWidget);
    await tester.runAsync(() async {
      await db.saveFilter(VideoFilter(value: 'Old saved title'));
      await db.saveSetting(SettingsValue(localPlaylistsSetting, '[]'));
    });
    await tester.pumpAndSettle();
    expect(chip, findsOneWidget);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(listedSource(tester).title, publicVideo.title);
    expect(listedSource(tester).canRoutePublicly, isTrue);
    expect(api.queries, ['science query']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home rechecks a failed partial topic before resume branding',
      (tester) async {
    reportVisibilityEachFrame();
    final binding = tester.binding;
    final lifecycle = binding.lifecycleState;
    addTearDown(() => binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(connect);
    discoveryQueries = ['slow topic', 'ready topic'];
    final slow = Completer<List<Video>>();
    api.discoveryResults = (query) async =>
        query == 'slow topic' ? await slow.future : const [publicVideo];
    await show(tester);
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    await tester.pump();
    slow.completeError(StateError('Other topic unavailable'));
    await tester.pumpAndSettle();
    await refresh;
    expect(
        find.text('Could not fetch videos. Tap to try again.'), findsOneWidget);
    expect(listedSource(tester).canRoutePublicly, isTrue);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.runAsync(() async {
      await linkAccount();
      await settings.setDearrow(true);
    });
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    final entry = listedSource(tester);
    await tester.pumpAndSettle();
    expect([
      entry.watchSource,
      entry.canRoutePublicly,
      entry.title,
      api.brandedIds
    ], [
      account,
      false,
      'Account title',
      isEmpty
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('partial topics respect the new Watch source through Retry',
      (tester) async {
    await tester.runAsync(connect);
    discoveryQueries = ['slow topic', 'ready topic'];
    final slow = Completer<List<Video>>();
    api.discoveryResults = (query) async =>
        query == 'slow topic' ? await slow.future : const [publicVideo];
    await show(tester);
    await tester.runAsync(linkAccount);
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    await tester.pump();
    final preview = listedSource(tester);
    slow.completeError(StateError('Other topic unavailable'));
    await tester.pumpAndSettle();
    await refresh;
    expect(preview.watchSource, account);
    expect(listedSource(tester).watchSource, account);
    expect(
        find.text('Could not fetch videos. Tap to try again.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You keeps the local Watch source on a public ID match',
      (tester) async {
    reportVisibilityEachFrame();
    final source = account;
    await tester.runAsync(() async {
      await connect();
      await settings.setDearrow(true);
      await linkAccount();
    });
    discoveryQueries = ['science'];
    api.discoveryResults = (_) => const [publicVideo];
    await show(tester);
    await refreshHome(tester);
    expect(api.queries, ['science']);
    final card = find.byKey(const ValueKey('flow-video-public00001'));
    expect(card, findsOneWidget);
    final video = tester.widget<VideoListItem>(card).video!;
    expect(video.title, 'Account title');
    expect(WatchVideoSelection.fromVideo(video).source, source);
    expect(video.canRoutePublicly, isFalse);
    expect(api.brandedIds, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You rotates related-video seeds on successive refreshes',
      (tester) async {
    const first = 'local000001';
    const second = 'local000002';
    await tester.runAsync(() async {
      await connect();
      await remember(first, 'First local video', 0);
      await remember(second, 'Second local video', 0);
    });
    api.relatedBySeed.addAll({
      first: const [Video(videoId: 'found000001', title: 'First suggestion')],
      second: const [Video(videoId: 'found000002', title: 'Second suggestion')],
    });
    await show(tester);
    expect(api.metadataSeeds, isEmpty);
    await refreshHome(tester);
    expect(api.metadataSeeds, hasLength(1));
    await refreshHome(tester);
    expect(api.metadataSeeds, unorderedEquals([first, second]));
    final source = api.relatedBySeed[api.metadataSeeds.last]!.single.videoId;
    final rank = (calls.last.arguments as Map)['candidates'] as List;
    expect(rank.whereType<Map>().map((row) => row['id']),
        unorderedEquals([source, first, second]));
    expect(api.queries, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('changing instance discards a pending For You discovery',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await remember('local000001', 'Local video', 0);
    });
    discoveryQueries = ['discovery'];
    final pending = Completer<List<Video>>();
    api.discoveryResults = (_) => pending.future;
    await show(tester);
    final refresh =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final refreshed = refresh.onRefresh();
    await tester.pump();
    expect(api.queries, ['discovery']);
    expect(find.text('Local video'), findsOneWidget);

    await tester.runAsync(() async {
      const replacement = Server(url: 'https://second-instance.example');
      await db.upsertServer(replacement);
      await db.useServer(replacement);
      app.setServer(replacement);
    });
    await tester.pumpAndSettle();
    pending.complete(
        const [Video(videoId: 'stale000001', title: 'Old instance result')]);
    await tester.pumpAndSettle();
    await refreshed;
    expect(find.text('Old instance result'), findsNothing);
    expect(find.text('Local video'), findsOneWidget);
    expect(api.queries, ['discovery']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You restores a video after removing its filter in Settings',
      (tester) async {
    final filter = VideoFilter(value: 'Hidden title');
    await tester.runAsync(() async {
      await remember('listed00001', 'Hidden title', 0);
      await remember('other000001', 'Another title', 0);
      await db.saveFilter(filter);
    });
    await show(tester);
    expect(find.text('Hidden title'), findsNothing);
    expect(find.text('Another title'), findsOneWidget);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator
        .push<void>(MaterialPageRoute(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    await tester.runAsync(() => db.deleteFilter(filter));
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Hidden title'), findsOneWidget);
    expect(find.text('Another title'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final leaveDuringRank in [false, true]) {
    testWidgets(
        'For You appends an allowed remote result (interrupted: $leaveDuringRank)',
        (tester) async {
      const remote = Video(
          videoId: 'found000001',
          title: 'Remote result',
          authorId: youtubeWarnedUploader);
      await tester.runAsync(() async {
        await installCommunityMusicFilters();
        await connect();
        await remember('local000001', 'First local', 0);
        await remember('local000002', 'Second local', 0);
        await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
          HomeTabsLayout.forYou,
          HomeTabsLayout.yourFeeds,
        ]));
      });
      discoveryQueries = ['discovery'];
      api.discoveryResults = (_) => [remote];
      await show(tester, configuredFeed: const Text('Configured feed'));
      tester.view.physicalSize = const Size(320, 1200);
      await tester.pumpAndSettle();
      await refreshHome(tester);
      List<String> ids() => tester
          .widgetList<VideoListItem>(find.byType(VideoListItem))
          .map((card) => card.video!.videoId)
          .toList();
      expect(ids(), contains(remote.videoId));

      Future<void> selectTab(String key) async {
        final chip = find.byKey(ValueKey(key));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();
      }

      await tester.runAsync(() => communityFilters.setAction(
          CommunityRule.youtubeWarn, CommunityAction.hide));
      // Publish a native rank while the cached remote result is ineligible.
      await tester.runAsync(() =>
          RecommendationService.forProfile(db, db.profileId).feedback(
              const Video(videoId: 'local000001', title: 'First local'),
              RecommendationDomain.video,
              RecommendationFeedback.like));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      final local = ids();
      expect(local, unorderedEquals(['local000001', 'local000002']));

      final finishRank = Completer<void>();
      var remoteRanks = 0;
      Map? firstAppend;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final request = call.arguments as Map;
        final candidates = (request['candidates'] as List).whereType<Map>();
        if (candidates.any((row) => row['id'] == remote.videoId)) {
          firstAppend ??= request;
          remoteRanks++;
          await finishRank.future;
        }
        return {
          'state': <String, Object?>{},
          'ranked': [
            for (final candidate in candidates)
              {'id': candidate['id'], 'score': 1.0, 'reason': 'Local'}
          ],
        };
      });
      await tester.runAsync(() => communityFilters.setAction(
          CommunityRule.youtubeWarn, CommunityAction.label));
      await tester.pump();
      expect(remoteRanks, 1);
      expect(firstAppend!['homePrefixIds'], local);
      final input = (firstAppend!['candidates'] as List).whereType<Map>();
      expect(
          input.singleWhere(
              (row) => row['id'] == remote.videoId)['searchSubject'],
          'discovery');
      expect(ids(), local);
      if (leaveDuringRank) await selectTab('video-home-your-feeds');
      finishRank.complete();
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      if (leaveDuringRank) await selectTab('video-home-for-you');
      expect(remoteRanks, leaveDuringRank ? 2 : 1);
      expect(ids(), [...local, remote.videoId]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final allowWhileAway in [false, true]) {
    testWidgets('For You restores an allowed uploader (away: $allowWhileAway)',
        (tester) async {
      await tester.runAsync(() async {
        await installCommunityMusicFilters();
        await remember('listed00001', 'Listed creator', 0,
            authorId: youtubeWarnedUploader);
        await remember('other000001', 'Other creator', 0);
      });
      await show(tester, configuredFeed: const Text('Configured feed'));
      expect(find.text('Listed creator'), findsOneWidget);
      await tester.runAsync(() => communityFilters.setAction(
          CommunityRule.youtubeWarn, CommunityAction.hide));
      await tester.pumpAndSettle();
      expect(find.text('Listed creator'), findsNothing);
      expect(find.text('Other creator'), findsOneWidget);

      if (allowWhileAway) {
        final feeds = find.byKey(const ValueKey('video-home-your-feeds'));
        await tester.ensureVisible(feeds);
        await tester.tap(feeds);
        await tester.pumpAndSettle();
      }
      await tester.runAsync(() => communityFilters.setAction(
          CommunityRule.youtubeWarn, CommunityAction.label));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      if (allowWhileAway) {
        final forYou = find.byKey(const ValueKey('video-home-for-you'));
        await tester.ensureVisible(forYou);
        await tester.tap(forYou);
        await tester.pumpAndSettle();
      }
      expect(find.text('Other creator'), findsOneWidget);
      expect(find.text('Listed creator'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('For You drops refreshed remote cards hidden by a new filter',
      (tester) async {
    await tester.runAsync(connect);
    discoveryQueries = ['example query'];
    api.discoveryResults = (_) => const [
          Video(videoId: 'found000001', title: 'Filtered discovery'),
        ];
    await show(tester);
    await refreshHome(tester);
    expect(find.text('Filtered discovery'), findsOneWidget);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator
        .push<void>(MaterialPageRoute(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    await tester.runAsync(
        () => db.saveFilter(VideoFilter(value: 'Filtered discovery')));
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Filtered discovery'), findsNothing);
    expect(api.queries, ['example query']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'returning to For You drops cards removed while viewing Your feeds',
      (tester) async {
    await tester.runAsync(() async {
      await remember('video000001', 'Removed video', 0);
      await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.forYou,
        HomeTabsLayout.yourFeeds,
      ]));
    });
    await show(tester, configuredFeed: const Text('Configured feed'));
    expect(find.text('Removed video'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('video-home-your-feeds')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => db.deleteLocalHistory('video000001'));
    playbackHistoryRevision.value++;
    final pending = Completer<Map<String, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) => pending.future);
    await tester.tap(find.byKey(const ValueKey('video-home-for-you')));
    await tester.pump();
    expect(find.text('Removed video'), findsNothing);
    pending.complete({'state': <String, Object?>{}, 'ranked': <Object?>[]});
    await tester.pumpAndSettle();
    expect(find.text('Removed video'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For you prepares only enabled suggestions while Home is visible',
      (tester) async {
    discoveryQueries = ['manual refresh query'];
    interestChips = [
      for (final id in ['enabled', 'disabled'])
        {
          'id': id,
          'label': id,
          'queries': ['$id topic']
        },
    ];
    await tester.runAsync(() async {
      await connect();
      await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.forYou,
        HomeTabsLayout.topicId('enabled')
      ]));
    });
    api.discoveryResults =
        (_) => const [Video(videoId: 'enabled0001', title: 'Enabled video')];
    await show(tester, active: false);
    expect(api.queries, isEmpty);
    await show(tester);
    expect(api.queries, ['enabled topic']);
    expect(find.byKey(const ValueKey('flow-interest-enabled')), findsOneWidget);
    expect(find.byKey(const ValueKey('flow-interest-disabled')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a weak learned chip only prepares after the user pins its tab',
      (tester) async {
    await tester.runAsync(connect);
    interestChips = [
      {
        'id': 'regatta',
        'label': 'Regatta',
        'queries': ['regatta'],
        'canPrefetch': false,
      }
    ];
    api.discoveryResults =
        (_) => const [Video(videoId: 'regatta0001', title: 'Harbor regatta')];
    await show(tester);
    expect(api.queries, isNot(contains('regatta')));
    await tester.runAsync(() => settings.setHomeTabsLayout(HomeTabsLayout(
            enabledOrder: [
              HomeTabsLayout.forYou,
              HomeTabsLayout.topicId('regatta')
            ])));
    await tester.pumpAndSettle();
    expect(api.queries, contains('regatta'));
    await tester.tap(find.byKey(const ValueKey('flow-interest-regatta')));
    await tester.pumpAndSettle();
    expect(find.text('Harbor regatta'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an instance refusal stops preparation across all suggestions',
      (tester) async {
    await tester.runAsync(connect);
    interestChips = [
      for (final id in ['science', 'nature'])
        {
          'id': id,
          'label': id,
          'queries': ['$id videos']
        },
    ];
    api.discoveryResults =
        (_) => throw InvidiousServiceError('Invalid scope', statusCode: 403);
    await show(tester);
    expect(api.queries, ['science videos']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an instance cooldown stops preparation across all suggestions',
      (tester) async {
    await tester.runAsync(connect);
    discoveryQueries = ['new videos'];
    interestChips = [
      for (final id in ['science', 'nature'])
        {
          'id': id,
          'label': id,
          'queries': ['$id videos']
        },
    ];
    api.discoveryResults = (_) => throw InvidiousServiceError('Rate limited',
        statusCode: 429, retryAfter: const Duration(minutes: 2));
    await show(tester);
    expect(api.requests, 1);
    expect(find.byKey(const ValueKey('flow-interest-science')), findsNothing);
    expect(find.byKey(const ValueKey('flow-interest-nature')), findsNothing);
    await refreshHome(tester);
    expect(api.queries, ['science videos'],
        reason: 'A For You refresh also observes the instance cooldown.');
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    await show(tester, active: false);
    await show(tester);
    expect(api.requests, 1, reason: 'Re-entry must respect Retry-After.');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('enabling only a topic loads its videos once', (tester) async {
    await tester.runAsync(connect);
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science videos']
      },
    ];
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [])));
    await show(tester);
    expect(calls, isEmpty);
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
              HomeTabsLayout.topicId('science'),
            ])));
    await tester.pumpAndSettle();
    final chip = find.byKey(const ValueKey('flow-interest-science'));
    expect(chip, findsOneWidget);
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
    expect(find.byKey(const ValueKey('video-home-for-you')), findsNothing);
    expect(find.text('No videos'), findsOneWidget);
    expect(api.requests, 1);
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(api.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'pinned topics keep their chip while Your feeds prepares their results',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await remember('video000001', 'Local science', 0);
    });
    final gate = Completer<List<Video>>();
    api.discoveryResults = (_) => gate.future;
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science videos']
      },
    ];
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
              HomeTabsLayout.yourFeeds,
              HomeTabsLayout.topicId('science'),
            ])));
    await show(tester, configuredFeed: const Text('Configured feed'));
    expect(find.text('Configured feed'), findsOneWidget);
    final topic = find.byKey(const ValueKey('flow-interest-science'));
    expect(tester.widget<ChoiceChip>(topic).onSelected, isNull);
    expect(find.byKey(const ValueKey('video-home-for-you')), findsNothing);
    expect((calls.single.arguments as Map)['candidates'],
        contains(predicate((dynamic value) => value['id'] == 'video000001')));
    expect(api.queries, ['science videos']);
    gate.complete(const [Video(videoId: 'science0001', title: 'Ready topic')]);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(topic).onSelected, isNotNull);
    await tester.ensureVisible(topic);
    await tester.tap(topic);
    await tester.pump();
    expect(find.text('Ready topic'), findsOneWidget);
    expect(api.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('feedback on Your feeds invalidates a prepared topic only once',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.yourFeeds,
        HomeTabsLayout.topicId('science'),
      ]));
    });
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science query'],
      },
    ];
    api.discoveryResults = (_) => const [
          Video(videoId: 'found000001', title: 'Science result'),
        ];
    await show(tester, configuredFeed: const Text('Configured feed'));
    expect(find.text('Configured feed'), findsOneWidget);
    // Catalog ranking only has local input. The remote video identifies a
    // separate native rank of the prepared topic batch.
    int topicRanks() => calls.where((call) {
          final candidates = (call.arguments as Map)['candidates'] as List;
          return candidates
              .whereType<Map>()
              .any((v) => v['id'] == 'found000001');
        }).length;
    expect(topicRanks(), 1);

    await tester.runAsync(() =>
        RecommendationService.forProfile(db, db.profileId).feedback(
            const Video(videoId: 'other000001', title: 'Dismissed video'),
            RecommendationDomain.video,
            RecommendationFeedback.notInterested));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(topicRanks(), 2);
    for (var i = 0; i < 2; i++) {
      playbackHistoryRevision.value++;
      await tester.pumpAndSettle();
    }
    expect(topicRanks(), 2);
    expect(api.queries, ['science query']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'cold saved topic displays matching videos on its first active visit',
      (tester) async {
    api.discoveryResults = (query) => query == 'science videos'
        ? const [
            Video(videoId: 'science0001', title: 'Restored science result')
          ]
        : [];
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science videos']
      },
    ];
    await tester.runAsync(() async {
      await connect();
      await remember('video000001', 'Unfiltered local item', 0);
      await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.topicId('science'),
      ]));
    });
    await show(tester, active: false);
    expect(calls, isEmpty);
    expect(api.requests, 0);
    await show(tester);
    final chip = find.byKey(const ValueKey('flow-interest-science'));
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
    expect(find.text('Unfiltered local item'), findsNothing);
    expect(find.text('Restored science result'), findsOneWidget);
    expect(api.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'For You keeps the published feed after a partial refresh and retries',
      (tester) async {
    discoveryQueries = ['science', 'news'];
    await tester.runAsync(() async {
      await connect();
      await remember('local000001', 'Local video', 0);
    });
    api.discoveryResults = (query) => query == 'science'
        ? const [Video(videoId: 'stories0001', title: 'Published story')]
        : [];
    await show(tester);
    expect(api.requests, 0);
    await refreshHome(tester);
    expect(api.queries, ['science', 'news']);
    expect(find.text('Published story'), findsOneWidget);

    var failing = true;
    api.discoveryResults = (query) {
      if (query == 'news' && failing) throw StateError('news unavailable');
      return query == 'science'
          ? const [Video(videoId: 'stories0002', title: 'Updated story')]
          : [];
    };
    await refreshHome(tester);
    expect(api.queries, ['science', 'news', 'science', 'news']);
    expect(find.text('Local video'), findsOneWidget);
    expect(find.text('Published story'), findsOneWidget);
    expect(find.text('Updated story'), findsNothing);
    final retry = find.text('Could not fetch videos. Tap to try again.');
    expect(retry, findsOneWidget);
    expect(find.byKey(const ValueKey('video-discovery-query')), findsNothing);
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(api.requests, 4);
    failing = false;
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(
        api.queries, ['science', 'news', 'science', 'news', 'science', 'news']);
    expect(api.pages, [1, 1, 2, 1, 2, 1],
        reason: 'The failed refresh must not advance either query.');
    expect(retry, findsNothing);
    expect(find.text('Published story'), findsNothing);
    expect(find.text('Updated story'), findsOneWidget);
    await show(tester, active: false);
    await show(tester);
    expect(api.requests, 6);
    expect(find.text('Updated story'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'covered or background Home only prepares its topic after becoming visible',
      (tester) async {
    discoveryQueries = ['interesting stories'];
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science videos'],
      },
    ];
    await tester.runAsync(() async {
      await connect();
      await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.forYou,
        HomeTabsLayout.topicId('science'),
      ]));
    });
    await tester.runAsync(player.close);
    player = _HomePlayerCubit(
        PlayerState.init(null).copyWith(
            currentlyPlaying: const Video(videoId: 'playing0001'),
            isHidden: false,
            isMini: false),
        settings);
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester);
    expect(api.requests, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    player.showMiniPlayer();
    await tester.pumpAndSettle();
    expect(api.requests, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.queries, ['science videos']);
    player.showBigPlayer();
    await tester.pumpAndSettle();
    player.showMiniPlayer();
    await tester.pumpAndSettle();
    expect(api.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('backgrounding Home discards an in-flight For You discovery',
      (tester) async {
    discoveryQueries = ['signed in suggestion'];
    await tester.runAsync(() async {
      await connect();
      await remember('local000001', 'Local video', 0);
    });
    final pending = Completer<List<Video>>();
    api.discoveryResults = (_) => pending.future;
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester);
    final refresh =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final abandoned = refresh.onRefresh();
    await tester.pump();
    expect(api.queries, ['signed in suggestion']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    pending
        .complete(const [Video(videoId: 'stale000001', title: 'Stale result')]);
    await tester.pump();
    await abandoned;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(api.queries, ['signed in suggestion']);
    expect(find.text('Local video'), findsOneWidget);
    expect(find.text('Stale result'), findsNothing);
    api.discoveryResults =
        (_) => const [Video(videoId: 'fresh000001', title: 'Fresh result')];
    await refreshHome(tester);
    expect(api.queries, ['signed in suggestion', 'signed in suggestion']);
    expect(find.text('Fresh result'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Your feeds honors search history changes for saved sections',
      (tester) async {
    const query = 'saved search result';
    await tester.runAsync(() async {
      await db.addToSearchHistory(SearchHistoryItem(query, 1));
      await db.upsertHomeLayout(HomeLayout()
        ..smallSources = [HomeDataSource.searchHistory]
        ..bigSource = HomeDataSource.searchHistory);
      app.updateLayout();
      await settings.setHomeTabsLayout(
          HomeTabsLayout(enabledOrder: [HomeTabsLayout.yourFeeds]));
    });
    await show(tester, content: const HomeView());
    expect(find.text(query), findsNWidgets(2));

    await tester.runAsync(() => settings.setUseSearchHistory(false));
    await tester.pumpAndSettle();
    expect(find.text(query), findsNothing);
    expect(find.text('Search history'), findsNothing);
    expect(db.getSearchHistory(), [query]);

    await tester.runAsync(() => settings.setUseSearchHistory(true));
    await tester.pumpAndSettle();
    expect(find.text(query), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('adding a topic keeps the selected Your feeds page',
      (tester) async {
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science videos']
      },
    ];
    await tester.runAsync(() => settings.setHomeTabsLayout(
        HomeTabsLayout(enabledOrder: [HomeTabsLayout.yourFeeds])));
    await show(tester, configuredFeed: const Text('Configured feed'));
    expect(calls, isEmpty);
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
              HomeTabsLayout.yourFeeds,
              HomeTabsLayout.topicId('science'),
            ])));
    await tester.pumpAndSettle();
    expect(find.text('Configured feed'), findsOneWidget);
    expect(find.byKey(const ValueKey('flow-interest-science')), findsOneWidget);
    expect(api.requests, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final fallback in [HomeTabsLayout.forYou, HomeTabsLayout.yourFeeds]) {
    testWidgets('missing saved topic restores $fallback content',
        (tester) async {
      await tester.runAsync(() => remember('video000001', 'Local video', 0));
      await tester.runAsync(
          () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
                HomeTabsLayout.topicId('missing'),
                fallback,
              ])));
      await show(tester, configuredFeed: const Text('Configured feed'));
      expect(
          find.text(fallback == HomeTabsLayout.forYou
              ? 'Local video'
              : 'Configured feed'),
          findsOneWidget);
      expect(api.requests, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('TV skips unsupported Your feeds and preserves empty recovery',
      (tester) async {
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
              HomeTabsLayout.yourFeeds,
              HomeTabsLayout.forYou,
            ])));
    await tester.runAsync(() => remember('video000001', 'Local video', 0));
    await show(tester, television: true);
    expect(find.text('Local video'), findsOneWidget);
    await tester.runAsync(
        () => settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [])));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-tabs-edit')), findsOneWidget);
    expect(find.text('Local video'), findsNothing);
    expect(Focus.of(tester.element(find.byIcon(Icons.edit))).hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For you alone ranks local metadata without loading remote feeds',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await remember('video000001', 'Local video', 0);
      await settings.setHomeTabsLayout(
          HomeTabsLayout(enabledOrder: [HomeTabsLayout.forYou]));
    });
    await show(tester);
    expect(api.requests, 0);
    expect(calls, isNotEmpty);
    expect(find.text('Local video'), findsOneWidget);
    expect(api.metadataSeeds, isEmpty);
    final card = find.byKey(const ValueKey('flow-video-video000001'));
    final overflow = find.descendant(
      of: card,
      matching: find.byIcon(Icons.more_vert),
    );
    await tester.tap(overflow);
    await tester.pumpAndSettle();
    expect(find.text('Why this?'), findsOneWidget);
    await tester.tap(find.text('Why this?'));
    await tester.pumpAndSettle();
    expect(find.text('Matches your local video interests.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final television in [false, true]) {
    testWidgets('Unranked For You offers Not interested (TV: $television)',
        (tester) async {
      const id = 'video000001';
      const title = 'Unranked recommendation';
      await tester.runAsync(() => remember(id, title, 0));
      final dismissal = Completer<void>();
      final persisted = Completer<Map<String, Object?>>();
      addTearDown(() {
        if (!persisted.isCompleted) {
          persisted.complete({'state': <String, Object?>{}, 'ranked': []});
        }
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final events = ((call.arguments as Map)['events'] as List).cast<Map>();
        if (events.any((event) => event['type'] == 'notInterested')) {
          dismissal.complete();
          return persisted.future;
        }
        throw PlatformException(code: 'fixture-unranked');
      });

      await show(tester, television: television, scale: television ? 1.7 : 1);
      expect(find.text(title), findsOneWidget);
      if (!television) {
        final overflow = find.descendant(
            of: find.byKey(const ValueKey('flow-video-video000001')),
            matching: find.byIcon(Icons.more_vert));
        await tester.tap(overflow);
        await tester.pumpAndSettle();
      }
      final action = find.byKey(const ValueKey('video-not-interested-$id'));
      expect(action, findsOneWidget);
      if (television) {
        Focus.of(tester.element(find.descendant(
                of: action, matching: find.text('Not interested'))))
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(action);
      }
      await tester.pump();
      await tester.pump();
      expect(dismissal.isCompleted, isTrue);
      expect(find.text(title), findsNothing,
          reason: 'Removal does not wait for the native learning response.');
      persisted.complete({'state': <String, Object?>{}, 'ranked': []});
      await tester.pumpAndSettle();
      await tester.runAsync(RecommendationService.flushPending);
      expect(find.text(title), findsNothing);
      expect(
          RecommendationService.forProfile(db, db.profileId)
              .eligibleVideos(const [Video(videoId: id, title: title)]),
          isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('An open Not interested menu cannot change reset recommendations',
      (tester) async {
    const video =
        Video(videoId: 'video000001', title: 'Suggestion before reset');
    await tester.runAsync(() => remember(video.videoId, video.title!, 0));
    var dismissals = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final events = ((call.arguments as Map)['events'] as List).cast<Map>();
      dismissals +=
          events.where((event) => event['type'] == 'notInterested').length;
      throw PlatformException(code: 'fixture-unranked');
    });
    await show(tester);
    final card = find.byKey(const ValueKey('flow-video-video000001'));
    await tester
        .tap(find.descendant(of: card, matching: find.byIcon(Icons.more_vert)));
    await tester.pumpAndSettle();
    final action =
        find.byKey(const ValueKey('video-not-interested-video000001'));
    expect(action, findsOneWidget);

    final recommender = RecommendationService.forProfile(db, db.profileId);
    await tester.runAsync(() => recommender.reset(RecommendationDomain.video));
    await tester.pump();
    await tester.tap(action);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(dismissals, 0);
    expect(recommender.eligibleVideos([video]), [video]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For you shares either link after closing the video menu',
      (tester) async {
    const id = 'video000001';
    await tester.runAsync(() async {
      await connect();
      await remember(id, 'Local video', 0);
      await settings.setHomeTabsLayout(
          HomeTabsLayout(enabledOrder: [HomeTabsLayout.forYou]));
    });
    const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final shared = <String>[];
    messenger.setMockMethodCallHandler(shareChannel, (call) async {
      shared.add((call.arguments as Map)['text'] as String);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(shareChannel, null));

    await show(tester);
    final overflow = find.descendant(
      of: find.byKey(const ValueKey('flow-video-$id')),
      matching: find.byIcon(Icons.more_vert),
    );
    for (final destination in ['Share Invidious link', 'Share YouTube link']) {
      await tester.tap(overflow);
      await tester.pumpAndSettle();
      final label = find.text('Share');
      final icon = find.byIcon(Icons.share);
      final share = destination == 'Share Invidious link' ? label : icon;
      await tester.ensureVisible(share);
      await tester.pumpAndSettle();
      final shareNode = tester.getSemantics(label);
      expect(shareNode.id, tester.getSemantics(icon).id);
      final shareSemantics = shareNode.getSemanticsData();
      expect(shareSemantics.label, 'Share');
      expect(shareSemantics.flagsCollection.isButton, isTrue);
      expect(shareSemantics.hasAction(SemanticsAction.tap), isTrue);
      await tester.tap(share);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.share), findsNothing);
      await tester.tap(find.text(destination));
      await tester.pumpAndSettle();
      expect(shared, hasLength(destination.contains('Invidious') ? 1 : 2));
      expect(find.text(destination), findsNothing);
    }
    expect(shared, [
      'https://invidious.example/watch?v=$id',
      'https://www.youtube.com/watch?v=$id',
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'restored cards keep their order, regain explanations and count after dwell',
      (tester) async {
    _OfflinePlatform(online: true);
    await tester.runAsync(connect);
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    discoveryQueries = ['example'];
    api.discoveryResults = (_) => [
          for (var i = 10; i < 25; i++)
            Video(videoId: 'example00$i', title: 'Result $i', isListed: true),
        ];
    await show(tester);
    List<String> visibleIds() => tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items
        .map((v) => v.videoId)
        .toList();
    final original = visibleIds();
    await tester.pumpWidget(const SizedBox.shrink());
    RecommendationService.forgetProfile(db, db.profileId);
    calls.clear();
    await show(tester);
    expect(visibleIds(), original);
    final first = original.first;
    final ranked = (calls.last.arguments as Map)['candidates'] as List;
    expect((calls.last.arguments as Map)['homePrefixIds'], isNull);
    expect(ranked.whereType<Map>().map((item) => item['id']), original);
    expect(api.pages, [1]);
    VisibilityDetectorController.instance.notifyNow();
    await tester.pump(const Duration(milliseconds: 1100));
    final sightings = calls
        .expand((call) =>
            ((call.arguments as Map)['events'] as List).whereType<Map>())
        .where((event) => event['type'] == 'impression')
        .map((event) => (event['candidate'] as Map)['id']);
    expect(sightings, contains(first));
    expect(sightings.length, lessThan(15));
    final card = find.byKey(ValueKey('flow-video-$first'));
    await tester
        .tap(find.descendant(of: card, matching: find.byIcon(Icons.more_vert)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Why this?'));
    await tester.pumpAndSettle();
    expect(find.text('Matches your local video interests.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('only cards with active viewport dwell count as impressions',
      (tester) async {
    await tester.runAsync(() async {
      for (var index = 1; index <= 8; index++) {
        await remember('candidate0$index', 'Candidate $index', 0);
      }
    });
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await show(tester);
    VisibilityDetectorController.instance.notifyNow();
    final viewport = tester.getRect(find.byType(CustomScrollView).first);
    final halfVisibleIds = <String>{};
    for (var index = 1; index <= 8; index++) {
      final id = 'candidate0$index';
      final card = find.byKey(ValueKey('flow-video-$id'));
      if (card.evaluate().isEmpty) continue;
      final bounds = tester.getRect(card);
      final visible = bounds.intersect(viewport);
      if (visible.width > 0 && visible.height * 2 >= bounds.height) {
        halfVisibleIds.add(id);
      }
    }
    expect(halfVisibleIds, isNotEmpty);
    expect(halfVisibleIds.length, lessThan(8));

    Iterable<String> impressions() sync* {
      for (final call in calls) {
        final events = (call.arguments as Map)['events'] as List? ?? const [];
        for (final event in events.whereType<Map>()) {
          if (event['type'] == 'impression') {
            yield (event['candidate'] as Map)['id'] as String;
          }
        }
      }
    }

    await tester.pump(const Duration(milliseconds: 750));
    expect(impressions(), isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(milliseconds: 500));
    expect(impressions(), isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    VisibilityDetectorController.instance.notifyNow();
    await tester.pump(const Duration(milliseconds: 700));
    final feed = find.byKey(const PageStorageKey('flow-video-home'));
    final controller = tester.widget<CustomScrollView>(feed).controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 16));
    controller.jumpTo(0);
    await tester.pump(const Duration(milliseconds: 16));
    // Leaving and re-entering within a detector batching interval starts a
    // fresh dwell, even though these cards are back in their original places.
    await tester.pump(const Duration(milliseconds: 600));
    expect(impressions(), isEmpty);
    controller.jumpTo(2);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 80));
    expect(impressions().toSet(), halfVisibleIds);
    expect(impressions().length, halfVisibleIds.length);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You records impressions after a reset on Your Feeds',
      (tester) async {
    await tester.runAsync(() async {
      await remember('video000001', 'Local video', 0);
      await settings.setHomeTabsLayout(HomeTabsLayout(enabledOrder: [
        HomeTabsLayout.forYou,
        HomeTabsLayout.yourFeeds,
      ]));
    });
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await show(tester, configuredFeed: const Text('Configured feed'));
    await tester.tap(find.byKey(const ValueKey('video-home-your-feeds')));
    await tester.pumpAndSettle();
    expect(find.text('Configured feed'), findsOneWidget);
    await tester.runAsync(() async {
      await RecommendationService.forProfile(db, db.profileId)
          .reset(RecommendationDomain.video);
    });
    await tester.pumpAndSettle();
    calls.clear();

    await tester.tap(find.byKey(const ValueKey('video-home-for-you')));
    await tester.pumpAndSettle();
    expect(find.text('Local video'), findsOneWidget);
    VisibilityDetectorController.instance.notifyNow();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 80));

    final recordings = calls
        .expand(
            (call) => (call.arguments as Map)['events'] as List? ?? const [])
        .whereType<Map>()
        .where((event) => event['type'] == 'impression')
        .map((event) => (event['candidate'] as Map)['id']);
    expect(recordings, ['video000001']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('empty For You offers Search a topic without making a request',
      (tester) async {
    await tester.runAsync(connect);
    await show(tester);
    expect(api.requests, 0);
    expect(
        find.text('Watch or save videos to shape your local recommendations.'),
        findsOneWidget);
    final manualSearch = find.byKey(const ValueKey('video-home-search-topic'));
    expect(
        find.descendant(
            of: manualSearch, matching: find.text('Search a topic')),
        findsOneWidget);
    await tester.ensureVisible(manualSearch);
    await tester.tap(manualSearch);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('video-discovery-query')), findsOneWidget);
    expect(api.requests, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('changing saved interests refreshes an already open For You',
      (tester) async {
    _OfflinePlatform(online: true);
    await tester.runAsync(connect);
    await show(tester);
    expect(find.byKey(const ValueKey('video-home-edit-interests')),
        findsOneWidget);
    final engine = RecommendationService.forProfile(db, db.profileId);
    for (final topic in ['film photography', 'backyard astronomy']) {
      await tester.runAsync(() => engine.setInterests(
            RecommendationDomain.video,
            explicitInterests: [topic],
          ));
      await tester.pumpAndSettle();
      expect(api.queries, isNotEmpty);
      expect(api.queries.last, topic);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final reset in [false, true]) {
    testWidgets(
        'Video discovery rejects stale interests during a queued ${reset ? 'reset' : 'pause'}',
        (tester) async {
      _OfflinePlatform(online: true);
      const domain = RecommendationDomain.video;
      const interest = 'film photography';
      const published =
          Video(videoId: 'published01', title: 'Published result');
      const stale = Video(videoId: 'unexpected1', title: 'Stale result');
      final engine = RecommendationService.forProfile(db, db.profileId);
      await tester.runAsync(() async {
        await connect();
        await engine.setInterests(domain, explicitInterests: [interest]);
      });
      final pending = Completer<List<Video>>();
      api.discoveryResults = (_) async =>
          api.requests == 1 ? const [published] : await pending.future;
      await show(tester);
      expect(api.queries, [interest]);
      expect(find.text(published.title!), findsOneWidget);
      Future<void> refresh() => tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      final staleRefresh = refresh();
      await tester.pump();
      expect(api.queries, [interest, interest]);

      late Completer<void> release;
      late Future<void> rank;
      late Future<void> change;
      await tester.runAsync(() async {
        final entered = Completer<void>();
        release = Completer<void>();
        addTearDown(() {
          if (!pending.isCompleted) pending.complete([]);
          if (!release.isCompleted) release.complete();
        });
        holdRank = () {
          entered.complete();
          return release.future;
        };
        rank = engine.rankMusic(const [], surface: 'test');
        await entered.future.timeout(const Duration(seconds: 5));
        change = reset
            ? engine.reset(domain)
            : engine.setLearningEnabled(domain, false);
      });
      await tester.pump();
      expect(find.text(published.title!), findsNothing);
      unawaited(refresh());
      await tester.pump();
      expect(api.queries, [interest, interest]);
      pending.complete(const [stale]);
      await tester.pump();
      await staleRefresh;
      expect(find.text(stale.title!), findsNothing);

      await tester.runAsync(() async {
        release.complete();
        await rank.timeout(const Duration(seconds: 5));
        await change.timeout(const Duration(seconds: 5));
      });
      await tester.pump();
      await tester.pump();
      expect(api.queries, [interest, interest]);
      expect(find.text(stale.title!), findsNothing);
      expect(engine.learningEnabled(domain), reset);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'For You retains a manual search through tab return and a failed refresh',
      (tester) async {
    await tester.runAsync(connect);
    final pendingRefresh = Completer<List<Video>>();
    api.discoveryResults = (query) {
      if (query == 'automatic suggestion') {
        return const [Video(videoId: 'learned0001', title: 'Learned result')];
      }
      if (api.requests == 1) throw StateError('Initial search unavailable');
      if (api.requests == 2) {
        return const [Video(videoId: 'manual00001', title: 'Manual result')];
      }
      if (api.requests == 3) return pendingRefresh.future;
      return const [Video(videoId: 'manual00002', title: 'New result')];
    };
    await show(tester, configuredFeed: const Text('Configured feed'));
    final search = find.byKey(const ValueKey('video-home-search-topic'));
    await tester.ensureVisible(search);
    await tester.tap(search);
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('video-discovery-query'));
    await tester.enterText(input, 'manual search');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(api.queries, ['manual search']);
    final retry = find.text('Could not fetch videos. Tap to try again.');
    expect(retry, findsOneWidget);
    playbackHistoryRevision.value++;
    await tester.pumpAndSettle();
    expect(api.requests, 1);
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('Manual result'), findsOneWidget);

    final feeds = find.byKey(const ValueKey('video-home-your-feeds'));
    await tester.ensureVisible(feeds);
    await tester.tap(feeds);
    await tester.pumpAndSettle();
    expect(find.text('Configured feed'), findsOneWidget);
    final forYou = find.byKey(const ValueKey('video-home-for-you'));
    await tester.ensureVisible(forYou);
    await tester.tap(forYou);
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(find.text('Manual result'), findsOneWidget);
    expect(api.requests, 2);

    final refresh =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final refreshed = refresh.onRefresh();
    await tester.pump();
    expect(api.requests, 3);
    expect(find.text('Manual result'), findsOneWidget);
    pendingRefresh.completeError(StateError('Temporarily unavailable'));
    await tester.pumpAndSettle();
    await refreshed;
    expect(find.text('Manual result'), findsOneWidget);
    discoveryQueries = ['automatic suggestion'];
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.queries, List.filled(4, 'manual search'));
    expect(api.pages, [1, 1, 2, 2]);
    expect(find.text('New result'), findsOneWidget);
    expect(find.text('Manual result'), findsNothing);
    await refreshHome(tester);
    expect(api.queries.last, 'automatic suggestion');
    expect(find.text('Learned result'), findsOneWidget);
    expect(find.text('New result'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'an empty new manual search removes results from the previous search',
      (tester) async {
    await tester.runAsync(connect);
    api.discoveryResults = (query) => query == 'first topic'
        ? const [Video(videoId: 'manual00001', title: 'First search result')]
        : const [];
    await show(tester);
    Future<void> searchFor(String query) async {
      final search = find.byKey(const ValueKey('video-home-search-topic'));
      await tester.ensureVisible(search);
      await tester.tap(search);
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('video-discovery-query')), query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    await searchFor('first topic');
    expect(find.text('First search result'), findsOneWidget);
    await searchFor('second topic');
    expect(api.queries, ['first topic', 'second topic']);
    expect(api.pages, [1, 1]);
    expect(find.text('First search result'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You excludes locally followed channels until unfollowed',
      (tester) async {
    const channelId = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    await tester.runAsync(() async {
      await connect();
      await db.addOfflineSubscription(const OfflineSubscription(
          channelId: channelId, channelName: 'Existing follow'));
      await remember('followed001', 'Video from an existing follow', 0,
          authorId: channelId);
    });
    await show(tester);
    expect(api.requests, 0);
    expect(find.text('Video from an existing follow'), findsNothing);
    final warmed = calls.last.arguments as Map;
    expect(warmed['subscriptionChannels'], [
      {'id': channelId, 'name': 'Existing follow'},
    ]);
    expect(warmed['events'], isEmpty);

    await tester.runAsync(() => db.deleteOfflineSubscription(channelId));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(api.requests, 0);
    expect(find.text('Video from an existing follow'), findsOneWidget);
    expect((calls.last.arguments as Map)['subscriptionChannels'], isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You waits for the complete signed-in follows list',
      (tester) async {
    const account =
        Server(url: 'https://invidious.example', authToken: 'test-only');
    const lateChannel = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    await tester.runAsync(() async {
      await db.upsertServer(account);
      await db.useServer(account);
      await remember('followed001', 'Known follow beyond ranking sample', 0,
          authorId: lateChannel);
      await remember('local000001', 'Eligible local video', 0);
    });
    app.setServer(account);
    final pending = Completer<List<Subscription>>();
    api.pendingFollows = pending.future;
    await show(tester, settle: false);
    await tester.pump();
    expect(find.text('Known follow beyond ranking sample'), findsNothing);
    expect(find.text('Eligible local video'), findsOneWidget,
        reason:
            'A card without a channel ID does not depend on roster membership.');
    expect(calls, isEmpty);

    pending.complete([
      for (var i = 0; i < 200; i++)
        Subscription('Other follow $i', 'UC${i.toString().padLeft(22, '0')}'),
      Subscription('Follow outside ranking sample', lateChannel),
    ]);
    await tester.pumpAndSettle();
    expect(api.requests, 0);
    expect(find.text('Known follow beyond ranking sample'), findsNothing);
    expect(find.text('Eligible local video'), findsOneWidget);
    final ranked = (calls.last.arguments as Map)['candidates'] as List;
    expect(ranked.whereType<Map>().map((row) => row['id']), ['local000001']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final limited in [false, true]) {
    testWidgets('For You handles a fast topic failure (rate limited: $limited)',
        (tester) async {
      await tester.runAsync(connect);
      discoveryQueries = ['failed', 'slow', 'queued'];
      final failed = Completer<List<Video>>();
      final slow = Completer<List<Video>>();
      api.discoveryResults =
          (query) => query == 'failed' ? failed.future : slow.future;
      await show(tester);
      var finished = false;
      final refresh = tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh()
          .whenComplete(() => finished = true);
      await tester.pump();
      expect(api.queries, ['failed', 'slow']);
      failed.completeError(limited
          ? InvidiousServiceError('Rate limited', statusCode: 429)
          : InvidiousServiceError('Topic unavailable', statusCode: 503));
      await tester.pump();
      final stoppedImmediately = finished;
      slow.complete(
          const [Video(videoId: 'found000001', title: 'Late suggestion')]);
      await tester.pumpAndSettle();
      await refresh;
      expect(api.queries, ['failed', 'slow']);
      final retry = find.text('Could not fetch videos. Tap to try again.');
      expect(retry, findsOneWidget);
      if (limited) {
        expect(stoppedImmediately, isTrue);
        expect(find.text('Late suggestion'), findsNothing);
      } else {
        expect(find.text('Late suggestion'), findsOneWidget);
        playbackHistoryRevision.value++;
        await tester.pumpAndSettle();
        expect(find.text('Late suggestion'), findsOneWidget,
            reason: 'Unrelated history changes must keep the usable preview.');
        expect(retry, findsOneWidget);
        expect(api.queries, ['failed', 'slow']);
        api.discoveryResults = (_) => const [publicVideo];
        await tester.ensureVisible(retry);
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(api.queries, ['failed', 'slow', ...discoveryQueries]);
        expect(api.pages, [1, 1, 1, 1, 1]);
        expect(retry, findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a completed topic appears while another search is still loading',
      (tester) async {
    await tester.runAsync(connect);
    discoveryQueries = ['slow topic', 'ready topic'];
    final slow = Completer<List<Video>>();
    api.discoveryResults = (query) async => query == 'slow topic'
        ? await slow.future
        : const [Video(videoId: 'found000001', title: 'Ready suggestion')];
    await show(tester, television: true);
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    await tester.pump();
    expect(api.queries, containsAll(discoveryQueries));
    expect(find.text('Ready suggestion'), findsOneWidget);
    expect(slow.isCompleted, isFalse);
    slow.completeError(StateError('Other topic unavailable'));
    await tester.pumpAndSettle();
    await refresh;
    expect(find.text('Ready suggestion'), findsOneWidget);
    expect(
        find.text('Could not fetch videos. Tap to try again.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'raw search results appear alongside prior cards before native ranking',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      await remember('local000001', 'From history', 0);
    });
    discoveryQueries = ['learned search'];
    api.discoveryResults = (_) => const [
          Video(videoId: 'found000001', title: 'Ready suggestion'),
        ];
    await show(tester, television: true);
    expect(find.text('From history'), findsOneWidget);
    final delayed = Completer<Map<String, Object?>>();
    final received = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map;
      received.addAll(arguments['events'] as List);
      return delayed.future;
    });
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    await tester.pump();
    expect(find.text('Ready suggestion'), findsOneWidget);
    expect(find.text('From history'), findsOneWidget);
    final newCard = find.byKey(const ValueKey('flow-card-found000001'));
    expect(find.descendant(of: newCard, matching: find.text('Why this?')),
        findsNothing);
    expect(received, isEmpty);
    delayed.complete({
      'state': <String, Object?>{},
      'ranked': [
        {'id': 'found000001', 'score': 2.0, 'reason': 'Ranked suggestion'},
        {'id': 'local000001', 'score': 1.0, 'reason': 'Ranked history'},
      ],
    });
    await tester.pumpAndSettle();
    await refresh;
    expect(
        tester
            .widgetList<TvVideoItem>(find.byType(TvVideoItem))
            .map((v) => v.video.videoId),
        ['found000001', 'local000001']);
    expect(find.descendant(of: newCard, matching: find.text('Why this?')),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  void onlineHomeTest(String description, WidgetTesterCallback check) {
    testWidgets(description, (tester) async {
      _OfflinePlatform(online: true);
      await tester.runAsync(connect);
      try {
        await check(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  onlineHomeTest(
      'Music waits for the visible For You discovery page even after local ranking',
      (tester) async {
    final previous = tester.binding.lifecycleState;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(previous ?? AppLifecycleState.resumed));
    discoveryQueries = ['space'];
    interestChips = [
      for (final id in ['nature', 'science'])
        {
          'id': id,
          'label': id,
          'queries': [id]
        },
    ];
    final pending = Completer<List<Video>>();
    final lastTopic = Completer<List<Video>>();
    api.discoveryResults = (query) {
      if (query == 'space') return pending.future;
      if (query == 'nature') {
        return const [Video(videoId: 'nature00001', title: 'Nature')];
      }
      if (query == 'science') return lastTopic.future;
      return const <Video>[];
    };
    await show(tester,
        settle: false, content: const ForYouWarmHost(child: FlowVideoHome()));
    final page = ForYouWarmHost.initialPageOf(
        tester.element(find.byType(FlowVideoHome)));
    var ready = false;
    unawaited(page!.then((_) => ready = true));
    await tester.pump();
    await tester.pump();
    final started = List.of(api.queries);
    final early = ready;
    pending.complete(
        const [Video(videoId: 'found000001', title: 'First discovery')]);
    await tester.pumpAndSettle();
    await tester.pump();
    final afterFirstPage = ready;
    final beforeFinalTopic = List.of(api.queries);
    lastTopic.complete(const [Video(videoId: 'science0001', title: 'Science')]);
    await tester.pumpAndSettle();
    await tester.pump();
    expect(started, ['space']);
    expect(early, isFalse);
    expect(find.text('First discovery'), findsOneWidget);
    expect(beforeFinalTopic, ['space', 'nature', 'science']);
    expect(afterFirstPage, isFalse);
    expect(ready, isTrue);
  });

  onlineHomeTest(
      'For You shares first online discovery with a matching topic chip',
      (tester) async {
    discoveryQueries = ['space'];
    interestChips = [
      {'id': 'space', 'label': 'Space', 'queries': discoveryQueries}
    ];
    final pending = Completer<List<Video>>();
    api.discoveryResults = (_) => pending.future;
    await show(tester, settle: false);
    await tester.pump();
    await tester.pump();
    final started = List.of(api.queries);
    pending.complete(
        const [Video(videoId: 'found000001', title: 'Shared discovery')]);
    await tester.pumpAndSettle();
    expect(started, ['space']);
    expect(api.queries, ['space']);
    expect(find.text('Shared discovery'), findsOneWidget);
    final chip = find.byKey(const ValueKey('flow-interest-space'));
    expect(chip, findsOneWidget);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.text('Shared discovery'), findsOneWidget);
    expect(api.requests, 1);
  });

  onlineHomeTest('For You refills a short page on a stale visit',
      (tester) async {
    var now = DateTime.utc(2026);
    discoveryQueries = ['space'];
    final fresh = [
      for (var i = 0; i < 8; i++)
        Video(videoId: 'fresh00000$i', title: 'New result $i')
    ];
    api.discoveryResults = (_) => api.requests == 1
        ? const [Video(videoId: 'found000001', title: 'First result')]
        : fresh;
    Future<void> visit(bool active) =>
        show(tester, content: FlowVideoHome(active: active, clock: () => now));
    List<String> ids() => tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items
        .map((video) => video.videoId)
        .toList();
    await visit(true);
    expect(ids(), ['found000001']);
    await visit(false);
    now = now.add(const Duration(hours: 6));
    await visit(true);
    expect(api.pages, [1, 2]);
    expect(ids(), unorderedEquals(fresh.map((video) => video.videoId)));
  });

  onlineHomeTest('For You rotates past three subjects without larger batches',
      (tester) async {
    var now = DateTime.utc(2026);
    discoveryQueries = ['space', 'science', 'books', 'art', 'nature', 'film'];
    api.discoveryResults =
        (_) => const [Video(videoId: 'found000001', title: 'Shared result')];
    Future<void> visit(bool active) =>
        show(tester, content: FlowVideoHome(active: active, clock: () => now));
    await visit(true);
    final batch = discoveryQueries.take(3).toList();
    expect(api.queries, batch);
    for (final subject in discoveryQueries) {
      final beforeVisit = api.queries.length;
      await visit(false);
      now = now.add(const Duration(hours: 6));
      await visit(true);
      expect(api.queries.skip(beforeVisit), [subject]);
      expect(api.requests, beforeVisit + 1);
    }
    final beforeRefresh = api.queries.length;
    await refreshHome(tester);
    expect(api.queries.skip(beforeRefresh), batch);
    expect(api.requests, beforeRefresh + batch.length);
  });

  testWidgets(
      'For You restores public previews on cold start and resumes paging',
      (tester) async {
    _OfflinePlatform(online: true);
    await tester.runAsync(connect);
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var now = DateTime.utc(2026);
    discoveryQueries = ['private query'];
    const channelId = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    api.discoveryResults = (_) => [
          for (var i = 0; i < 8; i++)
            Video(
                videoId: 'found000${api.requests}0$i',
                title: 'Result $i',
                authorId: i == 0 ? channelId : null,
                isListed: i != 1),
        ];
    Future<void> visit() => show(tester,
        content: ForYouWarmHost(child: FlowVideoHome(clock: () => now)));
    Future<void> close() async {
      await tester.pumpWidget(const SizedBox.shrink());
      RecommendationService.forgetProfile(db, db.profileId);
    }

    List<String> ids() => tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items
        .map((video) => video.videoId)
        .toList();
    await visit();
    final original = ids();
    expect(original, hasLength(8));
    expect(api.pages, [1]);
    final stored = db.getSettings(videoForYouCacheSettingName)?.value;
    expect(stored, isNotNull);
    expect(stored, isNot(contains('private query')));
    expect(stored, isNot(contains('found000101')));
    await close();
    await tester.runAsync(() async {
      await db.addOfflineSubscription(const OfflineSubscription(
          channelId: channelId, channelName: 'After startup'));
      await db.saveFilter(VideoFilter(value: 'Result 2'));
      await db.saveProgress(Progress(0.4, 'found000103'));
    });
    now = now.add(const Duration(hours: 5));
    await visit();
    final fresh = ids();
    expect(fresh, original.where((id) => int.parse(id[10]) >= 4));
    expect(api.pages, [1]);
    await close();
    now = now.add(const Duration(hours: 1));
    await visit();
    expect(api.pages, [1, 2]);
    expect(ids().where(fresh.contains), hasLength(3));
    await close();
    await visit();
    expect(api.pages, [1, 2]);
    await tester.tap(find.byKey(const ValueKey('video-home-refresh-shelf')));
    await tester.pumpAndSettle();
    expect(api.pages, [1, 2, 3]);
    expect(ids().where(original.contains), isEmpty);
    await close();
  });

  testWidgets(
      'For You keeps the published page on remount and rotates only '
      'part of it on a later visit', (tester) async {
    _OfflinePlatform(online: true);
    await tester.runAsync(connect);
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var now = DateTime.utc(2026);
    discoveryQueries = ['space', 'science'];
    api.discoveryResults = (_) => [
          for (var i = 0; i < 4; i++)
            Video(videoId: 'found000${api.requests}0$i', title: 'Result $i'),
        ];
    Future<void> visit(int mount, {bool active = true}) => show(tester,
        content: ForYouWarmHost(
            child: FlowVideoHome(
                key: ValueKey(mount), active: active, clock: () => now)));
    List<String> ids() => tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items
        .map((video) => video.videoId)
        .toList();
    await visit(1);
    final original = ids();
    expect(original, hasLength(8));
    expect(api.queries, ['space', 'science']);
    now = now.add(const Duration(hours: 5));
    await visit(2);
    expect(ids(), original);
    expect(api.requests, 2);
    await visit(2, active: false);
    now = now.add(const Duration(hours: 1));
    await tester.pump();
    expect(api.requests, 2);
    await visit(2);
    final updated = ids();
    expect(api.queries, ['space', 'science', 'space']);
    expect(updated.toSet(), hasLength(8));
    expect(updated.take(6), original.take(6));
    expect(updated.where(original.contains), hasLength(6));
    await visit(3);
    expect(ids(), updated);
    expect(api.requests, 3);
    await refreshHome(tester);
    expect(api.queries, ['space', 'science', 'space', 'space', 'science']);
    expect(ids().where(updated.contains), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'For You rechecks filters, manual paging and the instance '
      'when restoring the same session', (tester) async {
    _OfflinePlatform(online: true);
    await tester.runAsync(connect);
    final lifecycle = tester.binding.lifecycleState;
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
        lifecycle ?? AppLifecycleState.detached));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    discoveryQueries = ['space'];
    api.discoveryResults = (_) => [
          const Video(videoId: 'hidden00001', title: 'Filtered result'),
          Video(
              videoId: 'found00000${api.requests}',
              title: 'Result ${api.requests}'),
        ];
    Future<void> visit(int mount) => show(tester,
        content: ForYouWarmHost(child: FlowVideoHome(key: ValueKey(mount))));
    await visit(1);
    expect(find.text('Result 1'), findsOneWidget);
    expect(find.text('Filtered result'), findsOneWidget);
    await tester
        .runAsync(() => db.saveFilter(VideoFilter(value: 'Filtered result')));
    await visit(2);
    expect(find.text('Filtered result'), findsNothing);
    expect(find.text('Result 1'), findsOneWidget);
    expect(api.pages, [1]);
    await refreshHome(tester);
    expect(api.pages, [1, 2]);
    expect(find.text('Result 2'), findsOneWidget);
    await show(tester, content: const ForYouWarmHost(child: SizedBox.shrink()));
    await tester.runAsync(() async {
      const replacement = Server(url: 'https://second-instance.example');
      await db.upsertServer(replacement);
      await db.useServer(replacement);
      app.setServer(replacement);
    });
    await visit(3);
    expect(find.text('Result 2'), findsNothing);
    expect(find.text('Result 3'), findsOneWidget);
    expect(api.pages, [1, 2, 1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a delayed For You refresh cannot advance a newly selected topic',
      (tester) async {
    const account =
        Server(url: 'https://invidious.example', authToken: 'test-only');
    await tester.runAsync(() async {
      await db.upsertServer(account);
      await db.useServer(account);
      await remember('local000001', 'Main feed', 0);
    });
    app.setServer(account);
    api.retainFollows = false;
    discoveryQueries = ['for you'];
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science']
      }
    ];
    api.discoveryResults = (_) => [
          Video(
              videoId: 'found00000${api.requests}',
              title: 'Topic page ${api.requests}')
        ];
    await show(tester);
    expect(api.queries, ['science']);
    final gate = Completer<List<Subscription>>();
    api.pendingFollows = gate.future;
    final reads = api.followReads;
    final pending = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pumpAndSettle();
    expect(api.followReads, reads + 1);
    final chip = find.byKey(const ValueKey('flow-interest-science'));
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.text('Topic page 1'), findsOneWidget);
    gate.complete([]);
    await tester.pumpAndSettle();
    await pending;
    expect(api.queries, ['science']);
    expect(find.text('Topic page 1'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'For You hides pending channels while a roster expires '
      'and keeps eligible cards in order afterward', (tester) async {
    _OfflinePlatform(online: true);
    const account =
        Server(url: 'https://invidious.example', authToken: 'test-only');
    const followed = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const other = 'UCbbbbbbbbbbbbbbbbbbbbbb';
    await tester.runAsync(() async {
      await db.upsertServer(account);
      await db.useServer(account);
    });
    app.setServer(account);
    discoveryQueries = ['space'];
    api.retainFollows = false;
    api.discoveryResults = (_) => const [
          Video(videoId: 'found000001', title: 'First', authorId: other),
          Video(
              videoId: 'found000002', title: 'New follow', authorId: followed),
          Video(videoId: 'found000003', title: 'Third', authorId: other),
        ];
    List<String> ids() => tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items
        .map((video) => video.videoId)
        .toList();
    await show(tester);
    final before = ids();
    expect(before, hasLength(3));
    await show(tester, active: false);
    final gate = Completer<List<Subscription>>();
    api.pendingFollows = gate.future;
    await show(tester, settle: false);
    await tester.pump();
    expect(ids(), isEmpty);
    gate.complete([Subscription('New follow', followed)]);
    await tester.pumpAndSettle();
    expect(ids(), before.where((id) => id != 'found000002'));
    expect(api.requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You loads once from a public watched seed when online',
      (tester) async {
    _OfflinePlatform(online: true);
    const seed = 'watched0001';
    const newVideo = 'newwatch001';
    await tester.runAsync(() async {
      await connect();
      final history = HistoryVideoCache(seed, 'Watched seed', 'Creator', '')
        ..rememberPlaybackSource(const Video(videoId: seed, isListed: true),
            profileId: db.profileId);
      await db.recordPlaybackHistory(PlaybackHistoryOrigin.video, history);
      await db.saveProgress(Progress(1, seed));
    });
    api.relatedBySeed[seed] = const [
      Video(videoId: seed, title: 'Watched seed'),
      Video(videoId: newVideo, title: 'New discovery'),
    ];
    await show(tester);
    expect(api.metadataSeeds, [seed]);
    expect(find.text('Watched seed'), findsNothing);
    expect(find.text('New discovery'), findsOneWidget);
    await tester.runAsync(() => db.saveProgress(Progress(1, newVideo)));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text('New discovery'), findsNothing);
    expect(api.metadataSeeds, [seed]);
    expect(db.getPlaybackHistory(PlaybackHistoryOrigin.video).single.videoId,
        seed);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('For You cold start offers search without a discovery request',
      (tester) async {
    _OfflinePlatform(online: true);
    await tester.runAsync(connect);
    await show(tester);
    expect(api.queries, isEmpty);
    expect(api.metadataSeeds, isEmpty);
    expect(
        find.byKey(const ValueKey('video-home-search-topic')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('missing native engine shows unranked local items honestly',
      (tester) async {
    await tester.runAsync(() => remember('video000001', 'Local video', 0));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            channel, (_) async => throw MissingPluginException());
    await show(tester);
    expect(find.text('Local video'), findsOneWidget);
    expect(find.text('Why this?'), findsNothing);
    final locals =
        AppLocalizations.of(tester.element(find.byType(FlowVideoHome)))!;
    expect(find.text(locals.flowRecommendationUnavailable), findsOneWidget);
    expect(api.requests, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'For You refresh excludes watched and followed videos before ranking',
      (tester) async {
    const account =
        Server(url: 'https://invidious.example', authToken: 'test-only');
    await tester.runAsync(() async {
      await db.upsertServer(account);
      await db.useServer(account);
      for (var i = 0; i < 80; i++) {
        await remember('local${i.toString().padLeft(6, '0')}', 'Local $i',
            i == 0 ? 0.4 : 1);
      }
    });
    app.setServer(account);
    api.follows = [
      Subscription('Followed creator', 'UCaaaaaaaaaaaaaaaaaaaaaa')
    ];
    await tester.runAsync(() => WatchRepository.forDatabase(db)!
        .mergeRemote(account.accountId, {'remote00001'}, complete: true));
    discoveryQueries = ['first interest', 'second interest'];
    api.discoveryResults = (query) {
      final prefix = query == discoveryQueries.first ? 'first' : 'other';
      return [
        const Video(videoId: 'local000000', title: 'Already watched locally'),
        const Video(
            videoId: 'remote00001', title: 'Already watched on the server'),
        const Video(
            videoId: 'followed001',
            title: 'Followed video',
            authorUrl: '/channel/UCaaaaaaaaaaaaaaaaaaaaaa'),
        for (var i = 0; i < 19; i++)
          Video(
              videoId: '$prefix${i.toString().padLeft(6, '0')}',
              title: 'Discovery result $i'),
      ];
    };
    await show(tester);
    expect(api.queries, isEmpty);
    await refreshHome(tester);
    expect(api.queries, discoveryQueries);
    final ranked = (calls.last.arguments as Map)['candidates'] as List;
    expect(ranked, hasLength(38));
    final ids = ranked.whereType<Map>().map((row) => row['id']).toSet();
    expect(ids, hasLength(ranked.length));
    expect(ids, containsAll(['first000000', 'other000000']));
    expect(ids.intersection({'local000000', 'remote00001', 'followed001'}),
        isEmpty);
    expect(find.text('Followed video'), findsNothing);
    expect(db.getPlaybackHistory(PlaybackHistoryOrigin.video), hasLength(80));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final television in [false, true]) {
    testWidgets('For You excludes all started local playback (TV: $television)',
        (tester) async {
      const account =
          Server(url: 'https://invidious.example', authToken: 'test-only');
      const zero = 'zero0000001';
      const old = 'old00000001';
      const completed = 'done0000001';
      const remote = 'remote00001';
      const reset = 'reset000001';
      const recent = 'recent00001';
      await tester.runAsync(() async {
        await db.upsertServer(account);
        await db.useServer(account);
        await settings.setHomeTabsLayout(
            HomeTabsLayout(enabledOrder: [HomeTabsLayout.forYou]));
        await remember(zero, 'Unstarted', 0);
        await remember(recent, 'Recent partial', 0.4);
        await db.recordPlaybackHistory(
            PlaybackHistoryOrigin.video,
            HistoryVideoCache(old, 'Old partial', 'Creator', '',
                lengthSeconds: 300)
              ..created = DateTime.now().subtract(const Duration(days: 180)));
        await db.saveProgress(Progress(0.4, old, positionSeconds: 120));
        await remember(completed, 'Completed', 0.9);
        await remember(remote, 'Remote only', 0);
        await remember(reset, 'Reset playback', 0.4);
        final watch = WatchRepository.forDatabase(db)!;
        await watch.mergeRemote(account.accountId, {remote, reset},
            complete: true);
        await watch.mark(reset, false, account: account);
        expect(watch.isWatched(old), isFalse);
        expect(watch.isWatched(completed), isTrue);
        expect(watch.isWatched(remote), isTrue);
        expect(watch.isWatched(reset), isFalse);
      });
      app.setServer(account);
      List<String> ids() => tester
          .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
          .items
          .map((video) => video.videoId)
          .toList();

      await show(tester, television: television);
      final original = ids();
      expect(original.toSet(), {zero, reset});

      // Even a sub-percent playback tick must immediately exclude the card.
      await tester.runAsync(() => db.saveProgress(Progress(0.001, zero)));
      await tester.pumpAndSettle();
      expect(ids(), [reset]);

      // A stale server membership must not undo explicit Mark unwatched.
      await tester.runAsync(() async {
        final watch = WatchRepository.forDatabase(db)!;
        await watch.mark(old, false, account: account);
        await watch.mergeRemote(account.accountId, {old, remote, reset},
            complete: true);
      });
      await tester.pumpAndSettle();
      expect(ids(), [reset, old]);
      expect(db.getPlaybackHistory(PlaybackHistoryOrigin.video), hasLength(6));

      await tester.pumpWidget(const SizedBox.shrink());
      await show(tester, television: television);
      expect(ids().toSet(), {reset, old});
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('For You progress admission is scoped to the current profile',
      (tester) async {
    const shared = 'shared00001';
    final first = db.profileId;
    final second = (await tester.runAsync(() async {
      await remember(shared, 'First profile playback', 0.4);
      final other = await db.createProfile('Other');
      final owner = db.forProfile(other.id);
      await owner.recordPlaybackHistory(PlaybackHistoryOrigin.video,
          HistoryVideoCache(shared, 'Second profile unstarted', 'Creator', ''));
      await owner.saveProgress(Progress(0, shared));
      return other.id;
    }))!;
    addTearDown(() => RecommendationService.forProfile(db, first).dispose());
    await show(tester);
    expect(find.text('First profile playback'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() => db.useProfile(second));
    app.changeProfile(second);
    await show(tester, homeKey: ValueKey(second));
    expect(find.text('Second profile unstarted'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pending For You refresh cannot restore a newly started card',
      (tester) async {
    await tester.runAsync(() async {
      await remember('local000001', 'Removed video', 0);
      await remember('local000002', 'Remaining video', 0);
    });
    await show(tester);
    expect(find.text('Removed video'), findsOneWidget);
    expect(find.text('Remaining video'), findsOneWidget);

    final gate = Completer<void>();
    var refreshStarted = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final candidates = (call.arguments as Map)['candidates'] as List;
      refreshStarted = true;
      await gate.future;
      return {
        'state': <String, Object?>{},
        'ranked': [
          for (final item in candidates.whereType<Map>())
            {'id': item['id'], 'score': 1.0, 'reason': 'Local'}
        ]
      };
    });
    final refresh =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final refreshed = refresh.onRefresh();
    await tester.pump();
    expect(refreshStarted, isTrue);
    await tester.runAsync(() => db.saveProgress(Progress(0.4, 'local000001')));
    await tester.pump();
    expect(find.text('Removed video'), findsNothing);
    expect(find.text('Remaining video'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    await refreshed;
    expect(find.text('Removed video'), findsNothing);
    expect(find.text('Remaining video'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('pending For You refresh cannot restore a deleted history card',
      (tester) async {
    await tester.runAsync(() async {
      await remember('local000001', 'Removed video', 0);
      await remember('local000002', 'Remaining video', 0);
    });
    await show(tester);
    expect(find.text('Removed video'), findsOneWidget);
    expect(find.text('Remaining video'), findsOneWidget);

    final gate = Completer<void>();
    var refreshStarted = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final candidates = (call.arguments as Map)['candidates'] as List;
      refreshStarted = true;
      await gate.future;
      return {
        'state': <String, Object?>{},
        'ranked': [
          for (final item in candidates.whereType<Map>())
            {'id': item['id'], 'score': 1.0, 'reason': 'Local'}
        ]
      };
    });
    final refresh =
        tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
    final refreshed = refresh.onRefresh();
    await tester.pump();
    expect(refreshStarted, isTrue);
    await tester.runAsync(() => db.deleteLocalHistory('local000001'));
    playbackHistoryRevision.value++;
    await tester.pump();
    expect(find.text('Removed video'), findsNothing);
    expect(find.text('Remaining video'), findsOneWidget);

    gate.complete();
    await tester.pumpAndSettle();
    await refreshed;
    expect(find.text('Removed video'), findsNothing);
    expect(find.text('Remaining video'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final openResult in [false, true]) {
    final when =
        openResult ? 'after visiting a result' : 'as playback advances';
    testWidgets('merged For You keeps its cards in place $when',
        (tester) async {
      await tester.runAsync(() async {
        await connect();
        await settings.setHomeTabsLayout(
            HomeTabsLayout(enabledOrder: [HomeTabsLayout.forYou]));
        await remember('local000001', 'First local video', 0);
        await remember('local000002', 'Second local video', 0);
      });
      discoveryQueries = ['new videos'];
      api.discoveryResults = (_) => const [
            Video(videoId: 'found000001', title: 'Discovered video'),
          ];
      await show(tester, disableAnimations: true);
      expect(api.queries, isEmpty);
      await refreshHome(tester);
      expect(api.queries, ['new videos']);

      // Inspect the full feed: removing a visible card can bring another
      // existing card into the lazily built viewport.
      List<Video> cards() => tester
          .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
          .items
          .toList();
      final before = cards();
      expect(before.length, greaterThan(1));
      final first = before.first;

      // The native ranker can omit a recently seen card and reorder the rest.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final candidates = (call.arguments as Map)['candidates'] as List;
        return {
          'state': <String, Object?>{},
          'summary': {'discoveryQueries': discoveryQueries},
          'ranked': [
            for (final candidate in candidates.whereType<Map>())
              if (candidate['id'] != first.videoId)
                {'id': candidate['id'], 'score': 1.0, 'reason': 'Local'},
          ],
        };
      });
      if (openResult) {
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(navigator
            .push<void>(MaterialPageRoute(builder: (_) => const Scaffold())));
        await tester.pumpAndSettle();
        await tester.runAsync(() =>
            RecommendationService.forProfile(db, db.profileId)
                .recordVideoClick(first, occurrenceId: 'opened-from-home'));
        navigator.pop();
      } else {
        await tester.runAsync(() async {
          final watch = WatchRepository.forDatabase(db)!;
          expect(await watch.recordPlayback('local000001', 0.2, 0), isTrue);
        });
      }
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(
          cards().map((video) => video.videoId),
          before
              .where((video) => openResult || video.videoId != 'local000001')
              .map((video) => video.videoId));
      expect(api.queries, ['new videos']);

      final refresh =
          tester.widget<RefreshIndicator>(find.byType(RefreshIndicator));
      final refreshed = refresh.onRefresh();
      await tester.pumpAndSettle();
      await refreshed;
      expect(cards(), isNotEmpty);
      expect(find.byKey(ValueKey('flow-video-${first.videoId}')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'For You and a learned topic keep their card delegate during scroll',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      for (var i = 0; i < 6; i++) {
        await remember('local00000$i', 'Local $i', 0);
      }
    });
    interestChips = [
      {
        'id': 'music',
        'label': 'Music',
        'queries': ['music videos']
      }
    ];
    api.discoveryResults = (_) => [
          for (var i = 0; i < 6; i++)
            Video(videoId: 'found00000$i', title: 'Found $i'),
        ];

    await show(tester, disableAnimations: true);
    final feed = find.byKey(const PageStorageKey('flow-video-home'));
    final list = find.descendant(of: feed, matching: find.byType(SliverList));
    final controller = tester.widget<CustomScrollView>(feed).controller!;

    Future<void> verifyScroll() async {
      final delegate = tester.widget<SliverList>(list).delegate;
      final next = controller.offset + 12;
      controller.jumpTo(next);
      await tester.pump();
      expect(controller.offset, next);
      expect(tester.widget<SliverList>(list).delegate, same(delegate));
    }

    await verifyScroll();
    final topic = find.byKey(const ValueKey('flow-interest-music'));
    await tester.ensureVisible(topic);
    await tester.tap(topic);
    await tester.pumpAndSettle();
    final forYou = find.byKey(const ValueKey('video-home-for-you'));
    expect(tester.widget<ChoiceChip>(forYou).selected, isFalse);
    expect(api.queries, ['music videos']);
    await verifyScroll();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('deactivating Home discards a pending local ranking',
      (tester) async {
    await tester.runAsync(() => remember('video000001', 'Local video', 0));
    final pending = Completer<Map<String, Object?>>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) => pending.future);
    await show(tester, settle: false);
    await tester.pump();
    await show(tester, active: false);
    pending.complete({
      'state': <String, Object?>{},
      'ranked': [
        {'id': 'video000001', 'score': 1.0, 'reason': 'Old result'}
      ]
    });
    await tester.pumpAndSettle();
    expect(find.text('Local video'), findsNothing);
    expect(find.text('Why this?'), findsNothing);
    expect(api.requests, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('small phone with large text keeps resumed cards scrollable',
      (tester) async {
    await tester.runAsync(() =>
        settings.setHomeTabsLayout(HomeTabsLayout(continueWatching: true)));
    await tester.runAsync(
        () => remember('resume00001', 'Resume a long video title', 0.4));
    await show(tester, scale: 2);
    expect(find.text('Continue watching'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Home chips restore each feed to its own reading position',
      (tester) async {
    await tester.runAsync(() async {
      await connect();
      for (var i = 0; i < 8; i++) {
        await remember('local00000$i', 'Local $i', 0);
      }
    });
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science videos']
      }
    ];
    api.discoveryResults = (_) => [
          for (var i = 0; i < 8; i++)
            Video(videoId: 'found00000$i', title: 'Found $i'),
        ];
    await show(tester, disableAnimations: true);
    final feed = find.byKey(const PageStorageKey('flow-video-home'));
    final controller = tester.widget<CustomScrollView>(feed).controller!;
    Future<void> select(String key) async {
      final chip = find.byKey(ValueKey(key));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    await tester.drag(feed, const Offset(0, -600));
    await tester.pumpAndSettle();
    final forYouOffset = controller.offset;
    expect(forYouOffset, greaterThan(0));
    await select('flow-interest-science');
    expect(controller.offset, 0);

    await tester.drag(feed, const Offset(0, -340));
    await tester.pumpAndSettle();
    final topicOffset = controller.offset;
    expect(topicOffset, greaterThan(0));
    expect(topicOffset, isNot(forYouOffset));
    await select('video-home-for-you');
    expect(controller.offset, forYouOffset);
    await select('flow-interest-science');
    expect(controller.offset, topicOffset);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final reconnect in [false, true]) {
    testWidgets(
        'TV refresh keeps focus through a pending request (reconnect: $reconnect)',
        (tester) async {
      final platform = _OfflinePlatform(online: null);
      await tester.runAsync(() async {
        await connect();
        if (!reconnect) await remember('local000001', 'Local video', 0);
      });
      discoveryQueries = ['space videos'];
      final pending = Completer<List<Video>>();
      api.discoveryResults = (_) => pending.future;
      await show(tester, television: true);
      if (reconnect) {
        await platform.changeConnection(false);
        await tester.pumpAndSettle();
        await platform.changeConnection(true);
        await tester.pumpAndSettle();
        final locals =
            AppLocalizations.of(tester.element(find.byType(FlowVideoHome)))!;
        expect(find.byTooltip(locals.flowHomeOnlineRefresh), findsOneWidget);
      }
      expect(api.queries, isEmpty);
      final refresh = find.widgetWithIcon(IconButton, Icons.refresh);
      final icon = find.descendant(of: refresh, matching: find.byType(Icon));
      Focus.of(tester.element(icon)).requestFocus();
      await tester.pumpAndSettle();
      expect(_hasPrimaryFocus(tester, refresh), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(api.queries, ['space videos']);
      expect(_hasPrimaryFocus(tester, refresh), isTrue,
          reason: 'A pending request must keep the remote on Refresh');
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(api.queries, ['space videos']);
      expect(
          find.text('Local video'), reconnect ? findsNothing : findsOneWidget);
      expect(find.text('Discovered video'), findsNothing);

      pending.complete(const [
        Video(videoId: 'found000001', title: 'Discovered video'),
      ]);
      await tester.pumpAndSettle();
      expect(api.queries, ['space videos']);
      expect(find.text('Discovered video'), findsOneWidget);
      expect(_hasPrimaryFocus(tester, refresh), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  onlineHomeTest('a chip cooldown cannot restore previews omitted by ranking',
      (tester) async {
    const kept = Video(videoId: 'found000001', title: 'Ranked');
    const omitted = Video(videoId: 'found000002', title: 'Preview only');
    api.discoveryResults = (query) {
      if (query == 'science') {
        throw InvidiousServiceError('Rate limited',
            statusCode: 429, retryAfter: const Duration(minutes: 2));
      }
      return const [kept, omitted];
    };
    final submitted = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final rows = ((call.arguments as Map)['candidates'] as List).cast<Map>();
      submitted.addAll(rows.map((row) => row['id'] as String));
      return {
        'state': <String, Object?>{},
        'summary': {
          'discoveryQueries': ['space'],
          if (rows.isNotEmpty)
            'interestChips': [
              {
                'id': 'science',
                'label': 'Science',
                'queries': ['science']
              }
            ],
        },
        'ranked': [
          if (rows.isNotEmpty)
            {'id': kept.videoId, 'score': 1.0, 'reason': 'Local'},
        ],
      };
    });
    Iterable<String> ids() => tester
        .widget<CommunityBrowse<Video>>(find.byType(CommunityBrowse<Video>))
        .items
        .map((video) => video.videoId);

    await show(tester);
    expect(submitted, [kept.videoId, omitted.videoId]);
    expect(api.queries, ['space', 'science']);
    expect(ids(), [kept.videoId]);
    await refreshHome(tester);
    expect(api.queries, ['space', 'science']);
    expect(
        find.text('Could not fetch videos. Tap to try again.'), findsOneWidget);
    expect(ids(), [kept.videoId]);
  });

  testWidgets('reconnecting after the only public seed becomes restricted',
      (tester) async {
    final platform = _OfflinePlatform();
    await tester.runAsync(() async {
      await connect();
      await rememberPublicVideo();
    });
    interestChips = [
      {
        'id': 'science',
        'label': 'Science',
        'queries': ['science']
      },
    ];
    api.discoveryResults =
        (_) => const [Video(videoId: 'found000001', title: 'Science news')];
    final search = find.byKey(const ValueKey('video-home-search-topic'));
    await show(tester);
    expect(listedSource(tester).canRoutePublicly, isTrue);
    expect(search, findsNothing);
    await tester.runAsync(() async {
      await api.appendLocalPlaylistEntries(localWatchLaterId, [
        publicVideo.copyWith(isListed: false, watchSource: account),
      ]);
    });
    await tester.pumpAndSettle();
    expect(listedSource(tester).watchSource, account);
    expect(api.queries, isEmpty);

    await platform.changeConnection(true);
    await tester.pumpAndSettle();
    expect(api.metadataSeeds, isEmpty);
    expect(api.queries, ['science']);
    expect(find.byKey(const ValueKey('flow-interest-science')), findsOneWidget);
    expect(tester.widget<ActionChip>(search).onPressed, isNotNull);
    expect(listedSource(tester).watchSource, account);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV reranking keeps D-pad targets matched to displayed cards',
      (tester) async {
    await tester.runAsync(() async {
      await remember('video000001', 'First video', 0);
      await remember('video000002', 'Second video', 0);
    });
    var reverse = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      final candidates = (call.arguments as Map)['candidates'] as List;
      return {
        'state': <String, Object?>{},
        'ranked': [
          for (final candidate in reverse ? candidates.reversed : candidates)
            {'id': (candidate as Map)['id'], 'score': 1.0, 'reason': 'Local'}
        ],
      };
    });
    await show(tester, television: true);
    final before = tester
        .widgetList<TvVideoItem>(find.byType(TvVideoItem))
        .map((card) => card.video.videoId)
        .toList();
    expect(before, hasLength(2));
    reverse = true;
    await tester.runAsync(() =>
        RecommendationService.forProfile(db, db.profileId)
            .setLearningEnabled(RecommendationDomain.video, true));
    await tester.pump();
    // Database notifications launch work in the real async zone. Let the
    // mocked platform reply return there before settling animation frames.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    final cards = tester.widgetList<TvVideoItem>(find.byType(TvVideoItem));
    expect(cards.map((card) => card.video.videoId), before.reversed);
    for (final card in cards) {
      final builder = find.descendant(
          of: find.byWidget(card),
          matching:
              find.byType(BlocBuilder<VideoInListCubit, VideoInListState>));
      // TvVideoItem's D-pad handler opens this cubit's retained video.
      final target =
          tester.element(builder).read<VideoInListCubit>().state.video;
      expect(target?.videoId, card.video.videoId);
      expect(target?.title, card.video.title);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final feedback in [
    RecommendationFeedback.notInterested,
    RecommendationFeedback.block,
  ]) {
    testWidgets('${feedback.name} excludes cards before reranking completes',
        (tester) async {
      const authorId = 'UCaaaaaaaaaaaaaaaaaaaaaa';
      const excluded = 'Exclude this video';
      const kept = 'Keep this video';
      const sameCreator = 'Another video from this creator';
      await tester.runAsync(() async {
        await remember('video000001', excluded, 0, authorId: authorId);
        await remember('video000002', kept, 0);
        await remember('video000003', sameCreator, 0, authorId: authorId);
      });
      await show(tester, television: true);
      expect(find.text(excluded), findsOneWidget);
      expect(find.text(kept), findsOneWidget);
      expect(find.text(sameCreator), findsOneWidget);
      final pending = Completer<Map<String, Object?>>();
      addTearDown(() {
        if (!pending.isCompleted) {
          pending
              .complete({'state': <String, Object?>{}, 'ranked': <Object?>[]});
        }
      });
      var waiting = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        final events = (call.arguments as Map)['events'] as List;
        if (events.isNotEmpty) {
          return {'state': <String, Object?>{}, 'ranked': <Object?>[]};
        }
        waiting = true;
        return pending.future;
      });
      await tester.runAsync(() =>
          RecommendationService.forProfile(db, db.profileId).feedback(
              const Video(
                  videoId: 'video000001', title: excluded, authorId: authorId),
              RecommendationDomain.video,
              feedback));
      await tester.pump();
      await tester.pump();
      expect(waiting, isTrue);
      expect(find.text(excluded), findsNothing);
      expect(find.text(kept), findsOneWidget);
      expect(
          find.text(sameCreator),
          feedback == RecommendationFeedback.block
              ? findsNothing
              : findsOneWidget);
      pending.complete({
        'state': <String, Object?>{},
        'ranked': [
          {'id': 'video000002', 'score': 1.0, 'reason': 'Local'},
        ],
      });
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.text(sameCreator), findsNothing,
          reason: 'The native rank can suppress the rest of the creator.');
      expect(find.text(kept), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
