import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/comments/models/comment.dart';
import 'package:clipious/comments/models/comment_replies.dart';
import 'package:clipious/comments/models/creator_heart.dart';
import 'package:clipious/comments/models/video_comments.dart';
import 'package:clipious/comments/states/comments.dart';
import 'package:clipious/comments/views/components/comment.dart';
import 'package:clipious/comments/views/components/comments.dart';
import 'package:clipious/comments/views/components/comments_container.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/flow_watch_side_pane.dart';
import 'package:clipious/player/views/components/minimize_on_swipe_down.dart';
import 'package:clipious/player/views/components/video_queue.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/flow_watch_body.dart';
import 'package:clipious/videos/views/components/recommended_videos.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _CommentsService extends Service {
  final requests = <({String? continuation, String? sortBy, String? source})>[];
  final responses = <Completer<VideoComments>>[];
  final scopedRequests = <String>[];

  @override
  Future<VideoComments> getPlaybackComments(Video video,
      {String? continuation, String? sortBy, String? source}) {
    scopedRequests.add(video.playbackConnection!.server.accountId);
    return getComments(video.videoId,
        continuation: continuation, sortBy: sortBy, source: source);
  }

  @override
  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async =>
      [];

  @override
  Future<VideoComments> getComments(String videoId,
      {String? continuation, String? sortBy, String? source}) {
    requests.add((continuation: continuation, sortBy: sortBy, source: source));
    final response = Completer<VideoComments>();
    responses.add(response);
    return response.future;
  }
}

class _CommentAvatarCache extends Fake implements BaseCacheManager {
  @override
  Stream<FileResponse> getFileStream(String url,
          {String? key,
          Map<String, String>? headers,
          bool withProgress = false}) =>
      const Stream.empty();
}

class _CommentsPlayer extends TestPlayerCubit {
  _CommentsPlayer(super.initialState, super.settings);

  void opening(Video video) {
    emit(state.copyWith(
        currentlyPlaying: video,
        isHidden: false,
        isMini: false,
        mediaEvent: const MediaEvent(state: MediaState.loading)));
  }

  void presentDuringStartup(MediaEventType type) {
    emit(state.copyWith(
        isPlaying: type != MediaEventType.pause,
        mediaEvent: MediaEvent(state: MediaState.playing, type: type)));
  }

  void showVideo(Video video, Duration position) {
    emit(state.copyWith(
      currentlyPlaying: video,
      isHidden: false,
      isMini: false,
      isPlaying: false,
      position: position,
      mediaEvent: const MediaEvent(state: MediaState.pause),
      mediaCommand: null,
    ));
  }

  void advancePlayback(Duration position) {
    emit(state.copyWith(
      isPlaying: true,
      position: position,
      mediaEvent: const MediaEvent(state: MediaState.playing),
    ));
  }
}

const _video = Video(videoId: 'video', lengthSeconds: 120);

Comment _comment(String content, {String? id, CommentReplies? replies}) =>
    Comment('Author', [], 'author', '', false, content, 'today', 0,
        id ?? content, false, null, replies);

Future<void> _flush() => Future<void>.delayed(Duration.zero);

Future<_CommentsPlayer> _pumpComments(
  WidgetTester tester,
  Widget child, {
  bool scrollable = true,
  Video? playingVideo,
  List<Video> queue = const [],
  bool opening = false,
  MediaEventType? presentation,
}) async {
  final app = TestAppCubit(AppState(0, null, HomeLayout()));
  app.intentDataStreamSubscription = const Stream<void>.empty().listen((_) {});
  final settings = TestSettingsCubit(SettingsState.init(), app);
  final player =
      _CommentsPlayer(PlayerState.init(null).copyWith(videos: queue), settings);
  if (playingVideo != null && opening) {
    await tester.runAsync(() async => player.opening(playingVideo));
    if (presentation != null) player.presentDuringStartup(presentation);
  } else if (playingVideo != null) {
    await tester.runAsync(
      () async => player.showVideo(playingVideo, const Duration(seconds: 6)),
    );
  }
  addTearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
  });
  await tester.pumpWidget(MultiBlocProvider(
    providers: [
      BlocProvider<AppCubit>.value(value: app),
      BlocProvider<PlayerCubit>.value(value: player),
      BlocProvider<SettingsCubit>.value(value: settings),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: scrollable ? SingleChildScrollView(child: child) : child,
      ),
    ),
  ));
  return player;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _CommentsService fakeService;

  setUpAll(() {
    // Assign before reading the lazy, plugin-backed default in this isolate.
    CachedNetworkImageProvider.defaultCacheManager = _CommentAvatarCache();
  });

  setUp(() async {
    db = await createPlayerTestDatabase();
    service = fakeService = _CommentsService();
  });

  tearDown(() async {
    service = Service();
    await db.close();
  });

  test('failed comments stop loading and can retry the same reply page',
      () async {
    final cubit = CommentsCubit(CommentsState.init(
        video: _video,
        continuation: 'replies',
        source: 'youtube',
        sortBy: 'new'));
    addTearDown(cubit.close);
    fakeService.responses.single
        .completeError(InvidiousServiceError('Offline'));
    await _flush();
    expect(cubit.state.loadingComments, isFalse);
    expect(cubit.state.error, 'Offline');

    final retry = cubit.getComments();
    expect(cubit.state.error, isEmpty);
    expect(fakeService.requests.last,
        (continuation: 'replies', source: 'youtube', sortBy: 'new'));
    fakeService.responses.last
        .complete(VideoComments(1, 'video', null, [_comment('Reply')]));
    await retry;
    expect(cubit.state.comments.comments.single.content, 'Reply');
    expect(cubit.state.loadingComments, isFalse);
  });

  test('pagination preserves options and old state and ignores duplicate loads',
      () async {
    final cubit = CommentsCubit(
        CommentsState.init(video: _video, source: 'reddit', sortBy: 'new'));
    addTearDown(cubit.close);
    final duplicate = cubit.getComments();
    expect(fakeService.requests, hasLength(1));
    fakeService.responses.first
        .complete(VideoComments(2, 'video', 'next', [_comment('First')]));
    await _flush();
    await duplicate;
    final before = cubit.state;

    final next = cubit.loadMore();
    final duplicateNext = cubit.loadMore();
    expect(fakeService.requests, hasLength(2));
    expect(fakeService.requests.last,
        (continuation: 'next', source: 'reddit', sortBy: 'new'));
    fakeService.responses.last
        .complete(VideoComments(null, 'video', null, [_comment('Second')]));
    await next;
    await duplicateNext;
    expect(before.comments.comments.map((c) => c.content), ['First']);
    expect(cubit.state.comments.comments.map((c) => c.content),
        ['First', 'Second']);
    expect(cubit.state.comments.commentCount, 2);
    await cubit.loadMore();
    expect(fakeService.requests, hasLength(2));
  });

  test('pagination failure keeps comments and retries without losing them',
      () async {
    final cubit = CommentsCubit(CommentsState.init(video: _video));
    addTearDown(cubit.close);
    fakeService.responses.single
        .complete(VideoComments(2, 'video', 'next', [_comment('First')]));
    await _flush();
    final next = cubit.loadMore();
    fakeService.responses.last.completeError(StateError('Connection lost'));
    await next;
    expect(cubit.state.loadingComments, isFalse);
    expect(cubit.state.error, contains('Connection lost'));
    expect(cubit.state.comments.comments.single.content, 'First');
    expect(cubit.state.continuation, 'next');

    final retry = cubit.getComments();
    fakeService.responses.last
        .complete(VideoComments(2, 'video', null, [_comment('Second')]));
    await retry;
    expect(cubit.state.comments.comments.map((c) => c.content),
        ['First', 'Second']);
    expect(cubit.state.error, isEmpty);
  });

  test(
      'overlapping pages keep the first row per ID and preserve anonymous rows',
      () async {
    final cubit = CommentsCubit(CommentsState.init(video: _video));
    addTearDown(cubit.close);
    final first = _comment('First', id: 'id-1');
    final anonymous = _comment('First anonymous', id: '');
    fakeService.responses.single.complete(VideoComments(5, 'video', 'next',
        [first, _comment('Duplicate on first page', id: 'id-1'), anonymous]));
    await _flush();
    expect(cubit.state.comments.comments, [first, anonymous]);
    final next = cubit.loadMore();
    final second = _comment('Second', id: 'id-2');
    final otherAnonymous = _comment('Second anonymous', id: '');
    fakeService.responses.last.complete(VideoComments(null, 'video', null, [
      _comment('Repeated on next page', id: 'id-1'),
      second,
      otherAnonymous
    ]));
    await next;
    expect(cubit.state.comments.comments,
        [first, anonymous, second, otherAnonymous]);
    expect(cubit.state.comments.commentCount, 5);
  });

  for (final returned in ['reply-page', 'page-two', '']) {
    test(
        'reply pagination stops on exhausted cursor "$returned" after appending new rows',
        () async {
      final cubit = CommentsCubit(CommentsState.init(
          video: _video,
          continuation: 'reply-page',
          source: 'youtube',
          sortBy: 'new'));
      addTearDown(cubit.close);
      fakeService.responses.single.complete(
          VideoComments(null, 'video', 'page-two', [_comment('First reply')]));
      await _flush();
      final next = cubit.loadMore();
      expect(fakeService.requests.last,
          (continuation: 'page-two', source: 'youtube', sortBy: 'new'));
      fakeService.responses.last.complete(VideoComments(null, 'video', returned,
          [_comment('First reply'), _comment('Second reply')]));
      await next;
      expect(cubit.state.continuation, isNull);
      expect(cubit.state.comments.continuation, isNull);
      expect(cubit.state.comments.comments.map((row) => row.content),
          ['First reply', 'Second reply']);
      await cubit.loadMore();
      expect(fakeService.requests, hasLength(2));
    });
  }

  for (final fails in [false, true]) {
    test('request ${fails ? 'error' : 'success'} after closing is ignored',
        () async {
      final cubit = CommentsCubit(CommentsState.init(video: _video));
      await cubit.close();
      if (fails) {
        fakeService.responses.single.completeError(StateError('Offline'));
      } else {
        fakeService.responses.single
            .complete(VideoComments(0, 'video', null, []));
      }
      await _flush();
      await cubit.getComments();
      expect(fakeService.requests, hasLength(1));
    });
  }

  final openComments = find.byKey(const ValueKey('watch-open-comments'));
  for (final wide in [false, true]) {
    testWidgets('Flow Watch hides only suggested videos (side pane: $wide)',
        (tester) async {
      const related = Video(videoId: 'related0001', title: 'Suggested fixture');
      const video = Video(
          videoId: 'current0001',
          lengthSeconds: 120,
          description: '0:00 Start\n0:30 Second chapter',
          recommendedVideos: [related]);
      const queued = Video(videoId: 'queued00001', title: 'Queued fixture');
      Widget? opened;
      void open(String title, Widget child, bool scrollable) => opened = child;
      final body = FlowWatchBody(
          video: video,
          inPlayer: true,
          onOpenPanel: open,
          queueDockVisible: wide,
          showRelated: !wide);
      final player = await _pumpComments(
          tester,
          wide
              ? Row(children: [
                  Expanded(child: SingleChildScrollView(child: body)),
                  Expanded(
                      child: FlowWatchSidePane(
                          video: video,
                          panel: null,
                          onOpen: open,
                          onClose: () {})),
                ])
              : body,
          scrollable: !wide,
          playingVideo: video,
          queue: [video, queued]);
      fakeService.responses.single.complete(
          VideoComments(1, video.videoId, null, [_comment('Comment fixture')]));
      await tester.pumpAndSettle();
      expect(find.text(related.title!), findsOneWidget);
      final header = find.text('Recommended');
      if (wide) expect(header, findsOneWidget);
      await tester.runAsync(() => player.settings.setHideSuggestedVideos(true));
      await tester.pumpAndSettle();
      expect(find.byType(RecommendedVideos), findsNothing);
      expect(find.text(related.title!), findsNothing);
      expect(header, findsNothing);
      expect(openComments, findsOneWidget);
      expect(find.text('Comment fixture'), findsOneWidget);
      expect(find.byKey(const ValueKey('watch-chapter-rail')), findsOneWidget);
      final queue = find.byKey(const ValueKey('watch-open-queue'));
      await tester.ensureVisible(queue);
      await tester.tap(queue);
      expect(opened, isA<VideoQueue>());
      expect(player.state.videos, [video, queued]);
      await tester
          .runAsync(() => player.settings.setHideSuggestedVideos(false));
      await tester.pumpAndSettle();
      expect(find.text(related.title!), findsOneWidget);
      expect(fakeService.requests, hasLength(1));
    });
  }

  testWidgets('Watch waits for playback before requesting optional comments',
      (tester) async {
    final player = await _pumpComments(
      tester,
      const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
      playingVideo: _video,
      opening: true,
    );
    expect(fakeService.requests, isEmpty);
    expect(openComments, findsNothing);
    await tester.runAsync(
        () async => player.advancePlayback(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump();
    expect(openComments, findsOneWidget);
    expect(fakeService.requests, hasLength(1));
    fakeService.responses.single
        .complete(VideoComments(0, _video.videoId, null, []));
    await tester.runAsync(() async => player.opening(_video));
    await tester.pump();
    expect(openComments, findsOneWidget);
    expect(fakeService.requests, hasLength(1));
  });

  for (final (type, beforeMount) in [
    (MediaEventType.miniDisplayChanged, true),
    (MediaEventType.miniDisplayChanged, false),
    (MediaEventType.speedChanged, false),
  ]) {
    testWidgets('$type does not signal decoder play beforeMount=$beforeMount',
        (tester) async {
      final player = await _pumpComments(
        tester,
        const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
        playingVideo: _video,
        opening: true,
        presentation: beforeMount ? type : null,
      );
      if (!beforeMount) player.presentDuringStartup(type);
      await tester.pump();
      await tester.pump();
      expect(player.playbackStatus, MediaState.loading);
      expect(fakeService.requests, isEmpty);
      expect(find.text('Comments'), findsOneWidget);
      player.advancePlayback(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(openComments, findsOneWidget);
      expect(fakeService.requests, hasLength(1));
      fakeService.responses.single
          .complete(VideoComments(0, _video.videoId, null, []));
      await tester.pump();
    });
  }

  for (final beforeMount in [false, true]) {
    testWidgets('native pause reveals Watch extras beforeMount=$beforeMount',
        (tester) async {
      final player = await _pumpComments(
        tester,
        const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
        playingVideo: _video,
        opening: true,
        presentation: beforeMount ? MediaEventType.pause : null,
      );
      if (!beforeMount) {
        expect(fakeService.requests, isEmpty);
        player.presentDuringStartup(MediaEventType.pause);
      }
      await tester.pump();
      await tester.pump();
      expect(player.state.isPlaying, isFalse);
      expect(openComments, findsOneWidget);
      expect(fakeService.requests, hasLength(1));
      fakeService.responses.single
          .complete(VideoComments(0, _video.videoId, null, []));
      await tester.pump();
    });
  }

  testWidgets('Watch comments remain available if startup stalls',
      (tester) async {
    await _pumpComments(
      tester,
      const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
      playingVideo: _video,
      opening: true,
    );
    expect(fakeService.requests, isEmpty);
    await tester.pump(const Duration(seconds: 8));
    expect(openComments, findsOneWidget);
    expect(fakeService.requests, hasLength(1));
    fakeService.responses.single
        .complete(VideoComments(0, _video.videoId, null, []));
    await tester.pump();
  });

  final commentsPanel = find.byType(CommentsContainer);
  for (final covered in [false, true]) {
    testWidgets(
        'early comments reject a video change before mount (covered=$covered)',
        (tester) async {
      final player = await _pumpComments(
        tester,
        const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
        playingVideo: _video,
        opening: true,
      );
      final action = find.text('Comments');
      await tester.ensureVisible(action);
      await tester.tap(action);
      player.opening(const Video(videoId: 'next-video'));
      if (covered) {
        unawaited(showDialog<void>(
          context: tester.element(action),
          builder: (_) => const AlertDialog(title: Text('Another dialog')),
        ));
      }
      await tester.pump();
      expect(find.byType(CommentsContainer, skipOffstage: false), findsNothing);
      expect(fakeService.requests, isEmpty);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet, skipOffstage: false), findsNothing);
      if (covered) {
        expect(find.text('Another dialog'), findsOneWidget);
        Navigator.of(tester.element(find.byType(AlertDialog))).pop();
        await tester.pumpAndSettle();
      }
      expect(find.byType(FlowWatchBody), findsOneWidget);
      expect(player.state.currentlyPlaying?.videoId, 'next-video');
    });
  }

  testWidgets('a tap opens comments while the decoder is still loading',
      (tester) async {
    const suggestion =
        Video(videoId: 'related0001', title: 'Suggested fixture');
    const video =
        Video(videoId: 'current0001', recommendedVideos: [suggestion]);
    final player = await _pumpComments(
      tester,
      const FlowWatchBody(video: video, inPlayer: true),
      playingVideo: video,
      opening: true,
    );
    expect(fakeService.requests, isEmpty);
    expect(find.byType(RecommendedVideos), findsNothing);
    final action = find.text('Comments');
    expect(action, findsOneWidget);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pump();
    expect(commentsPanel, findsOneWidget);
    expect(fakeService.requests.single,
        (continuation: null, sortBy: 'top', source: 'youtube'));
    fakeService.responses.single.complete(
        VideoComments(1, video.videoId, null, [_comment('Early comment')]));
    await tester.pumpAndSettle();
    expect(find.text('Early comment'), findsOneWidget);
    expect(find.byType(RecommendedVideos), findsNothing);
    expect(player.state.mediaEvent.state, MediaState.loading);
    Navigator.of(tester.element(commentsPanel)).pop();
    await tester.pumpAndSettle();
    await tester.runAsync(
        () async => player.advancePlayback(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.text('Early comment'), findsOneWidget);
    expect(find.byType(RecommendedVideos), findsOneWidget);
    expect(fakeService.requests, hasLength(1));
  });

  testWidgets('opening Watch during preview loading joins the same Top read',
      (tester) async {
    await _pumpComments(
      tester,
      const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
      playingVideo: _video,
    );
    await tester.ensureVisible(openComments);
    await tester.tap(openComments);
    await tester.pump();
    expect(fakeService.requests, hasLength(1));
    fakeService.responses.single
        .completeError(InvidiousServiceError('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    fakeService.responses.last.complete(VideoComments(
        1, _video.videoId, null, [_comment('Recovered comment')]));
    await tester.pumpAndSettle();
    expect(fakeService.requests, hasLength(2));
    expect(
        find.descendant(
            of: commentsPanel, matching: find.text('Recovered comment')),
        findsOneWidget);
    Navigator.of(tester.element(commentsPanel)).pop();
    await tester.pumpAndSettle();
    expect(find.text('Recovered comment'), findsOneWidget);
  });

  final commentsList = find
      .descendant(
        of: commentsPanel,
        matching: find.byType(Scrollable),
      )
      .first;
  Offset commentsDragStart(WidgetTester tester) =>
      tester.getTopLeft(commentsList) + const Offset(12, 64);

  testWidgets(
      'a downward flick at the top of Watch comments closes only the sheet',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = await _pumpComments(
      tester,
      const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
      playingVideo: _video,
    );
    fakeService.responses.single.complete(VideoComments(
      14,
      _video.videoId,
      null,
      [
        _comment('Parent', replies: CommentReplies(1, 'replies')),
        for (var i = 1; i < 14; i++) _comment('Comment $i'),
      ],
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(openComments);
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    expect(commentsPanel, findsOneWidget);

    await tester.tap(find.text('1 reply'));
    await tester.pump();
    fakeService.responses.last.complete(
      VideoComments(1, _video.videoId, null, [_comment('Nested reply')]),
    );
    await tester.pumpAndSettle();
    expect(find.text('Nested reply'), findsOneWidget);

    final start = commentsDragStart(tester);
    final position = tester.state<ScrollableState>(commentsList).position;
    await tester.dragFrom(start, const Offset(0, -110));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    await tester.flingFrom(start, const Offset(0, 190), 1150);
    await tester.pumpAndSettle();
    expect(position.pixels, position.minScrollExtent);
    expect(commentsPanel, findsOneWidget);
    expect(find.text('Nested reply'), findsOneWidget);

    await tester.flingFrom(start, const Offset(48, 12), 1150);
    await tester.pumpAndSettle();
    expect(commentsPanel, findsOneWidget);

    await tester.fling(
      find.descendant(of: commentsPanel, matching: find.text('Parent')),
      const Offset(0, 62),
      1150,
    );
    await tester.pumpAndSettle();
    expect(commentsPanel, findsNothing);
    expect(openComments, findsOneWidget);
    expect(player.state.currentlyPlaying, _video);
    expect(player.state.isMini, isFalse);
    expect(player.state.position, const Duration(seconds: 6));

    await tester.tap(openComments);
    await tester.pumpAndSettle();
    final handle = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.bySemanticsLabel('Dismiss'),
    );
    await tester.fling(handle, const Offset(0, 62), 1150);
    await tester.pumpAndSettle();
    expect(commentsPanel, findsNothing);
  });

  const firstAccount = Server(url: 'https://first.example', id: 'first');
  const secondAccount = Server(url: 'https://second.example', id: 'second');

  testWidgets('switching sources keeps visible Watch extras during rebuffering',
      (tester) async {
    const related = Video(videoId: 'related0001', title: 'Suggested fixture');
    final video = _video.copyWith(recommendedVideos: [related]);
    final player = await _pumpComments(
      tester,
      BlocSelector<PlayerCubit, PlayerState, Video>(
        selector: (state) => state.currentlyPlaying!,
        builder: (context, video) =>
            FlowWatchBody(video: video, inPlayer: true),
      ),
      playingVideo:
          video.copyWith(playbackConnection: BackendPlayback(firstAccount)),
    );
    fakeService.responses.single.complete(
        VideoComments(1, video.videoId, null, [_comment('Original preview')]));
    await tester.pumpAndSettle();
    expect(find.text('Original preview'), findsOneWidget);
    expect(find.text(related.title!), findsOneWidget);

    player.opening(
        video.copyWith(playbackConnection: BackendPlayback(secondAccount)));
    await tester.pump();
    await tester.pump();
    expect(find.text(related.title!), findsOneWidget);
    expect(openComments, findsOneWidget);
    expect(find.text('Original preview'), findsNothing);
    expect(fakeService.scopedRequests, ['first', 'second']);
    fakeService.responses.last.complete(
        VideoComments(1, video.videoId, null, [_comment('Updated preview')]));
    await tester.pumpAndSettle();
    expect(find.text('Updated preview'), findsOneWidget);
  });

  testWidgets(
      'early Watch comments discard a pending page after a source switch',
      (tester) async {
    final firstVideo =
        _video.copyWith(playbackConnection: BackendPlayback(firstAccount));
    final player = await _pumpComments(
      tester,
      BlocSelector<PlayerCubit, PlayerState, Video>(
        selector: (state) => state.currentlyPlaying!,
        builder: (context, video) =>
            FlowWatchBody(video: video, inPlayer: true, showRelated: false),
      ),
      playingVideo: firstVideo,
      opening: true,
    );
    await tester.ensureVisible(find.text('Comments'));
    await tester.tap(find.text('Comments'));
    await tester.pump();
    expect(fakeService.scopedRequests, ['first']);
    player.opening(
        _video.copyWith(playbackConnection: BackendPlayback(secondAccount)));
    await tester.pump();
    await tester.pump();
    expect(fakeService.scopedRequests, ['first', 'second']);
    fakeService.responses.last.complete(
        VideoComments(1, _video.videoId, null, [_comment('Current thread')]));
    fakeService.responses.first.complete(
        VideoComments(1, _video.videoId, null, [_comment('Obsolete thread')]));
    await tester.pumpAndSettle();
    expect(find.text('Current thread'), findsOneWidget);
    expect(find.text('Obsolete thread'), findsNothing);
    player.opening(firstVideo);
    await tester.pump();
    await tester.pump();
    expect(fakeService.scopedRequests, ['first', 'second', 'first']);
    fakeService.responses.last.complete(
        VideoComments(1, _video.videoId, null, [_comment('Reopened thread')]));
    await tester.pumpAndSettle();
    expect(find.text('Reopened thread'), findsOneWidget);
    expect(find.text('Obsolete thread'), findsNothing);
  });

  testWidgets(
      'the regular comments tab reloads when the same video changes account',
      (tester) async {
    final selection = ValueNotifier(
        _video.copyWith(playbackConnection: BackendPlayback(firstAccount)));
    addTearDown(selection.dispose);
    await _pumpComments(
        tester,
        ValueListenableBuilder(
          valueListenable: selection,
          builder: (_, video, __) => CommentsContainer(video: video),
        ));
    expect(fakeService.scopedRequests, ['first']);
    // The first request must not paint over the second account's comments.
    selection.value =
        _video.copyWith(playbackConnection: BackendPlayback(secondAccount));
    await tester.pump();
    expect(fakeService.scopedRequests, ['first', 'second']);
    fakeService.responses.last.complete(
        VideoComments(1, _video.videoId, null, [_comment('Second thread')]));
    fakeService.responses.first.complete(VideoComments(
        1, _video.videoId, null, [_comment('Obsolete first thread')]));
    await tester.pumpAndSettle();
    expect(find.text('Second thread'), findsOneWidget);
    expect(find.text('Obsolete first thread'), findsNothing);
  });

  testWidgets('an open Watch sheet reloads comments after a same-video switch',
      (tester) async {
    final firstVideo =
        _video.copyWith(playbackConnection: BackendPlayback(firstAccount));
    final player = await _pumpComments(
      tester,
      FlowWatchBody(video: firstVideo, inPlayer: true, showRelated: false),
      playingVideo: firstVideo,
    );
    fakeService.responses.single.complete(VideoComments(
        1, _video.videoId, 'first-page-token', [_comment('First thread')]));
    await tester.pumpAndSettle();
    await tester.ensureVisible(openComments);
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    expect(fakeService.scopedRequests, ['first']);
    expect(
        find.descendant(of: commentsPanel, matching: find.text('First thread')),
        findsOneWidget);
    player.showVideo(
        _video.copyWith(playbackConnection: BackendPlayback(secondAccount)),
        const Duration(seconds: 6));
    await tester.pump();
    await tester.pump();
    expect(fakeService.scopedRequests, ['first', 'second']);
    expect(fakeService.requests.last.continuation, isNull);
    expect(
        find.descendant(of: commentsPanel, matching: find.text('First thread')),
        findsNothing);
    fakeService.responses.last.complete(
        VideoComments(1, _video.videoId, null, [_comment('Second thread')]));
    await tester.pumpAndSettle();
    expect(find.text('Second thread'), findsOneWidget);
    expect(commentsPanel, findsOneWidget);
  });

  testWidgets('preview and panel comment avatars use the Watch frontend',
      (tester) async {
    await tester.runAsync(() async {
      await db.upsertServer(firstAccount);
      await db.upsertServer(secondAccount);
      await db.useServer(firstAccount);
    });

    final playing =
        _video.copyWith(playbackConnection: BackendPlayback(secondAccount));
    await _pumpComments(
      tester,
      FlowWatchBody(video: playing, inPlayer: true, showRelated: false),
      playingVideo: playing,
    );
    fakeService.responses.single.complete(VideoComments(
      1,
      _video.videoId,
      null,
      [
        _comment('Watch thread')
          ..authorThumbnails = [ImageObject(null, '/ggpht/author=s88', 88, 88)]
          ..creatorHeart = CreatorHeart('/ggpht/creator=s88', 'Creator'),
      ],
    ));
    await tester.pumpAndSettle();
    Iterable<String> avatarUrls(Finder parent) => tester
        .widgetList<CachedNetworkImage>(find.descendant(
            of: parent, matching: find.byType(CachedNetworkImage)))
        .map((image) => image.imageUrl);
    expect(
        avatarUrls(openComments), ['https://second.example/ggpht/author=s88']);
    await tester.ensureVisible(openComments);
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    expect(
        avatarUrls(commentsPanel),
        unorderedEquals([
          'https://second.example/ggpht/author=s88',
          'https://second.example/ggpht/creator=s88',
        ]));
  });

  testWidgets('Watch New keeps a pending first page across sort changes',
      (tester) async {
    await _pumpComments(
      tester,
      CommentsContainer(
        video: _video,
        watchStyle: true,
        topPage: VideoComments(1, _video.videoId, null, [_comment('Top row')]),
      ),
      scrollable: false,
    );
    expect(fakeService.requests, isEmpty);
    final newest = find.widgetWithText(ChoiceChip, 'New');
    await tester.tap(newest);
    await tester.pump();
    expect(fakeService.requests.single,
        (continuation: null, sortBy: 'new', source: 'youtube'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Top'));
    await tester.pump();
    expect(find.text('Top row'), findsOneWidget);
    await tester.tap(newest);
    await tester.pump();
    expect(fakeService.requests, hasLength(1));
    expect(find.text('Top row', skipOffstage: false), findsNothing);
    fakeService.responses.single.complete(
        VideoComments(1, _video.videoId, null, [_comment('Newest row')]));
    await tester.pumpAndSettle();
    expect(find.text('Newest row'), findsOneWidget);
  });

  testWidgets('Watch New keeps loaded pages and cursors only while open',
      (tester) async {
    await _pumpComments(
      tester,
      const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
      playingVideo: _video,
    );
    fakeService.responses.single
        .complete(VideoComments(0, _video.videoId, null, []));
    await tester.pumpAndSettle();
    await tester.ensureVisible(openComments);
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    final newest = find.widgetWithText(ChoiceChip, 'New');
    final more = find.text('Load more');
    final reads =
        fakeService.requests.where((request) => request.sortBy == 'new');
    expect(reads, isEmpty);
    await tester.tap(newest);
    await tester.pump();
    fakeService.responses.last.complete(
        VideoComments(3, _video.videoId, 'second', [_comment('First new')]));
    await tester.pumpAndSettle();
    await tester.tap(more);
    expect(reads.last.continuation, 'second');
    fakeService.responses.last.complete(
        VideoComments(3, _video.videoId, 'third', [_comment('Second new')]));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Timed'));
    await tester.pumpAndSettle();
    expect(find.text('Second new', skipOffstage: false), findsNothing);
    await tester.tap(newest);
    await tester.pump();
    expect(reads, hasLength(2));
    expect(find.text('First new'), findsOneWidget);
    expect(find.text('Second new'), findsOneWidget);
    await tester.ensureVisible(more);
    await tester.tap(more);
    expect(reads.last.continuation, 'third');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Top'));
    await tester.pump();
    fakeService.responses.last.completeError(InvidiousServiceError('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsNothing);
    await tester.tap(newest);
    await tester.pumpAndSettle();
    expect(find.text('Second new'), findsOneWidget);
    expect(find.text('Offline'), findsOneWidget);
    expect(reads, hasLength(3));
    final retry = find.widgetWithText(FilledButton, 'Retry');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    expect(reads.last.continuation, 'third');
    fakeService.responses.last.complete(
        VideoComments(3, _video.videoId, 'second', [_comment('Last new')]));
    await tester.pumpAndSettle();
    expect(more, findsNothing);

    Navigator.of(tester.element(commentsPanel)).pop();
    await tester.pumpAndSettle();
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    expect(reads, hasLength(4));
    await tester.tap(newest);
    await tester.pump();
    expect(reads.map((request) => request.continuation),
        [null, 'second', 'third', 'third', null]);
    expect(find.text('First new'), findsNothing);
    fakeService.responses.last.complete(
        VideoComments(1, _video.videoId, null, [_comment('Reopened')]));
    await tester.pumpAndSettle();
    expect(find.text('Reopened'), findsOneWidget);
  });

  testWidgets('Watch New discards pending pages on an account switch',
      (tester) async {
    final first =
        _video.copyWith(playbackConnection: BackendPlayback(firstAccount));
    final player = await _pumpComments(
      tester,
      CommentsContainer(
        video: first,
        watchStyle: true,
        followPlayingSource: true,
        topPage: VideoComments(0, first.videoId, null, []),
      ),
      playingVideo: first,
      scrollable: false,
    );
    final newest = find.widgetWithText(ChoiceChip, 'New');
    await tester.tap(newest);
    await tester.pump();
    expect(fakeService.scopedRequests, ['first']);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Top'));
    await tester.pump();
    player.showVideo(
        _video.copyWith(playbackConnection: BackendPlayback(secondAccount)),
        Duration.zero);
    await tester.pump();
    await tester.pump();
    expect(fakeService.scopedRequests, ['first', 'second']);
    expect(fakeService.requests.last.sortBy, 'top');
    fakeService.responses.last
        .complete(VideoComments(0, first.videoId, null, []));
    fakeService.responses.first.complete(
        VideoComments(1, first.videoId, 'old', [_comment('Obsolete')]));
    await tester.pumpAndSettle();
    await tester.tap(newest);
    await tester.pump();
    expect(fakeService.scopedRequests, ['first', 'second', 'second']);
    expect(fakeService.requests.last,
        (continuation: null, sortBy: 'new', source: 'youtube'));
    fakeService.responses.last
        .complete(VideoComments(1, first.videoId, null, [_comment('Current')]));
    await tester.pumpAndSettle();
    expect(find.text('Current'), findsOneWidget);
    expect(find.text('Obsolete'), findsNothing);
  });

  for (final sort in ['Top', 'New']) {
    testWidgets('Watch $sort builds a long comment thread on demand',
        (tester) async {
      final rows = List.generate(
          200,
          (i) => _comment('Parent $i',
              replies: i == 0 ? CommentReplies(1, 'reply') : null));
      final page = VideoComments(201, _video.videoId, 'more', rows);
      await _pumpComments(
          tester,
          CommentsContainer(
              video: _video,
              watchStyle: true,
              topPage: sort == 'Top'
                  ? page
                  : VideoComments(0, _video.videoId, null, [])),
          scrollable: false);
      if (sort == 'New') {
        await tester.tap(find.widgetWithText(ChoiceChip, 'New'));
        await tester.pump();
        fakeService.responses.single.complete(page);
      }
      await tester.pumpAndSettle();
      expect(find.byType(SingleCommentView).evaluate().length, lessThan(30));
      expect(find.text('Parent 0'), findsOneWidget);
      expect(find.text('Parent 199'), findsNothing);
      await tester.tap(find.text('1 reply'));
      await tester.pump();
      fakeService.responses.last.complete(
          VideoComments(1, _video.videoId, null, [_comment('Child')]));
      await tester.pumpAndSettle();
      expect(find.text('Child'), findsOneWidget);

      final scroll =
          tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      scroll.jumpTo(6000);
      await tester.pumpAndSettle();
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('Child'), findsOneWidget);
      expect(
          fakeService.requests
              .where((request) => request.continuation == 'reply'),
          hasLength(1));

      final more = find.widgetWithText(FilledButton, 'Load more');
      for (var attempt = 0; attempt < 8 && more.evaluate().isEmpty; attempt++) {
        scroll.jumpTo(scroll.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pump();
      expect(fakeService.requests.last.continuation, 'more');
      fakeService.responses.last.complete(
          VideoComments(201, _video.videoId, null, [_comment('Last parent')]));
      await tester.pumpAndSettle();
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('Last parent'), findsOneWidget);
    });
  }

  testWidgets('reopening Watch comments retains the loaded Top pages',
      (tester) async {
    await _pumpComments(
      tester,
      const FlowWatchBody(video: _video, inPlayer: true, showRelated: false),
      playingVideo: _video,
    );
    fakeService.responses.single.complete(
      VideoComments(2, _video.videoId, 'next', [_comment('First page')]),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(openComments);
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    final loadMore = find.text('Load more');
    await tester.ensureVisible(loadMore);
    await tester.tap(loadMore);
    fakeService.responses.last.complete(
      VideoComments(2, _video.videoId, null, [_comment('Second page')]),
    );
    await tester.pumpAndSettle();
    expect(find.text('Second page'), findsOneWidget);
    Navigator.of(tester.element(commentsPanel)).pop();
    await tester.pumpAndSettle();
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    expect(find.text('Second page'), findsOneWidget);
    expect(loadMore, findsNothing);
    expect(fakeService.requests, hasLength(2));
  });

  test('reopening the retained Top page still recognizes a cursor cycle',
      () async {
    final preview = CommentsCubit.forVideo(_video);
    addTearDown(preview.close);
    fakeService.responses.single.complete(
        VideoComments(3, _video.videoId, 'second', [_comment('First')]));
    await _flush();
    final panel =
        CommentsCubit.forVideo(_video, initialPage: preview.state.comments);
    final more = panel.loadMore();
    fakeService.responses.last.complete(
        VideoComments(3, _video.videoId, 'third', [_comment('Second')]));
    await more;
    preview.retainTopPage(panel.state.comments);
    await panel.close();
    final reopened =
        CommentsCubit.forVideo(_video, initialPage: preview.state.comments);
    addTearDown(reopened.close);
    final last = reopened.loadMore();
    fakeService.responses.last.complete(VideoComments(
        3, _video.videoId, 'second', [_comment('Second'), _comment('Third')]));
    await last;
    expect(reopened.state.comments.comments.map((row) => row.content),
        ['First', 'Second', 'Third']);
    expect(reopened.state.continuation, isNull);
  });

  testWidgets('Watch side panel can flick a short timed comments list',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    FlowWatchPanel? panel;
    await _pumpComments(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          void open(String title, Widget child, bool scrollable) => setState(
                () => panel = (
                  queueId: null,
                  title: title,
                  child: child,
                  scrollable: scrollable,
                ),
              );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: FlowWatchBody(
                    video: _video,
                    inPlayer: true,
                    showRelated: false,
                    onOpenPanel: open,
                  ),
                ),
              ),
              SizedBox(
                width: 360,
                child: MinimizeDragScope(
                  identity: _video.videoId,
                  onUpdate: (_) => fail('Comments moved the player'),
                  onEnd: (_) => fail('Comments ended a player drag'),
                  child: FlowWatchSidePane(
                    video: _video,
                    panel: panel,
                    onOpen: open,
                    onClose: () => setState(() => panel = null),
                  ),
                ),
              ),
            ],
          );
        },
      ),
      scrollable: false,
      playingVideo: _video,
    );
    fakeService.responses.single.complete(VideoComments(
      1,
      _video.videoId,
      null,
      [_comment('0:15 First comment')],
    ));
    await tester.pumpAndSettle();
    await tester.tap(openComments);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Timed'));
    await tester.pumpAndSettle();

    await tester.flingFrom(
        commentsDragStart(tester), const Offset(0, 62), 1150);
    await tester.pumpAndSettle();
    expect(commentsPanel, findsNothing);
    expect(openComments, findsOneWidget);

    await tester.tap(openComments);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(commentsPanel, findsNothing);
  });

  testWidgets('comments keep prior content and offer a full-size retry button',
      (tester) async {
    await _pumpComments(tester, CommentsView(video: _video));
    fakeService.responses.single
        .complete(VideoComments(2, 'video', 'next', [_comment('First')]));
    await tester.pumpAndSettle();
    final loadMore = find.widgetWithText(FilledButton, 'Load more');
    expect(tester.getSize(loadMore).height, greaterThanOrEqualTo(48));
    await tester.tap(loadMore);
    fakeService.responses.last.completeError(InvidiousServiceError('Offline'));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Offline'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final retry = find.widgetWithText(FilledButton, 'Retry');
    expect(tester.getSize(retry).height, greaterThanOrEqualTo(48));
    await tester.tap(retry);
    expect(fakeService.requests.last.continuation, 'next');
    fakeService.responses.last
        .complete(VideoComments(2, 'video', null, [_comment('Second')]));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Offline'), findsNothing);
  });

  testWidgets(
      'Timed indexes loaded Top pages, retries, and keeps Top and New available',
      (tester) async {
    const earlier = '0:15 Explains the setup';
    const later = '1:20 Shows the result';
    const invalid = '0:75 Invalid seconds';
    const outOfRange = '2:30 Past the end';
    final top = find.widgetWithText(ChoiceChip, 'Top');
    final newest = find.widgetWithText(ChoiceChip, 'New');
    final timed = find.widgetWithText(ChoiceChip, 'Timed');
    final loadMore = find.text('Load more');
    final earlierRow = find.text(earlier, findRichText: true);
    final laterRow = find.text(later, findRichText: true);

    await _pumpComments(
      tester,
      CommentsContainer(
        video: _video,
        watchStyle: true,
        topPage: VideoComments(
          4,
          _video.videoId,
          'next',
          [_comment(invalid), _comment(outOfRange)],
        ),
      ),
      scrollable: false,
    );
    await tester.tap(timed);
    await tester.pumpAndSettle();
    expect(fakeService.requests, isEmpty);
    expect(find.text('No valid timestamps in the loaded comments.'),
        findsOneWidget);
    expect(
      find.text('Uses loaded Top comments from your provider. '
          'More comments are available.'),
      findsOneWidget,
    );
    expect(find.text(invalid, findRichText: true), findsNothing);
    expect(find.text(outOfRange, findRichText: true), findsNothing);

    await tester.tap(loadMore);
    expect(fakeService.requests.single,
        (continuation: 'next', sortBy: 'top', source: 'youtube'));
    fakeService.responses.last
        .complete(VideoComments(4, _video.videoId, 'last', [_comment(later)]));
    await tester.pumpAndSettle();
    expect(laterRow, findsOneWidget);

    await tester.tap(loadMore);
    fakeService.responses.last.completeError(InvidiousServiceError('Offline'));
    await tester.pumpAndSettle();
    expect(laterRow, findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(fakeService.requests.last,
        (continuation: 'last', sortBy: 'top', source: 'youtube'));
    fakeService.responses.last
        .complete(VideoComments(4, _video.videoId, null, [_comment(earlier)]));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(earlierRow).dy,
        lessThan(tester.getTopLeft(laterRow).dy));
    expect(find.text('Uses Top comments available from your provider.'),
        findsOneWidget);
    expect(loadMore, findsNothing);

    await tester.tap(newest);
    await tester.pump();
    expect(fakeService.requests.last,
        (continuation: null, sortBy: 'new', source: 'youtube'));
    fakeService.responses.last
        .complete(VideoComments(1, _video.videoId, null, [_comment('Newest')]));
    await tester.pumpAndSettle();
    expect(find.text('Newest'), findsOneWidget);

    await tester.tap(top);
    await tester.pumpAndSettle();
    expect(find.text(invalid, findRichText: true), findsOneWidget);
    await tester.tap(timed);
    await tester.pumpAndSettle();
    expect(earlierRow, findsOneWidget);
    expect(laterRow, findsOneWidget);
    expect(fakeService.requests, hasLength(4));
  });

  testWidgets(
      'Timed follows playback, pauses for a drag, and guards stale seeks',
      (tester) async {
    final follow = find.text('Follow playback');
    final pause = find.text('Pause follow');
    final timedList = find.byKey(const ValueKey('timed-comments-list'));
    Finder seekButton(String timestamp) =>
        find.widgetWithText(TextButton, timestamp);

    final player = await _pumpComments(
      tester,
      CommentsContainer(
        video: _video,
        watchStyle: true,
        topPage: VideoComments(
          14,
          _video.videoId,
          null,
          [
            for (var number = 1; number <= 14; number++)
              _comment(
                  '0:${(number * 4).toString().padLeft(2, '0')} Scene $number'),
          ],
        ),
      ),
      scrollable: false,
      playingVideo: _video,
    );
    await tester.tap(find.widgetWithText(ChoiceChip, 'Timed'));
    await tester.pumpAndSettle();
    expect(pause, findsNothing);
    final scrollable =
        find.descendant(of: timedList, matching: find.byType(Scrollable)).first;
    final position = tester.state<ScrollableState>(scrollable).position;

    final seekFromOldRow =
        tester.widget<TextButton>(seekButton('00:08')).onPressed!;
    await tester.tap(seekButton('00:08'));
    await tester.pumpAndSettle();
    expect(player.state.mediaCommand?.type, MediaCommandType.seek);
    expect(player.state.position, const Duration(seconds: 8));
    expect(player.state.isPlaying, isFalse);

    await tester.tap(follow);
    await tester.pumpAndSettle();
    expect(pause, findsOneWidget);
    player.advancePlayback(const Duration(seconds: 43));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(seekButton('00:40').hitTestable(), findsOneWidget);

    await tester.dragFrom(
      tester.getTopLeft(scrollable) +
          Offset(12, tester.getSize(scrollable).height / 2),
      const Offset(0, 64),
    );
    await tester.pumpAndSettle();
    expect(follow, findsOneWidget);
    final manualOffset = position.pixels;
    expect(manualOffset, greaterThan(0));

    player.seek(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(position.pixels, manualOffset);
    await tester.tap(follow);
    await tester.pumpAndSettle();
    expect(pause, findsOneWidget);
    expect(position.pixels, lessThan(manualOffset));
    expect(seekButton('00:04').hitTestable(), findsOneWidget);

    player.showVideo(const Video(videoId: 'next-video', lengthSeconds: 200),
        const Duration(seconds: 7));
    seekFromOldRow();
    await tester.pumpAndSettle();
    expect(player.state.currentlyPlaying?.videoId, 'next-video');
    expect(player.state.position, const Duration(seconds: 7));
    expect(player.state.mediaCommand, isNull);
    expect(pause, findsNothing);
  });

  testWidgets('switching videos starts a fresh Timed index', (tester) async {
    final shown = ValueNotifier(_video);
    addTearDown(shown.dispose);
    const nextVideo = Video(videoId: 'next-video', lengthSeconds: 120);
    const oldComment = '0:15 An old comment';
    const lateComment = '0:30 An old page completed late';
    const newComment = '0:20 A comment for the new video';
    final timed = find.widgetWithText(ChoiceChip, 'Timed');

    await _pumpComments(
      tester,
      ValueListenableBuilder<Video>(
        valueListenable: shown,
        builder: (context, video, _) => CommentsContainer(
          video: video,
          watchStyle: true,
          topPage: video == _video
              ? VideoComments(2, _video.videoId, 'next', [_comment(oldComment)])
              : null,
        ),
      ),
      scrollable: false,
    );
    await tester.tap(timed);
    await tester.pumpAndSettle();
    expect(find.text(oldComment, findRichText: true), findsOneWidget);
    await tester.tap(find.text('Load more'));
    final pendingPage = fakeService.responses.single;

    shown.value = nextVideo;
    await tester.pump();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Top'))
          .selected,
      isTrue,
    );
    expect(fakeService.requests.last,
        (continuation: null, sortBy: 'top', source: 'youtube'));
    pendingPage.complete(
        VideoComments(2, _video.videoId, null, [_comment(lateComment)]));
    fakeService.responses.last.complete(
        VideoComments(1, nextVideo.videoId, null, [_comment(newComment)]));
    await tester.pumpAndSettle();
    await tester.tap(timed);
    await tester.pumpAndSettle();
    expect(find.text(newComment, findRichText: true), findsOneWidget);
    expect(find.text(oldComment, findRichText: true), findsNothing);
    expect(find.text(lateComment, findRichText: true), findsNothing);
  });

  testWidgets(
      'prefetched comments deduplicate rows and suppress a blank cursor',
      (tester) async {
    await _pumpComments(
        tester,
        CommentsView(
            video: _video,
            initialPage: VideoComments(3, _video.videoId, ' ', [
              _comment('First copy', id: 'one'),
              _comment('Duplicate', id: 'one'),
              _comment('Anonymous A', id: ''),
              _comment('Anonymous B', id: ''),
            ])));
    expect(find.text('First copy'), findsOneWidget);
    expect(find.text('Duplicate'), findsNothing);
    expect(find.text('Anonymous A'), findsOneWidget);
    expect(find.text('Anonymous B'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Load more'), findsNothing);
    expect(fakeService.requests, isEmpty);
  });

  testWidgets('a reused comments view switches to the replacement video',
      (tester) async {
    await _pumpComments(
        tester,
        CommentsView(
          video: _video,
          initialPage:
              VideoComments(1, _video.videoId, null, [_comment('Old')]),
        ));
    expect(find.text('Old'), findsOneWidget);

    final replacement = Video(videoId: 'replacement');
    await _pumpComments(
        tester,
        CommentsView(
          video: replacement,
          initialPage: VideoComments(
              1, replacement.videoId, null, [_comment('Replacement')]),
        ));

    expect(find.text('Old'), findsNothing);
    expect(find.text('Replacement'), findsOneWidget);
    expect(fakeService.requests, isEmpty);
  });

  testWidgets(
      'reply toggle stays available to collapse with a full-size target',
      (tester) async {
    await _pumpComments(
        tester,
        SingleCommentView(
          video: _video,
          comment: _comment('Parent', replies: CommentReplies(1, 'replies')),
        ));
    final toggle = find.ancestor(
        of: find.text('1 reply'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton));
    expect(tester.getSize(toggle).height, greaterThanOrEqualTo(48));
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    fakeService.responses.single
        .complete(VideoComments(1, 'video', null, [_comment('Child')]));
    await tester.pumpAndSettle();
    expect(find.text('Child'), findsOneWidget);
    expect(toggle, findsOneWidget);
    expect(find.byIcon(Icons.expand_less), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('Child'), findsNothing);
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
  });
}
