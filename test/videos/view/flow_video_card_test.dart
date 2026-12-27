import 'dart:async';
import 'dart:convert';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/views/components/feed_video_branding.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/states/download_manager.dart';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/services/watch_history.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:clipious/videos/views/components/offline_video_thumbnail.dart';
import 'package:clipious/videos/views/components/recommended_videos.dart';
import 'package:clipious/videos/views/components/video_in_list.dart';
import 'package:clipious/videos/views/components/video_metrics.dart';
import 'package:clipious/videos/views/components/video_watch_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class _CardRouter extends AppRouter {
  _CardRouter() : super(hasServer: true);

  PageRouteInfo? pushed;

  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    pushed = route;
    return null;
  }
}

class _DelayedBranding extends Service {
  final requests = <String, Completer<DeArrow?>>{};
  final calls = <String>[];

  @override
  Future<DeArrow?> getDeArrow(String videoId) {
    calls.add(videoId);
    return (requests[videoId] ??= Completer<DeArrow?>()).future;
  }
}

class _InstanceMenuPlayer extends TestPlayerCubit {
  _InstanceMenuPlayer(super.initialState, super.settings);

  static const alternate = Server(url: 'https://alternate.example');
  final selected = <(Video, Server, bool)>[];
  bool offerInstances = false;
  int choiceRevision = 0;

  @override
  int get playbackInstanceChoiceGeneration => choiceRevision;

  @override
  bool canPlayVideoOnInstance(Video video) =>
      offerInstances && video.canRoutePublicly;

  @override
  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) async =>
      [alternate];

  @override
  Future<void> playVideoOnInstance(Video video, Server choice,
      {required int expectedGeneration,
      bool audio = false,
      bool Function()? isCurrent}) async {
    expect(expectedGeneration, choiceRevision);
    expect(isCurrent?.call(), isTrue);
    selected.add((video, choice, audio));
  }
}

void main() {
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _InstanceMenuPlayer player;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _InstanceMenuPlayer(PlayerState.init(null), settings);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> show(WidgetTester tester, Widget child,
      {double width = 320,
      double scale = 1,
      SettingsCubit? cardSettings}) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: cardSettings ?? settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  const video = Video(
    videoId: 'flow-card',
    title: 'A readable title for a video with a much longer description',
    author: 'A channel name',
    lengthSeconds: 480,
    viewCount: 1200,
    likeCount: 40,
    publishedText: '2 days ago',
  );

  testWidgets('visible feed cards render before each optional branding result',
      (tester) async {
    final original = service;
    final api = _DelayedBranding();
    service = api;
    final controller = VisibilityDetectorController.instance;
    final previousInterval = controller.updateInterval;
    controller.updateInterval = Duration.zero;
    addTearDown(() {
      controller.updateInterval = previousInterval;
      service = original;
    });
    await tester.runAsync(() => settings.setDearrow(true));
    Widget card(String id, String author, {bool filtered = false}) =>
        FeedVideoBranding(
          video: Video(
              videoId: id,
              title: 'Original $id',
              author: author,
              isListed: true,
              filtered: filtered),
          builder: (item) => Text('${item.title} by ${item.author}'),
        );

    await show(
        tester,
        Column(children: [
          card('one', 'first'),
          card('one', 'second'),
          card('two', 'third'),
          card('three', 'fourth'),
          card('four', 'fifth'),
          card('filtered', 'sixth', filtered: true),
          Offstage(child: card('offscreen', 'seventh')),
        ]));
    expect(find.text('Original one by first'), findsOneWidget);
    expect(find.text('Original one by second'), findsOneWidget);
    expect(api.calls.toSet().length, 3);
    expect(api.calls.length, 3);
    expect(api.calls, isNot(contains('filtered')));
    expect(api.calls, isNot(contains('offscreen')));
    final completed = api.calls.contains('one') ? 'one' : api.calls.first;
    api.requests[completed]!.complete(DeArrow(titles: [
      DeArrowTitle(
          title: 'Improved $completed',
          original: false,
          votes: 2,
          locked: false)
    ], thumbnails: []));
    await tester.pumpAndSettle();
    expect(find.textContaining('Improved $completed by '),
        findsNWidgets(completed == 'one' ? 2 : 1));
    expect(api.calls.toSet(), {'one', 'two', 'three', 'four'});
    for (final request
        in api.requests.values.where((value) => !value.isCompleted)) {
      request.complete(null);
    }
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('offline thumbnail keeps one lookup across equivalent rebuilds',
      (tester) async {
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var requests = 0;
    final pending = Completer<String>();
    messenger.setMockMethodCallHandler(pathProvider, (_) {
      requests++;
      return pending.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
    const download = DownloadedVideo(
        videoId: 'missing-thumbnail',
        title: 'Download',
        lengthSeconds: 50,
        quality: '720p');

    await show(tester, const OfflineVideoThumbnail(video: download));
    expect(requests, 1);
    await show(tester,
        OfflineVideoThumbnail(video: download.copyWith(), borderRadius: 8));
    expect(requests, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    pending.completeError(PlatformException(code: 'no-documents'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  List<String> recordClipboardWrites() {
    final copied = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    return copied;
  }

  void useHttp(MockClient client) {
    final original = service;
    service = Service(httpClient: client);
    addTearDown(() {
      service = original;
      client.close();
    });
  }

  testWidgets('portrait Watch verifies visible related rows before DeArrow',
      (tester) async {
    const origin = Server(url: 'https://watch.example');
    const selected = Server(url: 'https://current.example');
    const target = 'related0001';
    const restricted = 'related0002';
    const unlisted = 'related0003';
    final controller = VisibilityDetectorController.instance;
    final interval = controller.updateInterval;
    controller.updateInterval = Duration.zero;
    addTearDown(() => controller.updateInterval = interval);
    final visibility = Completer<bool>();
    final probes = <http.Request>[];
    final branding = <String?>[];
    useHttp(MockClient((request) async {
      final id = request.url.pathSegments.last;
      if (request.url.host == 'sponsor.ajay.app') {
        branding.add(request.url.queryParameters['videoID']);
        return http.Response(
            '{"titles":[{"title":"Community title"}],"thumbnails":[]}', 200);
      }
      if (id == 'watchitem01') {
        return http.Response(
            jsonEncode({
              'videoId': id,
              'isListed': true,
              'recommendedVideos': [
                {'videoId': target, 'title': 'Original title'},
                {'videoId': restricted, 'title': 'Unknown visibility'},
                {'videoId': unlisted, 'title': 'Unlisted', 'isListed': false},
              ],
            }),
            200);
      }
      probes.add(request);
      return http.Response(
          jsonEncode({
            'videoId': id,
            'isListed': id == target && await visibility.future,
          }),
          200,
          request: request);
    }));
    final watch = (await tester.runAsync(() async {
      await db.upsertServer(origin);
      await db.useServer(origin);
      final result = await service.getVideo('watchitem01');
      await db.upsertServer(selected);
      await db.useServer(selected);
      return result;
    }))!;
    final item = watch.recommendedVideos.first;
    expect(item.watchSource?.resolve(db)?.accountId, origin.accountId);
    final related =
        RecommendedVideos(video: watch, watchStyle: true, activeWatch: true);
    await show(tester, related, width: 390);
    expect(find.text('Original title'), findsOneWidget);
    expect(probes, isEmpty);
    await tester.runAsync(() => settings.setDearrow(true));
    await tester.pumpAndSettle();
    expect(probes.map((r) => r.url.pathSegments.last),
        unorderedEquals([target, restricted]));
    for (final request in probes) {
      expect(request.url.origin, origin.url);
      expect(request.url.queryParameters['fields'],
          'videoId,isListed,title,paid,premium');
      expect(request.followRedirects, isFalse);
    }
    expect(branding, isEmpty);
    visibility.complete(true);
    await tester.pumpAndSettle();
    expect(branding, [target]);
    final replacement = find.text('Community title');
    expect(replacement, findsOneWidget);
    final card = tester.widget<CompactVideo>(
        find.ancestor(of: replacement, matching: find.byType(CompactVideo)));
    expect(card.video?.watchSource, item.watchSource);
    expect(card.video?.canRoutePublicly, isFalse);
    expect(item.title, 'Original title');
    expect(find.text('Unknown visibility'), findsOneWidget);
    expect(find.text('Unlisted'), findsOneWidget);
    await tester.runAsync(() => settings.setDearrow(false));
    await tester.pumpAndSettle();
    expect(find.text('Original title'), findsOneWidget);
    expect(replacement, findsNothing);
  });

  testWidgets('a related card must stay visible to send its ID to DeArrow',
      (tester) async {
    const origin = Server(url: 'https://watch.example');
    const id = 'related0001';
    final row = WatchVideoSelection.bind(
        const Video(videoId: id, title: 'Original title'), origin);
    final controller = VisibilityDetectorController.instance;
    final interval = controller.updateInterval;
    controller.updateInterval = Duration.zero;
    addTearDown(() => controller.updateInterval = interval);
    await tester.runAsync(() async {
      await db.upsertServer(origin);
      await settings.setDearrow(true);
    });
    final visibility = Completer<void>();
    final requests = <Uri>[];
    useHttp(MockClient((request) async {
      requests.add(request.url);
      await visibility.future;
      return http.Response('{"videoId":"$id","isListed":true}', 200,
          request: request);
    }));
    final recommendations = RecommendedVideos(
        video: Video(videoId: 'watchitem01', recommendedVideos: [row]),
        watchStyle: true,
        activeWatch: true);
    Widget cards({required bool hidden}) => Column(children: [
          // The same unknown row in another list must remain source-bound.
          FeedVideoBranding(video: row, builder: (item) => Text(item.title!)),
          Offstage(offstage: hidden, child: recommendations),
        ]);
    await show(tester, cards(hidden: true));
    expect(requests, isEmpty);
    await show(tester, cards(hidden: false));
    expect(requests.single.origin, origin.url);
    await show(tester, cards(hidden: true));
    visibility.complete();
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(find.text('Original title'), findsOneWidget);
  });

  testWidgets('card overflow is an accessible separate action', (tester) async {
    var opened = 0;
    var menu = 0;
    await show(
      tester,
      VideoListItem(
        video: video,
        openVideoOverride: (_, __) => opened++,
        showVideoModalSheet: (_, __) => menu++,
      ),
    );

    final action = find.byType(IconButton);
    expect(tester.getSize(action).width, greaterThanOrEqualTo(48));
    expect(tester.widget<IconButton>(action).tooltip, isNotEmpty);
    await tester.tap(action);
    expect(menu, 1);
    expect(opened, 0);
    await tester.tap(find.text(video.title!));
    expect(opened, 1);
    await tester.longPress(find.text(video.title!));
    expect(menu, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a refreshed card opens and offers the newly bound recording',
      (tester) async {
    final router = _CardRouter();
    addTearDown(router.dispose);
    Video? menu;
    Widget card(Video entry) => StackRouterScope(
          controller: router,
          stateHash: 0,
          child: VideoListItem(
            key: ValueKey(entry.videoId),
            video: entry,
            showVideoModalSheet: (_, current) => menu = current,
          ),
        );
    final bound = WatchVideoSelection.bind(
        video.copyWith(title: 'Replacement', isListed: false),
        const Server(url: 'https://protected.example'));
    await show(tester, card(video.copyWith(isListed: true)));
    await show(tester, card(bound));
    await tester.tap(find.text(bound.title!));
    final selection = (router.pushed as VideoRoute).args!.selection!;
    expect(selection.publicContent, isFalse);
    expect(selection.source, bound.watchSource);
    await tester.tap(find.byType(IconButton));
    expect(menu, bound);
    final updated = bound.copyWith(title: 'Updated title');
    await show(tester, card(updated));
    await tester.longPress(find.text(updated.title!));
    expect(menu, updated);
  });

  testWidgets('a refreshed filter hides the card until a new reveal',
      (tester) async {
    Widget card(Video entry) =>
        VideoListItem(layout: VideoCardLayout.flowRow, video: entry);
    await show(tester, card(video));
    final filtered = video.copyWith(filtered: true);
    await show(tester, card(filtered));
    expect(find.text(video.title!), findsNothing);
    await tester.tap(find.text('**********'));
    await tester.pump();
    await show(tester, card(filtered.copyWith()));
    expect(find.text(video.title!), findsOneWidget);
    await show(tester, card(filtered.copyWith(videoId: 'another')));
    expect(find.text(video.title!), findsNothing);
  });

  testWidgets('a reveal survives fresh thumbnails only for the same occurrence',
      (tester) async {
    final history =
        HistoryVideoCache(video.videoId, video.title!, video.author, '');
    Widget card(String occurrence) => VideoListItem(
        layout: VideoCardLayout.flowRow,
        video: history
            .toVideo()
            .copyWith(filtered: true, queueEntryId: occurrence));
    await show(tester, card('first'));
    await tester.tap(find.text('**********'));
    await tester.pump();
    expect(find.text(video.title!), findsOneWidget);
    await show(tester, card('first'));
    expect(find.text(video.title!), findsOneWidget);
    await show(tester, card('second'));
    expect(find.text(video.title!), findsNothing);
    await tester.tap(find.text('**********'));
    await tester.pump();
    expect(find.text(video.title!), findsOneWidget);
    history.rememberPlaybackSource(
        WatchVideoSelection.bind(
            video, const Server(url: 'https://protected.example')),
        profileId: db.profileId);
    await show(tester, card('second'));
    expect(find.text(video.title!), findsNothing);
  });

  testWidgets('compact progress only rebuilds when its own status changes',
      (tester) async {
    Future<void> save(String id, double progress) async {
      await tester
          .runAsync(() async => await db.saveProgress(Progress(progress, id)));
      await tester.pump();
    }

    await save(video.videoId, 0.25);
    await show(tester,
        const VideoListItem(layout: VideoCardLayout.flowRow, video: video));
    LinearProgressIndicator bar() => tester
        .widget(find.byKey(ValueKey('video-watch-progress-${video.videoId}')));
    final first = bar();
    expect(first.value, 0.25);
    await save('unrelated', 0.4);
    expect(bar(), same(first));
    await save(video.videoId, 0.5);
    expect(bar().value, 0.5);
    await save(video.videoId, 1);
    expect(
        find.byKey(ValueKey('video-watched-${video.videoId}')), findsOneWidget);
  });

  testWidgets('standalone progress follows only the current video',
      (tester) async {
    final history = WatchRepository.forDatabase(db)!;
    final first = video.videoId;
    const second = 'another';
    final session = <String, int>{};
    for (final id in [first, second]) {
      session[id] = (await tester.runAsync(() => history.beginPlayback(id)))!;
    }
    Future<void> save(String id, double fraction) async {
      expect(
          await tester.runAsync(
              () => history.recordPlayback(id, fraction, session[id]!)),
          isTrue);
      await tester.pump();
    }

    Future<void> display(String id) => show(
        tester, SizedBox(height: 60, child: VideoWatchProgress(videoId: id)));
    LinearProgressIndicator bar(String id) =>
        tester.widget(find.byKey(ValueKey('video-watch-progress-$id')));

    await save(first, 0.2);
    await save(second, 0.3);
    await display(first);
    final row = find.byType(VideoWatchProgress);
    final element = tester.element(row);
    final initial = bar(first);
    expect(initial.value, 0.2);
    await save(second, 0.4);
    expect(bar(first), same(initial));
    await save(first, 0.5);
    expect(bar(first).value, 0.5);
    await display(second);
    expect(tester.element(row), same(element));
    final switched = bar(second);
    expect(switched.value, 0.4);
    await save(first, 0.6);
    expect(bar(second), same(switched));
    await save(second, 0.7);
    expect(bar(second).value, 0.7);
    await save(second, 1);
    expect(find.byKey(const ValueKey('video-watched-another')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    playbackHistoryRevision.positionChanged(second);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a public card picks an instance for its own video',
      (tester) async {
    player.offerInstances = true;
    await show(
        tester, const VideoListItem(video: video, publicRecordingSource: true));

    Future<void> openPicker() async {
      await tester.longPress(find.text(video.title!));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('video-play-on-another-instance')));
      await tester.pumpAndSettle();
      expect(find.text('Choose instance'), findsOneWidget);
    }

    await openPicker();
    expect(player.selected, isEmpty);
    await tester.tap(find.text('https://alternate.example'));
    await tester.pumpAndSettle();
    expect(player.selected, [
      (video.copyWith(isListed: true), _InstanceMenuPlayer.alternate, false)
    ]);

    await openPicker();
    player.choiceRevision++;
    await tester.tap(find.text('https://alternate.example'));
    await tester.pumpAndSettle();
    expect(player.selected, hasLength(1));
  });

  testWidgets('a source-bound card has no instance action', (tester) async {
    player.offerInstances = true;
    final bound = WatchVideoSelection.bind(video.copyWith(isListed: true),
        const Server(url: 'https://protected.example'));
    await show(
        tester, VideoListItem(video: bound, publicRecordingSource: true));
    await tester.longPress(find.text(video.title!));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('video-play-on-another-instance')),
        findsNothing);
    expect(player.selected, isEmpty);
  });

  testWidgets('a card tap marks an explicit watch when autoplay is enabled',
      (tester) async {
    for (final autoplay in [null, false, true]) {
      final router = _CardRouter();
      final cardSettings = TestSettingsCubit(
          SettingsState.init().copyWith(settings: {
            if (autoplay != null)
              playerAutoplayOnLoad:
                  SettingsValue(playerAutoplayOnLoad, '$autoplay'),
          }),
          app);
      addTearDown(router.dispose);
      addTearDown(cardSettings.close);
      await show(
          tester,
          StackRouterScope(
            controller: router,
            stateHash: 0,
            child: const VideoListItem(video: video),
          ),
          cardSettings: cardSettings);

      await tester.tap(find.text(video.title!));
      final route = router.pushed as VideoRoute;
      expect(route.args?.videoId, video.videoId);
      expect(route.args?.playNow, autoplay != false ? true : null);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final forYou in [false, true]) {
    final feed = forYou ? 'For You' : 'Subscriptions';
    testWidgets('$feed opens public uploads on the newly selected instance',
        (tester) async {
      const source = Server(
          url: 'https://subscriptions.example', authToken: 'feed-fixture');
      const selected = Server(url: 'https://new-playback.example');
      const author = 'UCabcdefghijklmnopqrstuv';
      const public = 'abcdefghijk';
      const unlisted = 'lmnopqrstuv';
      const members = 'wxyzABCDEFG';
      const unknown = 'HIJKLMNOPQR';
      const upload = {
        'type': 'shortVideo',
        'authorId': author,
        'authorUrl': '/channel/$author',
        'lengthSeconds': 42,
      };
      final requests = <(String, String)>[];
      useHttp(MockClient((request) async {
        requests.add((request.url.origin, request.url.path));
        if (request.url.path == '/api/v1/auth/feed') {
          return http.Response(
              jsonEncode({
                'videos': [
                  {
                    ...upload,
                    'type': forYou ? 'video' : 'shortVideo',
                    'videoId': public,
                    'title': 'Public upload',
                  },
                  {
                    ...upload,
                    'videoId': unlisted,
                    'title': 'Unlisted upload',
                    'isListed': false,
                  },
                  {
                    ...upload,
                    'videoId': members,
                    'title': 'Members only',
                    'visibility': 'public',
                    'privacy': 'members-only',
                  },
                  {
                    'videoId': unknown,
                    'title': 'Unknown upload',
                    'lengthSeconds': 42,
                  },
                ],
                'notifications': [],
              }),
              200);
        }
        if (request.url.origin == source.url &&
            request.url.path == '/api/v1/videos/$public') {
          return http.Response('{"error":"Unavailable on A"}', 503);
        }
        return http.Response(
            jsonEncode({
              'videoId': request.url.pathSegments.last,
              'title': 'Watch result',
              'isListed': request.url.pathSegments.last == public,
            }),
            200);
      }));
      final cards = (await tester.runAsync(() async {
        await db.upsertServer(source);
        await db.upsertServer(selected);
        await settings.setUseReturnYoutubeDislike(false);
        for (final type in SponsorSegmentType.values) {
          await db.saveSetting(SettingsValue(type.settingsName(), 'false'));
        }
        final results = forYou
            ? await service.getVideoRecommendationCandidates(
                server: source, beforeRequest: () async {})
            : (await service.getUserFeed(saveLastSeen: false)).videos!;
        await db.useServer(selected);
        return results;
      }))!;

      final router = _CardRouter();
      addTearDown(router.dispose);
      final downloads =
          DownloadManagerCubit(const DownloadManagerState(), player);
      addTearDown(downloads.close);
      for (final card in cards) {
        final publicUpload = card.videoId == public;
        await show(
            tester,
            StackRouterScope(
              controller: router,
              stateHash: 0,
              child: VideoListItem(
                video: card,
                layout: forYou
                    ? VideoCardLayout.flowFeed
                    : VideoCardLayout.standard,
              ),
            ));
        await tester.tap(find.text(card.title!));
        final args = (router.pushed as VideoRoute).args!;
        expect(args.selection?.publicContent, publicUpload);
        expect(args.selection?.source?.accountId,
            publicUpload ? null : source.accountId);
        await tester.runAsync(() async {
          final watch = VideoCubit(VideoState.init(videoId: args.videoId),
              downloads, player, settings,
              selection: args.selection);
          try {
            final loaded = watch.state.loadingVideo
                ? await watch.stream.firstWhere((state) => !state.loadingVideo)
                : watch.state;
            expect(loaded.video?.title, 'Watch result');
          } finally {
            await watch.close();
          }
        });
        await tester.pumpWidget(const SizedBox.shrink());
      }
      expect(requests, [
        (source.url, '/api/v1/auth/feed'),
        (selected.url, '/api/v1/videos/$public'),
        (source.url, '/api/v1/videos/$unlisted'),
        (source.url, '/api/v1/videos/$members'),
        (source.url, '/api/v1/videos/$unknown'),
      ]);
    });
  }

  testWidgets('long press copies the preferred transcript from the source',
      (tester) async {
    const selected = Server(url: 'https://selected.example');
    const source = Server(url: 'https://source.example');
    await tester.runAsync(() async {
      await db.upsertServer(selected);
      await db.upsertServer(source);
    });
    final requests = <Uri>[];
    useHttp(MockClient((request) async {
      requests.add(request.url);
      if (request.url.path.startsWith('/api/v1/videos/')) {
        return http.Response(
          '{"videoId":"flow-card","captions":['
          '{"label":"English","languageCode":"en","url":"/captions/en"},'
          '{"label":"Spanish","languageCode":"es","url":"/captions/es"}]}',
          200,
        );
      }
      return http.Response(
        '{"transcript":{"body":['
        '{"startMs":1000,"endMs":2000,"line":"Una línea."},'
        '{"startMs":2000,"endMs":3000,"line":"Otra línea."}]}}',
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }));
    final copied = recordClipboardWrites();
    final cardSettings = TestSettingsCubit(
      SettingsState.init().copyWith(settings: {
        lastSubtitle: SettingsValue(lastSubtitle, 'Spanish'),
      }),
      app,
    );
    addTearDown(cardSettings.close);
    final playing = player.state;
    var opened = false;
    await show(
      tester,
      VideoListItem(
        video: WatchVideoSelection.bind(video, source),
        openVideoOverride: (_, __) => opened = true,
      ),
      cardSettings: cardSettings,
    );
    await tester.longPress(find.text(video.title!));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await tester.tap(find.text('Copy transcript'));
    await tester.pumpAndSettle();
    expect(
        requests.map((uri) => uri.host), ['source.example', 'source.example']);
    expect(requests.map((uri) => uri.path), [
      '/api/v1/videos/flow-card',
      '/api/v1/transcripts/flow-card',
    ]);
    expect(requests.last.queryParameters['label'], 'Spanish');
    expect(copied, ['Una línea.\nOtra línea.']);
    expect(find.text('Transcript copied'), findsOneWidget);
    expect(opened, isFalse);
    expect(player.state, playing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('video overflow reports missing captions without copying',
      (tester) async {
    const selected = Server(url: 'https://selected.example');
    await tester.runAsync(() => db.upsertServer(selected));
    final requests = <Uri>[];
    useHttp(MockClient((request) async {
      requests.add(request.url);
      return http.Response('{"videoId":"flow-card","captions":[]}', 200);
    }));
    final copied = recordClipboardWrites();
    await show(
      tester,
      const VideoListItem(video: video, layout: VideoCardLayout.flowRow),
    );

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy transcript'));
    await tester.pumpAndSettle();
    expect(find.text('No transcript text available'), findsOneWidget);
    expect(requests.single.path, '/api/v1/videos/flow-card');
    expect(copied, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a root dialog suppresses a nested transcript copy until retried',
      (tester) async {
    await tester.runAsync(
        () => db.upsertServer(const Server(url: 'https://source.example')));
    final response = Completer<http.Response>();
    useHttp(MockClient((request) async {
      if (request.url.path == '/api/v1/videos/flow-card') {
        return http.Response(
            '{"videoId":"flow-card","captions":[{"label":"English","languageCode":"en","url":"/captions/en"}]}',
            200);
      }
      return response.future;
    }));
    final copied = recordClipboardWrites();
    const card =
        Align(alignment: Alignment.topLeft, child: VideoListItem(video: video));
    await show(
        tester,
        Navigator(
            onGenerateRoute: (_) =>
                MaterialPageRoute<void>(builder: (_) => card)));
    await tester.longPress(find.text(video.title!));
    await tester.pumpAndSettle();
    final copy = find.text('Copy transcript');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pump();
    expect(find.text('Loading transcript…'), findsOneWidget);
    unawaited(showDialog<void>(
        context: tester.element(copy),
        builder: (_) => const AlertDialog(title: Text('Root dialog'))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    response.complete(http.Response(
        '{"transcript":{"body":[{"startMs":1000,"endMs":2000,"line":"Example."}]}}',
        200));
    await tester.pumpAndSettle();
    expect(copied, isEmpty);
    Navigator.pop(tester.element(find.text('Root dialog')));
    await tester.pumpAndSettle();
    expect(find.text('Transcript copied'), findsNothing);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, ['Example.']);
    expect(find.text('Transcript copied'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an instance switch stops a pending transcript and its fallback',
      (tester) async {
    const selected = Server(url: 'https://selected.example');
    const replacement = Server(url: 'https://replacement.example');
    await tester.runAsync(() async {
      await db.upsertServer(selected);
      await db.upsertServer(replacement);
    });
    final transcriptResponse = Completer<http.Response>();
    final requests = <Uri>[];
    useHttp(MockClient((request) async {
      requests.add(request.url);
      if (request.url.path == '/api/v1/videos/flow-card') {
        return http.Response(
          '{"videoId":"flow-card","captions":['
          '{"label":"English","languageCode":"en","url":"/captions/en"}]}',
          200,
        );
      }
      return transcriptResponse.future;
    }));
    final copied = recordClipboardWrites();
    await show(tester, const VideoListItem(video: video));

    await tester.longPress(find.text(video.title!));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy transcript'));
    await tester.pump();
    expect(find.text('Loading transcript…'), findsOneWidget);
    expect(requests.last.path, '/api/v1/transcripts/flow-card');

    await tester.runAsync(() => db.useServer(replacement));
    service.clearSessionCaches();
    transcriptResponse.complete(http.Response('Not available', 404));
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    expect(copied, isEmpty);
    expect(find.text('Transcript copied'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('filtered cards keep menu disabled until explicitly revealed',
      (tester) async {
    var menu = 0;
    await show(
      tester,
      VideoListItem(
        video: video.copyWith(filtered: true),
        showVideoModalSheet: (_, __) => menu++,
      ),
    );
    expect(find.text(video.title!), findsNothing);
    expect(
        tester.widget<IconButton>(find.byType(IconButton)).onPressed, isNull);
    await tester.tap(find.text('**********'));
    await tester.pump();
    expect(find.text(video.title!), findsOneWidget);
    await tester.tap(find.byType(IconButton));
    expect(menu, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('feed metrics are quiet while detail reactions remain available',
      (tester) async {
    await show(tester,
        const VideoMetrics(video: video, compact: true, showDuration: false));
    expect(find.byIcon(Icons.visibility), findsOneWidget);
    expect(find.text('2 days ago'), findsOneWidget);
    expect(find.byIcon(Icons.thumb_up), findsNothing);
    expect(find.byIcon(Icons.timer), findsNothing);
    await show(tester, const VideoMetrics(video: video));
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
    expect(find.byIcon(Icons.timer), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('compact rows retain transport actions at large text',
      (tester) async {
    var pressed = 0;
    await show(
      tester,
      CompactVideo(
        video: video,
        trailing: [
          IconButton(
            tooltip: 'Remove',
            onPressed: () => pressed++,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      width: 280,
      scale: 2,
    );
    expect(find.text(video.title!), findsOneWidget);
    await tester.tap(find.byTooltip('Remove'));
    expect(pressed, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('feed details fit the existing compact phone grid at large text',
      (tester) async {
    for (final scale in [1.0, 2.0]) {
      await show(
        tester,
        SizedBox(
          height: 320 * (9 + 4 * scale) / 16,
          child: const VideoListItem(video: video),
        ),
        width: 320,
        scale: scale,
      );
      expect(find.text(video.title!), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
