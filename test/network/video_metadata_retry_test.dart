import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _videoId = '9bZkp7q19f0';
const _account = Server(
    url: 'https://instance.example',
    id: 'metadata-account',
    customHeaders: {'X-Test-Account': 'fixture', 'Cookie': 'COMPANION_ID=1'});

class _DirectHttpOverrides extends HttpOverrides {}

http.Response _response(http.Request request, int status,
        {String error = 'Temporary metadata failure',
        Map<String, String> headers = const {}}) =>
    http.Response(
        jsonEncode(status == 200
            ? {'videoId': _videoId, 'title': 'Test video'}
            : {'error': error}),
        status,
        request: request,
        headers: {'content-type': 'application/json', ...headers});

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late Service api;
  late DateTime now;
  late bool current;
  late int retries;
  late Future<void> Function(Duration) wait;
  late Future<http.Response> Function(http.Request) respond;
  final requests = <http.Request>[];
  final delays = <Duration>[];

  Future<Video> load({VideoLoadObserver? observer}) => api.getVideo(_videoId,
      loadObserver: observer ??
          VideoLoadObserver(
              isCurrent: () => current, onRetry: () => retries++));

  Future<Server> selectFallbacks() async {
    final selector = BackendSelector(
        'ROUTE',
        const [
          BackendOption('0', 'Preferred'),
          BackendOption('1', 'Second'),
          BackendOption('2', 'Third'),
        ],
        automaticFallback: true);
    final selected = selector.withSelection(_account, '0');
    await database.upsertServer(selected);
    await database.useServer(selected);
    return selected;
  }

  setUp(() async {
    db = database = await SembastSqfDb.createInMemory();
    await database.upsertServer(_account);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    now = DateTime.utc(2026, 11, 10);
    current = true;
    retries = 0;
    requests.clear();
    delays.clear();
    wait = (delay) async => now = now.add(delay);
    respond =
        (request) async => _response(request, requests.length == 1 ? 503 : 200);
    api = Service(
        httpClient: MockClient((request) async {
          requests.add(request);
          return respond(request);
        }),
        now: () => now,
        wait: (delay) async {
          delays.add(delay);
          await wait(delay);
        });
  });

  tearDown(() async {
    api.httpClient.close();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await database.close();
  });

  test('Watch Retry can recover from explicit rejection of playback fields',
      () async {
    respond = (request) async {
      if (request.url.queryParameters.containsKey('fields')) {
        return _response(request, 400, error: 'Unsupported fields');
      }
      return http.Response(
          jsonEncode({
            'videoId': _videoId,
            'isListed': true,
            'dashUrl': '/api/manifest/dash/id/$_videoId',
            // A full reply may carry broken recommendations. A refresh only
            // needs the playback fields, just as on the first Watch request.
            'recommendedVideos': [null],
          }),
          200,
          request: request);
    };
    final video = await load(
        observer: VideoLoadObserver(
            isCurrent: () => current,
            onRetry: () => retries++,
            playbackOnly: true));
    expect(video.dashUrl, '/api/manifest/dash/id/$_videoId');
    expect(video.recommendedVideos, isEmpty);
    expect(requests, hasLength(2));
    final first = requests.first;
    final last = requests.last;
    expect(first.url.queryParameters['fields'], contains('dashUrl'));
    expect(last.url.queryParameters, isNot(contains('fields')));
    expect(last.url.origin, first.url.origin);
    expect(last.url.path, first.url.path);
    expect(last.headers['X-Test-Account'], 'fixture');
    expect(retries, 1);
    expect(delays, isEmpty);
  });

  test('Watch Retry still rejects another recording in the full reply',
      () async {
    respond = (request) async => requests.length == 1
        ? _response(request, 400, error: 'Unknown fields')
        : http.Response('{"videoId":"otherrecord","isListed":true}', 200,
            request: request);
    await expectLater(
        load(
            observer: VideoLoadObserver(
                isCurrent: () => current,
                onRetry: () => retries++,
                playbackOnly: true)),
        throwsFormatException);
    expect(requests, hasLength(2));
    expect(retries, 1);
  });

  for (final (status, message, headers) in [
    (400, 'Invalid video', const <String, String>{}),
    (400, 'Unsupported fields', const {'retry-after': '90'}),
    (403, 'Unsupported fields', const <String, String>{}),
  ]) {
    test('Watch Retry keeps refusal $status $message without a second read',
        () async {
      respond = (request) async =>
          _response(request, status, error: message, headers: headers);
      await expectLater(
          load(
              observer: VideoLoadObserver(
                  isCurrent: () => current,
                  onRetry: () => retries++,
                  playbackOnly: true)),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', status)));
      expect(requests, hasLength(1));
      expect(retries, 0);
    });
  }

  test('Watch keeps playable media and valid captions beside malformed rows',
      () async {
    respond = (request) async => http.Response(
        jsonEncode({
          'videoId': _videoId,
          'isListed': true,
          'dashUrl': '/api/manifest/dash/id/$_videoId',
          'captions': [
            {'label': 'Missing URL'},
            {'label': 'English', 'languageCode': 'en', 'url': '/captions/en'},
            null,
            {'label': 12, 'url': '/captions/invalid'},
            {'label': 'Invalid language', 'languageCode': [], 'url': '/bad'},
            {'label': 'French', 'language_code': 'fr', 'url': '/captions/fr'},
          ],
        }),
        200,
        request: request);
    final video = await load(
        observer: VideoLoadObserver(
            isCurrent: () => current,
            onRetry: () => retries++,
            onWatchDetails: (_) {}));
    expect(video.dashUrl, '/api/manifest/dash/id/$_videoId');
    expect(video.captions.map((caption) => caption.languageCode), ['en', 'fr']);
    expect(requests, hasLength(1));
    expect(retries, 0);
  });

  group('Watch field support', () {
    Future<Video> watch({bool retry = false, String id = _videoId}) =>
        api.getVideo(id,
            loadObserver: VideoLoadObserver(
                isCurrent: () => current,
                onRetry: () => retries++,
                playbackOnly: retry,
                onWatchDetails: retry ? null : (_) {}));

    bool projected(http.Request request) =>
        request.url.queryParameters.containsKey('fields');

    http.Response full(http.Request request,
            {String? videoId,
            bool playable = true,
            Map<String, String> headers = const {}}) =>
        http.Response(
            jsonEncode({
              'videoId': videoId ?? request.url.pathSegments.last,
              'title': 'Test recording',
              'isListed': true,
              if (playable)
                'dashUrl':
                    '/api/manifest/dash/id/${request.url.pathSegments.last}',
            }),
            200,
            request: request,
            headers: {'content-type': 'application/json', ...headers});

    setUp(() {
      respond = (request) async => projected(request)
          ? _response(request, 400, error: 'Unsupported fields')
          : full(request);
    });

    test('learns per projection, expires, and clears with the session',
        () async {
      await watch();
      const next = 'anotherid01';
      expect((await watch(id: next)).videoId, next);
      expect(requests.map(projected), [true, false, false]);
      expect(retries, 1);
      requests.clear();
      await watch(retry: true);
      await watch(retry: true);
      expect(requests.map(projected), [true, false, false]);
      requests.clear();
      now = now.add(const Duration(minutes: 6));
      await watch();
      await watch();
      api.clearSessionCaches();
      await watch();
      expect(requests.map(projected), [true, false, false, true, false]);
    });

    test('accounts on the same instance and Music keep their own requests',
        () async {
      await watch(retry: true);
      await watch(retry: true);
      expect(requests.map(projected), [true, false, false]);
      requests.clear();
      respond = (request) async => full(request);
      await api.getMusicVideo(_videoId,
          loadObserver: VideoLoadObserver(
              isCurrent: () => current, onRetry: () {}, playbackOnly: true));
      final second = _account.copyWith(id: 'another-account');
      await database.upsertServer(second);
      await database.useServer(second);
      await watch(retry: true);
      expect(requests.map(projected), [true, true]);
    });

    test('does not broaden playback-only Music on rejection', () async {
      await expectLater(
          api.getMusicVideo(_videoId,
              loadObserver: VideoLoadObserver(
                  isCurrent: () => current,
                  onRetry: () {},
                  playbackOnly: true)),
          throwsA(isA<InvidiousServiceError>()));
      expect(requests.map(projected), [true]);
    });

    for (final issue in [
      'wrong ID',
      'empty streams',
      'Retry-After',
      'denied'
    ]) {
      test('does not learn from an invalid fallback ($issue)', () async {
        respond = (request) async {
          if (projected(request)) {
            return _response(request, 400, error: 'Unsupported fields');
          }
          if (issue == 'denied') return _response(request, 403);
          return full(request,
              videoId: issue == 'wrong ID' ? 'wrongvideo1' : _videoId,
              playable: issue != 'empty streams',
              headers: issue == 'Retry-After' ? {'retry-after': '60'} : {});
        };
        if (issue == 'wrong ID') {
          await expectLater(watch(), throwsFormatException);
        } else if (issue == 'denied') {
          await expectLater(watch(), throwsA(isA<InvidiousServiceError>()));
        } else {
          await watch();
        }
        expect(requests.map(projected), [true, false]);
        requests.clear();
        respond = (request) async => full(request);
        await watch();
        expect(requests.map(projected), [true]);
      });
    }
  });

  test('metadata retries, media refresh and native opens spend one allowance',
      () async {
    final budget = MusicStartupBudget(operationLimit: 4);
    await budget.run(() async {
      final selected = await load();
      expect(requests, hasLength(2)); // Intermittent 503, then success.
      budget.reserveSource(); // The media URL expired during native open.
      final refreshed =
          await api.refreshPlaybackVideo(selected, isCurrent: () => true);
      expect(refreshed.videoId, selected.videoId);
      expect(requests, hasLength(3));
      expect(budget.reserveSource, throwsA(isA<MusicStartupBudgetExceeded>()));
      await expectLater(load(), throwsA(isA<MusicStartupBudgetExceeded>()));
      expect(requests, hasLength(3));
    });
  });

  test('sustained 503 defers speculation while selected retries remain bounded',
      () async {
    await selectFallbacks();
    respond = (request) async => _response(request, 503);
    await expectLater(MusicStartupBudget(requestLimit: 3).run(load),
        throwsA(isA<MusicStartupBudgetExceeded>()));
    expect(requests, hasLength(3));
    final server = await database.getCurrentlySelectedServer();
    Future<Video> discover() => MusicStartupBudget.speculate(
        () => api.getDiscoveryVideoMetadata(_videoId, serverOverride: server));
    await expectLater(discover(), throwsA(isA<RecordingRetryCooldown>()));
    expect(requests, hasLength(3));
    respond = (request) async => _response(request, 200);
    expect((await MusicStartupBudget().run(load)).videoId, _videoId);
    expect((await discover()).videoId, _videoId);
    expect(requests, hasLength(5));
  });

  test('foreground metadata does not inherit an in-flight speculative refusal',
      () async {
    final dispatched = Completer<http.Request>();
    final reply = Completer<http.Response>();
    respond = (request) async {
      if (!dispatched.isCompleted) {
        dispatched.complete(request);
        return reply.future;
      }
      return _response(request, 200);
    };
    final rejected = expectLater(MusicStartupBudget.speculate(load),
        throwsA(isA<InvidiousServiceError>()));
    final first = await dispatched.future;
    try {
      expect((await load()).videoId, _videoId);
      expect(requests, hasLength(2));
    } finally {
      reply.complete(_response(first, 403));
      await rejected;
    }
  });

  test('a same-origin redirect consumes another request from the startup',
      () async {
    respond = (request) async => http.Response('', 302,
        request: request, headers: {'location': '/metadata-redirect'});
    await expectLater(MusicStartupBudget(requestLimit: 1).run(load),
        throwsA(isA<MusicStartupBudgetExceeded>()));
    expect(requests, hasLength(1));
    expect(requests.single.url.path, '/api/v1/videos/$_videoId');
  });

  test('retired session prevents a late outage delaying new speculative reads',
      () async {
    final dispatched = Completer<http.Request>();
    final reply = Completer<http.Response>();
    respond = (request) {
      dispatched.complete(request);
      return reply.future;
    };
    final expected =
        expectLater(MusicStartupBudget().run(load), throwsStateError);
    final request = await dispatched.future;
    api.clearSessionCaches();
    reply.complete(
        _response(request, 503, headers: const {'retry-after': '120'}));
    await expected;
    expect(api.musicSpeculationCooldown(_account), isNull);
  });

  test('same-origin media Retry-After defers metadata and expires normally',
      () async {
    api.rememberMusicMediaCooldown(_account, const Duration(seconds: 23));
    expect(
        api.musicSpeculationCooldown(
            _account.copyWith(id: 'same-origin-alias')),
        const Duration(seconds: 23));
    expect(
        api.recordingRetryCooldown(
            _account.copyWith(profileId: 'other-profile')),
        isNull);
    await expectLater(
        MusicStartupBudget().run(load), throwsA(isA<RecordingRetryCooldown>()));
    await expectLater(
        MusicStartupBudget.speculate(() =>
            api.getDiscoveryVideoMetadata(_videoId, serverOverride: _account)),
        throwsA(isA<RecordingRetryCooldown>()));
    expect(requests, isEmpty);
    now = now.add(const Duration(seconds: 24));
    respond = (request) async => _response(request, 200);
    expect((await MusicStartupBudget().run(load)).videoId, _videoId);
    expect(requests, hasLength(1));
  });

  test('Discover Retry-After defers a selected read across selection budgets',
      () async {
    respond = (request) async =>
        _response(request, 429, headers: const {'retry-after': '60'});
    await expectLater(
        MusicStartupBudget.speculate(() =>
            api.getDiscoveryVideoMetadata(_videoId, serverOverride: _account)),
        throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
    await expectLater(
        MusicStartupBudget().run(load), throwsA(isA<RecordingRetryCooldown>()));
    expect(requests, hasLength(1));
    now = now.add(const Duration(seconds: 61));
    respond = (request) async => _response(request, 200);
    expect((await MusicStartupBudget().run(load)).videoId, _videoId);
  });

  for (final status in [403, 404, 410]) {
    for (final structured in [false, true]) {
      test('startup keeps HTTP $status structured=$structured evidence intact',
          () async {
        respond = (request) async => structured
            ? _response(request, status, error: 'Video unavailable')
            : http.Response('', status, request: request);
        final specific = structured && status != 403;
        await expectLater(
            MusicStartupBudget().run(load),
            throwsA(isA<InvidiousServiceError>().having(
                classifyMusicAlternateFailure,
                'classification',
                specific
                    ? MusicAlternateUploadStatus.exhausted
                    : MusicAlternateUploadStatus.instanceUnavailable)));
        expect(requests, hasLength(1));
        expect(api.musicSpeculationCooldown(_account), isNull);
      });
    }
  }

  test('elapsed end-to-end deadline rejects the next read and decoder open',
      () async {
    var elapsed = Duration.zero;
    final budget = MusicStartupBudget(
        deadline: const Duration(seconds: 5), elapsed: () => elapsed);
    wait = (delay) async => elapsed += const Duration(seconds: 5);
    await expectLater(
        budget.run(load), throwsA(isA<MusicStartupBudgetExceeded>()));
    expect(requests, hasLength(1));
    expect(budget.reserveSource, throwsA(isA<MusicStartupBudgetExceeded>()));
    budget.run(() => MusicStartupBudget.speculate(
        () => expect(MusicStartupBudget.current, isNull)));
  });

  for (final interactive in [false, true]) {
    for (final (description, body) in [
      ('empty', ''),
      ('null', 'null'),
      ('array', '[]'),
      ('missing video ID', '{}'),
      ('invalid field', jsonEncode({'videoId': _videoId, 'title': []})),
    ]) {
      test('invalid metadata: NerdVPN $description, interactive=$interactive',
          () async {
        final selected = (await selectFallbacks())
            .copyWith(url: 'https://invidious.nerdvpn.de');
        await database.upsertServer(selected);
        await database.useServer(selected);
        final savedAccount = await database.getCurrentlySelectedServer();
        respond = (request) async => http.Response(body, 200,
            request: request, headers: {'content-type': 'application/json'});

        await expectLater(
            interactive ? load() : api.getVideo(_videoId),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', 200)
                .having((error) => error.message, 'recovery guidance',
                    contains('Try again later or choose another server'))
                .having(isBackendRetryable, 'backend retry', isFalse)));

        expect(requests, hasLength(1));
        expect(delays, isEmpty);
        expect(retries, 0);
        expect(await database.getCurrentlySelectedServer(), savedAccount);
      });
    }
  }

  test('invalid metadata: another instance also rejects an empty response',
      () async {
    respond = (request) async => http.Response('', 200,
        request: request, headers: {'content-type': 'application/json'});
    await expectLater(
        api.getVideo(_videoId),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 200)));
    expect(requests, hasLength(1));
    expect(delays, isEmpty);
  });

  for (final interactive in [false, true]) {
    test(
        'invalid metadata on an alternate stops recovery, interactive=$interactive',
        () async {
      final selected = (await selectFallbacks())
          .copyWith(url: 'https://invidious.nerdvpn.de');
      await database.upsertServer(selected);
      await database.useServer(selected);
      respond = (request) async => requests.length == 1
          ? _response(request, 500,
              error: 'This backend is still starting and not yet available. '
                  'Please wait for a short time or use another backend.')
          : http.Response('', 200,
              request: request, headers: {'content-type': 'application/json'});

      await expectLater(
          interactive ? load() : api.getVideo(_videoId),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 200)));
      expect(requests, hasLength(2));
      expect(requests.last.url, requests.first.url);
      expect(requests.map((r) => requestCookieValue(r.headers, 'ROUTE')),
          ['0', '1']);
      expect(delays, isEmpty);
      expect(retries, 0);
    });
  }

  for (final status in [500, 502, 503, 504, 408]) {
    test('interactive HTTP $status retries the exact metadata route once',
        () async {
      respond = (request) async =>
          _response(request, requests.length == 1 ? status : 200);
      expect((await load()).videoId, _videoId);
      expect(requests, hasLength(2));
      expect(requests.last.method, 'GET');
      expect(requests.last.url, requests.first.url);
      expect(requests.last.headers, requests.first.headers);
      expect(requests.last.url.path, '/api/v1/videos/$_videoId');
      expect(requests.last.url.queryParameters['local'], 'true');
      expect(requests.last.headers['Cookie'], 'COMPANION_ID=1');
      expect(delays, [const Duration(seconds: 1)]);
      expect(retries, 1);
    });
  }

  test('interactive NerdVPN generic 500 can recover without startup wording',
      () async {
    final nerd = _account.copyWith(url: 'https://invidious.nerdvpn.de');
    await database.upsertServer(nerd);
    await database.useServer(nerd);
    respond =
        (request) async => _response(request, requests.length == 1 ? 500 : 200);
    expect((await load()).videoId, _videoId);
    expect(requests, hasLength(2));
    expect(requests.map((request) => request.url.origin), [nerd.url, nerd.url]);
    expect(retries, 1);
  });

  test('a one-off ChocolateMoo instance can recover from a primary HTTP 500',
      () async {
    const activity = InstanceActivity.video;
    const primary = Server(
        id: 'private-instance',
        url: 'https://private.example',
        customHeaders: {'X-Test-Account': 'private'});
    const choice = Server(
        id: 'one-off-instance',
        url: 'https://yt.chocolatemoo53.com',
        customHeaders: {'X-Test-Account': 'one-off'});
    await database.upsertServer(primary);
    await database.upsertServer(choice);
    final firstChoice = InstanceActivityPreferences.choiceId(primary);
    final backup = InstanceActivityPreferences.choiceId(_account);
    await InstanceActivityPreferences.save(
      database,
      activity,
      InstanceActivityPreference(primaryChoice: firstChoice, backups: [backup]),
    );
    Future<ActivityInstanceRoute> normalRoute() =>
        ActivityInstanceRoute.resolve(database, activity, publicContent: true);
    final observer = VideoLoadObserver(
        isCurrent: () => true, onRetry: () => retries++, playbackOnly: true);
    var primaryRecovered = false;
    var playbackVersion = 0;
    respond = (request) async {
      if (request.url.origin == primary.url && !primaryRecovered) {
        return _response(request, 500);
      }
      return http.Response(
          jsonEncode({
            'videoId': _videoId,
            'title': 'Test video',
            'isListed': true,
            'hlsUrl': '${request.url.origin}/stream-${++playbackVersion}.m3u8',
          }),
          200,
          request: request,
          headers: {'content-type': 'application/json'});
    };

    await expectLater(
        api.getActivityVideo(_videoId, await normalRoute(),
            loadObserver: observer),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'HTTP status', 500)));
    expect(retries, 1);

    final temporary =
        ActivityInstanceRoute.forPlaybackChoice(database, activity, choice);
    final video =
        await api.getActivityVideo(_videoId, temporary, loadObserver: observer);
    expect(temporary.isPlaybackChoice, isTrue);
    expect(temporary.backups, isEmpty);
    expect(video.playbackConnection?.activityRoute, same(temporary));
    expect(video.playbackConnection?.isAdmitted(database), isTrue);
    expect(video.playbackConnection?.requiresFreshMedia, isTrue);
    expect(video.hlsUrl, '${choice.url}/stream-1.m3u8');

    final refreshed =
        await api.refreshPlaybackVideo(video, isCurrent: () => true);
    expect(refreshed.hlsUrl, '${choice.url}/stream-2.m3u8');
    expect(refreshed.playbackSourceId, isNot(same(video.playbackSourceId)));

    primaryRecovered = true;
    final nextRoute = await normalRoute();
    final next =
        await api.getActivityVideo(_videoId, nextRoute, loadObserver: observer);
    expect(nextRoute.isPlaybackChoice, isFalse);
    expect(next.playbackConnection?.requiresFreshMedia, isFalse);
    expect(next.hlsUrl, '${primary.url}/stream-3.m3u8');
    final preference =
        InstanceActivityPreferences.preference(database, activity);
    expect(preference.primaryChoice, firstChoice);
    expect(preference.backups, [backup]);
    expect((await database.getCurrentlySelectedServer()).accountId,
        _account.accountId);
    expect(
        requests.map((request) => (
              request.url.origin,
              request.headers['X-Test-Account'],
            )),
        [
          (primary.url, 'private'),
          (primary.url, 'private'),
          (choice.url, 'one-off'),
          (choice.url, 'one-off'),
          (primary.url, 'private'),
        ]);
  });

  test('removing a one-off instance while metadata loads invalidates it',
      () async {
    const choice = Server(
        id: 'one-off-music-instance',
        url: 'https://one-off.example',
        customHeaders: {'X-Test-Account': 'one-off'});
    await database.upsertServer(choice);
    final temporary = ActivityInstanceRoute.forPlaybackChoice(
        database, InstanceActivity.music, choice);
    respond = (request) async {
      await database.deleteServerById(choice);
      return _response(request, 200);
    };

    await expectLater(
        api.getActivityVideo(_videoId, temporary,
            loadObserver: VideoLoadObserver(
                isCurrent: () => true, onRetry: () => retries++)),
        throwsA(isA<StateError>()));
    expect(requests.map((request) => request.url.origin), [choice.url]);
    expect(retries, 0);
    expect(
        () => ActivityInstanceRoute.forPlaybackChoice(
            database, InstanceActivity.music, choice),
        throwsStateError);
  });

  for (final header in ['2', 'date']) {
    test('interactive short 429 Retry-After $header shares the one retry',
        () async {
      final value = header == 'date'
          ? HttpDate.format(now.add(const Duration(seconds: 2)))
          : header;
      respond = (request) async => requests.length == 1
          ? _response(request, 429, headers: {'retry-after': value})
          : _response(request, 200);
      await load();
      expect(requests, hasLength(2));
      expect(delays, [const Duration(seconds: 2)]);
      expect(retries, 1);
    });
  }

  for (final statuses in [
    [503, 429],
    [429, 503],
    [500, 500],
  ]) {
    test('interactive exhaustion $statuses never stacks another GET retry',
        () async {
      respond = (request) async => _response(
          request, requests.length == 1 ? statuses.first : statuses.last,
          headers: const {'retry-after': '0'});
      await expectLater(
          load(),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', statuses.last)));
      expect(requests, hasLength(2));
      expect(retries, 1);
      expect(delays.length, lessThanOrEqualTo(1));
    });
  }

  for (final status in [401, 403, 404, 429]) {
    test('interactive HTTP $status without a short cooldown is terminal',
        () async {
      respond = (request) async => _response(request, status);
      await expectLater(load(), throwsA(isA<InvidiousServiceError>()));
      expect(requests, hasLength(1));
      expect(retries, 0);
      expect(delays, isEmpty);
    });
  }

  for (final status in [429, 503]) {
    test('interactive HTTP $status never shortens a long cooldown', () async {
      respond = (request) async =>
          _response(request, status, headers: const {'retry-after': '60'});
      await expectLater(load(), throwsA(isA<InvidiousServiceError>()));
      expect(requests, hasLength(1));
      expect(retries, 0);
      expect(delays, isEmpty);
    });
  }

  for (final (status, error) in [
    (500, 'access_denied'),
    (503, 'unavailable')
  ]) {
    test('interactive NerdVPN access failure $error is terminal', () async {
      final nerd = _account.copyWith(url: 'https://invidious.nerdvpn.de');
      await database.upsertServer(nerd);
      await database.useServer(nerd);
      respond = (request) async => _response(request, status, error: error);
      await expectLater(
          load(),
          throwsA(isA<InvidiousServiceError>().having(
              (error) => error.isGatewayAccessFailure, 'access', true)));
      expect(requests, hasLength(1));
      expect(retries, 0);
    });
  }

  for (final failure in [
    TimeoutException('Fixture timeout'),
    const SocketException('Fixture connection reset',
        osError: OSError('Connection reset', 10054)),
  ]) {
    test('interactive ${failure.runtimeType} retries once on the same route',
        () async {
      respond = (request) async =>
          requests.length == 1 ? throw failure : _response(request, 200);
      await load();
      expect(requests, hasLength(2));
      expect(requests.last.url, requests.first.url);
      expect(requests.last.headers, requests.first.headers);
      expect(retries, 1);
    });
  }

  for (final failure in [
    const HandshakeException('Fixture TLS refusal'),
    const NerdVpnAccessRequired('cooldown'),
    const GatewayAuthenticationRequired(),
    http.ClientException('A message mentioning timeout is not a typed timeout'),
  ]) {
    test('interactive ${failure.runtimeType} is not a transport retry',
        () async {
      respond = (_) async => throw failure;
      await expectLater(load(), throwsA(same(failure)));
      expect(requests, hasLength(1));
      expect(retries, 0);
      expect(delays, isEmpty);
    });
  }

  test('the actual official-host privacy refusal cannot trigger a retry',
      () async {
    await selectFallbacks();
    final guarded = _DirectHttpOverrides().createHttpClient(null);
    Object? refusal;
    try {
      configureSocksHttpClient(guarded, SocksProxyConfig());
      guarded.connectionFactory = (_, __, ___) =>
          throw StateError('The guard must run before any connection');
      try {
        await guarded.getUrl(Uri.parse('https://music.youtube.com/'));
      } catch (error) {
        refusal = error;
      }
    } finally {
      guarded.close(force: true);
    }
    expect(refusal, isNotNull);
    expect(refusal, isNot(isA<StateError>()));
    respond = (_) async => throw refusal!;
    await expectLater(load(), throwsA(same(refusal)));
    expect(requests, hasLength(1));
    expect(retries, 0);
  });

  for (final entry in ['interactive', 'plain', 'manual', 'recovery']) {
    for (final cooldown in ['60', 'not-a-date']) {
      test('$entry does not bypass $cooldown cooldown with another backend',
          () async {
        final selected = await selectFallbacks();
        final route = BackendPlayback(selected);
        respond = (request) async =>
            _response(request, 503, headers: {'retry-after': cooldown});
        final Future<Video?> result = switch (entry) {
          'interactive' => load(),
          'plain' => api.getVideo(_videoId),
          'manual' => api.getVideoForBackend(
              _videoId, BackendPlayback.manual(selected, '0')),
          _ => api.retryVideoBackend(
              Video(videoId: _videoId, backendPlayback: route),
              isCurrent: () => true),
        };
        await expectLater(result, throwsA(isA<InvidiousServiceError>()));
        expect(requests, hasLength(1));
        expect(delays, isEmpty);
      });
    }
  }

  test('an elapsed cooldown does not disable subsequent backend fallback',
      () async {
    await selectFallbacks();
    respond = (request) async {
      if (requests.length == 1) {
        return _response(request, 503, headers: {'retry-after': '1'});
      }
      return _response(request,
          requestCookieValue(request.headers, 'ROUTE') == '1' ? 200 : 503);
    };
    await load();
    expect(
        requests.map((request) => requestCookieValue(request.headers, 'ROUTE')),
        ['0', '0', '1']);
    expect(delays, [const Duration(seconds: 1)]);
  });

  test('an expired server cooldown still allows backend fallback', () async {
    final selected = await selectFallbacks();
    respond = (request) async =>
        requestCookieValue(request.headers, 'ROUTE') == '1'
            ? _response(request, 200)
            : _response(request, 503, headers: {'retry-after': '0'});
    await api.getVideoForBackend(
        _videoId, BackendPlayback.manual(selected, '0'));
    expect(
        requests.map((request) => requestCookieValue(request.headers, 'ROUTE')),
        ['0', '1']);
  });

  test('noninteractive generic failures retain their existing single request',
      () async {
    respond = (request) async => _response(request, 500);
    await expectLater(
        api.getVideo(_videoId), throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
    expect(delays, isEmpty);
  });

  test('only the preferred backend receives a same-route retry', () async {
    final selector = BackendSelector(
        'ROUTE',
        const [
          BackendOption('0', 'Preferred'),
          BackendOption('1', 'Second'),
          BackendOption('2', 'Third'),
        ],
        automaticFallback: true);
    final selected = selector.withSelection(_account, '0');
    await database.upsertServer(selected);
    await database.useServer(selected);
    respond = (request) async => _response(request,
        requestCookieValue(request.headers, 'ROUTE') == '2' ? 200 : 503);
    final result = await load();
    expect(
        requests.map((request) => requestCookieValue(request.headers, 'ROUTE')),
        ['0', '0', '1', '2']);
    expect(result.backendPlayback!.retries, 2);
    expect(retries, 1);
    expect((await database.getCurrentlySelectedServer()).customHeaders,
        selected.customHeaders);
  });

  for (final change in [
    'listener',
    'proxy',
    'account',
    'selection',
    'session'
  ]) {
    test('interactive $change change invalidates pending retry', () async {
      wait = (_) async {
        switch (change) {
          case 'listener':
            current = false;
          case 'proxy':
            await NetworkProxy.instance.initialize(
                saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
                configureNative: false);
          case 'account':
            await database
                .upsertServer(_account.copyWith(authToken: 'changed'));
          case 'selection':
            const other = Server(url: 'https://other.example', id: 'other');
            await database.upsertServer(other);
            await database.useServer(other);
          case 'session':
            api.clearSessionCaches();
        }
      };
      await expectLater(load(), throwsA(isA<StateError>()));
      expect(requests, hasLength(1));
    });
  }

  test('interactive retry cannot exceed the shared fifteen-second budget',
      () async {
    respond = (request) async {
      now = now.add(const Duration(milliseconds: 14500));
      return _response(request, 503);
    };
    await expectLater(load(), throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
    expect(retries, 0);
    expect(delays, isEmpty);
  });

  test('interactive wait that outlives the deadline cannot dispatch again',
      () async {
    wait = (_) async => now = now.add(const Duration(seconds: 16));
    await expectLater(load(), throwsA(isA<TimeoutException>()));
    expect(requests, hasLength(1));
    expect(retries, 1);
  });

  test('concurrent same-key listeners share one retry and each receive notice',
      () async {
    final firstResponse = Completer<http.Response>();
    final firstRequest = Completer<http.Request>();
    final waiting = Completer<void>();
    final releaseWait = Completer<void>();
    var firstRetries = 0;
    var secondRetries = 0;
    respond = (request) async {
      if (requests.length == 1) {
        firstRequest.complete(request);
        return firstResponse.future;
      }
      return _response(request, 200);
    };
    wait = (_) {
      if (!waiting.isCompleted) waiting.complete();
      return releaseWait.future;
    };
    final first = load(
        observer: VideoLoadObserver(
            isCurrent: () => true, onRetry: () => firstRetries++));
    final request =
        await firstRequest.future.timeout(const Duration(seconds: 2));
    final second = load(
        observer: VideoLoadObserver(
            isCurrent: () => true, onRetry: () => secondRetries++));
    await _flush();
    firstResponse.complete(_response(request, 503));
    await waiting.future.timeout(const Duration(seconds: 2));
    await _flush();
    final pendingRequestCount = requests.length;
    final retryNotices = [firstRetries, secondRetries];
    releaseWait.complete();
    expect((await first).videoId, _videoId);
    expect((await second).videoId, _videoId);
    expect(pendingRequestCount, 1);
    expect(retryNotices, [1, 1]);
    expect(requests, hasLength(2));
    expect(delays, hasLength(1));
  });

  test('one stale listener cannot cancel another listener shared retry',
      () async {
    final waiting = Completer<void>();
    final releaseWait = Completer<void>();
    var firstActive = true;
    var secondRetries = 0;
    wait = (_) {
      if (!waiting.isCompleted) waiting.complete();
      return releaseWait.future;
    };
    final first = load(
        observer:
            VideoLoadObserver(isCurrent: () => firstActive, onRetry: () {}));
    final firstResult = expectLater(first, throwsA(isA<StateError>()));
    await waiting.future.timeout(const Duration(seconds: 2));
    final second = load(
        observer: VideoLoadObserver(
            isCurrent: () => true, onRetry: () => secondRetries++));
    await _flush();
    firstActive = false;
    releaseWait.complete();
    await firstResult;
    expect((await second).videoId, _videoId);
    expect(requests, hasLength(2));
    expect(secondRetries, 1);
    expect(delays, hasLength(1));
  });
}
