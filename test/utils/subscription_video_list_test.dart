import 'dart:async';
import 'dart:io';

import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/subscription_notifications.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/service.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/utils/file_db.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/utils/states/paginated_list_view.dart';
import 'package:clipious/videos/services/watch_history.dart';
import 'package:flutter/services.dart';

class _PendingResponse<T> {
  final started = Completer<void>();
  final response = Completer<T>();
}

class _OfflineSubscriptionService extends Service {
  int watchedReads = 0;

  @override
  bool isVideoWatched(String videoId) {
    watchedReads++;
    return super.isVideoWatched(videoId);
  }

  final continuations = <String?>[];
  final feedPages = <int>[];
  final feedAccounts = <String?>[];
  final uploadAccounts = <String?>[];
  final accountSaveLastSeen = <bool>[];
  final channelSaveLastSeen = <bool>[];
  bool failNextFeed = false;
  bool repeatFirstLocalUpload = false;
  bool failNextChannel = false;
  String? failedChannel;
  final channelRequests = <(String, String?)>[];
  final accountResponses = <Map<String, dynamic>>[];
  final onlineCounts = <int, int>{1: 1};
  final failFeedPages = <int>{};
  final pendingFeeds = <String, _PendingResponse<UserFeed>>{};
  List<String>? follows;
  int rosterRequests = 0;
  final suppliedFeeds = <int, UserFeed>{};
  final suppliedUploads = <(String, String?), VideosWithContinuation>{};
  final pendingChannels = <String, _PendingResponse<VideosWithContinuation>>{};

  @override
  Future<UserFeed> getUserFeed(
      {int? maxResults,
      int? page,
      bool saveLastSeen = true,
      bool enrichResults = true,
      Server? serverOverride,
      Future<void> Function(Server)? beforeRequest}) async {
    final requestedPage = page ?? 1;
    feedPages.add(requestedPage);
    feedAccounts.add(serverOverride?.accountId);
    accountSaveLastSeen.add(saveLastSeen);
    final pending = pendingFeeds.remove(serverOverride?.accountId);
    if (pending != null) {
      pending.started.complete();
      return pending.response.future;
    }
    if (failNextFeed || failFeedPages.remove(requestedPage)) {
      failNextFeed = false;
      throw StateError('Subscription instance unavailable');
    }
    if (suppliedFeeds.containsKey(requestedPage)) {
      return suppliedFeeds[requestedPage]!;
    }
    if (accountResponses.isNotEmpty) {
      return UserFeed.fromInstance(accountResponses.removeAt(0));
    }
    return UserFeed([], [
      if (repeatFirstLocalUpload) const Video(videoId: 'video-1'),
      for (var i = 0; i < (onlineCounts[requestedPage] ?? 0); i++)
        Video(videoId: 'online-$requestedPage-$i'),
    ]);
  }

  @override
  Future<({List<Subscription> follows, int rawCount})> getAccountFollows({
    required Server server,
    required Future<void> Function() beforeRequest,
    void Function(bool Function(), Duration?)? onCachePolicy,
  }) async {
    await beforeRequest();
    rosterRequests++;
    final roster = follows;
    if (roster == null) throw StateError('Subscription roster unavailable');
    return (
      follows: [for (final id in roster) Subscription(id, id)],
      rawCount: roster.length
    );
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
    channelRequests.add((channelId, continuation));
    channelSaveLastSeen.add(saveLastSeen);
    continuations.add(continuation);
    uploadAccounts.add(serverOverride?.accountId);
    final pending = pendingChannels.remove(channelId);
    if (pending != null) {
      pending.started.complete();
      return pending.response.future;
    }
    if (failNextChannel || failedChannel == channelId) {
      failNextChannel = false;
      throw StateError('offline');
    }
    final supplied = suppliedUploads[(channelId, continuation)];
    if (supplied != null) return supplied;
    return VideosWithContinuation(
      [
        Video(
          videoId: 'video-${continuations.length}',
          authorUrl: '/channel/$channelId',
        ),
      ],
      continuation == null ? 'next-page' : null,
    );
  }
}

void main() {
  late _OfflineSubscriptionService fakeService;
  const playback = Server(id: 'playback', url: 'https://playback.example');

  Future<void> signIntoPlayback() => db.upsertServer(
      playback.copyWith(inUse: true, authToken: 'playback-fixture'));

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(playback);
    await db.useServer(playback);
    await db.addOfflineSubscription(const OfflineSubscription(
      channelId: 'UC123',
      channelName: 'Channel',
    ));
    fakeService = _OfflineSubscriptionService();
    service = fakeService;
  });

  tearDown(() async {
    service = Service();
    await db.close();
  });

  Future<void> useTemporaryDocuments() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory =
        await Directory.systemTemp.createTemp('videre-warm-feed-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => directory.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(pathProvider, null);
      await directory.delete(recursive: true);
    });
  }

  Future<FileDB> openAccountMarkers() async {
    await useTemporaryDocuments();
    await signIntoPlayback();
    final server = await db.getCurrentlySelectedServer();
    await fileDb.useServer(server);
    final markers = fileDb.forAccount(server);
    await markers.upsertChannelNotification(
        ChannelNotification('UC123', 'Channel', 'previous', 123));
    return markers;
  }

  const firstMember = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  const secondMember = 'UCbbbbbbbbbbbbbbbbbbbbbb';

  Video upload(String id, String channel, int published) =>
      Video(videoId: id, authorId: channel, published: published);

  Future<void> setUpNamedAccount() async {
    await signIntoPlayback();
    fakeService.follows = [firstMember, secondMember, 'outside'];
  }

  SubscriptionVideoList named() =>
      SubscriptionVideoList(namedGroupChannelIds: {firstMember, secondMember});

  test('named group expands a short latest-only feed on explicit demand',
      () async {
    await setUpNamedAccount();
    final first = upload('first', firstMember, 100);
    final second = upload('second', secondMember, 90);
    fakeService.suppliedFeeds[1] = UserFeed([], [first, second]);
    fakeService.suppliedUploads[(firstMember, null)] = VideosWithContinuation(
        [first, upload('older-a', firstMember, 60)], null);
    fakeService.suppliedUploads[(secondMember, null)] = VideosWithContinuation(
        [second, upload('older-b', secondMember, 80)], null);
    final list = named();
    final initial = list.visibleItems(await list.getItems());
    expect(initial.map((row) => row.videoId), ['first', 'second']);
    expect(fakeService.channelRequests, isEmpty);
    expect(list.getHasMore(), isTrue);
    final older = await list.getMoreItems();
    expect(list.appendPage(initial, older).map((row) => row.videoId),
        ['first', 'second', 'older-b', 'older-a']);
    expect(fakeService.feedPages, [1]);
    expect(fakeService.rosterRequests, 1);
    expect(fakeService.channelRequests.toSet(),
        {(firstMember, null), (secondMember, null)});
    expect(fakeService.channelSaveLastSeen, everyElement(isFalse));
    expect(list.groupEligibleChannelCount, 2);
    expect(list.getHasMore(), isFalse);
  });

  for (final warmed in [false, true]) {
    test('ordinary feed stops repeated account pages (warmed: $warmed)',
        () async {
      await signIntoPlayback();
      await db.deleteOfflineSubscription('UC123');
      final rows = [
        for (var i = 0; i < 50; i++) upload('item-$i', firstMember, i)
      ];
      fakeService.suppliedFeeds[1] = UserFeed([], rows);
      fakeService.suppliedFeeds[2] = UserFeed([], rows.reversed.toList());
      final seed = SubscriptionVideoList();
      if (warmed) await seed.prewarm();
      final list = warmed ? seed.fork(isVisible: () => false) : seed;

      expect(await list.getItems(), hasLength(50));
      expect(await list.getMoreItems(), isEmpty);
      expect(list.getHasMore(), isFalse);
      expect(await list.getMoreItems(), isEmpty);
      expect(fakeService.feedPages, [1, 2]);
      expect(await list.refresh(), hasLength(50));
      expect(list.getHasMore(), isTrue);
      expect(await list.getMoreItems(), isEmpty);
      expect(list.getHasMore(), isFalse);
    });
  }

  test('ordinary feed keeps account pages overlapping only local uploads',
      () async {
    await signIntoPlayback();
    final local = [for (var i = 0; i < 50; i++) upload('local-$i', 'UC123', i)];
    fakeService.suppliedUploads[('UC123', null)] =
        VideosWithContinuation(local, null);
    fakeService.onlineCounts[1] = 50;
    fakeService.suppliedFeeds[2] = UserFeed([], local);
    fakeService.onlineCounts[3] = 1;
    final list = SubscriptionVideoList();
    expect(await list.getItems(), hasLength(100));
    expect(await list.getMoreItems(), isEmpty);
    expect(list.getHasMore(), isTrue);
    expect((await list.getMoreItems()).single.videoId, 'online-3-0');
    expect(list.getHasMore(), isFalse);
  });

  test('ordinary feed stops a channel cursor cycle and resets on refresh',
      () async {
    for (final (cursor, next) in [(null, 'A'), ('A', 'B'), ('B', 'A')]) {
      fakeService.suppliedUploads[('UC123', cursor)] =
          VideosWithContinuation([Video(videoId: 'item-$cursor')], next);
    }
    final list = SubscriptionVideoList();
    expect((await list.getItems()).single.videoId, 'item-null');
    expect((await list.getMoreItems()).single.videoId, 'item-A');
    expect((await list.getMoreItems()).single.videoId, 'item-B');
    expect(list.getHasMore(), isFalse);
    expect(fakeService.continuations, [null, 'A', 'B']);
    await list.refresh();
    expect(list.getHasMore(), isTrue);
    expect((await list.getMoreItems()).single.videoId, 'item-A');
    expect(list.getHasMore(), isTrue);
  });

  for (final group in [false, true]) {
    test('partially readable repeated account rows keep paging (group: $group)',
        () async {
      await setUpNamedAccount();
      await db.deleteOfflineSubscription('UC123');
      final rows = [
        for (var i = 0; i < 50; i++) upload('item-$i', firstMember, i)
      ];
      fakeService.suppliedFeeds[1] = UserFeed([], rows);
      fakeService.suppliedFeeds[2] =
          UserFeed([], [rows.first], receivedCount: 50);
      fakeService.suppliedFeeds[3] =
          UserFeed([], [upload('new', firstMember, 1)]);
      final list = group ? named() : SubscriptionVideoList();
      expect(await list.getItems(), hasLength(50));
      expect(await list.getMoreItems(), isEmpty);
      expect((await list.getMoreItems()).single.videoId, 'new');
      expect(fakeService.feedPages, [1, 2, 3]);
      expect(fakeService.channelRequests, isEmpty);
    });
  }

  test('named group escapes a repeating full account page', () async {
    await setUpNamedAccount();
    final rows = [
      upload('a', firstMember, 100),
      upload('b', secondMember, 90),
      for (var i = 0; i < 48; i++) upload('other-$i', 'outside-$i', 1),
    ];
    fakeService.suppliedFeeds[1] = UserFeed([], rows);
    fakeService.suppliedFeeds[2] = UserFeed([], rows);
    fakeService.suppliedUploads[(firstMember, null)] =
        VideosWithContinuation([upload('older-a', firstMember, 80)], null);
    fakeService.suppliedUploads[(secondMember, null)] =
        VideosWithContinuation([upload('older-b', secondMember, 70)], null);
    final list = named();
    expect(list.visibleItems(await list.getItems()).length, 2);
    expect(
        list.visibleItems(await list.getMoreItems()).map((row) => row.videoId),
        ['older-a', 'older-b']);
    expect(fakeService.feedPages, [1, 2]);
    expect(list.getHasMore(), isFalse);
  });

  test('named group follows member cursors past overlap with the account feed',
      () async {
    await setUpNamedAccount();
    final first = upload('first', firstMember, 100);
    final second = upload('second', firstMember, 90);
    fakeService.suppliedFeeds[1] = UserFeed([], [first, second]);
    fakeService.suppliedUploads[(firstMember, null)] =
        VideosWithContinuation([first], 'next');
    fakeService.suppliedUploads[(firstMember, 'next')] =
        VideosWithContinuation([second], 'older');
    fakeService.suppliedUploads[(firstMember, 'older')] =
        VideosWithContinuation([upload('oldest', firstMember, 80)], null);
    final list = SubscriptionVideoList(namedGroupChannelIds: {firstMember});

    expect(
        (await list.getItems()).map((row) => row.videoId), ['first', 'second']);
    for (var i = 0; i < 2; i++) {
      expect(await list.getMoreItems(), isEmpty);
      expect(list.groupStalledChannelCount, 0);
      expect(list.getHasMore(), isTrue);
    }
    expect((await list.getMoreItems()).single.videoId, 'oldest');
    expect(fakeService.channelRequests,
        [(firstMember, null), (firstMember, 'next'), (firstMember, 'older')]);
    expect(fakeService.feedPages, [1]);
    expect(list.getHasMore(), isFalse);
  });

  test('named group stops repeated member uploads with a fresh cursor',
      () async {
    await setUpNamedAccount();
    final first = upload('first', firstMember, 100);
    fakeService.suppliedFeeds[1] = UserFeed([], [first]);
    fakeService.suppliedUploads[(firstMember, null)] =
        VideosWithContinuation([first], 'next');
    fakeService.suppliedUploads[(firstMember, 'next')] =
        VideosWithContinuation([first], 'different');
    final list = SubscriptionVideoList(namedGroupChannelIds: {firstMember});

    expect((await list.getItems()).single.videoId, 'first');
    expect(await list.getMoreItems(), isEmpty);
    expect(list.groupStalledChannelCount, 0);
    expect(list.getHasMore(), isTrue);
    expect(await list.getMoreItems(), isEmpty);
    expect(list.groupStalledChannelCount, 1);
    expect(list.getHasMore(), isFalse);
    expect(fakeService.channelRequests,
        [(firstMember, null), (firstMember, 'next')]);
  });

  test('normal named account pagination makes progress before fallback',
      () async {
    await setUpNamedAccount();
    fakeService.suppliedFeeds[1] = UserFeed([], [
      upload('a', firstMember, 100),
      for (var i = 0; i < 49; i++) upload('other-$i', 'outside-$i', 1),
    ]);
    fakeService.suppliedFeeds[2] = UserFeed([], [
      upload('older-a', firstMember, 60),
      upload('older-b', secondMember, 80),
    ]);
    final list = named();
    await list.getItems();
    expect(
        list.visibleItems(await list.getMoreItems()).map((row) => row.videoId),
        ['older-b', 'older-a']);
    expect(fakeService.channelRequests, isEmpty);
    expect(fakeService.rosterRequests, 1);
  });

  test('local named channels reuse their continuations', () async {
    for (final member in [firstMember, secondMember]) {
      await db.addOfflineSubscription(
          OfflineSubscription(channelId: member, channelName: member));
      fakeService.suppliedUploads[(member, null)] =
          VideosWithContinuation([upload('new-$member', member, 10)], 'next');
      fakeService.suppliedUploads[(member, 'next')] =
          VideosWithContinuation([upload('old-$member', member, 1)], null);
    }
    final list = named();
    expect(list.visibleItems(await list.getItems()).length, 2);
    expect(list.visibleItems(await list.getMoreItems()).length, 2);
    expect(fakeService.channelRequests.toSet(), {
      (firstMember, null),
      (secondMember, null),
      (firstMember, 'next'),
      (secondMember, 'next'),
    });
    expect(list.getHasMore(), isFalse);
  });

  test(
      'named group retries a failed account feed without advancing local uploads',
      () async {
    await setUpNamedAccount();
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: firstMember, channelName: 'Local member'));
    fakeService.failNextFeed = true;
    fakeService.suppliedFeeds[1] =
        UserFeed([], [upload('account', secondMember, 90)]);
    fakeService.suppliedUploads[(firstMember, null)] =
        VideosWithContinuation([upload('local', firstMember, 100)], 'older');
    fakeService.suppliedUploads[(firstMember, 'older')] =
        VideosWithContinuation([upload('older-local', firstMember, 80)], null);
    final list = named();

    expect((await list.getItems()).single.videoId, 'local');
    expect(list.groupAccountFailed, isTrue);
    expect(list.hasGroupFailures, isTrue);
    expect(list.getHasMore(), isTrue);
    expect((await list.getMoreItems()).single.videoId, 'account');
    expect(list.groupAccountFailed, isFalse);
    expect(list.hasGroupFailures, isFalse);
    expect(fakeService.feedPages, [1, 1]);
    expect(fakeService.channelRequests, [(firstMember, null)]);
    expect(list.continuations[firstMember], 'older');
  });

  test(
      'named group retries only its failed member and stops a repeating cursor',
      () async {
    await setUpNamedAccount();
    fakeService.suppliedFeeds[1] = UserFeed([], []);
    final timedOut = fakeService.pendingChannels[secondMember] =
        _PendingResponse<VideosWithContinuation>();
    fakeService.suppliedUploads[(firstMember, null)] =
        VideosWithContinuation([upload('a', firstMember, 100)], null);
    fakeService.suppliedUploads[(secondMember, null)] =
        VideosWithContinuation([upload('b', secondMember, 90)], 'next');
    fakeService.suppliedUploads[(secondMember, 'next')] =
        VideosWithContinuation([upload('b', secondMember, 90)], 'next');
    final list = SubscriptionVideoList(
        namedGroupChannelIds: {firstMember, secondMember},
        sourceTimeout: const Duration(milliseconds: 100),
        batchTimeout: const Duration(seconds: 2));
    expect(list.visibleItems(await list.getItems()), isEmpty);
    expect(list.visibleItems(await list.getMoreItems()).length, 1);
    expect(timedOut.started.isCompleted, isTrue);
    expect(list.groupFailedChannelCount, 1);
    expect(list.hasGroupFailures, isTrue);
    timedOut.response.complete(
        VideosWithContinuation([upload('late', secondMember, 80)], null));
    expect(list.visibleItems(await list.getMoreItems()).single.videoId, 'b');
    expect(list.groupFailedChannelCount, 0);
    expect(list.hasGroupFailures, isFalse);
    expect(
        fakeService.channelRequests
            .where((entry) => entry.$1 == firstMember)
            .length,
        1);
    expect(await list.getMoreItems(), isEmpty);
    expect(list.groupStalledChannelCount, 1);
    expect(list.getHasMore(), isFalse);
  });

  test('named group rotates untried members before remaining continuations',
      () async {
    await signIntoPlayback();
    final members = [
      for (var i = 0; i < 9; i++) 'UC${i.toString().padLeft(22, '0')}'
    ];
    fakeService.follows = members;
    fakeService.suppliedFeeds[1] = UserFeed([], []);
    for (final member in members) {
      fakeService.suppliedUploads[(member, null)] = VideosWithContinuation(
          [upload(member, member, 10)],
          member == members.first ? 'older' : null);
    }
    fakeService.suppliedUploads[(members.first, 'older')] =
        VideosWithContinuation([upload('older', members.first, 1)], null);

    final list = SubscriptionVideoList(namedGroupChannelIds: members.toSet());
    expect(await list.getItems(), isEmpty);
    expect(await list.getMoreItems(), hasLength(4));
    expect(await list.getMoreItems(), hasLength(4));
    expect(await list.getMoreItems(), hasLength(2));
    expect(fakeService.channelRequests, [
      for (final member in members) (member, null),
      (members.first, 'older')
    ]);
    expect(list.getHasMore(), isFalse);
  });

  test('named group checks only followed channels and preserves hidden rows',
      () async {
    await setUpNamedAccount();
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: firstMember, channelName: 'local'));
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    await db.saveProgress(Progress(1, 'hidden'));
    final hidden = upload('hidden', firstMember, 100);
    fakeService.suppliedFeeds[1] = UserFeed([], [hidden]);
    fakeService.suppliedUploads[(firstMember, null)] =
        VideosWithContinuation([hidden], null);
    fakeService.suppliedUploads[(secondMember, null)] =
        VideosWithContinuation([upload('older', secondMember, 90)], null);
    final list = named();
    final initial = await list.getItems();
    expect(list.visibleItems(initial), isEmpty);
    expect(list.groupHadHiddenVideos, isTrue);
    expect(list.groupEligibleChannelCount, 2);
    final older = await list.getMoreItems();
    expect(list.visibleItems(list.appendPage(initial, older)).single.videoId,
        'older');
    expect(fakeService.channelRequests.toSet(),
        {(firstMember, null), (secondMember, null)});
    expect(list.groupHadHiddenVideos, isTrue);
    expect(list.getHasMore(), isFalse);
  });

  test('group counts a channel followed locally and on another server once',
      () async {
    await useTemporaryDocuments();
    const other = Server(
        id: 'separate', url: 'https://other.example', authToken: 'fixture');
    await db.upsertServer(other);
    await SubscriptionAccount.save(db, other.accountId);
    if (Platform.isAndroid) {
      final mirror = await fileDb.forProfile(db.profileId).getGenericSettings();
      expect(mirror.subscriptionNotificationAccountId, other.accountId);
    }
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: firstMember, channelName: 'Local member'));
    fakeService.follows = [firstMember, secondMember];
    fakeService.suppliedFeeds[1] = UserFeed([], []);
    final list = named();
    await list.getItems();
    expect(fakeService.feedAccounts, [other.accountId]);
    expect(fakeService.uploadAccounts, [playback.accountId]);
    expect(list.groupEligibleChannelCount, 2);
  });

  test('a group with no currently followed members has no older action',
      () async {
    await setUpNamedAccount();
    fakeService.suppliedFeeds[1] = UserFeed([], []);
    final list = SubscriptionVideoList(namedGroupChannelIds: {'not-followed'});
    expect(list.groupEligibleChannelCount, isNull);
    expect(list.getHasMore(), isTrue);
    expect(list.visibleItems(await list.getItems()), isEmpty);
    expect(list.groupEligibleChannelCount, 0);
    expect(list.getHasMore(), isFalse);
    expect(fakeService.channelRequests, isEmpty);
  });

  test('named group rejects a member response after the selection changes',
      () async {
    await setUpNamedAccount();
    fakeService.suppliedFeeds[1] = UserFeed([], []);
    var current = true;
    final list = SubscriptionVideoList(
        namedGroupChannelIds: {firstMember}, isCurrent: () => current);
    await list.getItems();
    final pending = fakeService.pendingChannels[firstMember] =
        _PendingResponse<VideosWithContinuation>();
    final result = list.getMoreItems();
    await pending.started.future;
    current = false;
    pending.response.complete(
        VideosWithContinuation([upload('late', firstMember, 10)], null));
    await expectLater(result, throwsStateError);
    expect(list.visibleItems([upload('late', firstMember, 10)]), isEmpty);
  });

  test(
      'a partial subscription page follows group changes while another source is pending',
      () async {
    await signIntoPlayback();
    final account = fakeService.pendingFeeds[playback.accountId] =
        _PendingResponse<UserFeed>();
    final channel = fakeService.pendingChannels['UC123'] =
        _PendingResponse<VideosWithContinuation>();
    final filter = ValueNotifier<SubscriptionChannelFilter?>(null);
    addTearDown(filter.dispose);
    final cubit = ItemListCubit<Video>(
        ItemListState(itemList: SubscriptionVideoList(channelFilter: filter)));
    addTearDown(cubit.close);
    await Future.wait([channel.started.future, account.started.future]);
    final partial = cubit.stream.firstWhere((state) => state.items.isNotEmpty);
    channel.response.complete(VideosWithContinuation(const [
      Video(videoId: 'old', authorId: 'UC123', published: 10),
      Video(videoId: 'shared', authorId: 'UC123', published: 20),
    ], 'next'));
    expect(
        (await partial.timeout(const Duration(seconds: 2)))
            .items
            .map((v) => v.videoId),
        ['shared', 'old']);
    filter.value = (channelIds: {'UC123'}, exclude: true);
    expect(cubit.state.items, isEmpty);
    expect(account.response.isCompleted, isFalse);
    final settled = cubit.stream.firstWhere((state) => !state.loading);
    account.response.complete(UserFeed([], const [
      Video(videoId: 'new', authorId: 'UC456', published: 30),
      Video(videoId: 'shared', authorId: 'UC123', published: 20),
    ]));
    expect((await settled).items.single.videoId, 'new');
    filter.value = null;
    expect(cubit.state.items.map((v) => v.videoId), ['new', 'shared', 'old']);
    expect(fakeService.feedPages, [1]);
  });

  test(
      'a grid joins a warmed first page without acknowledging its rows offscreen',
      () async {
    final markers = await openAccountMarkers();
    final account = fakeService.pendingFeeds[playback.accountId] =
        _PendingResponse<UserFeed>();
    final channel = fakeService.pendingChannels['UC123'] =
        _PendingResponse<VideosWithContinuation>();
    final seed = SubscriptionVideoList();
    final warming = seed.prewarm();
    await Future.wait([account.started.future, channel.started.future]);
    channel.response.complete(VideosWithContinuation(
        const [Video(videoId: 'channel', published: 10)], 'next'));
    await Future<void>.delayed(Duration.zero);
    expect(fakeService.channelSaveLastSeen, [false]);
    expect(fakeService.accountSaveLastSeen, [false]);
    var visible = false;
    final gridList = seed.fork(isVisible: () => visible);
    final grid = PaginatedListCubit<Video>(
        PaginatedListViewController<Video>(paginatedList: gridList));
    addTearDown(grid.close);
    final secondList = seed.fork(isVisible: () => false);
    final secondPage = secondList.getItems();
    if (grid.state.items.isEmpty) {
      await grid.stream
          .firstWhere((state) => state.items.isNotEmpty)
          .timeout(const Duration(seconds: 2));
    }
    expect(grid.state.items.single.videoId, 'channel');
    final settled = grid.stream.firstWhere((state) => !state.loading);
    account.response.complete(
        UserFeed([], const [Video(videoId: 'account', published: 20)]));
    await warming;
    expect((await settled).items.map((v) => v.videoId), ['account', 'channel']);
    expect((await secondPage).map((v) => v.videoId), ['account', 'channel']);
    expect(fakeService.channelRequests, [('UC123', null)]);
    expect(fakeService.feedPages, [1]);
    expect(await markers.getLastSubscriptionNotification(), isNull);
    expect((await markers.getChannelNotification('UC123'))!.lastSeenVideoId,
        'previous');
    visible = true;
    await gridList.acknowledgeVisible();
    expect((await markers.getLastSubscriptionNotification())!.lastSeenVideoId,
        'account');
    expect((await markers.getChannelNotification('UC123'))!.lastSeenVideoId,
        'channel');
    await grid.getMoreItems();
    expect(gridList.getHasMore(), isFalse);
    expect(secondList.getHasMore(), isTrue);
    await secondList.getMoreItems();
    expect(fakeService.continuations, [null, 'next', 'next']);
  });

  test(
      'warm receipts cannot overwrite newer foreground account and channel markers',
      () async {
    final markers = await openAccountMarkers();
    final seed = SubscriptionVideoList();
    await seed.prewarm();
    final later =
        DateTime.now().add(const Duration(minutes: 1)).millisecondsSinceEpoch;
    await markers.setLastSubscriptionNotification(
        SubscriptionNotification('newer-account', later));
    await markers.upsertChannelNotification(
        ChannelNotification('UC123', 'Channel', 'newer-channel', later));
    final consumer = seed.fork(isVisible: () => true);
    expect(await consumer.getItems(), hasLength(2));
    await consumer.acknowledgeVisible();
    final account = await markers.getLastSubscriptionNotification();
    final channel = await markers.getChannelNotification('UC123');
    expect(account!.lastSeenVideoId, 'newer-account');
    expect(account.timestamp, later);
    expect(channel!.lastSeenVideoId, 'newer-channel');
    expect(channel.timestamp, later);
  });

  test('a channel recovered by one consumer is acknowledged only in that view',
      () async {
    final markers = await openAccountMarkers();
    fakeService.failNextChannel = true;
    final seed = SubscriptionVideoList();
    await seed.prewarm();
    var firstVisible = false;
    var secondVisible = false;
    final first = seed.fork(isVisible: () => firstVisible);
    final second = seed.fork(isVisible: () => secondVisible);
    for (final consumer in [first, second]) {
      expect((await consumer.getItems()).single.videoId, 'online-1-0');
    }
    expect((await first.getMoreItems()).single.videoId, 'video-2');
    secondVisible = true;
    await second.acknowledgeVisible();
    expect((await markers.getLastSubscriptionNotification())!.lastSeenVideoId,
        'online-1-0');
    expect((await markers.getChannelNotification('UC123'))!.lastSeenVideoId,
        'previous');
    firstVisible = true;
    await first.acknowledgeVisible();
    expect((await markers.getChannelNotification('UC123'))!.lastSeenVideoId,
        'video-2');
  });

  test(
      'local subscriptions hide only watched videos and update without refetch',
      () async {
    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    await db.saveProgress(Progress(1, 'video-1'));
    expect(cubit.state.items.map((v) => v.videoId), ['video-1']);

    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    playbackHistoryRevision.value++;
    expect(cubit.state.items, isEmpty);
    expect(cubit.state.itemList.getHasMore(), isTrue);
    await cubit.getMoreItems();
    expect(cubit.state.items.map((v) => v.videoId), ['video-2']);
    await db.saveProgress(Progress(0.89, 'video-2'));
    expect(cubit.state.items, hasLength(1));
    await db.saveProgress(Progress(0.9, 'video-2'));
    expect(cubit.state.items, isEmpty);
    expect(cubit.state.itemList.getHasMore(), isFalse);

    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'false'));
    playbackHistoryRevision.value++;
    expect(cubit.state.items.map((v) => v.videoId), ['video-1', 'video-2']);
    expect(fakeService.continuations, [null, 'next-page']);
  });

  test('partial playback does not rescan every subscription on each tick',
      () async {
    await signIntoPlayback();
    fakeService.onlineCounts[1] = 50;
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    const id = 'online-1-0';
    final history = WatchRepository(db as SembastSqfDb);
    final revision = await history.beginPlayback(id);
    await history.recordPlayback(id, 0.2, revision);
    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(cubit.state.items, hasLength(51));

    fakeService.watchedReads = 0;
    await history.recordPlayback(id, 0.3, revision);
    expect(fakeService.watchedReads, 0);
    await history.recordPlayback(id, watchedProgressThreshold, revision);
    expect(cubit.state.items, hasLength(50));
    expect(
        cubit.state.items.map((video) => video.videoId), isNot(contains(id)));
    expect(fakeService.feedPages, [1]);
  });

  test(
      'manual watched filtering changes immediately without changing partial resume',
      () async {
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    await db.saveProgress(Progress(0.3, 'video-1'));
    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    final repository = WatchRepository(db as SembastSqfDb);
    await repository.mark('video-1', true);
    expect(cubit.state.items, isEmpty);
    expect(db.getVideoProgress('video-1'), 0.3);
    await repository.mark('video-1', false);
    expect(cubit.state.items.map((video) => video.videoId), ['video-1']);
    expect(fakeService.continuations, [null]);
  });

  test('a hidden account page retains its cursor and earlier items on opt-out',
      () async {
    await signIntoPlayback();
    fakeService.onlineCounts.addAll({1: 50, 2: 1});
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    for (var i = 0; i < 50; i++) {
      await db.saveProgress(Progress(1, 'online-1-$i'));
    }
    await db.saveProgress(Progress(1, 'video-1'));
    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(cubit.state.items, isEmpty);
    await cubit.getMoreItems();
    expect(cubit.state.items.map((v) => v.videoId), ['online-2-0', 'video-2']);
    expect(fakeService.feedPages, [1, 2]);
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'false'));
    playbackHistoryRevision.value++;
    expect(cubit.state.items, hasLength(53));
    expect(fakeService.feedPages, [1, 2]);
  });

  test('history removal restores visibility and disposed feeds stop listening',
      () async {
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    await db.saveProgress(Progress(1, 'video-1'));
    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(cubit.state.items, isEmpty);
    await db.clearLocalHistory();
    playbackHistoryRevision.value++;
    expect(cubit.state.items, hasLength(1));
    await cubit.close();
    await db.saveProgress(Progress(1, 'video-1'));
    expect(cubit.state.items, hasLength(1));
  });

  test('stores offline continuation by the requested channel id', () async {
    final list = SubscriptionVideoList();

    await list.getItems();
    await list.getItems();

    expect(fakeService.continuations, [null, 'next-page']);
  });

  test('group filters can use the requested on-device subscription channel',
      () async {
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: {'UC123'}, exclude: false));
    addTearDown(filter.dispose);
    final list = SubscriptionVideoList(channelFilter: filter);
    final firstPage = await list.getItems();
    expect(list.visibleItems(firstPage).map((video) => video.videoId),
        ['video-1']);
    expect(list.getHasMore(), isTrue);

    filter.value = (channelIds: {'UC123'}, exclude: true);
    expect(list.visibleItems(firstPage), isEmpty);
    expect(list.visibleItems(await list.getMoreItems()), isEmpty);
    expect(list.getHasMore(), isFalse);
  });

  test('overlapping progress writes leave visibility at the saved progress',
      () async {
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    var revisions = 0;
    void onChanged() => revisions++;
    playbackHistoryRevision.addListener(onChanged);
    addTearDown(() => playbackHistoryRevision.removeListener(onChanged));
    final watched = db.saveProgress(Progress(1, 'video-1'));
    final partial = db.saveProgress(Progress(0.5, 'video-1'));
    await watched;
    await partial;
    expect(db.getVideoProgress('video-1'), 0.5);
    expect(cubit.state.items.map((video) => video.videoId), ['video-1']);
    expect(revisions, 2);
  });

  test('logged-out feeds stop once offline continuations are exhausted',
      () async {
    final list = SubscriptionVideoList();
    await list.getItems();
    expect(list.getHasMore(), isTrue);
    await list.getMoreItems();
    expect(list.getHasMore(), isFalse);
    expect(await list.getMoreItems(), isEmpty);
    expect(fakeService.continuations, [null, 'next-page']);
    expect(fakeService.feedPages, isEmpty);

    await list.refresh();
    expect(list.getHasMore(), isTrue);
    expect(fakeService.continuations.last, isNull);
  });

  test('logged-out feeds without subscriptions finish after the first request',
      () async {
    await db.deleteOfflineSubscription('UC123');
    final list = SubscriptionVideoList();
    expect(await list.getItems(), isEmpty);
    expect(list.getHasMore(), isFalse);
  });

  test('one failed channel leaves other local subscription uploads usable',
      () async {
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: 'UC456', channelName: 'Second channel'));
    fakeService.failedChannel = 'UC123';
    final list = SubscriptionVideoList();
    expect((await list.getItems()).map((v) => v.authorUrl), ['/channel/UC456']);
    expect(list.getHasMore(), isTrue);
    fakeService.failedChannel = null;
    await list.getMoreItems();
    await list.getMoreItems();
    expect(
        fakeService.channelRequests
            .where((r) => r.$1 == 'UC123')
            .map((r) => r.$2),
        [null, null, 'next-page']);
    expect(
        fakeService.channelRequests
            .where((r) => r.$1 == 'UC456')
            .map((r) => r.$2),
        [null, 'next-page']);
    expect(list.getHasMore(), isFalse);
  });

  test('mixed account-feed rows preserve the next page and valid videos',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.addAll([
      {
        'notifications': [null],
        'videos': [
          for (var i = 0; i < 49; i++) {'videoId': 'recording'},
        ],
      },
      {
        'notifications': [
          {'videoId': 'later'}
        ],
        'videos': [],
      },
    ]);
    final list = SubscriptionVideoList();
    expect((await list.getItems()).map((v) => v.videoId), ['recording']);
    expect(list.getHasMore(), isTrue);
    expect((await list.getMoreItems()).map((v) => v.videoId), ['later']);
    expect(list.getHasMore(), isFalse);
    expect(fakeService.feedPages, [1, 2]);
  });

  test('account feeds distinguish empty lists from invalid payloads', () {
    expect(UserFeed.fromInstance({'videos': []}).receivedCount, 0);
    for (final data in [
      {},
      {
        'videos': [null]
      },
      {'videos': [], 'notifications': {}},
    ]) {
      expect(() => UserFeed.fromInstance(data), throwsFormatException);
    }
  });

  test('offline continuation does not refetch an exhausted online page',
      () async {
    await signIntoPlayback();
    final list = SubscriptionVideoList();
    final first = await list.getItems();
    final second = await list.getMoreItems();
    expect(first.any((video) => video.videoId.startsWith('online-')), isTrue);
    expect(second.any((video) => video.videoId.startsWith('online-')), isFalse);
    expect(fakeService.feedPages, [1]);
    expect(list.getHasMore(), isFalse);

    await list.refresh();
    expect(fakeService.feedPages, [1, 1]);
  });

  test('a successful online page advances while a failed local cursor retries',
      () async {
    await signIntoPlayback();
    fakeService.onlineCounts.addAll({1: 50, 2: 1});
    final list = SubscriptionVideoList();
    await list.getItems();
    fakeService.failNextChannel = true;
    final partial = await list.getMoreItems();
    expect(partial.map((video) => video.videoId), ['online-2-0']);
    expect(list.page, 2);
    expect(list.getHasMore(), isTrue);

    final retry = await list.getMoreItems();
    expect(fakeService.feedPages, [1, 2]);
    expect(fakeService.continuations, [null, 'next-page', 'next-page']);
    expect(retry.map((video) => video.videoId), ['video-3']);
    expect(list.getHasMore(), isFalse);
  });

  test('healthy account results survive a failed first local page', () async {
    await signIntoPlayback();
    fakeService.failedChannel = 'UC123';
    final list = SubscriptionVideoList();
    expect(
        (await list.getItems()).map((video) => video.videoId), ['online-1-0']);
    expect(list.getHasMore(), isTrue);

    fakeService.failedChannel = null;
    expect(
        (await list.getMoreItems()).map((video) => video.videoId), ['video-2']);
    expect(fakeService.feedPages, [1]);
    expect(fakeService.continuations, [null, null]);
  });

  Future<List<String>> followsWithLastUploadUnwatched(int count) async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'true'));
    final ids = [
      for (var i = 0; i < count; i++) 'UC${i.toString().padLeft(22, '0')}'
    ];
    fakeService.follows = ids;
    for (final id in ids) {
      fakeService.suppliedUploads[(id, null)] =
          VideosWithContinuation([upload('item-$id', id, 1)], null);
      if (id != ids.last) await db.saveProgress(Progress(1, 'item-$id'));
    }
    return ids;
  }

  test('fallback publishes an unwatched upload while a follow is stalled',
      () async {
    final ids = await followsWithLastUploadUnwatched(5);
    final account = fakeService.pendingFeeds[playback.accountId] =
        _PendingResponse<UserFeed>();
    final slow = fakeService.pendingChannels[ids.first] =
        _PendingResponse<VideosWithContinuation>();
    final list = SubscriptionVideoList(
      sourceTimeout: const Duration(milliseconds: 600),
      batchTimeout: const Duration(seconds: 3),
    ).fork(isVisible: () => false);
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    await account.started.future;
    final first = cubit.stream
        .firstWhere((state) => state.items.isNotEmpty || !state.loading);
    account.response.completeError(TimeoutException('Account feed stalled'));
    await slow.started.future;
    final preview = await first.timeout(const Duration(seconds: 3));
    expect(preview.items.map((v) => v.videoId), ['item-${ids.last}']);
    expect(preview.loading, isTrue);
    expect(slow.response.isCompleted, isFalse);
    final settled = cubit.stream.firstWhere((state) => !state.loading);
    slow.response.complete(VideosWithContinuation([], null));
    expect((await settled).items.single.videoId, 'item-${ids.last}');
    expect(fakeService.feedPages, [1]);
    expect(fakeService.channelRequests.map((request) => request.$1),
        unorderedEquals(ids));
    await db.saveSetting(
        SettingsValue(hideWatchedSubscriptionsSettingName, 'false'));
    playbackHistoryRevision.value++;
    expect(cubit.state.items, hasLength(4));
  });

  test('fallback bounds watched-only channels and resumes on load more',
      () async {
    final ids = await followsWithLastUploadUnwatched(16);
    final list = SubscriptionVideoList();
    Future<List<Video>> fallback(Future<List<Video>> Function() load) async {
      final pending = fakeService.pendingFeeds[playback.accountId] =
          _PendingResponse<UserFeed>();
      final result = load();
      await pending.started.future;
      pending.response.completeError(TimeoutException('Account feed stalled'));
      return result;
    }

    final hidden = await fallback(list.getItems);
    expect(list.visibleItems(hidden), isEmpty);
    expect(hidden.length, inInclusiveRange(8, 11));
    expect(list.getHasMore(), isTrue);
    final remaining = await fallback(list.getMoreItems);
    expect(list.visibleItems(remaining).single.authorId, ids.last);
    expect(fakeService.channelRequests.map((request) => request.$1),
        unorderedEquals(ids));
  });

  test('a stalled unrelated channel cannot block a filtered healthy feed',
      () async {
    await signIntoPlayback();
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: 'UC456', channelName: 'Healthy channel'));
    final pending = _PendingResponse<VideosWithContinuation>();
    fakeService.pendingChannels['UC123'] = pending;
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: {'UC456'}, exclude: false));
    addTearDown(filter.dispose);
    final list = SubscriptionVideoList(
        channelFilter: filter,
        sourceTimeout: const Duration(milliseconds: 100),
        batchTimeout: const Duration(seconds: 1));
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    final finished = cubit.stream.firstWhere((state) => !state.loading);
    await pending.started.future.timeout(const Duration(seconds: 2));
    final state = await finished.timeout(const Duration(seconds: 2));
    expect(pending.response.isCompleted, isFalse);
    expect(state.error, ItemListErrors.none);
    expect(state.items.map((video) => video.authorUrl), ['/channel/UC456']);
    expect(fakeService.feedPages, [1]);
    expect(fakeService.channelRequests.map((request) => request.$1),
        unorderedEquals(['UC123', 'UC456']));
    expect(list.getHasMore(), isTrue);

    // A response arriving after its deadline cannot move the failed cursor.
    pending.response.complete(VideosWithContinuation([
      const Video(videoId: 'late-local', authorUrl: '/channel/UC123'),
    ], 'stale-cursor'));
    await Future<void>.delayed(Duration.zero);
    await cubit.getMoreItems();
    expect(fakeService.channelRequests.where((r) => r.$1 == 'UC123'),
        [('UC123', null), ('UC123', null)]);
    filter.value = null;
    expect(cubit.state.items.map((video) => video.videoId),
        isNot(contains('late-local')));
  });

  test(
      'a stalled account page leaves local uploads usable and retries page one',
      () async {
    await signIntoPlayback();
    final pending = _PendingResponse<UserFeed>();
    fakeService.pendingFeeds[playback.accountId] = pending;
    final list = SubscriptionVideoList(
        sourceTimeout: const Duration(milliseconds: 100),
        batchTimeout: const Duration(seconds: 1));
    final first = await list.getItems().timeout(const Duration(seconds: 2));
    expect(pending.started.isCompleted, isTrue);
    expect(pending.response.isCompleted, isFalse);
    expect(first.map((video) => video.videoId), ['video-1']);
    expect(list.getHasMore(), isTrue);

    pending.response
        .complete(UserFeed([], const [Video(videoId: 'late-feed')]));
    await Future<void>.delayed(Duration.zero);
    final retry = await list.getMoreItems();
    expect(fakeService.feedPages, [1, 1]);
    expect(fakeService.continuations, [null, 'next-page']);
    expect(retry.map((video) => video.videoId),
        unorderedEquals(['online-1-0', 'video-2']));
    expect(list.getHasMore(), isFalse);
  });

  test('a failed bounded refresh prioritizes deferred channels on its retry',
      () async {
    for (var i = 0; i < 5; i++) {
      await db.addOfflineSubscription(OfflineSubscription(
          channelId: 'UC${200 + i}', channelName: 'Channel $i'));
    }
    final ids = (await db.getOfflineSubscriptions())
        .map((subscription) => subscription.channelId)
        .toList();
    final stalledIds = ids.take(4).toList();
    final deferredIds = ids.skip(4).toList();
    final list = SubscriptionVideoList(
        sourceTimeout: const Duration(milliseconds: 250),
        batchTimeout: const Duration(seconds: 2));
    expect(await list.getItems(), hasLength(6));
    final previousCursors = Map<String, String?>.of(list.continuations);

    List<_PendingResponse<VideosWithContinuation>> blockFirstFour() => [
          for (final id in stalledIds)
            fakeService.pendingChannels[id] =
                _PendingResponse<VideosWithContinuation>(),
        ];

    fakeService.channelRequests.clear();
    final firstBlocked = blockFirstFour();
    final failed =
        expectLater(list.refresh(), throwsA(isA<TimeoutException>()));
    await Future.wait(firstBlocked.map((response) => response.started.future))
        .timeout(const Duration(seconds: 2));
    // All admitted slots are occupied. The healthy tail is not dispatched
    // around a stuck worker, and the page exits rather than hanging forever.
    expect(
        fakeService.channelRequests.map((request) => request.$1), stalledIds);
    await failed;
    expect(
        fakeService.channelRequests.map((request) => request.$1), stalledIds);
    expect(list.continuations, previousCursors);

    fakeService.channelRequests.clear();
    final secondBlocked = blockFirstFour();
    final retry = await list.refresh().timeout(const Duration(seconds: 3));
    expect(fakeService.channelRequests.take(2).map((request) => request.$1),
        deferredIds);
    expect(retry.map((video) => video.authorUrl),
        unorderedEquals(deferredIds.map((id) => '/channel/$id')));
    expect(list.getHasMore(), isTrue);
    for (final response in [...firstBlocked, ...secondBlocked]) {
      expect(response.response.isCompleted, isFalse);
      response.response.complete(VideosWithContinuation([], 'stale-cursor'));
    }
    await Future<void>.delayed(Duration.zero);
    for (final id in stalledIds) {
      expect(list.continuations[id], isNull);
    }
    for (final id in deferredIds) {
      expect(list.continuations[id], 'next-page');
    }
  });

  test('a separate account failure retains local uploads and the remote page',
      () async {
    const subscription = Server(
        id: 'subscriptions',
        url: 'https://subscriptions.example',
        authToken: 'subscription-fixture');
    await db.upsertServer(subscription);
    await SubscriptionAccount.save(db, subscription.accountId);
    fakeService.failNextFeed = true;
    fakeService.repeatFirstLocalUpload = true;

    final list = SubscriptionVideoList();
    expect((await list.getItems()).map((video) => video.videoId), ['video-1']);
    expect(list.getHasMore(), isTrue);

    final next = await list.getMoreItems();
    expect(next.map((video) => video.videoId),
        unorderedEquals(['online-1-0', 'video-2']));
    expect(fakeService.feedPages, [1, 1]);
    expect(fakeService.feedAccounts,
        [subscription.accountId, subscription.accountId]);
    expect(
        fakeService.uploadAccounts, [playback.accountId, playback.accountId]);
  });

  test('a displayed feed retires its old pages when the source changes',
      () async {
    await signIntoPlayback();
    const subscription = Server(
        id: 'subscriptions',
        url: 'https://subscriptions.example',
        authToken: 'subscription-fixture');
    await db.upsertServer(subscription);
    fakeService.onlineCounts.addAll({1: 50, 2: 1});

    final cubit =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    await cubit.getMoreItems();
    expect(cubit.state.items.any((video) => video.videoId == 'online-2-0'),
        isTrue);

    final refreshed = cubit.stream.firstWhere((state) => !state.loading);
    await SubscriptionAccount.save(db, subscription.accountId);
    final items = (await refreshed).items;
    expect(items.any((video) => video.videoId == 'online-2-0'), isFalse);
    expect(fakeService.feedPages, [1, 2, 1]);
    expect(fakeService.feedAccounts,
        [playback.accountId, playback.accountId, subscription.accountId]);
  });

  test('a pending old source cannot block or overwrite a new source', () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    const subscription = Server(
        id: 'subscriptions',
        url: 'https://subscriptions.example',
        authToken: 'subscription-fixture');
    await db.upsertServer(subscription);
    fakeService.onlineCounts.addAll({1: 50, 2: 50});
    final list = SubscriptionVideoList(
        sourceTimeout: const Duration(seconds: 10),
        batchTimeout: const Duration(seconds: 10));
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    await cubit.getMoreItems();
    expect(list.page, 2);

    final pending = _PendingResponse<UserFeed>();
    fakeService.pendingFeeds[playback.accountId] = pending;
    final oldLoad = cubit.getMoreItems();
    await pending.started.future.timeout(const Duration(seconds: 2));
    fakeService.accountResponses.addAll([
      {
        'videos': [
          for (var i = 0; i < 50; i++) {'videoId': 'new-$i'},
        ],
      },
      {
        'videos': [
          {'videoId': 'new-later'},
        ],
      },
    ]);
    final refreshed = cubit.stream.firstWhere((state) =>
        !state.loading && state.items.any((video) => video.videoId == 'new-0'));
    await SubscriptionAccount.save(db, subscription.accountId);
    final newState = await refreshed.timeout(const Duration(seconds: 2));
    expect(pending.response.isCompleted, isFalse);
    expect(newState.items, hasLength(50));
    expect(list.page, 1);

    pending.response.complete(UserFeed([], const [Video(videoId: 'old-late')]));
    await oldLoad.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(Duration.zero);
    expect(cubit.state.items.map((video) => video.videoId),
        everyElement(startsWith('new-')));
    expect(list.page, 1);
    await cubit.getMoreItems();
    expect(
        cubit.state.items.any((video) => video.videoId == 'new-later'), isTrue);
    expect(fakeService.feedPages, [1, 2, 3, 1, 2]);
    expect(fakeService.feedAccounts, [
      playback.accountId,
      playback.accountId,
      playback.accountId,
      subscription.accountId,
      subscription.accountId,
    ]);
  });

  Map<String, dynamic> unmatchedPage(int page) => {
        'videos': [
          for (var i = 0; i < 50; i++)
            {'videoId': 'unmatched-$page-$i', 'authorId': 'UC123'},
        ],
      };

  final matchingPage = {
    'videos': [
      {'videoId': 'matching', 'authorId': 'UC456'},
    ],
  };

  test('a newly sorted page must add a group match to end automatic paging',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.addAll([
      {
        'videos': [
          for (var i = 0; i < 50; i++)
            {
              'videoId': 'old-$i',
              'authorId': i == 0 ? 'UC456' : 'UC123',
              'published': 1
            },
        ],
      },
      {
        'videos': [
          for (var i = 0; i < 50; i++)
            {'videoId': 'middle-$i', 'authorId': 'UC123', 'published': 2},
        ],
      },
      {
        'videos': [
          {'videoId': 'new-match', 'authorId': 'UC456', 'published': 3},
        ],
      },
    ]);
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: {'UC456'}, exclude: false));
    addTearDown(filter.dispose);
    final cubit = ItemListCubit<Video>(
        ItemListState(itemList: SubscriptionVideoList(channelFilter: filter)));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(cubit.state.items.single.videoId, 'old-0');
    await cubit.getMoreItems();
    expect(cubit.state.items.map((v) => v.videoId), ['new-match', 'old-0']);
    expect(fakeService.feedPages, [1, 2, 3]);
    filter.value = null;
    expect(cubit.state.items, hasLength(101));
  });

  test('a grid clears a partial page when its subscription account changes',
      () async {
    await signIntoPlayback();
    const other = Server(
        id: 'alternate',
        url: 'https://alternate.example',
        authToken: 'alternate-fixture');
    await db.upsertServer(other);
    final oldFeed = fakeService.pendingFeeds[playback.accountId] =
        _PendingResponse<UserFeed>();
    final newFeed = fakeService.pendingFeeds[other.accountId] =
        _PendingResponse<UserFeed>();
    final grid = PaginatedListCubit<Video>(PaginatedListViewController<Video>(
        paginatedList: SubscriptionVideoList()));
    addTearDown(grid.close);
    final initial = await grid.stream
        .firstWhere((state) => state.items.isNotEmpty)
        .timeout(const Duration(seconds: 2));
    expect(initial.items.single.videoId, 'video-1');
    final cleared =
        grid.stream.firstWhere((state) => state.loading && state.items.isEmpty);
    await SubscriptionAccount.save(db, other.accountId);
    await cleared.timeout(const Duration(seconds: 2));
    await newFeed.started.future.timeout(const Duration(seconds: 2));
    final done = grid.stream.firstWhere((state) => !state.loading);
    newFeed.response
        .complete(UserFeed([], const [Video(videoId: 'new-account')]));
    expect((await done).items.map((v) => v.videoId),
        unorderedEquals(['new-account', 'video-2']));
    oldFeed.response
        .complete(UserFeed([], const [Video(videoId: 'retired-account')]));
    await Future<void>.delayed(Duration.zero);
    expect(grid.state.items.map((v) => v.videoId),
        unorderedEquals(['new-account', 'video-2']));
  });

  test('a synchronous group change during account revision resets to page one',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    const subscription = Server(
        id: 'subscriptions',
        url: 'https://subscriptions.example',
        authToken: 'subscription-fixture');
    await db.upsertServer(subscription);
    fakeService.accountResponses.addAll([unmatchedPage(1), unmatchedPage(2)]);
    final filter = ValueNotifier<SubscriptionChannelFilter?>(null);
    addTearDown(filter.dispose);
    final list = SubscriptionVideoList(channelFilter: filter);
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    await cubit.getMoreItems();
    expect(list.page, 2);
    expect(cubit.state.items, hasLength(100));

    // Account listeners run synchronously. Change the group just after the
    // Cubit retires its old source, before its refresh microtask starts.
    void changeGroup() {
      filter.value = (channelIds: {'UC456'}, exclude: false);
    }

    SubscriptionAccount.revision.addListener(changeGroup);
    addTearDown(() => SubscriptionAccount.revision.removeListener(changeGroup));
    fakeService.accountResponses.add(matchingPage);
    final refreshed = cubit.stream.firstWhere((state) =>
        !state.loading &&
        state.items.any((video) => video.videoId == 'matching'));
    await SubscriptionAccount.save(db, subscription.accountId);
    expect(
        (await refreshed.timeout(const Duration(seconds: 2)))
            .items
            .single
            .videoId,
        'matching');
    expect(list.page, 1);
    expect(fakeService.feedPages, [1, 2, 1]);
    expect(fakeService.feedAccounts,
        [playback.accountId, playback.accountId, subscription.accountId]);
  });

  test('a group change automatically loads past gaps and retains other rows',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.addAll([
      unmatchedPage(1),
      unmatchedPage(2),
      matchingPage,
    ]);
    final filter = ValueNotifier<SubscriptionChannelFilter?>(null);
    addTearDown(filter.dispose);
    final cubit = ItemListCubit<Video>(
        ItemListState(itemList: SubscriptionVideoList(channelFilter: filter)));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(fakeService.feedPages, [1]);

    final filtered = cubit.stream.firstWhere((state) =>
        !state.loading &&
        state.items.any((video) => video.videoId == 'matching'));
    filter.value = (channelIds: {'UC456'}, exclude: false);
    expect(
        (await filtered.timeout(const Duration(seconds: 2)))
            .items
            .single
            .videoId,
        'matching');
    expect(fakeService.feedPages, [1, 2, 3]);

    filter.value = null;
    expect(cubit.state.items, hasLength(101));
    expect(fakeService.feedPages, [1, 2, 3]);
  });

  test('automatic group paging has a bounded budget and remains actionable',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.addAll([
      for (var page = 1; page <= 4; page++) unmatchedPage(page),
      matchingPage,
    ]);
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: {'UC456'}, exclude: false));
    addTearDown(filter.dispose);
    final list = SubscriptionVideoList(channelFilter: filter);
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    final state = await cubit.stream
        .firstWhere((state) => !state.loading)
        .timeout(const Duration(seconds: 2));
    expect(state.items, isEmpty);
    expect(state.error, ItemListErrors.none);
    expect(fakeService.feedPages, [1, 2, 3, 4]);
    expect(list.getHasMore(), isTrue);

    await cubit.getMoreItems();
    expect(cubit.state.items.single.videoId, 'matching');
    expect(fakeService.feedPages, [1, 2, 3, 4, 5]);
    expect(list.getHasMore(), isFalse);
  });

  test('changing groups during a fetch reuses matches already cached',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.add(unmatchedPage(1));
    final filter = ValueNotifier<SubscriptionChannelFilter?>(null);
    addTearDown(filter.dispose);
    final cubit = ItemListCubit<Video>(
        ItemListState(itemList: SubscriptionVideoList(channelFilter: filter)));
    addTearDown(cubit.close);
    await cubit.stream.firstWhere((state) => !state.loading);
    expect(cubit.state.items, hasLength(50));

    final pending = _PendingResponse<UserFeed>();
    fakeService.pendingFeeds[playback.accountId] = pending;
    filter.value = (channelIds: {'UC456'}, exclude: false);
    await pending.started.future.timeout(const Duration(seconds: 2));
    final finished = cubit.stream.firstWhere((state) => !state.loading);
    filter.value = (channelIds: {'UC123'}, exclude: false);
    expect(cubit.state.items, hasLength(50));
    pending.response.complete(UserFeed([], [
      for (var i = 0; i < 50; i++)
        Video(videoId: 'other-$i', authorId: 'UC789'),
    ]));
    final state = await finished.timeout(const Duration(seconds: 2));
    expect(state.items, hasLength(50));
    expect(fakeService.feedPages, [1, 2]);
    filter.value = null;
    expect(cubit.state.items, hasLength(100));
  });

  test('retry keeps successful raw rows when an automatic next page fails',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.addAll([unmatchedPage(1), matchingPage]);
    fakeService.failFeedPages.add(2);
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: {'UC456'}, exclude: false));
    addTearDown(filter.dispose);
    final list = SubscriptionVideoList(channelFilter: filter);
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    final failed = await cubit.stream
        .firstWhere((state) => !state.loading)
        .timeout(const Duration(seconds: 2));
    expect(failed.items, isEmpty);
    expect(failed.error, ItemListErrors.couldNotFetchItems);
    expect(list.page, 1);
    expect(fakeService.feedPages, [1, 2]);

    await cubit.retryItems();
    expect(cubit.state.items.single.videoId, 'matching');
    expect(cubit.state.error, ItemListErrors.none);
    expect(fakeService.feedPages, [1, 2, 2]);
    filter.value = null;
    expect(cubit.state.items, hasLength(51));
    expect(cubit.state.items.any((video) => video.videoId == 'unmatched-1-0'),
        isTrue);
  });

  test('an empty include-group does not automatically scan account pages',
      () async {
    await signIntoPlayback();
    await db.deleteOfflineSubscription('UC123');
    fakeService.accountResponses.add(unmatchedPage(1));
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: <String>{}, exclude: false));
    addTearDown(filter.dispose);
    final list = SubscriptionVideoList(channelFilter: filter);
    final cubit = ItemListCubit<Video>(ItemListState(itemList: list));
    addTearDown(cubit.close);
    final state = await cubit.stream
        .firstWhere((state) => !state.loading)
        .timeout(const Duration(seconds: 2));
    expect(state.items, isEmpty);
    expect(state.error, ItemListErrors.none);
    expect(fakeService.feedPages, [1]);
    expect(list.getHasMore(), isTrue);
    filter.value = null;
    expect(cubit.state.items, hasLength(50));
  });

  test('automatic group paging stops on partial failure until explicit retry',
      () async {
    await signIntoPlayback();
    fakeService.failedChannel = 'UC123';
    fakeService.accountResponses.addAll([unmatchedPage(1), matchingPage]);
    final filter = ValueNotifier<SubscriptionChannelFilter?>(
        (channelIds: {'UC456'}, exclude: false));
    addTearDown(filter.dispose);
    final cubit = ItemListCubit<Video>(
        ItemListState(itemList: SubscriptionVideoList(channelFilter: filter)));
    addTearDown(cubit.close);
    final state = await cubit.stream
        .firstWhere((state) => !state.loading)
        .timeout(const Duration(seconds: 2));
    expect(state.items, isEmpty);
    expect(state.error, ItemListErrors.none);
    expect(fakeService.feedPages, [1]);

    fakeService.failedChannel = null;
    await cubit.getMoreItems();
    expect(cubit.state.items.single.videoId, 'matching');
    expect(fakeService.feedPages, [1, 2]);
    expect(fakeService.continuations, [null, null]);
  });

  test('failed refresh restores the cursors for the next pagination attempt',
      () async {
    await signIntoPlayback();
    fakeService.onlineCounts.addAll({1: 50, 2: 1});
    final list = SubscriptionVideoList();
    await list.getItems();
    fakeService.failNextChannel = true;
    fakeService.failNextFeed = true;
    await expectLater(list.refresh(), throwsStateError);
    await list.getMoreItems();
    expect(fakeService.feedPages, [1, 1, 2]);
    expect(fakeService.continuations, [null, null, 'next-page']);
  });
}
