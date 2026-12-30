import 'dart:async';

import 'package:clipious/home/models/db/home_layout.dart';

import 'package:clipious/app/states/app.dart';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/comments/models/comment.dart';
import 'package:clipious/comments/models/video_comments.dart';
import 'package:clipious/comments/views/components/comments_container.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/podcasts/services/podcast_player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/services/watch_notes.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:clipious/videos/views/components/recommended_videos.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';
import 'package:clipious/videos/views/screens/comments_tab.dart';
import 'package:clipious/videos/views/screens/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';
import '../../test_settings_cubit.dart';

const _playing = Video(videoId: 'playing', title: 'Playlist entry one');
const _next = Video(videoId: 'next', title: 'Playlist entry two');
const _details = Video(
  videoId: 'details',
  title: 'Details without interrupting playback',
  author: 'A channel',
  authorId: 'channel',
  lengthSeconds: 90,
);

class _Service extends Service {
  late final response = Completer<Video>();
  final requestedIds = <String>[];
  VideoLoadObserver? observer;
  final comments = <Comment>[];
  bool unavailable = false;

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      VideoLoadObserver? loadObserver,
      void Function(BackendPlayback request)? onBackendRequest}) {
    requestedIds.add(videoId);
    observer = loadObserver;
    if (unavailable) return Future.error(StateError('Metadata unavailable'));
    return response.future;
  }

  @override
  Future<VideoComments> getComments(String videoId,
          {String? continuation, String? sortBy, String? source}) async =>
      VideoComments(comments.length, videoId, null, comments);

  @override
  Future<bool> isLoggedIn() async => false;

  @override
  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async =>
      [];
}

DownloadedVideo _savedVideo(Server server) {
  final audio = AdaptiveFormat(
      null,
      '128000',
      null,
      'https://inv.example/videoplayback?itag=251',
      '251',
      'audio/webm; codecs="opus"',
      '12345',
      '1700000000000',
      'RECTANGULAR',
      'webm',
      'opus',
      null,
      null);
  final video = AdaptiveFormat(
      null,
      '1000000',
      null,
      'https://inv.example/videoplayback?itag=248',
      '248',
      'video/webm; codecs="vp9"',
      '54321',
      '1700000000000',
      'RECTANGULAR',
      'webm',
      'vp9',
      '1080p',
      '1080');
  final proof = DownloadPlaybackProvenance.create(
      video: _details.copyWith(adaptiveFormats: [audio, video]),
      server: server,
      audioOnly: false,
      container: DownloadContainer.webm,
      audio: audio,
      videoFormat: video,
      byteLength: 10000,
      sha256: 'a' * 64)!;
  return DownloadedVideo(
      videoId: _details.videoId,
      title: 'Saved video title',
      author: 'Saved channel',
      profileId: server.profileId,
      accountId: server.accountId,
      lengthSeconds: 90,
      quality: '1080p',
      container: DownloadContainer.webm,
      downloadComplete: true,
      playbackProvenance: proof,
      storageUri: 'content://downloads/tree/library/document/video',
      folderUri: 'content://downloads/tree/library');
}

class _Downloads extends Cubit<DownloadManagerState>
    implements DownloadManagerCubit {
  _Downloads() : super(const DownloadManagerState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends Fake implements SettingsCubit {
  _Settings(bool? autoplay, this.appCubit, {bool distractionFree = true})
      : state = SettingsState.init().copyWith(settings: {
          if (autoplay != null)
            playerAutoplayOnLoad:
                SettingsValue(playerAutoplayOnLoad, '$autoplay'),
          useReturnYoutubeDislikeSettingName:
              SettingsValue(useReturnYoutubeDislikeSettingName, 'false'),
          distractionFreeModeSettingName:
              SettingsValue(distractionFreeModeSettingName, '$distractionFree'),
        });

  @override
  final AppCubit appCubit;

  @override
  final SettingsState state;

  @override
  Stream<SettingsState> get stream => const Stream.empty();
}

class _Player extends Cubit<PlayerState> implements PlayerCubit {
  _Player()
      : super(PlayerState.init([_playing, _next]).copyWith(
          currentlyPlaying: _playing,
          isPlaying: true,
          isMini: true,
          isHidden: false,
          position: const Duration(seconds: 37),
        ));

  final playRequests = <List<Video>>[];
  final startPositions = <Duration?>[];
  final switches = <(Video, Duration?)>[];
  final selectedWatchIds = <String>[];
  Future<void>? chapterBackfill;
  Duration? sought;
  final modeSwitchPositions = <Duration?>[];
  bool rejectWatchHandoff = false;

  @override
  late final SettingsCubit settings;

  @override
  bool canPlayVideoOnInstance(Video video) => false;

  @override
  bool canAppendWatchVideos(List<Video> videos) =>
      state.videos.isNotEmpty &&
      videos.any((v) =>
          !v.filtered &&
          !v.filterHide &&
          state.videos.every((item) => item.videoId != v.videoId));

  @override
  bool get canChangePlaybackInstance => false;

  @override
  int get playbackOccurrenceRevision => playRequests.length;

  @override
  int get playbackInstanceChoiceGeneration => playbackOccurrenceRevision;

  @override
  IdedVideo? get openingMusicEntry => null;

  @override
  PodcastPlayer? get activePodcast => null;

  @override
  RecordingPlaybackFailure? get recordingPlaybackFailure => null;

  @override
  void showBigPlayer() => emit(state.copyWith(isMini: false, isHidden: false));

  @override
  bool canSeekCurrentMedia = true;

  @override
  void seek(Duration position) {
    if (canSeekCurrentMedia) sought = position;
  }

  @override
  Future<void> switchToVideo(Video video, {Duration? startAt}) async {
    switches.add((video, startAt));
  }

  @override
  void switchAudio(bool value) {
    modeSwitchPositions.add(sought);
    emit(state.copyWith(isAudio: value));
  }

  @override
  bool publicWatchPrimaryChanged(Video video, BackendPlayback previous) =>
      false;

  @override
  void noteWatchSelection(String videoId) => selectedWatchIds.add(videoId);

  @override
  Future<List<SponsorSegment>> prepareSponsorSegments(String videoId) async =>
      [];

  @override
  Future<void> rememberWatchDownloadChapters(
          Video metadata, DownloadedVideo expected) =>
      chapterBackfill =
          backfillLegacyDownloadChapters(db, metadata, expected: expected);

  @override
  Future<bool> playWatchFromDetails(List<Video> videos,
      {Duration? startAt,
      required bool selectedByUser,
      required bool Function() isCurrent,
      WatchDetailsLoader? loadDetails}) async {
    if (!isCurrent()) return false;
    if (rejectWatchHandoff) throw StateError('fixture Watch handoff failure');
    if (selectedByUser) noteWatchSelection(videos.first.videoId);
    await playVideo(videos, startAt: startAt, audio: false);
    return true;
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
    playRequests.add(videos);
    startPositions.add(startAt);
    emit(state.copyWith(
        videos: videos, currentlyPlaying: videos[startIndex ?? 0]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Service originalService;
  late _Service metadata;
  late _Downloads downloads;
  late _Player player;
  late TestAppCubit app;

  setUp(() async {
    originalService = service;
    service = metadata = _Service();
    db = await SembastSqfDb.createInMemory();
    downloads = _Downloads();
    player = _Player();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    player.settings = _Settings(false, app);
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
  });

  tearDown(() async {
    await downloads.close();
    await player.close();
    await app.close();
    await db.close();
    service = originalService;
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> addAccount() async {
    const server = Server(url: 'https://inv.example', id: 'account');
    await db.upsertServer(server);
    await db.useServer(server);
  }

  for (final (beforeMount, rejectHandoff) in [
    (true, false),
    (false, false),
    (false, true),
  ]) {
    testWidgets(
        'an autoplay tap loads once, ready before mount = $beforeMount, rejected = $rejectHandoff',
        (tester) async {
      await tester.runAsync(addAccount);
      final router = RootStackRouter.build(routes: [
        NamedRouteDef(
            name: 'FeedRoute',
            path: '/',
            builder: (_, __) => const Scaffold(
                body: SizedBox(
                    width: 320,
                    child: VideoListItem(
                        video: _details, publicRecordingSource: true)))),
        AutoRoute(page: VideoRoute.page, path: '/watch', children: [
          AutoRoute(page: VideoInfoRoute.page),
          AutoRoute(page: CommentsRoute.page),
          AutoRoute(page: RecommendedRoute.page),
        ]),
      ]);
      player.rejectWatchHandoff = rejectHandoff;
      addTearDown(router.dispose);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: _Settings(true, app)),
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        ],
        child: MaterialApp.router(
          routerConfig: router.config(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ));
      await tester.pumpAndSettle();
      expect(metadata.requestedIds, isEmpty);
      if (beforeMount) metadata.response.complete(_details);
      await tester.tap(find.text(_details.title!));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.idle();
      expect(find.byType(VideoScreen), findsNothing);
      expect(metadata.requestedIds, [_details.videoId]);
      expect(player.playRequests, isEmpty);
      if (!beforeMount) {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(VideoScreen), findsOneWidget);
        expect(find.byType(CommentsContainer), findsNothing);
        metadata.response.complete(_details);
        await tester.idle();
        final screen = tester
            .element(find.byType(BlocConsumer<VideoCubit, VideoState>))
            .read<VideoCubit>();
        expect(screen.state.loadingVideo, isFalse);
        if (!rejectHandoff) {
          expect(player.playRequests, hasLength(1),
              reason: 'Ready metadata can start playback before another frame');
        }
      }
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(metadata.requestedIds, [_details.videoId]);
      if (rejectHandoff) {
        expect(player.playRequests, isEmpty);
        expect(find.byType(VideoScreen), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        player.rejectWatchHandoff = false;
        await tester.tap(find.text('Retry'));
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(metadata.requestedIds, [_details.videoId, _details.videoId]);
      }
      expect(player.selectedWatchIds, [_details.videoId]);
      expect(player.playRequests.single.single.videoId, _details.videoId);
      expect(find.byType(VideoScreen), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a cancelled or abandoned card load never hands off',
      (tester) async {
    await tester.runAsync(addAccount);
    final settings = _Settings(true, app);
    final video = _details.copyWith(isListed: true);
    for (final cancel in [true, false]) {
      final selection = WatchVideoSelection.fromVideo(video);
      WatchCardPreparation.start(
          selection, video.videoId, downloads, player, settings);
      await tester.idle();
      expect(metadata.observer!.isCurrent(), isTrue);
      if (cancel) WatchCardPreparation.cancel(selection);
      await tester.pump(const Duration(seconds: 4));
      expect(metadata.observer!.isCurrent(), isFalse);
      expect(
          WatchCardPreparation.take(
              selection, video.videoId, downloads, player, settings),
          isNull);
    }
    metadata.response.complete(_details);
    await tester.idle();
    expect(player.playRequests, isEmpty);
  });

  testWidgets('only a matching public autoplay selection can use an early load',
      (tester) async {
    await tester.runAsync(addAccount);
    final settings = _Settings(true, app);
    final video = _details.copyWith(isListed: true);
    final selection = WatchVideoSelection.fromVideo(video);
    WatchCardPreparation.start(WatchVideoSelection.fromVideo(_details),
        video.videoId, downloads, player, settings);
    WatchCardPreparation.start(
        selection, video.videoId, downloads, player, _Settings(false, app));
    await tester.idle();
    expect(metadata.requestedIds, isEmpty);
    WatchCardPreparation.start(
        selection, video.videoId, downloads, player, settings);
    await tester.idle();
    expect(
        WatchCardPreparation.take(WatchVideoSelection.fromVideo(video),
            video.videoId, downloads, player, settings),
        isNull);
    expect(metadata.observer!.isCurrent(), isTrue);
    service = _Service();
    expect(
        WatchCardPreparation.take(
            selection, video.videoId, downloads, player, settings),
        isNull);
    await tester.idle();
    expect(metadata.observer!.isCurrent(), isFalse);
    metadata.response.complete(_details);
    await tester.idle();
    expect(player.playRequests, isEmpty);
  });

  testWidgets('tablet Video Details closes Comments to Info with a flick',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final before = player.state;
    for (var index = 0; index < 14; index++) {
      metadata.comments.add(Comment(
        'Author',
        [],
        'comment-author',
        '',
        false,
        'Detail comment $index',
        'today',
        0,
        'comment-$index',
        false,
        null,
        null,
      ));
    }
    final router = RootStackRouter.build(routes: [
      AutoRoute(page: VideoRoute.page, path: '/', children: [
        AutoRoute(page: VideoInfoRoute.page),
        AutoRoute(page: CommentsRoute.page),
        AutoRoute(page: RecommendedRoute.page),
      ]),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<SettingsCubit>.value(
            value: _Settings(false, app, distractionFree: false)),
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
      ],
      child: MaterialApp.router(
        routerConfig: router.config(
          deepLinkBuilder: (_) => DeepLink([
            VideoRoute(videoId: _details.videoId, playNow: false),
          ]),
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    ));
    await tester.pump();
    metadata.response.complete(
      _details.copyWith(authorId: null, description: 'Details description'),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'Comments'));
    await tester.pumpAndSettle();
    final tabs = AutoTabsRouter.of(tester.element(find.byType(CommentsTab)));
    expect(tabs.current.name, CommentsRoute.name);
    expect(find.byType(CommentsContainer), findsOneWidget);
    final list = find
        .descendant(
          of: find.byType(CommentsTab),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(list).position;
    final start = tester.getTopLeft(list) + const Offset(24, 84);

    await tester.dragFrom(start, const Offset(0, -110));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    await tester.flingFrom(start, const Offset(0, 190), 1150);
    await tester.pumpAndSettle();
    expect(position.pixels, position.minScrollExtent);
    expect(tabs.current.name, CommentsRoute.name);

    await tester.fling(
        find.text('Detail comment 0'), const Offset(0, 62), 1150);
    await tester.pumpAndSettle();
    expect(tabs.current.name, VideoInfoRoute.name);
    expect(find.text('Details description'), findsOneWidget);
    expect(find.byType(VideoScreen), findsOneWidget);
    expect(tabs.stack.map((page) => page.routeData.name),
        [VideoInfoRoute.name, CommentsRoute.name, RecommendedRoute.name]);
    expect(player.state, same(before));
    expect(player.playRequests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final unavailable in [false, true]) {
    testWidgets(
        'ordinary video route autoplays a compatible download before ${unavailable ? 'failing' : 'held'} metadata',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const server = Server(url: 'https://inv.example', id: 'account');
      final saved = _savedVideo(server);
      await tester.runAsync(() async {
        await db.upsertServer(server);
        await db.useServer(server);
        await db.upsertDownload(saved);
      });
      metadata.unavailable = unavailable;
      final router = RootStackRouter.build(routes: [
        AutoRoute(page: VideoRoute.page, path: '/', children: [
          AutoRoute(page: VideoInfoRoute.page),
          AutoRoute(page: CommentsRoute.page),
          AutoRoute(page: RecommendedRoute.page),
        ]),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<SettingsCubit>.value(value: _Settings(true, app)),
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        ],
        child: MaterialApp.router(
          routerConfig: router.config(
            deepLinkBuilder: (_) => DeepLink([
              VideoRoute(videoId: saved.videoId),
            ]),
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(player.playRequests, hasLength(1));
      expect(player.startPositions, [null],
          reason: 'Untimestamped video routes preserve saved progress policy');
      final selected = player.playRequests.single.single;
      expect(selected.videoId, saved.videoId);
      expect(selected.title, saved.title);
      expect(selected.downloadPlaybackOnly, isTrue);
      expect(selected.playbackConnection?.server.accountId, server.accountId);
      expect(selected.adaptiveFormats, isNull);
      expect(selected.authorId, isNull,
          reason: 'Saved metadata must not invent a channel identifier');
      expect(metadata.requestedIds, [saved.videoId]);
      expect(metadata.response.isCompleted, isFalse);
      final cubit = tester
          .element(find.byType(BlocConsumer<VideoCubit, VideoState>))
          .read<VideoCubit>();
      expect(cubit.state.loadingVideo, isFalse);
      expect(cubit.state.error, isEmpty);
      if (!unavailable) {
        final account = await tester.runAsync(db.getCurrentlySelectedServer);
        final chapters = _details.copyWith(
            isListed: true,
            description: '0:00 Introduction\n0:30 Chapter two',
            playbackConnection: BackendPlayback(account!));
        metadata.response.complete(chapters);
        for (var i = 0; i < 5; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(cubit.state.video, chapters);
        expect(find.text(_details.title!), findsOneWidget);
        expect(player.playRequests, hasLength(1),
            reason: 'Detail enrichment must not replace the playing source');
        expect(player.state.currentlyPlaying, same(selected));
        expect(player.chapterBackfill, isNotNull);
        await tester.runAsync(() => player.chapterBackfill!);
        expect(db.getDownloadByVideoId(saved.videoId)?.chapters?.last.title,
            'Chapter two');
      } else {
        expect(cubit.state.video, same(selected));
      }
      cubit.onDownload();
      await tester.pumpAndSettle();
      expect(player.playRequests, hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });
  }

  const timestamp = Duration(seconds: 23);
  Future<void> showPreview(WidgetTester tester, Video details,
      {Size size = const Size(390, 844),
      SettingsCubit? settings,
      VideoRoute? route}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = RootStackRouter.build(routes: [
      AutoRoute(page: VideoRoute.page, path: '/', children: [
        AutoRoute(page: VideoInfoRoute.page),
        AutoRoute(page: CommentsRoute.page),
        AutoRoute(page: RecommendedRoute.page),
      ]),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(
            value: settings ?? _Settings(false, app)),
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<DownloadManagerCubit>.value(value: downloads),
      ],
      child: MaterialApp.router(
        routerConfig: router.config(
          deepLinkBuilder: (_) => DeepLink([
            route ??
                VideoRoute(
                    videoId: _details.videoId,
                    playNow: false,
                    startAt: timestamp),
          ]),
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    ));
    await tester.pump();
    metadata.response.complete(details);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  for (final autoplay in [true, false]) {
    testWidgets('public Watch metadata follows default autoplay = $autoplay',
        (tester) async {
      await tester.runAsync(addAccount);
      final video = WatchVideoSelection.fromPublicListing(_details);
      await showPreview(tester, video,
          settings: _Settings(autoplay, app),
          route: VideoRoute(
              videoId: video.videoId,
              selection: WatchVideoSelection.fromVideo(video)));

      expect(metadata.requestedIds, [video.videoId]);
      expect(metadata.observer!.onWatchDetails, autoplay ? isNotNull : isNull);
      expect(
          player.playRequests,
          autoplay
              ? [
                  [video]
                ]
              : isEmpty);
      expect(player.selectedWatchIds, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  Future<TestSettingsCubit> showSuggestedPreview(
      WidgetTester tester, Size size) async {
    final settings = TestSettingsCubit(
        _Settings(false, app, distractionFree: false).state, app);
    addTearDown(settings.close);
    await tester.runAsync(() async {
      await settings.setPlayRecommendedNext(true);
      await settings.setHideCommentsByDefault(true);
    });
    await showPreview(tester, _details.copyWith(authorId: null),
        size: size, settings: settings);
    return settings;
  }

  final autoNext = find.text('Auto-play recommended next');

  testWidgets('portrait preview preserves the hidden play-next choice',
      (tester) async {
    final settings = await showSuggestedPreview(tester, const Size(390, 844));
    final chip = find.ancestor(of: autoNext, matching: find.byType(FilterChip));
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    await tester.runAsync(() => settings.setHideSuggestedVideos(true));
    await tester.pumpAndSettle();
    expect(autoNext, findsNothing);
    await tester.runAsync(() => settings.setHideSuggestedVideos(false));
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    expect(metadata.requestedIds, [_details.videoId]);
    expect(player.playRequests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final size in const [Size(844, 390), Size(1080, 720)]) {
    testWidgets('Watch details update tabs when suggestions change at $size',
        (tester) async {
      final settings = await showSuggestedPreview(tester, size);
      final suggestions = find.byIcon(Icons.schema);
      final comments = find.byIcon(Icons.chat_bubble);
      Future<void> hideSuggestions(bool hide) async {
        await tester.runAsync(() => settings.setHideSuggestedVideos(hide));
        await tester.pumpAndSettle();
        expect(suggestions, hide ? findsNothing : findsOneWidget);
        expect(autoNext, hide ? findsNothing : findsOneWidget);
        expect(comments, findsOneWidget);
      }

      expect(autoNext, findsOneWidget);
      await tester.tap(suggestions);
      await tester.pumpAndSettle();
      final tabs =
          AutoTabsRouter.of(tester.element(find.byType(RecommendedVideos)));
      expect(tabs.current.name, RecommendedRoute.name);
      await hideSuggestions(true);
      expect(tabs.current.name, VideoInfoRoute.name);
      expect(tabs.stack.map((page) => page.routeData.name),
          [VideoInfoRoute.name, CommentsRoute.name]);
      expect(find.byType(RecommendedVideos, skipOffstage: false), findsNothing);
      expect(find.byType(CommentsContainer), findsNothing);
      await tester.tap(comments);
      await tester.pumpAndSettle();
      expect(find.byType(CommentsContainer), findsOneWidget);
      await hideSuggestions(false);
      expect(tabs.current.name, CommentsRoute.name);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tester.runAsync(() => settings.setDistractionFreeMode(true));
      await tester.pumpAndSettle();
      expect(tabs.stack.single.routeData.name, VideoInfoRoute.name);
      expect(comments, findsNothing);
      expect(suggestions, findsNothing);
      expect(autoNext, findsNothing);
      expect(metadata.requestedIds, [_details.videoId]);
      expect(player.playRequests, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  const notePosition = Duration(seconds: 30);
  Future<void> tapSavedNote(WidgetTester tester, Video details) async {
    await tester.runAsync(() => WatchNotes.forVideo(db, details.videoId)
        .save(text: 'Saved explanation', position: notePosition));
    await showPreview(tester, details);
    final notes = find.byKey(const ValueKey('watch-notes-open'));
    await tester.ensureVisible(notes);
    await tester.tap(notes);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved explanation'));
    await tester.pumpAndSettle();
  }

  for (final length in [null, 0]) {
    testWidgets('Watch preview starts a saved note with lengthSeconds=$length',
        (tester) async {
      await tapSavedNote(tester, _details.copyWith(lengthSeconds: length));
      expect(player.startPositions, [notePosition]);
      expect(player.playRequests.single.first.videoId, _details.videoId);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Watch preview seeks a playable occurrence at a saved note',
      (tester) async {
    await player.playVideo([_details, _next], audio: false);
    await tapSavedNote(tester, _details);
    expect(player.sought, notePosition);
    expect(player.switches, isEmpty);
    expect(player.playRequests, hasLength(1));
    expect(player.state.isMini, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final length in [null, _details.lengthSeconds]) {
    testWidgets(
        'Watch preview reopens an unseekable occurrence at a saved note with lengthSeconds=$length',
        (tester) async {
      final details = _details.copyWith(lengthSeconds: length);
      final current = details.copyWith(queueEntryId: 'focused');
      final queue = [details.copyWith(queueEntryId: 'earlier'), current, _next];
      await player.playVideo(queue, audio: false, startIndex: 1);
      player.canSeekCurrentMedia = false;
      await tapSavedNote(tester, details);
      expect(player.switches, [(current, notePosition)]);
      expect(player.playRequests, hasLength(1));
      expect(player.state.videos, queue);
      expect(player.state.currentQueueId, 'focused');
      expect(player.state.isMini, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final sameSource in [true, false]) {
    testWidgets(
        sameSource
            ? 'Watch preview chapter reopens the focused queue occurrence'
            : 'Watch preview chapter starts fresh on a different account',
        (tester) async {
      final current = _details.copyWith(
          queueEntryId: 'focused',
          watchSource: sameSource
              ? null
              : WatchVideoAccount.fromServer(
                  const Server(url: 'https://other.invalid', id: 'other')));
      final queue = [current.copyWith(queueEntryId: 'earlier'), _next, current];
      await player.playVideo(queue, audio: false, startIndex: 2);
      await showPreview(tester,
          _details.copyWith(description: '0:00 Opening\n0:30 Second chapter'));
      final cubit = tester
          .element(find.byType(BlocConsumer<VideoCubit, VideoState>))
          .read<VideoCubit>();
      await cubit.playOrRestartVideo(false,
          startAt: const Duration(seconds: -1));
      await cubit.playOrRestartVideo(false,
          startAt: const Duration(seconds: 90));
      expect(player.playRequests, hasLength(1));
      expect(player.sought, isNull);
      expect(player.state.isMini, isTrue);
      expect(player.state.currentQueueId, 'focused');
      final jump = find.byKey(const ValueKey(('watch-chapter-jump', 1)));
      await tester.ensureVisible(jump);
      await tester.tap(jump);
      await tester.pumpAndSettle();
      const chapter = Duration(seconds: 30);
      if (sameSource) {
        expect(player.playRequests, hasLength(1));
        expect(player.state.videos, queue);
        expect(player.state.currentQueueId, 'focused');
        expect(player.state.isMini, isFalse);
        expect(player.sought, chapter);
      } else {
        expect(player.playRequests, hasLength(2));
        expect(player.startPositions.last, chapter);
        expect(player.playRequests.last.single.watchSource, isNull);
        expect(player.sought, isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('Watch preview restart buttons honor the requested playback mode',
      (tester) async {
    await player.playVideo([_details, _next], audio: false);
    final queue = player.state.videos;
    await showPreview(tester, _details);

    await tester.tap(find.byTooltip('Restart as audio'));
    await tester.pumpAndSettle();
    expect(player.state.isAudio, isTrue);
    expect(player.sought, timestamp);
    expect(player.modeSwitchPositions, [timestamp]);
    expect(player.state.videos, queue);

    await tester.tap(find.byTooltip('Restart video'));
    await tester.pumpAndSettle();
    expect(player.state.isAudio, isFalse);
    expect(player.sought, timestamp);
    expect(player.modeSwitchPositions, [timestamp, timestamp]);
    expect(player.state.videos, queue);
    expect(player.playRequests, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final scenario in [
    (intent: false, autoplay: true, plays: false, name: 'details override on'),
    (
      intent: false,
      autoplay: false,
      plays: false,
      name: 'details override off'
    ),
    (
      intent: null,
      autoplay: null,
      plays: true,
      name: 'default without preference'
    ),
    (
      intent: false,
      autoplay: null,
      plays: false,
      name: 'details without preference'
    ),
    (intent: null, autoplay: true, plays: true, name: 'default autoplay on'),
    (intent: null, autoplay: false, plays: false, name: 'default autoplay off'),
    (intent: true, autoplay: false, plays: true, name: 'explicit play off'),
    (intent: true, autoplay: true, plays: true, name: 'explicit play on'),
  ]) {
    testWidgets('video route respects ${scenario.name}', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final before = player.state;
      final router = RootStackRouter.build(routes: [
        AutoRoute(page: VideoRoute.page, path: '/', children: [
          AutoRoute(page: VideoInfoRoute.page),
          AutoRoute(page: CommentsRoute.page),
          AutoRoute(page: RecommendedRoute.page),
        ]),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<SettingsCubit>.value(
              value: _Settings(scenario.autoplay, app)),
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        ],
        child: MaterialApp.router(
          routerConfig: router.config(
            deepLinkBuilder: (_) => DeepLink([
              VideoRoute(
                  videoId: _details.videoId,
                  playNow: scenario.intent,
                  startAt: const Duration(seconds: 23)),
            ]),
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ));
      await tester.pump();
      expect(find.byType(VideoScreen), findsOneWidget);
      expect(metadata.requestedIds, [_details.videoId]);
      expect(player.playRequests, isEmpty);
      metadata.response.complete(_details);
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(find.text(_details.title!), findsOneWidget);
      if (scenario.plays) {
        expect(player.playRequests, [
          [_details]
        ]);
        expect(player.startPositions, [const Duration(seconds: 23)]);
      } else {
        expect(player.playRequests, isEmpty);
        expect(player.state, same(before),
            reason:
                'Viewing details must preserve the playing queue and position');
      }
      expect(player.selectedWatchIds,
          scenario.plays && scenario.intent == true ? [_details.videoId] : []);
      final video = tester
          .element(find.byType(BlocConsumer<VideoCubit, VideoState>))
          .read<VideoCubit>();
      video.onDownload();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(player.playRequests.length, scenario.plays ? 1 : 0,
          reason: 'A download state update must not trigger playback again');
      if (!scenario.plays) {
        video.playVideo(false);
        expect(player.startPositions, [const Duration(seconds: 23)],
            reason: 'An explicit Play keeps the incoming link position');
      }
      video.restartVideo(false);
      expect(player.sought, const Duration(seconds: 23),
          reason:
              'Opening a link to the current video keeps its explicit time');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
