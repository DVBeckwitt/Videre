import 'dart:async';
import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/home/views/screens/subscription_tab.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/subscription_management/models/subscription_group.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_feed_browse.dart';
import 'package:clipious/videos/views/tv/screens/video_grid_view.dart';
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart' as cache;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

const _sharedId = 'UCabcdefghijklmnopqrstuv';
const _otherId = 'UCABCDEFGHIJKLMNOPQRSTUV';

class _SubscriptionArtworkCache extends Fake implements cache.BaseCacheManager {
  @override
  Stream<cache.FileResponse> getFileStream(String url,
      {String? key,
      Map<String, String>? headers,
      bool withProgress = false}) async* {
    yield cache.FileInfo(const LocalFileSystem().file('assets/icon.png'),
        cache.FileSource.Cache, DateTime.utc(2100), url);
  }
}

class _PinnedSubscriptionFeed extends Service {
  _PinnedSubscriptionFeed({required super.httpClient});

  @override
  Future<UserFeed> getUserFeed({
    int? maxResults,
    int? page,
    bool saveLastSeen = true,
    bool enrichResults = true,
    Server? serverOverride,
    Future<void> Function(Server)? beforeRequest,
  }) =>
      super.getUserFeed(
          maxResults: maxResults,
          page: page,
          saveLastSeen: false,
          enrichResults: enrichResults,
          serverOverride: serverOverride,
          beforeRequest: beforeRequest);

  @override
  Future<VideosWithContinuation> getChannelVideos(
    String channelId,
    String? continuation, {
    bool saveLastSeen = true,
    bool enrichResults = true,
    Future<void> Function()? beforeRequest,
    Server? serverOverride,
    ChannelSortBy sortBy = ChannelSortBy.newest,
  }) async =>
      VideosWithContinuation([
        Video(
            videoId: 'localvideo1',
            title: 'On-device follow upload',
            authorId: channelId,
            videoThumbnails: [
              ImageObject(null, '/vi/localvideo1/default.jpg', 320, 180),
            ])
      ], null);
}

class _SubscriptionService extends Service {
  final pages = <int>[];
  List<Video>? fixtureUploads;
  List<Video> deviceUploads = [];
  final memberUploads = <String, List<Video>>{};
  final memberFailures = <String>{};
  final memberRequests = <String>[];
  Completer<UserFeed>? delayedPage;
  bool failUploads = false;
  InvidiousServiceError? accountFailure;
  bool noMatchingUploads = false;
  final subscriptions = [
    Subscription('Shared channel', _sharedId),
    Subscription('Other channel', _otherId),
  ];

  @override
  Future<bool> isLoggedIn() async => true;

  @override
  Future<List<Subscription>> getSubscriptions() async => subscriptions;

  @override
  Future<({List<Subscription> follows, int rawCount})> getAccountFollows({
    required Server server,
    required Future<void> Function() beforeRequest,
    void Function(bool Function(), Duration?)? onCachePolicy,
  }) async =>
      (follows: subscriptions, rawCount: subscriptions.length);

  @override
  Future<UserFeed> getUserFeed(
      {int? maxResults,
      int? page,
      bool saveLastSeen = true,
      bool enrichResults = true,
      Server? serverOverride,
      Future<void> Function(Server)? beforeRequest}) async {
    final requested = page ?? 1;
    pages.add(requested);
    if (delayedPage case final pending?) return pending.future;
    if (accountFailure case final error?) throw error;
    if (failUploads) throw StateError('Account feed unavailable');
    if (fixtureUploads case final uploads?) return UserFeed([], uploads);
    return UserFeed([], [
      if (!noMatchingUploads && requested == 2)
        const Video(
            videoId: 'first-shared',
            title: 'First shared upload',
            authorId: _sharedId),
      if (!noMatchingUploads && requested == 4)
        const Video(
            videoId: 'later-shared',
            title: 'Later shared upload',
            authorUrl: '/channel/$_sharedId'),
      if (noMatchingUploads || requested < 4)
        for (var i = 0;
            i < (!noMatchingUploads && requested == 2 ? 49 : 50);
            i++)
          Video(
              videoId: 'other-$requested-$i',
              title: 'Other upload $requested/$i',
              published: 10000 - requested * 100 - i,
              authorId: _otherId),
    ]);
  }

  @override
  Future<VideosWithContinuation> getChannelVideos(
    String channelId,
    String? continuation, {
    bool saveLastSeen = true,
    bool enrichResults = true,
    Future<void> Function()? beforeRequest,
    Server? serverOverride,
    ChannelSortBy sortBy = ChannelSortBy.newest,
  }) async {
    memberRequests.add(channelId);
    if (memberFailures.contains(channelId)) {
      throw StateError('Member unavailable');
    }
    return VideosWithContinuation(
        memberUploads[channelId] ?? deviceUploads, null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CachedNetworkImageProvider.defaultCacheManager = _SubscriptionArtworkCache();
  late Service oldService;
  late SembastSqfDb database;
  late _SubscriptionService fake;

  setUp(() async {
    oldService = service;
    fake = _SubscriptionService();
    service = fake;
    database = await createPlayerTestDatabase();
    db = database;
    await database.upsertServer(const Server(
        url: 'https://subscriptions.example', authToken: 'test-token'));
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: _sharedId, channelName: 'Local channel name'));
  });

  tearDown(() async {
    await database.close();
    service = oldService;
  });

  Future<SettingsCubit> pumpSubscriptions(WidgetTester tester,
      {Server? selected, bool televisionGrid = false}) async {
    final app = TestAppCubit(AppState(0, selected, HomeLayout()))
      ..intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
    final settings = TestSettingsCubit(SettingsState.init(), app);
    final player = TestPlayerCubit(PlayerState.init(null), settings);
    addTearDown(() async {
      await player.close();
      await settings.close();
      await app.close();
    });

    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SettingsCubit>.value(value: settings),
        if (selected != null) BlocProvider<AppCubit>.value(value: app),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: televisionGrid
            ? TvGridScreen(
                paginatedVideoList: SubscriptionVideoList(),
                title: 'Subscriptions',
              )
            : const Scaffold(body: SubscriptionTab()),
      ),
    ));
    if (selected != null) {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 60));
      }
    } else {
      await tester.pumpAndSettle();
    }
    return settings;
  }

  Future<PodcastFeed> saveMixedFeed(WidgetTester tester) async {
    final feed = PodcastFeed(
      id: 'a' * 64,
      title: 'RSS channel',
      feedUrl: 'https://publisher.example/rss',
      episodes: [
        PodcastEpisode(
          id: 'b' * 64,
          title: 'RSS video',
          mediaUrl: 'https://publisher.example/episode.mp4',
          mimeType: 'video/mp4',
          publishedAt: DateTime.fromMillisecondsSinceEpoch(200000, isUtc: true),
        ),
        PodcastEpisode(
          id: 'c' * 64,
          title: 'RSS audio',
          mediaUrl: 'https://publisher.example/episode.mp3',
          mimeType: 'audio/mpeg',
        ),
      ],
    );
    await tester.runAsync(() => database.saveSetting(SettingsValue(
        podcastLibrarySettingName,
        jsonEncode({
          'version': 1,
          'feeds': [feed.toJson()]
        }))));
    return feed;
  }

  testWidgets(
      'cached RSS videos interleave with uploads and follow routing and group changes',
      (tester) async {
    await saveMixedFeed(tester);
    fake.fixtureUploads = const [
      Video(
          videoId: 'new-upload',
          title: 'New upload',
          authorId: _sharedId,
          published: 300),
      Video(
          videoId: 'old-upload',
          title: 'Old upload',
          authorId: _sharedId,
          published: 100),
    ];
    await tester.runAsync(() => database.saveSubscriptionGroup(
        SubscriptionGroup(id: 'news', name: 'News', channelIds: {_sharedId})));
    final settings = await pumpSubscriptions(tester);
    final titles = ['New upload', 'RSS video', 'Old upload'];
    expect(
        tester
            .widgetList<Text>(find.byWidgetPredicate(
                (widget) => widget is Text && titles.contains(widget.data)))
            .map((widget) => widget.data),
        titles);
    expect(find.text('RSS audio'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, 'News'));
    await tester.pumpAndSettle();
    expect(find.text('RSS video'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Ungrouped'));
    await tester.pumpAndSettle();
    expect(find.text('RSS video'), findsOneWidget);
    expect(find.text('New upload'), findsNothing);
    await tester.runAsync(() => settings.setRouteRssByMediaType(false));
    await tester.pumpAndSettle();
    expect(find.text('RSS video'), findsNothing);
    await tester.runAsync(() => settings.setRouteRssByMediaType(true));
    await tester.pumpAndSettle();
    expect(find.text('RSS video'), findsOneWidget);
    expect(fake.pages, [1, 1, 1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> waitForRefreshRequest(WidgetTester tester) async {
    for (var i = 0; i < 10 && fake.pages.length < 2; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(fake.pages, [1, 1]);
  }

  testWidgets(
      'subscription refresh retains cards through an outage and accepts an empty retry',
      (tester) async {
    fake.fixtureUploads = const [
      Video(videoId: 'existing', title: 'Existing upload')
    ];
    await pumpSubscriptions(tester);
    expect(find.text('Existing upload'), findsOneWidget);
    final response = fake.delayedPage = Completer<UserFeed>();
    await tester.drag(find.byType(GridView), const Offset(0, 480));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await waitForRefreshRequest(tester);
    expect(find.text('Existing upload'), findsOneWidget);
    response.completeError(StateError('Temporarily offline'));
    await tester.pumpAndSettle();
    expect(find.text('Existing upload'), findsOneWidget);
    expect(find.text('No videos'), findsNothing);
    fake.delayedPage = null;
    fake.fixtureUploads = [];
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Existing upload'), findsNothing);
    expect(find.text('No videos'), findsOneWidget);
    expect(find.text('Refresh'), findsOneWidget);
    expect(fake.pages, [1, 1, 1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a partial subscription refresh keeps accepted cards until the replacement arrives',
      (tester) async {
    fake.fixtureUploads = const [
      Video(videoId: 'existing', title: 'Existing upload')
    ];
    await pumpSubscriptions(tester);
    final response = fake.delayedPage = Completer<UserFeed>();
    fake.deviceUploads = const [
      Video(videoId: 'new-local', title: 'New device upload')
    ];
    final refresh = tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await waitForRefreshRequest(tester);
    expect(find.text('Existing upload'), findsOneWidget);
    response.complete(UserFeed(
        [], const [Video(videoId: 'new-remote', title: 'New account upload')]));
    await refresh;
    await tester.pumpAndSettle();
    expect(find.text('Existing upload'), findsNothing);
    expect(find.text('New device upload'), findsOneWidget);
    expect(find.text('New account upload'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV grid retains remote focus when a page moves its footer',
      (tester) async {
    final previousTv = app_main.isTv;
    app_main.isTv = true;
    addTearDown(() => app_main.isTv = previousTv);
    fake.failUploads = true;
    final feed = PodcastFeed(
      id: 'a' * 64,
      title: 'Local fixture',
      feedUrl: 'https://publisher.example/rss',
      episodes: [
        for (var i = 0; i < 51; i++)
          PodcastEpisode(
              id: i.toRadixString(16).padLeft(64, '0'),
              title: 'Episode $i',
              mediaUrl: 'https://publisher.example/$i.mp4',
              mimeType: 'video/mp4'),
      ],
    );
    await tester.runAsync(() => database.saveSetting(SettingsValue(
        podcastLibrarySettingName,
        jsonEncode({
          'version': 1,
          'feeds': [feed.toJson()]
        }))));
    await pumpSubscriptions(tester, televisionGrid: true);
    final scroll = tester.widget<GridView>(find.byType(GridView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final more = find.text('Load more');
    final focus = Focus.of(tester.element(more));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    final retry = find.text('Retry');
    expect(retry, findsOneWidget);
    expect(Focus.of(tester.element(retry)), same(focus));
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final tvLayout in ['phone', 'TV strip', 'TV grid']) {
    testWidgets(
        'subscriptions explains denied access and retries page one on $tvLayout',
        (tester) async {
      fake.accountFailure = InvidiousServiceError('Denied', statusCode: 403);
      fake.fixtureUploads = const [
        Video(videoId: 'recovered01', title: 'Recovered upload'),
      ];
      final previousTv = app_main.isTv;
      app_main.isTv = tvLayout != 'phone';
      addTearDown(() => app_main.isTv = previousTv);
      await pumpSubscriptions(tester, televisionGrid: tvLayout == 'TV grid');
      expect(
          find.text(
              'This instance denied access to Subscriptions. Check access in server settings.'),
          findsOneWidget);
      fake.accountFailure = null;
      if (app_main.isTv) {
        Focus.of(tester.element(find.text('Retry'))).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('Retry'));
      }
      await tester.pumpAndSettle();
      expect(fake.pages, [1, 1]);
      expect(find.text('Recovered upload'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'RSS video remains available with an unavailable account feed on $tvLayout',
        (tester) async {
      final feed = await saveMixedFeed(tester);
      fake.failUploads = true;
      final previousTv = app_main.isTv;
      app_main.isTv = tvLayout != 'phone';
      addTearDown(() => app_main.isTv = previousTv);
      await pumpSubscriptions(tester, televisionGrid: tvLayout == 'TV grid');
      expect(find.text('RSS video'), findsOneWidget);
      expect(find.text('RSS audio'), findsNothing);
      await tester.runAsync(() =>
          PodcastLibraryService.forProfile(db, db.profileId).remove(feed.id));
      await tester.pumpAndSettle();
      expect(find.text('RSS video'), findsNothing);
      expect(fake.pages, [1]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'an RSS archive waits for older YouTube pages and pages independently on failure',
      (tester) async {
    final archive = PodcastFeed(
      id: 'd' * 64,
      feedUrl: 'https://publisher.example/archive',
      title: 'Archive',
      episodes: [
        for (var i = 0; i < 1000; i++)
          PodcastEpisode(
            id: i.toRadixString(16).padLeft(64, '0'),
            title: 'Episode $i',
            mimeType: 'video/mp4',
            mediaUrl: 'https://publisher.example/$i.mp4',
            publishedAt: DateTime.fromMillisecondsSinceEpoch((1000 - i) * 1000,
                isUtc: true),
          ),
      ],
    );
    await tester.runAsync(() => database.saveSetting(SettingsValue(
        podcastLibrarySettingName,
        jsonEncode({
          'version': 1,
          'feeds': [archive.toJson()]
        }))));
    final feed = SubscriptionVideoList();
    final remote = [
      const Video(videoId: 'week-one', title: 'First page', published: 1200),
    ];
    Future<void> show({bool failed = false}) async {
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: VideoFeedBrowse<Video>(
          source: feed,
          items: remote,
          remoteFailed: failed,
          match: null,
          builder: (context, rows, _) => Column(children: [
            Text('Loaded ${rows.length}'),
            if (!rows.isEmpty)
              rows.build(rows.length - 1, (video) => Text(video.title ?? '')),
            if (rows.showMoreEpisodes != null)
              TextButton(
                  onPressed: rows.showMoreEpisodes,
                  child: const Text('More episodes')),
          ]),
        )),
      ));
      await tester.pumpAndSettle();
    }

    await show();
    expect(find.text('Loaded 1'), findsOneWidget);
    expect(find.text('First page'), findsOneWidget);
    expect(find.text('More episodes'), findsNothing);

    // The second remote page reaches only the first 21 RSS episodes.
    remote.add(
        const Video(videoId: 'week-two', title: 'Second page', published: 980));
    await show();
    expect(find.text('Loaded 23'), findsOneWidget);
    expect(find.text('Episode 20'), findsOneWidget);
    expect(find.text('More episodes'), findsNothing);

    remote.clear();
    await show(failed: true);
    for (var count = 50; count <= 1000; count += 50) {
      expect(find.text('Loaded $count'), findsOneWidget);
      expect(find.text('Episode ${count - 1}'), findsOneWidget);
      if (count < 1000) {
        await tester.tap(find.text('More episodes'));
        await tester.pump();
      }
    }
    expect(find.text('More episodes'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final tv in [false, true]) {
    testWidgets(
        'subscription feed uses its own account for public upload artwork (TV: $tv)',
        (tester) async {
      const playback = Server(
          id: 'playback',
          url: 'https://playback.example',
          authToken: 'playback-fixture');
      const subscriptions = Server(
          id: 'subscription-account',
          url: 'https://pinned-subscriptions.example',
          authToken: 'subscription-fixture');
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response(
            jsonEncode({
              'videos': [
                {
                  'videoId': 'subvideo001',
                  'title': 'Pinned account upload',
                  'isListed': true,
                  'videoThumbnails': [
                    {
                      'url': '/vi/subvideo001/default.jpg',
                      'width': 320,
                      'height': 180,
                    },
                  ],
                },
              ],
            }),
            200);
      });
      final previousTv = app_main.isTv;
      app_main.isTv = tv;
      addTearDown(() {
        app_main.isTv = previousTv;
        client.close();
      });
      await tester.runAsync(() async {
        await database.upsertServer(playback);
        await database.upsertServer(subscriptions);
        await database.useServer(playback);
        await SubscriptionAccount.save(database, subscriptions.accountId);
        service = _PinnedSubscriptionFeed(httpClient: client);
      });
      await pumpSubscriptions(tester, selected: playback);
      expect(requests, hasLength(1));
      expect(requests.single.url.origin, subscriptions.url);
      expect(requests.single.url.path, urlGetUserFeed);
      expect(requests.single.headers['Authorization'],
          'Bearer subscription-fixture');
      expect(find.text('Pinned account upload'), findsOneWidget);
      expect(find.text('On-device follow upload'), findsOneWidget);
      expect(
          tester
              .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
              .map((artwork) => artwork.imageUrl),
          unorderedEquals([
            '${subscriptions.url}/vi/subvideo001/default.jpg',
            '${playback.url}/vi/localvideo1/default.jpg',
          ]));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('subscription tab creates overlapping groups and pages past gaps',
      (tester) async {
    await pumpSubscriptions(tester);
    expect(fake.pages, [1]);
    expect(find.text('All'), findsOneWidget);
    expect(find.text('Ungrouped'), findsOneWidget);
    expect(find.text('Create group'), findsOneWidget);

    Finder groupMenu() => find.byTooltip('Manage channel groups');
    Finder chip(String name) =>
        find.ancestor(of: find.text(name), matching: find.byType(ChoiceChip));
    Future<void> settleAfterWrite() async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
    }

    Future<void> createGroup(String name) async {
      await tester.tap(groupMenu());
      await tester.pumpAndSettle();
      await tester.tap(find.text('New group'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), name);
      final member =
          find.byKey(const ValueKey('subscription-group-channel-$_sharedId'));
      expect(member, findsOneWidget);
      await tester.ensureVisible(member);
      await tester.tap(member);
      await tester.pump();
      await tester.tap(find.text('Save'));
      await settleAfterWrite();
      expect(find.byType(TextField), findsNothing);
      expect(chip(name), findsOneWidget);
    }

    Future<void> loadMore([String label = 'Load older videos']) async {
      final action = find.text(label);
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
    }

    await createGroup('Learning');
    await createGroup('Favorites');
    await tester.tap(chip('Learning'));
    await tester.pumpAndSettle();
    expect(find.text('Other upload 1/0'), findsNothing);
    expect(find.text('Learning · 1 channel'), findsOneWidget);
    await loadMore('Check for videos in Learning');
    expect(find.text('First shared upload'), findsOneWidget);
    expect(fake.pages, [1, 1, 2]);

    await tester.tap(chip('Favorites'));
    await tester.pumpAndSettle();
    expect(find.text('Favorites · 1 channel'), findsOneWidget);
    expect(find.text('Edit group'), findsOneWidget);
    await loadMore('Check for videos in Favorites');
    expect(find.text('First shared upload'), findsOneWidget);
    await loadMore();
    expect(find.text('No new videos found.'), findsOneWidget);
    expect(find.text('Load older videos'), findsOneWidget);
    await loadMore();
    expect(find.text('First shared upload'), findsOneWidget);
    expect(find.text('Later shared upload'), findsOneWidget);
    expect(fake.pages, [1, 1, 2, 1, 2, 3, 4]);

    await tester.tap(groupMenu());
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<Object>, 'Favorites'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete group'));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('confirm-delete-subscription-group')));
    await settleAfterWrite();
    expect(chip('Favorites'), findsNothing);
    expect(tester.widget<ChoiceChip>(chip('All')).selected, isTrue);
    final subscriptions = (await tester.runAsync(db.getOfflineSubscriptions))!;
    expect(subscriptions.single.channelId, _sharedId);
    expect(
        fake.subscriptions.map((sub) => sub.authorId), [_sharedId, _otherId]);
    expect(fake.pages, [1, 1, 2, 1, 2, 3, 4, 1]);

    await tester.tap(chip('Ungrouped'));
    await tester.pumpAndSettle();
    expect(find.text('Other upload 1/0'), findsOneWidget);
    expect(find.text('First shared upload'), findsNothing);
    expect(fake.pages, [1, 1, 2, 1, 2, 3, 4, 1]);
    await tester.pumpWidget(const SizedBox());
  });

  for (final televisionGrid in [false, true]) {
    testWidgets(
        'hiding subscription groups clears the filter and keeps saved groups (TV: $televisionGrid)',
        (tester) async {
      await tester.runAsync(() => database.saveSubscriptionGroup(
            SubscriptionGroup(
                id: 'learning', name: 'Learning', channelIds: {_sharedId}),
          ));
      final settings =
          await pumpSubscriptions(tester, televisionGrid: televisionGrid);
      final group = find.widgetWithText(ChoiceChip, 'Learning');
      final ungroupedVideo = find.text('Other upload 1/0');
      final edit = find.byTooltip('Manage channel groups');
      expect(ungroupedVideo, findsOneWidget);

      await tester.tap(group);
      await tester.pumpAndSettle();
      expect(ungroupedVideo, findsNothing);
      if (televisionGrid) {
        Focus.of(tester.element(find.text('Check for videos in Learning')))
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('Check for videos in Learning'));
      }
      await tester.pumpAndSettle();
      expect(find.text('First shared upload'), findsOneWidget);

      await tester.tap(edit);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide subscription groups'));
      await tester.pumpAndSettle();

      expect(settings.state.showSubscriptionGroups, isFalse);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(edit, findsNothing);
      expect(ungroupedVideo, findsOneWidget);

      await tester.runAsync(() => settings.setShowSubscriptionGroups(true));
      await tester.pumpAndSettle();
      expect(group, findsOneWidget);
      expect(
          tester
              .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'All'))
              .selected,
          isTrue);
      expect(ungroupedVideo, findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a group without matching uploads stops automatic pagination',
      (tester) async {
    fake.noMatchingUploads = true;
    await tester.runAsync(() => database.saveSubscriptionGroup(
          SubscriptionGroup(
              id: 'no-matches', name: 'No uploads', channelIds: {_sharedId}),
        ));
    await pumpSubscriptions(tester);

    expect(fake.pages, [1]);
    await tester.tap(find.widgetWithText(ChoiceChip, 'No uploads'));
    await tester.pumpAndSettle();
    expect(fake.pages, [1, 1]);
    expect(find.text('Other upload 1/0'), findsNothing);
    expect(find.text('Check for videos in No uploads'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await tester.pumpAndSettle();
    expect(find.text('Other upload 1/0'), findsOneWidget);
    expect(fake.pages, [1, 1, 1]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('short account feed exposes older member uploads and exhaustion',
      (tester) async {
    fake.fixtureUploads = const [
      Video(
          videoId: 'latest-other',
          title: 'Latest upload',
          authorId: _otherId,
          published: 200)
    ];
    fake.memberUploads[_otherId] = const [
      Video(
          videoId: 'latest-other',
          title: 'Latest upload',
          authorId: _otherId,
          published: 200),
      Video(
          videoId: 'older-other',
          title: 'Older upload',
          authorId: _otherId,
          published: 100),
    ];
    await tester.runAsync(() => database.saveSubscriptionGroup(
        SubscriptionGroup(
            id: 'science', name: 'Science', channelIds: {_otherId})));
    await pumpSubscriptions(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Science'));
    await tester.pumpAndSettle();
    expect(find.text('Science · 1 channel'), findsOneWidget);
    expect(find.text('Latest upload'), findsOneWidget);
    expect(fake.memberRequests.where((id) => id == _otherId), isEmpty);
    final load = find.text('Load older videos');
    await tester.ensureVisible(load);
    await tester.tap(load);
    await tester.pumpAndSettle();
    expect(find.text('Latest upload'), findsOneWidget);
    expect(find.text('Older upload'), findsOneWidget);
    final caughtUp =
        find.text('You’re caught up with Science.', skipOffstage: false);
    await tester.ensureVisible(caughtUp);
    await tester.pumpAndSettle();
    expect(caughtUp, findsOneWidget);
    expect(fake.memberRequests.where((id) => id == _otherId), [_otherId]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'named group keeps local uploads and retries a denied account feed',
      (tester) async {
    fake.accountFailure = InvidiousServiceError('Denied', statusCode: 403);
    fake.deviceUploads = const [
      Video(videoId: 'device', title: 'Device upload', authorId: _sharedId),
    ];
    fake.fixtureUploads = const [
      Video(
          videoId: 'account',
          title: 'Recovered account upload',
          authorId: _sharedId),
    ];
    await tester.runAsync(() => database.saveSubscriptionGroup(
        SubscriptionGroup(
            id: 'local', name: 'Local', channelIds: {_sharedId})));
    await pumpSubscriptions(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Local'));
    await tester.pumpAndSettle();
    expect(find.text('Device upload'), findsOneWidget);
    expect(find.text('Couldn’t load the subscription account feed.'),
        findsOneWidget);
    final memberRequests = List<String>.of(fake.memberRequests);
    fake.accountFailure = null;
    final retry = find.text('Retry');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.text('Device upload'), findsOneWidget);
    expect(find.text('Recovered account upload'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(fake.pages, [1, 1, 1]);
    expect(fake.memberRequests, memberRequests);
    await tester.pumpWidget(const SizedBox());
  });
}
