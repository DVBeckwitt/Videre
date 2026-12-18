import 'dart:async';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/music/services/browse_music_opening.dart';
import 'package:clipious/music/services/music_playability_probe.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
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
  Completer<Uint8List?>? sample;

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
        case 'setMediaCompanionOrigins':
          return null;
        case 'probeMusicOpening':
        case 'probeCompanionMusicOpening':
          if (dispatched?.isCompleted == false) dispatched!.complete();
          return sample?.future;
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
    sample = null;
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
    expect(openings.preferredSource(prepared.copyWith()), playing.sourceUrl);
    expect(
        openings.preferredSource(
            prepared.copyWith(playbackSourceId: PreparedMusicSource())),
        isNull);
    expect(openings.preferredSource(prepared.copyWith(videoId: 'abcdefghijl')),
        isNull);
    elapsed += const Duration(seconds: 30);
    expect(openings.preferredSource(prepared), isNull);
  });

  test('only an intact opening on the current route supplies a hint', () async {
    response = Completer<String>()..complete('missing');
    await openings.start(prepared, isCurrent: () => true)!.done;
    expect(openings.preferredSource(prepared), isNull);
    response = Completer<String>()..complete('buffered');
    await openings.start(prepared, isCurrent: () => true)!.done;
    expect(openings.preferredSource(prepared), _url);
    await db.setMusicHistoryRecordingPaused(true);
    expect(openings.preferredSource(prepared), isNull);
    await db.setMusicHistoryRecordingPaused(false);
    expect(openings.preferredSource(prepared), isNull);
  });

  test('paused decoding is offered only for the exact buffered rendition',
      () async {
    final offers = <BrowseMusicDecoderOffer>[];
    response = Completer<String>()..complete('missing');
    await openings
        .start(prepared, isCurrent: () => true, onBuffered: offers.add)!
        .done;
    expect(offers, isEmpty);

    response = Completer<String>()..complete('buffered');
    await openings
        .start(prepared, isCurrent: () => true, onBuffered: offers.add)!
        .done;
    final offer = offers.single;
    final plan = await resolveAudioPlaybackSources(
        video: prepared,
        offlineVideo: null,
        sessionId: 'selected',
        isCurrent: () => true,
        skipDownload: true);
    expect(offer.matches(prepared.copyWith(), plan!), isTrue);
    expect(
        offer.matches(
            prepared.copyWith(playbackSourceId: PreparedMusicSource()), plan),
        isFalse);

    await db.setMusicHistoryRecordingPaused(true);
    expect(offer.matches(prepared, plan), isFalse);
    expect(calls.map((call) => call.method),
        ['warmMusicOpening', 'warmMusicOpening']);
  });

  test('the verifier inspects the exact admitted native read without a GET',
      () async {
    final bytes =
        File('test/fixtures/music_playability/tone.m4a').readAsBytesSync();
    sample = Completer<Uint8List?>();
    dispatched = Completer<void>();
    final request = openings.start(prepared,
        isCurrent: () => true, shareVerification: true)!;
    await dispatched!.future.timeout(const Duration(seconds: 2));
    final token = prepared.playbackSourceId as PreparedMusicSource;
    expect(openings.verification(PreparedMusicSource(), _url), isNull);
    final wrongUrl = openings.verification(token, '$_url&other=1')!;
    final verified = probeMusicRenditions(prepared, _server,
        quality: MusicStreamingQuality.auto,
        isCurrent: () => true,
        sharedOpening: (url) => openings.verification(token, url),
        openClient: () => throw StateError('Duplicate audio GET'));
    sample!.complete(bytes);
    expect(await verified, isTrue);
    expect(await wrongUrl, isNull);
    await request.done;
    expect(calls.single.method, 'probeMusicOpening');
    expect(openings.verification(token, _url), isNull);
  });

  test('prepares at most two different openings in sequence', () async {
    dispatched = Completer<void>();
    sample = Completer<Uint8List?>();
    final first = openings.start(prepared,
        isCurrent: () => true, shareVerification: true)!;
    await dispatched!.future.timeout(const Duration(seconds: 2));
    final second = openings.start(
        prepared.copyWith(
            videoId: 'abcdefghijl', playbackSourceId: PreparedMusicSource()),
        isCurrent: () => true,
        shareVerification: true)!;
    expect(
        openings.start(prepared,
            isCurrent: () => true, shareVerification: true),
        isNull);
    expect(calls, hasLength(1));
    sample!.complete(Uint8List(12));
    await Future.wait([first.done, second.done]);
    expect(calls.map((call) => call.method),
        ['probeMusicOpening', 'probeMusicOpening']);
    expect(
        openings.start(prepared,
            isCurrent: () => true, shareVerification: true),
        isNull);
  });

  for (final situation in ['handoff', 'revoked', 'timeout']) {
    test('selection only retains the exact ongoing opening - $situation',
        () async {
      dispatched = Completer<void>();
      sample = Completer<Uint8List?>();
      final request = openings.start(prepared,
          isCurrent: () => true, shareVerification: true)!;
      await dispatched!.future.timeout(const Duration(seconds: 2));
      expect(openings.retain(PreparedMusicSource(), isCurrent: () => true),
          isNull);
      final token = prepared.playbackSourceId as PreparedMusicSource;
      final cancel = openings.retain(token, isCurrent: () => true)!;
      final owner = Object();
      MusicStartupPriority.begin(owner, token);
      try {
        request.leaveViewport();
        expect(calls, hasLength(1));
        final plan = await resolveAudioPlaybackSources(
          video: prepared,
          offlineVideo: null,
          sessionId: 'selected',
          isCurrent: () => true,
          skipDownload: true,
          preparedOpening: openings.preferredSource(prepared),
        );
        final source = plan!.sources.first as ProgressiveAudioSource;
        expect(openings.preferredSource(prepared), _url);
        expect(
            openings.joinSelected(
                prepared.copyWith(playbackSourceId: PreparedMusicSource()),
                source),
            isNull);
        final pending = openings.joinSelected(prepared, source)!;
        if (situation == 'revoked') {
          await db.setMusicHistoryRecordingPaused(true);
        }
        if (situation == 'timeout') await pending;
        sample!.complete(Uint8List(256));
        await pending;
        await request.done;
        cancel();
        expect(calls.map((call) => call.method), [
          'probeMusicOpening',
          if (situation != 'handoff') 'cancelMusicOpening'
        ]);
      } finally {
        MusicStartupPriority.end(owner, token);
        if (!sample!.isCompleted) sample!.complete(null);
        await request.done;
      }
    });
  }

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

  Future<void> approveCompanion({bool withCredentials = false}) async {
    var server = await db.getCurrentlySelectedServer();
    if (withCredentials) {
      await db.upsertServer(server.copyWith(authToken: 'fixture-token'));
      server = await db.getCurrentlySelectedServer();
    }
    server = await db.setMediaCompanionOrigin(server, 'https://media.example',
        enabled: true);
    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.music,
        publicContent: false, originatingAccount: server);
    prepared = prepared.copyWith(
        playbackConnection: BackendPlayback(server, activityRoute: route));
    calls.clear();
  }

  test('a real tap adopts a companion lease from its exact prepared response',
      () async {
    await approveCompanion();
    // The production resolver uses this coordinator.
    final browse = BrowseMusicOpening.instance;
    var consent = true;
    bool current() => true;
    sample = Completer<Uint8List?>()..complete(Uint8List(64));
    final request = browse.start(prepared,
        isCurrent: current, companionConsent: () => consent)!;
    addTearDown(request.cancel);
    await request.done;
    final probe = calls.single;
    expect(probe.method, 'probeCompanionMusicOpening');
    final arguments = probe.arguments as Map;
    final requestId = arguments['requestId'];
    expect(arguments, containsPair('uri', _url));
    expect(arguments.containsKey('headers'), isFalse);
    expect(arguments['mediaCompanions'],
        containsPair('origins', ['https://media.example']));
    expect(arguments['playbackCache'],
        containsPair('companionMusicOpening', {'byteLength': 550310}));

    final token = prepared.playbackSourceId as PreparedMusicSource;
    expect(browse.verification(token, _url), isNull);
    expect(browse.retain(PreparedMusicSource(), isCurrent: current), isNull);
    expect(browse.selectedCompanionSource(prepared), isNull);
    final release = browse.retain(token, isCurrent: current)!;
    addTearDown(release);
    request.leaveViewport();
    final selected = prepared.copyWith();
    Future<ProgressiveAudioSource> resolve(Video video) async {
      final result = await resolveAudioPlaybackSources(
        video: video,
        offlineVideo: null,
        sessionId: 'tap',
        isCurrent: current,
        adoptCompanionOpening: true,
      );
      return result!.sources.first as ProgressiveAudioSource;
    }

    final adopted = await resolve(selected);
    expect(adopted.sourceUrl, _url);
    expect(adopted.playbackCache,
        containsPair('companionOpeningRequestId', requestId));
    expect(adopted.playbackCache,
        containsPair('sessionId', arguments['playbackCache']['sessionId']));
    final other = await resolve(
        prepared.copyWith(playbackSourceId: PreparedMusicSource()));
    expect(
        other.playbackCache!.containsKey('companionOpeningRequestId'), isFalse);
    final changedLength = ProgressiveAudioSource(adopted.uri,
        headers: adopted.headers,
        mediaCompanions: adopted.mediaCompanions,
        playbackCache: {
          ...adopted.playbackCache!,
          'companionMusicOpening': {'byteLength': 550311}
        });
    expect(browse.companionLeaseFor(selected, changedLength), isNull);
    final changedGrant = ProgressiveAudioSource(adopted.uri,
        headers: adopted.headers,
        mediaCompanions: {
          ...adopted.mediaCompanions!,
          'origins': ['https://different.example']
        },
        playbackCache: adopted.playbackCache);
    expect(browse.companionLeaseFor(selected, changedGrant), isNull);

    consent = false;
    expect(browse.selectedCompanionSource(prepared), isNull);
    await db.setMusicHistoryRecordingPaused(true);
    await request.released;
    expect(calls.map((call) => call.method),
        ['probeCompanionMusicOpening', 'cancelMusicOpening']);
    expect(calls.last.arguments, {'requestId': requestId});
  });

  test('an unfinished or declined companion cannot seed any other tap',
      () async {
    await approveCompanion();
    dispatched = Completer<void>();
    sample = Completer<Uint8List?>();
    final request = openings.start(prepared,
        isCurrent: () => true, companionConsent: () => true)!;
    await dispatched!.future.timeout(const Duration(seconds: 2));
    final token = prepared.playbackSourceId as PreparedMusicSource;
    expect(openings.verification(token, _url), isNull);
    expect(openings.selectedCompanionSource(prepared), isNull);
    sample!.complete(null);
    await request.done;
    await request.released;
    expect(openings.retain(token, isCurrent: () => true), isNull);
    expect(calls.map((call) => call.method),
        ['probeCompanionMusicOpening', 'cancelMusicOpening']);
  });

  test('a paused companion revalidates its source after the opening lease ends',
      () async {
    await approveCompanion();
    var consent = true;
    BrowseMusicDecoderOffer? offered;
    sample = Completer<Uint8List?>()..complete(Uint8List(64));
    final request = openings.start(prepared,
        isCurrent: () => true,
        companionConsent: () => consent,
        onBuffered: (offer) => offered = offer)!;
    await request.done;
    final ready = offered!;
    expect(ready.source.sourceUrl, _url);
    expect(
        ready.source.playbackCache?['companionOpeningRequestId'], isA<int>());
    // The native decoder has already taken its one-use reader. Foreground
    // source validation must not depend on that unclaimed reader's lifetime.
    request.cancel();
    await request.released;
    Future<AudioPlaybackSources> resolve(Video video) async =>
        (await resolveAudioPlaybackSources(
            video: video,
            offlineVideo: null,
            sessionId: 'tap',
            isCurrent: () => true,
            pausedBrowseOffer: ready,
            adoptCompanionOpening: true))!;

    final selected = await resolve(prepared.copyWith());
    final mounted = selected.sources.first as ProgressiveAudioSource;
    expect(mounted.playbackCache?['companionOpeningRequestId'], isNull);
    expect(mounted.playbackCache?['companionMusicOpening'],
        {'byteLength': 550310});
    expect(ready.matches(prepared, selected), isTrue);
    final changed = prepared.copyWith(adaptiveFormats: [
      AdaptiveFormat(null, '128000', null, _url, '140', 'audio/mp4', '550311',
          null, 'RECTANGULAR', 'm4a', 'aac', null, null),
    ]);
    final changedPlan = await resolve(changed);
    expect(ready.matchFailure(changed, changedPlan),
        PausedMusicHandoffFailure.cacheIdentityChanged);
    consent = false;
    expect(ready.matchFailure(prepared, await resolve(prepared)),
        PausedMusicHandoffFailure.routeChanged);
  });

  for (final withCredentials in [false, true]) {
    test(
        'companion warming needs consent and anonymous media ($withCredentials)',
        () async {
      await approveCompanion(withCredentials: withCredentials);
      await openings
          .start(prepared,
              isCurrent: () => true, companionConsent: () => withCredentials)!
          .done;
      expect(calls.map((call) => call.method), ['warmMusicOpening']);
    });
  }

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
