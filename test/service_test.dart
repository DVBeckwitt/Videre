import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clipious/globals.dart';
import 'package:clipious/music/services/music_discovery_checks.dart';
import 'package:clipious/music/services/music_genre_recording.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/content_link.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/states/playlist_in_list.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/video_post_processing.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/dearrow.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_transcript.dart';
import 'package:clipious/videos/services/watch_history.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueNotifier, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';

import 'support/media_companion_transport.dart';

class _DeferredLinkRequestService extends Service {
  _DeferredLinkRequestService(http.Client client) : super(httpClient: client);

  final requestReady = Completer<void>();
  final releaseRequest = Completer<void>();

  @override
  Future<ServerRequest> buildRequest(String baseUrl,
      {Map<String, String>? pathParams,
      Map<String, String?>? query,
      bool authenticated = false,
      String accept = 'application/json',
      bool forceJson = false,
      Server? serverOverride}) async {
    final request = await super.buildRequest(baseUrl,
        pathParams: pathParams,
        query: query,
        authenticated: authenticated,
        accept: accept,
        forceJson: forceJson,
        serverOverride: serverOverride);
    requestReady.complete();
    await releaseRequest.future;
    return request;
  }
}

void main() {
  test('an optional thumbnail failure keeps the filtered, enriched page',
      () async {
    final previousService = service;
    db = await SembastSqfDb.createInMemory();
    final owner = db;
    final client = MockClient((request) async {
      if (request.method == 'HEAD') throw http.ClientException('Unavailable');
      return http.Response(
          '{"titles":[{"title":"Improved title"}],'
          '"thumbnails":[{"timestamp":30}]}',
          200);
    });
    service = Service(httpClient: client);
    addTearDown(() async {
      service = previousService;
      client.close();
      await owner.close();
    });
    await db.saveSettings([
      SettingsValue(dearrowSettingName, 'true'),
      SettingsValue(dearrowThumbnailsSettingName, 'true'),
    ]);

    final videos = await postProcessVideos(const [
      Video(videoId: 'available', title: 'Original title'),
      Video(videoId: 'private', title: privateVideoString),
    ]);

    expect(videos.single.videoId, 'available');
    expect(videos.single.title, 'Improved title');
    expect(videos.single.deArrowThumbnailUrl, isNull);
    expect(db.getDeArrowCache('available')?.url, isNull);
  });

  test('DeArrow skips restricted recordings in a mixed video list', () async {
    final previous = service;
    final owner = db = await SembastSqfDb.createInMemory();
    final requested = <String?>[];
    final client = MockClient((request) async {
      requested.add(request.url.queryParameters['videoID']);
      return http.Response(
          '{"titles":[{"title":"Updated"}],"thumbnails":[]}', 200);
    });
    service = Service(httpClient: client);
    addTearDown(() async {
      service = previous;
      client.close();
      await owner.close();
    });
    await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    const restricted = [
      Video(videoId: 'unlisted001', isListed: false),
      Video(videoId: 'premium0001', premium: true),
      Video(videoId: 'paid0000001', paid: true),
      Video(videoId: 'private0001', title: Video.privatePlaceholderTitle),
    ];
    final result = await DeArrow.processVideos(const [
      ...restricted,
      Video(videoId: 'public00001', isListed: true),
    ]);
    expect(requested, ['public00001']);
    expect(result.take(restricted.length), restricted);
    expect(result.last.title, 'Updated');
  });

  test('a slow DeArrow thumbnail cannot undo ready browsing titles', () async {
    final previous = service;
    db = await SembastSqfDb.createInMemory();
    await db.saveSettings([
      SettingsValue(dearrowSettingName, 'true'),
      SettingsValue(dearrowThumbnailsSettingName, 'true'),
    ]);
    final owner = db;
    final requested = Completer<void>();
    final thumbnail = Completer<http.Response>();
    final client = MockClient((request) async {
      if (request.method == 'HEAD') {
        requested.complete();
        return thumbnail.future;
      }
      if (request.url.queryParameters['videoID'] == 'slow-image') {
        return http.Response(
            '{"titles":[{"title":"Title with slow image"}],'
            '"thumbnails":[{"timestamp":10}]}',
            200);
      }
      return http.Response(
          '{"titles":[{"title":"Ready title"}],"thumbnails":[]}', 200);
    });
    service = Service(httpClient: client);
    addTearDown(() async {
      thumbnail.complete(http.Response('', 200));
      service = previous;
      client.close();
      await owner.close();
    });

    final pending = DeArrow.processVideos(
      const [
        Video(videoId: 'slow-image', title: 'Original with image'),
        Video(videoId: 'ready', title: 'Original without image'),
      ],
      owner: owner,
      timeout: const Duration(milliseconds: 250),
    );
    await requested.future.timeout(const Duration(seconds: 1));
    final result = await pending;
    expect(result.map((video) => video.title),
        ['Title with slow image', 'Ready title']);
    expect(result.first.deArrowThumbnailUrl, isNull);
  });

  test('revoking DeArrow thumbnails while branding loads prevents the probe',
      () async {
    final previous = service;
    final owner = db = await SembastSqfDb.createInMemory();
    await owner.saveSettings([
      SettingsValue(dearrowSettingName, 'true'),
      SettingsValue(dearrowThumbnailsSettingName, 'true'),
    ]);
    final brandingStarted = Completer<void>();
    final branding = Completer<http.Response>();
    final methods = <String>[];
    final client = MockClient((request) async {
      methods.add(request.method);
      if (request.method == 'GET') {
        brandingStarted.complete();
        return branding.future;
      }
      return http.Response('', 200);
    });
    service = Service(httpClient: client);
    addTearDown(() async {
      service = previous;
      client.close();
      await owner.close();
    });

    final pending = DeArrow.processVideos(
        const [Video(videoId: 'song', title: 'Published title')]);
    await brandingStarted.future.timeout(const Duration(seconds: 1));
    await owner
        .saveSetting(SettingsValue(dearrowThumbnailsSettingName, 'false'));
    branding.complete(http.Response(
        '{"titles":[{"title":"Community title"}],'
        '"thumbnails":[{"timestamp":10}]}',
        200));

    final video = (await pending).single;
    expect(video.title, 'Community title');
    expect(video.deArrowThumbnailUrl, isNull);
    expect(methods, ['GET']);
  });

  test('DeArrow metadata and thumbnail probes have a deadline', () async {
    final stalled = Completer<http.Response>();
    final client = MockClient((_) => stalled.future);
    addTearDown(client.close);
    final api = Service(httpClient: client);
    var completed = false;
    final results = Future.wait<Object?>([
      api.getDeArrow('available'),
      api.testDeArrowThumbnail('https://dearrow-thumb.ajay.app/thumbnail'),
    ]).then((result) {
      completed = true;
      return result;
    });

    await Future<void>.delayed(const Duration(seconds: 4));
    final completedAtDeadline = completed;
    stalled.complete(http.Response('Unavailable', 503));
    expect(completedAtDeadline, isTrue);
    expect(await results, [null, false]);
  });

  test('cookie login still accepts a valid session response', () async {
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.bodyFields['email'], 'user');
      return http.Response('', 302,
          headers: {'set-cookie': 'SID=test-session; Secure; HttpOnly'});
    });
    addTearDown(client.close);
    expect(
        await Service(httpClient: client)
            .loginWithCookies('https://instance.example', 'user', 'password'),
        'SID=test-session');
  });

  test('failed cookie login does not disclose response cookies in logs',
      () async {
    final records = <LogRecord>[];
    final subscription = Logger('Service').onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final client = MockClient((_) async => http.Response('', 401,
        headers: {'set-cookie': 'SID=private-session-value; HttpOnly'}));
    addTearDown(client.close);
    final api = Service(httpClient: client);

    await expectLater(
        api.loginWithCookies('https://instance.example', 'user', 'password'),
        throwsA(isA<InvidiousServiceError>()));
    expect(records.map((record) => '${record.message} ${record.error}').join(),
        isNot(contains('private-session-value')));
  });

  group('incoming content resolution', () {
    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      await db.upsertServer(const Server(url: 'https://inv.example'));
    });
    tearDown(() => db.close());

    test('keeps the captured account and does not log the source address',
        () async {
      final records = <LogRecord>[];
      final subscription = Logger('Service').onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      const captured = Server(
        url: 'https://private-instance.example/iv',
        id: 'source-account',
        authToken: 'captured-account-token',
        customHeaders: {'Cookie': 'COMPANION_ID=7'},
      );
      final original = ContentLink.parseAddress(
          'https://www.youtube.com/@private-handle?si=private-tracking')!;
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        const replacement = Server(url: 'https://new-selection.example');
        await db.upsertServer(replacement);
        await db.useServer(replacement);
        return http.Response(
            '{"browseId":"UC_kRDKYrUlrbtrSiyu5Tflg","pageType":"WEB_PAGE_TYPE_CHANNEL"}',
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);

      final result = await Service(httpClient: client)
          .resolveContentLink(original, server: captured);

      expect(result?.kind, ContentLinkKind.channel);
      expect(result?.id, 'UC_kRDKYrUlrbtrSiyu5Tflg');
      expect(requests, hasLength(1));
      final request = requests.single;
      expect(request.url.origin, 'https://private-instance.example');
      expect(request.url.path, '/iv/api/v1/resolveurl');
      expect(request.url.queryParameters['url'],
          'https://www.youtube.com/@private-handle');
      expect(request.url.queryParameters['local'], 'true');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Authorization'], 'Bearer captured-account-token');
      expect(request.headers['Cookie'], 'COMPANION_ID=7');
      expect(request.headers[gatewayContextHeader],
          captured.headersForUrl(captured.url)![gatewayContextHeader]);
      final logText =
          records.map((record) => '${record.message} ${record.error}').join();
      expect(logText, isNot(contains('private-handle')));
      expect(logText, isNot(contains('private-tracking')));
      expect(logText, isNot(contains('captured-account-token')));
    });

    test('keeps a resolved Music playlist in the music domain', () async {
      final original = ContentLink.parseAddress(
          'https://music.youtube.com/browse/MPREb_K8qWMWVqXGi')!;
      final client = MockClient((request) async {
        expect(request.url.host, 'inv.example');
        return http.Response(
            '{"playlistId":"PLresolved_playlist","pageType":"WEB_PAGE_TYPE_PLAYLIST"}',
            200);
      });
      addTearDown(client.close);

      final result = await Service(httpClient: client).resolveContentLink(
          original,
          server: await db.getCurrentlySelectedServer());

      expect(result?.kind, ContentLinkKind.playlist);
      expect(result?.id, 'PLresolved_playlist');
      expect(result?.music, isTrue);
    });

    for (final fixture in [
      (status: 200, body: '{"browseId":"not-a-channel"}'),
      (status: 200, body: '{"videoId":"../private"}'),
      (status: 200, body: '{"url":"https://youtube.com/watch?v=dQw4w9WgXcQ"}'),
      (status: 200, body: '[]'),
      (status: 200, body: '<html>private upstream detail</html>'),
      (status: 401, body: '{"error":"private upstream detail"}'),
      (status: 429, body: '{"error":"private upstream detail"}'),
      (status: 500, body: '{"error":"private upstream detail"}'),
      (status: 302, body: ''),
    ]) {
      test(
          'rejects unsupported resolver response ${fixture.status} ${fixture.body}',
          () async {
        final records = <LogRecord>[];
        final subscription = Logger('Service').onRecord.listen(records.add);
        addTearDown(subscription.cancel);
        final original =
            ContentLink.parseAddress('https://youtube.com/@private-handle')!;
        var calls = 0;
        final client = MockClient((request) async {
          calls++;
          expect(request.url.host, 'inv.example');
          expect(request.followRedirects, isFalse);
          return http.Response(fixture.body, fixture.status,
              request: request,
              headers: {'location': 'https://youtube.com/@private-handle'});
        });
        addTearDown(client.close);

        expect(
            await Service(httpClient: client).resolveContentLink(original,
                server: await db.getCurrentlySelectedServer()),
            isNull);
        expect(calls, 1);
        final logText =
            records.map((record) => '${record.message} ${record.error}').join();
        expect(logText, isNot(contains('private-handle')));
        expect(logText, isNot(contains('private upstream detail')));
      });
    }

    test('does not resolve known IDs or use an official destination instance',
        () async {
      final client = MockClient((_) async {
        fail('This input must not cause a network request');
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      expect(
          await api.resolveContentLink(
              ContentLink.parseAddress('https://youtu.be/dQw4w9WgXcQ')!,
              server: await db.getCurrentlySelectedServer()),
          isNull);
      expect(
          await api.resolveContentLink(
              ContentLink.parseAddress('https://youtube.com/@example')!,
              server: const Server(url: 'https://www.youtube.com')),
          isNull);
    });

    for (final changeProxy in [false, true]) {
      test(
          'does not dispatch a prepared resolver request after ${changeProxy ? 'proxy change' : 'newer navigation'}',
          () async {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          return http.Response('{"videoId":"dQw4w9WgXcQ"}', 200);
        });
        addTearDown(client.close);
        final api = _DeferredLinkRequestService(client);
        var current = true;
        final pending = api.resolveContentLink(
            ContentLink.parseAddress('https://youtube.com/@example')!,
            server: await db.getCurrentlySelectedServer(),
            isCurrent: () => current);
        await api.requestReady.future;
        if (changeProxy) {
          await NetworkProxy.instance
              .initialize(saved: '{}', configureNative: false);
        } else {
          current = false;
        }
        api.releaseRequest.complete();

        expect(await pending, isNull);
        expect(calls, 0);
      });
    }

    test('discards a resolver response after the proxy configuration changes',
        () async {
      final started = Completer<void>();
      final response = Completer<http.Response>();
      final client = MockClient((_) {
        started.complete();
        return response.future;
      });
      addTearDown(client.close);
      final pending = Service(httpClient: client).resolveContentLink(
          ContentLink.parseAddress('https://youtube.com/@example')!,
          server: await db.getCurrentlySelectedServer());
      await started.future;
      await NetworkProxy.instance
          .initialize(saved: '{}', configureNative: false);
      response.complete(http.Response('{"videoId":"dQw4w9WgXcQ"}', 200));

      expect(await pending, isNull);
    });
  });

  group('history synchronization', () {
    test('awaits memberships without manufacturing completed playback',
        () async {
      final database = await SembastSqfDb.createInMemory();
      db = database;
      await database.upsertServer(const Server(
          url: 'https://instance.example', authToken: 'test-history-token'));
      await database.saveProgress(Progress(0.4, 'partial'));
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/auth/history');
        expect(request.headers['Authorization'], 'Bearer test-history-token');
        return http.Response('["first","partial","second"]', 200);
      });
      addTearDown(() async {
        client.close();
        await database.close();
      });
      await Service(httpClient: client).syncHistory();
      expect(database.getVideoProgress('partial'), 0.4);
      expect(database.getVideoProgress('first'), 0);
      expect(WatchRepository(database).isWatched('first'), isTrue);
      expect(WatchRepository(database).isWatched('partial'), isFalse);
      expect(WatchRepository(database).isWatched('second'), isTrue);
    });

    test('failed server pulls preserve local positions and pending intent',
        () async {
      final database = await SembastSqfDb.createInMemory();
      db = database;
      const account =
          Server(url: 'https://instance.example', authToken: 'token');
      await database.upsertServer(account);
      await database.saveProgress(Progress(0.4, 'partial'));
      final repository = WatchRepository(database);
      await repository.mark('pending', true, account: account);
      final client = MockClient((_) async => http.Response('Unavailable', 503));
      addTearDown(() async {
        client.close();
        await database.close();
      });
      await Service(httpClient: client).syncHistory();
      expect(database.getVideoProgress('partial'), 0.4);
      expect(repository.pending(account.accountId), hasLength(1));
      expect(repository.syncStatus(account.accountId)?['state'], 'pending');
    });
  });

  test('the votes request parses valid like estimates independently', () async {
    db = await SembastSqfDb.createInMemory();
    Map<String, Object?> payload = {};
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response(jsonEncode(payload), 200);
    });
    addTearDown(() async {
      client.close();
      await db.close();
    });
    final service = Service(httpClient: client);

    const cases = <(Map<String, Object?>, int?, int?)>[
      ({'dislikes': 71}, null, 71),
      ({'likes': null, 'dislikes': 71}, null, 71),
      ({'likes': -1, 'dislikes': 71}, null, 71),
      ({'likes': 10.5, 'dislikes': 71}, null, 71),
      ({'likes': '10', 'dislikes': 71}, null, 71),
      ({'likes': true, 'dislikes': 71}, null, 71),
      ({'likes': 0, 'dislikes': 71}, 0, 71),
      ({'likes': 123, 'dislikes': 0}, 123, 0),
      ({'likes': 123}, 123, null),
      ({'likes': 123, 'dislikes': 'unknown'}, 123, null),
    ];
    for (final (data, expectedLikes, expectedDislikes) in cases) {
      payload = data;
      final votes = await service.getDislikes('video-id');
      expect(votes.likes, expectedLikes, reason: '$data');
      expect(votes.dislikes, expectedDislikes, reason: '$data');
    }
    expect(
        requests,
        List.filled(
            cases.length,
            Uri.parse(
                'https://returnyoutubedislikeapi.com/votes?videoId=video-id')));

    await db.saveSetting(SettingsValue(
        returnYoutubeDislikeUrlSettingName, 'https://votes.example/custom/'));
    payload = {'likes': 123, 'dislikes': 71};
    final customVotes = await service.getDislikes('video-id');
    expect(customVotes.likes, 123);
    expect(customVotes.dislikes, 71);
    expect(requests.last,
        Uri.parse('https://votes.example/custom/votes?videoId=video-id'));
    expect(requests, hasLength(cases.length + 1));
  });

  test('a stalled dislike request times out', () async {
    db = await SembastSqfDb.createInMemory();
    final client = MockClient((_) => Completer<http.Response>().future);
    addTearDown(() async {
      client.close();
      await db.close();
    });

    await expectLater(Service(httpClient: client).getDislikes('video-id'),
        throwsA(isA<TimeoutException>()));
  }, timeout: const Timeout(Duration(seconds: 5)));

  group('Invidious endpoint compatibility', () {
    test('keeps the current video and authenticated subscription endpoints',
        () {
      expect(urlGetVideo, '/api/v1/videos/:id');
      expect(urlGetUserFeed, '/api/v1/auth/feed');
      expect(urlGetSubscriptions, '/api/v1/auth/subscriptions');
      expect(urlGetTranscript, '/api/v1/transcripts/:id');
      expect(urlGetCaptions, '/api/v1/captions/:id');
    });
  });

  group('Service request encoding', () {
    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      await db.upsertServer(const Server(url: 'https://inv.example'));
    });

    tearDown(() => db.close());

    test('all requests proxy media even with a legacy direct-playback setting',
        () async {
      final api = Service();
      addTearDown(api.httpClient.close);
      for (final value in [null, 'true', '', 'invalid', 'FALSE', 'false']) {
        if (value != null) {
          await db.saveSetting(SettingsValue(useProxySettingName, value));
        }
        final request = await api.buildRequest('/api/v1/videos/example');
        expect(request.uri.queryParameters['local'], 'true',
            reason: 'stored preference: $value');
      }
    });

    test('only anonymous same-origin playback detail can share media sockets',
        () async {
      final api = Service();
      addTearDown(api.httpClient.close);
      const account = Server(url: 'https://inv.example');
      Future<ServerRequest> request(Server server) =>
          api.buildRequest('/api/v1/videos/song', serverOverride: server);
      final detail = await request(account);
      expect(detail.canShareMediaConnection, isTrue);
      for (final server in [
        account.copyWith(gatewayEnabled: true),
        account.copyWith(authToken: 'test'),
        account.copyWith(sidCookie: 'test'),
        account.copyWith(customHeaders: {'X-Instance': 'test'}),
        account.copyWith(url: 'http://inv.example'),
        account.copyWith(url: 'https://example.onion'),
      ]) {
        expect((await request(server)).canShareMediaConnection, isFalse);
      }
      for (final other in [
        await api.buildRequest('/api/v1/search', serverOverride: account),
        ServerRequest(
            uri: detail.uri,
            server: account.copyWith(id: 'other'),
            headers: detail.headers),
        ServerRequest(
            uri: detail.uri.replace(host: 'other.example'),
            headers: detail.headers,
            server: account),
        ServerRequest(
            uri: detail.uri,
            headers: {...detail.headers, 'Cookie': 'test'},
            server: account),
      ]) {
        expect(other.canShareMediaConnection, isFalse);
      }
    });

    test('only the exact ChocolateMoo route preference can share media sockets',
        () async {
      final api = Service();
      addTearDown(api.httpClient.close);
      final selector = BackendSelector(
          'PREFS', const [BackendOption('0', 'One'), BackendOption('1', 'Two')],
          preferenceField: 'current_companion');
      Future<ServerRequest> request(Server server) =>
          api.buildRequest(urlGetVideo,
              pathParams: {':id': 'sample'}, serverOverride: server);
      for (final host in [
        'yt.chocolatemoo53.com',
        'eu.yt.chocolatemoo53.com'
      ]) {
        final account =
            selector.withSelection(Server(url: 'https://$host'), '0');
        final detail = await request(account);
        expect(detail.uri.queryParameters['companion'], '1');
        expect(detail.canShareMediaConnection, isTrue);
        expect(
            (await request(selector.withSelection(account, '1')))
                .canShareMediaConnection,
            isTrue);
        final cookie = account.customHeaders['Cookie']!;
        for (final other in [
          account.copyWith(url: 'https://different.example'),
          account.copyWith(gatewayEnabled: true),
          account.copyWith(authToken: 'test'),
          account.copyWith(sidCookie: 'test'),
          for (final custom in [
            {'Cookie': '$cookie; extra=1'},
            {
              'Cookie':
                  'PREFS=%7B%22current_companion%22%3A0%2C%22other%22%3A1%7D'
            },
            {'Cookie': cookie, 'X-Instance': 'extra'},
            {'cookie': cookie},
          ])
            account.copyWith(customHeaders: custom)
        ]) {
          expect((await request(other)).canShareMediaConnection, isFalse);
        }
        for (final query in [
          'local=true',
          'local=true&companion=2',
          'local=true&companion=2&companion=1',
          'local=false&local=true&companion=1',
        ]) {
          expect(
              ServerRequest(
                      uri: detail.uri.replace(query: query),
                      server: account,
                      headers: detail.headers)
                  .canShareMediaConnection,
              isFalse);
        }
        for (final headers in [
          {...detail.headers}..remove('Cookie'),
          {...detail.headers, 'Cookie': 'other'},
          {...detail.headers, 'cookie': cookie},
          {...detail.headers, 'X-Custom': 'extra'},
        ]) {
          expect(
              ServerRequest(uri: detail.uri, server: account, headers: headers)
                  .canShareMediaConnection,
              isFalse);
        }
      }
    });

    test('continuations survive every paginated endpoint unchanged', () async {
      const continuation = 'next+page/==&cursor=%2B#fragment';
      final paths = <String>[];
      final client = MockClient((request) async {
        paths.add(request.url.path);
        expect(request.url.queryParameters['continuation'], continuation);
        expect(request.url.queryParameters, isNot(contains('cursor')));
        expect(request.url.hasFragment, isFalse);
        return http.Response('{"videos":[],"playlists":[],"comments":[]}', 200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);

      await api.getComments('video-id', continuation: continuation);
      await api.getChannelVideos('channel-id', continuation);
      await api.getChannelStreams('channel-id', continuation);
      await api.getChannelShorts('channel-id', continuation);
      await api.getChannelPlaylists('channel-id', continuation: continuation);

      expect(paths, hasLength(5));
    });

    test(
        'Shorts preview requests only duration metadata and caches it by session',
        () async {
      const id = 'short00000A';
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response('{"videoId":"$id","lengthSeconds":37}', 200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);

      expect(await api.getShortPreviewDuration(id), 37);
      expect(await api.getShortPreviewDuration(id), 37);
      expect(requests.single.path, '/api/v1/videos/$id');
      expect(
          requests.single.queryParameters['fields'], 'videoId,lengthSeconds');

      api.clearSessionCaches();
      expect(await api.getShortPreviewDuration(id), 37);
      expect(requests, hasLength(2));
    });

    test('Shorts previews ignore mismatched, missing and failed details',
        () async {
      const id = 'short00000A';
      final replies = [
        http.Response('{"videoId":"short00000B","lengthSeconds":10}', 200),
        http.Response('{"videoId":"$id"}', 200),
        http.Response('{"videoId":"$id","lengthSeconds":0}', 200),
        http.Response('{"error":"Unavailable"}', 503),
        http.Response('{"videoId":"$id","lengthSeconds":60}', 200,
            headers: {'cache-control': 'no-store'}),
        http.Response('{"videoId":"$id","lengthSeconds":51}', 200),
      ];
      var calls = 0;
      final client = MockClient((_) async => replies[calls++]);
      addTearDown(client.close);
      final api = Service(httpClient: client);

      expect(await api.getShortPreviewDuration('../invalid'), isNull);
      expect(
          await api.getShortPreviewDuration(id,
              expectedServer: const Server(url: 'https://other.example')),
          isNull);
      expect(calls, 0);
      for (var index = 0; index < 4; index++) {
        expect(await api.getShortPreviewDuration(id), isNull);
      }
      expect(await api.getShortPreviewDuration(id), 60);
      expect(await api.getShortPreviewDuration(id), 51);
      expect(await api.getShortPreviewDuration(id), 51);
      expect(calls, replies.length);
    });

    test('a Shorts preview response is discarded after session retirement',
        () async {
      const id = 'short00000A';
      final started = Completer<void>();
      final stale = Completer<http.Response>();
      var calls = 0;
      final client = MockClient((_) async {
        if (++calls == 1) {
          started.complete();
          return stale.future;
        }
        return http.Response('{"videoId":"$id","lengthSeconds":42}', 200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final waiting = api.getShortPreviewDuration(id);
      await started.future;
      api.clearSessionCaches();
      stale
          .complete(http.Response('{"videoId":"$id","lengthSeconds":14}', 200));

      expect(await waiting, isNull);
      expect(await api.getShortPreviewDuration(id), 42);
      expect(calls, 2);
    });

    test('Shorts preview lookups limit parallel requests and skip stale cards',
        () async {
      final ids = [for (var i = 0; i < 5; i++) 'short00000$i'];
      final firstWave = Completer<void>();
      final secondWave = Completer<void>();
      final waiting = <String, Completer<http.Response>>{};
      final cancelled = <String>{};
      final client = MockClient((request) {
        final id = request.url.pathSegments.last;
        final response = waiting.putIfAbsent(id, Completer<http.Response>.new);
        if (waiting.length == 3) firstWave.complete();
        if (waiting.length == 4) secondWave.complete();
        return response.future;
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final lookups = [
        for (final id in ids)
          api.getShortPreviewDuration(id,
              isCurrent: () => !cancelled.contains(id)),
      ];
      await firstWave.future;
      expect(waiting, hasLength(3));
      cancelled.add(ids.firstWhere((id) => !waiting.containsKey(id)));
      final first = waiting.keys.first;
      waiting[first]!.complete(
          http.Response('{"videoId":"$first","lengthSeconds":27}', 200));
      await secondWave.future;

      for (final MapEntry(:key, :value) in waiting.entries) {
        if (!value.isCompleted) {
          value.complete(
              http.Response('{"videoId":"$key","lengthSeconds":27}', 200));
        }
      }
      expect(await Future.wait(lookups), [
        for (final id in ids) cancelled.contains(id) ? null : 27,
      ]);
      expect(waiting, hasLength(4));
    });

    test('search and suggestions encode query text exactly once', () async {
      const query = 'C++ & 50% #music / caf\u00e9';
      final client = MockClient((request) async {
        expect(request.url.queryParameters['q'], query);
        return http.Response(
            request.url.path == urlSearch
                ? '[]'
                : jsonEncode({'query': query, 'suggestions': <String>[]}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);

      await api.search(query);
      await api.getSearchSuggestion(query);
    });

    test('proxy parameter leaves caller queries untouched', () async {
      await db.saveSetting(SettingsValue(useProxySettingName, 'true'));
      const query = {'continuation': 'next+page', 'omitted': null};
      final request = await Service().buildRequest(
          '/api/v1/comments/video-id?source=youtube',
          query: query);

      expect(request.uri.queryParameters, {
        'source': 'youtube',
        'continuation': 'next+page',
        'local': 'true',
      });
      expect(query, {'continuation': 'next+page', 'omitted': null});
    });

    test('suggestions decode entities without treating text as markup',
        () async {
      final client = MockClient((_) async => http.Response(
          jsonEncode({
            'query': 'test',
            'suggestions': [
              'it&#x27;s &#39;quoted&#39; &amp; named',
              'music &#x1F3B5;',
              '<b>literal</b> &lt;tag&gt;',
              'plain  text; &#oops; &#;',
              'bad codepoint: &#1114112;',
            ]
          }),
          200));
      addTearDown(client.close);

      final result =
          await Service(httpClient: client).getSearchSuggestion('test');

      expect(result.suggestions, [
        "it's 'quoted' & named",
        'music \u{1F3B5}',
        '<b>literal</b> <tag>',
        'plain  text; &#oops; &#;',
        'bad codepoint: \uFFFD',
      ]);
    });
  });

  group('Service.handleResponse', () {
    final service = Service();

    test('reports an HTML reverse-proxy response before JSON decoding', () {
      final response = http.Response(
        '<a href="https://auth.example/login">Sign in</a>',
        302,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );

      expect(
        () => service.handleResponse(response),
        throwsA(
          isA<InvidiousServiceError>().having(
            (error) => error.message,
            'message',
            'The reverse proxy returned HTML instead of Invidious JSON',
          ),
        ),
      );
    });

    test('reports a successful HTML proxy login page as a proxy error', () {
      final response = http.Response(
        '<!doctype html><title>Sign in</title>',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );

      expect(
        () => service.handleResponse(response),
        throwsA(
          isA<InvidiousServiceError>()
              .having(
                (error) => error.message,
                'message',
                'The reverse proxy returned HTML instead of Invidious JSON',
              )
              .having(
                (error) => error.responseWasHtml,
                'responseWasHtml',
                isTrue,
              ),
        ),
      );
    });

    test('reports malformed JSON returned with a successful status', () {
      final response = http.Response(
        '{not-json',
        200,
        headers: {'content-type': 'application/json'},
      );

      expect(
        () => service.handleResponse(response),
        throwsA(
          isA<InvidiousServiceError>().having(
            (error) => error.message,
            'message',
            'The server returned malformed JSON',
          ),
        ),
      );
    });

    test('reports a non-JSON HTTP error with its status', () {
      final response = http.Response('Unavailable', 503);

      expect(
        () => service.handleResponse(response),
        throwsA(
          isA<InvidiousServiceError>().having(
            (error) => error.message,
            'message',
            'Request failed with HTTP 503',
          ),
        ),
      );
    });

    test('accepts an empty successful response', () {
      expect(service.handleResponse(http.Response('', 204)), isNull);
    });
  });

  group('Service.getTranscript', () {
    final caption = Caption(
      'English (auto-generated) & commentary',
      'en',
      '/api/v1/captions/video-id?label=English',
    );

    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      const server = Server(
        url: 'https://inv.example',
        customHeaders: {'Authorization': 'Basic private-instance'},
      );
      await db.upsertServer(server);
      await db.useServer(server);
    });

    tearDown(() async {
      service = Service();
      await db.close();
    });

    test('returns the structured transcript without requesting captions',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response(
          '''{"transcript":{"languageCode":"en","autoGenerated":true,"label":"English (auto-generated) & commentary","body":[{"type":"regular","startMs":0.0,"endMs":1500.0,"line":"Transcript text"}]}}''',
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final transcript =
          await Service(httpClient: client).getTranscript('video-id', caption);

      expect(requests, hasLength(1));
      expect(requests.single.url.path, '/api/v1/transcripts/video-id');
      expect(
        requests.single.url.queryParameters['label'],
        caption.label,
      );
      expect(
        requests.single.headers['Authorization'],
        'Basic private-instance',
      );
      expect(transcript, isA<VideoTranscript>());
      expect(transcript.lines.single.text, 'Transcript text');
      expect(transcript.label, caption.label);
      expect(transcript.languageCode, 'en');
      expect(transcript.autoGenerated, isTrue);
    });

    test('falls back to WebVTT with the same label and custom headers',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.startsWith('/api/v1/transcripts/')) {
          return http.Response(
            '{"error":"Not found"}',
            404,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          'WEBVTT\n\n00:01.000 --> 00:02.000\nFallback text\n',
          200,
          headers: {'content-type': 'text/vtt; charset=utf-8'},
        );
      });

      final transcript =
          await Service(httpClient: client).getTranscript('video-id', caption);

      expect(requests, hasLength(2));
      expect(requests[0].url.path, '/api/v1/transcripts/video-id');
      expect(requests[1].url.path, '/api/v1/captions/video-id');
      for (final request in requests) {
        expect(request.url.queryParameters['label'], caption.label);
        expect(request.headers['Authorization'], 'Basic private-instance');
      }
      expect(transcript.lines.single.text, 'Fallback text');
    });

    for (final track in [
      '/api/v1/captions/video-id?label=English&check=private%2Bsigned',
      '/companion/api/v1/captions/video-id?label=English&check=private%2Bsigned',
      '/api/v1/captions/video-id?label=English&lang=en&tlang=en&check=private%2Bsigned',
    ]) {
      test('direct transcript preserves a matching signed caption track $track',
          () async {
        final requests = <http.Request>[];
        final records = <LogRecord>[];
        final subscription = Logger('Service').onRecord.listen(records.add);
        addTearDown(subscription.cancel);
        final client = MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) return http.Response('', 500);
          expect(request.url.path, Uri.parse(track).path);
          expect(request.url.query, Uri.parse(track).query);
          return http.Response(
              'WEBVTT\n\n00:01.000 --> 00:02.000\nSigned caption\n\n'
              '00:03.000 --> 00:04.000\nSigned caption\n\n',
              200,
              headers: {'content-type': 'text/vtt'});
        });
        addTearDown(client.close);

        final transcript = await Service(httpClient: client)
            .getTranscript('video-id', Caption('English', 'en', track));

        expect(requests, hasLength(2));
        expect(requests.last.followRedirects, isFalse);
        expect(
            requests.last.headers['Authorization'], 'Basic private-instance');
        expect(transcript.label, 'English');
        expect(transcript.languageCode, 'en');
        expect(transcript.lines.single.text, 'Signed caption');
        expect(
            records.map((record) => '${record.message} ${record.error}').join(),
            isNot(contains('private%2Bsigned')));
      });
    }

    for (final track in [
      '/api/v1/captions/video-id?label=German&check=private',
      '/api/v1/captions/video-id?check=private',
      '/api/v1/captions/another-video?label=English&check=private',
      '/login?label=English&check=private',
      '/api/v1/captions/video-id?label=English&lang=de&check=private',
      '/api/v1/captions/video-id?label=English&tlang=de&check=private',
      '/api/v1/captions/video-id?label=English&label=German&check=private',
      '/api/v1/captions/video-id?label=English&lang=en&lang=de&check=private',
      'https://youtube.com/api/v1/captions/video-id?label=English&check=private',
    ]) {
      test(
          'direct transcript retains canonical track for mismatched advertisement $track',
          () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) return http.Response('', 500);
          return http.Response(
              'WEBVTT\n\n00:01.000 --> 00:02.000\nCanonical caption\n\n', 200,
              headers: {'content-type': 'text/vtt'});
        });
        addTearDown(client.close);

        final transcript = await Service(httpClient: client)
            .getTranscript('video-id', Caption('English', 'en', track));

        expect(requests, hasLength(2));
        expect(requests.last.url.origin, 'https://inv.example');
        expect(requests.last.url.path, '/api/v1/captions/video-id');
        expect(requests.last.url.queryParameters['label'], 'English');
        expect(requests.last.url.queryParameters.containsKey('check'), isFalse);
        expect(transcript.lines.single.text, 'Canonical caption');
      });
    }

    test('throws an Invidious error when all instance transcript routes fail',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response('Unavailable', 503);
      });

      await expectLater(
        Service(httpClient: client).getTranscript('video-id', caption),
        throwsA(isA<InvidiousServiceError>()),
      );

      expect(requests, hasLength(3));
      expect(
        requests.every((request) => request.url.host == 'inv.example'),
        isTrue,
      );
    });

    test(
        'direct transcript uses the captured NerdVPN watch track once and deduplicates',
        () async {
      final requests = <http.Request>[];
      const server = Server(
          url: 'https://invidious.nerdvpn.de',
          id: 'transcript-account',
          customHeaders: {'Cookie': 'COMPANION_ID=7'});
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.startsWith('/api/v1/transcripts/')) {
          const replacement = Server(url: 'https://new-selection.example');
          await db.upsertServer(replacement);
          await db.useServer(replacement);
          return http.Response('{"error":"Transcript unavailable"}', 500);
        }
        if (request.url.path == '/api/v1/captions/video-id') {
          return http.Response('WEBVTT\n\nKind: captions\n', 200,
              headers: {'content-type': 'text/vtt'});
        }
        if (request.url.path == '/watch') {
          return http.Response(
              '''<video id="player"><track kind="captions"
              label="English" src="/companion/api/v1/captions/video-id?label=English&amp;check=private%2Bsigned"></video>''',
              200,
              headers: {'content-type': 'text/html'});
        }
        expect(request.url.query, 'label=English&check=private%2Bsigned');
        return http.Response(
            'WEBVTT\n\n00:01.000 --> 00:02.000\nRepeated\n\n'
            '00:03.000 --> 00:04.000\nRepeated\n\n'
            '00:05.000 --> 00:06.000\nNext line\n\n',
            200,
            headers: {'content-type': 'text/vtt'});
      });
      addTearDown(client.close);

      final transcript = await Service(httpClient: client).getTranscript(
          'video-id', Caption('English', 'en', '/api/v1/captions/video-id'),
          serverOverride: server);

      expect(requests.map((request) => request.url.path), [
        '/api/v1/transcripts/video-id',
        '/api/v1/captions/video-id',
        '/watch',
        '/companion/api/v1/captions/video-id'
      ]);
      expect(transcript.label, 'English');
      expect(transcript.languageCode, 'en');
      expect(
          transcript.lines.map((line) => line.text), ['Repeated', 'Next line']);
      expect(transcript.lines.first.startMs, 1000);
      for (final request in requests) {
        expect(request.url.origin, server.url);
        expect(request.followRedirects, isFalse);
        expect(request.headers['Cookie'], 'COMPANION_ID=7');
        expect(request.headers[gatewayContextHeader],
            server.headersForUrl(server.url)![gatewayContextHeader]);
      }
    });

    for (final refusedAt in [1, 2]) {
      for (final status in [401, 403, 429, 503]) {
        test(
            'direct transcript HTTP $status at request $refusedAt stops fallback',
            () async {
          var calls = 0;
          final client = MockClient((_) async => ++calls == refusedAt
              ? http.Response.bytes([0xff], status,
                  headers: {'retry-after': '60'})
              : http.Response('', 500));
          addTearDown(client.close);
          await expectLater(
              Service(httpClient: client).getTranscript('video-id', caption),
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'status', status)));
          expect(calls, refusedAt);
        });
      }
      for (final failure in [
        const NerdVpnAccessRequired('waiting'),
        const GatewayAuthenticationRequired(),
        const GatewayTransportUnavailable(),
        const HandshakeException('Certificate rejected'),
        const SocketException('Request cancelled'),
        StateError('HttpClient is closed'),
      ]) {
        test(
            'direct transcript ${failure.runtimeType} at request $refusedAt stops fallback',
            () async {
          var calls = 0;
          final client = MockClient((_) async {
            if (++calls == refusedAt) throw failure;
            return http.Response('', 500);
          });
          addTearDown(client.close);
          await expectLater(
              Service(httpClient: client).getTranscript('video-id', caption),
              throwsA(same(failure)));
          expect(calls, refusedAt);
        });
      }
    }

    test('direct transcript never follows an off-origin watch caption track',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return request.url.path == '/watch'
            ? http.Response(
                '''<video id="player"><track kind="captions" label="English"
                src="https://youtube.com/api/v1/captions/video-id"></video>''',
                200)
            : http.Response('', 500);
      });
      addTearDown(client.close);
      await expectLater(
          Service(httpClient: client).getTranscript('video-id',
              Caption('English', 'en', '/api/v1/captions/video-id')),
          throwsA(isA<InvidiousServiceError>()));
      expect(requests, hasLength(3));
      expect(requests.every((request) => request.url.host == 'inv.example'),
          isTrue);
    });

    for (final origin in [
      'https://invidious.nerdvpn.de',
      'https://invidious.dvbeckwitt.duckdns.org',
    ]) {
      for (final generated in [false, true]) {
        test(
            'playback captions use the video account on $origin (auto=$generated)',
            () async {
          final requests = <http.Request>[];
          final server = Server(
            url: origin,
            id: 'playing-account',
            customHeaders: {'Cookie': 'COMPANION_ID=7'},
          );
          final selectedCaption = Caption(
            generated ? 'English (auto-generated)' : 'English',
            'en',
            '/api/v1/captions/playing-video?label=English',
          );
          final client = MockClient((request) async {
            requests.add(request);
            if (request.url.path.startsWith('/api/v1/captions/')) {
              // The affected instances advertise a valid caption URL but the
              // legacy timedtext endpoint returns a successful, empty body.
              return http.Response('', 200,
                  headers: {'content-type': 'text/vtt'});
            }
            return http.Response(
              jsonEncode({
                'transcript': {
                  'autoGenerated': generated,
                  'body': [
                    {
                      'type': 'heading',
                      'startMs': 0,
                      'endMs': 9000,
                      'line': 'Chapter'
                    },
                    {
                      'type': 'regular',
                      'startMs': 1000,
                      'endMs': 2000,
                      'line': 'Same &lt;words&gt; &amp; sound'
                    },
                    {
                      'type': 'regular',
                      'startMs': 3000,
                      'endMs': 4000,
                      'line': 'Same &lt;words&gt; &amp; sound'
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          });
          addTearDown(client.close);
          final captions = await Service(httpClient: client)
              .getPlaybackCaptions('playing-video', selectedCaption,
                  server: server);

          expect(requests, hasLength(1));
          final request = requests.single;
          expect(request.url.origin, origin);
          expect(request.url.path, '/api/v1/transcripts/playing-video');
          expect(request.url.queryParameters['label'], selectedCaption.label);
          expect(request.headers['Cookie'], 'COMPANION_ID=7');
          final marker = request.headers[gatewayContextHeader];
          final expected = GatewayRequestContext.forAccount(
              server.profileId, server.accountId, server.url)!;
          expect(marker, expected.encoded);
          expect(captions, contains('00:00:01.000 --> 00:00:02.000'));
          expect(captions, contains('00:00:03.000 --> 00:00:04.000'));
          expect(captions, isNot(contains('Chapter')));
          expect(RegExp('Same &lt;words&gt; &amp; sound').allMatches(captions),
              hasLength(2));
          expect((await db.getCurrentlySelectedServer()).url,
              'https://inv.example');
        });
      }
    }

    test('caption fallback retains its account when the active server changes',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) {
          const replacement = Server(url: 'https://new-selection.example');
          await db.upsertServer(replacement);
          await db.useServer(replacement);
          return http.Response('{"error":"Not found"}', 404);
        }
        return http.Response(
          'WEBVTT\n\n00:01.000 --> 00:02.000\nRepeated\n\n'
          '00:03.000 --> 00:04.000\nRepeated\n\n',
          200,
          headers: {'content-type': 'text/vtt'},
        );
      });
      addTearDown(client.close);
      final captured = await db.getCurrentlySelectedServer();
      final captions = await Service(httpClient: client)
          .getPlaybackCaptions('video-id', caption, server: captured);
      expect(requests, hasLength(2));
      expect(requests.every((request) => request.url.host == 'inv.example'),
          isTrue);
      expect(requests.last.headers['Authorization'], 'Basic private-instance');
      expect(RegExp('Repeated').allMatches(captions), hasLength(2));
    });

    for (final advertised in [
      '/companion/api/v1/captions/video-id?label=English%20%28auto-generated%29&check=opaque%2Bcheck',
      'https://inv.example/companion/api/v1/captions/video-id?label=English%20%28auto-generated%29&check=opaque%2Bcheck',
      'https://youtube.com/api/timedtext?v=video-id',
      'https://other-instance.example/api/v1/captions/video-id',
      'https://credentials@inv.example/api/v1/captions/video-id',
      'http://inv.example/api/v1/captions/video-id',
      'https://inv.example:8443/api/v1/captions/video-id',
      'https://[invalid',
    ]) {
      test('playback fallback scopes advertised caption URL $advertised',
          () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) return http.Response('Unavailable', 404);
          return http.Response(
            'WEBVTT\n\n00:01.000 --> 00:02.000\nTrusted fallback\n\n',
            200,
            headers: {'content-type': 'text/vtt'},
          );
        });
        addTearDown(client.close);
        final captions = await Service(httpClient: client).getPlaybackCaptions(
          'video-id',
          Caption('English', 'en', advertised),
          server: await db.getCurrentlySelectedServer(),
        );
        expect(captions, contains('Trusted fallback'));
        expect(requests, hasLength(2));
        final fallback = requests.last;
        expect(fallback.url.origin, 'https://inv.example');
        expect(fallback.headers['Authorization'], 'Basic private-instance');
        final trusted = advertised.startsWith('/companion/') ||
            advertised.startsWith('https://inv.example/companion/');
        expect(
            fallback.url.path,
            trusted
                ? '/companion/api/v1/captions/video-id'
                : '/api/v1/captions/video-id');
        expect(fallback.url.queryParameters['check'],
            trusted ? 'opaque+check' : null);
        expect(fallback.url.queryParameters['label'],
            trusted ? 'English (auto-generated)' : 'English');
        if (trusted) {
          expect(fallback.url.query,
              'label=English%20%28auto-generated%29&check=opaque%2Bcheck');
        }
      });
    }

    for (final structured in [
      '{"transcript":{"body":[]}}',
      '{"transcript":{"body":[{"type":"heading","startMs":0,"endMs":1000,"line":"Chapter"}]}}',
      '{"transcript":{"body":[{"type":"regular","startMs":2000,"endMs":1000,"line":"Invalid"}]}}',
    ]) {
      test(
          'unplayable transcript tries captions and rejects an empty fallback ($structured)',
          () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          return http.Response(requests.length == 1 ? structured : '', 200,
              headers: {
                'content-type':
                    requests.length == 1 ? 'application/json' : 'text/vtt'
              });
        });
        addTearDown(client.close);
        await expectLater(
          Service(httpClient: client).getPlaybackCaptions('video-id', caption,
              server: await db.getCurrentlySelectedServer()),
          throwsA(isA<InvidiousServiceError>()),
        );
        expect(requests, hasLength(3));
        expect(requests[1].url.path, '/api/v1/captions/video-id');
        expect(requests.last.url.path, '/watch');
      });
    }

    const captionBody =
        'WEBVTT\n\n00:01.000 --> 00:02.000\nCompanion caption\n\n';
    for (final origin in [
      'https://invidious.nerdvpn.de',
      'https://invidious.dvbeckwitt.duckdns.org',
    ]) {
      for (final generated in [false, true]) {
        test(
            'watch fallback selects exact caption on $origin (auto=$generated)',
            () async {
          final requests = <http.Request>[];
          final records = <LogRecord>[];
          final subscription = Logger('Service').onRecord.listen(records.add);
          addTearDown(subscription.cancel);
          final server = Server(
            url: origin,
            id: 'caption-account',
            customHeaders: {'Cookie': 'COMPANION_ID=7'},
          );
          final requestedLabel =
              generated ? 'English (auto-generated)' : 'English';
          final query = generated
              ? 'label=English%20%28auto-generated%29&check=private%2Bauto'
              : 'label=English&check=private%2Bmanual';
          final client = MockClient((request) async {
            requests.add(request);
            if (request.url.path == '/watch') {
              expect(request.url.queryParameters['v'], 'video-id');
              return http.Response(
                  '''<video id="player">
                <track kind="captions" label="English" srclang="en"
                  src="/companion/api/v1/captions/video-id?label=English&amp;check=private%2Bmanual">
                <track kind="captions" label="English (auto-generated)" srclang="en"
                  src="/companion/api/v1/captions/video-id?label=English%20%28auto-generated%29&amp;check=private%2Bauto">
              </video>''',
                  200,
                  headers: {'content-type': 'text/html'});
            }
            if (request.url.path == '/companion/api/v1/captions/video-id') {
              expect(request.url.query, query);
              return http.Response(captionBody, 200,
                  headers: {'content-type': 'text/vtt'});
            }
            return request.url.path.startsWith('/api/v1/transcripts/')
                ? http.Response('{"error":"YouTube API error"}', 500,
                    headers: {'content-type': 'application/json'})
                : http.Response('WEBVTT\n\nKind: captions\nLanguage: en\n', 200,
                    headers: {'content-type': 'text/vtt'});
          });
          addTearDown(client.close);
          final result = await Service(httpClient: client).getPlaybackCaptions(
            'video-id',
            Caption(requestedLabel, 'en', '/api/v1/captions/video-id'),
            server: server,
          );
          expect(result, contains('Companion caption'));
          expect(requests, hasLength(4));
          for (final request in requests) {
            expect(request.url.origin, origin);
            expect(request.followRedirects, isFalse);
            expect(request.headers['Cookie'], 'COMPANION_ID=7');
            expect(request.headers[gatewayContextHeader],
                server.headersForUrl(server.url)![gatewayContextHeader]);
          }
          expect(
              records
                  .map((record) => '${record.message} ${record.error}')
                  .join(),
              isNot(contains('private')));
        });
      }
    }

    for (final languageCode in ['en', null]) {
      test(
          'watch fallback accepts a sole exact-label track without srclang (metadata=$languageCode)',
          () async {
        final requests = <http.Request>[];
        final server = Server(
          url: 'https://invidious.nerdvpn.de',
          id: 'caption-account',
          customHeaders: {'Cookie': 'COMPANION_ID=7'},
        );
        final client = MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/watch') {
            return http.Response(
                '''<video id="player">
            <track kind="captions" label="English"
              src="/companion/api/v1/captions/video-id?label=English&amp;check=private%2Bmanual">
            <track kind="captions" label="English (auto-generated)"
              src="/companion/api/v1/captions/video-id?label=English%20%28auto-generated%29&amp;check=private%2Bauto">
          </video>''',
                200,
                headers: {'content-type': 'text/html'});
          }
          if (request.url.path == '/companion/api/v1/captions/video-id') {
            expect(request.url.query, 'label=English&check=private%2Bmanual');
            return http.Response(captionBody, 200,
                headers: {'content-type': 'text/vtt'});
          }
          return http.Response('', 500);
        });
        addTearDown(client.close);

        final result = await Service(httpClient: client).getPlaybackCaptions(
          'video-id',
          Caption('English', languageCode, '/api/v1/captions/video-id'),
          server: server,
        );

        expect(result, contains('Companion caption'));
        expect(requests, hasLength(4));
        for (final request in requests) {
          expect(request.url.origin, server.url);
          expect(request.followRedirects, isFalse);
          expect(request.headers['Cookie'], 'COMPANION_ID=7');
          expect(request.headers[gatewayContextHeader],
              server.headersForUrl(server.url)![gatewayContextHeader]);
        }
      });
    }

    for (final fixture in [
      (language: null, attribute: '', count: 2),
      (language: '', attribute: ' srclang=""', count: 1),
    ]) {
      test(
          'watch fallback rejects ambiguous or empty language metadata (${fixture.language})',
          () async {
        final requests = <http.Request>[];
        final track =
            '<track kind="captions" label="English"${fixture.attribute} '
            'src="/companion/api/v1/captions/video-id?check=same">';
        final client = MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/watch') {
            return http.Response(
                '<video id="player">${List.filled(fixture.count, track).join()}</video>',
                200,
                headers: {'content-type': 'text/html'});
          }
          if (request.url.path == '/companion/api/v1/captions/video-id') {
            return http.Response(captionBody, 200,
                headers: {'content-type': 'text/vtt'});
          }
          return http.Response('', 500);
        });
        addTearDown(client.close);

        await expectLater(
          Service(httpClient: client).getPlaybackCaptions('video-id',
              Caption('English', fixture.language, '/api/v1/captions/video-id'),
              server: await db.getCurrentlySelectedServer()),
          throwsA(isA<InvidiousServiceError>()),
        );
        expect(requests, hasLength(3));
        expect(requests.last.url.path, '/watch');
      });
    }

    for (final track in [
      '<track kind="captions" label="English" srclang="en" src="https://outside.example/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" srclang="en" src="http://inv.example/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" srclang="en" src="https://user@inv.example/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" srclang="en" src="/companion/api/v1/captions/another-video?check=secret">',
      '<track kind="captions" label="English (auto-generated)" srclang="en" src="/companion/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" srclang="de" src="/companion/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" srclang="en" src="/companion/api/v1/captions/video-id?check=first">'
          '<track kind="captions" label="English" srclang="en" src="/companion/api/v1/captions/video-id?check=second">',
      '<track kind="captions" label="English" srclang="" src="/companion/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" src="https://outside.example/api/v1/captions/video-id?check=secret">',
      '<track kind="captions" label="English" src="/companion/api/v1/captions/video-id?check=first">'
          '<track kind="captions" label="English" src="/companion/api/v1/captions/video-id?check=second">',
      '<track kind="captions" label="English" src="/companion/api/v1/captions/video-id?check=same">'
          '<track kind="captions" label="English" src="/companion/api/v1/captions/video-id?check=same">',
      '<track kind="captions" label="English" src="/companion/api/v1/captions/video-id?check=first">'
          '<track kind="captions" label="English" srclang="de" src="/companion/api/v1/captions/video-id?check=second">',
      '<track kind="captions" label="English" src="/companion/api/v1/captions/video-id?check=first">'
          '<track kind="captions" label="English" src="https://outside.example/api/v1/captions/video-id?check=second">',
    ]) {
      test('watch fallback rejects an unsafe or different track $track',
          () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          return request.url.path == '/watch'
              ? http.Response('<video id="player">$track</video>', 200,
                  headers: {'content-type': 'text/html'})
              : http.Response('', 500);
        });
        addTearDown(client.close);
        await expectLater(
          Service(httpClient: client).getPlaybackCaptions(
              'video-id', Caption('English', 'en', '/api/v1/captions/video-id'),
              server: await db.getCurrentlySelectedServer()),
          throwsA(isA<InvidiousServiceError>()),
        );
        expect(requests, hasLength(3));
        expect(requests.last.url.path, '/watch');
        expect(requests.every((request) => !request.followRedirects), isTrue);
      });
    }

    for (final redirectAt in [
      '/watch',
      '/companion/api/v1/captions/video-id'
    ]) {
      test('watch fallback never follows a redirect from $redirectAt',
          () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          if (request.url.path == redirectAt) {
            return http.Response('', 302,
                headers: {'location': 'https://youtube.com/api/timedtext'});
          }
          if (request.url.path == '/watch') {
            return http.Response('''<video id="player"><track kind="captions"
                label="English" srclang="en"
                src="/companion/api/v1/captions/video-id?check=private"></video>''',
                200);
          }
          return http.Response('', 500);
        });
        addTearDown(client.close);
        await expectLater(
          Service(httpClient: client).getPlaybackCaptions(
              'video-id', Caption('English', 'en', '/api/v1/captions/video-id'),
              server: await db.getCurrentlySelectedServer()),
          throwsA(isA<InvidiousServiceError>()),
        );
        expect(requests, hasLength(redirectAt == '/watch' ? 3 : 4));
        expect(requests.every((request) => request.url.host == 'inv.example'),
            isTrue);
      });
    }

    for (final refusal in [
      for (final at in [1, 2])
        for (final status in [401, 403, 429])
          for (final malformed in [false, true])
            (at: at, status: status, malformed: malformed),
    ]) {
      final refusedAt = refusal.at;
      test(
          'caption access ${refusal.status} at request $refusedAt stops all fallback (malformed=${refusal.malformed})',
          () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(refusal.malformed ? [0xff] : [],
              requests.length == refusedAt ? refusal.status : 500,
              headers:
                  requests.length == refusedAt ? {'retry-after': '60'} : {});
        });
        addTearDown(client.close);
        await expectLater(
          Service(httpClient: client).getPlaybackCaptions('video-id', caption,
              server: await db.getCurrentlySelectedServer()),
          throwsA(isA<InvidiousServiceError>()
              .having((e) => e.statusCode, 'status', refusal.status)
              .having((e) => e.retryAfter, 'retry delay',
                  const Duration(seconds: 60))),
        );
        expect(requests, hasLength(refusedAt));
      });
    }

    for (final refusedAt in [1, 2]) {
      for (final retryAfter in ['60', 'invalid']) {
        test(
            'caption cooldown at request $refusedAt stops fallback ($retryAfter)',
            () async {
          var calls = 0;
          final client = MockClient((_) async {
            calls++;
            return calls == refusedAt
                ? http.Response.bytes([0xff], 503,
                    headers: {'retry-after': retryAfter})
                : http.Response('', 500);
          });
          addTearDown(client.close);
          await expectLater(
            Service(httpClient: client).getPlaybackCaptions('video-id', caption,
                server: await db.getCurrentlySelectedServer()),
            throwsA(isA<InvidiousServiceError>()
                .having((e) => e.statusCode, 'status', 503)
                .having((e) => e.retryAfterIsInvalid, 'invalid cooldown',
                    retryAfter == 'invalid')
                .having((e) => e.retryAfter, 'retry delay',
                    retryAfter == '60' ? const Duration(seconds: 60) : null)),
          );
          expect(calls, refusedAt);
        });
      }
      for (final failure in [
        const SocketException('Direct official endpoint blocked'),
        const HandshakeException('Certificate rejected'),
      ]) {
        test('caption ${failure.runtimeType} at request $refusedAt is terminal',
            () async {
          var calls = 0;
          final client = MockClient((_) async {
            if (++calls == refusedAt) throw failure;
            return http.Response('', 500);
          });
          addTearDown(client.close);
          await expectLater(
            Service(httpClient: client).getPlaybackCaptions('video-id', caption,
                server: await db.getCurrentlySelectedServer()),
            throwsA(same(failure)),
          );
          expect(calls, refusedAt);
        });
      }
    }

    test('an empty companion response fails after the fourth request',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/watch') {
          return http.Response('''<video id="player"><track kind="captions"
              label="English" srclang="en"
              src="/companion/api/v1/captions/video-id?check=private"></video>''',
              200);
        }
        return http.Response('WEBVTT\n\nKind: captions\n', 200,
            headers: {'content-type': 'text/vtt'});
      });
      addTearDown(client.close);
      await expectLater(
        Service(httpClient: client).getPlaybackCaptions(
            'video-id', Caption('English', 'en', '/api/v1/captions/video-id'),
            server: await db.getCurrentlySelectedServer()),
        throwsA(isA<InvidiousServiceError>()),
      );
      expect(requests, hasLength(4));
    });

    test('streamed refusal wins even when its body and cancellation stall',
        () async {
      final cancellation = Completer<void>();
      var cancelled = false;
      final body = StreamController<List<int>>(onCancel: () {
        cancelled = true;
        return cancellation.future;
      });
      var calls = 0;
      final client = MockClient.streaming((_, __) async {
        calls++;
        return http.StreamedResponse(body.stream, 429,
            headers: {'retry-after': '60'});
      });
      addTearDown(client.close);
      try {
        await expectLater(
          Service(httpClient: client)
              .getPlaybackCaptions('video-id', caption,
                  server: await db.getCurrentlySelectedServer())
              .timeout(const Duration(seconds: 1)),
          throwsA(isA<InvidiousServiceError>()
              .having((e) => e.statusCode, 'status', 429)
              .having((e) => e.retryAfter, 'retry delay',
                  const Duration(seconds: 60))),
        );
        expect(calls, 1);
        expect(cancelled, isTrue);
      } finally {
        cancellation.complete();
        await body.close();
      }
    });

    for (final oversized in [false, true]) {
      testWidgets(
          'caption fallback releases a ${oversized ? 'too large' : 'timed-out'} response',
          (tester) async {
        var cancelled = false;
        final body = StreamController<List<int>>(onCancel: () {
          cancelled = true;
        });
        if (oversized) body.add(Uint8List(4 * 1024 * 1024 + 1));
        var calls = 0;
        final client = MockClient.streaming((_, __) async {
          if (++calls == 1) return http.StreamedResponse(body.stream, 200);
          return http.StreamedResponse(
              Stream.value(utf8.encode(captionBody)), 200);
        });
        addTearDown(client.close);
        String? result;
        Object? failure;
        unawaited(Service(httpClient: client)
            .getPlaybackCaptions('video-id', caption,
                server: const Server(url: 'https://instance.example'))
            .then<void>((value) => result = value,
                onError: (Object error) => failure = error));
        try {
          await tester.pump();
          if (!oversized) await tester.pump(const Duration(seconds: 15));
          await tester.pump();
          expect(cancelled, isTrue);
          expect(failure, isNull);
          expect(result, contains('Companion caption'));
          expect(calls, 2);
        } finally {
          unawaited(body.close());
          await tester.pump();
        }
      });
    }

    for (final failure in [
      const NerdVpnAccessRequired('waiting'),
      const GatewayAuthenticationRequired(),
    ]) {
      test('native caption access failure is preserved: ${failure.runtimeType}',
          () async {
        var calls = 0;
        final client = MockClient((_) async {
          calls++;
          throw failure;
        });
        addTearDown(client.close);
        await expectLater(
          Service(httpClient: client).getPlaybackCaptions('video-id', caption,
              server: await db.getCurrentlySelectedServer()),
          throwsA(same(failure)),
        );
        expect(calls, 1);
      });
    }
  });

  group('subscription writes', () {
    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      const server = Server(
        url: 'https://inv.example',
        authToken: 'invidious-token',
      );
      await db.upsertServer(server);
      await db.useServer(server);
    });

    tearDown(() async {
      service = Service();
      await db.close();
    });

    test('does not silently convert a 403 subscribe response to false',
        () async {
      final client = MockClient((request) async => http.Response(
            '{"error":"Invalid token"}',
            403,
            headers: {'content-type': 'application/json'},
          ));
      final testService = Service(httpClient: client);

      await expectLater(
        testService.subscribe('UC123'),
        throwsA(isA<InvidiousServiceError>()),
      );
    });

    test('accepts a 204 unsubscribe response', () async {
      final client = MockClient((request) async => http.Response('', 204));
      final testService = Service(httpClient: client);

      expect(await testService.unSubscribe('UC123'), isTrue);
    });

    test('shares membership reads and keeps explicit refresh live', () async {
      var now = DateTime.utc(2026, 12, 12);
      var gets = 0;
      const followed = '[{"author":"Followed","authorId":"UC123"}]';
      var body = followed;
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        gets++;
        return http.Response(body, 200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);

      expect(
          await Future.wait([
            api.isSubscribedToChannel('UC123'),
            api.isSubscribedToChannel('UC456'),
          ]),
          [true, false]);
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      expect(gets, 1);

      body = '[]';
      expect(await api.getSubscriptions(), isEmpty);
      expect(await api.isSubscribedToChannel('UC123'), isFalse);
      expect(gets, 2);

      now = now.add(const Duration(seconds: 16));
      body = followed;
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      expect(gets, 3);
    });

    test('membership honors cache restrictions and does not retain failures',
        () async {
      final responses = [
        http.Response('{"error":"Invalid token"}', 403),
        http.Response('[{"author":"Missing ID"}]', 200),
        for (final directive in ['no-store', 'private, no-cache', 'max-age=0'])
          http.Response('[]', 200, headers: {'cache-control': directive}),
        http.Response('[{"author":"Followed","authorId":"UC123"}]', 200),
      ];
      final client = MockClient((_) async => responses.removeAt(0));
      addTearDown(client.close);
      final api = Service(httpClient: client);

      await expectLater(api.isSubscribedToChannel('UC123'),
          throwsA(isA<InvidiousServiceError>()));
      await expectLater(
          api.isSubscribedToChannel('UC123'), throwsA(isA<TypeError>()));
      for (var i = 0; i < 3; i++) {
        expect(await api.isSubscribedToChannel('UC123'), isFalse);
      }
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      expect(responses, isEmpty);
    });

    test('a write replaces held status reads for both channels', () async {
      final staleRequest = Completer<void>();
      final staleReply = Completer<http.Response>();
      var gets = 0;
      var writes = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST') {
          writes++;
          expect(request.url.path, '$urlGetSubscriptions/UC123');
          return http.Response('', 204);
        }
        if (++gets == 1) {
          staleRequest.complete();
          return staleReply.future;
        }
        return http.Response(
            '[{"author":"Changed","authorId":"UC123"},'
            '{"author":"Unchanged","authorId":"UC456"}]',
            200);
      });
      addTearDown(client.close);
      addTearDown(() {
        if (!staleReply.isCompleted) {
          staleReply.complete(http.Response('[]', 200));
        }
      });
      final api = Service(httpClient: client);
      final status = api.isSubscribedToChannel('UC456');
      await staleRequest.future;
      expect(await api.subscribe('UC123'), isTrue);
      final change = SubscriptionAccount.membershipChanged.value!;
      expect(change.channelId, 'UC123');
      expect(change.profile, db.profileId);
      expect(
          change.accountId, (await db.getCurrentlySelectedServer()).accountId);
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      expect(await status, isTrue);
      expect(writes, 1);
      expect(gets, 2);

      staleReply.complete(http.Response('[]', 200));
      await Future<void>.delayed(Duration.zero);
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      expect(await api.isSubscribedToChannel('UC456'), isTrue);
      expect(gets, 2);
    });

    test('membership is scoped to the profile and the saved credentials',
        () async {
      final original = await db.getCurrentlySelectedServer();
      final firstProfile = db.profileId;
      final nextProfile = await db.createProfile('Another person');
      final owner = db.forProfile(nextProfile.id);
      final alternate = original.copyWith(
          profileId: nextProfile.id, authToken: 'other-token');
      await owner.upsertServer(alternate);
      final requests = <String?>[];
      final client = MockClient((request) async {
        final auth = request.headers['Authorization'];
        requests.add(auth);
        return http.Response(
            auth == 'Bearer invidious-token'
                ? '[{"author":"Followed","authorId":"UC123"}]'
                : '[]',
            200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);

      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      await db.useProfile(nextProfile.id);
      expect(await api.isSubscribedToChannel('UC123'), isFalse);
      await db.useProfile(firstProfile);
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      await db.upsertServer(original.copyWith(authToken: null));
      expect(await api.hasSubscriptionAccount(), isFalse);
      expect(await api.getSubscriptions(), isEmpty);
      await expectLater(api.isSubscribedToChannel('UC123'), throwsStateError);
      await db.upsertServer(original.copyWith(authToken: 'new-token'));
      expect(await api.isSubscribedToChannel('UC123'), isFalse);
      expect(requests, [
        'Bearer invidious-token',
        'Bearer other-token',
        'Bearer invidious-token',
        'Bearer new-token',
      ]);
    });

    test('logout retires a pending private membership read', () async {
      final request = Completer<void>();
      final reply = Completer<http.Response>();
      final client = MockClient((_) {
        request.complete();
        return reply.future;
      });
      addTearDown(client.close);
      addTearDown(() {
        if (!reply.isCompleted) reply.complete(http.Response('[]', 200));
      });
      final api = Service(httpClient: client);
      final pending =
          expectLater(api.isSubscribedToChannel('UC123'), throwsStateError);
      await request.future;
      final account = await db.getCurrentlySelectedServer();
      await db.upsertServer(account.copyWith(authToken: null));
      api.clearSessionCaches();
      await pending;

      reply.complete(
          http.Response('[{"author":"Private","authorId":"UC123"}]', 200));
      await Future<void>.delayed(Duration.zero);
      await expectLater(api.isSubscribedToChannel('UC123'), throwsStateError);
    });

    test('persisted source changes retire reads before the revision event',
        () async {
      final account = await db.getCurrentlySelectedServer();
      final original = SubscriptionAccount.currentSelection;
      final request = Completer<void>();
      final reply = Completer<http.Response>();
      final client = MockClient((_) {
        request.complete();
        return reply.future;
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final pending =
          expectLater(api.isSubscribedToChannel('UC123'), throwsStateError);
      await request.future;

      await db.saveSetting(
          SettingsValue(subscriptionAccountSetting, account.accountId));
      final pinned = SubscriptionAccount.currentSelection;
      expect(pinned.revision, original.revision);
      expect(pinned.preference, account.accountId);
      expect(pinned, isNot(original));
      reply.complete(http.Response('[]', 200));
      await pending;
    });

    test('redirects subscription operations only to the explicit account',
        () async {
      const saved = Server(
          id: 'subscription-source',
          url: 'https://subscriptions.example',
          authToken: 'subscription-token');
      await db.upsertServer(saved);
      await SubscriptionAccount.save(db, saved.accountId);
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.method != 'GET') return http.Response('', 204);
        return http.Response('[{"author":"Followed","authorId":"UC123"}]', 200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);

      expect(await api.subscribe('UC123'), isTrue);
      expect(await api.isSubscribedToChannel('UC123'), isTrue);
      expect(await api.unSubscribe('UC123'), isTrue);
      expect(
          requests.map((request) => request.method), ['POST', 'GET', 'DELETE']);
      expect(requests.map((request) => request.url.host).toSet(),
          {'subscriptions.example'});
      expect(
          requests.map((request) => request.headers['Authorization']).toSet(),
          {'Bearer subscription-token'});
      expect(
          (await db.getCurrentlySelectedServer()).url, 'https://inv.example');

      await db.upsertServer(saved.copyWith(authToken: null));
      expect(await SubscriptionAccount.preference(db), saved.accountId);
      expect(await api.hasSubscriptionAccount(), isFalse);
      expect(await api.getSubscriptions(), isEmpty);
      expect(await api.subscribe('UC123'), isFalse);
      expect(requests, hasLength(3));

      await SubscriptionAccount.save(db, null);
      expect(await api.getSubscriptions(), hasLength(1));
      expect(requests.last.url.host, 'inv.example');
      expect(requests.last.headers['Authorization'], 'Bearer invidious-token');
    });

    test('validates stored credentials with the subscriptions endpoint',
        () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          '[]',
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final testService = Service(httpClient: client);

      expect(await testService.validateCurrentSession(), isTrue);
      expect(captured.url.path, '/api/v1/auth/subscriptions');
      expect(captured.headers['Authorization'], 'Bearer invidious-token');
    });

    test('startup validation stops waiting and ignores a late rejection',
        () async {
      final response = Completer<http.Response>();
      final client = MockClient((_) => response.future);
      addTearDown(client.close);
      var finished = false;
      final pending = Service(httpClient: client)
          .validateCurrentSessionSafely()
          .then((_) => finished = true);
      await Future<void>.delayed(const Duration(seconds: 6));
      final finishedAtDeadline = finished;
      response.complete(http.Response('{"error":"Invalid token"}', 403,
          headers: {'content-type': 'application/json'}));
      await pending;

      expect(finishedAtDeadline, isTrue);
      expect(db.getServer('https://inv.example')!.authToken, 'invidious-token');
    });

    test('clears stored credentials after an Invidious JSON 403', () async {
      final client = MockClient((request) async => http.Response(
            '{"error":"Invalid token"}',
            403,
            headers: {'content-type': 'application/json'},
          ));
      final testService = Service(httpClient: client);

      expect(await testService.validateCurrentSession(), isFalse);
      expect(db.getServer('https://inv.example')!.authToken, isNull);
    });

    test('keeps credentials when an outer proxy returns HTML', () async {
      final client = MockClient((request) async => http.Response(
            '<a href="https://auth.example/login">Sign in</a>',
            403,
            headers: {'content-type': 'text/html'},
          ));
      final testService = Service(httpClient: client);

      await expectLater(
        testService.validateCurrentSession(),
        throwsA(
          isA<InvidiousServiceError>().having(
            (error) => error.responseWasHtml,
            'responseWasHtml',
            isTrue,
          ),
        ),
      );
      expect(
        db.getServer('https://inv.example')!.authToken,
        'invidious-token',
      );
    });
  });

  group('Prepared Music metadata', () {
    const id = 'topicSong01';
    const song = Video(
        videoId: id,
        title: 'Song',
        isListed: true,
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));
    const address = '/videoplayback?sig=secret&part=2&part=1';
    late List<String> freshReads;
    late List<bool> racingFreshReads;
    final tap = VideoLoadObserver(
        isCurrent: () => true,
        onRetry: () {},
        usePreparedMusic: true,
        onFreshRequest: (racingBrowse) {
          freshReads.add('dispatched');
          racingFreshReads.add(racingBrowse);
          return () => freshReads.add('settled');
        });
    late Service api;
    late Server primary;
    late DateTime now;
    late List<Uri> requests;
    late Future<http.Response> Function(http.Request) responder;
    http.Response response(http.BaseRequest request,
            {Map<String, String>? headers,
            Map<String, Object?>? fields,
            String stream = address}) =>
        http.Response(
            jsonEncode({
              'videoId': request.url.pathSegments.last,
              'title': 'Song',
              'isListed': true,
              'adaptiveFormats': [
                {'itag': 140, 'url': stream, 'type': 'audio/mp4'}
              ],
              ...?fields
            }),
            200,
            headers: headers ?? const {},
            request: request);
    Future<Video> discover([String songId = id]) =>
        api.getDiscoveryVideoMetadata(songId, serverOverride: primary);
    Future<Video> recommendation() => api.getMusicRecommendationMetadata(id,
        serverOverride: primary, isCurrent: () => true);
    Future<void> prepare([Video row = song]) =>
        api.preloadMusicMetadata(row, isCurrent: () => true);
    Future<Video> select() => api.getMusicVideo(id, loadObserver: tap);

    ({Future<T> result, Future<void> scheduled, void Function() expire})
        withTimer<T>(Future<T> Function() call, Duration timeout) {
      final scheduled = Completer<void>();
      Timer? captured;
      void Function()? fire;
      final result = runZoned(call, zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        if (duration == timeout && captured == null) {
          captured = timer;
          fire = () => zone.run(callback);
          scheduled.complete();
        }
        return timer;
      }));
      return (
        result: result,
        scheduled: scheduled.future,
        expire: () {
          expect(captured?.isActive, isTrue);
          captured!.cancel();
          fire!();
        }
      );
    }

    ({
      Future<Video> result,
      Future<void> scheduled,
      void Function() expire
    }) pendingSelection([Future<Video> Function()? read]) =>
        withTimer(read ?? select, const Duration(milliseconds: 200));

    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      await db
          .upsertServer(const Server(url: 'https://inv.example', inUse: true));
      primary = await db.getCurrentlySelectedServer();
      now = DateTime.utc(2026);
      requests = [];
      freshReads = [];
      racingFreshReads = [];
      responder = (request) async => response(request);
      final client = MockClient((request) {
        requests.add(request.url);
        return responder(request);
      });
      addTearDown(client.close);
      api = Service(httpClient: client, now: () => now);
    });
    tearDown(() async {
      api.clearSessionCaches();
      await db.close();
    });

    test('recommendation preflight shares discovery details with the next tap',
        () async {
      await discover();
      expect((await recommendation()).adaptiveFormats!.single.url, address);
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(requests, hasLength(1));
      await select();
      expect(requests, hasLength(2));
    });

    test('a second opening check refreshes the streams for the next tap',
        () async {
      await discover();
      expect((await recommendation()).adaptiveFormats!.single.url, address);
      expect(requests, hasLength(1));
      const replacement = 'https://inv.example/videoplayback?itag=251';
      responder = (request) async => response(request, stream: replacement);
      expect((await recommendation()).adaptiveFormats!.single.url, replacement);
      expect((await select()).adaptiveFormats!.single.url, replacement);
      expect(requests, hasLength(2));
    });

    test('recommendation preflight rechecks discovery scope and eligibility',
        () async {
      await discover();
      await expectLater(
          api.getMusicRecommendationMetadata(id,
              serverOverride: primary, isCurrent: () => false),
          throwsStateError);
      expect(requests, hasLength(1));
      api.clearSessionCaches();
      await recommendation();
      expect(requests, hasLength(2));
      await discover();
      await db.setMusicHistoryRecordingPaused(true);
      await recommendation();
      expect(requests, hasLength(4));
      await db.setMusicHistoryRecordingPaused(false);
      await discover();
      await db.saveFilter(VideoFilter(value: 'Song')..hideFromFeed = true);
      await recommendation();
      expect(requests, hasLength(6));
    });

    test('recommendation preflight respects route changes and original expiry',
        () async {
      mockMediaCompanionTransport();
      await discover();
      primary = await db.setMediaCompanionOrigin(
          primary, 'https://companion.example',
          enabled: true);
      await recommendation();
      expect(requests, hasLength(2));
      await discover();
      now = now.add(const Duration(seconds: 29));
      await recommendation();
      expect(requests, hasLength(3));
      now = now.add(const Duration(seconds: 1));
      await select();
      expect(requests, hasLength(4));
    });

    test('recommendation preflight cannot bypass an instance cooldown',
        () async {
      await discover();
      responder = (request) async => http.Response('', 429,
          request: request, headers: {'retry-after': '30'});
      await expectLater(api.getMusicVideo('topicSong02', loadObserver: tap),
          throwsA(isA<InvidiousServiceError>()));
      await expectLater(MusicStartupBudget.speculate(recommendation),
          throwsA(isA<RecordingRetryCooldown>()));
      expect(requests, hasLength(2));
    });

    test('verified details transfer once to a freshly admitted tap', () async {
      await discover();
      await prepare();
      final events = <String>[];
      final trace =
          MusicPlaybackTrace(permitted: () => true, write: events.add);
      final loaded = await trace.run(select);
      expect(loaded.adaptiveFormats!.single.url, address);
      expect(loaded.playbackSourceId, isA<PreparedMusicSource>());
      expect(loaded.playbackConnection!.isAdmitted(db), isTrue);
      expect(requests, hasLength(1));
      expect(events.join(), contains('cache=preparedMusic'));
      expect(events.join(), isNot(contains('secret')));
      expect(
          (await select()).playbackSourceId, isNot(isA<PreparedMusicSource>()));
      expect(requests, hasLength(2));
    });

    for (final path in ['next', 'rolling', 'scoped']) {
      test('a prepared song transfers once to the $path queue reader',
          () async {
        await discover();
        final loaded = await MusicPlaybackTrace.withRole(
            MusicRequestRole.prefetch, () async {
          if (path == 'rolling') {
            return api.getCatalogSongVideo(id, primary, tap, () async {});
          }
          if (path == 'scoped') {
            final route = await ActivityInstanceRoute.resolve(
                db, InstanceActivity.music,
                publicContent: true, originatingAccount: primary);
            return api.getActivityVideo(id, route, loadObserver: tap);
          }
          return api.getMusicVideo(id, loadObserver: tap);
        });
        expect(requests, hasLength(1));
        expect(loaded.playbackSourceId, isA<PreparedMusicSource>());
        expect(loaded.playbackConnection!.isAdmitted(db), isTrue);
        expect(loaded.adaptiveFormats!.single.url, address);
        expect((await select()).playbackSourceId,
            isNot(isA<PreparedMusicSource>()));
        expect(requests, hasLength(2));
      });
    }

    test('queue checks without a public selection still read fresh details',
        () async {
      await discover();
      final loaded = await MusicPlaybackTrace.withRole(
          MusicRequestRole.prefetch,
          () => api.getMusicVideo(id,
              loadObserver:
                  VideoLoadObserver(isCurrent: () => true, onRetry: () {})));
      expect(loaded.playbackSourceId, isNot(isA<PreparedMusicSource>()));
      expect(requests, hasLength(2));
    });

    test('successful preview or queue details transfer, failed ones retire',
        () async {
      for (final role in [
        MusicRequestRole.preview,
        MusicRequestRole.prefetch
      ]) {
        Future<Video> read() => MusicPlaybackTrace.withRole(
            role, () => api.getMusicVideo(id, loadObserver: tap));
        final old = await read();
        api.discardPreparedMusic(old);
        expect((await select()).playbackSourceId,
            isNot(isA<PreparedMusicSource>()));
        await read();
        api.discardPreparedMusic(old);
        expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      }
      expect(requests, hasLength(6));
    });

    test('a focused listed row can prepare without opening media', () async {
      await prepare(song.copyWith(isListed: null));
      await prepare(song.copyWith(premium: true));
      await api.preloadMusicMetadata(song, isCurrent: () => false);
      expect(requests, isEmpty);
      await prepare();
      await prepare();
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(requests.single.path, '/api/v1/videos/$id');
    });

    void measurePreloads() {
      addTearDown(MusicStartupMeasurements.stop);
      expect(MusicStartupMeasurements.start(), isTrue);
    }

    MusicPreloadCounts preloadCounts() =>
        MusicStartupMeasurements.summary!.preloads;

    test('only an actual browse dispatch uses the admission allowance',
        () async {
      measurePreloads();
      var charges = 0;
      Future<void> preload(Video row, {required bool admit}) =>
          api.preloadMusicMetadata(row,
              isCurrent: () => true,
              onDispatch: () {
                charges++;
                return admit;
              });
      await preload(song.copyWith(isListed: null), admit: true);
      expect(charges, 0);
      await preload(song, admit: false);
      expect(charges, 1);
      expect(requests, isEmpty);
      expect(preloadCounts().started, 0);
      responder = (request) async => requests.length == 1
          ? http.Response('', 302,
              request: request, headers: {'location': '/redirected/$id'})
          : response(request);
      await preload(song, admit: true);
      await preload(song, admit: true);
      expect(charges, 2);
      expect(requests.map((url) => url.path),
          ['/api/v1/videos/$id', '/redirected/$id']);
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(preloadCounts(), (
        started: 1,
        readyUsed: 1,
        joined: 0,
        joinedUsed: 0,
        unused: 0,
        pending: 0,
      ));
    });

    ({Future<http.Request> started, void Function(http.Response) complete})
        holdFirstResponse() {
      final started = Completer<http.Request>();
      final finish = Completer<http.Response>();
      responder = (request) async {
        if (requests.length != 1) return response(request);
        started.complete(request);
        return finish.future;
      };
      return (started: started.future, complete: finish.complete);
    }

    test('selection feedback can retire the row while its request is reused',
        () async {
      measurePreloads();
      final held = holdFirstResponse();
      var rowActive = true;
      var selectionFeedback = false;
      final preparing = api.preloadMusicMetadata(song,
          isCurrent: () => rowActive,
          canHandoff: () => rowActive || selectionFeedback);
      final foreground = await held.started;
      rowActive = false;
      selectionFeedback = true;
      final route = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      final selection = pendingSelection(
          () => api.getActivityVideo(id, route, loadObserver: tap));
      await selection.scheduled;
      expect(requests, hasLength(1));
      expect(freshReads, isEmpty);
      held.complete(response(foreground));
      expect((await selection.result).playbackSourceId,
          isA<PreparedMusicSource>());
      await preparing;
      expect(requests, hasLength(1));
      expect(freshReads, isEmpty);
      expect(preloadCounts(), (
        started: 1,
        readyUsed: 0,
        joined: 1,
        joinedUsed: 1,
        unused: 0,
        pending: 0,
      ));
    });

    test('a reply can finish as the tap is still resolving its route',
        () async {
      final held = holdFirstResponse();
      var rowActive = true;
      var selectionFeedback = false;
      final preparing = api.preloadMusicMetadata(song,
          isCurrent: () => rowActive, canHandoff: () => selectionFeedback);
      final first = await held.started;
      rowActive = false;
      selectionFeedback = true;
      held.complete(response(first));
      await preparing;
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(requests, hasLength(1));
    });

    test('a row retired without selection cannot populate reusable details',
        () async {
      final held = holdFirstResponse();
      var rowActive = true;
      final preparing = api.preloadMusicMetadata(song,
          isCurrent: () => rowActive, canHandoff: () => false);
      final first = await held.started;
      rowActive = false;
      held.complete(response(first, stream: '/videoplayback?sig=obsolete'));
      await preparing;
      expect((await select()).adaptiveFormats!.single.url, address);
      expect(requests, hasLength(2));
    });

    test('retiring the session wakes a claimed lookup without using it',
        () async {
      final held = holdFirstResponse();
      final preparing = prepare();
      final first = await held.started;
      final selection = pendingSelection();
      final rejection = expectLater(selection.result, throwsStateError);
      await selection.scheduled;
      api.clearSessionCaches();
      await rejection;
      expect(requests, hasLength(1));
      held.complete(response(first, stream: '/videoplayback?sig=retired'));
      await preparing;
      expect((await select()).adaptiveFormats!.single.url, address);
      expect(requests, hasLength(2));
    });

    test('a revoked media grant invalidates a pending handoff', () async {
      mockMediaCompanionTransport();
      const origin = 'https://companion.example';
      primary =
          await db.setMediaCompanionOrigin(primary, origin, enabled: true);
      final held = holdFirstResponse();
      final preparing = prepare();
      final first = await held.started;
      final selection = pendingSelection();
      final rejection = expectLater(selection.result, throwsStateError);
      await selection.scheduled;
      primary =
          await db.setMediaCompanionOrigin(primary, origin, enabled: false);
      held.complete(response(first, stream: '/videoplayback?sig=revoked'));
      await rejection;
      await preparing;
      expect(requests, hasLength(1));
      expect((await select()).adaptiveFormats!.single.url, address);
      expect(requests, hasLength(2));
    });

    const unusedJoin = (
      started: 1,
      readyUsed: 0,
      joined: 1,
      joinedUsed: 0,
      unused: 1,
      pending: 0,
    );

    test(
        'an in-flight song can still win after a foreground connection failure',
        () async {
      const backup = Server(id: 'b', url: 'https://backup.example');
      await db.upsertServer(backup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              backups: [InstanceActivityPreferences.choiceId(backup)]));
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      final held = holdFirstResponse();
      final preparing = prepare();
      final first = await held.started;
      final failed = Completer<void>();
      responder = (request) async {
        if (request.url.origin == primary.url) {
          failed.complete();
          throw TimeoutException('connection timed out');
        }
        return response(request);
      };
      final selection = pendingSelection(() => MusicPlaybackTrace.withRole(
          MusicRequestRole.selected,
          () => api.getActivityVideo(id, plan, loadObserver: tap)));
      await selection.scheduled;
      selection.expire();
      await failed.future;
      await Future<void>.delayed(Duration.zero);
      held.complete(response(first));
      await preparing;
      expect((await selection.result).playbackSourceId,
          isA<PreparedMusicSource>());
      expect(requests.map((request) => request.origin),
          [primary.url, primary.url]);
      expect(plan.peekNextBackup()?.url, backup.url);
    });

    test('stalled preparation spends only the bounded join window', () async {
      measurePreloads();
      final logs = <String>[];
      final subscription = Logger('MusicPlayback')
          .onRecord
          .listen((record) => logs.add(record.message));
      addTearDown(subscription.cancel);
      final held = holdFirstResponse();
      final baseResponder = responder;
      final fallbackSent = Completer<http.Request>();
      final fallbackResponse = Completer<http.Response>();
      responder = (request) {
        if (requests.length != 2) return baseResponder(request);
        fallbackSent.complete(request);
        return fallbackResponse.future;
      };
      final preparing = prepare();
      final first = await held.started;
      final selection = pendingSelection();
      await selection.scheduled;
      expect(requests, hasLength(1));
      expect(freshReads, isEmpty);
      selection.expire();
      final fallback = await fallbackSent.future;
      expect(freshReads, ['dispatched']);
      fallbackResponse.complete(response(fallback));
      expect((await selection.result).playbackSourceId,
          isNot(isA<PreparedMusicSource>()));
      expect(freshReads, ['dispatched', 'settled']);
      expect(preloadCounts(), unusedJoin);
      held.complete(response(first, stream: '/videoplayback?sig=stale'));
      await preparing;
      expect(logs, contains(startsWith('role=prefetch stage=request')));
      expect(
          logs.where((line) =>
              line.startsWith('role=prefetch stage=metadata') &&
              line.contains('fault=')),
          isEmpty);
      final fresh = await select();
      expect(fresh.adaptiveFormats!.single.url, address);
      expect(requests, hasLength(3));
      expect(freshReads, ['dispatched', 'settled', 'dispatched', 'settled']);
      expect(racingFreshReads, [true, false]);
      expect(preloadCounts(), unusedJoin);
    });

    ({
      Future<http.Request> first,
      Future<http.Request> second,
      void Function(http.Response) replyFirst,
      void Function(http.Response) replySecond
    }) holdRace() {
      final held = holdFirstResponse();
      final base = responder;
      final foreground = Completer<http.Request>();
      final finish = Completer<http.Response>();
      responder = (request) {
        if (requests.length != 2) return base(request);
        foreground.complete(request);
        return finish.future;
      };
      return (
        first: held.started,
        second: foreground.future,
        replyFirst: held.complete,
        replySecond: finish.complete,
      );
    }

    ({
      Future<http.Request> sent,
      bool Function() wasCancelled,
      Future<void> cancelled,
      void Function(http.Response) reply,
    }) holdCancellableRead(int requestNumber) {
      final base = responder;
      final sent = Completer<http.Request>();
      final cancelled = Completer<void>();
      final response = Completer<http.Response>();
      responder = (request) async {
        if (requests.length != requestNumber) return base(request);
        final cancellation = HttpRequestCancellation.current!;
        final release = cancellation.onCancel(() {
          cancelled.complete();
          if (!response.isCompleted) {
            response.completeError(const HttpRequestCancelled());
          }
        });
        sent.complete(request);
        try {
          return await response.future;
        } finally {
          release();
        }
      };
      return (
        sent: sent.future,
        wasCancelled: () => cancelled.isCompleted,
        cancelled: cancelled.future,
        reply: response.complete,
      );
    }

    for (final duringAdmission in [false, true]) {
      test(
          'queue prefetch leaves a replacement probe for the next tap (during admission: $duringAdmission)',
          () async {
        await discover();
        await recommendation();
        expect(requests, hasLength(1));
        final held = holdCancellableRead(2);
        late Future<Video> replacement;
        late http.Request request;
        var checks = 0;
        Future<void> startReplacement() async {
          replacement = MusicStartupBudget.speculate(recommendation);
          request = await held.sent;
        }

        Future<void> replaceDuringAdmission() async {
          if (duringAdmission && ++checks == 2) await startReplacement();
        }

        if (!duringAdmission) await startReplacement();
        final queued = pendingSelection(() => MusicPlaybackTrace.withRole(
            MusicRequestRole.prefetch,
            () => api.getCatalogSongVideo(
                id, primary, tap, replaceDuringAdmission)));
        final joined = await Future.any([
          queued.scheduled.then((_) => true),
          queued.result.then((_) => false),
        ]);
        final release =
            api.retainMusicRecommendation(song, isCurrent: () => true);
        const updated = 'https://inv.example/videoplayback?itag=251';
        held.reply(response(request, stream: updated));
        await replacement;
        final queuedSong = await queued.result;
        expect(joined, isFalse);
        expect(release, isNotNull);
        expect(queuedSong.adaptiveFormats!.single.url, address);
        expect((await select()).adaptiveFormats!.single.url, updated);
        release?.call();
        expect(requests, hasLength(3));
      });
    }

    test('a tap keeps its dispatched Discover request and consumes it once',
        () async {
      final background = HttpRequestCancellation();
      final held = holdCancellableRead(1);
      final probe =
          background.run(() => MusicStartupBudget.speculate(recommendation));
      final request = await held.sent;
      expect(
          api.retainMusicRecommendation(song.copyWith(videoId: 'topicSong02'),
              isCurrent: () => true),
          isNull);
      final release =
          api.retainMusicRecommendation(song, isCurrent: () => true)!;
      background.cancel();
      expect(held.wasCancelled(), isFalse);
      final foreground = withTimer(select, const Duration(milliseconds: 1200));
      await foreground.scheduled;
      held.reply(response(request));
      await probe;
      expect((await foreground.result).playbackSourceId,
          isA<PreparedMusicSource>());
      release();
      expect(requests, hasLength(1));
      expect(freshReads, isEmpty);
      await select();
      expect(requests, hasLength(2));
    });

    test('a session reset retires the selected Discover response', () async {
      final background = HttpRequestCancellation();
      final held = holdCancellableRead(1);
      final probe =
          background.run(() => MusicStartupBudget.speculate(recommendation));
      final cancelled =
          expectLater(probe, throwsA(isA<HttpRequestCancelled>()));
      await held.sent;
      final release =
          api.retainMusicRecommendation(song, isCurrent: () => true)!;
      background.cancel();
      api.clearSessionCaches();
      await cancelled;
      expect(held.wasCancelled(), isTrue);
      release();
      expect(
          (await select()).playbackSourceId, isNot(isA<PreparedMusicSource>()));
      expect(requests, hasLength(2));
    });

    test('a retained Discover response cannot bypass Retry-After', () async {
      final background = HttpRequestCancellation();
      final held = holdCancellableRead(1);
      final probe =
          background.run(() => MusicStartupBudget.speculate(recommendation));
      final deferred =
          expectLater(probe, throwsA(isA<InvidiousServiceError>()));
      final request = await held.sent;
      final release =
          api.retainMusicRecommendation(song, isCurrent: () => true)!;
      background.cancel();
      final foreground = withTimer(select, const Duration(milliseconds: 1200));
      await foreground.scheduled;
      final cooldown = expectLater(
          foreground.result, throwsA(isA<RecordingRetryCooldown>()));
      held.reply(http.Response('', 429,
          request: request, headers: {'retry-after': '30'}));
      await deferred;
      await cooldown;
      release();
      expect(requests, hasLength(1));
    });

    test('a superseded tap retires its retained Discover transport', () async {
      final background = HttpRequestCancellation();
      final held = holdCancellableRead(1);
      final probe =
          background.run(() => MusicStartupBudget.speculate(recommendation));
      final cancelled =
          expectLater(probe, throwsA(isA<HttpRequestCancelled>()));
      await held.sent;
      final release =
          api.retainMusicRecommendation(song, isCurrent: () => true)!;
      background.cancel();
      expect(held.wasCancelled(), isFalse);
      release();
      await cancelled;
      expect(held.wasCancelled(), isTrue);
      expect(
          (await select()).playbackSourceId, isNot(isA<PreparedMusicSource>()));
      expect(requests, hasLength(2));
    });

    test('Discover hands off only cacheable public details on the same route',
        () async {
      final background = HttpRequestCancellation();
      final held = holdCancellableRead(1);
      final probe =
          background.run(() => MusicStartupBudget.speculate(recommendation));
      final request = await held.sent;
      final release =
          api.retainMusicRecommendation(song, isCurrent: () => true)!;
      background.cancel();
      final foreground = withTimer(select, const Duration(milliseconds: 1200));
      await foreground.scheduled;
      held.reply(response(request, headers: {'cache-control': 'no-store'}));
      await probe;
      expect((await foreground.result).playbackSourceId,
          isNot(isA<PreparedMusicSource>()));
      release();
      expect(requests, hasLength(2));
    });

    test('a stalled promoted Discover request yields to fresh details',
        () async {
      final background = HttpRequestCancellation();
      final held = holdCancellableRead(1);
      final probe =
          background.run(() => MusicStartupBudget.speculate(recommendation));
      final cancelled =
          expectLater(probe, throwsA(isA<HttpRequestCancelled>()));
      await held.sent;
      final release =
          api.retainMusicRecommendation(song, isCurrent: () => true)!;
      background.cancel();
      final foreground = withTimer(select, const Duration(milliseconds: 1200));
      await foreground.scheduled;
      foreground.expire();
      expect((await foreground.result).playbackSourceId,
          isNot(isA<PreparedMusicSource>()));
      await cancelled;
      expect(held.wasCancelled(), isTrue);
      expect(racingFreshReads, [true]);
      release();
      expect(requests, hasLength(2));
    });

    test('a catalog timeout aborts only its individual read', () async {
      responder = (request) async => http.Response('[]', 200, request: request);
      final held = holdCancellableRead(1);
      final parent = HttpRequestCancellation();
      Future<List<Object?>> search(int page) =>
          parent.run(() => api.searchMusicPage('song', SearchType.video, page,
              server: primary, beforeRequest: () async {}));
      final timed = withTimer(() => search(1), const Duration(seconds: 15));
      final expired =
          expectLater(timed.result, throwsA(isA<TimeoutException>()));
      await held.sent;
      await timed.scheduled;
      timed.expire();
      await expired;
      await held.cancelled;
      expect(parent.isCancelled, isFalse);
      expect(await search(2), isEmpty);
      expect(requests, hasLength(2));
    });

    for (final browseWins in [true, false]) {
      test('the metadata winner aborts the other transport ($browseWins)',
          () async {
        final browse = holdCancellableRead(1);
        final foreground = holdCancellableRead(2);
        final preparing = prepare();
        final first = await browse.sent;
        final selection = pendingSelection();
        await selection.scheduled;
        selection.expire();
        final second = await foreground.sent;
        if (browseWins) {
          browse.reply(response(first));
        } else {
          foreground.reply(response(second));
        }

        expect(
            (await selection.result).playbackSourceId,
            browseWins
                ? isA<PreparedMusicSource>()
                : isNot(isA<PreparedMusicSource>()));
        final loser = browseWins ? foreground : browse;
        final winner = browseWins ? browse : foreground;
        await loser.cancelled;
        expect(winner.wasCancelled(), isFalse);
        await preparing;
        expect(requests, hasLength(2));
      });
    }

    test('an abandoned foreground observer aborts its held response', () async {
      final read = holdCancellableRead(1);
      final admission = ValueNotifier(true);
      addTearDown(admission.dispose);
      final selected = api.getMusicVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => admission.value,
              onRetry: () {},
              admissionChanges: admission,
              usePreparedMusic: true));
      final stopped = expectLater(selected, throwsStateError);
      await read.sent;
      admission.value = false;
      await read.cancelled;
      await stopped;
      expect(requests, hasLength(1));
    });

    test('coalesced metadata keeps its transport for the surviving selection',
        () async {
      final read = holdCancellableRead(1);
      final first = ValueNotifier(true);
      final second = ValueNotifier(true);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      Future<Video> load(ValueNotifier<bool> active) => api.getMusicVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => active.value,
              admissionChanges: active,
              onRetry: () {},
              usePreparedMusic: true));
      final joined = Completer<void>();
      final trace = MusicPlaybackTrace(
          permitted: () => true,
          write: (line) {
            if (line.contains('cache=sharedRequest')) joined.complete();
          });
      final retired =
          expectLater(trace.run(() => load(first)), throwsStateError);
      final request = await read.sent;
      final surviving = trace.run(() => load(second));
      await joined.future;
      first.value = false;
      await retired;
      expect(read.wasCancelled(), isFalse);
      read.reply(response(request));
      expect((await surviving).videoId, id);
      expect(requests, hasLength(1));
    });

    test('browse invalidation cancels, but a matching selection keeps its read',
        () async {
      final stale = holdCancellableRead(1);
      final matched = holdCancellableRead(2);
      final admission = ValueNotifier(true);
      addTearDown(admission.dispose);
      var selected = false;
      Future<void> preload() => api.preloadMusicMetadata(song,
          isCurrent: () => admission.value,
          canHandoff: () => selected,
          admissionChanges: admission);
      final old = preload();
      await stale.sent;
      admission.value = false;
      await stale.cancelled;
      await old;

      admission.value = true;
      final preparing = preload();
      final request = await matched.sent;
      selected = true;
      admission.value = false;
      final selection = pendingSelection();
      await selection.scheduled;
      expect(matched.wasCancelled(), isFalse);
      matched.reply(response(request));
      expect((await selection.result).playbackSourceId,
          isA<PreparedMusicSource>());
      await preparing;
      expect(requests, hasLength(2));
    });

    test('received Retry-After survives cancellation of the foreground body',
        () async {
      final browse = Completer<http.Response>();
      final first = Completer<http.BaseRequest>();
      final bodyOpened = Completer<void>();
      final bodyRetired = Completer<void>();
      final body = StreamController<List<int>>(onListen: bodyOpened.complete);
      final client = MockClient.streaming((request, _) async {
        requests.add(request.url);
        if (requests.length == 1) {
          first.complete(request);
          final reply = await browse.future;
          return http.StreamedResponse(
              Stream.value(reply.bodyBytes), reply.statusCode,
              request: request);
        }
        HttpRequestCancellation.current!.onCancel(() {
          bodyRetired.complete();
          body.addError(const HttpRequestCancelled());
          unawaited(body.close());
        });
        return http.StreamedResponse(body.stream, 429,
            request: request, headers: {'retry-after': '6'});
      });
      addTearDown(client.close);
      api = Service(httpClient: client, now: () => now);
      final admission = ValueNotifier(true);
      addTearDown(admission.dispose);
      final preparing = prepare();
      final original = await first.future;
      final selection = pendingSelection(() => api.getMusicVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => admission.value,
              admissionChanges: admission,
              onRetry: () {},
              usePreparedMusic: true)));
      final retired = expectLater(selection.result, throwsStateError);
      await selection.scheduled;
      selection.expire();
      await bodyOpened.future;
      expect(api.recordingRetryCooldown(primary), const Duration(seconds: 6));
      admission.value = false;
      await bodyRetired.future;
      browse.complete(response(original));
      await preparing;
      await retired;
      expect(api.recordingRetryCooldown(primary), const Duration(seconds: 6));
      expect(requests, hasLength(2));
    });

    for (final redirect in [true, false]) {
      final late = redirect ? 'redirect' : 'retryable response';
      test('browse can win after dispatch and ignore a late foreground $late',
          () async {
        measurePreloads();
        final held = holdRace();
        final preparing = prepare();
        final first = await held.first;
        final selection = pendingSelection();
        await selection.scheduled;
        selection.expire();
        final second = await held.second;
        expect(freshReads, ['dispatched']);
        const browseUrl = '/videoplayback?sig=browse-winner';
        held.replyFirst(response(first, stream: browseUrl));
        final selected = await selection.result;
        expect(selected.playbackSourceId, isA<PreparedMusicSource>());
        expect(selected.adaptiveFormats?.single.url, browseUrl);
        expect(freshReads, ['dispatched', 'settled']);
        await preparing;
        held.replySecond(redirect
            ? http.Response('', 302,
                request: second, headers: {'location': '/redirected/$id'})
            : http.Response('', 503,
                request: second, headers: {'retry-after': '1'}));
        await Future<void>.delayed(Duration.zero);
        expect(requests, hasLength(2));
        expect(freshReads, ['dispatched', 'settled']);
        expect(preloadCounts(), (
          started: 1,
          readyUsed: 0,
          joined: 1,
          joinedUsed: 1,
          unused: 0,
          pending: 0,
        ));
      });
    }

    for (final retire in [false, true]) {
      test('losing Retry-After applies only to the same session ($retire)',
          () async {
        final held = holdRace();
        final preparing = prepare();
        final first = await held.first;
        final selection = pendingSelection();
        await selection.scheduled;
        selection.expire();
        final second = await held.second;
        held.replyFirst(response(first));
        expect((await selection.result).playbackSourceId,
            isA<PreparedMusicSource>());
        await preparing;
        if (retire) api.clearSessionCaches();
        held.replySecond(http.Response('', 429,
            request: second, headers: {'retry-after': '6'}));
        await Future<void>.delayed(Duration.zero);
        expect(api.recordingRetryCooldown(primary),
            retire ? null : const Duration(seconds: 6));
        if (!retire) {
          await expectLater(select(), throwsA(isA<RecordingRetryCooldown>()));
          expect(requests, hasLength(2));
        }
      });
    }

    test('a foreground private placeholder cannot be masked by browse',
        () async {
      final held = holdRace();
      final preparing = prepare();
      final first = await held.first;
      final selection = pendingSelection();
      final failure = expectLater(
          selection.result, throwsA(isA<PrivateRecordingPlaceholder>()));
      await selection.scheduled;
      selection.expire();
      final second = await held.second;
      held.replySecond(response(second, fields: {'title': privateVideoString}));
      held.replyFirst(response(first));
      await failure;
      await preparing;
      expect(requests, hasLength(2));
    });

    test('a late browse no-store response leaves the foreground read running',
        () async {
      measurePreloads();
      final held = holdRace();
      final preparing = prepare();
      final first = await held.first;
      final selection = pendingSelection();
      await selection.scheduled;
      selection.expire();
      final second = await held.second;
      held.replyFirst(response(first, headers: {'cache-control': 'no-store'}));
      await preparing;
      expect(freshReads, ['dispatched']);
      held.replySecond(response(second));
      expect((await selection.result).playbackSourceId,
          isNot(isA<PreparedMusicSource>()));
      expect(requests, hasLength(2));
      expect(preloadCounts(), unusedJoin);
    });

    for (final fields in [
      {'videoId': 'different01'},
      {'adaptiveFormats': []},
    ]) {
      test('unusable foreground metadata can lose to valid browse ($fields)',
          () async {
        final held = holdRace();
        final preparing = prepare();
        final first = await held.first;
        final selection = pendingSelection();
        await selection.scheduled;
        selection.expire();
        final second = await held.second;
        held.replySecond(response(second, fields: fields));
        held.replyFirst(
            response(first, stream: '/videoplayback?sig=browse-valid'));
        expect((await selection.result).adaptiveFormats?.single.url,
            '/videoplayback?sig=browse-valid');
        expect(requests, hasLength(2));
        await preparing;
      });
    }

    test('a newer selection retires both responses from an earlier race',
        () async {
      const nextId = 'topicSong02';
      final held = holdRace();
      final preparing = prepare();
      final first = await held.first;
      var current = true;
      final selection = pendingSelection(() => api.getMusicVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => current,
              onRetry: () {},
              usePreparedMusic: true)));
      final retired = expectLater(selection.result, throwsStateError);
      await selection.scheduled;
      selection.expire();
      final second = await held.second;
      current = false;
      final next = await api.getMusicVideo(nextId, loadObserver: tap);
      expect(next.videoId, nextId);

      held.replyFirst(response(first, stream: '/videoplayback?sig=retired'));
      held.replySecond(http.Response('', 302,
          request: second, headers: {'location': '/redirected/$id'}));
      await retired;
      await preparing;
      final selectedAgain = await select();
      expect(selectedAgain.adaptiveFormats?.single.url, address);
      expect(requests.map((url) => url.path), [
        '/api/v1/videos/$id',
        '/api/v1/videos/$id',
        '/api/v1/videos/$nextId',
        '/api/v1/videos/$id',
      ]);
    });

    for (final status in [401, 403, 404, 429]) {
      test('live foreground refusal $status takes priority over pending browse',
          () async {
        final held = holdRace();
        final preparing = prepare();
        final first = await held.first;
        final selection = pendingSelection();
        final failure = expectLater(
            selection.result,
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', status)));
        await selection.scheduled;
        selection.expire();
        final second = await held.second;
        held.replySecond(http.Response('', status,
            request: second,
            headers: status == 429 ? {'retry-after': '5'} : const {}));
        await failure;
        held.replyFirst(response(first));
        await preparing;
        expect(requests, hasLength(2));
        if (status == 429) {
          expect(
              api.recordingRetryCooldown(primary), const Duration(seconds: 5));
        }
      });
    }

    test(
        'browse audio callback and later tap share the validated source identity',
        () async {
      final warmed = <Video>[];
      await api.preloadMusicMetadata(song,
          isCurrent: () => true,
          onPrepared: (video, server) {
            expect(server, primary);
            expect(video.playbackConnection?.isAdmitted(db), isTrue);
            warmed.add(video);
          });
      final played = await select();
      expect(warmed.single.playbackSourceId, same(played.playbackSourceId));
      expect(warmed.single.musicMetadata, song.musicMetadata);
      expect(warmed.single.adaptiveFormats?.single.url,
          played.adaptiveFormats?.single.url);
      expect(requests, hasLength(1));
    });

    for (final pending in [true, false]) {
      test(
          'visible opening shares a ${pending ? 'pending' : 'completed'} '
          'recommendation with the next tap', () async {
        final held = holdFirstResponse();
        final probe = MusicStartupBudget.speculate(recommendation);
        final request = await held.started;
        if (!pending) {
          held.complete(response(request));
          await probe;
        }

        final warmed = <Video>[];
        await api.preloadMusicMetadata(song,
            isCurrent: () => true,
            onDispatch: () => fail('The recommendation already dispatched'),
            onPrepared: (video, server) {
              expect(server, primary);
              expect(video.playbackConnection?.isAdmitted(db), isTrue);
              warmed.add(video);
            });
        if (pending) {
          expect(warmed, isEmpty);
          held.complete(response(request));
        }
        final metadata = await probe;
        final source = warmed.single.playbackSourceId;
        expect(source, isA<PreparedMusicSource>());
        expect(api.musicOpeningSource(id, response: metadata), same(source));
        expect(warmed.single.musicMetadata, song.musicMetadata);
        expect(warmed.single.adaptiveFormats!.single.url, address);

        final played = await select();
        expect(played.playbackSourceId, same(source));
        expect(played.adaptiveFormats!.single.url, address);
        expect(api.musicOpeningSource(id), isNull);
        expect(freshReads, isEmpty);
        expect(requests, hasLength(1));
      });

      for (final opening in [false, true]) {
        final kind = opening ? 'opening' : 'metadata request';
        test(
            'recommendation shares a ${pending ? 'pending' : 'completed'} '
            'visible $kind with the next tap', () async {
          final held = holdFirstResponse();
          final warmed = <Video>[];
          final preparing = api.preloadMusicMetadata(song,
              isCurrent: () => true,
              onPrepared: opening ? (video, _) => warmed.add(video) : null);
          final request = await held.started;
          if (!pending) {
            held.complete(response(request));
            await preparing;
          }
          final probe = MusicStartupBudget.speculate(recommendation);
          if (pending) {
            await Future<void>.delayed(Duration.zero);
            expect(requests, hasLength(1));
            held.complete(response(request));
          }
          final metadata = await probe;
          await preparing;
          expect(metadata.adaptiveFormats!.single.url, address);
          if (opening) {
            final source = warmed.single.playbackSourceId;
            expect(source, isA<PreparedMusicSource>());
            expect(
                api.musicOpeningSource(id, response: metadata, selection: song),
                same(source));
            expect((await select()).playbackSourceId, same(source));
          } else {
            expect(api.musicOpeningSource(id), isNull);
            expect(
                (await select()).playbackSourceId, isA<PreparedMusicSource>());
          }
          expect(freshReads, isEmpty);
          expect(requests, hasLength(1));
        });
      }
    }

    test('shared browse metadata preserves HTML-only tracklists', () async {
      responder = (request) async {
        final fields = request.url.queryParameters['fields']?.split(',');
        return response(request, fields: {
          'lengthSeconds': 4500,
          if (fields == null || fields.contains('descriptionHtml'))
            'descriptionHtml':
                '<p>Tracklist:</p><p>0:41 Blue Room<br>6:17 Sundown</p>',
        });
      };
      await prepare();
      final metadata = await MusicStartupBudget.speculate(recommendation);
      expect(requests, hasLength(1));
      expect(isGenreRecordingCollection(metadata), isTrue);
    });

    test('cancelling a joined probe leaves the visible lookup for a tap',
        () async {
      final held = holdFirstResponse();
      final preparing = prepare();
      final request = await held.started;
      final owner = HttpRequestCancellation();
      final probe =
          owner.run(() => MusicStartupBudget.speculate(recommendation));
      final stopped = expectLater(probe, throwsA(isA<HttpRequestCancelled>()));
      await Future<void>.delayed(Duration.zero);
      owner.cancel();
      final detached = await Future.any([
        stopped.then((_) => true),
        Future<bool>.delayed(Duration.zero, () => false),
      ]);
      held.complete(response(request));
      await preparing;
      await stopped;
      expect(detached, isTrue);
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(requests, hasLength(1));
    });

    test('visible opening drops a joined response when the row leaves view',
        () async {
      final held = holdFirstResponse();
      final probe = MusicStartupBudget.speculate(recommendation);
      final request = await held.started;
      var visible = true;
      final warmed = <Video>[];
      await api.preloadMusicMetadata(song,
          isCurrent: () => visible,
          onPrepared: (video, _) => warmed.add(video));
      visible = false;
      held.complete(response(request));
      await probe;
      expect(warmed, isEmpty);
      expect(api.musicOpeningSource(id), isNull);
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(requests, hasLength(1));
    });

    for (final resumed in [true, false]) {
      test(
          'visible opening cannot reuse a recommendation after a privacy pause '
          'with recording ${resumed ? 'resumed' : 'still paused'}', () async {
        final held = holdFirstResponse();
        final probe = MusicStartupBudget.speculate(recommendation);
        final cancelled =
            expectLater(probe, throwsA(isA<HttpRequestCancelled>()));
        final request = await held.started;
        final warmed = <Video>[];
        await api.preloadMusicMetadata(song,
            isCurrent: () => true, onPrepared: (video, _) => warmed.add(video));
        await db.setMusicHistoryRecordingPaused(true);
        if (resumed) await db.setMusicHistoryRecordingPaused(false);
        held.complete(response(request));
        await cancelled;
        if (!resumed) await db.setMusicHistoryRecordingPaused(false);
        expect(warmed, isEmpty);
        expect(api.musicOpeningSource(id), isNull);
        expect((await select()).playbackSourceId,
            isNot(isA<PreparedMusicSource>()));
        expect(requests, hasLength(2));
      });
    }

    test('browse audio skips only a complete cache usable for this quality',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final platform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = platform);
      const channel = MethodChannel('videre/proxy');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final inspected = <String>[];
      var qualityMatches = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'cachedMusicForPlayback');
        inspected.add(call.arguments['preference'] as String);
        return qualityMatches
            ? {
                'videoId': id,
                'title': 'Song',
                'artist': 'Artist',
                'lengthSeconds': 60,
                'rendition': 'a' * 64,
              }
            : null;
      });
      final offered = <Video>[];
      Future<void> preload() => api.preloadMusicMetadata(song,
          isCurrent: () => true, onPrepared: (video, _) => offered.add(video));
      await preload();
      expect(requests, isEmpty);
      expect(offered, isEmpty);

      qualityMatches = false;
      await preload();
      expect(inspected, hasLength(2));
      expect(requests, hasLength(1));
      expect(offered, hasLength(1));
    });

    for (final policy in ['private, no-store', 'max-age=0']) {
      test('a pending response with $policy needs a foreground read', () async {
        measurePreloads();
        final held = holdFirstResponse();
        final preparing = prepare();
        final first = await held.started;
        final selection = pendingSelection();
        await selection.scheduled;
        held.complete(response(first, headers: {'cache-control': policy}));
        expect((await selection.result).playbackSourceId,
            isNot(isA<PreparedMusicSource>()));
        await preparing;
        expect(requests, hasLength(2));
        expect(preloadCounts(), unusedJoin);
      });
    }

    test('a foreground cancellation during the join spends no new request',
        () async {
      final held = holdFirstResponse();
      var selected = true;
      final preparing = prepare();
      final first = await held.started;
      final selection = pendingSelection(() => api.getMusicVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => selected,
              onRetry: () {},
              usePreparedMusic: true)));
      final rejection = expectLater(selection.result, throwsStateError);
      await selection.scheduled;
      selected = false;
      held.complete(response(first, stream: '/videoplayback?sig=obsolete'));
      await rejection;
      await preparing;
      expect(requests, hasLength(1));
      expect((await select()).adaptiveFormats!.single.url, address);
      expect(requests, hasLength(2));
    });

    test('lost browse admission forbids a pending handoff', () async {
      final held = holdFirstResponse();
      var permitted = true;
      final preparing = api.preloadMusicMetadata(song,
          isCurrent: () => permitted, canHandoff: () => permitted);
      final first = await held.started;
      final selection = pendingSelection();
      await selection.scheduled;
      permitted = false;
      held.complete(response(first, stream: '/videoplayback?sig=revoked'));
      expect((await selection.result).adaptiveFormats!.single.url, address);
      await preparing;
      expect(requests, hasLength(2));
    });

    test('server cooldown arriving during the join stops new requests',
        () async {
      final held = holdFirstResponse();
      final preparing = prepare();
      final first = await held.started;
      final selection = pendingSelection();
      final rejection =
          expectLater(selection.result, throwsA(isA<RecordingRetryCooldown>()));
      await selection.scheduled;
      held.complete(http.Response('', 429,
          request: first, headers: {'retry-after': '3'}));
      await rejection;
      await preparing;
      expect(requests, hasLength(1));
    });

    test('a claimed request cannot redirect after the row loses admission',
        () async {
      final held = holdFirstResponse();
      var rowActive = true;
      final preparing = api.preloadMusicMetadata(song,
          isCurrent: () => rowActive, canHandoff: () => true);
      final first = await held.started;
      rowActive = false;
      final selection = pendingSelection();
      await selection.scheduled;
      held.complete(http.Response('', 302,
          request: first, headers: {'location': '/redirected/$id'}));
      expect((await selection.result).playbackSourceId,
          isNot(isA<PreparedMusicSource>()));
      await preparing;
      expect(requests.map((url) => url.path),
          ['/api/v1/videos/$id', '/api/v1/videos/$id']);
    });

    for (final lateRedirect in [true, false]) {
      final reply = lateRedirect ? 'redirect' : 'success';
      test('a late preload $reply cannot affect a fresh request', () async {
        const nextId = 'topicSong02';
        final firstRequest = Completer<http.Request>();
        final nextRequest = Completer<http.Request>();
        final overdue = Completer<http.Response>();
        final newer = Completer<http.Response>();
        responder = (request) async {
          if (requests.length == 1) {
            firstRequest.complete(request);
            return overdue.future;
          }
          if (requests.length == 2 && request.url.path.endsWith(nextId)) {
            nextRequest.complete(request);
            return newer.future;
          }
          return response(request);
        };
        final timed = withTimer(prepare, const Duration(seconds: 15));
        final first = await firstRequest.future;
        timed.expire();
        await timed.result;
        final next = prepare(song.copyWith(videoId: nextId));
        final second = await nextRequest.future;

        overdue.complete(lateRedirect
            ? http.Response('', 302,
                request: first, headers: {'location': '/redirected/$id'})
            : response(first, stream: '/videoplayback?sig=stale'));
        await Future<void>.delayed(Duration.zero);
        expect(requests.map((uri) => uri.path),
            ['/api/v1/videos/$id', '/api/v1/videos/$nextId']);

        newer.complete(response(second));
        await next;
        final nextSelection =
            await api.getMusicVideo(nextId, loadObserver: tap);
        expect(nextSelection.playbackSourceId, isA<PreparedMusicSource>());
        final freshSelection = await select();
        expect(
            freshSelection.playbackSourceId, isNot(isA<PreparedMusicSource>()));
        expect(freshSelection.adaptiveFormats!.single.url, address);
        expect(requests.map((uri) => uri.path), [
          '/api/v1/videos/$id',
          '/api/v1/videos/$nextId',
          '/api/v1/videos/$id'
        ]);
      });
    }

    test('an unsuccessful preload releases its expired marker', () async {
      responder = (request) async => http.Response('', 404, request: request);
      final timed = withTimer(prepare, const Duration(seconds: 30));
      await timed.result;
      await prepare();
      expect(requests, hasLength(1));

      timed.expire();
      await prepare();
      expect(requests, hasLength(2));
    });

    test('focused preload refuses a cross-origin redirect', () async {
      responder = (request) async => requests.length == 1
          ? http.Response('', 302, request: request, headers: {
              'location': 'https://outside.example/api/v1/videos/$id'
            })
          : response(request);
      await prepare();
      expect(requests.map((uri) => uri.host), ['inv.example']);
      expect(
          (await select()).playbackSourceId, isNot(isA<PreparedMusicSource>()));
      expect(requests.map((uri) => uri.host), ['inv.example', 'inv.example']);
    });

    test('a profile change retires a pending same-origin redirect', () async {
      final nextProfile = await db.createProfile('Another listener');
      await db.forProfile(nextProfile.id).upsertServer(Server(
          url: 'https://other.example',
          profileId: nextProfile.id,
          inUse: true));
      final started = Completer<http.Request>();
      final reply = Completer<http.Response>();
      responder = (request) async {
        if (requests.length != 1) return response(request);
        started.complete(request);
        return reply.future;
      };

      final preparing = prepare();
      final original = await started.future;
      await db.useProfile(nextProfile.id);
      reply.complete(http.Response('', 302,
          request: original, headers: {'location': '/redirected/$id'}));
      await preparing;
      expect(requests.map((uri) => uri.host), ['inv.example']);
      expect(
          (await select()).playbackSourceId, isNot(isA<PreparedMusicSource>()));
      expect(requests.map((uri) => uri.host), ['inv.example', 'other.example']);
    });

    for (final ranked in [true, false]) {
      test(
          'a late failure only disqualifies a ranked Music backup '
          '(ranked=$ranked)', () async {
        const backup = Server(id: 'other', url: 'https://backup.example');
        await db.upsertServer(backup);
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(backups: [
              ranked
                  ? InstanceActivityPreferences.bestSaved
                  : InstanceActivityPreferences.choiceId(backup)
            ]));
        final plan = await ActivityInstanceRoute.resolve(
            db, InstanceActivity.music,
            publicContent: true);
        final target = plan.backups.single;
        expect(target.accountId, backup.accountId);
        for (var sample = 0; sample < 3; sample++) {
          BackendPlayback(primary,
                  health: api.backendHealth,
                  reliabilityOwner: db,
                  metadataActivity: InstanceActivity.music)
              .recordSuccess(
                  metadataLatency: const Duration(milliseconds: 350));
        }
        final started = Completer<void>();
        final release = Completer<void>();
        responder = (request) async {
          if (request.url.origin == primary.url) {
            started.complete();
            await release.future;
          }
          return response(request);
        };
        final timed = withTimer(
            () => MusicStartupBudget().run(() => MusicPlaybackTrace(
                    permitted: () => false, write: (_) {})
                .run(() => api.getActivityVideo(id, plan, loadObserver: tap))),
            const Duration(milliseconds: 950));
        await started.future;
        await timed.scheduled.timeout(const Duration(seconds: 2));
        api.backendHealth.recordInstanceStartupFailure(target);
        now = now.add(const Duration(milliseconds: 950));
        timed.expire();
        await Future<void>.delayed(Duration.zero);
        release.complete();
        final loaded = await timed.result;
        expect(loaded.playbackConnection?.isInstanceFallback, !ranked);
        expect(requests.map((uri) => uri.origin),
            [primary.url, if (!ranked) backup.url]);
      });
    }

    for (final (status, retryAfter, useBackup) in [
      (503, null, true),
      (429, null, false),
      (429, '60', false),
      (503, '60', false),
    ]) {
      test(
          'selected Music metadata uses named backup only for eligible failure '
          '($status, Retry-After=$retryAfter)', () async {
        const backup = Server(id: 'other', url: 'https://backup.example');
        await db.upsertServer(backup);
        await InstanceActivityPreferences.save(
            db,
            InstanceActivity.music,
            InstanceActivityPreference(
                backups: [InstanceActivityPreferences.choiceId(backup)]));
        final route = await ActivityInstanceRoute.resolve(
            db, InstanceActivity.music,
            publicContent: true);
        expect(route.peekNextBackup()?.accountId, backup.accountId);

        responder = (request) async => request.url.origin == primary.url
            ? http.Response('{"error":"Unavailable"}', status,
                request: request,
                headers: {
                    if (retryAfter != null) 'retry-after': retryAfter,
                  })
            : response(request);
        final attempts = <BackendPlayback>[];
        final selected = MusicPlaybackTrace(permitted: () => false).run(() =>
            MusicStartupBudget().run(() => api.getActivityVideo(id, route,
                onBackendRequest: attempts.add,
                loadObserver:
                    VideoLoadObserver(isCurrent: () => true, onRetry: () {}))));
        if (useBackup) {
          final loaded = await selected;
          expect(loaded.playbackConnection?.isInstanceFallback, isTrue);
          expect(loaded.playbackConnection?.server.accountId, backup.accountId);
          expect(loaded.playbackConnection?.activityRoute, same(route));
          expect(loaded.videoId, id);
        } else {
          await expectLater(
              selected,
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'status', status)));
          expect(route.peekNextBackup()?.accountId, backup.accountId);
        }
        expect(requests.map((uri) => uri.origin),
            [primary.url, if (useBackup) backup.url]);
        expect(attempts.map((request) => request.server.accountId),
            [primary.accountId, if (useBackup) backup.accountId]);
        expect(await db.getCurrentlySelectedServer(), primary);
        expect(api.recordingRetryCooldown(primary),
            retryAfter == null ? isNull : const Duration(seconds: 60));
      });
    }

    test('a prepared Music tap retains its configured backup plan', () async {
      const backup = Server(id: 'other', url: 'https://backup.example');
      await db.upsertServer(backup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              backups: [InstanceActivityPreferences.choiceId(backup)]));
      await prepare();
      final route = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      final loaded = await MusicPlaybackTrace(permitted: () => false)
          .run(() => api.getActivityVideo(id, route, loadObserver: tap));
      expect(loaded.playbackSourceId, isA<PreparedMusicSource>());
      expect(loaded.playbackConnection?.activityRoute, same(route));
      expect(route.peekNextBackup()?.accountId, backup.accountId);
      expect(requests.map((uri) => uri.origin), [primary.url]);

      final recovered = await api.fetchPlaybackInstanceFallback(
          loaded.preservingMusicMetadataFrom(song),
          isCurrent: () => true);
      expect(recovered?.playbackConnection?.isInstanceFallback, isTrue);
      expect(recovered?.playbackConnection?.server.accountId, backup.accountId);
      expect(requests.map((uri) => uri.origin), [primary.url, backup.url]);
    });

    test('focused preload observes 429 without retry or backup hunting',
        () async {
      const backup = Server(url: 'https://backup.example');
      await db.upsertServer(backup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              backups: [InstanceActivityPreferences.choiceId(backup)]));
      responder = (request) async => http.Response('', 429,
          headers: {'retry-after': '1'}, request: request);
      await prepare();
      await prepare(song.copyWith(videoId: 'topicSong02'));
      expect(requests, hasLength(1));
      expect(api.recordingRetryCooldown(primary), const Duration(seconds: 1));
    });

    for (final gatewayAccessError in [false, true]) {
      final source = gatewayAccessError ? 'gateway access' : 'instance outage';
      test('focused preload classifies NerdVPN 503 from $source', () async {
        const nerdVpn = Server(url: 'https://invidious.nerdvpn.de');
        await db.upsertServer(nerdVpn);
        await db.useServer(nerdVpn);
        primary = await db.getCurrentlySelectedServer();
        responder = (request) async => http.Response(
              jsonEncode(
                  {'error': gatewayAccessError ? 'unavailable' : 'busy'}),
              503,
              headers: {'retry-after': '2'},
              request: request,
            );
        await prepare();
        await prepare(song.copyWith(videoId: 'topicSong02'));
        expect(requests, hasLength(gatewayAccessError ? 2 : 1));
        expect(api.recordingRetryCooldown(primary),
            gatewayAccessError ? isNull : const Duration(seconds: 2));
      });
    }

    test(
        'session changes, revoked grants, ordinary reload and expiry require fresh details',
        () async {
      await discover();
      api.clearSessionCaches();
      await select();
      mockMediaCompanionTransport();
      const origin = 'https://companion.example';
      primary =
          await db.setMediaCompanionOrigin(primary, origin, enabled: true);
      await discover();
      primary =
          await db.setMediaCompanionOrigin(primary, origin, enabled: false);
      await select();
      await discover();
      await api.getMusicVideo(id);
      await select();
      await discover();
      now = now.add(const Duration(seconds: 30));
      await select();
      expect(requests, hasLength(9));
    });

    Future<void> fillDiscoveryWindow() async {
      for (var i = 2; i <= 17; i++) {
        await discover('topicSong${i.toString().padLeft(2, '0')}');
      }
    }

    test('Play all moves only four prepared songs and preserves expiry',
        () async {
      final ids = [
        for (var i = 1; i <= 17; i++) 'topicSong${i.toString().padLeft(2, '0')}'
      ];
      for (final songId in ids.take(16)) {
        await discover(songId);
      }
      now = now.add(const Duration(seconds: 14));
      api.prioritizePreparedMusic(ids);
      await discover(ids.last);
      expect(requests, hasLength(17));
      await api.getMusicVideo(ids[4], loadObserver: tap);
      expect(requests, hasLength(18));
      expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
      expect(requests, hasLength(18));
      now = now.add(const Duration(seconds: 16));
      await api.getMusicVideo(ids[1], loadObserver: tap);
      expect(requests, hasLength(19));
    });

    for (final returning in [false, true]) {
      test(
          'the visible Discover song survives new checks (returning: $returning)',
          () async {
        final previous = service;
        service = api;
        addTearDown(() => service = previous);
        final complete = Completer<void>();
        final proof = MusicRecommendationPlayability.installForTesting(db,
            primary: primary, preflight: (video, _, __) async {
          await discover(video.videoId);
          return true;
        });
        if (returning) {
          await proof.filter([song], toVideo: (v) => v, discovery: true);
          for (var i = 2; i <= 16; i++) {
            await discover('topicSong${i.toString().padLeft(2, '0')}');
          }
        }
        final songs = [
          song,
          for (var i = returning ? 17 : 2; i <= 18; i++)
            song.copyWith(videoId: 'topicSong${i.toString().padLeft(2, '0')}'),
        ];
        var checked = 0;
        final queue = MusicDiscoveryChecks(proof, () => true, (_) {
          if (++checked == songs.length - (returning ? 1 : 0)) {
            complete.complete();
          }
        });
        addTearDown(queue.cancel);
        queue.update(songs, catalogBusy: false);
        await complete.future;
        expect(requests, hasLength(18));
        expect((await select()).playbackSourceId, isA<PreparedMusicSource>());
        expect(requests, hasLength(18));
      });
    }

    test('Play all recency releases normally under a newer page', () async {
      await discover();
      api.prioritizePreparedMusic([id]);
      await fillDiscoveryWindow();
      await select();
      expect(requests, hasLength(18));
    });

    test('discovery evicts the oldest unprotected detail before a warm opening',
        () async {
      final warmed = <Video>[];
      await api.preloadMusicMetadata(song,
          isCurrent: () => true, onPrepared: (video, _) => warmed.add(video));
      final source = warmed.single.playbackSourceId;
      expect(source, isA<PreparedMusicSource>());
      await fillDiscoveryWindow();
      expect((await select()).playbackSourceId, same(source));
      expect(freshReads, isEmpty);
      expect(requests, hasLength(17));
      await api.getMusicVideo('topicSong02', loadObserver: tap);
      expect(requests, hasLength(18));
    });

    test('details have a bounded window and evict the oldest recording',
        () async {
      await discover();
      await fillDiscoveryWindow();
      await select();
      await api.getMusicVideo('topicSong17', loadObserver: tap);
      expect(requests, hasLength(18));
    });

    test(
        'only public, playable responses with unexpired permitted URLs are reused',
        () async {
      for (final (headers, fields, stream)
          in <(Map<String, String>, Map<String, Object?>, String)>[
        ({'cache-control': 'no-store'}, {}, address),
        ({'cache-control': 'no-cache'}, {}, address),
        ({'cache-control': 'max-age=1'}, {}, address),
        ({'expires': 'Sun, 01'}, {}, address),
        ({'vary': '*'}, {}, address),
        ({}, {'isListed': false}, address),
        ({}, {'isListed': null}, address),
        ({}, {'adaptiveFormats': []}, address),
        ({}, {}, 'https://blocked.example/audio'),
        ({}, {}, '/videoplayback?expire=100'),
        ({}, {}, '/videoplayback?expire=&sig=test'),
      ]) {
        requests.clear();
        responder = (request) async =>
            response(request, headers: headers, fields: fields, stream: stream);
        await discover();
        now = now.add(const Duration(seconds: 1));
        await select();
        expect(requests, hasLength(2));
        await discover();
        now = now.add(const Duration(seconds: 1));
        await recommendation();
        expect(requests, hasLength(4));
      }
    });
  });

  group('Invidious request handling', () {
    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      await db.upsertServer(const Server(url: 'https://inv.example'));
    });
    tearDown(() => db.close());

    test('bodyless video GET requests JSON without a Content-Type', () async {
      final client = MockClient((request) async {
        expect(request.headers['Accept'], 'application/json');
        expect(request.headers.containsKey('Content-Type'), isFalse);
        return http.Response('{"videoId":"video-id"}', 200);
      });
      await Service(httpClient: client).getVideo('video-id');
    });

    test('projected Watch playback admits source fields before optional work',
        () async {
      const id = 'project1111';
      final calls = <Uri>[];
      final original = service;
      final client = MockClient((request) async {
        calls.add(request.url);
        if (request.url.host == 'sponsor.ajay.app') {
          return http.Response(
              '{"titles":[{"title":"Branded"}],"thumbnails":[]}', 200);
        }
        final fields = request.url.queryParameters['fields']!.split(',');
        if (fields.contains('recommendedVideos')) {
          expect(fields, isNot(contains('adaptiveFormats')));
          return http.Response(
              jsonEncode({
                'videoId': id,
                'title': 'Original',
                'isListed': true,
                'description': 'Full description',
                'recommendedVideos': [
                  {'videoId': 'related', 'title': 'Same instance'},
                  {
                    'videoId': 'private',
                    'title': Video.privatePlaceholderTitle
                  },
                ],
              }),
              200,
              request: request);
        }
        expect(
            fields,
            containsAll([
              'title',
              'author',
              'authorId',
              'authorUrl',
              'isListed',
              'paid',
              'premium',
              'liveNow',
              'isUpcoming',
              'premiereTimestamp',
              'isShort',
              'lengthSeconds',
              'captions',
              'storyboards',
              'adaptiveFormats',
              'formatStreams',
              'dashUrl',
              'hlsUrl',
              'musicMetadata',
            ]));
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Original',
              'author': 'Original channel',
              'authorId': 'channel',
              'isListed': true,
              'dashUrl': '/api/manifest/dash/id/$id',
              'captions': [
                {'label': 'English', 'url': '/api/v1/captions/$id'},
              ],
            }),
            200,
            request: request);
      });
      final api = service = Service(httpClient: client);
      addTearDown(() {
        service = original;
        client.close();
      });
      await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
      late WatchDetailsLoader details;
      final video = await api.getVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => true,
              onRetry: () {},
              onWatchDetails: (load) => details = load));
      expect(calls, hasLength(1));
      expect(video.title, 'Original');
      expect(video.authorId, 'channel');
      expect(video.canRoutePublicly, isTrue);
      expect(video.captions.single.label, 'English');
      expect(video.dashUrl, isNotNull);
      expect(video.playbackSourceId, isNotNull);
      expect(video.recommendedVideos, isEmpty);

      expect(await details(isCurrent: () => false), isNull);
      expect(calls, hasLength(1));
      final display = (await details(isCurrent: () => true))!;
      expect(display.title, 'Branded');
      expect(display.description, 'Full description');
      expect(display.recommendedVideos.single.title, 'Same instance');
      expect(display.recommendedVideos.single.watchSource, isNotNull);
      expect(display.dashUrl, isNull);
      expect(calls.map((uri) => uri.host),
          ['inv.example', 'inv.example', 'sponsor.ajay.app']);
    });

    for (final rejectsFields in [true, false]) {
      test(
          'projected Watch reuses full details (rejects fields: $rejectsFields)',
          () async {
        const id = 'project1111';
        final queries = <String?>[];
        final client = MockClient((request) async {
          final fields = request.url.queryParameters['fields'];
          queries.add(fields);
          if (rejectsFields && fields != null) {
            return http.Response('{"error":"Invalid field selection"}', 400,
                request: request);
          }
          return http.Response(
              '{"videoId":"$id","title":"Watch","isListed":true,'
              '"description":"Kept","recommendedVideos":[]}',
              200,
              request: request);
        });
        addTearDown(client.close);
        final api = Service(httpClient: client);
        late WatchDetailsLoader details;
        final video = await api.getVideo(id,
            loadObserver: VideoLoadObserver(
                isCurrent: () => true,
                onRetry: () {},
                onWatchDetails: (load) => details = load));
        expect(video.description, isNull);
        expect(video.title, 'Watch');
        expect((await details(isCurrent: () => true))?.description, 'Kept');
        expect(queries, hasLength(rejectsFields ? 2 : 1));
        if (rejectsFields) expect(queries.last, isNull);
      });
    }

    test('projected Watch preserves an explicit access refusal', () async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response('{"error":"Unsupported fields"}', 403,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      await expectLater(
          api.getVideo('project1111',
              loadObserver: VideoLoadObserver(
                  isCurrent: () => true,
                  onRetry: () => fail('Access refusals cannot be retried'),
                  onWatchDetails: (_) => fail('No source was admitted'))),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 403)));
      expect(calls, 1);
    });

    test('projected Watch retires details after a session clears', () async {
      const id = 'project1111';
      final ready = Completer<void>();
      final response = Completer<http.Response>();
      final client = MockClient((request) async {
        if (request.url.queryParameters['fields']!
            .contains('recommendedVideos')) {
          ready.complete();
          return response.future;
        }
        return http.Response('{"videoId":"$id","title":"Original"}', 200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      late WatchDetailsLoader details;
      await api.getVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => true,
              onRetry: () {},
              onWatchDetails: (load) => details = load));
      final pending = details(isCurrent: () => true);
      await ready.future;
      api.clearSessionCaches();
      response.complete(http.Response(
          '{"videoId":"$id","title":"Original","description":"Stale"}', 200));
      expect(await pending, isNull);
    });

    test('projected Watch details retain the approved shared backup account',
        () async {
      const id = 'project1111';
      final primary = (await db.getCurrentlySelectedServer())
          .copyWith(customHeaders: {'X-Instance': 'primary'});
      await db.upsertServer(primary);
      final profile = await db.createProfile('Backup owner');
      final owner = db.forProfile(profile.id);
      final backup = Server(
          id: 'shared-watch',
          profileId: profile.id,
          url: 'https://backup.example',
          customHeaders: {'X-Instance': 'backup'});
      await owner.upsertServer(backup);
      await PlaybackInstanceFallback.saveSharing(owner, true);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              backups: [PlaybackInstanceFallback.choiceId(db, backup)]));
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final source = BackendPlayback(primary, activityRoute: plan);
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        expect(request.url.host, 'backup.example');
        expect(request.headers['X-Instance'], 'backup');
        final projected = request.url.queryParameters['fields']!
            .contains('recommendedVideos');
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Original',
              'isListed': true,
              if (projected) 'description': 'From backup',
              if (!projected) 'dashUrl': '/api/manifest/dash/id/$id',
            }),
            200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      late WatchDetailsLoader details;
      final video = await api.fetchWatchPlaybackInstanceFallback(
          Video(videoId: id, isListed: true, playbackConnection: source),
          isCurrent: () => true,
          onWatchDetails: (load) => details = load);
      expect(video?.playbackConnection?.server.profileId, profile.id);
      expect(video?.dashUrl, isNotNull);
      expect(requests, hasLength(1));
      expect(
          (await details(isCurrent: () => true))?.description, 'From backup');
      await PlaybackInstanceFallback.saveSharing(owner, false);
      expect(await details(isCurrent: () => true), isNull);
      expect(requests, hasLength(2));
    });

    test('projected Watch details observes an optional read cooldown',
        () async {
      const id = 'project1111';
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.queryParameters['fields']!
            .contains('recommendedVideos')) {
          return http.Response('', 429,
              headers: {'retry-after': '60'}, request: request);
        }
        return http.Response(
            '{"videoId":"$id","title":"Watch","isListed":true}', 200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => DateTime.utc(2026));
      late WatchDetailsLoader details;
      final video = await api.getVideo(id,
          loadObserver: VideoLoadObserver(
              isCurrent: () => true,
              onRetry: () {},
              onWatchDetails: (load) => details = load));
      expect(await details(isCurrent: () => true), isNull);
      expect(api.recordingRetryCooldown(video.playbackConnection!.server),
          const Duration(seconds: 60));
      expect(await details(isCurrent: () => true), isNull);
      expect(requests, hasLength(2));
    });

    test(
        'selected Music projects playback while discovery still returns related',
        () async {
      const id = 'project1111';
      final queries = <String?>[];
      final client = MockClient((request) async {
        queries.add(request.url.queryParameters['fields']);
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Original',
              'author': 'Artist - Topic',
              'authorId': 'channel',
              'authorUrl': '/channel/channel',
              'isListed': true,
              'lengthSeconds': 180,
              'description': 'Original description',
              'musicMetadata': {'title': 'Song', 'artist': 'Artist'},
              'adaptiveFormats': [
                {
                  'itag': 140,
                  'type': 'audio/mp4',
                  'url': '/videoplayback?id=$id'
                },
              ],
              'recommendedVideos': [
                {'videoId': 'relatedSong', 'title': 'Related song'},
              ],
            }),
            200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final trace = MusicPlaybackTrace(permitted: () => false);
      final video = await trace.run(() => api.getMusicVideo(id,
          loadObserver:
              VideoLoadObserver(isCurrent: () => true, onRetry: () {})));
      expect(
          queries.single!.split(','),
          containsAll(
              ['musicMetadata', 'description', 'authorId', 'captions']));
      expect(queries.single, isNot(contains('recommendedVideos')));
      expect(video.musicMetadata?.artist, 'Artist');
      expect(video.authorId, 'channel');
      expect(video.description, 'Original description');
      expect(video.adaptiveFormats?.single.itag, '140');
      expect(video.recommendedVideos, isEmpty);
      final catalog = await api.getDiscoveryVideoMetadata(id,
          serverOverride: await db.getCurrentlySelectedServer());
      expect(catalog.recommendedVideos.single.videoId, 'relatedSong');
      expect(queries.last, isNull);
      api.clearSessionCaches();
    });

    test('malformed stream rows retain the recording and report a typed fault',
        () async {
      const id = 'firstsong01';
      final client = MockClient((request) async => http.Response(
          jsonEncode({
            'videoId': id,
            'adaptiveFormats': [
              {'url': 'private-signed-field', 'itag': {}},
            ],
          }),
          200,
          request: request));
      addTearDown(client.close);
      final lines = <String>[];
      final trace = MusicPlaybackTrace(permitted: () => true, write: lines.add);
      final video =
          await trace.run(() => Service(httpClient: client).getMusicVideo(id));
      expect(video.videoId, id);
      expect(video.adaptiveFormats, isEmpty);
      expect(lines.where((line) => line.contains('stage=streams')).single,
          contains('fault=invalidMetadata'));
      expect(lines.join(' '), isNot(contains(id)));
      expect(lines.join(' '), isNot(contains('private-signed-field')));
    });

    test('Music and Watch retain the actual status of a private placeholder',
        () async {
      var id = 'firstsong01';
      final client = MockClient((request) async => http.Response(
          jsonEncode({'videoId': id, 'title': '[Private video]'}), 200,
          request: request));
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final selected = await db.getCurrentlySelectedServer();
      final raw =
          await api.getCatalogSongVideo(id, selected, null, () async {});
      expect(raw.title, '[Private video]');
      final privatePlaceholder = throwsA(isA<PrivateRecordingPlaceholder>()
          .having((e) => e.statusCode, 'actual HTTP status', 200)
          .having(canOfferRecordingBackupFor, 'offers backup', false)
          .having(isUnavailableMusicVideo, 'unavailable upload', false));
      await expectLater(api.getMusicVideo(id), privatePlaceholder);
      await expectLater(
          api.getVideo(id,
              loadObserver:
                  VideoLoadObserver(isCurrent: () => true, onRetry: () {})),
          privatePlaceholder);
      id = 'secondsong2';
      await expectLater(
          api.getMusicVideo('firstsong01'), throwsA(isA<FormatException>()));
    });

    for (final musicFirst in [true, false]) {
      test(
          'a shared unavailable response only retries for Watch '
          '(Music first: $musicFirst)', () async {
        const id = 'topicSong01';
        final attached = Completer<void>();
        final retry = Completer<void>();
        var readers = 0;
        var calls = 0;
        var watchRetries = 0;
        void onRequest(BackendPlayback request) {
          if (++readers == 2) attached.complete();
        }

        final client = MockClient((request) async {
          final first = ++calls == 1;
          await attached.future;
          const headers = {'content-type': 'application/json'};
          if (first) {
            return http.Response('{"error":"This video is unavailable"}', 500,
                request: request, headers: headers);
          }
          await retry.future;
          return http.Response('{"videoId":"$id"}', 200,
              request: request, headers: headers);
        });
        addTearDown(client.close);
        final api = Service(httpClient: client, wait: (_) async {});
        Future<void> music() => expectLater(
            api.getMusicVideo(id,
                onBackendRequest: onRequest,
                loadObserver: VideoLoadObserver(
                    isCurrent: () => true,
                    onRetry: () => fail('Music retried the missing upload'))),
            throwsA(isA<InvidiousServiceError>()
                .having(isUnavailableMusicVideo, 'unavailable', true)));
        Future<Video> watch() => api.getVideo(id,
            onBackendRequest: onRequest,
            loadObserver: VideoLoadObserver(
                isCurrent: () => true, onRetry: () => watchRetries++));

        final first = musicFirst ? music() : null;
        final video = watch();
        try {
          await (first ?? music()).timeout(const Duration(seconds: 3));
        } finally {
          retry.complete();
        }
        expect((await video).videoId, id);
        expect((calls, watchRetries), (2, 1));
      });
    }

    test('unscoped Music skips a same-route retry only for a missing upload',
        () async {
      const id = 'topicSong01';
      var body = '{"error":"This video is unavailable"}';
      var calls = 0;
      var retries = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response(body, 500,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, wait: (_) async {});
      final observer =
          VideoLoadObserver(isCurrent: () => true, onRetry: () => retries++);
      final failure = throwsA(isA<InvidiousServiceError>()
          .having((error) => error.statusCode, 'HTTP status', 500));

      await expectLater(api.getMusicVideo(id, loadObserver: observer), failure);
      expect((calls, retries), (1, 0));
      await expectLater(api.getVideo(id, loadObserver: observer), failure);
      expect((calls, retries), (3, 1));
      body = '{"error":"Temporarily unavailable"}';
      await expectLater(api.getMusicVideo(id, loadObserver: observer), failure);
      expect((calls, retries), (5, 2));
    });

    for (final (body, type, status, availableBackup, unavailable) in [
      ('', 'text/plain', 404, true, false),
      ('<html>Not found</html>', 'text/html', 404, true, false),
      ('{"error":"Video unavailable"}', 'application/json', 404, false, true),
      (
        '{"error":"This video is private"}',
        'application/json',
        404,
        false,
        false
      ),
      ('', 'text/plain', 429, false, false),
    ]) {
      test('Music and Watch preserve HTTP $status from $type ($body)',
          () async {
        const id = 'topicSong01';
        var calls = 0;
        final client = MockClient((request) async {
          calls++;
          expect(request.url.path, '/api/v1/videos/$id');
          return http.Response(body, status, request: request, headers: {
            'content-type': type,
            if (status == 429) 'retry-after': '37',
          });
        });
        addTearDown(client.close);
        final observer = VideoLoadObserver(
            isCurrent: () => true, onRetry: () => fail('retry'));
        final failure = throwsA(isA<InvidiousServiceError>()
            .having((e) => e.statusCode, 'actual HTTP status', status)
            .having((e) => e.responseWasHtml, 'HTML', type == 'text/html')
            .having(
                canOfferRecordingBackupFor, 'offers backup', availableBackup)
            .having(isUnavailableMusicVideo, 'unavailable upload', unavailable)
            .having((e) => e.retryAfter, 'server cooldown',
                status == 429 ? const Duration(seconds: 37) : null));
        await expectLater(
            Service(httpClient: client)
                .getMusicVideo(id, loadObserver: observer),
            failure);
        await expectLater(
            Service(httpClient: client).getVideo(id, loadObserver: observer),
            failure);
        expect(calls, 2);
      });
    }

    test('playback honors a confirmed cooldown across Music and Watch',
        () async {
      const id = 'topicSong01';
      var now = DateTime.utc(2026);
      var calls = 0;
      final client = MockClient((request) async {
        if (++calls == 1) {
          return http.Response('', 429,
              request: request, headers: {'retry-after': '30'});
        }
        return http.Response('{"videoId":"$id","isListed":true}', 200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      final observer = VideoLoadObserver(isCurrent: () => true, onRetry: () {});
      await expectLater(
          api.getMusicVideo(id, loadObserver: observer),
          throwsA(isA<InvidiousServiceError>()
              .having((e) => e.statusCode, 'actual status', 429)));
      now = now.add(const Duration(seconds: 5));
      await expectLater(
          api.getVideo(id, loadObserver: observer),
          throwsA(isA<RecordingRetryCooldown>()
              .having((e) => e.statusCode, 'actual status', isNull)
              .having((e) => e.retryAfter, 'remaining wait',
                  const Duration(seconds: 25))));
      expect(calls, 1);
      now = now.add(const Duration(seconds: 25));
      expect((await api.getVideo(id, loadObserver: observer)).videoId, id);
      expect(calls, 2);
    });

    test(
        'the same public Topic recording decodes with Music and Watch metadata',
        () async {
      const id = 'topicSong01';
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/videos/$id');
        return http.Response(
            jsonEncode({
              'videoId': id,
              'isListed': true,
              'title': 'Public Topic song',
              'author': 'Example Artist - Topic',
              'hlsUrl': 'https://inv.example/topic.m3u8',
            }),
            200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      for (final video in [
        await api.getMusicVideo(id),
        await api.getVideo(id)
      ]) {
        expect(video.videoId, id);
        expect(isKnownPublicRecording(video), isTrue);
        expect(video.hlsUrl, 'https://inv.example/topic.m3u8');
      }
    });

    test('explicit backup requires a public recording and the offered account',
        () async {
      const id = 'topicSong01';
      final primary = await db.getCurrentlySelectedServer();
      const backup = Server(
          id: 'backup',
          name: 'Backup',
          url: 'https://backup.example',
          customHeaders: {'X-Backup': 'backup-test-value'});
      const other = Server(id: 'other', url: 'https://other.example');
      await db.upsertServer(backup);
      await db.upsertServer(other);
      await PlaybackInstanceFallback.save(db, backup.accountId);
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        expect(request.headers['X-Backup'], 'backup-test-value');
        return http.Response('{"videoId":"$id","isListed":true}', 200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final offer = await api.savedRecordingBackup(primary, videoId: id);
      expect(offer?.accountId, backup.accountId);
      const public = Video(videoId: id, isListed: true);
      Future<Video?> tryOffer(Video video) =>
          api.fetchRecordingOnSavedBackup(video,
              primary: primary, target: offer!, isCurrent: () => true);
      expect(await tryOffer(const Video(videoId: id)), isNull);
      expect(await tryOffer(public.copyWith(isListed: false)), isNull);
      expect(await tryOffer(public.copyWith(paid: true)), isNull);
      expect(requests, isEmpty);

      await PlaybackInstanceFallback.save(db, other.accountId);
      expect(await tryOffer(public), isNull);
      expect(requests, isEmpty);

      await PlaybackInstanceFallback.save(db, backup.accountId);
      final result = await tryOffer(public);
      expect(result?.playbackConnection?.isInstanceFallback, isTrue);
      expect(result?.videoId, id);
      expect(result?.playbackConnection?.server.accountId, backup.accountId);
      expect(requests.map((uri) => uri.host), ['backup.example']);
      expect(
          (await db.getCurrentlySelectedServer()).accountId, primary.accountId);
    });

    for (final scoped in [false, true]) {
      test('named backup rejects metadata for another recording ($scoped)',
          () async {
        const id = 'topicSong01';
        const differentId = 'topicSong02';
        const backup = Server(id: 'backup', url: 'https://backup.example');
        final primary = await db.getCurrentlySelectedServer();
        await db.upsertServer(backup);
        final ActivityInstanceRoute? plan;
        if (scoped) {
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                  backups: [InstanceActivityPreferences.choiceId(backup)]));
          plan = await ActivityInstanceRoute.resolve(db, InstanceActivity.music,
              publicContent: true);
        } else {
          await PlaybackInstanceFallback.save(db, backup.accountId);
          plan = null;
        }
        final request = BackendPlayback(primary, activityRoute: plan);
        final requests = <Uri>[];
        final client = MockClient((request) async {
          requests.add(request.url);
          return http.Response(
              '{"videoId":"$differentId","isListed":true,'
              '"hlsUrl":"https://backup.example/other.m3u8"}',
              200,
              request: request);
        });
        addTearDown(client.close);
        final api = Service(httpClient: client);
        final target = await api.savedRecordingBackupFor(request,
            activity: InstanceActivity.music, videoId: id);
        expect(target?.accountId, backup.accountId);

        await expectLater(
            api.fetchRecordingOnSavedBackup(
                Video(
                    videoId: id,
                    isListed: true,
                    musicMetadata: const MusicMetadata(
                        title: 'Original recording', artist: 'Artist'),
                    playbackConnection: request),
                primary: primary,
                target: target!,
                isCurrent: () => true),
            throwsA(isA<FormatException>()));
        expect(requests.map((uri) => (uri.host, uri.path)),
            [('backup.example', '/api/v1/videos/$id')]);
        expect((await db.getCurrentlySelectedServer()).accountId,
            primary.accountId);
      });
    }

    test('simultaneous video requests share HTTP work but not decoded models',
        () async {
      var calls = 0;
      final response = Completer<http.Response>();
      final client = MockClient((_) {
        calls++;
        return response.future;
      });
      final service = Service(httpClient: client);
      final admitted = Completer<void>();
      var admittedRequests = 0;
      void onRequest(BackendPlayback _) {
        if (++admittedRequests == 2) admitted.complete();
      }

      final first = service.getVideo('video-id', onBackendRequest: onRequest);
      final second = service.getVideo('video-id', onBackendRequest: onRequest);
      // Both database-backed requests must reach the HTTP boundary before the
      // response is released; an event-loop delay does not establish overlap.
      await admitted.future;
      response.complete(http.Response('{"videoId":"video-id"}', 200));
      final videos = await Future.wait([first, second]);
      expect(calls, 1);
      expect(identical(videos.first, videos.last), isFalse);
      await service.getVideo('video-id');
      expect(calls, 2, reason: 'Playback URLs must not stay cached');
    });

    test('opening Watch keeps related rows independent of DeArrow lookups',
        () async {
      final original = service;
      final lookups = <String?>[];
      final client = MockClient((request) async {
        if (request.url.host == 'sponsor.ajay.app') {
          lookups.add(request.url.queryParameters['videoID']);
          return http.Response(
              '{"titles":[{"title":"Updated"}],"thumbnails":[]}', 200);
        }
        return http.Response(
            jsonEncode({
              'videoId': 'watch',
              'recommendedVideos': [
                {'videoId': 'public', 'title': 'First', 'isListed': true},
                {'videoId': 'private', 'title': Video.privatePlaceholderTitle},
                {'videoId': 'bound', 'title': 'Second'},
              ],
            }),
            200);
      });
      service = Service(httpClient: client);
      addTearDown(() {
        service = original;
        client.close();
      });
      await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
      final watch = await service.getVideo('watch');
      expect(lookups, ['watch']);
      expect(watch.title, 'Updated');
      expect(
          watch.recommendedVideos.map((row) => row.title), ['First', 'Second']);
      expect(watch.recommendedVideos.first.canRoutePublicly, isTrue);
      expect(watch.recommendedVideos.last.watchSource, isNotNull);
    });

    test('repeated public browsing reuses a recent response', () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('[{"videoId":"video-id"}]', 200);
      });
      final service = Service(httpClient: client);
      await service.getPopular();
      await service.getPopular();
      expect(calls, 1);
    });

    for (final endpoint in ['popular', 'trending']) {
      test(
          '$endpoint can supply filtered base cards without contacting DeArrow',
          () async {
        final original = service;
        var brandingRequests = 0;
        final client = MockClient((request) async {
          if (request.url.host == 'sponsor.ajay.app') {
            brandingRequests++;
            return http.Response(
                '{"titles":[{"title":"Updated"}],"thumbnails":[]}', 200);
          }
          return http.Response(
              jsonEncode([
                {'videoId': 'visible', 'title': 'Original'},
                {'videoId': 'private', 'title': Video.privatePlaceholderTitle},
              ]),
              200);
        });
        service = Service(httpClient: client);
        addTearDown(() {
          service = original;
          client.close();
        });
        await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
        final load =
            endpoint == 'popular' ? service.getPopular : service.getTrending;
        final base = await load(enrichResults: false);
        expect(base.single.title, 'Original');
        expect(base.single.canRoutePublicly, isTrue);
        expect(brandingRequests, 0);
        expect((await load()).single.title, 'Updated');
        expect(brandingRequests, 1);
      });

      test('$endpoint keeps valid feed entries in order around malformed ones',
          () async {
        var requested = false;
        final client = MockClient((request) async {
          expect(request.url.path, '/api/v1/$endpoint');
          if (requested) return http.Response('[{"videoId":"fresh"}]', 200);
          requested = true;
          return http.Response(
              jsonEncode([
                {'videoId': 'first'},
                {
                  'videoId': 'bad-thumbnail',
                  'videoThumbnails': [null]
                },
                null,
                {'title': 'Deleted'},
                {'videoId': '   '},
                {'videoId': 'first', 'title': 'Repeated upload'},
                {'videoId': 'last'},
              ]),
              200);
        });
        addTearDown(client.close);
        final api = Service(httpClient: client);
        final load = endpoint == 'popular' ? api.getPopular : api.getTrending;
        expect((await load()).map((v) => v.videoId), ['first', 'last']);
        expect((await load()).single.videoId, 'fresh',
            reason:
                'Refreshing a partial feed must request the corrected list');
      });

      test('$endpoint distinguishes empty, invalid, and recoverable responses',
          () async {
        final responses = ['[]', '[null]', '{}', '[{"videoId":"recovered"}]'];
        final client =
            MockClient((_) async => http.Response(responses.removeAt(0), 200));
        addTearDown(client.close);
        final api = Service(httpClient: client);
        final load = endpoint == 'popular' ? api.getPopular : api.getTrending;
        expect(await load(), isEmpty);
        for (var i = 0; i < 2; i++) {
          await expectLater(load(), throwsA(isA<InvidiousServiceError>()));
        }
        expect((await load()).single.videoId, 'recovered');
      });
    }

    test('feed rows keep readable video and author thumbnails in order', () {
      const first = {'url': '/first.jpg', 'width': 320, 'height': 180};
      const second = {'url': '/second.jpg', 'width': 640, 'height': 360};
      const incomplete = {'url': '/broken.jpg', 'width': 320};
      const row = {
        'videoId': 'abcdefghijk',
        'isListed': false,
        'videoThumbnails': [first, incomplete, second],
        'authorThumbnails': [null, second],
      };
      final videos = Video.parseFeedRows([
        row,
        {'videoId': 'other'},
      ]);
      expect(videos.map((v) => v.videoId), ['abcdefghijk', 'other']);
      expect(videos.first.videoThumbnails.map((image) => image.url),
          ['/first.jpg', '/second.jpg']);
      expect(videos.first.authorThumbnails.single.url, '/second.jpg');
      expect(videos.first.isListed, isFalse);
      expect(videos.first.canRoutePublicly, isFalse);
    });

    test('thumbnail recovery keeps malformed feed rows unreadable', () {
      const valid = {'url': '/first.jpg', 'width': 320, 'height': 180};
      const row = {
        'videoId': 'abcdefghijk',
        'videoThumbnails': [null, valid],
      };
      expect(
          () => Video.parseFeedRows([
                {...row, 'isListed': 'false'},
                {...row, 'paid': 1},
                {
                  ...row,
                  'authorThumbnails': [null, null]
                },
                {
                  ...row,
                  'videoThumbnails': [null]
                },
              ], requireReadable: true),
          throwsFormatException);
    });

    test('video search retains the original page size when skipping bad rows',
        () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response(
            jsonEncode([
              for (var i = 0; i < 17; i++)
                {'type': 'video', 'videoId': 'video-$i'},
              {
                'type': 'video',
                'videoId': 'private',
                'title': privateVideoString
              },
              {'type': 'video', 'videoId': ''},
              null,
            ]),
            200);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      for (var i = 0; i < 2; i++) {
        final result = await api.search('query',
            type: SearchType.video, page: 1, enrichResults: false);
        expect(result.rawCount, 20);
        expect(result.videos.map((v) => v.videoId),
            [for (var n = 0; n < 17; n++) 'video-$n']);
      }
      expect(calls, 2, reason: 'Partial responses must remain uncached');
    });

    for (final endpoint in ['popular', 'trending', 'search']) {
      testWidgets(
          'concurrent $endpoint requests share work and decode separately',
          (tester) async {
        var calls = 0;
        final response = Completer<http.Response>();
        final client = MockClient((_) {
          calls++;
          return response.future;
        });
        addTearDown(client.close);
        final api = Service(httpClient: client);
        Future<List<Video>> load() async => switch (endpoint) {
              'popular' => await api.getPopular(),
              'trending' => await api.getTrending(),
              _ => (await api.search('query')).videos,
            };
        final first = load();
        final second = load();
        await tester.pump();
        response.complete(http.Response(
            '[{"type":"video","videoId":"video-id"}]', 200,
            headers: {'cache-control': 'no-store'}));
        await tester.pump();
        final lists = await Future.wait([first, second]);

        expect(calls, 1);
        expect(identical(lists.first.single, lists.last.single), isFalse);
        lists.first.clear();
        expect(lists.last, hasLength(1));
        final fresh = load();
        await tester.pump();
        await fresh;
        expect(calls, 2, reason: 'No-store responses must not be retained');
      });
    }

    testWidgets(
        'obsolete browsing cannot repopulate cache or remove newer work',
        (tester) async {
      var calls = 0;
      final oldResponse = Completer<http.Response>();
      final newResponse = Completer<http.Response>();
      final client = MockClient(
          (_) => ++calls == 1 ? oldResponse.future : newResponse.future);
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final old = api.getPopular();
      await tester.pump();
      api.clearSessionCaches();
      final current = api.getPopular();
      await tester.pump();
      oldResponse.complete(http.Response('[{"videoId":"old"}]', 200));
      await tester.pump();
      await old;
      final overlapping = api.getPopular();
      await tester.pump();
      newResponse.complete(http.Response('[{"videoId":"new"}]', 200));
      await tester.pump();
      final results = await Future.wait([current, overlapping]);

      expect(calls, 2);
      expect(results.map((items) => items.single.videoId), ['new', 'new']);
      final cached = api.getPopular();
      await tester.pump();
      expect((await cached).single.videoId, 'new');
      expect(calls, 2);
    });

    test('a GET retries a short explicit rate limit once', () async {
      var calls = 0;
      final client = MockClient((_) async => ++calls == 1
          ? http.Response('Too many requests', 429,
              headers: {'retry-after': '0'})
          : http.Response('[{"videoId":"video-id"}]', 200));
      expect(await Service(httpClient: client).getPopular(), hasLength(1));
      expect(calls, 2);
    });

    test('honors custom Accept casing and keeps JSON mutation Content-Type',
        () async {
      await db.upsertServer(const Server(
          url: 'https://inv.example',
          authToken: 'token',
          customHeaders: {'aCcEpT': 'application/vnd.custom+json'}));
      final client = MockClient((request) async {
        expect(request.headers['Accept'], 'application/vnd.custom+json');
        expect(
            request.headers.keys.where((key) => key.toLowerCase() == 'accept'),
            hasLength(1));
        expect(request.headers['Content-Type'], startsWith('application/json'));
        expect(request.headers['Authorization'], 'Bearer token');
        expect(request.method, 'POST');
        return http.Response('{"playlistId":"PL-test"}', 201);
      });
      expect(
          await Service(httpClient: client).createPlayList('test', 'private'),
          'PL-test');
    });

    test('failed shared video requests are released for the next attempt',
        () async {
      var calls = 0;
      final failed = Completer<http.Response>();
      final client = MockClient((_) => ++calls == 1
          ? failed.future
          : Future.value(http.Response('{"videoId":"video-id"}', 200)));
      final service = Service(httpClient: client);
      final attempts = [
        expectLater(
            service.getVideo('video-id'), throwsA(isA<http.ClientException>())),
        expectLater(
            service.getVideo('video-id'), throwsA(isA<http.ClientException>())),
      ];
      await Future<void>.delayed(Duration.zero);
      failed.completeError(http.ClientException('Connection closed'));
      await Future.wait(attempts);
      expect(calls, 1);
      await service.getVideo('video-id');
      expect(calls, 2);
    });

    testWidgets('a stalled shared video request expires so retry can recover',
        (tester) async {
      var calls = 0;
      final service = Service(
          httpClient: MockClient((_) => ++calls == 1
              ? Completer<http.Response>().future
              : Future.value(http.Response('{"videoId":"video-id"}', 200))));
      final failed = expectLater(
          service.getVideo('video-id'), throwsA(isA<TimeoutException>()));
      await tester.pump();
      await tester.pump(const Duration(seconds: 16));
      await failed;
      final retry = service.getVideo('video-id');
      await tester.pump();
      expect((await retry).videoId, 'video-id');
      expect(calls, 2);
    });

    test(
        'video request sharing stays separate for different hosts and accounts',
        () async {
      var calls = 0;
      final pending = Completer<http.Response>();
      final service = Service(httpClient: MockClient((_) {
        calls++;
        return pending.future;
      }));
      final requests = [
        service.getVideo('video-id',
            serverOverride:
                const Server(url: 'https://one.example', authToken: 'one')),
        service.getVideo('video-id',
            serverOverride:
                const Server(url: 'https://one.example', authToken: 'two')),
        service.getVideo('video-id',
            serverOverride:
                const Server(url: 'https://two.example', authToken: 'one')),
      ];
      await Future<void>.delayed(Duration.zero);
      pending.complete(http.Response('{"videoId":"video-id"}', 200));
      await Future.wait(requests);
      expect(calls, 3);
    });

    test('public cache expires and callers receive separate decoded lists',
        () async {
      var now = DateTime.utc(2026, 10, 9);
      var calls = 0;
      final service = Service(
          now: () => now,
          httpClient: MockClient((_) async {
            calls++;
            return http.Response('[{"videoId":"video-id"}]', 200);
          }));
      (await service.getPopular()).clear();
      now = now.add(const Duration(seconds: 10));
      expect(await service.getPopular(), hasLength(1));
      expect(calls, 1);
      now = now.add(const Duration(seconds: 6));
      await service.getPopular();
      expect(calls, 2);
    });

    test('public cache is bounded to twenty requests', () async {
      var calls = 0;
      final service = Service(httpClient: MockClient((_) async {
        calls++;
        return http.Response('[{"type":"video","videoId":"video-id"}]', 200);
      }));
      for (var index = 0; index < 21; index++) {
        await service.search('query-$index');
      }
      await service.search('query-20');
      expect(calls, 21);
      await service.search('query-0');
      expect(calls, 22);
    });

    test(
        'public cache separates accounts and ignores obsolete proxy preference',
        () async {
      var calls = 0;
      final service = Service(httpClient: MockClient((_) async {
        calls++;
        return http.Response('[{"videoId":"video-id"}]', 200);
      }));
      const configurations = [
        Server(url: 'https://inv.example'),
        Server(url: 'https://other.example'),
        Server(url: 'https://inv.example', authToken: 'first'),
        Server(url: 'https://inv.example', authToken: 'second'),
        Server(url: 'https://inv.example', sidCookie: 'SID=first'),
        Server(url: 'https://inv.example', sidCookie: 'SID=second'),
        Server(
            url: 'https://inv.example',
            customHeaders: {'X-Instance-Key': 'first'}),
        Server(
            url: 'https://inv.example',
            customHeaders: {'X-Instance-Key': 'second'}),
      ];
      for (final server in configurations) {
        await db.upsertServer(server);
        await db.useServer(server);
        await service.getPopular();
        await service.getPopular();
      }
      expect(calls, configurations.length);
      await db.saveSetting(SettingsValue(useProxySettingName, 'false'));
      await service.getPopular();
      expect(calls, configurations.length);
    });

    test('errors, empty data, HTML and invalid models are not cached',
        () async {
      for (final response in [
        http.Response('Unavailable', 503),
        http.Response('', 200),
        http.Response('[]', 200),
        http.Response('{bad-json', 200),
        http.Response('<html>Challenge</html>', 200),
        http.Response('[{"videoId":"id"}]', 200,
            headers: {'content-type': 'text/html'}),
        http.Response('[{"videoId":"id"}]', 200,
            headers: {'cache-control': 'no-store'}),
        http.Response('[{"error":"Unavailable"}]', 200),
      ]) {
        var calls = 0;
        final service = Service(httpClient: MockClient((_) async {
          calls++;
          return response;
        }));
        for (var attempt = 0; attempt < 2; attempt++) {
          try {
            await service.getPopular();
          } catch (_) {}
        }
        expect(calls, 2, reason: 'Must not retain ${response.body}');
      }
    });

    test('authenticated reads stay fresh across an account mutation', () async {
      await db.upsertServer(
          const Server(url: 'https://inv.example', authToken: 'token'));
      final methods = <String>[];
      final service = Service(httpClient: MockClient((request) async {
        methods.add(request.method);
        return http.Response(request.method == 'GET' ? '[]' : '',
            request.method == 'GET' ? 200 : 204);
      }));
      await service.getSubscriptions();
      await service.subscribe('UC-test');
      await service.getSubscriptions();
      expect(methods, ['GET', 'POST', 'GET']);
    });

    test('integer and HTTP-date cooldowns delay one retry by the server value',
        () async {
      final now = DateTime.utc(2026, 10, 9, 12);
      for (final value in [
        '2',
        HttpDate.format(now.add(const Duration(seconds: 1))),
        HttpDate.format(now.subtract(const Duration(seconds: 1)))
      ]) {
        var calls = 0;
        final delays = <Duration>[];
        final service = Service(
            now: () => now,
            wait: (delay) async => delays.add(delay),
            httpClient: MockClient((_) async => ++calls == 1
                ? http.Response('', 429, headers: {'retry-after': value})
                : http.Response('[{"videoId":"id"}]', 200)));
        await service.getPopular();
        expect(calls, 2);
        expect(
            delays,
            value == '2'
                ? [const Duration(seconds: 2)]
                : value == HttpDate.format(now.add(const Duration(seconds: 1)))
                    ? [const Duration(seconds: 1)]
                    : isEmpty);
      }
    });

    test('long, absent and malformed cooldowns return 429 without retrying',
        () async {
      final now = DateTime.utc(2026, 10, 9, 12);
      for (final value in <String?>[
        '30',
        HttpDate.format(now.add(const Duration(minutes: 1))),
        null,
        '',
        'soon',
        'Fri, 1',
        '-1',
        '+1',
        '1.5',
        '99999999999999999999999'
      ]) {
        var calls = 0;
        final service = Service(
            now: () => now,
            wait: (_) async =>
                fail('Do not wait for an invalid or long cooldown'),
            httpClient: MockClient((_) async {
              calls++;
              return http.Response('Blocked', 429,
                  headers: {if (value != null) 'retry-after': value});
            }));
        final expectedDelay = value == '30'
            ? const Duration(seconds: 30)
            : value == HttpDate.format(now.add(const Duration(minutes: 1)))
                ? const Duration(minutes: 1)
                : null;
        await expectLater(
            service.getPopular(),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', 429)
                .having(
                    (error) => error.retryAfter, 'retryAfter', expectedDelay)),
            reason: value);
        expect(calls, 1);
      }
    });

    test('repeated 429 stops after one automatic retry', () async {
      var calls = 0;
      final service = Service(httpClient: MockClient((_) async {
        calls++;
        return http.Response('', 429, headers: {'retry-after': '0'});
      }));
      await expectLater(
          service.getPopular(),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.isRateLimited, 'rate limited', isTrue)));
      expect(calls, 2);
    });

    test('401 and 403 are never automatically retried', () async {
      for (final status in [401, 403]) {
        var calls = 0;
        final service = Service(httpClient: MockClient((_) async {
          calls++;
          return http.Response('{"error":"API access denied"}', status,
              headers: {'retry-after': '0'});
        }));
        await expectLater(
            service.getPopular(),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', status)));
        expect(calls, 1);
      }
    });

    test('POST, DELETE and external API rate limits are not replayed',
        () async {
      await db.upsertServer(
          const Server(url: 'https://inv.example', authToken: 'token'));
      final requests = <http.Request>[];
      final service = Service(httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response('', 429, headers: {'retry-after': '0'});
      }));
      for (final operation in [
        () => service.subscribe('UC-test'),
        () => service.unSubscribe('UC-test'),
        () => service.getDislikes('video-id')
      ]) {
        await expectLater(
            operation(),
            throwsA(isA<InvidiousServiceError>().having(
                (error) => error.isRateLimited, 'rate limited', isTrue)));
      }
      expect(
          requests.map((request) => request.method), ['POST', 'DELETE', 'GET']);
      expect(requests.last.url.host, 'returnyoutubedislikeapi.com');
    });

    test(
        'instance validation preserves HTTP errors and classifies invalid stats',
        () async {
      for (final response in [
        http.Response('', 200),
        http.Response('[]', 200),
        http.Response('Denied', 403),
        http.Response('', 429, headers: {'retry-after': '30'})
      ]) {
        final service = Service(httpClient: MockClient((request) async {
          expect(request.headers['Accept'], 'application/json');
          return response;
        }));
        await expectLater(
            service.validateServer('https://inv.example', {}),
            throwsA(isA<InvidiousServiceError>().having(
                (error) => error.statusCode, 'status', response.statusCode)));
      }
    });
  });

  group('subscription feed request deadlines', () {
    const payload = {
      'videos': [
        {'videoId': 'visible', 'title': 'Visible upload'},
        {'videoId': 'hidden', 'title': 'Hidden upload'},
      ],
      'notifications': [
        {'videoId': 'notice', 'title': 'Notification upload'},
      ],
      'continuation': 'next-page',
    };

    setUp(() async {
      db = await SembastSqfDb.createInMemory();
      await db.upsertServer(
          const Server(url: 'https://inv.example', authToken: 'feed-fixture'));
    });

    tearDown(() => db.close());

    Future<List<Video>> load(Service api, bool accountFeed) async => accountFeed
        ? (await api.getUserFeed(saveLastSeen: false)).videos!
        : (await api.getChannelVideos('channel-id', null, saveLastSeen: false))
            .videos;

    test('subscriptions recover latest uploads from the same channel overview',
        () async {
      const id = 'UCabcdefghijklmnopqrstuv';
      const server = Server(url: 'https://account.example', authToken: 'test');
      final paths = <String>[];
      final client = MockClient((request) async {
        expect(request.url.host, 'account.example');
        expect(request.headers.containsKey('Authorization'), isFalse);
        paths.add(request.url.path);
        if (request.url.path.endsWith('/videos')) {
          return http.Response('{}', 503);
        }
        expect(request.url.queryParameters['fields'], 'authorId,latestVideos');
        return http.Response(
            jsonEncode({
              'authorId': id,
              'latestVideos': [
                {'videoId': 'abcdefghijk', 'title': 'Current upload'},
                {'videoId': 'foreign', 'authorId': 'another-channel'},
                {
                  'videoId': 'foreign-url',
                  'authorUrl': '/channel/UC0000000000000000000000'
                },
              ]
            }),
            200);
      });
      addTearDown(client.close);
      final result = await Service(httpClient: client)
          .getSubscriptionChannelVideos(id, null,
              serverOverride: server,
              beforeRequest: () async {},
              saveLastSeen: false);
      expect(result.videos.single.title, 'Current upload');
      expect(result.continuation, isNull);
      expect(paths, ['/api/v1/channels/$id/videos', '/api/v1/channels/$id']);
    });

    test('a different channel overview cannot supply subscription uploads',
        () async {
      const id = 'UCabcdefghijklmnopqrstuv';
      const server = Server(url: 'https://account.example');
      final client = MockClient((request) async => request.url.path
              .endsWith('/videos')
          ? http.Response('{}', 404)
          : http.Response('{"authorId":"elsewhere","latestVideos":[]}', 200));
      addTearDown(client.close);
      await expectLater(
          Service(httpClient: client).getSubscriptionChannelVideos(id, null,
              serverOverride: server,
              beforeRequest: () async {},
              saveLastSeen: false),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 404)));
    });

    test('a cooldown or continuation never substitutes the channel overview',
        () async {
      const id = 'UCabcdefghijklmnopqrstuv';
      const server = Server(url: 'https://account.example');
      var count = 0;
      final client = MockClient((request) async {
        count++;
        expect(request.url.path, '/api/v1/channels/$id/videos');
        return http.Response('{}', 503, headers: {
          if (!request.url.queryParameters.containsKey('continuation'))
            'retry-after': '60'
        });
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      for (final cursor in [null, 'next']) {
        await expectLater(
            api.getSubscriptionChannelVideos(id, cursor,
                serverOverride: server,
                beforeRequest: () async {},
                saveLastSeen: false),
            throwsA(isA<InvidiousServiceError>()));
      }
      expect(count, 2);
    });

    for (final accountFeed in [true, false]) {
      final source = accountFeed ? 'account feed' : 'channel uploads';
      testWidgets('stalled $source expires without a late retry',
          (tester) async {
        var calls = 0;
        final response = Completer<http.Response>();
        final client = MockClient((_) => ++calls == 1
            ? response.future
            : Future.value(http.Response(jsonEncode(payload), 200)));
        addTearDown(client.close);
        final api = Service(httpClient: client);

        final failed = expectLater(
            load(api, accountFeed), throwsA(isA<TimeoutException>()));
        await tester.pump();
        expect(calls, 1);
        await tester.pump(const Duration(seconds: 15));
        await failed;
        response
            .complete(http.Response('', 429, headers: {'retry-after': '1'}));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(calls, 1);

        final retry = load(api, accountFeed);
        await tester.pump();
        expect(
            (await retry).map((video) => video.videoId), ['visible', 'hidden']);
        expect(calls, 2);
      });

      testWidgets('stalled enrichment cannot hide $source or undo filters',
          (tester) async {
        await tester.runAsync(() async {
          await db.saveSetting(SettingsValue(dearrowSettingName, 'true'));
          await db
              .saveSetting(SettingsValue(dearrowThumbnailsSettingName, 'true'));
          await db.saveFilter(
              VideoFilter(value: 'Hidden upload')..hideFromFeed = true);
        });
        final enrichment = Completer<http.Response>();
        var enrichmentCalls = 0;
        var thumbnailCalls = 0;
        final client = MockClient((request) async {
          if (request.url.host == 'sponsor.ajay.app') {
            enrichmentCalls++;
            return enrichment.future;
          }
          if (request.method == 'HEAD') thumbnailCalls++;
          return http.Response(jsonEncode(payload), 200);
        });
        final previous = service;
        service = Service(httpClient: client);
        addTearDown(() {
          service = previous;
          client.close();
        });

        final pending = load(service, accountFeed);
        await tester.pump();
        expect(enrichmentCalls, accountFeed ? 3 : 2);
        await tester.pump(const Duration(seconds: 4));
        final videos = await pending;
        expect(videos.map((video) => video.videoId), ['visible', 'hidden']);
        expect(videos.first.filterHide, isFalse);
        expect(videos.last.filterHide, isTrue);

        enrichment.complete(http.Response(
            '{"titles":[{"title":"Replacement"}],"thumbnails":[{"timestamp":12}]}',
            200));
        await tester.pump();
        expect(thumbnailCalls, 0);
        expect(db.getDeArrowCache('visible'), isNull);
        expect(db.getDeArrowCache('hidden'), isNull);
        expect(db.getDeArrowCache('notice'), isNull);
      });
    }

    testWidgets('expired feed assembly cannot dispatch an obsolete request',
        (tester) async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response(jsonEncode(payload), 200);
      });
      addTearDown(client.close);
      final api = _DeferredLinkRequestService(client);
      final failed = expectLater(api.getUserFeed(saveLastSeen: false),
          throwsA(isA<TimeoutException>()));
      await tester.pump();
      expect(api.requestReady.isCompleted, isTrue);
      await tester.pump(const Duration(seconds: 21));
      await failed;
      api.releaseRequest.complete();
      await tester.pump();
      expect(calls, 0);
    });

    testWidgets('retired channel assembly cannot dispatch on a stale source',
        (tester) async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response(jsonEncode(payload), 200);
      });
      addTearDown(client.close);
      final api = _DeferredLinkRequestService(client);
      final failed = expectLater(
          api.getChannelVideos('channel-id', null, saveLastSeen: false),
          throwsStateError);
      await tester.pump();
      expect(api.requestReady.isCompleted, isTrue);
      api.clearSessionCaches();
      api.releaseRequest.complete();
      await tester.pump();
      await failed;
      expect(calls, 0);
    });

    testWidgets('notification storage failure cannot discard a valid feed page',
        (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      var storageLookups = 0;
      messenger.setMockMethodCallHandler(pathProvider, (_) async {
        storageLookups++;
        throw PlatformException(code: 'storage-unavailable');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
      final client =
          MockClient((_) async => http.Response(jsonEncode(payload), 200));
      addTearDown(client.close);
      final api = Service(httpClient: client);

      final account = api.getUserFeed();
      final channel = api.getChannelVideos('channel-id', null);
      await tester.pump();
      expect((await account).videos, hasLength(2));
      expect((await channel).videos, hasLength(2));
      expect(storageLookups, 2);
    });

    testWidgets('playlist artwork and older pages do not acknowledge a visit',
        (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      var lookups = 0;
      messenger.setMockMethodCallHandler(pathProvider, (_) async {
        lookups++;
        throw PlatformException(code: 'storage-unavailable');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
      const summary = Playlist(
          title: 'Playlist',
          playlistId: 'PLtest',
          author: 'Author',
          videoCount: 2);
      final client = MockClient((_) async => http.Response(
          jsonEncode({...summary.toJson(), 'videos': payload['videos']}), 200));
      final previous = service;
      final api = service = Service(httpClient: client);
      addTearDown(() {
        service = previous;
        client.close();
      });
      final card = PlaylistInListCubit(summary);
      addTearDown(card.close);
      await tester.pump();
      expect(lookups, 0);
      expect(card.state.videos, hasLength(2));
      final older = api.getPublicPlaylists(summary.playlistId, page: 2);
      await tester.pump();
      expect((await older).videos, hasLength(2));
      expect(lookups, 0);
    });

    testWidgets(
        'a notification storage error keeps a playable playlist visible',
        (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(pathProvider,
          (_) async => throw PlatformException(code: 'storage-unavailable'));
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
      final client = MockClient((_) async => http.Response(
          jsonEncode({
            'title': 'Playlist',
            'playlistId': 'PLtest',
            'author': 'Author',
            'videoCount': 2,
            'videos': payload['videos']
          }),
          200));
      addTearDown(client.close);
      final result = expectLater(
          Service(httpClient: client).getPublicPlaylists('PLtest'),
          completion(isA<Playlist>().having(
              (playlist) => playlist.videos.length, 'returned videos', 2)));
      await tester.pump();
      await result;
    });
  });
}
