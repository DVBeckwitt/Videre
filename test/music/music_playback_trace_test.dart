import 'dart:async';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:logging/logging.dart';

class _PrivacyStore extends Fake implements IDbClient {
  @override
  Future<void> upsertServer(Server server) =>
      throw UnsupportedError('Read-only fixture');
  @override
  Future<void> insertLogs(AppLog log) =>
      throw UnsupportedError('Read-only fixture');
  @override
  String profileId = 'original';
  @override
  bool musicHistoryRecordingPaused = false;
}

class _TraceClock extends Fake implements Stopwatch {
  @override
  int elapsedMilliseconds = 0;
  @override
  void start() {}
  @override
  void stop() {}
}

void main() {
  test('detached requests retain the privacy of their initiating profile',
      () async {
    final store = _PrivacyStore();
    globals.db = store;
    final rows = <LogRecord>[];
    final sub = Logger.root.onRecord
        .where((record) => record.loggerName == 'MusicPlayback')
        .listen(rows.add);
    addTearDown(sub.cancel);
    Future<void> finishAfter(Future<void> pending) =>
        MusicPlaybackTrace.withRole(MusicRequestRole.prefetch, () async {
          await pending;
          MusicPlaybackTrace.event(MusicPlaybackStage.httpResponse,
              status: 200);
        });
    await finishAfter(Future.value());
    expect(rows, hasLength(1));
    rows.clear();
    store.musicHistoryRecordingPaused = true;
    final release = Completer<void>();
    final private = finishAfter(release.future);
    store.musicHistoryRecordingPaused = false;
    final previousProfile = finishAfter(release.future);
    store.profileId = 'next';
    release.complete();
    await Future.wait([private, previousProfile]);
    expect(rows, isEmpty);
  });

  test('an async alternate belongs to its tap and emits only typed evidence',
      () async {
    final lines = <String>[];
    final trace = MusicPlaybackTrace(permitted: () => true, write: lines.add);
    await trace.run(() async {
      await MusicPlaybackTrace.withRole(MusicRequestRole.alternate, () async {
        await Future<void>.value();
        MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
            route: MusicPlaybackRoute.backup,
            error: InvidiousServiceError(
                'https://secret.example/id?sig=private',
                statusCode: 404,
                errorCode: 'Video unavailable'),
            status: 404);
      }, candidate: 2);
      for (final role in [
        MusicRequestRole.browse,
        MusicRequestRole.prefetch,
        MusicRequestRole.preview
      ]) {
        await MusicPlaybackTrace.withRole(role, () async {
          await Future<void>.value();
          expect(MusicPlaybackTrace.role, role);
          expect(MusicPlaybackTrace.current, isNull);
        });
      }
      expect(MusicPlaybackTrace.current, same(trace));
      MusicPlaybackTrace.event(MusicPlaybackStage.ready,
          cache: MusicPlaybackCache.standby);
    });
    expect(lines.where((line) => line.contains('outcome=')), isEmpty);
    trace.finish(MusicPlaybackOutcome.cancelled);
    trace.finish(MusicPlaybackOutcome.played);
    MusicPlaybackTrace.event(MusicPlaybackStage.decoder, trace: trace);
    expect(lines.where((line) => line.contains('outcome=')), hasLength(1));
    expect(lines.last, contains('outcome=cancelled'));
    expect(
        lines[1],
        contains(
            'role=alternate stage=metadata candidate=2 route=backup fault=missingRecording http=404'));
    expect(lines.join(), isNot(contains('secret')));
    expect(lines.join(), isNot(contains('private')));
    expect(lines.map((line) => line.split(' ').first).toSet(), hasLength(1));
    final next = MusicPlaybackTrace(permitted: () => true, write: lines.add);
    expect(lines.first.split(' ').first, isNot(lines.last.split(' ').first));
    next.finish(MusicPlaybackOutcome.played);
    expect(lines.last, contains('stage=firstProgress'));
  });

  test(
      'event limit reserves the final outcome, revoking privacy mutes the attempt',
      () {
    final lines = <String>[];
    final limited = MusicPlaybackTrace(permitted: () => true, write: lines.add);
    for (var i = 0; i < 100; i++) {
      MusicPlaybackTrace.event(MusicPlaybackStage.httpResponse,
          trace: limited, status: 503);
    }
    limited.finish(MusicPlaybackOutcome.failed,
        error:
            InvidiousServiceError('unsigned private error', statusCode: 503));
    expect(lines, hasLength(65));
    expect(lines.last, contains('fault=unavailableRoute'));
    expect(lines.last, contains('outcome=failed'));
    lines.clear();
    var allowed = true;
    final muted =
        MusicPlaybackTrace(permitted: () => allowed, write: lines.add);
    allowed = false;
    MusicPlaybackTrace.event(MusicPlaybackStage.ready, trace: muted);
    allowed = true;
    muted.finish(MusicPlaybackOutcome.played);
    expect(lines, hasLength(1));
  });

  test('a wrapped native startup fault survives the final route error', () {
    for (final observed in [
      MusicPlaybackFault.openTimeout,
      MusicPlaybackFault.noProgress
    ]) {
      final rows = <String>[];
      final trace = MusicPlaybackTrace(permitted: () => true, write: rows.add);
      MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
          trace: trace, failure: observed);
      trace.finish(MusicPlaybackOutcome.failed,
          error:
              InvidiousServiceError('opaque gateway failure', statusCode: 503));
      expect(rows.last, contains('fault=${observed.name}'));
    }
  });

  test('ambiguous HTTP and missing recordings retain different classifications',
      () {
    expect(
        musicPlaybackFault(InvidiousServiceError('missing', statusCode: 404)),
        MusicPlaybackFault.unknownNotFound);
    expect(
        musicPlaybackFault(InvidiousServiceError('missing',
            statusCode: 410, errorCode: 'Video unavailable')),
        MusicPlaybackFault.missingRecording);
    expect(
        musicPlaybackFault(InvidiousServiceError('private', statusCode: 403)),
        MusicPlaybackFault.access);
    expect(musicPlaybackFault(InvidiousServiceError('retry', statusCode: 429)),
        MusicPlaybackFault.cooldown);
    expect(
        musicPlaybackFault(
            InvidiousServiceError('bad response', statusCode: 200)),
        MusicPlaybackFault.invalidMetadata);
  });

  test('only an explicit unavailable recording is missing on HTTP 500', () {
    const unavailable = 'This video is unavailable';
    InvidiousServiceError failure(
            {String? code = unavailable,
            bool gateway = false,
            bool html = false,
            Duration? retryAfter,
            bool invalidRetry = false}) =>
        InvidiousServiceError(unavailable,
            statusCode: 500,
            errorCode: code,
            isGatewayResponse: gateway,
            responseWasHtml: html,
            retryAfter: retryAfter,
            retryAfterIsInvalid: invalidRetry);

    expect(musicPlaybackFault(failure()), MusicPlaybackFault.missingRecording);
    for (final ambiguous in [
      failure(code: null),
      failure(code: 'Video unavailable'),
      failure(code: 'This video is unavailable in your country'),
      failure(gateway: true),
      failure(html: true),
    ]) {
      expect(
          musicPlaybackFault(ambiguous), MusicPlaybackFault.unavailableRoute);
    }
    for (final held in [
      failure(retryAfter: Duration.zero),
      failure(invalidRetry: true),
    ]) {
      expect(musicPlaybackFault(held), MusicPlaybackFault.cooldown);
    }
  });

  test('the final queue error retains the last recording-specific evidence',
      () {
    final rows = <String>[];
    final trace = MusicPlaybackTrace(permitted: () => true, write: rows.add);
    MusicPlaybackTrace.event(MusicPlaybackStage.streams,
        trace: trace, failure: MusicPlaybackFault.noRendition);
    MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
        trace: trace,
        error: InvidiousServiceError('gone',
            statusCode: 410, errorCode: 'Video unavailable'));
    trace.finish(MusicPlaybackOutcome.failed,
        error: PlaybackFailureReason.uploadUnavailable);
    expect(rows.last, contains('fault=missingRecording'));
    expect(musicPlaybackFault(PlaybackFailureReason.uploadUnavailable),
        MusicPlaybackFault.unknown);
  });

  group('local Music startup measurements', () {
    late _PrivacyStore store;

    setUp(() => globals.db = store = _PrivacyStore());
    tearDown(MusicStartupMeasurements.stop);

    test('only first playback progress supplies latency samples', () {
      final beforeOptIn = MusicPlaybackTrace();
      expect(MusicStartupMeasurements.summary, isNull);
      expect(MusicStartupMeasurements.start(), isTrue);
      beforeOptIn.finish(MusicPlaybackOutcome.played);

      void measure(int elapsed, MusicPlaybackOutcome outcome,
          {MusicPlaybackStage? nativeInit,
          MusicPlaybackCache? readyCache,
          int? readyAt,
          int? duplicateReadyAt}) {
        final clock = _TraceClock();
        final trace = MusicPlaybackTrace(clock: clock);
        if (nativeInit != null) {
          MusicPlaybackTrace.event(nativeInit, trace: trace);
        }
        if (readyAt != null) {
          clock.elapsedMilliseconds = readyAt;
          MusicPlaybackTrace.event(MusicPlaybackStage.ready,
              trace: trace, cache: readyCache);
        }
        if (duplicateReadyAt != null) {
          clock.elapsedMilliseconds = duplicateReadyAt;
          MusicPlaybackTrace.event(MusicPlaybackStage.ready,
              trace: trace, cache: readyCache);
        }
        clock.elapsedMilliseconds = elapsed;
        trace.finish(outcome);
        trace.finish(MusicPlaybackOutcome.played);
      }

      measure(110, MusicPlaybackOutcome.played,
          readyCache: MusicPlaybackCache.standby,
          readyAt: 30,
          duplicateReadyAt: 100);
      measure(220, MusicPlaybackOutcome.played,
          nativeInit: MusicPlaybackStage.nativeInitReused);
      measure(330, MusicPlaybackOutcome.played,
          nativeInit: MusicPlaybackStage.nativeInitFallback,
          readyAt: 200,
          duplicateReadyAt: 300);
      measure(450, MusicPlaybackOutcome.played,
          nativeInit: MusicPlaybackStage.nativeInitReady);
      measure(500, MusicPlaybackOutcome.failed,
          readyCache: MusicPlaybackCache.network, readyAt: 400);
      measure(600, MusicPlaybackOutcome.cancelled, readyAt: 500);
      measure(700, MusicPlaybackOutcome.endedWithoutProgress, readyAt: 600);
      MusicPlaybackTrace.event(MusicPlaybackStage.ready,
          trace: MusicPlaybackTrace());

      final summary = MusicStartupMeasurements.summary!;
      expect(summary.completed, 7);
      expect(summary.failed, 1);
      expect(summary.abandoned, 1);
      expect(summary.endedWithoutProgress, 1);
      expect(summary.progress,
          (count: 4, averageMs: 278, medianMs: 275, p95Ms: 450));
      expect(
          summary.ready, (count: 2, averageMs: 115, medianMs: 115, p95Ms: 200));
      expect(summary.byDecoder[MusicStartupDecoder.standby]?.medianMs, 110);
      expect(summary.byDecoder[MusicStartupDecoder.prewarmed]?.medianMs, 220);
      expect(summary.byDecoder[MusicStartupDecoder.fresh]?.medianMs, 330);
      expect(summary.byDecoder[MusicStartupDecoder.unknown]?.medianMs, 450);
    });

    test('only a confirmed backup supplies a rescue and its full startup time',
        () {
      const primary = Server(url: 'https://private.example');
      final backup = BackendPlayback.instanceFallback(
          primary,
          const Server(
              url: 'https://invidious.dvbeckwitt.duckdns.org/',
              id: 'private-id',
              name: 'private account'));
      MusicStartupMeasurements.start();
      final lines = <String>[];
      for (final outcome in MusicPlaybackOutcome.values) {
        final trace = MusicPlaybackTrace(write: lines.add);
        MusicPlaybackTrace.event(MusicPlaybackStage.ready,
            trace: trace, route: MusicPlaybackRoute.backup);
        trace.finish(outcome,
            confirmedRoute: outcome == MusicPlaybackOutcome.played
                ? BackendPlayback(primary)
                : backup);
        trace.finish(MusicPlaybackOutcome.played, confirmedRoute: backup);
      }
      expect(MusicStartupMeasurements.summary!.recoveredBy, isEmpty);

      for (final elapsed in [100, 300]) {
        final clock = _TraceClock();
        final trace = MusicPlaybackTrace(clock: clock, write: lines.add);
        clock.elapsedMilliseconds = elapsed - 50;
        MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
            trace: trace, route: MusicPlaybackRoute.backup);
        clock.elapsedMilliseconds = elapsed;
        trace.finish(MusicPlaybackOutcome.played, confirmedRoute: backup);
      }
      final entry =
          MusicStartupMeasurements.summary!.recoveredBy.entries.single;
      expect(entry.key,
          (provider: MusicStartupProvider.dvBeckwitt, position: null));
      expect(
          entry.value, (count: 2, averageMs: 200, medianMs: 200, p95Ms: 300));
      expect(lines.join(), isNot(contains('private')));
      expect(lines.join(), isNot(contains('duckdns')));
    });

    test('one failure reason and one cooldown at most per attempt', () {
      MusicStartupMeasurements.start();
      for (final outcome in [
        MusicPlaybackOutcome.failed,
        MusicPlaybackOutcome.played,
      ]) {
        final trace = MusicPlaybackTrace();
        MusicPlaybackTrace.event(MusicPlaybackStage.httpResponse,
            trace: trace, status: 429);
        MusicPlaybackTrace.event(MusicPlaybackStage.metadata,
            trace: trace, failure: MusicPlaybackFault.cooldown);
        trace.finish(outcome);
      }
      final stalled = MusicPlaybackTrace();
      MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
          trace: stalled, failure: MusicPlaybackFault.noProgress);
      stalled.finish(MusicPlaybackOutcome.failed,
          error: InvidiousServiceError('gateway', statusCode: 503));
      final summary = MusicStartupMeasurements.summary!;
      expect(summary.encounteredCooldown, 2);
      expect(summary.failed, 2);
      expect(summary.failures,
          {MusicPlaybackFault.cooldown: 1, MusicPlaybackFault.noProgress: 1});
    });

    test('the last 120 completed attempts define the window', () {
      MusicStartupMeasurements.start();
      MusicPlaybackTrace().finish(MusicPlaybackOutcome.failed,
          error: InvidiousServiceError('retry', statusCode: 429));
      for (var i = 1; i <= 120; i++) {
        MusicPlaybackTrace(clock: _TraceClock()..elapsedMilliseconds = i * 10)
            .finish(MusicPlaybackOutcome.played);
      }
      final summary = MusicStartupMeasurements.summary!;
      expect(summary.completed, 120);
      expect(summary.failed, 0);
      expect(summary.failures, isEmpty);
      expect(summary.encounteredCooldown, 0);
      expect(summary.progress,
          (count: 120, averageMs: 605, medianMs: 605, p95Ms: 1140));
      expect(summary.ready,
          (count: 0, averageMs: null, medianMs: null, p95Ms: null));
    });

    test('preloads distinguish joining from actually using the response', () {
      MusicStartupMeasurements.start();
      expect(MusicPlaybackTrace.startPreload(), isNull);
      MusicPlaybackTrace.withRole(MusicRequestRole.prefetch, () {
        MusicPlaybackTrace.startPreload()!
          ..usedReady()
          ..unused();
        MusicPlaybackTrace.startPreload()!
          ..joined()
          ..joined()
          ..usedReady();
        MusicPlaybackTrace.startPreload()!
          ..joined()
          ..unused();
        MusicPlaybackTrace.startPreload()!.unused();
        MusicPlaybackTrace.startPreload();
      });

      expect(MusicStartupMeasurements.summary?.preloads, (
        started: 5,
        readyUsed: 1,
        joined: 2,
        joinedUsed: 1,
        unused: 2,
        pending: 1
      ));
    });

    test('pause and profile changes clear data and retire in-flight work', () {
      expect(MusicStartupMeasurements.start(), isTrue);
      final oldTrace = MusicPlaybackTrace();
      final oldPreload = MusicPlaybackTrace.withRole(
          MusicRequestRole.prefetch, MusicPlaybackTrace.startPreload)!;

      store.musicHistoryRecordingPaused = true;
      playbackHistoryRevision.value++;
      expect(MusicStartupMeasurements.start(), isFalse);
      store.musicHistoryRecordingPaused = false;
      expect(MusicStartupMeasurements.summary, isNull);
      expect(MusicStartupMeasurements.start(), isTrue);
      oldTrace.finish(MusicPlaybackOutcome.played);
      oldPreload.usedReady();
      expect(MusicStartupMeasurements.summary?.completed, 0);
      expect(MusicStartupMeasurements.summary?.preloads.started, 0);

      MusicPlaybackTrace().finish(MusicPlaybackOutcome.failed);
      store.profileId = 'next';
      MusicStartupMeasurements.refreshPrivacy();
      store.profileId = 'original';
      expect(MusicStartupMeasurements.summary, isNull);
    });
  });
}
