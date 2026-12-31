import 'dart:async';
import 'dart:io';

import 'package:awesome_notifications/awesome_notifications_method_channel.dart';
import 'package:awesome_notifications/awesome_notifications_platform_interface.dart';
import 'package:clipious/channels/models/channel_sort_by.dart';
import 'package:clipious/channels/models/channel_videos.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/notifications/models/db/subscription_notifications.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/file_db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/workmanager.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';

class _NotificationService extends Service {
  UserFeed feed = UserFeed([], []);
  List<Video> channelVideos = const [];
  int playlistCount = 7;
  Future<void> Function()? beforeFeed;
  Future<void> Function()? beforeChannel;
  Future<void> Function()? beforePlaylist;
  final enriched = <bool>[];
  final requestedServers = <Server?>[];
  final requestedPlaylists = <String>[];
  final unavailablePlaylists = <String>{};

  @override
  Future<UserFeed> getUserFeed(
      {int? maxResults,
      int? page,
      bool saveLastSeen = true,
      bool enrichResults = true,
      Server? serverOverride,
      Future<void> Function(Server)? beforeRequest}) async {
    expect(saveLastSeen, isFalse);
    requestedServers.add(serverOverride);
    enriched.add(enrichResults);
    await beforeFeed?.call();
    return feed;
  }

  @override
  Future<VideosWithContinuation> getChannelVideos(
      String channelId, String? continuation,
      {bool saveLastSeen = true,
      bool enrichResults = true,
      Future<void> Function()? beforeRequest,
      Server? serverOverride,
      ChannelSortBy sortBy = ChannelSortBy.newest}) async {
    expect(saveLastSeen, isFalse);
    requestedServers.add(serverOverride);
    enriched.add(enrichResults);
    await beforeChannel?.call();
    return VideosWithContinuation(channelVideos, null);
  }

  @override
  Future<Playlist> getPublicPlaylists(String playlistId,
      {int? page,
      bool saveLastSeen = true,
      Server? serverOverride,
      bool enrichResults = false}) async {
    expect(saveLastSeen, isFalse);
    requestedServers.add(serverOverride);
    requestedPlaylists.add(playlistId);
    enriched.add(enrichResults);
    await beforePlaylist?.call();
    if (unavailablePlaylists.contains(playlistId)) {
      throw StateError('Playlist unavailable');
    }
    return Playlist(
        title: 'A playlist',
        playlistId: playlistId,
        author: 'Author',
        videoCount: playlistCount,
        videos: const [Video(videoId: 'latest')]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  const notifications = MethodChannel('awesome_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documentsDirectory;
  late _NotificationService notificationService;
  late AwesomeNotificationsPlatform originalNotifications;
  final sent = <Map<Object?, Object?>>[];
  final cancelled = <int>[];
  Completer<bool>? pendingNotification;

  setUp(() async {
    documentsDirectory =
        await Directory.systemTemp.createTemp('videre-notification-test-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documentsDirectory.path);
    originalNotifications = AwesomeNotificationsPlatform.instance;
    AwesomeNotificationsPlatform.instance = MethodChannelAwesomeNotifications();
    messenger.setMockMethodCallHandler(notifications, (call) async {
      if (call.method == 'cancelNotification') {
        cancelled.add(call.arguments as int);
        return true;
      }
      expect(call.method, 'createNewNotification');
      final arguments = call.arguments as Map<Object?, Object?>;
      sent.add(arguments['content']! as Map<Object?, Object?>);
      return pendingNotification?.future ?? true;
    });
    sent.clear();
    cancelled.clear();
    pendingNotification = null;
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(const Server(
        url: 'https://instance.example', inUse: true, authToken: 'test-token'));
    await fileDb.useServer(await db.getCurrentlySelectedServer());
    notificationService = _NotificationService();
    service = notificationService;
    await fileDb.setLocale('en');
  });

  tearDown(() async {
    AwesomeNotificationsPlatform.instance = originalNotifications;
    messenger.setMockMethodCallHandler(notifications, null);
    messenger.setMockMethodCallHandler(pathProvider, null);
    await db.close();
    await documentsDirectory.delete(recursive: true);
  });

  test('playlist additions report the positive number of new videos', () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));

    await checkForNewVideos();

    expect(sent, hasLength(1));
    expect(sent.single['body'], contains('2 new videos'));
    expect(sent.single['payload'], {
      'playlistId': 'playlist',
      'profileId': 'default',
      'accountId': 'https://instance.example',
    });
  });

  test('bell checks skip display-only title and thumbnail requests', () async {
    await fileDb.setSubscriptionNotifications(true);
    await fileDb.upsertChannelNotification(
        ChannelNotification('channel', 'Channel', 'old', 123));
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 7, 123, 'A playlist'));
    await checkForNewVideos();
    expect(notificationService.enriched, [false, false, false]);
  });

  test('a playlist visit during refresh suppresses the stale alert', () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    notificationService.beforePlaylist =
        () => fileDb.setPlaylistNotificationLastViewedVideo('playlist', 7);
    await checkForNewVideos();
    expect(sent, isEmpty);
  });

  test('removing a channel bell during refresh prevents publication', () async {
    final bell = ChannelNotification('channel', 'A channel', 'old', 123);
    await fileDb.upsertChannelNotification(bell);
    notificationService.channelVideos = const [Video(videoId: 'new')];
    notificationService.beforeChannel =
        () => fileDb.deleteChannelNotification(bell);
    await checkForNewVideos();
    expect(sent, isEmpty);
  });

  test('a disabled subscription bell ignores an in-flight feed', () async {
    await fileDb.setSubscriptionNotifications(true);
    await fileDb
        .setLastSubscriptionNotification(SubscriptionNotification('old', 123));
    notificationService.feed = UserFeed([], const [Video(videoId: 'new')]);
    notificationService.beforeFeed =
        () => fileDb.setSubscriptionNotifications(false);
    await checkForNewVideos();
    expect(sent, isEmpty);
  });

  test('an initial background feed cannot replace a later foreground visit',
      () async {
    await fileDb.setSubscriptionNotifications(true);
    notificationService.feed = UserFeed([], const [Video(videoId: 'earlier')]);
    notificationService.beforeFeed = () =>
        fileDb.setLastSubscriptionNotification(
            SubscriptionNotification('latest', 123));
    await checkForNewVideos();
    expect((await fileDb.getLastSubscriptionNotification())!.lastSeenVideoId,
        'latest');
    expect(sent, isEmpty);
  });

  test('overlapping subscription rows count one upload once', () async {
    await fileDb.setSubscriptionNotifications(true);
    await fileDb
        .setLastSubscriptionNotification(SubscriptionNotification('old', 123));
    notificationService.feed = UserFeed(const [Video(videoId: 'new')],
        const [Video(videoId: 'new'), Video(videoId: 'old')]);
    await checkForNewVideos();
    expect(sent.single['body'], contains('1 new video'));
  });

  test('channel overview acknowledges the bell by its ID', () async {
    const id = 'UC1234567890123456789012';
    await fileDb.upsertChannelNotification(
        ChannelNotification(id, 'Channel', 'old', 123));
    final client = MockClient((_) async => http.Response(
        '{"author":"Channel","authorId":"$id","authorUrl":"/channel/$id",'
        '"authorThumbnails":[],"subCount":0,"autoGenerated":false,'
        '"description":"","latestVideos":[{"videoId":"latest"}]}',
        200));
    addTearDown(client.close);

    await Service(httpClient: client).getChannel('/channel/$id');
    expect(
        (await fileDb.getChannelNotification(id))?.lastSeenVideoId, 'latest');
    notificationService.channelVideos = const [Video(videoId: 'latest')];
    await checkForNewVideos();
    expect(sent, isEmpty);
  });

  test('channel receipts update only matching IDs and their saved paths',
      () async {
    const id = 'UC1234567890123456789012';
    const other = 'UC2222222222222222222222';
    for (final key in [id, '/channel/$id', '/channel/$other']) {
      await fileDb.upsertChannelNotification(
          ChannelNotification(key, 'Channel', 'old', 123));
    }
    final client = MockClient((_) async => http.Response(
        '{"author":"Channel","authorId":"$id","authorUrl":"/channel/$other",'
        '"authorThumbnails":[],"subCount":0,"autoGenerated":false,'
        '"description":"","latestVideos":[{"videoId":"latest"}]}',
        200));
    addTearDown(client.close);
    final api = Service(httpClient: client);
    await api.getChannel(other);
    expect(
        (await fileDb.getAllChannelNotifications())
            .map((n) => n.lastSeenVideoId),
        everyElement('old'));
    await api.getChannel(id);
    expect({
      for (final n in await fileDb.getAllChannelNotifications())
        n.channelId: n.lastSeenVideoId
    }, {
      id: 'latest',
      '/channel/$id': 'latest',
      '/channel/$other': 'old'
    });
  });

  Service delayedPage(Future<void> Function() visit,
      {String body = '{"videos":[{"videoId":"earlier"}]}'}) {
    final client = MockClient((_) async {
      // The visit must fall after the request in the millisecond cursor clock.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await visit();
      return http.Response(body, 200);
    });
    addTearDown(client.close);
    return Service(httpClient: client);
  }

  test('a delayed channel page cannot mark a newer visit unread', () async {
    await fileDb.upsertChannelNotification(
        ChannelNotification('channel', 'Channel', 'old', 123));
    final api = delayedPage(
        () => fileDb.setChannelNotificationLastViewedVideo('channel', 'newer'));
    final page = await api.getChannelVideos('channel', null);
    expect(page.videos.single.videoId, 'earlier');
    expect((await fileDb.getChannelNotification('channel'))?.lastSeenVideoId,
        'newer');
  });

  test('a delayed playlist page cannot undo a newer read count', () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 2, 123, 'A playlist'));
    final api = delayedPage(
        () => fileDb.setPlaylistNotificationLastViewedVideo('playlist', 5),
        body: '{"playlistId":"playlist","title":"A playlist",'
            '"author":"Author","videoCount":4,"videos":[{"videoId":"first"}]}');
    final page = await api.getPublicPlaylists('playlist');
    expect(page.videoCount, 4);
    expect(
        (await fileDb.getPlaylistNotification('playlist'))?.lastVideoCount, 5);
  });

  test('a delayed subscription page cannot undo a newer visit', () async {
    final api = delayedPage(() => fileDb.setLastSubscriptionNotification(
        SubscriptionNotification(
            'newer', DateTime.now().millisecondsSinceEpoch)));
    final page = await api.getUserFeed();
    expect(page.videos!.single.videoId, 'earlier');
    expect((await fileDb.getLastSubscriptionNotification())?.lastSeenVideoId,
        'newer');
  });

  test('a failed subscriptions request does not starve playlist notifications',
      () async {
    await fileDb.setSubscriptionNotifications(true);
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    notificationService.beforeFeed =
        () async => throw StateError('Feed unavailable');

    await checkForNewVideos();

    expect(sent.single['payload'], containsPair('playlistId', 'playlist'));
    expect(await fileDb.getLastSubscriptionNotification(), isNull);
  });

  test('an unavailable playlist does not block the next followed playlist',
      () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('first', 5, 123, 'First playlist'));
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('next', 5, 123, 'Next playlist'));
    notificationService.unavailablePlaylists.add('first');

    await expectLater(checkForNewVideos(), throwsStateError);

    expect(notificationService.requestedPlaylists, ['first', 'next']);
    expect(sent.single['payload'], containsPair('playlistId', 'next'));
  });

  test('an unsupported saved language falls back to a supported app language',
      () async {
    await fileDb.setLocale('zz_ZZ');
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));

    await Intl.withLocale('en_US', checkForNewVideos);

    expect(sent.single['body'], contains('2 new videos'));
  });

  test('a saved language tag preserves its supported script', () async {
    await fileDb.setLocale('zh-Hant-TW');

    expect((await getLocalization(fileDb)).localeName, 'zh_Hant');
  });

  for (final count in [5, 3]) {
    test('playlist count $count does not report new videos after count 5',
        () async {
      await fileDb.upsertPlaylistNotification(
          PlaylistNotification('playlist', 5, 123, 'A playlist'));
      notificationService.playlistCount = count;

      await checkForNewVideos();

      expect(sent, isEmpty);
    });
  }

  test('playlist additions after a shrink use the smaller observed count',
      () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    notificationService.playlistCount = 2;
    await checkForNewVideos();
    expect(sent, isEmpty);
    notificationService.playlistCount = 3;
    await checkForNewVideos();
    expect(sent.single['body'], contains('1 new video'));
  });

  test('stale shrink cannot roll back a newer foreground playlist visit',
      () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    notificationService.playlistCount = 2;
    notificationService.beforePlaylist =
        () => fileDb.setPlaylistNotificationLastViewedVideo('playlist', 6);
    await checkForNewVideos();
    expect(sent, isEmpty);
    expect(
        (await fileDb.getPlaylistNotification('playlist'))!.lastVideoCount, 6);
  });

  test('an initially empty playlist reports its first video', () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 0, 123, 'A playlist'));
    notificationService.playlistCount = 1;

    await checkForNewVideos();

    expect(sent, hasLength(1));
    expect(sent.single['body'], contains('1 new video'));
  });

  for (final (sort, continuation) in [
    (ChannelSortBy.newest, 'page-two'),
    (ChannelSortBy.oldest, null),
    (ChannelSortBy.popular, null),
  ]) {
    test(
        'browsing channel ${sort.name} ${continuation ?? 'page-one'} keeps uploads read',
        () async {
      await fileDb.upsertChannelNotification(
          ChannelNotification('channel', 'A channel', 'previous', 123));
      notificationService.channelVideos = const [
        Video(videoId: 'latest'),
        Video(videoId: 'previous'),
      ];
      final client = MockClient((request) async {
        final query = request.url.queryParameters;
        final initialNewest = query['continuation'] == null &&
            query['sort_by'] == ChannelSortBy.newest.name;
        final id = initialNewest ? 'latest' : 'older';
        return http.Response('{"videos":[{"videoId":"$id"}]}', 200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);

      await api.getChannelVideos('channel', null);
      await checkForNewVideos();
      expect(sent, isEmpty, reason: 'Opening the newest page acknowledged it');
      final older =
          await api.getChannelVideos('channel', continuation, sortBy: sort);
      expect(older.videos.single.videoId, 'older');
      await checkForNewVideos();
      expect(sent, isEmpty, reason: 'The channel had no new uploads');
    });
  }

  test('an initially empty followed channel reports its first upload',
      () async {
    await fileDb.upsertChannelNotification(
        ChannelNotification('channel', 'A channel', '', 123));
    await checkForNewVideos();
    expect(sent, isEmpty);
    notificationService.channelVideos = const [Video(videoId: 'first-upload')];
    await checkForNewVideos();

    expect(sent.single['body'], contains('1 new video'));
    expect(
        sent.single['payload'], containsPair('lastSeenVideo', 'first-upload'));
  });

  test('a new account seeds followed item cursors before reporting additions',
      () async {
    final original = await db.getCurrentlySelectedServer();
    await fileDb.upsertChannelNotification(
        ChannelNotification('channel', 'A channel', 'older', 123));
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    final next = original.copyWith(id: 'second-account', authToken: 'second');
    await db.upsertServer(next);
    await db.useServer(next);
    await fileDb.useServer(next);
    notificationService.channelVideos = const [Video(videoId: 'latest')];

    await checkForNewVideos();

    expect(sent, isEmpty);
    expect((await fileDb.getChannelNotification('channel'))!.lastSeenVideoId,
        'latest');
    expect(
        (await fileDb.getPlaylistNotification('playlist'))!.lastVideoCount, 7);
    expect(
        (await fileDb.forAccount(original).getChannelNotification('channel'))!
            .lastSeenVideoId,
        'older');

    notificationService.channelVideos = const [
      Video(videoId: 'new-upload'),
      Video(videoId: 'latest'),
    ];
    notificationService.playlistCount = 8;
    await checkForNewVideos();
    expect(sent.map((entry) => entry['body']),
        everyElement(contains('1 new video')));
    expect(sent, hasLength(2));
  });

  test('a late baseline cannot overwrite a foreground playlist cursor',
      () async {
    final original = await db.getCurrentlySelectedServer();
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    final next = original.copyWith(id: 'second-account', authToken: 'second');
    await db.upsertServer(next);
    await db.useServer(next);
    await fileDb.useServer(next);
    final started = Completer<void>();
    final release = Completer<void>();
    notificationService.beforePlaylist = () {
      started.complete();
      return release.future;
    };

    final checking = checkForNewVideos();
    await started.future;
    await fileDb.setPlaylistNotificationLastViewedVideo('playlist', 9);
    release.complete();
    await checking;

    expect(sent, isEmpty);
    expect(
        (await fileDb.getPlaylistNotification('playlist'))!.lastVideoCount, 9);
  });

  test(
      'first subscription check records newest video without reporting old ones',
      () async {
    await fileDb.setSubscriptionNotifications(true);
    notificationService.feed = UserFeed([], const [
      Video(videoId: 'newest'),
      Video(videoId: 'older'),
      Video(videoId: 'oldest'),
    ]);

    await checkForNewVideos();

    expect((await fileDb.getLastSubscriptionNotification())!.lastSeenVideoId,
        'newest');
    expect(sent, isEmpty);

    await checkForNewVideos();
    expect(sent, isEmpty);

    notificationService.feed = UserFeed([], const [
      Video(videoId: 'new-upload'),
      Video(videoId: 'newest'),
      Video(videoId: 'older'),
    ]);
    await checkForNewVideos();

    expect(sent, hasLength(1));
    expect(sent.single['body'], contains('1 new video'));
    expect(sent.single['payload'], {
      'lastSeenVideo': 'new-upload',
      'profileId': 'default',
      'accountId': 'https://instance.example',
    });
  });

  test('session mirror refresh waits for the subscription pin to commit',
      () async {
    final owner = db.forProfile(db.profileId);
    final pin = fileDb.forProfile(owner.profileId);
    final commitStarted = Completer<void>();
    final allowCommit = Completer<void>();
    final changing = pin.setSubscriptionNotificationAccountId('other-account',
        commit: () async {
      commitStarted.complete();
      await allowCommit.future;
      await owner.saveSetting(
          SettingsValue(subscriptionAccountSetting, 'other-account'));
    });

    await commitStarted.future;
    final syncing = fileDb.syncWithDb();
    try {
      expect(owner.getSettings(subscriptionAccountSetting), isNull);
      expect(
          (await fileDb.getGenericSettings()).subscriptionNotificationAccountId,
          'other-account');
    } finally {
      allowCommit.complete();
      await Future.wait([changing, syncing]);
    }
    expect(
        (await fileDb.getGenericSettings()).subscriptionNotificationAccountId,
        'other-account');
  });

  test(
      'background skips playback subscription feed while another account is pinned',
      () async {
    final applicationDb = db;
    final playback = await applicationDb.getCurrentlySelectedServer();
    final settings = fileDb.forProfile(playback.profileId);
    await settings.setSubscriptionNotifications(true);
    await settings.setSubscriptionNotificationAccountId('other-account');
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    notificationService.feed =
        UserFeed([], const [Video(videoId: 'playback-subscription')]);

    db = FileDB();
    try {
      await checkForNewVideos();
      expect(notificationService.requestedServers, [playback]);
      expect(sent.single['channelKey'], 'playlist-notifications');
      expect(
          await settings.forAccount(playback).getLastSubscriptionNotification(),
          isNull);

      await settings.setSubscriptionNotificationAccountId(null);
      notificationService.requestedServers.clear();
      await checkForNewVideos();
      expect(notificationService.requestedServers, [playback, playback]);
      expect(
          (await settings
                  .forAccount(playback)
                  .getLastSubscriptionNotification())
              ?.lastSeenVideoId,
          'playback-subscription');
    } finally {
      db = applicationDb;
    }
  });

  test('background subscription retry stops when a different source is pinned',
      () async {
    final applicationDb = db;
    final playback = await applicationDb.getCurrentlySelectedServer();
    final settings = fileDb.forProfile(playback.profileId);
    await settings.setSubscriptionNotifications(true);
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response('', 429, headers: {'retry-after': '1'});
    });
    addTearDown(client.close);
    service = Service(
        httpClient: client,
        wait: (_) => settings.setSubscriptionNotificationAccountId('other'));
    db = FileDB();
    try {
      await checkForNewVideos();
      expect(requests.single.url.path, '/api/v1/auth/feed');
      expect(
          await settings.forAccount(playback).getLastSubscriptionNotification(),
          isNull);
      expect(sent, isEmpty);
    } finally {
      db = applicationDb;
    }
  });

  test(
      'a delayed subscription response cannot initialize another account cursor',
      () async {
    await fileDb.setSubscriptionNotifications(true);
    final original = await db.getCurrentlySelectedServer();
    final started = Completer<void>();
    final release = Completer<void>();
    notificationService.feed =
        UserFeed([], const [Video(videoId: 'original-private-video')]);
    notificationService.beforeFeed = () {
      started.complete();
      return release.future;
    };

    final checking = checkForNewVideos();
    await started.future;
    final next = original.copyWith(id: 'second-account', authToken: 'second');
    await db.upsertServer(next);
    await db.useServer(next);
    await fileDb.useServer(next);
    release.complete();
    await checking;

    expect(notificationService.requestedServers, [original]);
    expect(sent, isEmpty);
    expect(await fileDb.forAccount(original).getLastSubscriptionNotification(),
        isNull);
    expect(await fileDb.forAccount(next).getLastSubscriptionNotification(),
        isNull);
  });

  test('a delayed playlist response cannot notify after a person switch',
      () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'Private playlist'));
    final original = await db.getCurrentlySelectedServer();
    final started = Completer<void>();
    final release = Completer<void>();
    notificationService.beforePlaylist = () {
      started.complete();
      return release.future;
    };

    final checking = checkForNewVideos();
    await started.future;
    final person = await db.createProfile('Another person');
    await db.useProfile(person.id);
    final next = original.copyWith(
        profileId: person.id, id: 'another-account', authToken: 'another');
    await db.upsertServer(next);
    await db.useServer(next);
    await fileDb.useProfile(person.id);
    await fileDb.useServer(next);
    release.complete();
    await checking;

    expect(notificationService.requestedServers, [original]);
    expect(sent, isEmpty);
    expect(await fileDb.getAllPlaylistNotifications(), isEmpty);
    expect(
        (await fileDb.forAccount(original).getAllPlaylistNotifications())
            .single
            .lastVideoCount,
        5);
  });

  for (final changeGateway in [false, true]) {
    test(
        'account security changes invalidate pending notifications '
        '(gateway: $changeGateway)', () async {
      await fileDb.upsertPlaylistNotification(
          PlaylistNotification('playlist', 5, 123, 'A playlist'));
      final original = await db.getCurrentlySelectedServer();
      final started = Completer<void>();
      final release = Completer<void>();
      notificationService.beforePlaylist = () {
        started.complete();
        return release.future;
      };

      final checking = checkForNewVideos();
      await started.future;
      await db.upsertServer(changeGateway
          ? original.copyWith(gatewayEnabled: !original.gatewayEnabled)
          : original.copyWith(authToken: 'refreshed'));
      release.complete();
      await checking;

      expect(sent, isEmpty);
      expect(notificationService.requestedServers, [original]);
    });
  }

  test('notification IDs are stable and separate accounts on the same server',
      () async {
    final original = await db.getCurrentlySelectedServer();
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    await checkForNewVideos();
    await checkForNewVideos();
    expect(sent, hasLength(2));
    expect(sent[0]['id'], sent[1]['id']);

    final next = original.copyWith(id: 'second-account', authToken: 'second');
    await db.upsertServer(next);
    await db.useServer(next);
    await fileDb.useServer(next);
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    await checkForNewVideos();

    expect(sent, hasLength(3));
    expect(sent[2]['id'], isNot(sent[0]['id']));
    expect((sent[2]['payload'] as Map)['accountId'], 'second-account');
  });

  test('notification check waits for native notification creation', () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    pendingNotification = Completer<bool>();
    var completed = false;

    final check = checkForNewVideos().then((_) => completed = true);
    for (var attempt = 0; sent.isEmpty && attempt < 100; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(sent, hasLength(1));
    expect(completed, isFalse);

    pendingNotification!.complete(true);
    await check;
    expect(completed, isTrue);
  });

  test('stopping a desktop schedule during a request suppresses its alert',
      () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'A playlist'));
    var active = true;
    notificationService.beforePlaylist = () async {
      active = false;
    };

    await checkForNewVideos(isActive: () => active);

    expect(active, isFalse);
    expect(sent, isEmpty);
  });

  test('native publication after a playlist bell is removed is withdrawn',
      () async {
    final bell = PlaylistNotification('playlist', 5, 123, 'A playlist');
    await fileDb.upsertPlaylistNotification(bell);
    pendingNotification = Completer<bool>();
    final checking = checkForNewVideos();
    for (var attempt = 0; sent.isEmpty && attempt < 100; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(sent, hasLength(1));
    await fileDb.deletePlaylistNotification(bell);
    pendingNotification!.complete(true);
    await checking;
    expect(cancelled, [sent.single['id']]);
  });

  test('native publication finishing after a profile switch is withdrawn',
      () async {
    await fileDb.upsertPlaylistNotification(
        PlaylistNotification('playlist', 5, 123, 'Private playlist'));
    pendingNotification = Completer<bool>();
    final checking = checkForNewVideos();
    for (var attempt = 0; sent.isEmpty && attempt < 100; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(sent, hasLength(1));
    final person = await db.createProfile('Another person');
    await db.useProfile(person.id);
    pendingNotification!.complete(true);
    await checking;

    expect(cancelled, [sent.single['id']]);
  });
}
