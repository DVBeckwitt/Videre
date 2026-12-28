import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/native_proxy_http_client.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/dash_manifest_resolver.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _videoJson =
    '{"videoId":"test-video","title":"Test","adaptiveFormats":[],"formatStreams":[],"captions":[]}';
const _startingBackend =
    'This backend is still starting and not yet available. '
    'Please wait for a short time or use another backend.';
const _blockedBackend = 'This backend is blocked by Youtube. Please wait '
    'until it has refreshed itself or switch to another backend.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Server instance;
  late Service api;
  late MockClient client;

  Server configured({bool enabled = true, bool preferences = false}) {
    final selector = BackendSelector(
        preferences ? 'PREFS' : 'ROUTE',
        const [
          BackendOption('0', 'First'),
          BackendOption('1', 'Second'),
          BackendOption('2', 'Third'),
          BackendOption('3', 'Fourth'),
        ],
        automaticFallback: enabled,
        preferenceField: preferences ? 'current_companion' : null);
    return selector.withSelection(
        Server(
            url: 'https://instance.example',
            customHeaders: {
              'Cookie':
                  'SID=manual-session; PREFS=${Uri.encodeQueryComponent('{"theme":"dark","volume":35}')}',
              'X-Instance': 'preserved',
            },
            sidCookie: 'SID=account-session'),
        '0');
  }

  void respond(Future<http.Response> Function(http.Request) handler) {
    client = MockClient(handler);
    api = Service(httpClient: client);
    addTearDown(client.close);
  }

  http.Response ok() => http.Response(_videoJson, 200,
      headers: {'content-type': 'application/json'});
  http.Response failed(int code) =>
      http.Response('{"error":"unavailable"}', code,
          headers: {'content-type': 'application/json'});

  test('request snapshots retain their attempt index as retries advance', () {
    final first = BackendPlayback(configured());
    final second = first.next()!;
    final third = second.next()!;
    expect([first.retryIndex, second.retryIndex, third.retryIndex], [0, 1, 2]);
    expect(
        [first.label, second.label, third.label], ['First', 'Second', 'Third']);
    expect(first.canRetry, isFalse);
    expect(first.retries, 2);
  });

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    instance = configured();
    await db.upsertServer(instance);
    instance = await db.getCurrentlySelectedServer();
  });
  tearDown(() => db.close());

  test('playback reliability persists scoped counts and stable backend keys',
      () async {
    final owner = db.forProfile(db.profileId);
    final other = await db.createProfile('Another listener');
    final revision = PlaybackReliability.revision;
    final target = revision.value + 3;
    final committed = Completer<void>();
    void onChanged() {
      if (revision.value == target) committed.complete();
    }

    revision.addListener(onChanged);
    addTearDown(() => revision.removeListener(onChanged));
    expect(PlaybackReliability.account(owner, instance).score, 0.5);
    PlaybackReliability.record(db, instance, backendIndex: 0, success: true);
    PlaybackReliability.record(db, instance, backendIndex: 1, success: false);
    PlaybackReliability.record(db, instance, backendIndex: 0, success: true);
    await db.useProfile(other.id);
    await committed.future;

    final account = PlaybackReliability.account(owner, instance);
    final first = PlaybackReliability.backend(owner, instance, 0);
    final second = PlaybackReliability.backend(owner, instance, 1);
    expect((account.successes, account.failures), (2, 1));
    expect((first.successes, first.failures), (2, 0));
    expect((second.successes, second.failures), (0, 1));
    expect(first.score, greaterThan(account.score));
    expect(second.score, lessThan(0.5));
    expect(PlaybackReliability.account(db, instance).attempts, 0);

    final selector = instance.backendSelector!;
    final reordered = instance.copyWith(
        backendSelector: BackendSelector(
            selector.cookieName, selector.options.reversed.toList()));
    expect(PlaybackReliability.backend(owner, reordered, 3).successes, 2);
    final stored = owner
        .getAllSettings()
        .singleWhere((setting) => setting.name == 'playback-reliability-v1')
        .value;
    expect(stored, isNot(contains(instance.url)));
    expect(stored, isNot(contains('account-session')));
    expect(stored, isNot(contains(selector.cookieName)));
  });

  test('shared backup outcomes belong only to the listening profile', () async {
    final sharedProfile = await db.createProfile('Backup account owner');
    final owner = db.forProfile(db.profileId);
    final shared = db.forProfile(sharedProfile.id);
    final account = instance.copyWith(
        id: 'shared-account',
        profileId: sharedProfile.id,
        url: 'https://backup.example/first');
    await shared.upsertServer(account);
    final revision = PlaybackReliability.revision;
    final recorded = Completer<void>();
    void onChanged() {
      if (!recorded.isCompleted &&
          PlaybackReliability.backend(owner, account, 0).attempts == 1) {
        recorded.complete();
      }
    }

    revision.addListener(onChanged);
    addTearDown(() => revision.removeListener(onChanged));
    PlaybackReliability.record(owner, account,
        backendIndex: 0, success: true, accountOwner: shared);
    await recorded.future.timeout(const Duration(seconds: 3));
    expect(PlaybackReliability.account(owner, account).successes, 1);
    expect(PlaybackReliability.account(shared, account).attempts, 0);
    expect(PlaybackReliability.account(owner, instance).attempts, 0);
    expect(
        PlaybackReliability.account(
                owner, account.copyWith(url: 'https://backup.example/second'))
            .attempts,
        0);
  });

  test('temporary metadata failure retries with isolated alternate headers',
      () async {
    final routes = <String?>[];
    respond((request) async {
      routes.add(requestCookieValue(request.headers, 'ROUTE'));
      expect(requestCookieValue(request.headers, 'SID'), 'manual-session');
      expect(request.headers['x-instance'], 'preserved');
      return routes.length == 1 ? failed(502) : ok();
    });
    final video = await api.getVideo('test-video');
    expect(routes, ['0', '1']);
    expect(
        video.backendPlayback!.server.backendSelector!
            .selectedValue(video.backendPlayback!.server),
        '1');
    expect(video.backendPlayback!.retries, 1);
    expect((await db.getCurrentlySelectedServer()).customHeaders,
        instance.customHeaders);
    final serialized = jsonEncode(video.toJson());
    expect(serialized, isNot(contains('backendPlayback')));
    expect(serialized, isNot(contains('manual-session')));
    expect(serialized, isNot(contains('account-session')));
  });

  for (final status in [401, 403, 404, 429, 500]) {
    test('HTTP $status is not a backend failover signal', () async {
      var calls = 0;
      respond((_) async {
        calls++;
        return failed(status);
      });
      await expectLater(
          api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
      expect(calls, 1);
    });
  }

  for (final message in [_startingBackend, _blockedBackend]) {
    test(
        'explicit backend-unavailable HTTP 500 tries a healthy alternative: $message',
        () async {
      final routes = <String?>[];
      respond((request) async {
        routes.add(requestCookieValue(request.headers, 'ROUTE'));
        return routes.length == 1
            ? http.Response(jsonEncode({'error': message}), 500,
                request: request, headers: {'content-type': 'application/json'})
            : ok();
      });
      final video = await api.getVideo('test-video');
      expect(routes, ['0', '1']);
      expect(video.backendPlayback!.retryIndex, 1);
      expect((await db.getCurrentlySelectedServer()).customHeaders,
          instance.customHeaders);
    });

    test(
        'explicit backend-unavailable HTTP 500 shares the two-alternative budget: $message',
        () async {
      final routes = <String?>[];
      respond((request) async {
        routes.add(requestCookieValue(request.headers, 'ROUTE'));
        return http.Response(jsonEncode({'error': message}), 500,
            request: request, headers: {'content-type': 'application/json'});
      });
      await expectLater(
          api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
      expect(routes, ['0', '1', '2']);
    });

    test(
        'explicit backend-unavailable HTTP 500 obeys automatic fallback opt-out: $message',
        () async {
      await db.upsertServer(configured(enabled: false).copyWith(inUse: true));
      var calls = 0;
      respond((request) async {
        calls++;
        return http.Response(jsonEncode({'error': message}), 500,
            request: request, headers: {'content-type': 'application/json'});
      });
      await expectLater(
          api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
      expect(calls, 1);
    });
  }

  test('only structured, exact backend-unavailable HTTP 500 is eligible', () {
    final normalized = _blockedBackend
        .replaceAll('Youtube', 'YouTube')
        .replaceAll(' Please wait ', '\n  Please wait\n');
    expect(
        isBackendRetryable(InvidiousServiceError('Display text',
            statusCode: 500, errorCode: normalized)),
        isTrue);
    for (final error in [
      InvidiousServiceError(_startingBackend, statusCode: 500),
      InvidiousServiceError('Unrelated',
          statusCode: 500, errorCode: 'unavailable'),
      InvidiousServiceError('Similar wording',
          statusCode: 500, errorCode: '$_startingBackend Please retry.'),
      InvidiousServiceError('HTML',
          statusCode: 500, errorCode: _startingBackend, responseWasHtml: true),
      for (final status in [401, 403, 404, 429])
        InvidiousServiceError('Refused',
            statusCode: status, errorCode: _startingBackend),
      InvidiousServiceError('Cooldown',
          statusCode: 500,
          errorCode: _startingBackend,
          retryAfter: const Duration(seconds: 1)),
      InvidiousServiceError('Invalid cooldown',
          statusCode: 500,
          errorCode: _startingBackend,
          retryAfterIsInvalid: true),
      InvidiousServiceError('Gateway',
          statusCode: 500, errorCode: 'unavailable', isGatewayResponse: true),
    ]) {
      expect(isBackendRetryable(error), isFalse,
          reason: '${error.message}/${error.statusCode}');
    }
  });

  test(
      'explicit fallback opt-out prevents retries and preserves the preference',
      () async {
    await db.upsertServer(configured(enabled: false).copyWith(inUse: true));
    var calls = 0;
    respond((_) async {
      calls++;
      return failed(503);
    });
    await expectLater(
        api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
    expect(calls, 1);
    expect(
        requestCookieValue(
            (await db.getCurrentlySelectedServer()).customHeaders, 'ROUTE'),
        '0');
  });

  test('initial load exhausts at most two different alternatives', () async {
    final routes = <String?>[];
    respond((request) async {
      routes.add(requestCookieValue(request.headers, 'ROUTE'));
      return failed(504);
    });
    await expectLater(
        api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
    expect(routes, ['0', '1', '2']);
  });

  for (final resetSession in [false, true]) {
    test(
        'an unobserved alternate drops a queued 429 retry on '
        '${resetSession ? 'session reset' : 'account change'}', () async {
      final requested = <String?>[];
      client = MockClient((request) async {
        requested.add(requestCookieValue(request.headers, 'ROUTE'));
        if (requested.length == 1) return failed(503);
        if (requested.length == 2) {
          return http.Response('{"error":"slow down"}', 429,
              request: request,
              headers: {
                'retry-after': '1',
                'content-type': 'application/json'
              });
        }
        return ok();
      });
      addTearDown(client.close);
      api = Service(
          httpClient: client,
          wait: (_) async {
            if (resetSession) {
              api.clearSessionCaches();
            } else {
              await db.useServer(const Server(
                  id: 'new-account', url: 'https://instance.example'));
            }
          });

      await expectLater(api.getVideo('test-video'), throwsStateError);
      expect(requested, ['0', '1']);
    });
  }

  test('playback learns working alternatives from ordinary metadata requests',
      () async {
    final routes = <String?>[];
    respond((request) async {
      final route = requestCookieValue(request.headers, 'ROUTE');
      routes.add(route);
      return route == '2'
          ? http.Response(
              jsonEncode({
                'videoId': 'test-video',
                'dashUrl':
                    'https://instance.example/api/manifest/dash/id/test-video',
              }),
              200,
              headers: {'content-type': 'application/json'})
          : http.Response(jsonEncode({'error': _blockedBackend}), 500,
              request: request, headers: {'content-type': 'application/json'});
    });
    await api.getVideo('test-video');
    expect(routes, ['0', '1', '2']);
    routes.clear();
    await api.getMusicVideo('test-video');
    expect(routes, ['0', '2']);
    expect((await db.getCurrentlySelectedServer()).customHeaders,
        instance.customHeaders);
    api.clearSessionCaches();
    routes.clear();
    await api.getVideo('test-video');
    expect(routes, ['0', '1', '2']);
  });

  for (final (description, fields, usable) in [
    ('empty formats', {'formatStreams': []}, false),
    ('foreign manifest', {'dashUrl': 'https://other.example/manifest'}, false),
    (
      'retired format',
      {
        'formatStreams': [
          {
            'url': 'https://instance.example/stream',
            'type': 'video/mp4',
            'itag': '22',
            'quality': 'hd720'
          }
        ]
      },
      false
    ),
    (
      'unsupported format',
      {
        'formatStreams': [
          {
            'url': 'https://instance.example/stream',
            'type': 'text/html',
            'itag': '18',
            'quality': 'medium'
          }
        ]
      },
      false
    ),
    (
      'admitted stream',
      {
        'formatStreams': [
          {
            'url': 'https://instance.example/stream',
            'type': 'video/mp4',
            'itag': '18',
            'quality': 'medium'
          }
        ]
      },
      true
    ),
  ]) {
    test('backend health uses offered media from $description', () async {
      final routes = <String?>[];
      respond((request) async {
        final route = requestCookieValue(request.headers, 'ROUTE');
        routes.add(route);
        return route == '0'
            ? http.Response(jsonEncode({'error': _blockedBackend}), 500,
                request: request, headers: {'content-type': 'application/json'})
            : http.Response(
                jsonEncode({'videoId': 'test-video', ...fields}), 200,
                headers: {'content-type': 'application/json'});
      });
      await api.getVideoForBackend('test-video',
          BackendPlayback.manual(instance, '2', health: api.backendHealth));
      await api.getVideo('test-video');
      expect(routes, ['2', '0', usable ? '2' : '1']);
    });
  }

  for (final music in [true, false]) {
    test(
        'a zero-duration DASH link informs backend order only for Watch (music=$music)',
        () async {
      final routes = <String?>[];
      respond((request) async {
        final route = requestCookieValue(request.headers, 'ROUTE');
        routes.add(route);
        return route == '0'
            ? failed(502)
            : http.Response(
                jsonEncode({
                  'videoId': 'test-video',
                  'isListed': true,
                  'lengthSeconds': 0,
                  'dashUrl': '${instance.url}/api/manifest/dash/id/test-video',
                  'adaptiveFormats': [],
                  'formatStreams': [],
                }),
                200,
                headers: {'content-type': 'application/json'});
      });
      final route =
          BackendPlayback.manual(instance, '2', health: api.backendHealth);
      if (music) {
        await api.getMusicVideoForBackend('test-video', route);
      } else {
        await api.getVideoForBackend('test-video', route);
      }
      await api.getVideo('test-video');
      expect(routes, ['2', '0', music ? '1' : '2']);
    });
  }

  test('explicit server callers retain their routing and retry ownership',
      () async {
    final routes = <String?>[];
    respond((request) async {
      routes.add(requestCookieValue(request.headers, 'ROUTE'));
      return failed(503);
    });
    await expectLater(api.getVideo('test-video', serverOverride: instance),
        throwsA(isA<InvidiousServiceError>()));
    expect(routes, ['0']);
  });

  test('NerdVPN Companion outages temporarily exclude the failed alternatives',
      () async {
    final nerdVpn = instance.copyWith(url: 'https://invidious.nerdvpn.de');
    await db.upsertServer(nerdVpn);
    await db.useServer(nerdVpn);
    final routes = <String?>[];
    respond((request) async {
      final route = requestCookieValue(request.headers, 'ROUTE');
      routes.add(route);
      return route == '3'
          ? ok()
          : http.Response(jsonEncode({'error': _blockedBackend}), 500,
              request: request, headers: {'content-type': 'application/json'});
    });
    await expectLater(
        api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
    expect(routes, ['0', '1', '2']);
    routes.clear();
    await api.getVideo('test-video');
    expect(routes, ['0', '3']);
  });

  test('a new item tries an untested alternative before recent gateway errors',
      () async {
    final routes = <String?>[];
    respond((request) async {
      final route = requestCookieValue(request.headers, 'ROUTE');
      routes.add(route);
      return switch (route) {
        '0' => failed(502),
        '1' => failed(503),
        '2' => failed(504),
        '3' => http.Response(
            jsonEncode(
                {'videoId': request.url.pathSegments.last, 'title': 'Next'}),
            200,
            headers: {'content-type': 'application/json'}),
        _ => throw StateError('Unexpected route'),
      };
    });
    await expectLater(
        api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
    expect(routes, ['0', '1', '2']);
    routes.clear();
    await api.getVideo('next-video');
    expect(routes, ['0', '3']);
  });

  test('metadata and media recovery share one budget and preserve PREFS',
      () async {
    instance = configured(preferences: true).copyWith(inUse: true);
    await db.upsertServer(instance);
    final choices = <int>[];
    respond((request) async {
      final prefs = jsonDecode(Uri.decodeQueryComponent(
          requestCookieValue(request.headers, 'PREFS')!)) as Map;
      expect(prefs['theme'], 'dark');
      expect(prefs['volume'], 35);
      expect(requestCookieValue(request.headers, 'SID'), 'manual-session');
      choices.add(prefs['current_companion'] as int);
      return choices.length == 2 ? failed(503) : ok();
    });
    final first = await api.getVideo('test-video');
    final recoveringLabels = <String>[];
    final recovered = await api.retryVideoBackend(first,
        isCurrent: () => true,
        onRetry: (request) => recoveringLabels.add(request.label));
    expect(choices, [0, 1, 2]);
    expect(recoveringLabels, ['Second', 'Third']);
    expect(recovered!.backendPlayback!.retries, 2);
    expect(
        instance.backendSelector!.selectedValue(first.backendPlayback!.server),
        '0');
    expect(
        instance.backendSelector!
            .selectedValue(recovered.backendPlayback!.server),
        '2');
    expect(
        await api.retryVideoBackend(recovered, isCurrent: () => true), isNull);
    expect(choices, hasLength(3));
    expect((await db.getCurrentlySelectedServer()).customHeaders,
        instance.customHeaders);
  });

  test('backend recovery retains music metadata from the catalog', () async {
    respond((_) async => ok());
    const music =
        MusicMetadata(title: 'Song', artist: 'Artist', album: 'Album');
    final video =
        (await api.getVideo('test-video')).copyWith(musicMetadata: music);
    final recovered = await api.retryVideoBackend(video, isCurrent: () => true);
    expect(recovered!.musicMetadata, music);
    expect(recovered.title, 'Song');
    expect(recovered.author, 'Artist');
    expect(recovered.backendPlayback!.retryIndex, 1);
  });

  for (final entryPoint in [
    'normal',
    'interactive',
    'explicit server',
    'manual backend',
    'backend recovery',
    'same-route refresh',
  ]) {
    test('$entryPoint rejects metadata for another video without retrying',
        () async {
      final routes = <String?>[];
      var wrongVideo = false;
      respond((request) async {
        routes.add(requestCookieValue(request.headers, 'ROUTE'));
        return wrongVideo
            ? http.Response(
                _videoJson.replaceFirst('test-video', 'other-video'), 200,
                headers: {'content-type': 'application/json'})
            : ok();
      });
      final initial = await api.getVideo('test-video');
      routes.clear();
      wrongVideo = true;
      final Future<Object?> result;
      switch (entryPoint) {
        case 'normal':
          result = api.getVideo('test-video');
        case 'interactive':
          result = api.getVideo('test-video',
              loadObserver: VideoLoadObserver(
                  isCurrent: () => true,
                  onRetry: () => fail('Wrong video is not transient')));
        case 'explicit server':
          result = api.getVideo('test-video', serverOverride: instance);
        case 'manual backend':
          result = api.getVideoForBackend(
              'test-video', BackendPlayback.manual(instance, '1'));
        case 'backend recovery':
          result = api.retryVideoBackend(initial, isCurrent: () => true);
        case 'same-route refresh':
          result = api.refreshPlaybackVideo(initial, isCurrent: () => true);
        default:
          throw StateError('Unknown fixture entry point');
      }
      await expectLater(result, throwsA(isA<FormatException>()));
      expect(routes, [
        if (entryPoint == 'manual backend' || entryPoint == 'backend recovery')
          '1'
        else
          '0',
      ]);
      expect((await db.getCurrentlySelectedServer()).customHeaders,
          instance.customHeaders);
      expect(initial.videoId, 'test-video');
    });
  }

  test('a server change during failed metadata stops retries', () async {
    var calls = 0;
    respond((_) async {
      calls++;
      await db.useServer(const Server(url: 'https://other.example'));
      return failed(503);
    });
    await expectLater(
        api.getVideo('test-video'), throwsA(isA<InvidiousServiceError>()));
    expect(calls, 1);
  });

  test('changed settings invalidate recovery even on the same instance',
      () async {
    var calls = 0;
    respond((_) async {
      calls++;
      return ok();
    });
    final video = await api.getVideo('test-video');
    await db.upsertServer(instance.copyWith(sidCookie: 'SID=new-session'));
    expect(await api.retryVideoBackend(video, isCurrent: () => true), isNull);
    expect(calls, 1);
  });

  test('successful metadata from an old selected server is discarded',
      () async {
    respond((_) async {
      await db.useServer(const Server(url: 'https://other.example'));
      return ok();
    });
    await expectLater(api.getVideo('test-video'), throwsStateError);
  });

  test('a new proxy policy invalidates the old playback recovery context',
      () async {
    respond((_) async => ok());
    final video = await api.getVideo('test-video');
    final savedPolicy = jsonEncode(NetworkProxy.instance.config.toJson());
    await NetworkProxy.instance
        .initialize(saved: savedPolicy, configureNative: false);
    expect(video.backendPlayback!.canRetry, isFalse);
    expect(await api.retryVideoBackend(video, isCurrent: () => true), isNull);
  });

  test(
      'duplicate errors cannot launch simultaneous recovery or revive a stopped video',
      () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    var active = true;
    var calls = 0;
    respond((_) async {
      calls++;
      if (calls > 1) {
        started.complete();
        await finish.future;
      }
      return ok();
    });
    final video = await api.getVideo('test-video');
    final recovery = api.retryVideoBackend(video, isCurrent: () => active);
    await started.future;
    expect(await api.retryVideoBackend(video, isCurrent: () => active), isNull);
    active = false;
    finish.complete();
    expect(await recovery, isNull);
    expect(calls, 2);
    expect(video.backendPlayback!.retries, 1);
  });

  for (final (code, failures) in [
    ('NATIVE_HTTP_CONNECT', 1),
    ('NATIVE_HTTP_CONNECT', 2),
    ('NATIVE_HTTP_ERROR', 1),
    ('GATEWAY_AUTH_REQUIRED', 1),
  ]) {
    test('native metadata recovery for $code after $failures failures',
        () async {
      final selector = configured(preferences: true).backendSelector!;
      final account = selector.withSelection(
          const Server(url: 'https://eu.yt.chocolatemoo53.com'), '0');
      await db.upsertServer(account);
      await db.useServer(account);
      const channel = MethodChannel('videre/proxy');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final companions = <String?>[];
      final waits = <Duration>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'request');
        final uri = Uri.parse((call.arguments as Map)['url'] as String);
        companions.add(uri.queryParameters['companion']);
        if (companions.length <= failures) throw PlatformException(code: code);
        return {
          'statusCode': 200,
          'headers': {'content-type': 'application/json'},
          'body': Uint8List.fromList(utf8.encode(_videoJson)),
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final native = NativeProxyHttpClient();
      addTearDown(native.close);
      api =
          Service(httpClient: native, wait: (delay) async => waits.add(delay));
      final result = api.getVideo('test-video',
          loadObserver: VideoLoadObserver(
              isCurrent: () => true, onRetry: () {}, playbackOnly: true));
      if (code == 'NATIVE_HTTP_CONNECT') {
        expect((await result).backendPlayback!.retryIndex, failures - 1);
        expect(companions, ['1', '1', if (failures == 2) '2']);
        expect(waits, [const Duration(seconds: 1)]);
      } else {
        await expectLater(
            result,
            throwsA(code == 'GATEWAY_AUTH_REQUIRED'
                ? isA<GatewayAuthenticationRequired>()
                : isA<http.ClientException>()));
        expect(companions, ['1']);
        expect(waits, isEmpty);
      }
      expect((await db.getCurrentlySelectedServer()).customHeaders,
          account.customHeaders);
    });
  }

  test(
      'transport classification excludes TLS, malformed data and unknown errors',
      () {
    expect(
        isBackendRetryable(const SocketException('unreachable',
            osError: OSError('Host unreachable', 10065))),
        isTrue);
    expect(
        isBackendRetryable(const SocketException('Policy refused')), isFalse);
    expect(isBackendRetryable(TimeoutException('timeout')), isTrue);
    expect(
        isBackendRetryable(const HandshakeException('certificate')), isFalse);
    expect(isBackendRetryable(const FormatException('bad json')), isFalse);
    expect(isBackendRetryable(StateError('unknown')), isFalse);
  });

  for (final status in [403, 404, 429, 500, 502, 503, 504]) {
    test(
        'DASH classifier preserves ordinary fallback and identifies HTTP $status',
        () async {
      var requests = 0;
      respond((_) async {
        requests++;
        return failed(status);
      });
      final resolver = DashManifestResolver(client);
      const manifest =
          'https://instance.example/api/manifest/dash/id/test-video';
      if ([403, 429].contains(status)) {
        final refusal = throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'original status', status));
        await expectLater(
            resolver.resolve(manifest, 'test-video', instance), refusal);
        expect(requests, 1);
        await expectLater(
            resolver.resolve(manifest, 'test-video', instance,
                throwRetryable: true),
            refusal);
        expect(requests, 2);
        return;
      }
      expect(await resolver.resolve(manifest, 'test-video', instance), isNull);
      if ([502, 503, 504].contains(status)) {
        await expectLater(
            resolver.resolve(manifest, 'test-video', instance,
                throwRetryable: true),
            throwsA(isA<BackendPlaybackFailure>()));
      } else {
        expect(
            await resolver.resolve(manifest, 'test-video', instance,
                throwRetryable: true),
            isNull);
      }
    });
  }
}
