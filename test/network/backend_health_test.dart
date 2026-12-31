import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final selector = BackendSelector('ROUTE', const [
    BackendOption('a', 'A'),
    BackendOption('b', 'B'),
    BackendOption('c', 'C'),
    BackendOption('d', 'D'),
  ]);
  final preferred =
      selector.withSelection(const Server(url: 'https://example.test'), 'a');
  final outage = InvidiousServiceError('unavailable',
      statusCode: 500,
      errorCode: 'This backend is blocked by Youtube. Please wait '
          'until it has refreshed itself or switch to another backend.');
  late DateTime now;
  late BackendHealth health;

  setUp(() {
    now = DateTime.utc(2026);
    health = BackendHealth(now: () => now);
  });

  BackendPlayback fresh([Server? server]) =>
      BackendPlayback(server ?? preferred, health: health);
  BackendPlayback choose(String id) =>
      BackendPlayback.manual(preferred, id, health: health);

  Future<T> selected<T>(Future<T> Function() operation) =>
      MusicPlaybackTrace(permitted: () => false, write: (_) {}).run(operation);

  const observer = VideoLoadObserver(isCurrent: _current, onRetry: _noRetry);

  http.Response recording(http.Request request) => http.Response(
      jsonEncode({
        'videoId': request.url.pathSegments.last,
        'title': 'Recording',
        'isListed': true,
        'hlsUrl': '${request.url.origin}/playlist/index.m3u8',
      }),
      200,
      request: request,
      headers: {'content-type': 'application/json'});

  test(
      'fresh traffic ranks proven routes ahead of unknown, skips known outages',
      () {
    choose('b').recordFailure(outage);
    choose('d').recordSuccess();
    final first = fresh();
    expect(first.label, 'A');
    final second = first.next()!;
    final third = second.next()!;
    expect([second.label, third.label], ['D', 'C']);
    expect(third.canRetry, isFalse);
    expect(first.retries, 2);
    expect(choose('b').label, 'B'); // Manual selection stays available.

    now = now.add(const Duration(minutes: 2));
    final afterCooldown = fresh().next()!;
    expect(afterCooldown.label, 'D');
    expect(afterCooldown.next()!.label, 'B');
    now = now.add(const Duration(minutes: 3));
    expect(fresh().next()!.label, 'B');
  });

  test('no eligible alternate spends no attempts and expiry restores order',
      () {
    for (final value in ['b', 'c', 'd']) {
      choose(value).recordFailure(outage);
    }
    final route = fresh();
    expect(route.canRetry, isFalse);
    expect(route.acquireRecovery(), isFalse);
    expect(route.next(), isNull);
    expect(route.retries, 0);
    now = now.add(const Duration(minutes: 2));
    expect(route.next()!.label, 'B');
  });

  test('failures unrelated to a backend do not quarantine it', () {
    final transient = [
      TimeoutException('local network'),
      const BackendPlaybackFailure(),
      for (final status in [401, 403, 404, 429, 500])
        InvidiousServiceError('error', statusCode: status),
      InvidiousServiceError('upstream cooldown',
          statusCode: 503, retryAfter: const Duration(seconds: 1)),
      for (final delay in [Duration.zero, const Duration(seconds: 3)])
        InvidiousServiceError('cooldown',
            statusCode: 500, errorCode: outage.errorCode, retryAfter: delay),
      InvidiousServiceError('cooldown',
          statusCode: 500,
          errorCode: outage.errorCode,
          retryAfterIsInvalid: true),
      InvidiousServiceError('gateway',
          statusCode: 500,
          errorCode: 'credentials_required',
          isGatewayResponse: true),
    ];
    for (final error in transient) {
      choose('b').recordFailure(error);
    }
    expect(fresh().next()!.label, 'B');
    choose('b').recordFailure(InvidiousServiceError('companion',
        statusCode: 500, errorCode: outage.errorCode, isGatewayResponse: true));
    expect(fresh().next()!.label, 'C');
  });

  test('upstream errors yield to an untried alternate on the next item', () {
    final first = fresh();
    final b = first.next()!;
    final c = b.next()!;
    for (final (status, route) in [(502, first), (503, b), (504, c)]) {
      route
          .recordFailure(InvidiousServiceError('upstream', statusCode: status));
    }
    expect(c.next(), isNull);
    final next = fresh();
    expect(next.next()!.label, 'D');
    // The less promising routes are still eligible if nothing else is left.
    expect(next.next()!.label, 'B');
    now = now.add(const Duration(seconds: 30));
    expect(fresh().next()!.label, 'B');
  });

  test('a recent upstream error temporarily outweighs decoder history',
      () async {
    final db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(preferred);
    final saved = await db.getCurrentlySelectedServer();
    final recorded = Completer<void>();
    final revision = PlaybackReliability.revision;
    void onRecorded() {
      if (!recorded.isCompleted &&
          PlaybackReliability.backend(db, saved, 2).successes == 1) {
        recorded.complete();
      }
    }

    revision.addListener(onRecorded);
    try {
      PlaybackReliability.record(db, saved, backendIndex: 2, success: true);
      await recorded.future.timeout(const Duration(seconds: 3));
    } finally {
      revision.removeListener(onRecorded);
    }

    BackendPlayback start() => BackendPlayback(saved,
        health: health, backendRetries: 3, reliabilityOwner: db);
    BackendPlayback select(String value) => BackendPlayback.manual(saved, value,
        health: health, reliabilityOwner: db);

    expect(start().next()?.label, 'C');
    select('c')
        .recordFailure(InvidiousServiceError('upstream', statusCode: 503));
    select('d').recordSuccess();
    final route = start();
    expect(route.label, 'A');
    expect(select('c').label, 'C');
    expect(route.next()?.label, 'D');
    expect(route.next()?.label, 'B');
    expect(route.next()?.label, 'C');
    expect(route.next(), isNull);

    now = now.add(const Duration(seconds: 30));
    expect(start().next()?.label, 'C');
  });

  test('late successes cannot replace newer backend outage evidence', () {
    final old = choose('b');
    final recent = choose('b');
    recent.recordSuccess();
    recent.recordFailure(outage);
    old.recordSuccess();
    recent.recordSuccess();
    expect(fresh().next()!.label, 'C');
    choose('b').recordSuccess();
    expect(fresh().next()!.label, 'B');
  });

  test('scope is isolated by session, profile, instance, account and selector',
      () {
    choose('d').recordSuccess();
    expect(fresh().next()!.label, 'D');
    for (final other in [
      preferred.copyWith(url: 'https://another.test'),
      preferred.copyWith(profileId: 'separate-profile'),
      preferred.copyWith(id: 'separate-account'),
      preferred.copyWith(authToken: 'new-session'),
      preferred.copyWith(
          customHeaders: {...preferred.customHeaders, 'X-Scope': '2'}),
      preferred.copyWith(
          backendSelector: BackendSelector('ROUTE', [
        ...selector.options,
        const BackendOption('e', 'E'),
      ])),
    ]) {
      expect(fresh(other).next()!.label, 'B');
    }
    final retired = choose('d');
    final oldRequest = fresh();
    health.retire();
    health = BackendHealth(now: () => now);
    retired.recordSuccess();
    expect(oldRequest.next()!.label, 'B');
    expect(fresh().next()!.label, 'B');
    expect(
        fresh(preferred.copyWith(
                backendSelector: selector.copyWith(automaticFallback: false)))
            .next(),
        isNull);
  });

  test('an unidentified automatic route cannot mark a named backend', () {
    BackendPlayback(selector.withSelection(preferred, null), health: health)
        .recordFailure(outage);
    expect(fresh().next()!.label, 'B');
  });

  test('fresh Music metadata timings break equal fallback ties only', () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(preferred);
    final saved = await db.getCurrentlySelectedServer();
    final requested = <String>[];
    const timings = {'b': 1200, 'c': 300};
    var failB = false;
    final client = MockClient((request) async {
      final route = requestCookieValue(request.headers, 'ROUTE')!;
      requested.add(route);
      const headers = {'content-type': 'application/json'};
      if (route == 'a') {
        return http.Response(jsonEncode({'error': outage.errorCode}), 500,
            headers: headers);
      }
      if (route == 'b' && failB) throw TimeoutException('Simulated loss');
      now = now.add(Duration(milliseconds: timings[route]!));
      return http.Response(
          jsonEncode({
            'videoId': request.url.pathSegments.last,
            'title': 'Recording',
            'hlsUrl': 'https://example.test/playlist/index.m3u8',
          }),
          200,
          headers: headers);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    var recording = 0;
    Future<({Duration elapsed, List<String> routes})> load(
        {bool watch = false, bool failSlowRoute = false}) async {
      final id = 'recording-${recording++}';
      final started = now;
      requested.clear();
      failB = failSlowRoute;
      final observer = VideoLoadObserver(
          isCurrent: () => true, onRetry: () {}, playbackOnly: watch);
      final video = watch
          ? await api.getVideo(id, loadObserver: observer)
          : await api.getMusicVideo(id, loadObserver: observer);
      expect(video.backendPlayback?.label, requested.last.toUpperCase());
      return (elapsed: now.difference(started), routes: List.of(requested));
    }

    for (var i = 0; i < 2; i++) {
      expect((await load()).routes, ['a', 'b']);
      expect((await load(failSlowRoute: true)).routes, ['a', 'b', 'c']);
    }
    await db.setMusicHistoryRecordingPaused(true);
    expect((await load(failSlowRoute: true)).routes, ['a', 'b', 'c']);
    await db.setMusicHistoryRecordingPaused(false);
    for (var i = 0; i < 3; i++) {
      expect((await load()).routes, ['a', 'b']);
      expect((await load(failSlowRoute: true)).routes, ['a', 'b', 'c']);
    }

    final ranked = await load();
    final originalOrder = await load(watch: true);
    expect(ranked.routes, ['a', 'c']);
    expect(originalOrder.routes, ['a', 'b']);
    expect(originalOrder.elapsed - ranked.elapsed,
        const Duration(milliseconds: 900));

    await db.setMusicHistoryRecordingPaused(true);
    expect((await load()).routes, ['a', 'b']);
    await db.setMusicHistoryRecordingPaused(false);

    BackendPlayback other(String option) =>
        BackendPlayback.manual(saved, option, health: api.backendHealth);
    other('c').recordFailure(outage);
    expect((await load()).routes, ['a', 'b']);
    now = now.add(const Duration(minutes: 5));
    other('b').recordSuccess();
    other('c').recordSuccess();
    expect((await load()).routes, ['a', 'b']);
  });

  test('noisy or insufficient timing samples keep advertised order', () async {
    final db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(preferred);
    final saved = await db.getCurrentlySelectedServer();
    BackendPlayback start({bool measure = true}) => BackendPlayback(saved,
        health: health,
        reliabilityOwner: db,
        metadataActivity: measure ? InstanceActivity.music : null);
    void record(String label, int ms, {bool measure = true}) {
      final first = start(measure: measure);
      final attempt = first.next()!;
      final backend = attempt.label == label ? attempt : attempt.next()!;
      expect(backend.label, label);
      backend.recordSuccess(metadataLatency: Duration(milliseconds: ms));
    }

    for (var i = 0; i < 3; i++) {
      record('B', 1200);
      record('C', 300, measure: false);
    }
    final older = start().next()!.next()!;
    expect(older.label, 'C');
    for (final sample in [300, 300, 1190]) {
      record('C', sample);
      expect(start().next()!.label, 'B');
    }
    older.recordSuccess(metadataLatency: const Duration(milliseconds: 300));
    expect(start().next()!.label, 'B');
  });

  test('selected Music skips same-route waits only for confirmed transients',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(preferred);
    final routes = <String?>[];
    final waits = <Duration>[];
    var firstStatus = 502;
    String? retryAfter;
    final client = MockClient((request) async {
      routes.add(requestCookieValue(request.headers, 'ROUTE'));
      if (routes.length != 1) return recording(request);
      return http.Response('{"error":"service unavailable"}', firstStatus,
          request: request,
          headers: {
            'content-type': 'application/json',
            if (retryAfter != null) 'retry-after': retryAfter,
          });
    });
    addTearDown(client.close);
    final api = Service(
        httpClient: client,
        now: () => now,
        wait: (delay) async => waits.add(delay));
    for (final status in [502, 503, 504]) {
      firstStatus = status;
      routes.clear();
      await selected(
          () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer));
      expect(routes, ['a', 'b']);
    }
    expect(waits, isEmpty);

    firstStatus = 503;
    routes.clear();
    await api.getVideo('ABCDEFGHIJK',
        loadObserver: const VideoLoadObserver(
            isCurrent: _current, onRetry: _noRetry, playbackOnly: true));
    expect(routes, ['a', 'a']);
    expect(waits, [const Duration(seconds: 1)]);

    firstStatus = 500;
    routes.clear();
    await selected(
        () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer));
    expect(routes, ['a', 'a']);

    firstStatus = 403;
    routes.clear();
    await expectLater(
        selected(
            () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer)),
        throwsA(isA<InvidiousServiceError>()));
    expect(routes, ['a']);

    firstStatus = 503;
    retryAfter = '60';
    routes.clear();
    await expectLater(
        selected(
            () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer)),
        throwsA(isA<InvidiousServiceError>()));
    expect(routes, ['a']);
  });

  for (final (status, retryAfter, bodyFails) in [
    (401, null, false),
    (403, null, false),
    (429, null, false),
    (429, '120', false),
    (429, 'invalid', false),
    (403, null, true),
    (429, '120', true),
    (503, '120', false),
    (503, 'invalid', false),
  ]) {
    test(
        'selected Music keeps HTTP $status with a stalled or broken '
        'body (retryAfter=$retryAfter, bodyFails=$bodyFails)', () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      await db.upsertServer(preferred);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      final routes = <String?>[];
      final readingBody = Completer<void>();
      final body = StreamController<List<int>>(onListen: readingBody.complete);
      final client = MockClient.streaming((request, _) async {
        routes.add(requestCookieValue(request.headers, 'ROUTE'));
        if (routes.length > 1) {
          final fresh = recording(request as http.Request);
          return http.StreamedResponse(Stream.value(fresh.bodyBytes), 200,
              request: request);
        }
        HttpRequestCancellation.current!.onCancel(() {
          if (!body.isClosed) unawaited(body.close());
        });
        return http.StreamedResponse(body.stream, status,
            request: request,
            headers: {if (retryAfter != null) 'retry-after': retryAfter});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      Timer? hardTimer;
      void Function()? expire;
      final reading = runZoned(
          () => MusicStartupBudget().run(() => selected(() => api
              .getActivityVideo('ABCDEFGHIJK', plan, loadObserver: observer))),
          zoneSpecification: ZoneSpecification(
              createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        if (duration == const Duration(seconds: 15) && hardTimer == null) {
          hardTimer = timer;
          expire = () => zone.run(callback);
        }
        return timer;
      }));
      final remaining =
          retryAfter == '120' ? Duration(seconds: bodyFails ? 120 : 105) : null;
      final refusal = expectLater(
          reading,
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'HTTP status', status)
              .having((error) => error.retryAfter, 'retry time', remaining)
              .having((error) => error.retryAfterIsInvalid,
                  'invalid Retry-After', retryAfter == 'invalid')));
      await readingBody.future;
      if (bodyFails) {
        body.addError(http.ClientException('Response body ended early.'));
        await body.close();
      } else {
        now = now.add(const Duration(seconds: 15));
        hardTimer!.cancel();
        expire!();
      }
      await refusal;
      expect(routes, ['a']);
      expect(body.isClosed, isTrue);
    });
  }

  for (final status in [429, 503]) {
    test('metadata HTTP $status keeps the original header cooldown', () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      await db.upsertServer(preferred);
      final saved = await db.getCurrentlySelectedServer();
      final readingBody = Completer<void>();
      final body = StreamController<List<int>>(onListen: readingBody.complete);
      final client = MockClient.streaming((request, _) async =>
          http.StreamedResponse(body.stream, status,
              request: request, headers: {'retry-after': '60'}));
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      final reading = MusicStartupBudget().run(() => selected(
          () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer)));
      final rejected = expectLater(
          reading,
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'HTTP status', status)));
      await readingBody.future;
      expect(api.recordingRetryCooldown(saved), const Duration(seconds: 60));
      now = now.add(const Duration(seconds: 12));
      await body.close();
      await rejected;
      expect(api.recordingRetryCooldown(saved), const Duration(seconds: 48));
    });
  }

  test('a public Music plan can advance to a live saved backup', () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const primary = Server(id: 'primary', url: 'https://first.example');
    const backup = Server(id: 'backup', url: 'https://second.example');
    await db.upsertServer(primary);
    await db.upsertServer(backup);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.music,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary),
            backups: [InstanceActivityPreferences.choiceId(backup)]));
    final clients = <String>[];
    final waits = <Duration>[];
    final client = MockClient((request) async {
      clients.add(request.url.host);
      return clients.length == 1
          ? http.Response('{"error":"service unavailable"}', 503,
              request: request)
          : recording(request);
    });
    addTearDown(client.close);
    final api = Service(
        httpClient: client,
        now: () => now,
        wait: (delay) async => waits.add(delay));
    Future<ActivityInstanceRoute> plan({required bool publicContent}) =>
        ActivityInstanceRoute.resolve(db, InstanceActivity.music,
            publicContent: publicContent, originatingAccount: primary);
    final admitted = await plan(publicContent: true);
    final loaded = await selected(() =>
        api.getActivityVideo('ABCDEFGHIJK', admitted, loadObserver: observer));
    expect(clients, ['first.example', 'second.example']);
    expect(waits, isEmpty);
    expect(loaded.playbackConnection?.isInstanceFallback, isTrue);

    for (final route in [
      await plan(publicContent: false),
      ActivityInstanceRoute.forPlaybackChoice(
          db, InstanceActivity.music, db.getAccount(primary.accountId)!),
    ]) {
      clients.clear();
      final video = await selected(() =>
          api.getActivityVideo('ABCDEFGHIJK', route, loadObserver: observer));
      expect(clients, ['first.example', 'first.example']);
      expect(video.playbackConnection?.isInstanceFallback, isFalse);
    }
  });

  for (final activity in [InstanceActivity.music, InstanceActivity.video]) {
    group('$activity public backup recovery', () {
      const id = 'ABCDEFGHIJK';
      const primary = Server(id: 'a', url: 'https://a.example');
      const first = Server(id: 'b', url: 'https://b.example');
      const last = Server(id: 'c', url: 'https://c.example');
      final hosts = <String>[];
      final waits = <Duration>[];

      setUp(() async {
        hosts.clear();
        waits.clear();
        final db = globals.db = await SembastSqfDb.createInMemory();
        addTearDown(db.close);
        for (final account in [primary, first, last]) {
          await db.upsertServer(account);
        }
      });

      Future<ActivityInstanceRoute> resolve({bool best = false}) async {
        final db = globals.db;
        await InstanceActivityPreferences.save(
            db,
            activity,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(primary),
                backups: best
                    ? [InstanceActivityPreferences.bestSaved]
                    : [first, last].map(InstanceActivityPreferences.choiceId)));
        return ActivityInstanceRoute.resolve(db, activity, publicContent: true);
      }

      Service service(http.Client client) {
        addTearDown(client.close);
        return Service(
            httpClient: client,
            now: () => now,
            wait: (delay) async => waits.add(delay));
      }

      Future<Video> backup(Service api, ActivityInstanceRoute route) async {
        final original = Video(
            videoId: id,
            isListed: true,
            playbackConnection:
                BackendPlayback(route.primary, activityRoute: route));
        final loaded = activity == InstanceActivity.video
            ? await api.fetchWatchPlaybackInstanceFallback(original,
                isCurrent: _current, onWatchDetails: (_) {})
            : await api.fetchPlaybackInstanceFallback(original,
                isCurrent: _current);
        return loaded!;
      }

      Future<void> recover(
          Service api, ActivityInstanceRoute plan, Matcher watchError) async {
        final load = selected(() => api.getActivityVideo(id, plan,
            loadObserver: VideoLoadObserver(
                isCurrent: _current,
                onRetry: _noRetry,
                onWatchDetails:
                    activity == InstanceActivity.video ? (_) {} : null)));
        if (activity == InstanceActivity.video) {
          await expectLater(load, throwsA(watchError));
          await backup(api, plan);
        } else {
          await load;
        }
      }

      test('one or two fast loads retain a conservative header deadline',
          () async {
        final route = await resolve();
        BackendPlayback start() => BackendPlayback(route.primary,
            health: health,
            reliabilityOwner: globals.db,
            metadataActivity: activity);
        for (var count = 1; count <= 2; count++) {
          start().recordSuccess(
              metadataLatency: const Duration(milliseconds: 400));
          expect(start().metadataSoftDeadline, isNull);
          expect(
              start().coldMetadataHeaderDeadline, const Duration(seconds: 6));
        }
        start()
            .recordSuccess(metadataLatency: const Duration(milliseconds: 400));
        expect(start().metadataSoftDeadline, isNotNull);
        expect(start().coldMetadataHeaderDeadline, isNull);
      });

      test('best saved replaces a cooling candidate before primary dispatch',
          () async {
        final plan = await resolve(best: true);
        final cooling = plan.backups.single;
        final eligible = cooling.url == first.url ? last : first;
        final api = service(MockClient((request) async {
          hosts.add(request.url.origin);
          if (request.url.origin == cooling.url) {
            return http.Response('{}', 429,
                request: request, headers: {'retry-after': '60'});
          }
          if (request.url.origin == primary.url) {
            return http.Response('{}', 503, request: request);
          }
          return recording(request);
        }));
        final seed = ActivityInstanceRoute.forPlaybackChoice(
            globals.db, activity, cooling);
        await expectLater(
            api.getActivityVideo(id, seed, loadObserver: observer),
            throwsA(isA<InvidiousServiceError>()));
        expect(
            api.recordingRetryCooldown(cooling), const Duration(seconds: 60));
        hosts.clear();
        await recover(api, plan, isA<InvidiousServiceError>());
        expect(hosts, [primary.url, eligible.url]);
        expect(waits, isEmpty);
        expect(plan.hasBackups, isFalse);
      });

      test('a failed connection advances without waiting for a duplicate GET',
          () async {
        final plan = await resolve();
        final api = service(MockClient((request) async {
          hosts.add(request.url.origin);
          if (request.url.origin == primary.url) {
            throw TimeoutException('connection timed out');
          }
          return recording(request);
        }));
        await recover(api, plan, isA<TimeoutException>());
        expect(hosts, [primary.url, first.url]);
        expect(waits, isEmpty);
      });

      for (final scenario in [
        'eligible',
        'removed',
        if (activity == InstanceActivity.music) ...[
          'paused history',
          'request limit'
        ],
      ]) {
        test('silent backup rechecks next choice and budget ($scenario)',
            () async {
          final route = await resolve();
          final started = Completer<void>();
          final release = Completer<void>();
          var cancelled = false;
          final api = service(MockClient((request) async {
            hosts.add(request.url.origin);
            if (request.url.origin == first.url) {
              HttpRequestCancellation.current?.onCancel(() {
                cancelled = true;
                if (!release.isCompleted) release.complete();
              });
              started.complete();
              await release.future;
            }
            return recording(request);
          }));
          final alarms = <Duration, void Function()>{};
          final budget = MusicStartupBudget(
              requestLimit: scenario == 'request limit' ? 1 : 2);
          final load = runZoned(() => budget.run(() => backup(api, route)),
              zoneSpecification: ZoneSpecification(
                  createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            alarms[duration] = () {
              timer.cancel();
              zone.run(callback);
            };
            return timer;
          }));
          await started.future;
          if (scenario == 'removed') await globals.db.deleteServerById(last);
          if (scenario == 'paused history') {
            await globals.db.setMusicHistoryRecordingPaused(true);
          }
          final keepLast = scenario == 'eligible';
          alarms[const Duration(seconds: 6)]?.call();
          await Future<void>.delayed(Duration.zero);
          if (!release.isCompleted) release.complete();
          final result = await load;
          expect(hosts, [first.url, if (keepLast) last.url]);
          expect(cancelled, keepLast);
          expect(api.backendHealth.hasRecentInstanceStartupFailure(first),
              isFalse);
          expect(result.playbackConnection?.server.url,
              keepLast ? last.url : first.url);
        });
      }

      for (final (status, retryAfter) in [
        (403, false),
        (429, false),
        (429, true),
        (503, true),
      ]) {
        test(
            'HTTP $status with interrupted backup body stops rotation (cooldown=$retryAfter)',
            () async {
          final route = await resolve();
          final api = service(MockClient.streaming((request, _) async {
            hosts.add(request.url.origin);
            if (request.url.origin == first.url) {
              return http.StreamedResponse(
                  Stream.error(TimeoutException('body interrupted')), status,
                  request: request,
                  headers: {if (retryAfter) 'retry-after': '60'});
            }
            return http.StreamedResponse(
                Stream.value(recording(request as http.Request).bodyBytes), 200,
                request: request);
          }));
          await expectLater(
              backup(api, route),
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'HTTP status', status)));
          expect(hosts, [first.url]);
          if (retryAfter) {
            expect(
                api.recordingRetryCooldown(first), const Duration(seconds: 60));
          }
        });
      }

      if (activity == InstanceActivity.video) {
        test(
            'Watch keeps a refusal when ranked backups become available during the reply',
            () async {
          final plan = await resolve(best: true);
          final api = service(MockClient.streaming((request, _) async {
            hosts.add(request.url.origin);
            if (request.url.origin != primary.url) {
              return http.StreamedResponse(const Stream.empty(), 429,
                  request: request, headers: {'retry-after': '60'});
            }
            now = now.add(const Duration(seconds: 2));
            return http.StreamedResponse(
                Stream.error(TimeoutException('interrupted refusal')), 403,
                request: request);
          }));
          for (final account in [first, last]) {
            final seed = ActivityInstanceRoute.forPlaybackChoice(
                globals.db, activity, account);
            await expectLater(
                api.getActivityVideo(id, seed, loadObserver: observer),
                throwsA(isA<InvidiousServiceError>()));
          }
          hosts.clear();
          now = now.add(const Duration(seconds: 59));
          await expectLater(
              api.getActivityVideo(id, plan,
                  loadObserver: VideoLoadObserver(
                      isCurrent: _current,
                      onRetry: _noRetry,
                      onWatchDetails: (_) {})),
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'status', 403)));
          expect(hosts, [primary.url]);
          expect(waits, isEmpty);
        });

        test('Watch leaves a blocked media host for the player to explain',
            () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final route = await resolve();
          final api = service(MockClient((request) async {
            hosts.add(request.url.origin);
            return http.Response(
                jsonEncode({
                  'videoId': id,
                  'isListed': true,
                  'hlsUrl': 'https://unapproved.example/playlist/index.m3u8',
                }),
                200,
                request: request);
          }));
          final result = await backup(api, route);
          expect(hosts, [first.url]);
          expect(result.playbackConnection?.server.url, first.url);
        });
      }
    });
  }

  for (final (scenario, hasAlternate, sendsHeaders) in [
    ('silent primary with alternate', true, false),
    ('primary sending a successful body', true, true),
    ('silent primary without alternate', false, false),
  ]) {
    test('cold Music selection with $scenario', () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      await db.upsertServer(hasAlternate
          ? preferred
          : const Server(url: 'https://single.example'));
      final routes = <String?>[];
      final waiting = Completer<void>();
      final releaseHeaders = Completer<void>();
      final body = StreamController<List<int>>();
      final readingBody = Completer<void>();
      body.onListen = readingBody.complete;
      var aborted = false;
      late http.Response primaryReply;
      final client = MockClient.streaming((incoming, _) async {
        final request = incoming as http.Request;
        routes.add(requestCookieValue(request.headers, 'ROUTE'));
        final reply = recording(request);
        if (routes.length == 1) {
          primaryReply = reply;
          final transport = HttpRequestCancellation.current;
          if (hasAlternate) expect(transport, isNotNull);
          transport?.onCancel(() {
            aborted = true;
            if (!releaseHeaders.isCompleted) releaseHeaders.complete();
          });
          waiting.complete();
          if (!sendsHeaders) await releaseHeaders.future;
        } else {
          expect(aborted, isTrue);
        }
        return http.StreamedResponse(
            sendsHeaders ? body.stream : Stream.value(reply.bodyBytes), 200,
            request: request, headers: reply.headers);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      Timer? deadline;
      void Function()? expire;
      final load = runZoned(
          () => selected(
              () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer)),
          zoneSpecification: ZoneSpecification(
              createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        if (duration == const Duration(seconds: 6)) {
          deadline = timer;
          expire = () {
            timer.cancel();
            zone.run(callback);
          };
        }
        return timer;
      }));
      await waiting.future;
      expect(deadline != null, hasAlternate);
      if (sendsHeaders) {
        await readingBody.future;
        expect(deadline!.isActive, isTrue);
        body.add(primaryReply.bodyBytes);
        await body.close();
      } else if (hasAlternate) {
        expire!();
      } else {
        releaseHeaders.complete();
      }
      await load;
      expect(
          routes, hasAlternate ? (sendsHeaders ? ['a'] : ['a', 'b']) : [null]);
      expect(aborted, hasAlternate && !sendsHeaders);
      if (!sendsHeaders) unawaited(body.close());
    });
  }

  for (final (scenario, progressing, hardCap) in [
    ('stalls after headers', false, false),
    ('keeps progressing', true, false),
    ('reaches the hard deadline while progressing', true, true),
  ]) {
    test('selected Music 200 body $scenario', () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      await db.upsertServer(preferred);
      final routes = <String?>[];
      final body = StreamController<List<int>>();
      var aborted = false;
      late List<int> bytes;
      final reading = Completer<void>();
      body.onListen = reading.complete;
      final client = MockClient.streaming((incoming, _) async {
        final request = incoming as http.Request;
        final reply = recording(request);
        routes.add(requestCookieValue(request.headers, 'ROUTE'));
        if (routes.length == 1) {
          bytes = reply.bodyBytes;
          HttpRequestCancellation.current!.onCancel(() {
            aborted = true;
            if (!body.isClosed) unawaited(body.close());
          });
          return http.StreamedResponse(body.stream, 200, request: request);
        }
        expect(aborted, isTrue);
        return http.StreamedResponse(Stream.value(reply.bodyBytes), 200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      if (progressing) {
        for (var i = 0; i < 3; i++) {
          BackendPlayback(await db.getCurrentlySelectedServer(),
                  reliabilityOwner: db,
                  health: api.backendHealth,
                  metadataActivity: InstanceActivity.music)
              .recordSuccess(
                  metadataLatency: const Duration(milliseconds: 350));
        }
      }
      void Function()? expireHardDeadline;
      final load = runZoned(
          () => selected(
              () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer)),
          zoneSpecification: ZoneSpecification(
              createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        if (hardCap && duration == const Duration(seconds: 15)) {
          expireHardDeadline ??= () {
            timer.cancel();
            zone.run(callback);
          };
        }
        return timer;
      }));
      await reading.future;
      if (hardCap) {
        body.add([bytes.first]);
        await Future<void>.delayed(Duration.zero);
        expireHardDeadline!();
      } else if (progressing) {
        for (var index = 0; index < 7; index++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (body.isClosed) break;
          body.add([bytes[index]]);
        }
        if (!body.isClosed) {
          body.add(bytes.sublist(7));
          await body.close();
        }
      }
      try {
        await load.timeout(const Duration(seconds: 9));
      } finally {
        if (!body.isClosed) await body.close();
      }
      expect(routes, progressing && !hardCap ? ['a'] : ['a', 'b']);
      expect(aborted, !progressing || hardCap);
    });
  }

  test('warm Music timeout retires the stalled read before its alternate',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(preferred);
    final routes = <String?>[];
    var stall = false;
    var aborted = false;
    final client = MockClient((request) async {
      final route = requestCookieValue(request.headers, 'ROUTE');
      routes.add(route);
      if (stall && route == 'a') {
        final pending = Completer<http.Response>();
        final token = HttpRequestCancellation.current;
        expect(token, isNotNull);
        token!.onCancel(() {
          aborted = true;
          pending.complete(recording(request));
        });
        return pending.future;
      }
      if (stall) expect(aborted, isTrue);
      now = now.add(Duration(milliseconds: 300 + 45 * (routes.length % 3)));
      return recording(request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    for (var i = 0; i < 3; i++) {
      final warmed = await selected(
          () => api.getMusicVideo('ABCDEFGHIJ$i', loadObserver: observer));
      expect(warmed.backendPlayback?.label, 'A');
    }
    expect(routes, ['a', 'a', 'a']);
    routes.clear();
    stall = true;
    final loaded = await selected(
            () => api.getMusicVideo('ABCDEFGHIJK', loadObserver: observer))
        .timeout(const Duration(seconds: 6));
    expect(aborted, isTrue);
    expect(routes, ['a', 'b']);
    expect(loaded.backendPlayback?.label, 'B');
  });

  for (final (scenario, listed, useBackup, receivingBody, revoked, cold) in [
    for (final cold in [false, true]) ...[
      ('public with a backup', true, true, false, false, cold),
      ('unverified visibility', false, true, false, false, cold),
      ('only primary saved', true, false, false, false, cold),
      ('successful headers received', true, true, true, false, cold),
      ('removed backup', true, true, false, true, cold),
    ]
  ]) {
    test('Watch adaptive metadata with $scenario (cold: $cold)', () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      const videoId = 'ABCDEFGHIJK';
      const primary = Server(id: 'primary', url: 'https://watch.example');
      const backup = Server(id: 'backup', url: 'https://watch-backup.example');
      await db.upsertServer(primary);
      if (useBackup) await db.upsertServer(backup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(primary),
              backups: [
                if (useBackup) InstanceActivityPreferences.choiceId(backup)
              ]));
      final route = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: listed, captureUnboundWatchRoute: true);
      final started = Completer<http.Request>();
      final releaseHeaders = Completer<void>();
      final bodyStarted = Completer<void>();
      final body = receivingBody
          ? StreamController<List<int>>(onListen: bodyStarted.complete)
          : null;
      final hosts = <String>[];
      final hitDeadline = listed && useBackup && !receivingBody && !revoked;
      var aborted = false;
      final client = MockClient.streaming((incoming, _) async {
        final request = incoming as http.Request;
        hosts.add(request.url.host);
        final response = recording(request);
        if (request.url.host == 'watch-backup.example') {
          expect(aborted, isFalse);
        } else {
          started.complete(request);
          HttpRequestCancellation.current?.onCancel(() {
            aborted = true;
            if (!releaseHeaders.isCompleted) releaseHeaders.complete();
          });
          if (!receivingBody) await releaseHeaders.future;
        }
        return http.StreamedResponse(
            body?.stream ?? Stream.value(response.bodyBytes), 200,
            request: request, headers: response.headers);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      for (var i = 0; !cold && i < 3; i++) {
        BackendPlayback(route.primary,
                reliabilityOwner: db,
                health: api.backendHealth,
                metadataActivity: InstanceActivity.video)
            .recordSuccess(metadataLatency: const Duration(milliseconds: 350));
      }
      final softDeadline = cold
          ? const Duration(seconds: 6)
          : const Duration(milliseconds: 1100);
      const bodyGrace = Duration(milliseconds: 400);
      final timers = <Duration, void Function()>{};
      final graceScheduled = Completer<void>();
      final load = runZoned(
          () => api.getActivityVideo(videoId, route,
              loadObserver: VideoLoadObserver(
                  isCurrent: _current,
                  onRetry: _noRetry,
                  onWatchDetails: (_) {})), zoneSpecification:
              ZoneSpecification(
                  createTimer: (self, parent, zone, duration, callback) {
        if (duration != softDeadline && duration != bodyGrace) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer =
            parent.createTimer(zone, const Duration(minutes: 1), callback);
        timers[duration] = () {
          timer.cancel();
          zone.run(callback);
        };
        if (duration == bodyGrace) graceScheduled.complete();
        return timer;
      }));
      final request = await started.future;
      expect(timers.containsKey(softDeadline), listed && useBackup);
      if (receivingBody) await bodyStarted.future;
      if (revoked) await db.deleteServerById(backup);
      timers[softDeadline]?.call();
      if (hitDeadline) {
        expect((await load).playbackConnection?.isInstanceFallback, isTrue);
        expect(aborted, isTrue);
      } else {
        if (receivingBody) {
          if (cold) {
            await Future<void>.delayed(Duration.zero);
            expect(graceScheduled.isCompleted, isFalse);
          } else {
            await graceScheduled.future;
          }
          body!.add(recording(request).bodyBytes);
          await body.close();
        } else {
          releaseHeaders.complete();
        }
        expect((await load).playbackConnection?.isInstanceFallback, isFalse);
        expect(aborted, isFalse);
      }
      expect(hosts, ['watch.example', if (hitDeadline) 'watch-backup.example']);
    });
  }

  for (final outcome in [
    'refusal',
    'cooldown',
    'private',
    'outage',
    'upcoming',
    'valid primary'
  ]) {
    test('a speculative Watch backup respects $outcome', () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      const primary = Server(id: 'a', url: 'https://a.example');
      const first = Server(id: 'b', url: 'https://b.example');
      const last = Server(id: 'c', url: 'https://c.example');
      for (final server in [primary, first, last]) {
        await db.upsertServer(server);
      }
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary),
            backups: [first, last]
                .map(InstanceActivityPreferences.choiceId)
                .toList(),
          ));
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final primaryStarted = Completer<void>();
      final firstStarted = Completer<void>();
      final finishPrimary = Completer<void>();
      final visits = <String>[];
      final client = MockClient((request) async {
        visits.add(request.url.host);
        if (request.url.origin == primary.url) {
          primaryStarted.complete();
          await finishPrimary.future;
          if (outcome == 'valid primary') return recording(request);
          return http.Response('{"error":"Outage"}', 503, request: request);
        }
        firstStarted.complete();
        if (outcome == 'private' || outcome == 'upcoming') {
          return http.Response(
              jsonEncode({
                'videoId': request.url.pathSegments.last,
                'title': 'Recording',
                'isListed': outcome != 'private',
                'isUpcoming': outcome == 'upcoming',
              }),
              200,
              request: request,
              headers: {'content-type': 'application/json'});
        }
        return http.Response('{"error":"Unavailable"}',
            outcome == 'refusal' || outcome == 'valid primary' ? 403 : 503,
            request: request,
            headers: {if (outcome == 'cooldown') 'retry-after': '60'});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      void Function()? startBackup;
      final load = runZoned(
          () => api.getActivityVideo('ABCDEFGHIJK', plan,
              loadObserver: VideoLoadObserver(
                  isCurrent: _current,
                  onRetry: _noRetry,
                  onWatchDetails: (_) {})), zoneSpecification:
              ZoneSpecification(
                  createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        if (duration == const Duration(seconds: 6)) {
          startBackup = () {
            timer.cancel();
            zone.run(callback);
          };
        }
        return timer;
      }));
      await primaryStarted.future;
      startBackup!();
      await firstStarted.future;
      await pumpEventQueue();
      finishPrimary.complete();
      if (outcome == 'valid primary') {
        expect((await load).playbackConnection?.server.accountId,
            primary.accountId);
      } else {
        await expectLater(load, throwsA(isA<InvidiousServiceError>()));
      }
      expect(visits, ['a.example', 'b.example']);
      final canContinue = outcome == 'outage' || outcome == 'upcoming';
      expect(plan.hasBackups, canContinue);
      expect(plan.peekNextBackup()?.accountId,
          canContinue ? last.accountId : null);
      expect(plan.restart().hasBackups, isTrue);
    });
  }

  test('consecutive public Watch selections keep a usable primary or backup',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const primary = Server(id: 'primary', url: 'https://watch.example');
    const backup =
        Server(id: 'backup', url: 'https://eu.yt.chocolatemoo53.com');
    await db.upsertServer(primary);
    await db.upsertServer(backup);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary),
            backups: [InstanceActivityPreferences.choiceId(backup)]));
    final sent = <String, Completer<http.Request>>{};
    final replies = <String, Completer<http.Response>>{};
    final canceled = <String>[];
    final calls = <String>[];
    final client = MockClient((request) {
      final key = '${request.url.pathSegments.last}:${request.url.host}';
      calls.add(key);
      if (request.url.queryParameters['fields']?.contains('descriptionHtml') ??
          false) {
        return Future.value(http.Response(
            jsonEncode({
              'videoId': request.url.pathSegments.last,
              'title': 'Recording',
              'isListed': true,
              'description': request.url.host,
            }),
            200,
            request: request));
      }
      if (replies.containsKey(key)) return Future.value(recording(request));
      sent[key]!.complete(request);
      final reply = replies[key] = Completer<http.Response>();
      HttpRequestCancellation.current?.onCancel(() {
        canceled.add(key);
        if (!reply.isCompleted) reply.complete(recording(request));
      });
      return reply.future;
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    for (var i = 0; i < 3; i++) {
      BackendPlayback(db.getAccount(primary.accountId)!,
              reliabilityOwner: db,
              health: api.backendHealth,
              metadataActivity: InstanceActivity.video)
          .recordSuccess(metadataLatency: const Duration(milliseconds: 350));
    }

    const softDeadline = Duration(milliseconds: 1100);
    final results = <Video>[];
    for (final (i, primaryWins, earlyInvalid) in [
      (0, true, false),
      (1, false, false),
      (2, true, true),
      (3, false, true),
      (4, null, true),
    ]) {
      final videoId = 'ABCDEFGHIJ$i';
      final a = '$videoId:watch.example';
      final b = '$videoId:eu.yt.chocolatemoo53.com';
      sent[a] = Completer<http.Request>();
      sent[b] = Completer<http.Request>();
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      void Function()? expireSoft;
      WatchDetailsLoader? details;
      final loaded = runZoned(
          () => api.getActivityVideo(videoId, plan,
              loadObserver: VideoLoadObserver(
                  isCurrent: _current,
                  onRetry: _noRetry,
                  onWatchDetails: (load) => details = load)), zoneSpecification:
              ZoneSpecification(
                  createTimer: (self, parent, zone, duration, callback) {
        if (duration != softDeadline) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer =
            parent.createTimer(zone, const Duration(minutes: 1), callback);
        expireSoft = () {
          timer.cancel();
          zone.run(callback);
        };
        return timer;
      }));
      final requestA = await sent[a]!.future;
      expireSoft!();
      final requestB = await sent[b]!.future;
      expect(canceled.contains(a), isFalse);
      expect(canceled.contains(b), isFalse);
      if (primaryWins == null) {
        final failed = expectLater(
            loaded,
            throwsA(isA<InvidiousServiceError>().having(
                (error) => error.statusCode, 'invalid metadata status', 200)));
        for (final (key, request) in [(a, requestA), (b, requestB)]) {
          replies[key]!.complete(http.Response(
              jsonEncode({
                'videoId': videoId,
                'title': 'Incomplete metadata',
                'isListed': true,
                'formatStreams': [],
                'adaptiveFormats': [],
              }),
              200,
              request: request));
        }
        await failed;
        expect(plan.hasBackups, isFalse);
        continue;
      }
      final win = primaryWins ? a : b;
      final lose = primaryWins ? b : a;
      final winRequest = primaryWins ? requestA : requestB;
      final loseRequest = primaryWins ? requestB : requestA;
      if (earlyInvalid) {
        replies[lose]!.complete(http.Response(
            jsonEncode({
              'videoId': videoId,
              'title': 'Incomplete metadata',
              // The public selection retains its listing provenance even
              // when this ChocolateMoo reply omits isListed. Its plain VOD MPD
              // requires usable adaptive byte ranges, so it cannot win.
              if (primaryWins)
                'dashUrl': '${backup.url}/api/manifest/dash/id/$videoId'
              else
                'isListed': true,
              'formatStreams': [],
              'adaptiveFormats': [],
            }),
            200,
            request: loseRequest));
        // An empty but syntactically correct reply cannot decide the race.
        var settled = false;
        unawaited(loaded.then((_) => settled = true));
        await Future<void>.delayed(Duration.zero);
        expect(settled, isFalse);
      }
      replies[win]!.complete(recording(winRequest));
      final video = await loaded;
      results.add(video);
      expect(video.videoId, videoId);
      expect(video.playbackConnection?.server.url,
          primaryWins ? primary.url : backup.url);
      expect(video.playbackConnection?.isInstanceFallback, !primaryWins);
      expect(video.hlsUrl, '${winRequest.url.origin}/playlist/index.m3u8');
      final display = await details!(isCurrent: _current);
      expect(display?.description, winRequest.url.host);
      if (!earlyInvalid) expect(canceled.contains(lose), isTrue);
      if (primaryWins && !earlyInvalid) {
        expect(plan.hasBackups, isTrue);
        expect(
            api.backendHealth.hasRecentInstanceStartupFailure(backup), isFalse);
        // Canceling speculation retains the saved target for a later actual
        // decoder failure, with the first dispatch still charged to the cap.
        final fallback =
            await api.fetchPlaybackInstanceFallback(video, isCurrent: _current);
        expect(fallback?.playbackConnection?.server.url, backup.url);
      }
    }
    expect(results.map((video) => video.videoId),
        ['ABCDEFGHIJ0', 'ABCDEFGHIJ1', 'ABCDEFGHIJ2', 'ABCDEFGHIJ3']);
    expect(calls.where((key) => key.endsWith(':watch.example')).length, 7);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, primary.accountId);
  });

  test('untrained public Watch recovers fast unusable metadata on saved routes',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const primary = Server(id: 'primary', url: 'https://watch.example');
    const backup = Server(id: 'backup', url: 'https://backup.example');
    const last = Server(id: 'last', url: 'https://last.example');
    for (final server in [primary, backup, last]) {
      await db.upsertServer(server);
    }
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary),
            backups: [
              InstanceActivityPreferences.choiceId(backup),
              InstanceActivityPreferences.choiceId(last),
            ]));
    var primaryBody = '';
    var backupBody = '';
    var lastUsable = true;
    final hosts = <String>[];
    final client = MockClient((request) async {
      hosts.add(request.url.host);
      if (request.url.host == 'last.example' && lastUsable) {
        return recording(request);
      }
      return http.Response(
          switch (request.url.host) {
            'watch.example' => primaryBody,
            'backup.example' => backupBody,
            _ => '',
          },
          200,
          request: request,
          headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    BackendPlayback untrained() =>
        BackendPlayback(db.getAccount(primary.accountId)!,
            reliabilityOwner: db,
            health: api.backendHealth,
            metadataActivity: InstanceActivity.video);
    const videoId = 'ABCDEFGHIJK';
    final emptyStreams = jsonEncode({
      'videoId': videoId,
      'title': 'Incomplete',
      'isListed': true,
      'formatStreams': [],
      'adaptiveFormats': [],
    });
    final wrongRecording = jsonEncode({
      'videoId': 'ABCDEFGHIJ0',
      'title': 'Another recording',
      'isListed': true,
      'hlsUrl': '${primary.url}/playlist/index.m3u8',
    });
    for (final (a, b) in [
      ('', emptyStreams),
      (emptyStreams, wrongRecording),
      (wrongRecording, '{'),
      ('{', ''),
    ]) {
      primaryBody = a;
      backupBody = b;
      hosts.clear();
      expect(untrained().metadataSoftDeadline, isNull);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final video = await api.getActivityVideo(videoId, plan,
          loadObserver: VideoLoadObserver(
              isCurrent: _current, onRetry: _noRetry, onWatchDetails: (_) {}));
      expect(video.videoId, videoId);
      expect(video.playbackConnection?.server.url, last.url);
      expect(video.playbackConnection?.isInstanceFallback, isTrue);
      expect(hosts, ['watch.example', 'backup.example', 'last.example']);
    }

    // Exhausted, unusable replies must reach the metadata error state. An
    // empty video would defer the same failure until decoder initialization.
    primaryBody = emptyStreams;
    backupBody = emptyStreams;
    lastUsable = false;
    hosts.clear();
    final plan = await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
        publicContent: true);
    await expectLater(
        api.getActivityVideo(videoId, plan,
            loadObserver: VideoLoadObserver(
                isCurrent: _current,
                onRetry: _noRetry,
                onWatchDetails: (_) {})),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 200)
            .having((error) => error.message, 'message',
                contains('incomplete or invalid video details'))));
    expect(hosts, ['watch.example', 'backup.example', 'last.example']);
    expect(plan.hasBackups, isFalse);
    expect(untrained().metadataSoftDeadline, isNull);

    // A successful HTTP status is not permission to ignore an explicit
    // access response, a private placeholder, or an unverified direct link.
    for (final body in [
      '<html>Sign in</html>',
      '{"error":"Sign in required"}',
      jsonEncode({'videoId': videoId, 'title': Video.privatePlaceholderTitle}),
    ]) {
      primaryBody = body;
      hosts.clear();
      final restricted = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      await expectLater(
          api.getActivityVideo(videoId, restricted,
              loadObserver: VideoLoadObserver(
                  isCurrent: _current,
                  onRetry: _noRetry,
                  onWatchDetails: (_) {})),
          throwsA(isA<InvidiousServiceError>()));
      expect(hosts, ['watch.example']);
      expect(restricted.hasBackups, isTrue);
    }
    primaryBody = '';
    hosts.clear();
    final unknown = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.video,
        publicContent: false, captureUnboundWatchRoute: true);
    await expectLater(
        api.getActivityVideo(videoId, unknown,
            loadObserver: VideoLoadObserver(
                isCurrent: _current,
                onRetry: _noRetry,
                onWatchDetails: (_) {})),
        throwsA(isA<InvidiousServiceError>()));
    expect(hosts, ['watch.example']);
  });

  test('Watch accepts a ChocolateMoo DRC backup only with usable indexes',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const primary = Server(id: 'primary', url: 'https://watch.example');
    const backup =
        Server(id: 'backup', url: 'https://eu.yt.chocolatemoo53.com');
    const last = Server(id: 'last', url: 'https://last.example');
    for (final server in [primary, backup, last]) {
      await db.upsertServer(server);
    }
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary),
            backups: [
              InstanceActivityPreferences.choiceId(backup),
              InstanceActivityPreferences.choiceId(last),
            ]));
    final media = '${backup.url}/videoplayback?id=clip&sig=x%2By&itag=';
    for (final indexed in [true, false]) {
      final id = indexed ? 'ABCDEFGHIJ1' : 'ABCDEFGHIJ2';
      final origins = <String>[];
      final client = MockClient((request) async {
        final origin = request.url.origin;
        origins.add(origin);
        if (origin == last.url) return recording(request);
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Recording',
              'isListed': true,
              'lengthSeconds': 60,
              'formatStreams': [],
              if (origin == backup.url)
                'dashUrl': '$origin/api/manifest/dash/id/$id',
              'adaptiveFormats': [
                if (origin == backup.url)
                  for (final suffix in ['134', '140', '140&xtags=drc%3D1'])
                    {
                      'url': '$media$suffix',
                      'itag': suffix == '134' ? 134 : 140,
                      'type': suffix == '134'
                          ? 'video/mp4; codecs="avc1.4d401e"'
                          : 'audio/mp4; codecs="mp4a.40.2"',
                      if (suffix == '134') 'size': '640x360',
                      'init': '0-499',
                      if (indexed || suffix != '134') 'index': '500-999',
                      'bitrate': 128000,
                      'clen': 500000,
                    },
              ],
            }),
            200,
            request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final video = await api.getActivityVideo(id, plan,
          loadObserver: VideoLoadObserver(
              isCurrent: _current, onRetry: _noRetry, onWatchDetails: (_) {}));
      expect(video.playbackConnection?.server.url,
          indexed ? backup.url : last.url);
      expect(origins, [primary.url, backup.url, if (!indexed) last.url]);
    }
  });

  test('unplayable ChocolateMoo Watch DASH never trains metadata latency',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const primary =
        Server(id: 'primary', url: 'https://eu.yt.chocolatemoo53.com');
    await db.upsertServer(primary);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary)));
    final client = MockClient((request) async => http.Response(
        jsonEncode({
          'videoId': request.url.pathSegments.last,
          'title': 'Recording',
          'isListed': true,
          'dashUrl': '${primary.url}/api/manifest/dash/id/ABCDEFGHIJK',
          'adaptiveFormats': [],
        }),
        200,
        request: request));
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    for (var i = 0; i < 3; i++) {
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      await api.getActivityVideo('ABCDEFGHIJK', plan,
          loadObserver: VideoLoadObserver(
              isCurrent: _current, onRetry: _noRetry, onWatchDetails: (_) {}));
    }
    expect(
        BackendPlayback(db.getAccount(primary.accountId)!,
                reliabilityOwner: db,
                health: api.backendHealth,
                metadataActivity: InstanceActivity.video)
            .metadataSoftDeadline,
        isNull);
  });

  test(
      'ChocolateMoo Auto reuses proven public decoder routes in Watch and Music',
      () async {
    final db = globals.db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    final selector = BackendSelector(
        'PREFS',
        const [
          BackendOption('0', 'Backend 1'),
          BackendOption('1', 'Backend 2'),
        ],
        preferenceField: 'current_companion');
    final account = Server(
        id: 'chocolate',
        url: 'https://eu.yt.chocolatemoo53.com',
        backendSelector: selector,
        mediaCompanionOrigins: const [
          'https://eu.yt-comp1.chocolatemoo53.com'
        ]);
    await db.upsertServer(account);
    await db.useServer(account);
    final saved = await db.getCurrentlySelectedServer();
    final companions = <String?>[];
    var refuse = false;
    final client = MockClient((request) async {
      expect(request.url.host, 'eu.yt.chocolatemoo53.com');
      companions.add(request.url.queryParameters['companion']);
      if (refuse) {
        return http.Response('{"error":"Too many requests"}', 429,
            request: request, headers: {'retry-after': '120'});
      }
      return recording(request);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    const recordingId = 'ABCDEFGHIJK';
    Future<Video> open(InstanceActivity activity,
        {bool publicContent = true, bool scoped = true}) async {
      final plan = await ActivityInstanceRoute.resolve(db, activity,
          publicContent: publicContent,
          captureUnboundWatchRoute: activity == InstanceActivity.video);
      final observer = VideoLoadObserver(
          isCurrent: _current,
          onRetry: _noRetry,
          onWatchDetails:
              activity == InstanceActivity.video && (scoped || publicContent)
                  ? (_) {}
                  : null,
          usePreparedMusic:
              activity == InstanceActivity.music && publicContent);
      Future<Video> get() => scoped
          ? api.getActivityVideo(recordingId, plan, loadObserver: observer)
          : activity == InstanceActivity.video
              ? api.getVideo(recordingId, loadObserver: observer)
              : api.getMusicVideo(recordingId, loadObserver: observer);
      return activity == InstanceActivity.music ? selected(get) : get();
    }

    final first = await open(InstanceActivity.video);
    expect(companions.last, isNull);
    final recovered = await api.retryVideoBackend(first, isCurrent: _current);
    expect(recovered, isNotNull);
    final proven = recovered!.playbackConnection!;
    expect(companions.last, '1');
    await open(InstanceActivity.music);
    expect(companions.last, isNull); // Named metadata success is insufficient.

    proven.recordDecoderOutcome(db, success: true);
    final watch = await open(InstanceActivity.video);
    expect(companions.last, '1');
    expect(watch.playbackConnection?.retryIndex, 0);
    expect(watch.playbackConnection?.server.mediaCompanionOrigins,
        saved.mediaCompanionOrigins);
    final legacyWatch = await open(InstanceActivity.video, scoped: false);
    expect(companions.last, '1');
    expect(legacyWatch.playbackConnection?.retryIndex, 0);
    final music = await open(InstanceActivity.music, scoped: false);
    expect(companions.last, '1');
    expect(music.playbackConnection?.retryIndex, 0);
    await open(InstanceActivity.music);
    expect(companions.last, '1');
    expect(
        selector.selectedValue(await db.getCurrentlySelectedServer()), isNull);
    await open(InstanceActivity.video, publicContent: false);
    expect(companions.last, isNull); // No public proof for the direct link.

    refuse = true;
    await expectLater(
        open(InstanceActivity.video),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'cooldown status', 429)));
    final count = companions.length;
    await expectLater(
        open(InstanceActivity.music), throwsA(isA<RecordingRetryCooldown>()));
    expect(companions, hasLength(count));
    refuse = false;
    now = now.add(const Duration(seconds: 121));

    music.playbackConnection!.recordDecoderOutcome(db, success: false);
    await open(InstanceActivity.video);
    expect(companions.last, isNull);
    final retry = await api.retryVideoBackend(
        await open(InstanceActivity.music),
        isCurrent: _current);
    retry!.playbackConnection!.recordDecoderOutcome(db, success: true);
    final learned = companions.last;
    expect(learned, isNotNull);
    now = now.add(const Duration(minutes: 5));
    await open(InstanceActivity.video);
    expect(companions.last, isNull); // Stale evidence expires.

    final recoveredAgain = await api.retryVideoBackend(
        await open(InstanceActivity.video),
        isCurrent: _current);
    recoveredAgain!.playbackConnection!.recordDecoderOutcome(db, success: true);
    final savedProxy = jsonEncode(NetworkProxy.instance.config.toJson());
    await NetworkProxy.instance
        .initialize(saved: savedProxy, configureNative: false);
    await open(InstanceActivity.music);
    expect(companions.last, isNull);

    final pinned = selector.withSelection(saved, '1');
    await db.upsertServer(pinned);
    await open(InstanceActivity.video);
    expect(companions.last, '2');
    expect(selector.selectedValue(await db.getCurrentlySelectedServer()), '1');
    await db.upsertServer(saved.copyWith(backendSelector: null));
    await open(InstanceActivity.music);
    expect(companions.last, isNull); // No guessed selector when undiscovered.
  });

  for (final (status, cold) in [
    for (final status in [403, 404, 429, 503]) (status, false),
    (200, true),
    (403, true),
    (429, true),
  ]) {
    test(
        'Watch HTTP $status arriving after the ${cold ? "cold " : ""}hedge protects the primary refusal',
        () async {
      final db = globals.db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      const videoId = 'ABCDEFGHIJK';
      const primary = Server(id: 'primary', url: 'https://watch.example');
      const backup = Server(id: 'backup', url: 'https://watch-backup.example');
      await db.upsertServer(primary);
      await db.upsertServer(backup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(primary),
              backups: [InstanceActivityPreferences.choiceId(backup)]));
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final primarySent = Completer<void>();
      final backupSent = Completer<void>();
      final releaseHeaders = Completer<void>();
      final releaseBackup = Completer<void>();
      final backupDelivered = Completer<void>();
      final bodyStarted = Completer<void>();
      final body = StreamController<List<int>>(onListen: bodyStarted.complete);
      final hosts = <String>[];
      final client = MockClient.streaming((request, _) async {
        hosts.add(request.url.host);
        if (request.url.host == 'watch.example') {
          primarySent.complete();
          await releaseHeaders.future;
          return http.StreamedResponse(body.stream, status,
              request: request,
              headers: {if (status >= 429) 'retry-after': '120'});
        }
        backupSent.complete();
        await releaseBackup.future;
        final response = recording(request as http.Request);
        Stream<List<int>> responseBody() async* {
          yield response.bodyBytes;
          backupDelivered.complete();
        }

        return http.StreamedResponse(responseBody(), 200,
            request: request, headers: response.headers);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client, now: () => now);
      for (var i = 0; !cold && i < 3; i++) {
        BackendPlayback(plan.primary,
                reliabilityOwner: db,
                health: api.backendHealth,
                metadataActivity: InstanceActivity.video)
            .recordSuccess(metadataLatency: const Duration(milliseconds: 350));
      }
      void Function()? soft;
      BackendPlayback? foreground;
      final loaded = runZoned(
          () => api.getActivityVideo(videoId, plan,
              onBackendRequest: (route) => foreground = route,
              loadObserver: VideoLoadObserver(
                  isCurrent: _current,
                  onRetry: _noRetry,
                  onWatchDetails: (_) {})), zoneSpecification:
              ZoneSpecification(
                  createTimer: (self, parent, zone, duration, callback) {
        if (duration !=
            (cold
                ? const Duration(seconds: 6)
                : const Duration(milliseconds: 1100))) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer =
            parent.createTimer(zone, const Duration(minutes: 1), callback);
        soft = () {
          timer.cancel();
          zone.run(callback);
        };
        return timer;
      }));
      final failure = expectLater(
          loaded,
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'HTTP status', status)
              .having((error) => error.retryAfter, 'retry time',
                  status < 429 ? null : const Duration(seconds: 120))));
      await primarySent.future;
      expect(soft, isNotNull);
      soft!();
      await backupSent.future;
      releaseHeaders.complete();
      await bodyStarted.future;
      releaseBackup.complete();
      await backupDelivered.future;
      // Even a usable backup may not mask a refusal already received on A.
      await Future<void>.delayed(Duration.zero);
      body.add(utf8.encode(switch (status) {
        200 => jsonEncode(
            {'videoId': videoId, 'title': Video.privatePlaceholderTitle}),
        404 => '{"error":"Not found"}',
        _ => '{"error":"Request refused"}',
      }));
      await body.close();
      await failure;
      expect(hosts, ['watch.example', 'watch-backup.example']);
      if (status == 404) {
        // The user's explicit bare-404 retry remains available even though
        // this target already returned a usable speculative response.
        final offered =
            await api.savedRecordingBackupFor(foreground!, videoId: videoId);
        expect(offered?.accountId, backup.accountId);
      } else {
        expect(plan.hasBackups, isFalse);
      }
      if (status >= 429) {
        expect(api.recordingRetryCooldown(plan.primary),
            const Duration(seconds: 120));
      }
    });
  }

  test('deadline needs recent evidence and is isolated by proxy revision',
      () async {
    final db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    const server = Server(url: 'https://metadata.example');
    await db.upsertServer(server);
    final saved = await db.getCurrentlySelectedServer();
    BackendPlayback start() => BackendPlayback(saved,
        health: health,
        reliabilityOwner: db,
        metadataActivity: InstanceActivity.music);
    expect(start().metadataSoftDeadline, isNull);
    expect(start().coldMetadataHeaderDeadline, const Duration(seconds: 6));
    start().recordMetadataOutage();
    expect(start().metadataSoftDeadline, isNull);
    start().recordMetadataOutage();
    expect(start().metadataSoftDeadline, const Duration(milliseconds: 1500));
    now = now.add(const Duration(seconds: 90));
    expect(start().metadataSoftDeadline, isNull);
    for (final ms in [540, 880, 1060]) {
      start().recordSuccess(metadataLatency: Duration(milliseconds: ms));
    }
    expect(start().metadataSoftDeadline, const Duration(milliseconds: 2370));
    final old = start();
    final savedProxy = jsonEncode(NetworkProxy.instance.config.toJson());
    await NetworkProxy.instance
        .initialize(saved: savedProxy, configureNative: false);
    expect(old.coldMetadataHeaderDeadline, isNull);
    expect(start().coldMetadataHeaderDeadline, const Duration(seconds: 6));
    start().recordSuccess(metadataLatency: const Duration(seconds: 4));
    expect(start().coldMetadataHeaderDeadline, isNull);
    expect(old.metadataSoftDeadline, isNull);
    expect(start().metadataSoftDeadline, isNull);
  });

  test('Watch and Music train independently and pause retires Music timings',
      () async {
    final db = await SembastSqfDb.createInMemory();
    addTearDown(db.close);
    await db.upsertServer(preferred);
    final saved = await db.getCurrentlySelectedServer();
    BackendPlayback start(InstanceActivity activity, {Server? server}) =>
        BackendPlayback(server ?? saved,
            health: health, reliabilityOwner: db, metadataActivity: activity);

    for (var i = 0; i < 3; i++) {
      start(InstanceActivity.music)
          .recordSuccess(metadataLatency: const Duration(milliseconds: 300));
    }
    expect(start(InstanceActivity.music).metadataSoftDeadline,
        const Duration(milliseconds: 850));
    expect(start(InstanceActivity.video).metadataSoftDeadline, isNull);
    for (var i = 0; i < 3; i++) {
      start(InstanceActivity.video)
          .recordSuccess(metadataLatency: const Duration(milliseconds: 500));
    }
    final watch = start(InstanceActivity.video);
    expect(watch.metadataSoftDeadline, const Duration(milliseconds: 1350));
    expect(watch.next()!.metadataSoftDeadline, isNull);
    expect(
        start(InstanceActivity.video,
                server: saved.copyWith(customHeaders: {'X-Test': 'changed'}))
            .metadataSoftDeadline,
        isNull);

    final pendingMusic = start(InstanceActivity.music);
    await db.setMusicHistoryRecordingPaused(true);
    expect(pendingMusic.metadataSoftDeadline, isNull);
    await db.setMusicHistoryRecordingPaused(false);
    pendingMusic.recordSuccess(
        metadataLatency: const Duration(milliseconds: 300));
    expect(start(InstanceActivity.music).metadataSoftDeadline, isNull);
    expect(start(InstanceActivity.video).metadataSoftDeadline,
        const Duration(milliseconds: 1350));

    for (var i = 0; i < 3; i++) {
      start(InstanceActivity.video)
          .recordSuccess(metadataLatency: const Duration(milliseconds: 2400));
    }
    expect(start(InstanceActivity.video).metadataSoftDeadline, isNull);
  });

  test(
      'new proxy configuration retires observations and subsequent old results',
      () async {
    final saved = jsonEncode(NetworkProxy.instance.config.toJson());
    addTearDown(() =>
        NetworkProxy.instance.initialize(saved: saved, configureNative: false));
    final old = choose('d');
    old.recordSuccess();
    expect(fresh().next()!.label, 'D');
    await NetworkProxy.instance
        .initialize(saved: saved, configureNative: false);
    old.recordSuccess();
    expect(old.next(), isNull);
    expect(fresh().next()!.label, 'B');
  });
}

bool _current() => true;

void _noRetry() {}
