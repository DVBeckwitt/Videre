import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/music/services/browse_music_opening.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';

const _channel = MethodChannel('videre/proxy');
const _server = Server(url: 'https://fixture.invalid', id: 'music');
const _url =
    'https://fixture.invalid/videoplayback?itag=140&sig=a%2fb&part=1&part=2';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late BrowseMusicOpening openings;
  late Video prepared;
  late Duration elapsed;
  Completer<void>? dispatched;
  Completer<void>? cancelled;
  Completer<String>? response;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(_server);
    final server = await db.getCurrentlySelectedServer();
    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.music,
        publicContent: false, originatingAccount: server);
    prepared = Video(
        title: 'Fixture song',
        videoId: 'abcdefghijk',
        musicMetadata:
            const MusicMetadata(title: 'Fixture song', artist: 'Fixture'),
        isListed: true,
        lengthSeconds: 60,
        adaptiveFormats: [
          // The session proof must match even with no immutable byte identity.
          AdaptiveFormat(null, '128000', null, _url, '140', 'audio/mp4',
              '550310', null, 'RECTANGULAR', 'm4a', 'aac', null, null),
        ],
        playbackConnection: BackendPlayback(server, activityRoute: route),
        playbackSourceId: PreparedMusicSource());
    elapsed = Duration.zero;
    openings = BrowseMusicOpening.forTesting(() => elapsed);
    calls.clear();
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'warmMusicOpening':
          dispatched?.complete();
          return await response?.future ?? 'buffered';
        case 'cancelMusicOpening':
          cancelled?.complete();
          return null;
        default:
          throw MissingPluginException();
      }
    });
  });

  tearDown(() async {
    dispatched = null;
    cancelled = null;
    response = null;
    messenger.setMockMethodCallHandler(_channel, null);
    await db.close();
    debugDefaultTargetPlatformOverride = null;
  });

  test('warms the exact preferred playback URI and session cache key',
      () async {
    final request = openings.start(prepared, isCurrent: () => true)!;
    await request.done;

    final call = calls.single;
    expect(call.method, 'warmMusicOpening');
    expect(call.arguments, containsPair('wifiOnlyIfIdle', true));
    expect(call.arguments, containsPair('uri', _url));
    final plan = await resolveAudioPlaybackSources(
        video: prepared.copyWith(),
        offlineVideo: null,
        sessionId: 'foreground',
        isCurrent: () => true,
        skipDownload: true);
    final playing = plan!.sources.first as ProgressiveAudioSource;
    expect(call.arguments, containsPair('uri', playing.sourceUrl));
    expect(
        call.arguments, containsPair('playbackCache', playing.playbackCache));
  });

  test('history pause interrupts only the active native request', () async {
    dispatched = Completer<void>();
    cancelled = Completer<void>();
    response = Completer<String>();
    final request = openings.start(prepared, isCurrent: () => true)!;
    await dispatched!.future.timeout(const Duration(seconds: 2));
    expect(openings.start(prepared, isCurrent: () => true), isNull);
    await db.setMusicHistoryRecordingPaused(true);
    try {
      await cancelled!.future.timeout(const Duration(seconds: 2));
      request.cancel();
    } finally {
      response!.complete('missing');
      await request.done;
    }

    expect(calls.map((call) => call.method),
        ['warmMusicOpening', 'cancelMusicOpening']);
    expect(calls[1].arguments,
        {'requestId': (calls[0].arguments as Map)['requestId']});
    expect(openings.start(prepared, isCurrent: () => true), isNull);
  });

  test('rejects a revoked source before native dispatch', () async {
    var current = true;
    final request = openings.start(prepared, isCurrent: () => current)!;
    current = false;
    request.cancel();
    await request.done;
    expect(calls, isEmpty);
  });

  test('permits two attempts per rolling minute', () async {
    await openings.start(prepared, isCurrent: () => true)!.done;
    elapsed = const Duration(seconds: 10);
    await openings.start(prepared, isCurrent: () => true)!.done;
    elapsed = const Duration(seconds: 59);
    expect(openings.start(prepared, isCurrent: () => true), isNull);
    elapsed = const Duration(minutes: 1);
    await openings.start(prepared, isCurrent: () => true)!.done;
    expect(
        calls.map((call) => call.method), List.filled(3, 'warmMusicOpening'));
    expect(calls.map((call) => (call.arguments as Map)['requestId']).toSet(),
        hasLength(3));
  });
}
