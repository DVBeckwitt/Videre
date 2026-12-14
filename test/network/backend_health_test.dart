import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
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
    expect((await load()).routes, ['a', 'b']);
    expect((await load(failSlowRoute: true)).routes, ['a', 'b', 'c']);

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
        health: health, reliabilityOwner: db, musicMetadataFallback: measure);
    void record(String label, int ms, {bool measure = true}) {
      final first = start(measure: measure);
      final attempt = first.next()!;
      final backend = attempt.label == label ? attempt : attempt.next()!;
      expect(backend.label, label);
      backend.recordSuccess(musicMetadataLatency: Duration(milliseconds: ms));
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
    older.recordSuccess(
        musicMetadataLatency: const Duration(milliseconds: 300));
    expect(start().next()!.label, 'B');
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
