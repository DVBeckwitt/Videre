import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/recommendations/subscription_recommendations.dart';
import 'package:clipious/recommendations/subscription_revision.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/subscription_management/services/account_feed_fallback.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const account =
      Server(url: 'https://instance.example', authToken: 'test', inUse: true);
  const channel = 'UCabcdefghijklmnopqrstuv';
  const fallbackVideo = 'abcdefghijk';
  const feedVideo = 'lmnopqrstuv';
  late Directory directory;
  final requests = <http.Request>[];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('videre-feed-fallback-');
    messenger.setMockMethodCallHandler(storage, (_) async => directory.path);
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(account);
    await fileDb.useServer(account);
    requests.clear();
  });

  tearDown(() async {
    service = Service();
    await db.close();
    messenger.setMockMethodCallHandler(storage, null);
    await directory.delete(recursive: true);
  });

  Service apiWith(http.Response Function(http.Request) respond,
      {DateTime Function()? now}) {
    final client = MockClient((request) async {
      requests.add(request);
      return respond(request);
    });
    addTearDown(client.close);
    return Service(httpClient: client, now: now);
  }

  group('previously confirmed subscription membership during an outage', () {
    final primedAt = DateTime.utc(2026, 12, 13, 16, 46, 3);
    final subscriptionPath = '/api/v1/auth/subscriptions';
    final feedPath = '/api/v1/auth/feed';
    final uploadPath = '/api/v1/channels/$channel/videos';

    http.Response roster({Map<String, String>? headers}) => http.Response(
        jsonEncode([
          {'authorId': channel, 'author': 'Recent follow'},
        ]),
        200,
        headers: headers ?? const {});

    Future<void> prime(
        {Map<String, String>? headers, bool manage = false}) async {
      final api = apiWith((request) {
        expect(request.url.path, subscriptionPath);
        expect(request.headers['authorization'], 'Bearer test');
        return roster(headers: headers);
      }, now: () => primedAt);
      final follows = manage
          ? await api.getSubscriptions()
          : (await api.getAccountFollows(
                  server: account, beforeRequest: () async {}))
              .follows;
      expect(follows.single.authorId, channel);
    }

    void restartDuringOutage(
        {http.Response? subscriptions,
        Duration elapsed = const Duration(minutes: 1)}) {
      requests.clear();
      service = apiWith((request) {
        if (request.url.path == feedPath) return http.Response('{}', 503);
        if (request.url.path == subscriptionPath) {
          return subscriptions ?? http.Response('{}', 503);
        }
        expect(request.url.path, uploadPath);
        expect(request.headers.containsKey('authorization'), isFalse);
        return http.Response(
            jsonEncode({
              'videos': [
                {
                  'videoId': fallbackVideo,
                  'title': 'Recovered upload',
                  'authorId': channel
                },
              ]
            }),
            200);
      }, now: () => primedAt.add(elapsed));
    }

    Future<void> expectRecovery({bool reusedFreshRoster = false}) async {
      final videos = await SubscriptionVideoList().getItems();
      expect(videos.map((video) => video.videoId), [fallbackVideo]);
      expect(requests.map((request) => request.url.path),
          [feedPath, if (!reusedFreshRoster) subscriptionPath, uploadPath]);
    }

    Future<void> expectFailure(int status) async {
      await expectLater(
          SubscriptionVideoList().getItems(),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', status)));
      expect(requests.map((request) => request.url.path),
          [feedPath, subscriptionPath]);
    }

    for (final manage in [false, true]) {
      test(
          'a fresh service uses a previous ${manage ? 'managed' : 'recommendation'} roster after both reads return 503',
          () async {
        await prime(manage: manage);
        restartDuringOutage();
        await expectRecovery();
      });
    }

    test(
        'an aggregate feed failure three seconds after a confirmed roster goes straight to the followed channels',
        () async {
      await prime(manage: true);
      restartDuringOutage(elapsed: const Duration(seconds: 3));
      await expectRecovery(reusedFreshRoster: true);
    });

    test(
        'successful startup session validation supplies membership during the subsequent outage',
        () async {
      final api = apiWith((request) {
        expect(request.url.path, subscriptionPath);
        expect(request.headers['authorization'], 'Bearer test');
        return roster();
      }, now: () => primedAt);
      await api.validateCurrentSessionSafely();
      expect(requests.map((request) => request.url.path), [subscriptionPath]);
      restartDuringOutage();
      await expectRecovery();
    });

    for (final (status, startup) in [(503, false), (401, false), (401, true)]) {
      test(
          'an older concurrent HTTP $status preserves the newer successful lookup (startup=$startup)',
          () async {
        final started = Completer<void>();
        final release = Completer<void>();
        final client = MockClient((request) async {
          expect(request.url.path, subscriptionPath);
          if (!started.isCompleted) {
            started.complete();
            await release.future;
            return http.Response('{}', status);
          }
          return roster();
        });
        addTearDown(client.close);
        final api = Service(httpClient: client, now: () => primedAt);
        final failed = startup
            ? expectLater(api.validateCurrentSession(), completion(isFalse))
            : expectLater(
                api.getAccountFollows(
                    server: account, beforeRequest: () async {}),
                throwsA(isA<InvidiousServiceError>()));
        await started.future;
        try {
          expect((await api.getSubscriptions()).single.authorId, channel);
        } finally {
          release.complete();
        }
        await failed;
        expect(db.getAccount(account.accountId)?.authToken, account.authToken);
        restartDuringOutage();
        await expectRecovery();
      });
    }

    for (final manage in [true, false]) {
      test(
          'a rejected ${manage ? 'managed' : 'recommendation'} roster revokes the earlier membership during a later outage',
          () async {
        await prime();
        final api = apiWith((request) {
          expect(request.url.path, subscriptionPath);
          return http.Response('{"error":"Unauthorized"}', 401);
        }, now: () => primedAt.add(const Duration(seconds: 1)));
        await expectLater(
            manage
                ? api.getSubscriptions()
                : api.getAccountFollows(
                    server: account, beforeRequest: () async {}),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', 401)));
        restartDuringOutage(elapsed: const Duration(seconds: 3));
        await expectFailure(503);
      });
    }

    test(
        'warming For you can use a no-store response without retaining follows for the outage fallback',
        () async {
      await prime();
      final api = apiWith((request) {
        expect(request.url.path, subscriptionPath);
        return roster(headers: {'cache-control': 'no-store'});
      }, now: () => primedAt);
      final batch = await SubscriptionRecommendationSource(db,
              api: api, clock: () => primedAt)
          .warm(
              server: account,
              isCurrent: () => true,
              forceRefresh: true,
              includeUploads: false)
          .single;
      expect(batch.channels.keys, [channel]);
      restartDuringOutage();
      await expectFailure(503);
    });

    for (final (label, headers) in [
      ('max-age', {'cache-control': 'max-age=5'}),
      (
        'Expires',
        {
          'date': HttpDate.format(primedAt),
          'expires': HttpDate.format(primedAt.add(const Duration(seconds: 5)))
        }
      ),
    ]) {
      test('the effective $label applies inside the short roster reuse window',
          () async {
        await prime(headers: headers);
        restartDuringOutage(elapsed: const Duration(seconds: 3));
        await expectRecovery(reusedFreshRoster: true);
        restartDuringOutage(elapsed: const Duration(seconds: 6));
        await expectFailure(503);
      });
    }

    test(
        'changing the login behind a saved account excludes its earlier roster',
        () async {
      await prime();
      final otherLogin = account.copyWith(authToken: 'replacement');
      await db.upsertServer(otherLogin);
      await fileDb.useServer(otherLogin);
      restartDuringOutage();
      await expectFailure(503);
    });

    for (final cacheControl in ['no-store', 'no-cache', 'max-age=0']) {
      test('a roster marked $cacheControl cannot supply the outage fallback',
          () async {
        await prime();
        await prime(headers: {'cache-control': cacheControl});
        restartDuringOutage();
        await expectFailure(503);
      });
    }

    test(
        'an acknowledged unfollow prevents loading the former channel during an outage',
        () async {
      await prime();
      final api = apiWith((request) {
        expect(request.method, 'DELETE');
        expect(request.url.path, '$subscriptionPath/$channel');
        return http.Response('', 204);
      });
      expect(await api.unSubscribe(channel), isTrue);
      restartDuringOutage(elapsed: const Duration(seconds: 3));
      await expectFailure(503);
    });

    test(
        'a successful empty roster clears old channels and cannot confirm an empty feed during a later outage',
        () async {
      await prime();
      restartDuringOutage(subscriptions: http.Response('[]', 200));
      expect(await SubscriptionVideoList().getItems(), isEmpty);
      expect(requests.map((request) => request.url.path),
          [feedPath, subscriptionPath]);
      restartDuringOutage();
      await expectFailure(503);
    });

    for (final (status, headers) in [
      (401, <String, String>{}),
      (503, {'retry-after': '90'})
    ]) {
      test(
          'a cached roster cannot override a blocked lookup ($status, $headers)',
          () async {
        await prime();
        restartDuringOutage(
            subscriptions: http.Response('{}', status, headers: headers));
        await expectFailure(status);
      });
    }

    for (final (complete, age, recovers) in [
      (true, const Duration(hours: 23), true),
      (true, const Duration(hours: 25), false),
      (false, const Duration(hours: 1), false),
    ]) {
      test('previous APK roster complete=$complete age=$age recovers=$recovers',
          () async {
        await db.saveSetting(SettingsValue(
            subscriptionRecommendationCacheSetting,
            jsonEncode({
              'account': account.accountId,
              'origin': Uri.parse(account.url).origin,
              'at': primedAt.subtract(age).millisecondsSinceEpoch,
              'channels': {channel: 'Recent follow'},
              'complete': complete,
            })));
        restartDuringOutage();
        if (recovers) {
          await expectRecovery();
        } else {
          await expectFailure(503);
        }
      });
    }
  });

  test(
      'failed account feed shows followed uploads and retries its original page',
      () async {
    const subscriptions = Server(
        url: 'https://subscriptions.example',
        id: 'subscriptions',
        authToken: 'follow-token');
    await db.upsertServer(subscriptions);
    await SubscriptionAccount.save(db, subscriptions.accountId);
    final feedPages = <String?>[];
    service = apiWith((request) {
      expect(request.url.host, 'subscriptions.example');
      switch (request.url.path) {
        case '/api/v1/auth/feed':
          expect(request.headers['Authorization'], 'Bearer follow-token');
          feedPages.add(request.url.queryParameters['page']);
          if (feedPages.length == 1) return http.Response('{}', 503);
          return http.Response(
              jsonEncode({
                'notifications': [],
                'videos': [
                  {
                    'type': 'video',
                    'videoId': feedVideo,
                    'title': 'Feed upload'
                  }
                ],
              }),
              200);
        case '/api/v1/auth/subscriptions':
          expect(request.headers['Authorization'], 'Bearer follow-token');
          return http.Response(
              jsonEncode([
                {'authorId': channel, 'author': 'A channel'},
                {'authorId': channel, 'author': 'A channel'},
              ]),
              200);
        case '/api/v1/channels/$channel/videos':
          return http.Response(
              jsonEncode({
                'videos': [
                  {
                    'videoId': fallbackVideo,
                    'type': 'video',
                    'authorId': channel,
                    'title': 'Followed upload',
                  }
                ],
              }),
              200);
        default:
          fail('Unexpected endpoint ${request.url.path}');
      }
    });

    final list = SubscriptionVideoList();
    final first = await list.getItems();
    expect(first.map((video) => video.videoId), [fallbackVideo]);
    expect(first.single.authorId, channel);
    expect(list.getHasMore(), isTrue);
    expect(
        (await list.getMoreItems()).map((video) => video.videoId), [feedVideo]);
    expect(feedPages, ['1', '1']);
    expect(list.getHasMore(), isFalse);
  });

  for (final (sharedFirstPage, earlyStatus) in [
    (false, 503),
    (true, 503),
    (true, 404),
    (true, 400),
    (true, 200),
  ]) {
    final failEarlyChannels = earlyStatus != 200;
    test(
        'one load reaches a followed upload after four '
        '${failEarlyChannels ? 'unavailable' : 'empty'} channels '
        '(HTTP $earlyStatus, shared first page: $sharedFirstPage)', () async {
      final ids = [
        for (var i = 0; i < 5; i++) 'UC${i.toString().padLeft(22, '0')}'
      ];
      final requestedChannels = <String>[];
      final requestedOverviews = <String>[];
      final feedPages = <String?>[];
      service = apiWith((request) {
        if (request.url.path == '/api/v1/auth/feed') {
          feedPages.add(request.url.queryParameters['page']);
          return http.Response('{}', 503);
        }
        if (request.url.path == '/api/v1/auth/subscriptions') {
          return http.Response(
              jsonEncode([
                for (final id in ids)
                  {'authorId': id, 'author': 'Followed channel'},
              ]),
              200);
        }
        final segments = request.url.pathSegments;
        expect(segments.take(3), ['api', 'v1', 'channels']);
        final id = segments[3];
        if (segments.length == 4) {
          requestedOverviews.add(id);
          return http.Response('{}', earlyStatus);
        }
        expect(segments.last, 'videos');
        requestedChannels.add(id);
        if (id != ids.last) {
          return failEarlyChannels
              ? http.Response('{}', earlyStatus)
              : http.Response('{"videos":[]}', 200);
        }
        return http.Response(
            jsonEncode({
              'videos': [
                {
                  'videoId': fallbackVideo,
                  'authorId': id,
                  'title': 'Healthy upload'
                },
              ]
            }),
            200);
      });

      final seed = SubscriptionVideoList();
      final list = sharedFirstPage ? seed.fork(isVisible: () => false) : seed;
      final rows = await list.getItems();
      expect(rows.map((video) => video.authorId), [ids.last]);
      expect(requestedChannels, unorderedEquals(ids));
      expect(
          requestedOverviews,
          unorderedEquals(earlyStatus == 404 || earlyStatus == 503
              ? ids.take(4)
              : const <String>[]));
      expect(requests, hasLength(7 + requestedOverviews.length));
      expect(feedPages, ['1']);
    });
  }

  for (final separateAccount in [false, true]) {
    test(
        'local channel cooldown pauses dispatch until retry (separate account: $separateAccount)',
        () async {
      if (separateAccount) {
        const subscriptions = Server(
            url: 'https://subscriptions.example',
            id: 'subscriptions',
            authToken: 'follow-token');
        await db.upsertServer(subscriptions);
        await SubscriptionAccount.save(db, subscriptions.accountId);
      }
      final ids = [
        for (var i = 0; i < 8; i++) 'UC${i.toString().padLeft(22, '0')}'
      ];
      for (final id in ids) {
        await db.addOfflineSubscription(
            OfflineSubscription(channelId: id, channelName: id));
      }
      var retry = false;
      final localReads = <String>[];
      service = apiWith((request) {
        if (request.url.path == '/api/v1/auth/feed') {
          if (separateAccount && !retry) return http.Response('{}', 503);
          return http.Response('{"videos":[]}', 200);
        }
        if (request.url.host == 'subscriptions.example') {
          if (request.url.path == '/api/v1/auth/subscriptions') {
            return http.Response(
                '[{"authorId":"$channel","author":"Remote"}]', 200);
          }
          expect(request.url.path, '/api/v1/channels/$channel/videos');
          return http.Response(
              '{"videos":[{"videoId":"$fallbackVideo","title":"Remote"}]}',
              200);
        }
        expect(request.url.pathSegments.last, 'videos');
        final id = request.url.pathSegments[3];
        localReads.add(id);
        if (!retry) {
          return http.Response('{}', 503, headers: {'retry-after': '20'});
        }
        final video = id.substring(id.length - 11);
        return http.Response(
            '{"videos":[{"videoId":"$video","title":"Local"}]}', 200);
      });
      final list = SubscriptionVideoList();
      if (separateAccount) {
        expect((await list.getItems()).single.videoId, fallbackVideo);
        expect(list.getHasMore(), isTrue);
      } else {
        await expectLater(
            list.getItems(),
            throwsA(isA<InvidiousServiceError>().having(
                (e) => e.retryAfter, 'cooldown', const Duration(seconds: 20))));
      }
      expect(localReads, hasLength(4));
      final deferred = ids.toSet().difference(localReads.toSet());
      localReads.clear();
      retry = true;
      final rows =
          separateAccount ? await list.getMoreItems() : await list.getItems();
      expect(rows, hasLength(ids.length));
      expect(localReads.take(4), unorderedEquals(deferred));
      expect(localReads, unorderedEquals(ids));
      expect(list.getHasMore(), isFalse);
    });
  }

  test('a channel response with a cooldown stops new follow requests',
      () async {
    final ids = [
      for (var i = 0; i < 7; i++) 'UC${i.toString().padLeft(22, '0')}'
    ];
    final channels = <String>[];
    service = apiWith((request) {
      if (request.url.path == '/api/v1/auth/feed') {
        return http.Response('{}', 503);
      }
      if (request.url.path == '/api/v1/auth/subscriptions') {
        return http.Response(
            jsonEncode([
              for (final id in ids)
                {'authorId': id, 'author': 'Followed channel'}
            ]),
            200);
      }
      final segments = request.url.pathSegments;
      expect(segments.last, 'videos');
      channels.add(segments[3]);
      return http.Response('{}', 503, headers: {'retry-after': '20'});
    });
    await expectLater(
        SubscriptionVideoList().getItems(),
        throwsA(isA<InvidiousServiceError>().having(
            (e) => e.retryAfter, 'cooldown', const Duration(seconds: 20))));
    expect(channels, unorderedEquals(ids.take(4)));
  });

  test('an all-failure budget reserves later follows for the next retry',
      () async {
    final ids = [
      for (var i = 0; i < 16; i++) 'UC${i.toString().padLeft(22, '0')}'
    ];
    final requested = <String>[];
    final overviews = <String>[];
    service = apiWith((request) {
      if (request.url.path == '/api/v1/auth/feed') {
        return http.Response('{}', 503);
      }
      if (request.url.path == '/api/v1/auth/subscriptions') {
        return http.Response(
            jsonEncode([
              for (final id in ids)
                {'authorId': id, 'author': 'Followed channel'}
            ]),
            200);
      }
      final segments = request.url.pathSegments;
      final id = segments[3];
      if (segments.length == 4) {
        overviews.add(id);
        return http.Response('{}', 503);
      }
      expect(segments.last, 'videos');
      requested.add(id);
      if (id != ids.last) return http.Response('{}', 503);
      return http.Response(
          jsonEncode({
            'videos': [
              {'videoId': fallbackVideo, 'authorId': id, 'title': 'Healthy'}
            ]
          }),
          200);
    });

    final list = SubscriptionVideoList().fork(isVisible: () => false);
    await expectLater(list.getItems(), throwsA(isA<InvidiousServiceError>()));
    expect(requested.length, inInclusiveRange(8, 11));
    expect(requested.toSet(), hasLength(requested.length));
    expect(overviews, unorderedEquals(requested));
    final attempted = requested.toSet();
    requested.clear();
    final rows = await list.getItems();
    expect(rows.single.authorId, ids.last);
    expect(attempted, isNot(contains(requested.first)));
  });

  for (final malformedFeed in ['{"videos":[', 'Bad feed response']) {
    test(
        'unreadable successful feed recovers usable rows from nameless follows: $malformedFeed',
        () async {
      service = apiWith((request) => switch (request.url.path) {
            '/api/v1/auth/feed' => http.Response(malformedFeed, 200),
            '/api/v1/auth/subscriptions' => http.Response(
                jsonEncode([
                  {'authorId': channel, 'author': null}
                ]),
                200),
            '/api/v1/channels/$channel/videos' => http.Response(
                jsonEncode({
                  'continuation': 42,
                  'videos': [
                    null,
                    {'authorId': channel, 'title': 'Deleted'},
                    {'authorId': channel, 'videoId': fallbackVideo},
                    {
                      'videoId': 'bad-artwork',
                      'videoThumbnails': [null]
                    },
                  ],
                }),
                200),
            _ => fail('Unexpected endpoint ${request.url.path}'),
          });
      final uploads = await SubscriptionVideoList().getItems();
      expect(uploads.map((video) => video.videoId), [fallbackVideo]);
      expect(uploads.single.authorId, channel);
      expect(requests, hasLength(3));
    });
  }

  test(
      'an entirely malformed channel page remains retryable; an empty page ends',
      () async {
    final replies = [
      '{"videos":[null,{"title":"Deleted"}]}',
      '[]',
    ];
    service = apiWith((request) => http.Response(replies.removeAt(0), 200));
    Future<List<String>> read() async =>
        (await service.getChannelVideos(channel, null, saveLastSeen: false))
            .videos
            .map((video) => video.videoId)
            .toList();
    await expectLater(read(), throwsFormatException);
    expect(await read(), isEmpty);
  });

  for (final (label, body, headers) in [
    ('failed permission', '{"error":"Invalid scope"}', <String, String>{}),
    ('login page', '<html>Sign in</html>', {'content-type': 'text/html'}),
    ('malformed feed during cooldown', '{"malformed":', {'retry-after': '60'}),
    ('unusable feed during cooldown', '{}', {'retry-after': '60'}),
  ]) {
    test('a successful-status $label keeps its error without further requests',
        () async {
      service = apiWith((request) {
        expect(request.url.path, '/api/v1/auth/feed');
        return http.Response(body, 200, headers: headers);
      });
      await expectLater(SubscriptionVideoList().getItems(),
          throwsA(isA<InvidiousServiceError>()));
      expect(requests, hasLength(1));
    });
  }

  test('an empty local follow does not conceal a rejected account feed',
      () async {
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: channel, channelName: 'Local channel'));
    service = apiWith((request) => switch (request.url.path) {
          '/api/v1/auth/feed' =>
            http.Response('{"error":"Invalid scope"}', 403),
          '/api/v1/channels/$channel/videos' =>
            http.Response('{"videos":[]}', 200),
          _ => fail('Unexpected endpoint ${request.url.path}'),
        });
    final list = SubscriptionVideoList();
    await expectLater(
        list.getItems(),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'HTTP status', 403)
            .having((error) => error.message, 'cause', 'Invalid scope')));
    expect(
        requests.map((request) => request.url.path),
        unorderedEquals(
            ['/api/v1/auth/feed', '/api/v1/channels/$channel/videos']));
  });

  test('access, cooldown and changed-session failures preserve their error',
      () async {
    final api = apiWith((_) => fail('Follow lookup must not start'));
    for (final error in [
      InvidiousServiceError('Sign in', statusCode: 401),
      InvidiousServiceError('Invalid scope', statusCode: 403),
      InvidiousServiceError('Approval pending',
          statusCode: 503,
          isGatewayResponse: true,
          errorCode: 'not_yet_eligible'),
      InvidiousServiceError('Cooldown',
          statusCode: 503, retryAfter: const Duration(seconds: 10)),
      InvidiousServiceError('Limited', statusCode: 429),
      const NerdVpnAccessRequired('waiting'),
      StateError('The subscription connection changed.'),
    ]) {
      await expectLater(
          accountFeedFallbackChannels(
              api: api,
              server: account,
              feedError: error,
              checkCurrent: () async {}),
          throwsA(same(error)));
    }
    expect(requests, isEmpty);
  });

  test('an unavailable feed and confirmed empty follows is an empty feed',
      () async {
    service = apiWith((request) => switch (request.url.path) {
          '/api/v1/auth/feed' => http.Response('{}', 503),
          '/api/v1/auth/subscriptions' => http.Response('[]', 200),
          _ => fail('Unexpected endpoint ${request.url.path}'),
        });
    final list = SubscriptionVideoList();
    expect(await list.getItems(), isEmpty);
    expect(list.getHasMore(), isFalse);
    expect(requests.map((request) => request.url.path),
        ['/api/v1/auth/feed', '/api/v1/auth/subscriptions']);
  });

  test('unusable authoritative follows retain the feed failure', () async {
    final original = TimeoutException('Feed unavailable');
    for (final entries in [
      {'unexpected': []},
      [
        {'author': 'No channel ID'}
      ],
      [
        {'author': 'Invalid', 'authorId': '/not-a-channel'}
      ],
    ]) {
      final api = apiWith((_) => http.Response(jsonEncode(entries), 200));
      await expectLater(
          accountFeedFallbackChannels(
              api: api,
              server: account,
              feedError: original,
              checkCurrent: () async {}),
          throwsA(same(original)));
    }
    expect(requests, hasLength(3));
  });

  test('a rejected authoritative follow lookup remains an account error',
      () async {
    final api = apiWith((_) => http.Response('{"error":"Invalid scope"}', 403));
    await expectLater(
        accountFeedFallbackChannels(
            api: api,
            server: account,
            feedError: const FormatException('Unreadable feed'),
            checkCurrent: () async {}),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'HTTP status', 403)));
    expect(requests.single.url.path, '/api/v1/auth/subscriptions');
  });

  test('a delayed follow list is discarded after an account switch', () async {
    final started = Completer<void>();
    final reply = Completer<http.Response>();
    final client = MockClient((request) async {
      requests.add(request);
      started.complete();
      return reply.future;
    });
    addTearDown(client.close);
    final lookup = accountFeedFallbackChannels(
        api: Service(httpClient: client),
        server: account,
        feedError: TimeoutException('Feed unavailable'),
        checkCurrent: () async {
          if ((await db.getCurrentlySelectedServer()).accountId !=
              account.accountId) {
            throw StateError('The subscription account changed');
          }
        });
    await started.future;
    final next = account.copyWith(id: 'second', authToken: 'second');
    await db.upsertServer(next);
    await db.useServer(next);
    reply.complete(http.Response(
        jsonEncode([
          {'authorId': channel, 'author': 'A channel'}
        ]),
        200));

    await expectLater(lookup, throwsStateError);
    expect(requests, hasLength(1));
    expect(requests.single.headers['Authorization'], 'Bearer test');
  });

  test('follow lookup retry serves a second reader after the first leaves',
      () async {
    final waiting = Completer<void>();
    final retry = Completer<void>();
    final joined = Completer<void>();
    final client = MockClient((request) async {
      requests.add(request);
      if (requests.length == 1) {
        return http.Response('', 429, headers: {'retry-after': '1'});
      }
      return http.Response(
          jsonEncode([
            {'authorId': channel, 'author': 'A channel'}
          ]),
          200);
    });
    addTearDown(client.close);
    final api = Service(
        httpClient: client,
        wait: (_) {
          waiting.complete();
          return retry.future;
        });
    var recommendationsVisible = true;
    final first = api.getRecommendationSubscriptions(
        server: account,
        beforeRequest: () async {
          if (!recommendationsVisible) {
            throw StateError('Recommendations closed');
          }
        });
    await waiting.future;
    final second = accountFeedFallbackChannels(
        api: api,
        server: account,
        feedError: TimeoutException('Feed unavailable'),
        checkCurrent: () async {
          if (!joined.isCompleted) joined.complete();
        });
    await joined.future;
    // Both read calls have the same pending HTTP 429 retry. The second must
    // not start a separate request while that retry still owns the transfer.
    await Future<void>.delayed(Duration.zero);
    expect(requests, hasLength(1));
    final left = expectLater(first, throwsStateError);
    recommendationsVisible = false;
    retry.complete();
    expect(await second, [channel]);
    await left;
    expect(requests, hasLength(2));
  });

  test(
      'simultaneous follow readers with different accounts use separate requests',
      () async {
    final firstStarted = Completer<void>();
    final release = Completer<void>();
    final client = MockClient((request) async {
      requests.add(request);
      if (!firstStarted.isCompleted) {
        firstStarted.complete();
        await release.future;
      }
      final first = request.headers['Authorization'] == 'Bearer test';
      return http.Response(
          jsonEncode([
            {
              'authorId': channel,
              'author':
                  first ? 'First account follows' : 'Other account follows',
            }
          ]),
          200);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final other = account.copyWith(id: 'another', authToken: 'another');
    await db.upsertServer(other);
    final first = api.getRecommendationSubscriptions(
        server: account, beforeRequest: () async {});
    await firstStarted.future;
    final second = await api.getRecommendationSubscriptions(
        server: other, beforeRequest: () async {});
    release.complete();
    expect((await first).single.author, 'First account follows');
    expect(second.single.author, 'Other account follows');
    expect(requests, hasLength(2));
  });
}
