import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/channels/models/channel_playlists.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/channels/views/components/info.dart';
import 'package:clipious/channels/views/tv/screens/channel.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_preview_duration.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class _ChannelService extends Service {
  final String author;
  Completer<void>? profile;
  int infoRequests = 0;
  final resolvedChannels = <String, String>{};
  final videoRequests = <(String?, ChannelSortBy)>[];
  final videoChannels = <String>[];
  final pendingUploads = <String, Completer<void>>{};
  final shortsChannels = <String>[];
  final streamChannels = <String>[];
  final playlistChannels = <String>[];

  _ChannelService({this.author = 'Flow test channel'});

  @override
  Future<Channel> getChannel(String channelId,
      {bool saveLastSeen = true, Server? serverOverride}) async {
    infoRequests++;
    if (profile != null) await profile!.future;
    return Channel(
        author,
        resolvedChannels[channelId] ?? channelId,
        '/@flowtest',
        [],
        [],
        1200,
        null,
        null,
        false,
        null,
        'Private channel description.',
        null,
        [
          const Video(
              videoId: 'featured001',
              title: 'Featured video',
              author: 'Creator'),
        ]);
  }

  @override
  Future<VideosWithContinuation> getChannelShorts(
      String channelId, String? continuation) async {
    shortsChannels.add(channelId);
    return VideosWithContinuation([
      const Video(
          videoId: 'short-hidden',
          title: 'Filtered short',
          filterHide: true,
          isShort: true),
      const Video(
          videoId: 'short001',
          title: 'Channel short',
          author: 'Creator',
          lengthSeconds: 22,
          isShort: true),
    ], null);
  }

  @override
  Future<VideosWithContinuation> getChannelStreams(
      String channelId, String? continuation) async {
    streamChannels.add(channelId);
    return VideosWithContinuation([], null);
  }

  @override
  Future<ChannelPlaylists> getChannelPlaylists(String channelId,
      {String? continuation}) async {
    playlistChannels.add(channelId);
    return ChannelPlaylists([], null);
  }

  @override
  Future<VideosWithContinuation> getChannelVideos(
      String channelId, String? continuation,
      {bool saveLastSeen = true,
      bool enrichResults = true,
      Future<void> Function()? beforeRequest,
      Server? serverOverride,
      ChannelSortBy sortBy = ChannelSortBy.newest}) async {
    videoRequests.add((continuation, sortBy));
    videoChannels.add(channelId);
    await pendingUploads[channelId]?.future;
    return VideosWithContinuation(
      List.generate(
        14,
        (i) => Video(
            videoId: 'entry-$continuation-$i',
            title: 'Channel upload $i',
            author: 'Creator'),
      ),
      continuation == null ? 'next' : null,
    );
  }

  @override
  Future<bool> isLoggedIn() async => false;
}

void main() {
  const id = 'UCabcdefghijklmnopqrstuv';

  Future<void> mountTv(WidgetTester tester, _ChannelService api, Widget home,
      {Size size = const Size(1280, 720)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previousService = service;
    final database = (await tester.runAsync(createPlayerTestDatabase))!;
    db = database;
    service = api;
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = TestPlayerCubit(PlayerState.init(null), settings);
    addTearDown(() async {
      service = previousService;
      await player.close();
      await settings.close();
      await app.close();
      await database.close();
    });
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      ),
    ));
  }

  testWidgets('TV channel header fits a long name inside overscan',
      (tester) async {
    const author = 'A long creator name with a local chapter, live archive, '
        'international editions, and volunteers from several continents';
    await mountTv(tester, _ChannelService(author: author),
        const TvChannelScreen(channelId: 'fixture-channel'),
        size: const Size(640, 360));
    await tester.pumpAndSettle();
    expect(find.text(author), findsOneWidget);
    expect(tester.getRect(find.text(author)).right, lessThanOrEqualTo(572));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> openChannel(
      WidgetTester tester, _ChannelService api, String id) async {
    tester.view.physicalSize = const Size(400, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previousService = service;
    final database = await tester.runAsync(createPlayerTestDatabase);
    db = database!;
    service = api;
    final app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = TestPlayerCubit(PlayerState.init(null), settings);
    final router = RootStackRouter.build(routes: [
      AutoRoute(
          page: ChannelRoute.page,
          path: '/channel/:channelId',
          children: [
            AutoRoute(page: ChannelInfoRoute.page),
            AutoRoute(page: ChannelVideoRoute.page),
            AutoRoute(page: ChannelShortsRoute.page),
            AutoRoute(page: ChannelStreamRoute.page),
            AutoRoute(page: ChannelPlaylistsRoute.page),
          ]),
    ]);
    addTearDown(() async {
      service = previousService;
      router.dispose();
      await player.close();
      await settings.close();
      await app.close();
      await database.close();
    });
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp.router(
        routerConfig: router.config(
          deepLinkBuilder: (_) => DeepLink([ChannelRoute(channelId: id)]),
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
  }

  testWidgets(
      'TV keeps canonical channel shelves and focus through profile retry',
      (tester) async {
    final api = _ChannelService()..profile = Completer<void>();
    await mountTv(
        tester, api, const TvChannelScreen(channelId: '/channel/$id'));
    await tester.pump();
    expect(api.videoChannels, [id]);
    final upload = find.text('Channel upload 0');
    expect(upload, findsOneWidget);
    final focus = Focus.of(tester.element(upload));
    focus.requestFocus();
    await tester.pump();
    api.profile!.completeError(StateError('Profile unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(focus.hasPrimaryFocus, isTrue);

    api.profile = Completer<void>();
    await tester.ensureVisible(find.text('Retry'));
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(api.infoRequests, 2);
    expect(upload, findsOneWidget);
    focus.requestFocus();
    await tester.pump();
    api.profile!.complete();
    await tester.pumpAndSettle();
    expect(find.text(api.author), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(Focus.of(tester.element(upload)), same(focus));
    expect(focus.hasPrimaryFocus, isTrue);
    expect(api.videoChannels, [id]);
    expect(api.shortsChannels, [id]);
    expect(api.streamChannels, [id]);
    expect(api.playlistChannels, [id]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV channel replacement ignores old profile and shelf responses',
      (tester) async {
    const secondId = 'UCzyxwvutsrqponmlkjihgfe';
    final firstProfile = Completer<void>();
    final api = _ChannelService()
      ..profile = firstProfile
      ..resolvedChannels['@second'] = secondId;
    final firstUploads = api.pendingUploads[id] = Completer<void>();
    final channel = ValueNotifier(id);
    addTearDown(channel.dispose);
    await mountTv(
        tester,
        api,
        ValueListenableBuilder<String>(
            valueListenable: channel,
            builder: (context, value, _) => TvChannelScreen(channelId: value)));
    expect(api.videoChannels, [id]);

    api.profile = Completer<void>();
    channel.value = '@second';
    await tester.pump();
    firstProfile.complete();
    firstUploads.complete();
    await tester.pump();
    await tester.pump();
    expect(api.videoChannels, [id]);
    expect(api.shortsChannels, [id]);
    expect(api.streamChannels, [id]);
    expect(api.playlistChannels, [id]);
    expect(find.text('Channel upload 0'), findsNothing);
    expect(find.text(api.author), findsNothing);

    api.profile!.complete();
    await tester.pumpAndSettle();
    expect(api.videoChannels, [id, secondId]);
    expect(api.shortsChannels, [id, secondId]);
    expect(api.streamChannels, [id, secondId]);
    expect(api.playlistChannels, [id, secondId]);
    expect(find.text('Channel upload 0'), findsOneWidget);
    expect(find.text(api.author), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Videos and sorting survive late channel profile arrival',
      (tester) async {
    final api = _ChannelService()..profile = Completer<void>();
    await openChannel(tester, api, '/channel/$id');
    await tester.pump();
    expect(api.infoRequests, 1);
    expect(api.videoRequests, isEmpty);
    await tester.tap(find.text('Videos'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(api.videoChannels, [id]);
    expect(find.text('Channel upload 0'), findsOneWidget);
    expect(find.byType(ChannelHeader), findsNothing);

    await tester.tap(find.text('Newest'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Oldest'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(api.videoRequests,
        [(null, ChannelSortBy.newest), (null, ChannelSortBy.oldest)]);
    api.profile!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ChannelHeader), findsOneWidget);
    expect(find.text('Oldest'), findsOneWidget);
    expect(find.text('Channel upload 0'), findsOneWidget);
    expect(api.videoChannels, [id, id]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('profile failure leaves Shorts available and Home can retry',
      (tester) async {
    final api = _ChannelService()..profile = Completer<void>();
    await openChannel(tester, api, id);
    await tester.pump();
    api.profile!.completeError(StateError('Profile failed'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Shorts'));
    await tester.pumpAndSettle();
    expect(api.shortsChannels, [id]);
    expect(find.text('Filtered short'), findsNothing);
    expect(
        find.descendant(
            of: find.byType(ShortsPreviewScope),
            matching: find.text('Channel short')),
        findsOneWidget);
    expect(api.infoRequests, 1);

    await tester.ensureVisible(find.text('Home'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    api.profile = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(api.infoRequests, 2);
    expect(find.text('Featured video'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('channel tabs share a collapsing header and keep pagination',
      (tester) async {
    final api = _ChannelService();
    await openChannel(tester, api, 'fixture-channel');
    await tester.pumpAndSettle();
    final header = find.byType(ChannelHeader);
    final tabs = find.byType(TabBar);
    expect(find.text('Featured video'), findsOneWidget);
    expect(header, findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    expect(api.videoRequests, isEmpty);

    await tester.tap(find.text('Videos'));
    await tester.pumpAndSettle();
    expect(find.text('Channel upload 0'), findsOneWidget);
    expect(api.infoRequests, 1);
    expect(api.videoRequests, [(null, ChannelSortBy.newest)]);
    final headerTitle =
        find.descendant(of: header, matching: find.text('Flow test channel'));
    expect(headerTitle.hitTestable(), findsOneWidget);
    final grid = find.byType(GridView);
    await tester.drag(grid, const Offset(0, -450));
    await tester.pumpAndSettle();
    // A collapsed header can be outside the lazy viewport altogether.
    expect(headerTitle.hitTestable(), findsNothing);
    expect(tabs.hitTestable(), findsOneWidget);

    for (var i = 0; i < 9 && api.videoRequests.length == 1; i++) {
      await tester.drag(grid, const Offset(0, -520));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(api.videoRequests.last, ('next', ChannelSortBy.newest));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
