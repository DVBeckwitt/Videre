import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/nerdvpn_origin.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _videoId = '4D7u5KF7SP8';
const _starting = 'This backend is still starting and not yet available. '
    'Please wait for a short time or use another backend.';
const _blocked = 'This backend is blocked by Youtube. Please wait '
    'until it has refreshed itself or switch to another backend.';
const _account = Server(
    url: 'https://invidious.nerdvpn.de',
    id: 'nerdvpn',
    customHeaders: {'X-Test-Account': 'fixture', 'Cookie': 'COMPANION_ID=1'});

http.Response _response(http.Request request, int status, Object body,
        {Map<String, String> headers = const {}}) =>
    http.Response(jsonEncode(body), status, request: request, headers: {
      'content-type': 'application/json',
      ...headers,
    });

http.Response _success(http.Request request) =>
    _response(request, 200, {'videoId': _videoId, 'title': 'Test song'});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late Service api;
  late DateTime now;
  late Future<void> Function(Duration) wait;
  late Future<http.Response> Function(http.Request) respond;
  final requests = <http.Request>[];
  final delays = <Duration>[];

  setUp(() async {
    db = database = await SembastSqfDb.createInMemory();
    await database.upsertServer(_account);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    now = DateTime.utc(2026, 11, 10);
    requests.clear();
    delays.clear();
    wait = (delay) async => now = now.add(delay);
    respond = (request) async => requests.length == 1
        ? _response(request, 500, {'error': _starting})
        : _success(request);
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

  group('NerdVPN catalog', () {
    Future<void> discover(
        {Service? client,
        Server server = _account,
        Future<void> Function()? check}) async {
      await MusicStartupBudget.speculate(() => (client ?? api).searchMusicPage(
          'discover', SearchType.video, 1,
          server: server, beforeRequest: check ?? () async {}));
    }

    test(
        'foreground 429 defers background across clients but allows manual retry',
        () async {
      respond = (request) async => requests.length == 1
          ? _response(request, 429, {'error': 'rate_limited'},
              headers: {'retry-after': '7'})
          : _response(request, 200, []);
      final next = Service(httpClient: api.httpClient, now: () => now);
      Future<void> search() async {
        await api.searchMusic(
            'manual', SearchType.video, _account, () async {});
      }

      await expectLater(
          search(),
          throwsA(isA<InvidiousServiceError>().having(
              (e) => e.retryAfter, 'guidance', const Duration(seconds: 7))));
      await search();
      expect(delays, isEmpty);
      now = now.add(const Duration(seconds: 2));
      await expectLater(
          discover(client: next),
          throwsA(isA<RecordingRetryCooldown>().having(
              (e) => e.retryAfter, 'remaining', const Duration(seconds: 5))));
      expect(requests, hasLength(2));
      now = now.add(const Duration(seconds: 5));
      await discover(client: next);
      expect(requests, hasLength(3));
    });

    test('Discover 429 stays within the account and origin', () async {
      respond = (request) async => requests.length == 1
          ? _response(request, 429, {'error': 'rate_limited'},
              headers: {'retry-after': '2'})
          : _response(request, 200, []);
      await expectLater(discover(), throwsA(isA<InvidiousServiceError>()));
      await discover(server: _account.copyWith(id: 'other'));
      await discover(
          server: _account.copyWith(url: 'https://$nerdVpnOnionHost'));
      expect(
          api.musicSpeculationCooldown(_account), const Duration(seconds: 2));
      expect(api.recordingRetryCooldown(_account), isNull);
      expect(delays, isEmpty);
      expect(requests, hasLength(3));
    });

    test('an intervening 429 stops a queued Discover read', () async {
      respond = (request) async => requests.length == 1
          ? _response(request, 200, [])
          : _response(request, 429, {'error': 'rate_limited'},
              headers: {'retry-after': '7'});
      await discover();
      final waiting = Completer<void>();
      final resume = Completer<void>();
      wait = (delay) async {
        now = now.add(delay);
        waiting.complete();
        await resume.future;
      };
      final queued = discover();
      await waiting.future;
      await expectLater(
          api.searchMusic('manual', SearchType.video, _account, () async {}),
          throwsA(isA<InvidiousServiceError>()));
      resume.complete();
      await expectLater(
          queued,
          throwsA(isA<RecordingRetryCooldown>().having(
              (e) => e.retryAfter, 'remaining', const Duration(seconds: 7))));
      expect(requests, hasLength(2));
      expect(delays, [const Duration(seconds: 2)]);
    });

    test('background spacing rechecks cancellation before transport', () async {
      respond = (request) async => _response(request, 200, []);
      await discover();
      var current = true;
      wait = (delay) async {
        current = false;
        now = now.add(delay);
      };
      await expectLater(discover(check: () async {
        if (!current) throw StateError('retired');
      }), throwsStateError);
      expect(requests, hasLength(1));
      expect(delays.single, greaterThan(Duration.zero));
    });
  });

  for (final origin in [
    _account.url,
    'http://$nerdVpnOnionHost',
    'https://$nerdVpnOnionHost',
  ]) {
    test('$origin retries only the same video and account', () async {
      final account = _account.copyWith(url: origin);
      await database.upsertServer(account);
      await database.useServer(account);
      expect((await api.getVideo(_videoId)).videoId, _videoId);
      expect(requests, hasLength(2));
      expect(requests.last.url, requests.first.url);
      expect(requests.last.url.origin, origin);
      expect(requests.last.headers, requests.first.headers);
      expect(requests.last.headers['Cookie'], 'COMPANION_ID=1');
      expect(delays, [const Duration(seconds: 1)]);
    });
  }

  test('an unsaved validation account can recover without being selected',
      () async {
    const selected = Server(url: 'https://selected.example', id: 'selected');
    await database.upsertServer(selected);
    await database.useServer(selected);
    final unsaved = _account.copyWith(id: 'unsaved');
    expect(database.getAccount(unsaved.accountId), isNull);
    expect((await api.getVideo(_videoId, serverOverride: unsaved)).videoId,
        _videoId);
    expect(requests, hasLength(2));
    expect(
        requests.every((request) => request.url.origin == unsaved.url), isTrue);
    expect((await database.getCurrentlySelectedServer()).accountId,
        selected.accountId);
    expect(database.getAccount(unsaved.accountId), isNull);
  });

  test('Music song metadata recovers through its explicit server snapshot',
      () async {
    final song = await InvidiousMusicCatalogService(api: api).getSong(_videoId);
    expect(song.videoId, _videoId);
    expect(requests, hasLength(2));
  });

  Future<Server> selectMusicBackends(
      {bool automatic = true, bool thirdBackend = false}) async {
    final selector = BackendSelector(
      'COMPANION_ID',
      [
        const BackendOption('1', 'First'),
        const BackendOption('2', 'Second'),
        if (thirdBackend) const BackendOption('3', 'Third'),
      ],
      automaticFallback: automatic,
    );
    final account = selector.withSelection(
        _account.copyWith(backendSelector: selector), '1');
    await database.upsertServer(account);
    await database.useServer(account);
    return account;
  }

  Future<MusicTrack> loadMusic() =>
      InvidiousMusicCatalogService(api: api).getSong(_videoId,
          loadObserver:
              VideoLoadObserver(isCurrent: () => true, onRetry: () {}));

  Iterable<String?> attemptedBackends() => requests
      .map((request) => requestCookieValue(request.headers, 'COMPANION_ID'));

  for (final message in [_starting, _blocked]) {
    test('Music immediately tries an available alternate for: $message',
        () async {
      final account = await selectMusicBackends();
      respond = (request) async =>
          requestCookieValue(request.headers, 'COMPANION_ID') == '1'
              ? _response(request, 500, {'error': message})
              : _success(request);

      expect((await loadMusic()).videoId, _videoId);
      expect(
          requests.map((request) => request.url.origin).toSet(), {account.url});
      expect(requests.map((request) => request.headers['X-Test-Account']),
          everyElement('fixture'));
      expect(attemptedBackends(), ['1', '2']);
      expect(delays, isEmpty);
      expect((await database.getCurrentlySelectedServer()).customHeaders,
          account.customHeaders);
    });
  }

  test('Music keeps its same-route retry with automatic fallback disabled',
      () async {
    await selectMusicBackends(automatic: false);
    expect((await loadMusic()).videoId, _videoId);
    expect(attemptedBackends(), ['1', '1']);
    expect(delays, [const Duration(seconds: 1)]);
  });

  test('player-selected Music backend advances immediately on startup failure',
      () async {
    final account = await selectMusicBackends();
    respond = (request) async =>
        requestCookieValue(request.headers, 'COMPANION_ID') == '2'
            ? _response(request, 500, {'error': _starting})
            : _success(request);

    final loaded = await api.getMusicVideoForBackend(
        _videoId, BackendPlayback.manual(account, '2'));

    expect(loaded.backendPlayback!.retryIndex, 1);
    expect(attemptedBackends(), ['2', '1']);
    expect(delays, isEmpty);
  });

  test('player-selected Music backend honors instance cooldown before fallback',
      () async {
    final account = await selectMusicBackends();
    respond = (request) async => requests.length == 1
        ? _response(request, 500, {'error': _starting},
            headers: {'retry-after': '2'})
        : _success(request);

    await api.getMusicVideoForBackend(
        _videoId, BackendPlayback.manual(account, '2'));

    expect(attemptedBackends(), ['2', '2']);
    expect(delays, [const Duration(seconds: 2)]);
  });

  test('player-selected Music backend cannot advance after a session change',
      () async {
    final account = await selectMusicBackends();
    respond = (request) async {
      api.clearSessionCaches();
      return _response(request, 500, {'error': _starting});
    };

    await expectLater(
        api.getMusicVideoForBackend(
            _videoId, BackendPlayback.manual(account, '2')),
        throwsStateError);

    expect(attemptedBackends(), ['2']);
    expect(delays, isEmpty);
  });

  test('Music media recovery waits for startup only on the last backend',
      () async {
    await selectMusicBackends(thirdBackend: true);
    var lastAttempts = 0;
    respond = (request) async {
      final backend = requestCookieValue(request.headers, 'COMPANION_ID');
      if (backend == '2' || backend == '3' && ++lastAttempts == 1) {
        return _response(request, 500, {'error': _starting});
      }
      return _success(request);
    };
    final song = await loadMusic();
    final video =
        song.playbackVideo!.copyWith(musicMetadata: song.musicMetadata);

    final loaded = await api.retryVideoBackend(video, isCurrent: () => true);

    expect(attemptedBackends(), ['1', '2', '3', '3']);
    expect(delays, [const Duration(seconds: 1)]);
    expect(loaded!.musicMetadata, video.musicMetadata);
    expect(loaded.backendPlayback!.retryIndex, 2);
  });

  for (final retryAfter in ['2', '60', 'invalid']) {
    test('Music honors Retry-After $retryAfter before choosing a route',
        () async {
      await selectMusicBackends();
      respond = (request) async => _response(request, 500, {'error': _blocked},
          headers: {'retry-after': retryAfter});
      await expectLater(loadMusic(), throwsA(isA<InvidiousServiceError>()));
      expect(attemptedBackends(), retryAfter == '2' ? ['1', '1'] : ['1']);
      expect(delays, retryAfter == '2' ? [const Duration(seconds: 2)] : []);
    });
  }

  test('concurrent Video and Music share the request for each backend',
      () async {
    await selectMusicBackends();
    final first = Completer<void>();
    final second = Completer<void>();
    final counts = <int, int>{};
    void requested(BackendPlayback route) {
      final count =
          counts.update(route.retryIndex, (n) => n + 1, ifAbsent: () => 1);
      if (count == 2) (route.retryIndex == 0 ? first : second).complete();
    }

    respond = (request) async {
      final preferred =
          requestCookieValue(request.headers, 'COMPANION_ID') == '1';
      await (preferred ? first : second).future;
      return preferred
          ? _response(request, 500, {'error': _blocked})
          : _success(request);
    };
    VideoLoadObserver observer() => VideoLoadObserver(
        isCurrent: () => true,
        onRetry: () => fail('Unexpected same-route retry'));
    final videos = await Future.wait([
      api.getVideo(_videoId,
          onBackendRequest: requested, loadObserver: observer()),
      api.getMusicVideo(_videoId,
          onBackendRequest: requested, loadObserver: observer()),
    ]).timeout(const Duration(seconds: 3));
    expect(videos.map((video) => video.videoId), [_videoId, _videoId]);
    expect(attemptedBackends(), ['1', '2']);
    expect(delays, isEmpty);
  });

  test('selecting the first account stops unsaved validation recovery',
      () async {
    await database.deleteServerById(_account);
    expect(await database.getServers(), isEmpty);
    wait = (_) async => database
        .upsertServer(const Server(url: 'https://new.example', id: 'new'));
    await expectLater(api.getVideo(_videoId, serverOverride: _account),
        throwsA(isA<StateError>()));
    expect(requests, hasLength(1));
  });

  test('a route change during the retry discards its successful response',
      () async {
    respond = (request) async {
      if (requests.length == 1) {
        return _response(request, 500, {'error': _starting});
      }
      await NetworkProxy.instance.initialize(
          saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
          configureNative: false);
      return _success(request);
    };
    await expectLater(api.getVideo(_videoId, serverOverride: _account),
        throwsA(isA<StateError>()));
    expect(requests, hasLength(2));
  });

  test('returning to an account does not revive a previous session retry',
      () async {
    const other = Server(url: 'https://other.example', id: 'other');
    await database.upsertServer(other);
    await database.useServer(_account);
    wait = (_) async {
      await database.useServer(other);
      api.clearSessionCaches();
      await database.useServer(_account);
      api.clearSessionCaches();
    };
    await expectLater(api.getVideo(_videoId), throwsA(isA<StateError>()));
    expect(requests, hasLength(1));
  });

  test('the startup error is retried only once', () async {
    respond = (request) async => _response(request, 500, {'error': _starting});
    await expectLater(
        api.getVideo(_videoId),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 500)));
    expect(requests, hasLength(2));
    expect(delays, hasLength(1));
  });

  for (final interactive in [false, true]) {
    for (final message in [_starting, _blocked]) {
      test(
          'unavailable NerdVPN backend recovers on another route, interactive=$interactive: $message',
          () async {
        final selector = BackendSelector(
            'COMPANION_ID',
            const [
              BackendOption('1', 'First'),
              BackendOption('2', 'Second'),
              BackendOption('3', 'Third'),
              BackendOption('4', 'Fourth'),
            ],
            automaticFallback: true);
        final account = selector.withSelection(
            _account.copyWith(backendSelector: selector), '1');
        await database.upsertServer(account);
        await database.useServer(account);
        respond = (request) async =>
            requestCookieValue(request.headers, 'COMPANION_ID') == '1'
                ? _response(request, 500, {'error': message})
                : _success(request);
        final loaded = await api.getVideo(_videoId,
            loadObserver: interactive
                ? VideoLoadObserver(isCurrent: () => true, onRetry: () {})
                : null);
        expect(loaded.videoId, _videoId);
        expect(attemptedBackends(), ['1', '2']);
        expect(delays, isEmpty);
        expect(loaded.backendPlayback!.retryIndex, 1);
        expect((await database.getCurrentlySelectedServer()).customHeaders,
            account.customHeaders);
      });
    }
  }

  for (final message in [_starting, _blocked]) {
    test(
        'interactive unavailable backends stop after two distinct alternatives: $message',
        () async {
      final selector = BackendSelector(
          'COMPANION_ID',
          const [
            BackendOption('1', 'First'),
            BackendOption('2', 'Second'),
            BackendOption('3', 'Third'),
            BackendOption('4', 'Fourth'),
          ],
          automaticFallback: true);
      final account = selector.withSelection(
          _account.copyWith(backendSelector: selector), '1');
      await database.upsertServer(account);
      await database.useServer(account);
      respond = (request) async => _response(request, 500, {'error': message});
      await expectLater(
          api.getVideo(_videoId,
              loadObserver:
                  VideoLoadObserver(isCurrent: () => true, onRetry: () {})),
          throwsA(isA<InvidiousServiceError>()));
      expect(attemptedBackends(), ['1', '2', '3']);
      expect(delays, isEmpty);
      expect((await database.getCurrentlySelectedServer()).customHeaders,
          account.customHeaders);
    });
  }

  test('a rate limit after startup recovery cannot schedule a third request',
      () async {
    respond = (request) async => requests.length == 1
        ? _response(request, 500, {'error': _starting})
        : _response(request, 429, {'error': 'rate_limited'},
            headers: {'retry-after': '0'});
    await expectLater(
        api.getVideo(_videoId),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 429)));
    expect(requests, hasLength(2));
    expect(delays, hasLength(1));
  });

  for (final (status, message) in [
    (500, 'Unrelated internal error'),
    (500, 'access_denied'),
    (503, 'unavailable'),
    (403, _starting),
    (429, 'rate_limited'),
  ]) {
    test('$status $message is not a startup retry', () async {
      respond =
          (request) async => _response(request, status, {'error': message});
      await expectLater(
          api.getVideo(_videoId), throwsA(isA<InvidiousServiceError>()));
      expect(requests, hasLength(1));
      expect(delays, isEmpty);
    });
  }

  for (final origin in [
    'https://other.example',
    'https://invidious.nerdvpn.de.example',
    'http://invidious.nerdvpn.de',
    'https://invidious.nerdvpn.de:8443',
  ]) {
    test('startup wording from $origin does not trigger recovery', () async {
      await expectLater(
          api.getVideo(_videoId,
              serverOverride: Server(url: origin, id: 'unsaved')),
          throwsA(isA<InvidiousServiceError>()));
      expect(requests, hasLength(1));
      expect(delays, isEmpty);
    });
  }

  test('an HTML gateway error is not retried', () async {
    respond = (request) async => http.Response('<html>$_starting</html>', 500,
        request: request, headers: {'content-type': 'text/html'});
    await expectLater(
        api.getVideo(_videoId), throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
    expect(delays, isEmpty);
  });

  for (final header in ['2', 'date']) {
    test('a short Retry-After $header is honored', () async {
      final value = header == 'date'
          ? HttpDate.format(now.add(const Duration(seconds: 2)))
          : header;
      respond = (request) async => requests.length == 1
          ? _response(request, 500, {'error': _starting},
              headers: {'retry-after': value})
          : _success(request);
      await api.getVideo(_videoId);
      expect(requests, hasLength(2));
      expect(delays, [const Duration(seconds: 2)]);
    });
  }

  test('a long server cooldown is not clamped into an early retry', () async {
    respond = (request) async => _response(request, 500, {'error': _starting},
        headers: {'retry-after': '60'});
    await expectLater(
        api.getVideo(_videoId), throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
    expect(delays, isEmpty);
  });

  test('a malformed server cooldown cannot become an immediate startup retry',
      () async {
    respond = (request) async => _response(request, 500, {'error': _starting},
        headers: {'retry-after': 'not-a-date'});
    await expectLater(
        api.getVideo(_videoId),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.retryAfterIsInvalid, 'invalid', isTrue)));
    expect(requests, hasLength(1));
    expect(delays, isEmpty);
  });

  test('no retry fits after the first response consumes the request budget',
      () async {
    respond = (request) async {
      now = now.add(const Duration(milliseconds: 14500));
      return _response(request, 500, {'error': _starting});
    };
    await expectLater(
        api.getVideo(_videoId), throwsA(isA<InvidiousServiceError>()));
    expect(requests, hasLength(1));
    expect(delays, isEmpty);
  });

  test('a delayed wait cannot send a request after the deadline', () async {
    wait = (_) async => now = now.add(const Duration(seconds: 16));
    await expectLater(api.getVideo(_videoId), throwsA(isA<TimeoutException>()));
    expect(requests, hasLength(1));
  });

  testWidgets('an expired operation cannot retry when its wait completes late',
      (tester) async {
    final pendingWait = Completer<void>();
    wait = (_) => pendingWait.future;
    final completed =
        expectLater(api.getVideo(_videoId), throwsA(isA<TimeoutException>()));
    await tester.pump();
    expect(delays, hasLength(1));
    await tester.pump(const Duration(seconds: 15));
    await completed;
    pendingWait.complete();
    await tester.pump();
    expect(requests, hasLength(1));
  });

  for (final override in [false, true]) {
    for (final change in ['selection', 'account', 'profile', 'proxy']) {
      test('$change changes stop ${override ? 'override' : 'normal'} recovery',
          () async {
        final initial = await database.getCurrentlySelectedServer();
        wait = (_) async {
          switch (change) {
            case 'selection':
              const other = Server(url: 'https://other.example', id: 'other');
              await database.upsertServer(other);
              await database.useServer(other);
            case 'account':
              await database.upsertServer(initial.copyWith(authToken: 'new'));
            case 'profile':
              final other = await database.createProfile('Other');
              await database.useProfile(other.id);
            case 'proxy':
              await NetworkProxy.instance.initialize(
                  saved: '{"enabled":true,"host":"127.0.0.1","port":19050}',
                  configureNative: false);
          }
        };
        await expectLater(
            api.getVideo(_videoId, serverOverride: override ? initial : null),
            throwsA(isA<StateError>()));
        expect(requests, hasLength(1));
      });
    }
  }
}
