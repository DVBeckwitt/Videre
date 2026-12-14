import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/recommendations/recommendation_models.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/recommendations/subscription_recommendations.dart';
import 'package:clipious/recommendations/subscription_revision.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

final first = 'UC${'a' * 22}';
final second = 'UC${'b' * 22}';

class _Api extends Service {
  final fetched = <String?>[];
  final subscriptions = <String>[];
  final uploadAccounts = <String>[];
  Map<String?, List<Video>> uploads = {};
  final uploadErrors = <String?, InvidiousServiceError>{};
  Future<void> Function(String?)? beforeUploadsReturn;
  List<Subscription> follows = [];
  InvidiousServiceError? failure;
  Future<List<Subscription>> Function()? readRoster;
  int? rawCount;
  bool Function()? allowReuse;

  @override
  Future<({List<Subscription> follows, int rawCount})> getAccountFollows(
      {required Server server,
      void Function(bool Function(), Duration?)? onCachePolicy,
      required Future<void> Function() beforeRequest}) async {
    await beforeRequest();
    subscriptions.add(server.accountId);
    if (failure case final error?) throw error;
    final rows = await readRoster?.call() ?? follows;
    if (allowReuse case final policy?) onCachePolicy?.call(policy, null);
    return (follows: rows, rawCount: rawCount ?? rows.length);
  }

  @override
  Future<List<Video>> getVideoRecommendationCandidates(
      {required Server server,
      required Future<void> Function() beforeRequest,
      String? query,
      String? channelId,
      int page = 1}) async {
    await beforeRequest();
    fetched.add(channelId);
    uploadAccounts.add(server.accountId);
    await beforeUploadsReturn?.call(channelId);
    if (uploadErrors[channelId] case final error?) throw error;
    return uploads[channelId] ?? [];
  }
}

class _HeldCache extends Fake implements IDbClient {
  final writeAllowed = Completer<void>();
  SettingsValue? row;
  bool deleted = false;

  @override
  String get profileId => 'held-cache-profile';

  @override
  Future<void> upsertServer(Server server) => throw UnimplementedError();

  @override
  Future<void> insertLogs(AppLog log) => throw UnimplementedError();

  @override
  Future<void> saveSetting(SettingsValue setting) async {
    await writeAllowed.future;
    row = setting;
  }

  @override
  Future<void> deleteSetting(String name) async {
    deleted = true;
    row = null;
  }
}

class _VerifiedCatalog extends MusicCatalogService {
  final examined = <String>[];

  @override
  Future<List<MusicTrack>> getSubscriptionSongs(Iterable<Video> uploads,
      {required Server expectedServer, bool Function()? isCurrent}) async {
    examined.addAll(uploads.map((video) => video.videoId));
    return [
      MusicTrack(
          videoId: 'recording01',
          title: 'Music',
          uploaderChannelId: first,
          artists: const ['Crimson Trio']),
      MusicTrack(
          videoId: 'recording02',
          title: 'Wrong uploader',
          uploaderChannelId: first),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Api api;
  late Server server;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    server = const Server(
        url: 'https://instance.example', inUse: true, id: 'owner-a');
    await db.upsertServer(server);
    api = _Api();
  });

  tearDown(() => db.close());

  test(
      'music previews include only verified subscribed music creators and credits',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Jazz Label'));
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: second, channelName: 'Coding Lessons'));
    api.uploads[first] = [
      Video(videoId: 'recording01', title: 'Live', authorId: first)
    ];
    api.uploads[second] = [
      Video(
          videoId: 'recording02',
          title: 'Coding',
          authorId: second,
          keywords: ['Flutter'])
    ];
    final source = SubscriptionRecommendationSource(db,
        api: api, catalog: _VerifiedCatalog());
    expect(await source.suggestMusicInterests(isCurrent: () => true),
        ['Crimson Trio', 'Jazz Label']);
  });

  test(
      'suggests real topics from followed uploads, with local names as fallback',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Night Sky'));
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: second, channelName: '星空探索'));
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    api.follows = [Subscription('Night Sky', first)];
    api.uploads[null] = [
      Video(
          videoId: 'recording01',
          authorId: first,
          title: 'The Saturn rings',
          keywords: ['Deep Sky', 'deep sky']),
      Video(
          videoId: 'recording02',
          authorId: first,
          title: 'The Saturn moons',
          genre: 'Science',
          keywords: ['Deep Sky']),
      Video(
          videoId: 'recording03',
          authorId: 'unknown',
          title: 'Unrelated',
          keywords: ['Unrelated']),
      Video(
          videoId: 'recording04',
          authorId: first,
          title: 'Hidden',
          keywords: ['Private lesson'],
          isListed: false),
    ];
    final source = SubscriptionRecommendationSource(db, api: api);
    expect(await source.suggestVideoInterests(isCurrent: () => true),
        ['Deep Sky', 'Saturn', 'Science', 'Night Sky', '星空探索']);
    expect(api.subscriptions, [server.accountId]);
    expect(api.fetched, [null, second]);
  });

  test(
      'suggestion failures distinguish empty subscriptions from unavailable data',
      () async {
    final source = SubscriptionRecommendationSource(db, api: api);
    expect(await source.suggestVideoInterests(isCurrent: () => true), isEmpty);

    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    api.failure = InvidiousServiceError('Unavailable', statusCode: 401);
    await expectLater(source.suggestVideoInterests(isCurrent: () => true),
        throwsA(isA<InvidiousServiceError>()));

    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Woodworking'));
    expect(await source.suggestVideoInterests(isCurrent: () => true),
        ['Woodworking']);
  });

  test('a cancelled subscription preview discards already loaded local names',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Local channel'));
    var current = true;
    api.beforeUploadsReturn = (_) async => current = false;
    await expectLater(
        SubscriptionRecommendationSource(db, api: api)
            .suggestVideoInterests(isCurrent: () => current),
        throwsA(isA<Exception>()));
  });

  test('blocked creators and dismissed videos do not supply proposed interests',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First creator'));
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: second, channelName: 'Second creator'));
    api.uploads[first] = [
      Video(
          videoId: 'recording01',
          title: 'Hidden',
          authorId: first,
          keywords: ['Hidden topic']),
    ];
    api.uploads[second] = [
      Video(
          videoId: 'recording02',
          title: 'Dismissed',
          authorId: second,
          keywords: ['Dismissed topic']),
      Video(
          videoId: 'recording03',
          title: 'Visible',
          authorId: second,
          keywords: ['Visible topic']),
    ];
    await db.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.video),
        RecommendationSnapshot(
            blockedCreators: {first},
            blockedIds: const {'recording02'}).encode()));
    await db.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.music),
        RecommendationSnapshot(blockedCreators: {'uploader:$first'}).encode()));
    final source = SubscriptionRecommendationSource(db,
        api: api, catalog: _VerifiedCatalog());
    expect(await source.suggestVideoInterests(isCurrent: () => true),
        ['Visible topic', 'Second creator']);
    expect(await source.suggestMusicInterests(isCurrent: () => true), isEmpty);
  });

  test('follow invalidation drains a previously admitted cache write',
      () async {
    final store = _HeldCache();
    final revision = recommendationSubscriptionRevision.value;
    final writing = writeSubscriptionRecommendationCache(store, 'old follows');
    final invalidating = invalidateStoredSubscriptionRecommendations(store);
    expect(recommendationSubscriptionRevision.value, revision + 1);
    expect(store.deleted, isFalse);
    store.writeAllowed.complete();
    await Future.wait([writing, invalidating]);
    expect(store.deleted, isTrue);
    expect(store.row, isNull);
  });

  test('a broken signed-in follow request leaves local seeds usable', () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First'));
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    final source = SubscriptionRecommendationSource(db, api: api);
    for (final status in [400, 401, 429]) {
      api.failure = InvidiousServiceError('Unavailable', statusCode: status);
      final batches = await source
          .warm(server: server, isCurrent: () => true, forceRefresh: true)
          .toList();
      expect(batches.single.channels, {first: 'First'});
      expect(batches.single.videos, isEmpty);
    }
    expect(api.fetched, isEmpty);
  });

  test('an existing local follow seeds before uploads and unfollow removes it',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First'));
    api.uploads[first] = [
      Video(videoId: 'recording01', title: 'Followed', authorId: first)
    ];
    final source = SubscriptionRecommendationSource(db, api: api);
    final batches =
        await source.warm(server: server, isCurrent: () => true).toList();
    expect(batches.first.channels, {first: 'First'});
    expect(batches.first.videos, isEmpty);
    expect(batches.last.videos.single.videoId, 'recording01');
    expect(api.fetched, [first]);
    await db.deleteOfflineSubscription(first);
    expect(
        await source
            .warm(server: server, isCurrent: () => true, forceRefresh: true)
            .toList(),
        isEmpty);
    expect(api.fetched, [first]);
  });

  test('cached signed-in follows never cross account or credential changes',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    api.follows = [Subscription('First', first)];
    final source = SubscriptionRecommendationSource(db, api: api);
    final firstLaunch =
        await source.warm(server: server, isCurrent: () => true).toList();
    expect(firstLaunch.first.channels, {first: 'First'});
    expect(api.subscriptions, ['owner-a']);
    final restart = SubscriptionRecommendationSource(db, api: api);
    expect(
        (await restart.warm(server: server, isCurrent: () => true).first)
            .channels,
        {first: 'First'});
    expect(api.subscriptions, ['owner-a']);
    await SubscriptionRecommendationSource.duringAccountChange(db, () async {
      expect(await source.warm(server: server, isCurrent: () => true).toList(),
          isEmpty);
      await db.upsertServer(server.copyWith(inUse: false));
      server = server.copyWith(id: 'owner-b', sidCookie: 'fixture-b');
      await db.upsertServer(server);
      await db.useServer(server);
    });
    api.follows = [Subscription('Second', second)];
    expect(
        (await restart.warm(server: server, isCurrent: () => true).first)
            .channels,
        {second: 'Second'});
    expect(api.subscriptions, ['owner-a', 'owner-b']);
    final other = await db.createProfile('Other person');
    await db.useProfile(other.id);
    expect(await restart.warm(server: server, isCurrent: () => true).toList(),
        isEmpty);
  });

  test('membership waits for the selected account before admitting exclusions',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Local'));
    const account = Server(
        id: 'subscriptions',
        url: 'https://subscriptions.example',
        authToken: 'fixture');
    await db.upsertServer(account);
    await SubscriptionAccount.save(db, account.accountId);
    final reading = Completer<void>();
    final response = Completer<List<Subscription>>();
    api.readRoster = () {
      reading.complete();
      return response.future;
    };
    final batches = <SubscriptionRecommendationBatch>[];
    final request = SubscriptionRecommendationSource(db, api: api)
        .warm(server: server, isCurrent: () => true, includeUploads: false)
        .forEach(batches.add);
    await reading.future.timeout(const Duration(seconds: 3));
    expect(batches, isEmpty);
    expect(api.subscriptions, [account.accountId]);
    response.complete([Subscription('Account follow', second)]);
    await request;
    expect(batches.single.channels, {first: 'Local', second: 'Account follow'});
    expect(batches.single.videos, isEmpty);
    expect(api.fetched, isEmpty);
  });

  test('retiring a pending membership request drops its result and cache write',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    final reading = Completer<void>();
    final response = Completer<List<Subscription>>();
    api.readRoster = () {
      reading.complete();
      return response.future;
    };
    var current = true;
    final source = SubscriptionRecommendationSource(db, api: api);
    final request = source
        .warm(server: server, isCurrent: () => current, includeUploads: false)
        .toList();
    await reading.future.timeout(const Duration(seconds: 3));
    current = false;
    response.complete([Subscription('Obsolete', first)]);
    expect(await request, isEmpty);
    expect(db.getSettings(subscriptionRecommendationCacheSetting), isNull);
    api.readRoster = null;
    api.follows = [Subscription('Current', second)];
    final fresh = await source
        .warm(server: server, isCurrent: () => true, includeUploads: false)
        .single;
    expect(fresh.channels, {second: 'Current'});
    expect(api.subscriptions, [server.accountId, server.accountId]);
    expect(api.fetched, isEmpty);
  });

  test(
      'partial, restricted and superseded rosters never become reusable signed-in membership',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    final source = SubscriptionRecommendationSource(db, api: api);
    Future<RecommendationMembership> read() async => (await source
            .warm(
                server: server,
                isCurrent: () => true,
                includeUploads: false,
                forceRefresh: true)
            .single)
        .membership;
    api.follows = [Subscription('Known', first)];
    api.rawCount = 2;
    final partial = await read();
    expect(partial.channels, {first: 'Known'});
    expect(partial.complete, isFalse);
    expect(partial.reusable(), isFalse);
    expect(db.getSettings(subscriptionRecommendationCacheSetting), isNull);
    api.rawCount = 1;
    var retain = false;
    api.allowReuse = () => retain;
    final restricted = await read();
    expect(restricted.complete, isTrue);
    expect(restricted.reusable(), isFalse);
    expect(db.getSettings(subscriptionRecommendationCacheSetting), isNull);
    retain = true;
    final live = await read();
    expect(live.reusable(), isTrue);
    retain = false;
    expect(live.reusable(), isFalse);
  });

  test('membership-only lookup retains expired follows after a failed refresh',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Local'));
    var now = DateTime.utc(2026, 12, 10);
    final source =
        SubscriptionRecommendationSource(db, api: api, clock: () => now);
    Future<Map<String, String>> membership() async => (await source
            .warm(server: server, isCurrent: () => true, includeUploads: false)
            .toList())
        .single
        .channels;
    api.follows = [Subscription('Remote', second)];
    expect(await membership(), {first: 'Local', second: 'Remote'});
    now = now.add(const Duration(hours: 1));
    api.failure = InvidiousServiceError('Unavailable', statusCode: 503);
    expect(await membership(), {first: 'Local', second: 'Remote'});
    api.failure = null;
    api.follows = [];
    expect(await membership(), {first: 'Local'});
    expect(api.fetched, isEmpty);
  });

  test('membership-only lookup refreshes a legacy ranking sample first',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    final now = DateTime.utc(2026, 12, 10);
    final known = {
      for (var i = 0; i < 200; i++)
        'UC${i.toString().padLeft(22, '0')}': 'Known follow $i',
    };
    await db.saveSetting(SettingsValue(
        subscriptionRecommendationCacheSetting,
        jsonEncode({
          'account': server.accountId,
          'origin': server.url,
          'at': now.millisecondsSinceEpoch,
          'channels': known,
        })));
    final source =
        SubscriptionRecommendationSource(db, api: api, clock: () => now);
    Future<Map<String, String>> membership() async => (await source
            .warm(server: server, isCurrent: () => true, includeUploads: false)
            .toList())
        .single
        .channels;
    api.failure = InvidiousServiceError('Unavailable', statusCode: 503);
    expect(await membership(), known);
    expect(api.subscriptions, [server.accountId]);
    api.failure = null;
    api.follows = [Subscription('Current follow', first)];
    expect(await membership(), {first: 'Current follow'});
    expect(api.subscriptions, [server.accountId, server.accountId]);
    expect(api.fetched, isEmpty);
  });

  test('Music refresh preserves all follows for offline For You membership',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    var now = DateTime.utc(2026, 12, 10);
    final catalog = _VerifiedCatalog();
    final source = SubscriptionRecommendationSource(db,
        api: api, catalog: catalog, clock: () => now);
    Future<Map<String, String>> membership() async => (await source
            .warm(server: server, isCurrent: () => true, includeUploads: false)
            .single)
        .channels;
    api.follows = [
      Subscription('First', first),
      for (var i = 1; i < 200; i++)
        Subscription('Follow $i', 'UC${i.toString().padLeft(22, '0')}'),
      Subscription('Beyond the enrichment limit', second),
    ];
    expect((await membership())[second], 'Beyond the enrichment limit');

    now = now.add(const Duration(minutes: 6));
    api.follows.last.author = 'Renamed';
    api.uploads[null] = [
      Video(videoId: 'recording01', title: 'Music', authorId: first),
      Video(videoId: 'recording02', title: 'Music', authorId: second),
    ];
    await source
        .warm(server: server, isCurrent: () => true, music: true)
        .drain();
    expect(catalog.examined, ['recording01']);
    expect(api.fetched, [null]);

    now = now.add(const Duration(minutes: 6));
    api.failure = InvidiousServiceError('Unavailable', statusCode: 503);
    final offline = await membership();
    expect(offline[second], 'Renamed');
    expect(offline, hasLength(201));
    expect(api.subscriptions, hasLength(3));
  });

  test('an oversized live membership preserves the last readable cache',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    var now = DateTime.utc(2026, 12, 10);
    final source =
        SubscriptionRecommendationSource(db, api: api, clock: () => now);
    Future<Map<String, String>> membership() async => (await source
            .warm(server: server, isCurrent: () => true, includeUploads: false)
            .single)
        .channels;
    api.follows = [Subscription('Known', first)];
    expect(await membership(), {first: 'Known'});

    now = now.add(const Duration(minutes: 6));
    api.follows.addAll([
      for (var i = 0; i < 1000; i++)
        Subscription('x' * 150, 'UC${i.toString().padLeft(22, '0')}'),
    ]);
    expect(await membership(), hasLength(1001));
    api.failure = InvidiousServiceError('Unavailable', statusCode: 503);
    expect(await membership(), {first: 'Known'});
    expect(api.subscriptions, hasLength(3));
  });

  test('uses the pinned account for the feed and playback for local follows',
      () async {
    const subscription = Server(
        id: 'subscription',
        url: 'https://subscriptions.example',
        authToken: 'fixture');
    await db.upsertServer(subscription);
    await SubscriptionAccount.save(db, subscription.accountId);
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First'));
    api.follows = [Subscription('Second', second)];
    api.uploads[first] = [
      Video(videoId: 'recording01', title: 'Local follow', authorId: first),
    ];
    api.uploads[null] = [
      Video(videoId: 'recording02', title: 'Account follow', authorId: second),
    ];
    final source = SubscriptionRecommendationSource(db, api: api);

    final batches =
        await source.warm(server: server, isCurrent: () => true).toList();
    expect(api.subscriptions, [subscription.accountId]);
    expect(api.uploadAccounts, [subscription.accountId, server.accountId]);
    expect(batches.last.videos.map((video) => video.videoId),
        ['recording02', 'recording01']);
  });

  test('Music can verify a local follow when the account feed returns 503',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First'));
    api.follows = [Subscription('Second', second)];
    api.uploadErrors[null] =
        InvidiousServiceError('Account feed unavailable', statusCode: 503);
    api.uploads[first] = [
      Video(
          videoId: 'recording01',
          title: 'Public upload',
          authorId: first,
          isListed: true)
    ];
    final catalog = _VerifiedCatalog();
    final batches =
        await SubscriptionRecommendationSource(db, api: api, catalog: catalog)
            .warm(server: server, isCurrent: () => true, music: true)
            .toList();
    expect(api.fetched, [null, first]);
    expect(catalog.examined, ['recording01']);
    expect(batches.last.music.single.videoId, 'recording01');
  });

  test('a failed supplemental channel keeps verified account Music available',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: second, channelName: 'Second'));
    api.follows = [Subscription('First', first)];
    api.uploads[null] = [
      Video(videoId: 'recording01', title: 'Account upload', authorId: first)
    ];
    api.uploadErrors[second] =
        InvidiousServiceError('Channel unavailable', statusCode: 503);
    final catalog = _VerifiedCatalog();
    final batches =
        await SubscriptionRecommendationSource(db, api: api, catalog: catalog)
            .warm(server: server, isCurrent: () => true, music: true)
            .toList();
    expect(api.fetched, [null, second]);
    expect(catalog.examined, ['recording01']);
    expect(batches.last.music.single.videoId, 'recording01');
  });

  test(
      'an account feed cooldown prevents extra Music requests to the same origin',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First'));
    api.follows = [Subscription('Second', second)];
    api.uploadErrors[null] = InvidiousServiceError('Account feed throttled',
        statusCode: 503, retryAfter: const Duration(minutes: 1));
    final catalog = _VerifiedCatalog();
    final batches = await SubscriptionRecommendationSource(db,
            api: api, catalog: catalog)
        .warm(server: server, isCurrent: () => true, music: true, localMusic: [
      MusicTrack(
          videoId: 'recording01',
          title: 'Existing song',
          uploaderChannelId: first)
    ]).toList();
    expect(api.fetched, [null]);
    expect(catalog.examined, isEmpty);
    expect(batches.single.channels, {first: 'First'});
  });

  test(
      'Music verifies only proven public account uploads on another playback instance',
      () async {
    const account = Server(
        id: 'separate', url: 'https://account.example', authToken: 'fixture');
    await db.upsertServer(account);
    await SubscriptionAccount.save(db, account.accountId);
    api.follows = [Subscription('First', first)];
    api.uploads[null] = [
      Video(
          videoId: 'recording01',
          title: 'Public',
          authorId: first,
          isListed: true),
      Video(
          videoId: 'recording02',
          title: 'Private',
          authorId: first,
          isListed: false),
      Video(videoId: 'recording03', title: 'Unknown', authorId: first),
    ];
    final catalog = _VerifiedCatalog();
    await SubscriptionRecommendationSource(db, api: api, catalog: catalog)
        .warm(server: server, isCurrent: () => true, music: true)
        .drain();
    expect(api.uploadAccounts, [account.accountId]);
    expect(catalog.examined, ['recording01']);
  });

  test('leaving Music during a delayed feed failure discards pending work',
      () async {
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'Local'));
    api.follows = [Subscription('Remote', second)];
    api.uploadErrors[null] =
        InvidiousServiceError('Feed unavailable', statusCode: 503);
    final feedStarted = Completer<void>();
    final release = Completer<void>();
    api.beforeUploadsReturn = (id) async {
      if (id == null) {
        feedStarted.complete();
        await release.future;
      }
    };
    final catalog = _VerifiedCatalog();
    var current = true;
    final request =
        SubscriptionRecommendationSource(db, api: api, catalog: catalog)
            .warm(server: server, isCurrent: () => current, music: true)
            .toList();
    await feedStarted.future;
    current = false;
    release.complete();
    expect(await request, isEmpty);
    expect(api.fetched, [null]);
    expect(catalog.examined, isEmpty);
  });

  test('Music receives only verified recordings from their followed uploader',
      () async {
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: first, channelName: 'First'));
    await db.addOfflineSubscription(
        OfflineSubscription(channelId: second, channelName: 'Second'));
    api.uploads[first] = [
      Video(videoId: 'recording01', title: 'Music', authorId: first)
    ];
    api.uploads[second] = [
      Video(videoId: 'recording02', title: 'Other', authorId: second)
    ];
    final catalog = _VerifiedCatalog();
    final source =
        SubscriptionRecommendationSource(db, api: api, catalog: catalog);
    final batch = await source
        .warm(server: server, isCurrent: () => true, music: true)
        .single;
    expect(catalog.examined, unorderedEquals(['recording01', 'recording02']));
    expect(batch.channels, {first: 'First'});
    expect(batch.music.single.videoId, 'recording01');
    expect(batch.videos, isEmpty);
    expect(
        await source
            .warm(server: server, isCurrent: () => false, music: true)
            .toList(),
        isEmpty);
  });

  test('non-music local follows do not crowd out signed-in Music follows',
      () async {
    for (var index = 0; index < 200; index++) {
      await db.addOfflineSubscription(OfflineSubscription(
          channelId: 'UC${index.toString().padLeft(22, '0')}',
          channelName: 'Video creator $index'));
    }
    server = server.copyWith(sidCookie: 'fixture-a');
    await db.upsertServer(server);
    api.follows = [Subscription('First', first)];
    api.uploads[null] = [
      Video(videoId: 'recording01', title: 'Music', authorId: first)
    ];
    final catalog = _VerifiedCatalog();
    final source =
        SubscriptionRecommendationSource(db, api: api, catalog: catalog);

    final batch = await source
        .warm(server: server, isCurrent: () => true, music: true)
        .single;
    expect(catalog.examined, ['recording01']);
    expect(batch.channels, {first: 'First'});
    expect(batch.music.single.videoId, 'recording01');
  });
}
