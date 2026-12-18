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

  for (final (scenario, listed, useBackup, receivingBody) in [
    ('public with a backup', true, true, false),
    ('unverified visibility', false, true, false),
    ('only primary saved', true, false, false),
    ('successful headers received', true, true, true),
  ]) {
    test('Watch adaptive metadata with $scenario', () async {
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
      final hitDeadline = listed && useBackup && !receivingBody;
      var aborted = false;
      final client = MockClient.streaming((incoming, _) async {
        final request = incoming as http.Request;
        hosts.add(request.url.host);
        final response = recording(request);
        if (request.url.host == 'watch-backup.example') {
          expect(aborted, isTrue);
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
      for (var i = 0; i < 3; i++) {
        BackendPlayback(route.primary,
                reliabilityOwner: db,
                health: api.backendHealth,
                metadataActivity: InstanceActivity.video)
            .recordSuccess(metadataLatency: const Duration(milliseconds: 350));
      }
      BackendPlayback? foreground;
      const softDeadline = Duration(milliseconds: 1100);
      const bodyGrace = Duration(milliseconds: 400);
      final timers = <Duration, void Function()>{};
      final graceScheduled = Completer<void>();
      final load = runZoned(
          () => api.getActivityVideo(videoId, route,
              onBackendRequest: (request) => foreground = request,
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
      final timeout = hitDeadline
          ? expectLater(load, throwsA(isA<TimeoutException>()))
          : Future<void>.value();
      final request = await started.future;
      expect(timers.containsKey(softDeadline), listed && useBackup);
      if (receivingBody) await bodyStarted.future;
      timers[softDeadline]?.call();
      if (hitDeadline) {
        await timeout;
        expect(aborted, isTrue);
        final alternate = await api.fetchPlaybackInstanceFallback(
            Video(
                videoId: videoId,
                isListed: true,
                playbackConnection: foreground),
            isCurrent: _current);
        expect(alternate?.playbackConnection?.isInstanceFallback, isTrue);
      } else {
        if (receivingBody) {
          await graceScheduled.future;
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
