import 'dart:async';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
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
}
