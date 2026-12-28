import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/nerdvpn_origin.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/models/video_quality.dart';
import 'package:clipious/player/models/watch_audio_track.dart';
import 'package:clipious/player/services/watch_local_subtitles.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/tv_player_settings.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/player/views/components/audio_language_picker.dart';
import 'package:clipious/player/watch_dash_manifest.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:river_player/river_player.dart';

import '../support/media_companion_transport.dart';
import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _ReaderHost extends TestPlayerCubit {
  _ReaderHost(super.initialState, super.settings);

  Future<Duration?> Function()? reader;

  @override
  void registerWatchPositionReader(Future<Duration?> Function() reader) {
    super.registerWatchPositionReader(reader);
    this.reader = reader;
  }

  @override
  void unregisterWatchPositionReader(Future<Duration?> Function() reader) {
    super.unregisterWatchPositionReader(reader);
    if (identical(this.reader, reader)) this.reader = null;
  }
}

class _VideoPlayer extends VideoPlayerCubit {
  _VideoPlayer(super.initialState, super.player, super.settings);

  @override
  void onInit() {}
}

Video _video(String id,
        {List<int> heights = const [1080, 480, 360],
        String serverUrl = 'https://instance.example'}) =>
    Video(videoId: id, lengthSeconds: 60, formatStreams: [
      for (final height in heights)
        FormatStream(
            '$serverUrl/$id-$height.mp4',
            '$height',
            'video/mp4',
            'medium',
            'mp4',
            'h264',
            '${height}p',
            '${height}p',
            '1920x$height'),
    ]);

AdaptiveFormat adaptive(String url, String itag, {int? height}) =>
    AdaptiveFormat(
        '500-999',
        '100000',
        '0-499',
        url,
        itag,
        height == null
            ? 'audio/mp4; codecs="mp4a.40.2"'
            : 'video/mp4; codecs="avc1.640028"',
        '1000000',
        '',
        'RECTANGULAR',
        'mp4',
        null,
        null,
        null,
        size: height == null ? null : '1280x$height');

Future<void> _flush() async {
  for (var i = 0; i < 15; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('better_player_channel');
  const events = MethodChannel('better_player_channel/videoEvents1');
  const wakelock =
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;
  late List<String> sources;
  late int nativeDurationMs;
  Map<dynamic, dynamic>? createOptions;
  Completer<int>? pendingPosition;
  Completer<void>? pendingSeek;
  late List<Map<dynamic, dynamic>> nativeSources;
  late List<int?> initialDashHeights;
  late List<int> trackHeights;
  late List<String?> nativeAudioSelections;
  late Map<String, Object?>? nativeAutomaticAudio;
  Completer<bool>? confirmAudio;
  Completer<Map<String, Object?>>? readAudio;
  late List<int>? nativeDashHeights;
  late List<({String key, int height})> nativeDashSelections;
  late Completer<List<int>>? pendingDashHeights;
  late Set<String> failedSources;
  late Set<String> deniedSources;
  late Set<String> transientSources;
  late Set<String> rateLimitedSources;
  late Map<String, Completer<void>> heldSources;
  late Service previousService;

  setUp(() async {
    previousService = service;
    service = Service(
        httpClient: MockClient((_) async => http.Response('<MPD/>', 200)));
    db = await SembastSqfDb.createInMemory();
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setUseDash(false);
    player = TestPlayerCubit(PlayerState.init(null), settings);
    sources = [];
    nativeDurationMs = 60000;
    createOptions = null;
    pendingPosition = null;
    pendingSeek = null;
    nativeSources = [];
    initialDashHeights = [];
    trackHeights = [];
    nativeAudioSelections = [];
    nativeAutomaticAudio = null;
    confirmAudio = null;
    readAudio = null;
    nativeDashHeights = null;
    nativeDashSelections = [];
    pendingDashHeights = null;
    failedSources = {};
    deniedSources = {};
    transientSources = {};
    rateLimitedSources = {};
    heldSources = {};
    messenger.setMockMessageHandler(
        wakelock,
        (_) async =>
            const StandardMessageCodec().encodeMessage(<Object?>[null]));
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'create') {
        createOptions = call.arguments;
        return {'textureId': 1};
      }
      if (call.method == 'position') {
        final position = pendingPosition;
        pendingPosition = null;
        return position?.future ?? 12000;
      }
      if (call.method == 'seekTo' && pendingSeek != null) {
        await pendingSeek!.future;
      }
      if (call.method == 'setTrackParameters') {
        trackHeights.add(call.arguments['height'] as int);
      }
      if (call.method == 'getSelectedAudioTrack') {
        return readAudio?.future ?? nativeAutomaticAudio;
      }
      if (call.method == 'setAudioTrack') {
        nativeAudioSelections.add(call.arguments['name'] as String?);
        return confirmAudio?.future ?? true;
      }
      if (call.method == 'getDashVideoHeights') {
        expect(call.arguments['key'], nativeSources.last['key']);
        return pendingDashHeights?.future ?? nativeDashHeights;
      }
      if (call.method == 'selectDashVideoHeight') {
        nativeDashSelections.add((
          key: call.arguments['key'] as String,
          height: call.arguments['height'] as int,
        ));
        return true;
      }
      if (call.method == 'setDataSource') {
        final source = call.arguments['dataSource'] as Map;
        nativeSources.add(source);
        final uri = source['uri'] as String;
        sources.add(uri);
        initialDashHeights.add(source['initialDashHeight'] as int?);
        if (rateLimitedSources.contains(uri)) {
          throw PlatformException(
              code: 'VideoError', details: {'nerdVpnRateLimited': true});
        }
        if (transientSources.contains(uri)) {
          throw PlatformException(
              code: 'VideoError', details: {'backendRetryable': true});
        }
        if (deniedSources.contains(uri)) {
          throw PlatformException(
              code: 'VideoError', details: {'instanceRetryDisallowed': true});
        }
        if (failedSources.contains(uri)) {
          throw PlatformException(code: 'VideoError');
        }
        if (heldSources[uri] case final held?) await held.future;
        await messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope({
              'event': 'initialized',
              'duration': nativeDurationMs,
              'width': 640,
              'height': 360,
              'isLiveStream': false,
            }),
            (_) {});
      }
      return null;
    });
  });

  tearDown(() async {
    await _flush();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    service.httpClient.close();
    service = previousService;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(events, null);
    messenger.setMockMessageHandler(wakelock, null);
  });

  _VideoPlayer create(Video video) => _VideoPlayer(
      VideoPlayerState(
          video: video,
          colors: ColorScheme.fromSeed(seedColor: Colors.blue),
          overFlowTextColor: Colors.white,
          key: GlobalKey()),
      player,
      settings);

  Future<_VideoPlayer> createWatch(Video entry) async {
    await player.close();
    player = TestPlayerCubit(
        PlayerState.init([entry])
            .copyWith(currentlyPlaying: entry, isHidden: false),
        settings);
    final video = create(entry);
    addTearDown(video.close);
    return video;
  }

  for (final outcome in [
    'transient',
    'denied',
    'rate limited',
    'denied then transient',
  ]) {
    test('Watch backup routing keeps its scope after a $outcome failure',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final selected = (await db.getCurrentlySelectedServer())
          .copyWith(customHeaders: {'X-Primary-Fixture': 'selected-account'});
      await db.upsertServer(selected);
      const backup = Server(
          url: 'https://backup.example',
          customHeaders: {'X-Backup-Fixture': 'backup-account'});
      await db.upsertServer(backup);
      await PlaybackInstanceFallback.save(db, backup.accountId);
      final mixedFailures = outcome == 'denied then transient';
      final original =
          _video('watch_video', heights: mixedFailures ? [480, 360] : [360])
              .copyWith(
                  isListed: true,
                  queueEntryId: 'entry-1',
                  playbackConnection: BackendPlayback(selected));
      final alternate =
          _video(original.videoId, heights: [360], serverUrl: backup.url);
      final primaryUrls =
          original.formatStreams!.reversed.map((source) => source.url).toList();
      final primaryUrl = primaryUrls.first;
      final backupUrl = alternate.formatStreams!.single.url;
      final requests = <http.Request>[];
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(alternate.toJson()), 200,
            headers: {'content-type': 'application/json'});
      }));
      await player.close();
      player = TestPlayerCubit(
          PlayerState.init([original])
              .copyWith(currentlyPlaying: original, isHidden: false),
          settings);
      final video = create(original);
      try {
        if (outcome == 'transient') {
          final recorded = Completer<void>();
          void checkRecorded() {
            if (!recorded.isCompleted &&
                PlaybackReliability.account(db, selected).failures > 0 &&
                PlaybackReliability.account(db, backup).successes > 0) {
              recorded.complete();
            }
          }

          PlaybackReliability.revision.addListener(checkRecorded);
          addTearDown(
              () => PlaybackReliability.revision.removeListener(checkRecorded));
          transientSources.add(primaryUrl);
          final held = heldSources[backupUrl] = Completer<void>();
          final playback =
              video.playVideo(false, startAt: const Duration(seconds: 12));
          await _flush();
          expect(sources, [primaryUrl, backupUrl]);
          expect(player.state.currentlyPlaying, same(original));
          held.complete();
          await playback;
          expect(requests.single.url.origin, backup.url);
          expect(requests.single.headers['X-Backup-Fixture'], 'backup-account');
          expect(requests.single.headers['X-Primary-Fixture'], isNull);
          final loaded = nativeSources.last;
          expect(loaded['headers']['X-Backup-Fixture'], 'backup-account');
          expect(loaded['headers']['X-Primary-Fixture'], isNull);
          expect(loaded['playbackCache']['origin'], backup.url);
          expect(loaded['initialPositionMs'], 12000);
          expect(
              player.state.currentlyPlaying?.playbackConnection
                  ?.isInstanceFallback,
              isTrue);
          await recorded.future.timeout(const Duration(seconds: 2));
          expect(PlaybackReliability.account(db, selected).attempts, 1);
          expect(PlaybackReliability.account(db, backup).attempts, 1);
        } else {
          (outcome == 'rate limited' ? rateLimitedSources : deniedSources)
              .add(primaryUrl);
          if (mixedFailures) transientSources.add(primaryUrls.last);
          await video.playVideo(false);
          expect(sources, primaryUrls);
          expect(requests, isEmpty);
          expect(player.state.currentlyPlaying, same(original));
          await _flush();
          expect(PlaybackReliability.account(db, selected).attempts, 0);
          expect(PlaybackReliability.account(db, backup).attempts, 0);
        }
        expect(player.state.currentQueueId, 'entry-1');
        expect((await db.getCurrentlySelectedServer()).accountId,
            selected.accountId);
      } finally {
        await video.close();
      }
    });
  }

  for (final staged in [false, true]) {
    test('Shared Watch backup detaches on consent revocation (staged: $staged)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final sourceProfile = db.profileId;
      final selected = (await db.getCurrentlySelectedServer())
          .copyWith(customHeaders: {'X-Source-Fixture': 'source-account'});
      await db.upsertServer(selected);
      final person = await db.createProfile('Backup viewer');
      final destination = db.forProfile(person.id);
      final backup = Server(
          profileId: person.id,
          url: 'https://shared-backup.example',
          customHeaders: const {'X-Backup-Fixture': 'destination-account'});
      await destination.upsertServer(backup);
      await PlaybackInstanceFallback.saveSharing(destination, true);
      await PlaybackInstanceFallback.save(
          db, PlaybackInstanceFallback.choiceId(db, backup));
      final original = _video('watch_video', heights: [360]).copyWith(
          isListed: true,
          queueEntryId: 'shared-watch-entry',
          playbackConnection: BackendPlayback(selected));
      final alternate =
          _video(original.videoId, heights: [360], serverUrl: backup.url)
              .copyWith(captions: [Caption('English', 'en', '/captions')]);
      final shared = alternate.copyWith(
          queueEntryId: original.queueEntryId,
          playbackConnection:
              BackendPlayback.instanceFallback(selected, backup));
      final backupUrl = shared.formatStreams!.single.url;
      final primaryUrl = original.formatStreams!.single.url;
      final startingVideo = staged ? original : shared;
      final requests = <http.Request>[];
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(alternate.toJson()), 200,
            headers: {'content-type': 'application/json'});
      }));
      await player.close();
      player = TestPlayerCubit(
          PlayerState.init([original])
              .copyWith(currentlyPlaying: startingVideo, isHidden: false),
          settings);
      final video = create(startingVideo);
      final held = staged ? (heldSources[backupUrl] = Completer<void>()) : null;
      try {
        if (staged) transientSources.add(primaryUrl);
        final preparing = video.playVideo(false);
        if (staged) {
          await _flush();
          expect(player.state.currentlyPlaying, same(original));
        } else {
          await preparing;
        }
        final native = nativeSources.last;
        expect(native['uri'], backupUrl);
        expect(native['playbackCache'], isNull);
        expect(native['headers']['X-Source-Fixture'], isNull);
        expect(native['headers']['X-Backup-Fixture'], 'destination-account');
        expect(
            native['headers'][gatewayContextHeader],
            GatewayRequestContext.forAccount(
                    backup.profileId, backup.accountId, backup.url)!
                .encoded);
        final loadCaptions = video.videoController!.betterPlayerDataSource!
            .subtitles!.single.contentLoader!;

        if (staged) {
          await PlaybackInstanceFallback.saveSharing(destination, false);
        } else {
          await PlaybackInstanceFallback.save(db, null);
        }
        await _flush();
        expect(video.videoController, isNull);
        await expectLater(loadCaptions(), throwsStateError);
        held?.complete();
        await preparing;
        expect(sources, [if (staged) primaryUrl, backupUrl]);
        expect(requests.map((request) => request.url.path),
            [if (staged) '/api/v1/videos/watch_video']);
        expect(player.state.mediaEvent.state, MediaState.error);
        expect(player.state.currentlyPlaying, same(startingVideo));
        expect(player.state.currentQueueId, 'shared-watch-entry');
        expect(db.profileId, sourceProfile);
        expect((await db.getCurrentlySelectedServer()).accountId,
            selected.accountId);
      } finally {
        if (held != null && !held.isCompleted) held.complete();
        await video.close();
      }
    });
  }

  test('Retry on the same video uses the newly approved companion', () async {
    mockMediaCompanionTransport();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const companion = 'https://media.example';
    const signed = '$companion/watch.mpd?sig=a%2Fb&part=1&part=2';
    const metadata = Video(videoId: 'song', dashUrl: signed, lengthSeconds: 60);
    final requests = <Uri>[];
    service.httpClient.close();
    service = Service(httpClient: MockClient((request) async {
      requests.add(request.url);
      return request.url.path == '/api/v1/videos/song'
          ? http.Response(jsonEncode(metadata.toJson()), 200,
              headers: {'content-type': 'application/json'})
          : http.Response('[]', 200,
              headers: {'content-type': 'application/json'});
    }));
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final directory =
        await Directory.systemTemp.createTemp('videre-companion-retry-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => directory.path);
    final selected = await db.getCurrentlySelectedServer();
    await fileDb.useServer(selected);
    final accountSettings =
        ServerSettingsCubit(ServerSettingsState(server: selected), app);
    final original = (await service.getVideo(metadata.videoId))
        .copyWith(queueEntryId: 'entry-1');
    await player.close();
    player = TestPlayerCubit(
        PlayerState.init([original]).copyWith(
            currentlyPlaying: original,
            position: const Duration(seconds: 12),
            isHidden: false,
            isMini: false),
        settings);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    final video = create(original);
    try {
      await video.playVideo(false);
      expect(player.playbackFailureReason,
          PlaybackFailureReason.separateMediaHost);
      expect(nativeSources, isEmpty);
      await accountSettings.setMediaCompanionOrigin(selected, companion,
          enabled: true);
      await player.retryCurrentVideo();
      expect(player.state.currentQueueId, 'entry-1');
      expect(player.playbackFailureReason, isNull);
      video.handleCommand(player.state.mediaCommand!);
      await _flush();
      expect(nativeSources.single['uri'], signed);
      expect(nativeSources.single['mediaCompanions']['origins'], [companion]);
      expect(nativeSources.single['initialPositionMs'], 12000);
      expect(requests.where((uri) => uri.path == '/api/v1/videos/song'),
          hasLength(2));
    } finally {
      await video.close();
      await accountSettings.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
      await directory.delete(recursive: true);
    }
  });

  group('Watch handoff reader', () {
    late _ReaderHost host;
    late _VideoPlayer video;

    setUp(() async {
      await player.close();
      final entry = _video('handoff', heights: [360]);
      host = _ReaderHost(
          PlayerState.init([entry])
              .copyWith(currentlyPlaying: entry, isHidden: false),
          settings);
      player = host;
      video = create(entry);
      addTearDown(() async {
        if (!video.isClosed) await video.close();
      });
    });

    test('samples once on demand and skips inactive clocks', () async {
      expect(host.reader, isNotNull);
      final read = host.reader!;
      expect(await read(), isNull);
      await video.playVideo(false);
      final native = video.videoController!.videoPlayerController!;
      var reads = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'position') return null;
        reads++;
        return 12345;
      });
      expect(await read(), const Duration(milliseconds: 12345));
      native.value = native.value.copyWith(isBuffering: true);
      expect(await read(), isNull);
      native.value =
          native.value.copyWith(isBuffering: false, isLiveStream: true);
      expect(await read(), isNull);
      native.value = native.value.copyWith(isLiveStream: false);
      video.pause();
      expect(await read(), isNull);
      expect(reads, 1);
    });

    test('reads the settled pause position after polling stops', () async {
      await video.playVideo(false);
      final native = video.videoController!.videoPlayerController!;
      native.value =
          native.value.copyWith(position: const Duration(seconds: 12));
      player.pause();
      video.handleCommand(player.state.mediaCommand!);
      await _flush();
      expect(player.state.isPlaying, isFalse);
      expect(native.value.isPlaying, isFalse);
      expect(native.value.position, const Duration(seconds: 12));

      pendingPosition = Completer<int>()..complete(12250);
      expect(await host.reader!(), const Duration(milliseconds: 12250));
      expect(player.state.isPlaying, isFalse);
      expect(native.value.isPlaying, isFalse);
      native.value = native.value.copyWith(isPlaying: true);
      expect(await host.reader!(), isNull);
    });

    test('ignores a missing native position and an active rewind', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await video.playVideo(false);
      final native = video.videoController!.videoPlayerController!;
      native.value =
          native.value.copyWith(position: const Duration(seconds: 7));
      var reads = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startReversePlayback') return true;
        if (call.method == 'position') {
          reads++;
          throw PlatformException(code: 'Unavailable');
        }
        return null;
      });
      expect(host.reader, isNotNull);
      expect(await host.reader!(), isNull);
      final hold = video.startRewindHold(rate: 2)!;
      expect(await host.reader!(), isNull);
      hold.cancel();
      expect(reads, 1);
    });

    for (final change in [
      'seek',
      'pause',
      'resume',
      'replace',
      'mode switch',
      'close'
    ]) {
      test('rejects a position returned after $change', () async {
        await video.playVideo(false);
        if (change == 'resume') {
          player.pause();
          video.handleCommand(player.state.mediaCommand!);
          await _flush();
        }
        expect(host.reader, isNotNull);
        final read = host.reader!;
        final position = pendingPosition = Completer<int>();
        final pending = read();
        expect(pendingPosition, isNull);
        switch (change) {
          case 'seek':
            final seek = pendingSeek = Completer<void>();
            final seeking = video.seek(const Duration(seconds: 3));
            expect(await read(), isNull);
            seek.complete();
            await seeking;
          case 'pause':
            video.pause();
          case 'resume':
            player.play();
            video.handleCommand(player.state.mediaCommand!);
          case 'replace':
            await video.playVideo(false);
          case 'mode switch':
            player.setAudio(true);
          case 'close':
            final closing = video.close();
            expect(host.reader, isNull);
            await closing;
        }
        position.complete(12345);
        expect(await pending, isNull);
      });
    }
  });

  test('Watch sends the Android player bounded buffering durations', () async {
    final video = await createWatch(_video('buffer', heights: [360]));
    await video.playVideo(false);
    expect(createOptions?['minBufferMs'], 25000);
    expect(createOptions?['maxBufferMs'], 50000);
    expect(createOptions?['bufferForPlaybackMs'], 3000);
    expect(createOptions?['bufferForPlaybackAfterRebufferMs'], 6000);
  });

  test('Watch startup exposes the native duration for a video with no length',
      () async {
    final entry = _video('untimed', heights: [360]).copyWith(lengthSeconds: 0);
    final video = await createWatch(entry);

    expect(player.duration, Duration.zero);
    await video.playVideo(false);
    expect(player.duration, const Duration(minutes: 1));

    await player.onProgress(const Duration(seconds: 42));
    final target =
        player.state.position + Duration(seconds: player.state.forwardStep);
    player.fastForward();
    expect(player.state.mediaCommand?.value, target);
    expect(player.state.position, target);
  });

  test('unknown native duration allows progress after a saved resume position',
      () async {
    nativeDurationMs = 0;
    final entry = _video('resume', heights: [360]).copyWith(lengthSeconds: 0);
    final video = await createWatch(entry);
    await video.playVideo(false, startAt: const Duration(seconds: 42));
    final progress = player.stream.firstWhere((state) =>
        state.mediaEvent.type == MediaEventType.progress &&
        state.mediaEvent.value == const Duration(seconds: 12));
    await video.videoController!.play();
    await progress.timeout(const Duration(seconds: 5));
    expect(player.duration, Duration.zero);
  });

  test(
      'a late native initialization after switching modes leaves Watch untimed',
      () async {
    final entry = _video('pending', heights: [360]).copyWith(lengthSeconds: 0);
    final video = await createWatch(entry);
    final pendingSource = Completer<void>();
    heldSources[entry.formatStreams!.single.url] = pendingSource;
    final start = video.playVideo(false);
    try {
      await _flush();
      expect(sources, [entry.formatStreams!.single.url]);
      player.switchAudio(true);
      player.switchAudio(false);
    } finally {
      pendingSource.complete();
      await start;
    }
    expect(player.duration, Duration.zero);
  });

  test('resolution matching ignores Auto, stream IDs, and bitrate labels', () {
    expect(videoQualityHeight('1080p60'), 1080);
    expect(videoQualityHeight('720p - 2 MB/s'), 720);
    expect(videoQualityHeight('18'), isNull);
    expect(videoQualityHeight('unknown'), isNull);
    expect(preferredVideoQualityIndex([0, null, 1080, 360, 480], 720), 4);
    expect(preferredVideoQualityIndex([1080, 480], 360), 1);
    expect(preferredVideoQualityIndex([1080, 480], 1080), 0);
    expect(preferredVideoQualityIndex([0, null], 720), isNull);
    expect(preferredVideoQualityIndex([360, 1080], 0), isNull);
  });

  test(
      'returning to Video keeps the requested track in progressive DASH fallback',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const base = 'https://instance.example';
    const dash = '$base/watch.dash';
    const nativeDash = '$dash?local=true';
    const original = AudioTrack(id: 'en.1', displayName: 'English');
    const alternate = AudioTrack(id: 'fr.1', displayName: 'French');
    FormatStream rendition(int height, AudioTrack track) => FormatStream(
        '$base/${track.id}-$height.mp4',
        '$height',
        'video/mp4',
        'medium',
        'mp4',
        'h264',
        '${height}p',
        '${height}p',
        '1920x$height',
        audioTrack: track);
    final entry = Video(
        videoId: 'watch',
        lengthSeconds: 60,
        queueEntryId: 'first',
        dashUrl: dash,
        formatStreams: [
          rendition(480, alternate),
          rendition(360, alternate),
          rendition(480, original),
          rendition(360, original),
        ]);
    await player.close();
    player = TestPlayerCubit(
        PlayerState.init([entry]).copyWith(
            currentlyPlaying: entry,
            position: const Duration(seconds: 12),
            isHidden: false,
            isMini: false),
        settings);
    await settings.setUseDash(true);
    failedSources.add(nativeDash);
    final before = create(entry);
    try {
      await before.playVideo(false, startAt: const Duration(seconds: 12));
      expect(sources, [nativeDash, '$base/en.1-360.mp4']);
      expect(player.watchAudioPreferenceFor(entry),
          (trackId: 'en.1', progressiveUrl: '$base/en.1-360.mp4'));
    } finally {
      await before.close();
    }

    final queue = player.state.currentQueueId;
    await player.onProgress(const Duration(seconds: 12));
    player.switchAudio(true);
    await player.saveWatchAudioChoice(entry, 'fr.1');
    player.switchAudio(false);
    final after = create(entry);
    addTearDown(after.close);
    await after.playVideo(false, startAt: player.state.startAt);
    expect(sources.skip(2), [nativeDash, '$base/fr.1-360.mp4']);
    expect(nativeSources.last['initialPositionMs'], 12000);
    expect(player.state.currentQueueId, queue);
    expect(settings.state.useDash, isTrue);
    final quality = after.getVideoTracks();
    await after.selectVideoTrack(quality.indexOf('480p'));
    await _flush();
    expect(sources.last, '$base/fr.1-480.mp4');
    expect(player.watchAudioPreferenceFor(entry),
        (trackId: 'fr.1', progressiveUrl: '$base/fr.1-480.mp4'));

    // A pending old Video setup does not replace the last mounted fallback
    // after a mode round trip, even if its native initialized event arrives.
    final pendingSource = Completer<void>();
    addTearDown(() {
      if (!pendingSource.isCompleted) pendingSource.complete();
    });
    heldSources['$base/fr.1-360.mp4'] = pendingSource;
    await after.selectVideoTrack(after.getVideoTracks().indexOf('360p'));
    await _flush();
    expect(sources.last, '$base/fr.1-360.mp4');
    player.switchAudio(true);
    player.switchAudio(false);
    pendingSource.complete();
    await _flush();
    expect(player.watchAudioPreferenceFor(entry),
        (trackId: 'fr.1', progressiveUrl: '$base/fr.1-480.mp4'));
  });

  test('only a classified native failure reports a separate media host',
      () async {
    final video = create(_video('first', heights: [360]));
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.exception,
        parameters: {'mediaOriginBlocked': true}));
    expect(
        player.state.mediaEvent.value,
        isA<RecordingPlaybackFailure>()
            .having((failure) => failure.reason, 'reason',
                PlaybackFailureReason.separateMediaHost)
            .having((failure) => failure.instance?.url, 'admitted instance',
                'https://instance.example'));

    video.switchVideo(_video('second', heights: [360]));
    await _flush();
    video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.exception));
    expect(sources, [
      'https://instance.example/first-360.mp4',
      'https://instance.example/second-360.mp4',
    ]);
    expect(player.state.mediaEvent.state, MediaState.error);
    expect(player.state.mediaEvent.value, isNull);
  });

  test('selecting captions lazily uses the playing backend snapshot', () async {
    final requests = <http.Request>[];
    service.httpClient.close();
    service = Service(httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response(
        '{"transcript":{"body":[{"type":"regular","startMs":0,'
        '"endMs":20000,"line":"Selected backend captions"}]}}',
        200,
        headers: {'content-type': 'application/json'},
      );
    }));
    final selector = BackendSelector('COMPANION_ID', [
      const BackendOption('2', 'Preferred'),
      const BackendOption('7', 'Playing'),
    ]);
    final preferred = selector.withSelection(
        const Server(url: 'https://instance.example'), '2');
    await db.upsertServer(preferred);
    await db.useServer(preferred);
    final playback = BackendPlayback.manual(preferred, '7');
    final video = create(_video('captioned').copyWith(
      captions: [
        Caption('English', 'en',
            'https://music.youtube.com/untrusted-caption-location'),
      ],
      backendPlayback: playback,
    ));
    try {
      await video.playVideo(false);
      await _flush();
      expect(requests, isEmpty);
      expect(video.getSubtitles(), contains('English'));
      video.selectSubtitle(video.getSubtitles().indexOf('English'));
      await _flush();
      expect(requests, hasLength(1));
      expect(requests.single.url.origin, preferred.url);
      expect(requests.single.url.path, '/api/v1/transcripts/captioned');
      expect(requests.single.headers['Cookie'], 'COMPANION_ID=7');
      expect(video.videoController!.subtitlesLines.single.texts,
          ['Selected backend captions']);
      expect(video.state.subtitleFailed, isFalse);
      expect(
          selector.selectedValue(await db.getCurrentlySelectedServer()), '2');
    } finally {
      await video.close();
    }
  });

  for (final trusted in [false, true]) {
    test('direct companion DASH preserves consent and signed URL: $trusted',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const origin = 'https://instance.example';
      const companion = 'https://media.example';
      const signed = '$companion/stream.mpd?sig=a%2Fb&part=1&part=2';
      final selected = (await db.getCurrentlySelectedServer())
          .copyWith(customHeaders: {'X-Private-Header': 'instance-only'});
      await db.upsertServer(selected);
      if (trusted) {
        mockMediaCompanionTransport();
        await db.setMediaCompanionOrigin(selected, companion, enabled: true);
      }
      await settings.setUseDash(true);
      final requests = <Uri>[];
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        requests.add(request.url);
        return http.Response('', 500);
      }));
      final video = create(
          const Video(videoId: 'video', dashUrl: signed, lengthSeconds: 60));
      addTearDown(video.close);
      await video.playVideo(false);
      await _flush();
      expect(requests, isEmpty);
      if (trusted) {
        final source = nativeSources.single;
        expect(source['uri'], signed);
        expect(source['headers'], isEmpty);
        expect(source['mediaCompanions']['origin'], origin);
        expect(source['mediaCompanions']['origins'], [companion]);
        expect(source['mediaCompanions']['gatewayContext'], isA<String>());
        expect(source['playbackCache']['origin'], origin);
        expect(source['playbackCache']['resources'].first['url'], signed);
      } else {
        expect(sources, isEmpty);
        expect(
            player.state.mediaEvent.value,
            isA<RecordingPlaybackFailure>().having((failure) => failure.reason,
                'reason', PlaybackFailureReason.separateMediaHost));
      }
    });
  }

  test(
      'protected companion accounts use the guarded loader for HLS track discovery',
      () async {
    mockMediaCompanionTransport();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final selected = (await db.getCurrentlySelectedServer()).copyWith(
        gatewayEnabled: true, customHeaders: {'X-Test-Instance': 'frontend'});
    await db.upsertServer(selected);
    await db.setMediaCompanionOrigin(selected, 'https://media.example',
        enabled: true);
    final requests = <http.Request>[];
    service.httpClient.close();
    service = Service(httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response(
          '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100000,RESOLUTION=640x360\nvariant.m3u8\n',
          200);
    }));
    final video = create(const Video(
        videoId: 'video', hlsUrl: 'https://instance.example/manifest.m3u8'));
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    expect(requests.single.url.toString(),
        'https://instance.example/manifest.m3u8?local=true');
    expect(requests.single.followRedirects, isFalse);
    expect(requests.single.headers['X-Test-Instance'], 'frontend');
    expect(video.videoController?.betterPlayerAsmsTracks.last.height, 360);
  });

  test('HLS selected audio and manifest survive Listen with DASH disabled',
      () async {
    mockMediaCompanionTransport();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setUseDash(false);
    final selected =
        (await db.getCurrentlySelectedServer()).copyWith(gatewayEnabled: true);
    await db.upsertServer(selected);
    await db.setMediaCompanionOrigin(selected, 'https://media.example',
        enabled: true);
    const hls = 'https://instance.example/manifest.m3u8';
    service.httpClient.close();
    service = Service(httpClient: MockClient((request) async {
      return http.Response(
          '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",LANGUAGE="en",DEFAULT=YES,AUTOSELECT=YES,URI="english.m3u8"\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="French",LANGUAGE="fr",DEFAULT=NO,AUTOSELECT=YES,URI="french.m3u8"\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=100000,RESOLUTION=640x360,AUDIO="audio"\n'
          'variant.m3u8\n',
          200,
          request: request);
    }));
    final video = await createWatch(
        const Video(videoId: 'video', hlsUrl: hls, lengthSeconds: 60));
    await video.playVideo(false);
    await _flush();
    expect(video.getAudioTracks(), ['English', 'French']);
    expect(video.selectedAudioTrack(), 0);
    final tv =
        TvPlayerSettingsCubit(const TvPlayerSettingsState(), video, settings);
    addTearDown(tv.close);
    expect(tv.audioTrackNames, ['English', 'French']);
    await video.selectAudioTrack(1);
    expect(video.selectedAudioTrack(), 1);
    player.switchAudio(true);
    final mounted = player.watchManifestFor(video.state.video!);
    expect(mounted?.url, '$hls?local=true');
    expect(mounted?.dash, isFalse);
    expect(mounted?.language, 'fr');
    expect(mounted?.label, 'French');
    expect(player.savedWatchAudioTrackId, 'fr');
    player.rememberWatchAudioTrack(video.state.video!, 'fr');
    player.switchAudio(false);
    nativeAudioSelections.clear();
    await video.playVideo(false, startAt: player.state.startAt);
    await _flush();
    expect(video.selectedAudioTrack(), 1);
    expect(nativeAudioSelections, isNotEmpty);
    expect(nativeAudioSelections, everyElement('French'));
  });

  for (final outcome in [
    'success',
    'missing check',
    'refused',
    'cooldown',
    'transient',
    'signed failed',
    'direct',
    'direct success',
    'direct refused',
    'other video',
    'other port',
    'watch refused'
  ]) {
    test('unsigned Companion redirect on a custom port: $outcome', () async {
      mockMediaCompanionTransport();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const companion = 'https://media.example:8443';
      const path = '/api/manifest/dash/id/ABCDEFGHIJK';
      const unsigned = '$companion/companion$path?local=true';
      const signed = '$unsigned&check=test%2Bvalue';
      final selected = (await db.getCurrentlySelectedServer())
          .copyWith(customHeaders: {'X-Test-Instance': 'frontend'});
      await db.upsertServer(selected);
      await db.setMediaCompanionOrigin(selected, companion, enabled: true);
      final requests = <http.Request>[];
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/watch') {
          if (outcome == 'watch refused') return http.Response('Denied', 403);
          final link = switch (outcome) {
            'other video' => signed.replaceAll('ABCDEFGHIJK', 'ABCDEFGHIJL'),
            'other port' => signed.replaceAll(':8443', ':9443'),
            _ => signed,
          };
          return http.Response(
              '<video id="player"><source type="application/dash+xml" src="${link.replaceAll('&', '&amp;')}"></video>',
              200);
        }
        return http.Response('', 302, headers: {'location': unsigned});
      }));
      final direct = outcome.startsWith('direct');
      final refused = outcome.endsWith('refused') && outcome != 'watch refused';
      final success = outcome.endsWith('success');
      if (refused) {
        deniedSources.add(unsigned);
      } else if (outcome == 'cooldown') {
        rateLimitedSources.add(unsigned);
      } else if (outcome == 'transient') {
        transientSources.add(unsigned);
      } else if (!success) {
        failedSources.add(unsigned);
        if (outcome == 'signed failed') failedSources.add(signed);
      }
      final video = create(Video(
          videoId: 'ABCDEFGHIJK',
          lengthSeconds: 60,
          dashUrl: direct ? unsigned : 'https://instance.example$path'));
      addTearDown(video.close);
      await video.playVideo(false);
      await _flush();
      final probe = !success &&
          !refused &&
          !const {'cooldown', 'transient'}.contains(outcome);
      final recovered = outcome == 'missing check' ||
          outcome == 'signed failed' ||
          outcome == 'direct';
      expect(requests.map((request) => request.url.path),
          [if (!direct) path, if (probe) '/watch']);
      expect(
          requests.every((r) =>
              r.url.origin == selected.url &&
              r.headers['X-Test-Instance'] == 'frontend'),
          isTrue);
      expect(sources, [unsigned, if (recovered) signed]);
      for (final item in nativeSources) {
        expect(item['headers'], isEmpty);
        expect(item['mediaCompanions']['origins'], [companion]);
      }
    });
  }

  test('signed companion handoff clears frontend headers before native setup',
      () async {
    mockMediaCompanionTransport();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const companion = 'https://media.example';
    const signed =
        '$companion/api/manifest/dash/id/video?local=true&check=a%2Fb&x=1&x=2';
    final selected = (await db.getCurrentlySelectedServer()).copyWith(
        gatewayEnabled: true, customHeaders: {'X-Test-Instance': 'frontend'});
    await db.upsertServer(selected);
    await db.setMediaCompanionOrigin(selected, companion, enabled: true);
    final requests = <http.Request>[];
    service.httpClient.close();
    service = Service(httpClient: MockClient((request) async {
      requests.add(request);
      if (request.url.path == '/watch') {
        return http.Response(
            '<video id="player"><source type="application/dash+xml" src="${signed.replaceAll('&', '&amp;')}"></video>',
            200);
      }
      return http.Response('No check ID.', 400);
    }));
    final video = create(const Video(
        videoId: 'video',
        lengthSeconds: 60,
        dashUrl: 'https://instance.example/api/manifest/dash/id/video'));
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    final source = nativeSources.single;
    expect(source['uri'], signed);
    expect(source['headers'], isEmpty);
    expect(source['mediaCompanions']['origin'], selected.url);
    expect(source['mediaCompanions']['origins'], [companion]);
    expect(source['playbackCache']['origin'], selected.url);
    expect(source['playbackCache']['resources'].first['url'], signed);
    expect(requests.map((request) => request.url.path),
        ['/api/manifest/dash/id/video', '/watch']);
    expect(
        requests.every((request) =>
            request.url.origin == selected.url &&
            request.headers['X-Test-Instance'] == 'frontend'),
        isTrue);
  });

  test('offline document URIs reach the native player without file conversion',
      () async {
    const uri = 'content://documents/tree/folder/document/video.webm';
    final video = _VideoPlayer(
        VideoPlayerState(
            offlineVideo: const DownloadedVideo(
                videoId: 'offline',
                title: 'Offline',
                lengthSeconds: 60,
                quality: '480p',
                downloadComplete: true,
                storageUri: uri),
            colors: ColorScheme.fromSeed(seedColor: Colors.blue),
            overFlowTextColor: Colors.white,
            key: GlobalKey()),
        player,
        settings);
    try {
      await video.playVideo(true);
      expect(sources, [uri]);
    } finally {
      await video.close();
    }
  });

  test('offline captions load from the saved file without network access',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('videre-offline-captions-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => directory.path);
    final requests = <http.Request>[];
    service.httpClient.close();
    service = Service(httpClient: MockClient((request) async {
      requests.add(request);
      throw StateError('Offline playback must not request subtitles');
    }));
    const downloaded = DownloadedVideo(
        videoId: 'offline-captions',
        title: 'Offline captions',
        lengthSeconds: 60,
        quality: '480p',
        downloadComplete: true,
        captionLabel: 'French',
        storageUri: 'content://documents/video.mp4');
    final video = _VideoPlayer(
        VideoPlayerState(
            offlineVideo: downloaded,
            colors: ColorScheme.fromSeed(seedColor: Colors.blue),
            overFlowTextColor: Colors.white,
            key: GlobalKey()),
        player,
        settings);
    try {
      final subtitles = File(await downloaded.subtitlePath);
      await subtitles.writeAsString(
          'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nBonjour\n\n');
      await video.playVideo(true);
      expect(video.getSubtitles(), contains('French'));
      final source = video.videoController!.betterPlayerSubtitlesSourceList
          .firstWhere((source) => source.name == 'French');
      await video.videoController!.setupSubtitleSource(source);
      expect(video.videoController!.subtitlesLines.single.texts, ['Bonjour']);
      expect(video.state.subtitleFailed, isFalse);
      expect(requests, isEmpty);

      await subtitles.delete();
      await video.videoController!.setupSubtitleSource(source);
      expect(video.state.subtitleFailed, isTrue);
      expect(sources, ['content://documents/video.mp4']);
      expect(requests, isEmpty);
    } finally {
      await video.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
      await directory.delete(recursive: true);
    }
  });

  test('offline Watch attaches, reopens, relinks and removes a local track',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final directory =
        await Directory.systemTemp.createTemp('videre-watch-subtitles-');
    addTearDown(() => directory.delete(recursive: true));
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    const documents = MethodChannel('videre/watch_local_subtitles');
    addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
    addTearDown(() => messenger.setMockMethodCallHandler(documents, null));
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => directory.path);
    const download = DownloadedVideo(
      videoId: 'watch-local-subtitles',
      title: 'Offline Watch',
      lengthSeconds: 60,
      quality: '480p',
      downloadComplete: true,
      captionLabel: 'French',
      storageUri: 'content://documents/video.mp4',
    );
    final path = await download.subtitlePath;
    await File(path)
        .writeAsString('WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nBonjour');
    final owner = {'profileId': db.profileId, 'videoId': download.videoId};
    String? attachedName;
    Uint8List? attachedBytes;
    var name = 'offline.SRT';
    var bytes = Uint8List.fromList(utf8
        .encode('\uFEFF1\r\n00:00:00,000 --> 00:00:05,000\r\nLocal caption'));
    var readable = true;
    var readableAfterSave = true;
    var saves = 0;
    messenger.setMockMethodCallHandler(documents, (call) async {
      if (['attachment', 'pick', 'read', 'remove'].contains(call.method)) {
        expect(call.arguments, owner);
      } else {
        expect(call.arguments, {'token': 'picked'});
      }
      switch (call.method) {
        case 'attachment':
          return attachedName;
        case 'pick':
          return {'token': 'picked', 'name': name, 'bytes': bytes};
        case 'save':
          saves++;
          attachedName = name;
          attachedBytes = bytes;
          readable = readableAfterSave;
          return null;
        case 'discardPick':
          return null;
        case 'read':
          if (readable) return attachedBytes;
          throw PlatformException(code: 'SUBTITLE_ACCESS');
        case 'remove':
          attachedName = null;
          attachedBytes = null;
          return null;
      }
      fail('Unexpected subtitle call: ${call.method}');
    });

    Future<_VideoPlayer> open() async {
      final video = _VideoPlayer(
          VideoPlayerState(
              offlineVideo: download,
              colors: const ColorScheme.dark(),
              overFlowTextColor: Colors.white,
              key: GlobalKey()),
          player,
          settings);
      addTearDown(() async {
        if (!video.isClosed) await video.close();
      });
      await video.playVideo(true);
      return video;
    }

    final opened = await open();
    expect(opened.canManageLocalSubtitles, isTrue);
    expect(opened.localSubtitleName, isNull);
    expect(await opened.pickLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(opened.localSubtitleName, 'offline.SRT');
    expect(
        opened.videoController!.subtitlesLines.single.texts, ['Local caption']);
    expect(opened.getSubtitles(), contains('French'));
    expect(sources, [download.storageUri]);
    await opened.close();

    final reopened = await open();
    final controller = reopened.videoController!;
    expect(reopened.localSubtitleName, 'offline.SRT');
    final tracks = controller.betterPlayerSubtitlesSourceList;
    await controller.setupSubtitleSource(tracks.first);
    expect(controller.subtitlesLines.single.texts, ['Local caption']);
    final french = tracks.firstWhere((track) => track.name == 'French');
    await controller.setupSubtitleSource(french);
    readable = false;
    await controller.setupSubtitleSource(tracks.first);
    expect(reopened.state.subtitleFailed, isTrue);
    expect(controller.subtitlesLines.single.texts, ['Bonjour']);

    name = 'invalid.srt';
    bytes = Uint8List.fromList(utf8.encode('no captions'));
    expect(await reopened.pickLocalSubtitle(),
        WatchLocalSubtitleResult.invalidFile);
    expect(reopened.localSubtitleName, 'offline.SRT');
    expect(saves, 1);

    name = 'replacement.vtt';
    bytes = Uint8List.fromList(
        utf8.encode('WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nReplacement'));
    expect(await reopened.pickLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(reopened.state.subtitleFailed, isFalse);
    expect(controller.subtitlesLines.single.texts, ['Replacement']);
    expect(await reopened.removeLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(reopened.localSubtitleName, isNull);
    expect(controller.subtitlesLines, isEmpty);

    expect(await reopened.pickLocalSubtitle(), WatchLocalSubtitleResult.done);
    final selectedLocal = controller.betterPlayerSubtitlesSource!;
    name = 'revoked.vtt';
    bytes = Uint8List.fromList(
        utf8.encode('WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nNew caption'));
    readableAfterSave = false;
    expect(await reopened.pickLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(attachedName, name);
    expect(reopened.localSubtitleName, name);
    expect(tracks, isNot(contains(selectedLocal)));
    expect(reopened.state.subtitleFailed, isTrue);
    expect(controller.betterPlayerSubtitlesSource, same(selectedLocal));
    expect(controller.subtitlesLines.single.texts, ['Replacement']);
    expect(await reopened.removeLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(attachedName, isNull);
    expect(reopened.localSubtitleName, isNull);
    expect(controller.subtitlesLines, isEmpty);
    expect(controller.betterPlayerSubtitlesSource?.type,
        BetterPlayerSubtitlesSourceType.none);
    expect(reopened.state.subtitleFailed, isFalse);
    expect(tracks, contains(french));
    await controller.setupSubtitleSource(french);
    expect(controller.subtitlesLines.single.texts, ['Bonjour']);

    final remote = BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.network,
        name: 'English',
        contentLoader: () async =>
            'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nServer caption');
    tracks.add(remote);
    await controller.setupSubtitleSource(remote);
    expect(await reopened.pickLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(reopened.state.subtitleFailed, isTrue);
    expect(await reopened.removeLocalSubtitle(), WatchLocalSubtitleResult.done);
    expect(controller.betterPlayerSubtitlesSource, same(remote));
    expect(controller.subtitlesLines.single.texts, ['Server caption']);
    expect(sources, [download.storageUri, download.storageUri]);
  });

  for (final preference in [null, 0, 144, 480, 720, 1080, 2160]) {
    test('progressive source starts at preferred quality $preference',
        () async {
      if (preference != null) await settings.setLastVideoQuality(preference);
      final video = create(_video('first'));
      try {
        await video.playVideo(false);
        final expected = switch (preference) {
          480 || 720 => 480,
          1080 || 2160 => 1080,
          _ => 360,
        };
        expect(sources.first, endsWith('first-$expected.mp4'));
        expect(video.getVideoTracks(), ['1080p', '480p', '360p']);
        expect(
            video.getVideoTracks()[video.selectedVideoTrack()], '${expected}p');
        expect(settings.state.lastVideoQuality, preference);
      } finally {
        await video.close();
      }
    });
  }

  for (final fromTv in [false, true]) {
    test('explicit choice persists to next video and restart (TV=$fromTv)',
        () async {
      var video = create(_video('first'));
      try {
        await video.playVideo(false);
        if (fromTv) {
          final tv = TvPlayerSettingsCubit(
              const TvPlayerSettingsState(), video, settings);
          await tv.changeVideoTrack('480p');
          await tv.close();
        } else {
          await video.selectVideoTrack(video.getVideoTracks().indexOf('480p'));
        }
        await _flush();
        expect(SettingsState.init().lastVideoQuality, 480);
        video.switchVideo(_video('second'));
        await _flush();
        expect(sources.last, endsWith('second-480.mp4'));
        await video.close();
        video = create(_video('reopened'));
        await video.playVideo(false);
        expect(sources.last, endsWith('reopened-480.mp4'));
      } finally {
        await video.close();
      }
    });
  }

  test('changing video source invalidates the previous SponsorBlock action',
      () async {
    await settings.setUseSponsorBlock(true);
    final content = _video('sOnqjkJTMaA').copyWith(queueEntryId: 'first');
    await player.close();
    player = TestPlayerCubit(
        PlayerState.init(null).copyWith(
            currentlyPlaying: content, videos: [content], isHidden: false),
        settings);
    final video = create(content);
    try {
      await video.playVideo(false);
      await player.setSponsorBlock(
          prepared: Future.value([
            SponsorSegment('skip', [10, 20], SponsorSegmentType.sponsor)
          ]),
          preparedTypes: [
            SponsorSegmentType.sponsor,
            SponsorSegmentType.musicOffTopic
          ]);
      await player.onProgress(const Duration(seconds: 11));
      final notice = player.sponsorSkipNotice.value!;
      expect(notice.canReplay, isTrue);
      await video.selectVideoTrack(video.getVideoTracks().indexOf('480p'));
      await _flush();
      expect(sources.last, endsWith('-480.mp4'));
      expect(player.state.currentQueueId, 'first');
      expect(player.sponsorSkipNotice.value, isNull);
      expect(player.playSponsorOnce(notice), isFalse);
    } finally {
      await video.close();
    }
  });

  test('opt-out ignores saved quality and does not replace it', () async {
    await settings.setLastVideoQuality(1080);
    await settings.setRememberVideoQuality(false);
    final video = create(_video('first'));
    try {
      await video.playVideo(false);
      expect(sources.last, endsWith('first-360.mp4'));
      await video.selectVideoTrack(video.getVideoTracks().indexOf('480p'));
      await _flush();
      expect(sources.last, endsWith('first-480.mp4'));
      expect(settings.state.lastVideoQuality, 1080);
      video.switchVideo(_video('second'));
      await _flush();
      expect(sources.last, endsWith('second-360.mp4'));
    } finally {
      await video.close();
    }
  });

  test(
      'a failed preferred source still tries alternatives without changing preference',
      () async {
    await settings.setLastVideoQuality(480);
    failedSources.add('https://instance.example/first-480.mp4');
    final video = create(_video('first'));
    try {
      await video.playVideo(false);
      await _flush();
      expect(sources.take(2), [
        'https://instance.example/first-480.mp4',
        'https://instance.example/first-360.mp4',
      ]);
      final first = nativeSources.first['playbackCache'] as Map;
      final fallback = nativeSources[1]['playbackCache'] as Map;
      expect(fallback['sessionId'], first['sessionId']);
      expect(first['resources'].first['url'], sources.first);
      expect(fallback['resources'].first['url'], sources[1]);
      expect(fallback['resources'], unorderedEquals(first['resources']));
      expect(settings.state.lastVideoQuality, 480);
    } finally {
      await video.close();
    }
  });

  test('adaptive choices from TV use actual tracks even with DASH disabled',
      () async {
    final video = create(_video('first'));
    try {
      await video.playVideo(false);
      video.videoController!.betterPlayerAsmsTracks.addAll([
        BetterPlayerAsmsTrack.defaultTrack(),
        BetterPlayerAsmsTrack('480', 854, 480, 1000000, 30, '', ''),
        BetterPlayerAsmsTrack('1080', 1920, 1080, 4000000, 30, '', ''),
      ]);
      final tv =
          TvPlayerSettingsCubit(const TvPlayerSettingsState(), video, settings);
      await tv.changeVideoTrack('480p');
      expect(trackHeights.last, 480);
      expect(SettingsState.init().lastVideoQuality, 480);
      await tv.changeVideoTrack('0p');
      expect(trackHeights.last, 0);
      expect(SettingsState.init().lastVideoQuality, 0);
      await tv.close();
    } finally {
      await video.close();
    }
  });

  for (final legacyPreference in [null, 'false']) {
    test(
        'official manifests are skipped with legacy use-proxy=$legacyPreference',
        () async {
      if (legacyPreference != null) {
        await db.saveSetting(SettingsValue('use-proxy', legacyPreference));
      }
      await settings.setUseDash(true);
      final requests = <Uri>[];
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        requests.add(request.url);
        return http.Response('<MPD/>', 200);
      }));
      final video = create(_video('private', heights: [360]).copyWith(
        hlsUrl:
            'https://manifest.youtube.com/api/manifest/hls_playlist/id/private',
        dashUrl:
            'https://manifest.googlevideo.com/api/manifest/dash/id/private',
      ));
      try {
        await video.playVideo(false);
        await _flush();
        expect(sources, ['https://instance.example/private-360.mp4']);
        expect(requests, isEmpty,
            reason: 'Official manifests must be rejected before probing them');
        expect(video.selectedVideoTrack(), 0);
      } finally {
        await video.close();
      }
    });
  }

  test('adaptive startup applies saved cap before manifest tracks arrive',
      () async {
    await settings.setLastVideoQuality(720);
    final video = create(_video('first').copyWith(
        hlsUrl: 'https://instance.example/first.m3u8', liveNow: true));
    try {
      await video.playVideo(false);
      await _flush();
      expect(sources.first, 'https://instance.example/first.m3u8?local=true');
      expect(trackHeights.last, 720);
      // Track discovery can finish after native initialization. The selected
      // row should reflect the closest available resolution to the saved cap.
      video.videoController!.betterPlayerAsmsTracks.addAll([
        BetterPlayerAsmsTrack('1080', 1920, 1080, 4000000, 30, '', ''),
        BetterPlayerAsmsTrack('360', 640, 360, 500000, 30, '', ''),
        BetterPlayerAsmsTrack('480', 854, 480, 1000000, 30, '', ''),
      ]);
      expect(video.selectedVideoTrack(), 2);
      expect(settings.state.lastVideoQuality, 720);

      await settings.setRememberVideoQuality(false);
      video.switchVideo(_video('second').copyWith(
          hlsUrl: 'https://instance.example/second.m3u8', liveNow: true));
      await _flush();
      expect(sources.last, 'https://instance.example/second.m3u8?local=true');
      expect(trackHeights.last, 0);
      expect(settings.state.lastVideoQuality, 720);
    } finally {
      await video.close();
    }
  });

  group('instance-provided DASH for Android public videos', () {
    const origin = 'https://instance.example';
    const dash = '$origin/api/manifest/dash/id/watchtest01';
    const hls = '$origin/api/manifest/hls_playlist/id/watchtest01';
    const mpd = '<MPD type="static" mediaPresentationDuration="PT60S">'
        '<Period><AdaptationSet mimeType="audio/mp4">'
        '<Representation id="server-audio" bandwidth="128000">'
        '<BaseURL>/instance-selected-audio.m4a</BaseURL>'
        '</Representation></AdaptationSet></Period></MPD>';
    late List<Uri> requests;

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await settings.setUseDash(true);
      requests = [];
    });

    Future<_VideoPlayer> open({
      bool live = false,
      bool upcoming = false,
      bool listed = true,
      int manifestStatus = 200,
      String manifest = mpd,
      List<AudioTrack> audioTracks = const [],
      List<AdaptiveFormat>? formats,
      bool advertiseHls = true,
    }) async {
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        requests.add(request.url);
        return http.Response(
            manifestStatus == 200 ? manifest : '', manifestStatus,
            request: request);
      }));
      final video = _video('watchtest01', heights: [360]);
      final entry = video.copyWith(
        dashUrl: dash,
        hlsUrl: advertiseHls ? hls : null,
        adaptiveFormats: formats,
        playbackConnection:
            BackendPlayback(await db.getCurrentlySelectedServer()),
        formatStreams: [
          ...video.formatStreams!,
          for (final track in audioTracks)
            FormatStream('$origin/${track.id}.mp4', '18', 'video/mp4', 'medium',
                'mp4', 'h264', '360p', '360p', '640x360',
                audioTrack: track),
        ],
        isListed: listed,
        isUpcoming: upcoming,
        liveNow: live,
      );
      final cubit = await createWatch(entry);
      await cubit.playVideo(false);
      await _flush();
      return cubit;
    }

    const audio = '$origin/videoplayback?itag=140&sig=a%2Fb&part=1&part=2';
    const picture = '$origin/videoplayback?itag=134';
    List<AdaptiveFormat> tracks() => [
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ];

    test('same-instance VOD uses supplied indexes before requesting an MPD',
        () async {
      await settings.setLastVideoQuality(360);
      final cubit = await open(formats: tracks());
      expect(requests, isEmpty);
      expect(sources, ['$dash?local=true']);
      expect(initialDashHeights, [360]);
      final source = cubit.videoController!.betterPlayerDataSource!;
      expect(source.inlineDashManifest, contains(picture));
      expect(
          source.inlineDashManifest, contains(audio.replaceAll('&', '&amp;')));
      expect(source.inlineDashManifest, contains('indexRange="500-999"'));
      expect(source.useAsmsAudioTracks, isFalse);
    });

    for (final kind in [
      'unusable range',
      'partial video ladder',
      'external audio',
      'account path',
      'labeled track',
      'labeled combined'
    ]) {
      test('retains instance MPD for $kind', () async {
        final formats = tracks();
        const track = AudioTrack(id: 'fr.1', displayName: 'French');
        switch (kind) {
          case 'unusable range':
            formats.last.index = '800-999';
          case 'partial video ladder':
            formats.add(
                adaptive('$origin/videoplayback?itag=137', '137', height: 1080)
                  ..index = null);
          case 'external audio':
            formats.last.url = 'https://other.example/videoplayback';
          case 'account path':
            formats.last.url = '$origin/api/v1/auth/preferences';
          case 'labeled track':
            formats.last.audioTrack = track;
        }
        final cubit = await open(
            formats: formats,
            audioTracks: kind == 'labeled combined' ? [track] : []);
        expect(requests, [Uri.parse('$dash?local=true')]);
        expect(sources, ['$dash?local=true']);
        expect(
            cubit.videoController!.betterPlayerDataSource!.inlineDashManifest,
            mpd);
      });
    }

    test('a native refusal suppresses requests for another source', () async {
      deniedSources.add('$dash?local=true');
      await open(formats: tracks());
      expect(nativeSources.single['inlineDashManifest'], contains(picture));
      expect(sources, ['$dash?local=true']);
      expect(requests, isEmpty);
    });

    test('an unusable indexed source retains the ordinary MPD fallback',
        () async {
      failedSources.add('$dash?local=true');
      await open(formats: tracks());
      expect(requests, [Uri.parse('$dash?local=true')]);
      expect(
          sources, ['$dash?local=true', '$dash?local=true', '$hls?local=true']);
      expect(nativeSources.first['inlineDashManifest'], contains(picture));
      expect(nativeSources[1]['inlineDashManifest'], mpd);
    });

    test('tries the instance MPD and preserves its advertised audio', () async {
      final cubit = await open();
      expect(requests, [Uri.parse('$dash?local=true')]);
      expect(sources, ['$dash?local=true']);
      expect(cubit.videoController!.betterPlayerDataSource!.inlineDashManifest,
          mpd);
    });

    for (final preference in ['fr.1', watchOriginalAudioPreference]) {
      test('unlisted Watch audio can clear the saved $preference preference',
          () async {
        await db.saveSettings([
          SettingsValue(watchAudioTrackSetting, preference),
          SettingsValue(watchAudioTrackLabelSetting, 'French'),
        ]);
        await settings.setUseDash(false);
        final video = await open(advertiseHls: false);
        final occurrence = video.state.video!;
        final target = AudioLanguageTarget.capture(player, video)!;
        final mounted = video.videoController!.betterPlayerDataSource;
        final url = sources.single;
        expect(video.getAudioTracks(), isEmpty);
        expect(video.selectedAudioTrack(), -1);
        expect(player.savedWatchAudioTrackId, preference);
        expect(video.canResetUnlistedWatchAudioPreference, isTrue);
        expect(target.preferredDefault, isFalse);
        expect(
            await video.chooseWatchAudioTrack(null, original: true), isFalse);
        expect(player.savedWatchAudioTrackId, preference);
        expect(await target.action(null)(), isTrue);
        expect(player.savedWatchAudioTrackId, isNull);
        expect(player.savedWatchAudioLabel, isEmpty);
        expect(target.preferredDefault, isTrue);
        expect(video.selectedAudioTrack(), -1);
        expect(video.videoController!.betterPlayerDataSource, same(mounted));
        expect(sources, [url]);
        expect(nativeAudioSelections, isEmpty);
        expect(player.watchAudioPreferenceFor(occurrence),
            (trackId: null, progressiveUrl: url));
      });
    }

    test('unlisted Watch audio cannot clear a preference from a retired mode',
        () async {
      await db.saveSetting(SettingsValue(watchAudioTrackSetting, 'fr.1'));
      await settings.setUseDash(false);
      final video = await open(advertiseHls: false);
      final target = AudioLanguageTarget.capture(player, video)!;
      final action = target.action(null);
      expect(video.canResetUnlistedWatchAudioPreference, isTrue);
      player.switchAudio(true);
      expect(action(), isNull);
      expect(await video.chooseWatchAudioTrack(null), isFalse);
      expect(player.savedWatchAudioTrackId, 'fr.1');
      expect(nativeAudioSelections, isEmpty);
    });

    test(
        'discovers a published three-language manifest without interrupting '
        'progressive playback and rolls back a failed exact choice', () async {
      await settings.setUseDash(false);
      const advertisedManifest = '<MPD type="static"><Period>'
          '<AdaptationSet id="2" contentType="audio" lang="en">'
          '<Label>English dubbed</Label><Role value="dub"/></AdaptationSet>'
          '<AdaptationSet id="3" contentType="audio" lang="fr">'
          '<Label>French original Stable Volume</Label>'
          '<Role value="original"/></AdaptationSet>'
          '<AdaptationSet id="4" contentType="audio" lang="fr">'
          '<Label>French original</Label><Role value="original"/>'
          '<Role value="main"/></AdaptationSet></Period></MPD>';
      final video = await open(
          formats: tracks(), advertiseHls: false, manifest: advertisedManifest);
      final progressive = sources.single;
      expect(progressive, endsWith('-360.mp4'));
      expect(requests, isEmpty);
      expect(video.getAudioTracks(), isEmpty);

      // The advertised MPD can be read even when the adaptive media fails.
      failedSources.add('$dash?local=true');
      expect(await video.checkOtherAudioTracks(), isTrue);
      expect(requests, [Uri.parse('$dash?local=true')]);
      expect(sources, [progressive]);
      expect(video.getAudioTracks(), [
        'English dubbed',
        'French original Stable Volume',
        'French original',
      ]);
      expect(video.selectedAudioTrack(), -1);
      expect(player.savedWatchAudioTrackId, isNull);

      expect(await video.chooseWatchAudioTrack(1), isFalse);
      await _flush();
      expect(sources, [progressive, '$dash?local=true', progressive]);
      expect(video.getAudioTracks(), hasLength(3));
      expect(video.selectedAudioTrack(), -1);
      expect(player.savedWatchAudioTrackId, isNull);
      expect(player.state.mediaEvent.state, isNot(MediaState.error));

      failedSources.remove('$dash?local=true');
      expect(await video.chooseWatchAudioTrack(1), isTrue);
      await _flush();
      expect(sources.last, '$dash?local=true');
      expect(video.selectedAudioTrack(), 1);
      expect(nativeAudioSelections.last, 'French original Stable Volume');
      expect(player.savedWatchAudioTrackId, 'fr.original.stable-volume');
      expect(requests, [Uri.parse('$dash?local=true')]);
    });
    test(
        'Listen follows a late Watch audio confirmation without delaying playback',
        () async {
      confirmAudio = Completer<bool>();
      final video = await open(
          advertiseHls: false,
          manifest: '<MPD type="static"><Period>'
              '<AdaptationSet id="2" contentType="audio" lang="en">'
              '<Label>English dubbed</Label><Role value="dub"/></AdaptationSet>'
              '<AdaptationSet id="3" contentType="audio" lang="fr">'
              '<Label>French</Label><Role value="main"/></AdaptationSet>'
              '</Period></MPD>');
      final source = video.state.video!;
      expect(nativeAudioSelections, ['French']);
      expect(player.watchManifestFor(source)?.language, isNull);
      final updates = <String>[];
      final listener = video.videoController!.controllerEventStream
          .listen((event) => updates.add(event.name));
      addTearDown(listener.cancel);
      confirmAudio!.complete(true);
      await _flush();
      expect(video.selectedAudioTrack(), 1);
      player.switchAudio(true);
      expect(player.watchManifestFor(source)?.language, 'fr');
      expect(player.savedWatchAudioTrackId, isNull);
      expect(updates, contains('changeAudioTrack'));
    });

    for (final choice in ['automatic', 'confirmed', 'refused']) {
      test('Watch ignores obsolete native audio reads ($choice)', () async {
        final pending = readAudio = Completer<Map<String, Object?>>();
        final video = await open(
            advertiseHls: false,
            manifest: '<MPD type="static"><Period>'
                '<AdaptationSet id="2" contentType="audio" lang="en">'
                '<Label>English</Label><Role value="main"/></AdaptationSet>'
                '<AdaptationSet id="3" contentType="audio" lang="fr">'
                '<Label>French</Label><Role value="main"/></AdaptationSet>'
                '</Period></MPD>');
        expect(nativeAudioSelections, isEmpty);
        final automatic = choice == 'automatic';
        if (!automatic) {
          readAudio = null;
          nativeAutomaticAudio = {'adaptationSetId': '2', 'index': 0};
          final accepted = choice == 'confirmed';
          confirmAudio = Completer<bool>()..complete(accepted);
          expect(await video.chooseWatchAudioTrack(accepted ? 0 : 1), accepted);
        }
        pending.complete({'adaptationSetId': '3', 'index': 1});
        await _flush();
        expect(video.selectedAudioTrack(), automatic ? 1 : 0);
        expect(player.watchManifestFor(video.state.video!)?.language,
            automatic ? 'fr' : 'en');
      });
    }

    test(
        'multiple main original variants stay automatic until explicitly chosen',
        () async {
      nativeAutomaticAudio = {'adaptationSetId': '3', 'index': 1};
      final video = await open(
          advertiseHls: false,
          manifest: '<MPD type="static"><Period>'
              '<AdaptationSet id="2" contentType="audio" lang="en">'
              '<Label>English dubbed</Label><Role value="alternate"/>'
              '<Role value="dub"/></AdaptationSet>'
              '<AdaptationSet id="3" contentType="audio" lang="fr">'
              '<Label>French original Stable Volume</Label>'
              '<Role value="original"/><Role value="main"/></AdaptationSet>'
              '<AdaptationSet id="4" contentType="audio" lang="fr">'
              '<Label>French original</Label><Role value="original"/>'
              '<Role value="main"/></AdaptationSet></Period></MPD>');
      await _flush();
      final target = AudioLanguageTarget.capture(player, video)!;
      expect(video.defaultWatchAudioTrackIndex, isNull);
      expect(video.selectedAudioTrack(), 1);
      expect(target.preferredDefault, isTrue);
      expect(
          target.labelAt(target.defaultIndex), 'French original Stable Volume');
      expect(nativeAudioSelections, isEmpty);
      expect(player.savedWatchAudioTrackId, isNull);

      expect(await video.chooseWatchAudioTrack(0), isTrue);
      expect(video.selectedAudioTrack(), 0);
      expect(player.savedWatchAudioTrackId, 'en.dubbed');
      expect(target.defaultIndex, isNull);
      expect(await video.chooseWatchAudioTrack(null, original: true), isTrue);
      expect(video.selectedAudioTrack(), 2);
      expect(player.watchAudioPreferenceIsOriginal, isTrue);

      nativeAudioSelections.clear();
      expect(await video.chooseWatchAudioTrack(null), isTrue);
      expect(nativeAudioSelections, [null]);
      expect(video.selectedAudioTrack(), 1);
      expect(target.preferredDefault, isTrue);
      expect(
          target.labelAt(target.defaultIndex), 'French original Stable Volume');
      expect(player.savedWatchAudioTrackId, isNull);

      nativeAudioSelections.clear();
      await video.playVideo(false);
      await _flush();
      expect(nativeAudioSelections, isEmpty);
      expect(video.selectedAudioTrack(), 1);
      expect(player.savedWatchAudioTrackId, isNull);
    });
    test('nested original and dubbed labels select the declared default',
        () async {
      final video = await open(
          advertiseHls: false,
          manifest: '<MPD type="static"><Period>'
              '<AdaptationSet id="2" contentType="audio" lang="en">'
              '<Label>English dubbed</Label><Role value="dub"/></AdaptationSet>'
              '<AdaptationSet id="3" contentType="audio" lang="fr">'
              '<Label>French original Stable Volume</Label><Role value="original"/></AdaptationSet>'
              '<AdaptationSet id="4" contentType="audio" lang="fr">'
              '<Label>French original</Label><Role value="original"/>'
              '<Role value="main"/></AdaptationSet></Period></MPD>');
      await _flush();
      expect(video.getAudioTracks(), hasLength(3));
      expect(video.getAudioTracks().toSet(), hasLength(3));
      expect(video.selectedAudioTrack(), 2);
      expect(player.savedWatchAudioTrackId, isNull);
      expect(await video.chooseWatchAudioTrack(1), isTrue);
      expect(video.selectedAudioTrack(), 1);
      expect(await video.chooseWatchAudioTrack(null, original: true), isTrue);
      expect(video.selectedAudioTrack(), 2);
      expect(player.watchAudioPreferenceIsOriginal, isTrue);
      expect(await video.chooseWatchAudioTrack(null), isTrue);
      expect(player.savedWatchAudioTrackId, isNull);
      final occurrence = video.state.video!;
      final manifest = player.watchManifestFor(occurrence)!;
      player.switchAudio(true);
      await player.saveWatchAudioChoice(occurrence, 'fr.original.stable-volume',
          label: 'French original Stable Volume');
      player.rememberListenManifestAudio(occurrence, (
        url: manifest.url,
        dash: true,
        inlineDashManifest: manifest.inlineDashManifest,
        generated: false,
        language: 'fr',
        label: 'French original Stable Volume',
        trackId: 'fr.original.stable-volume'
      ));
      player.switchAudio(false);
      await video.playVideo(false, startAt: player.state.startAt);
      await _flush();
      expect(video.selectedAudioTrack(), 1);
    });

    test('explicit Watch and TV audio choices carry into Listen', () async {
      final video = await open(
        manifest: '<MPD type="static"><Period>'
            '<AdaptationSet contentType="audio" lang="en" label="English"/>'
            '<AdaptationSet contentType="audio" lang="fr" label="French"/>'
            '<AdaptationSet contentType="audio" lang="fr" label="Commentary"/>'
            '<AdaptationSet contentType="audio" lang="it"/>'
            '</Period></MPD>',
        audioTracks: const [
          AudioTrack(id: 'en.1', displayName: 'English', audioIsDefault: true),
          AudioTrack(id: 'fr.1', displayName: 'French'),
        ],
      );
      final tv =
          TvPlayerSettingsCubit(const TvPlayerSettingsState(), video, settings);
      addTearDown(tv.close);
      expect(tv.audioTrackNames, ['English', 'French', 'Commentary', 'it']);
      expect(player.savedWatchAudioTrackId, isNull);

      await video.selectAudioTrack(1);
      expect(player.savedWatchAudioTrackId, 'fr.1');
      // The provider does not identify the separate French commentary track.
      await tv.changeChangeAudioTrack(2);
      expect(player.savedWatchAudioTrackId, 'fr.1');
      await tv.changeChangeAudioTrack(3);
      player.switchAudio(true);
      expect(player.watchAudioPreferenceFor(video.state.video!)?.trackId, 'it');
    });

    test(
        'manifest-only DASH restores explicit Spanish when returning from Listen',
        () async {
      final video = await open(
          advertiseHls: false,
          manifest: '<MPD type="static"><Period>'
              '<AdaptationSet contentType="audio" lang="en" label="English"><Role value="main"/></AdaptationSet>'
              '<AdaptationSet contentType="audio" lang="es" label="Spanish"/>'
              '</Period></MPD>');
      expect(video.selectedAudioTrack(), 0);
      await video.selectAudioTrack(1);
      expect(player.savedWatchAudioTrackId, 'es');
      expect(player.savedWatchAudioLabel, 'Spanish');
      player.switchAudio(true);
      expect(player.watchAudioPreferenceFor(video.state.video!)?.trackId, 'es');
      player.rememberWatchAudioTrack(video.state.video!, 'es');
      player.switchAudio(false);
      nativeAudioSelections.clear();
      await video.playVideo(false, startAt: player.state.startAt);
      await _flush();
      expect(video.selectedAudioTrack(), 1);
      expect(nativeAudioSelections, isNotEmpty);
      expect(nativeAudioSelections, everyElement('Spanish'));
    });

    test(
        'unmapped explicit manifest variant wins over older saved choice on return',
        () async {
      final video = await open(
          advertiseHls: false,
          manifest: '<MPD type="static"><Period>'
              '<AdaptationSet contentType="audio" lang="en" label="English"/>'
              '<AdaptationSet contentType="audio" lang="fr" label="French"/>'
              '<AdaptationSet contentType="audio" lang="fr" label="Commentary"/>'
              '</Period></MPD>',
          audioTracks: const [
            AudioTrack(
                id: 'en.1', displayName: 'English', audioIsDefault: true),
            AudioTrack(id: 'fr.1', displayName: 'French'),
          ]);
      await video.selectAudioTrack(1);
      expect(player.savedWatchAudioTrackId, 'fr.1');
      await video.selectAudioTrack(2);
      expect(player.savedWatchAudioTrackId, 'fr.1');
      player.switchAudio(true);
      expect(
          player.watchAudioPreferenceFor(video.state.video!)?.trackId, isNull);
      expect(player.watchManifestFor(video.state.video!)?.label, 'Commentary');
      player.rememberWatchAudioTrack(video.state.video!, null);
      player.switchAudio(false);
      nativeAudioSelections.clear();
      await video.playVideo(false, startAt: player.state.startAt);
      await _flush();
      expect(video.selectedAudioTrack(), 2);
      expect(nativeAudioSelections, isNotEmpty);
      expect(nativeAudioSelections, everyElement('Commentary'));
      expect(player.savedWatchAudioTrackId, 'fr.1');
    });

    test('a missing DASH manifest falls through to HLS then progressive',
        () async {
      failedSources.add('$hls?local=true');
      await open(manifestStatus: 404);
      expect(requests, [Uri.parse('$dash?local=true')]);
      expect(sources, ['$hls?local=true', '$origin/watchtest01-360.mp4']);
    });

    for (final kind in ['live', 'upcoming', 'unlisted', 'DASH disabled']) {
      test('retains HLS priority for $kind', () async {
        if (kind == 'DASH disabled') await settings.setUseDash(false);
        await open(
          live: kind == 'live',
          upcoming: kind == 'upcoming',
          listed: kind != 'unlisted',
          formats: tracks(),
        );
        expect(sources, ['$hls?local=true']);
        expect(requests, isEmpty);
      });
    }
  });

  test('DASH startup and progressive fallback both honor remembered quality',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setUseDash(true);
    await settings.setLastVideoQuality(480);
    final video = create(_video('first')
        .copyWith(dashUrl: 'https://instance.example/first.dash'));
    try {
      await video.playVideo(false);
      await _flush();
      expect(sources.first, 'https://instance.example/first.dash?local=true');
      expect(initialDashHeights, [480]);
      expect(trackHeights, isEmpty,
          reason: 'The cap must accompany native preparation');
      failedSources.add('https://instance.example/second.dash?local=true');
      video.switchVideo(_video('second')
          .copyWith(dashUrl: 'https://instance.example/second.dash'));
      await _flush();
      expect(sources.last, endsWith('second-480.mp4'));
      expect(initialDashHeights, [480, 480, null]);
      expect(settings.state.lastVideoQuality, 480);
    } finally {
      await video.close();
    }
  });

  test('DASH prepares with Auto on a reused player when quality is disabled',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setUseDash(true);
    await settings.setLastVideoQuality(480);
    final video = create(_video('first')
        .copyWith(dashUrl: 'https://instance.example/first.dash'));
    addTearDown(video.close);

    await video.playVideo(false);
    final controller = video.videoController;
    expect(controller?.betterPlayerAsmsTrack?.height, 480);
    await settings.setRememberVideoQuality(false);
    video.switchVideo(_video('second')
        .copyWith(dashUrl: 'https://instance.example/second.dash'));
    await _flush();

    expect(video.videoController, same(controller));
    expect(initialDashHeights, [480, 0]);
    expect(controller?.betterPlayerAsmsTrack?.height, 0);
    expect(trackHeights, isEmpty);
    expect(settings.state.lastVideoQuality, 480);
  });

  group('Android playback startup', () {
    const nerdVpn = 'https://invidious.nerdvpn.de';
    const dashPath = '/api/manifest/dash/id/startup';
    const dashQuery = '$dashPath?local=true';
    late List<Uri> manifestRequests;

    setUp(() async {
      final platform = debugDefaultTargetPlatformOverride;
      final tv = app_main.isTv;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      app_main.isTv = false;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = platform;
        app_main.isTv = tv;
      });
      await db.deleteSetting(useDashSettingName);
      settings.emit(SettingsState.init());

      manifestRequests = [];
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        manifestRequests.add(request.url);
        return http.Response('<MPD type="static"/>', 200, request: request);
      }));
    });

    Future<_VideoPlayer> createStartupVideo({
      String serverUrl = nerdVpn,
      bool liveNow = false,
      List<int> heights = const [480, 360],
      List<AdaptiveFormat>? adaptiveFormats,
    }) async {
      final server = Server(url: serverUrl);
      await db.upsertServer(server);
      await db.useServer(server);
      return create(_video('startup', heights: heights, serverUrl: serverUrl)
          .copyWith(
              dashUrl: '$serverUrl$dashPath',
              liveNow: liveNow,
              adaptiveFormats: adaptiveFormats));
    }

    List<AdaptiveFormat> adaptiveFormats({bool foreignAudio = false}) => [
          adaptive('$nerdVpn/videoplayback?itag=134', '134', height: 360),
          adaptive('https://rr1.googlevideo.com/videoplayback?itag=136', '136',
              height: 720),
          adaptive(
              foreignAudio
                  ? 'https://unrelated.example/audio'
                  : '$nerdVpn/videoplayback?itag=140',
              '140'),
          adaptive('https://unrelated.example/video', '137', height: 1080),
        ];

    group('selected companion DASH', () {
      const origin = 'https://instance.example';
      const approved = 'https://media.example';
      const unapproved = 'https://unapproved.example';
      const audio = '$approved/videoplayback?sig=a%2Fb&part=1&part=2';
      const picture =
          '$approved/companion/videoplayback?sig=x%2By&part=2&part=1';
      const signedManifest = '$approved/manifest.mpd?sig=a%2Fb&part=1&part=2';
      late List<http.Request> probes;
      late Server selected;

      setUp(() async {
        mockMediaCompanionTransport();
        selected = (await db.getCurrentlySelectedServer())
            .copyWith(customHeaders: {'X-Test-Instance': 'frontend-only'});
        await db.upsertServer(selected);
        probes = [];
      });

      Future<_VideoPlayer> open(List<AdaptiveFormat> formats,
          {required bool grant, bool redirectToApproved = false}) async {
        if (grant) {
          await db.setMediaCompanionOrigin(selected, approved, enabled: true);
        }
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          probes.add(request);
          return http.Response('', 302, request: request, headers: {
            'location': redirectToApproved && probes.length == 1
                ? signedManifest
                : '$unapproved/manifest.mpd',
          });
        }));
        final video = create(Video(
            videoId: 'startup',
            lengthSeconds: 60,
            dashUrl: '$origin$dashPath',
            adaptiveFormats: formats));
        addTearDown(video.close);
        await video.playVideo(false);
        await _flush();
        expect(probes.map((request) => request.url.toString()),
            ['$origin$dashQuery']);
        expect(probes.single.followRedirects, isFalse);
        expect(probes.single.headers['X-Test-Instance'], 'frontend-only');
        return video;
      }

      test('uses the approved redirect from the first frontend request',
          () async {
        await open([], grant: true, redirectToApproved: true);
        final source = nativeSources.single;
        expect(source['uri'], signedManifest);
        expect(source['headers'], isEmpty);
        expect(source['mediaCompanions']['origin'], origin);
        expect(source['mediaCompanions']['origins'], [approved]);
        expect(source['playbackCache']['origin'], origin);
      });

      test('quality lists native renditions from the approved redirect',
          () async {
        nativeDashHeights = [360, 720, 360];
        final video = await open([], grant: true, redirectToApproved: true);
        final sourceKey = nativeSources.single['key'] as String;
        expect(video.getVideoTracks(), isEmpty);
        expect(video.canPrepareDashQuality, isTrue);
        expect(await video.prepareVideoTracks(), isTrue);
        expect(video.getVideoTracks(), ['0p', '720p', '360p']);
        expect(video.selectedVideoTrack(), 0);

        await video.selectVideoTrack(2);
        final tv = TvPlayerSettingsCubit(
            const TvPlayerSettingsState(), video, settings);
        addTearDown(tv.close);
        await tv.changeVideoTrack('720p');
        expect(video.selectedVideoTrack(), 1);
        await tv.changeVideoTrack('0p');
        expect(video.selectedVideoTrack(), 0);
        expect(nativeDashSelections, [
          (key: sourceKey, height: 360),
          (key: sourceKey, height: 720),
          (key: sourceKey, height: 0),
        ]);
        expect(probes, hasLength(1));
        expect(sources, [signedManifest]);
      });

      test('late DASH quality results cannot replace a new source list',
          () async {
        final video = await open([], grant: true, redirectToApproved: true);
        final query = Completer<List<int>>();
        pendingDashHeights = query;
        final preparing = video.prepareVideoTracks();
        await _flush();
        video.switchVideo(_video('new', heights: [480, 360]));
        await _flush();
        query.complete([1080, 720]);
        expect(await preparing, isFalse);
        expect(video.getVideoTracks(), ['480p', '360p']);
        expect(nativeDashSelections, isEmpty);
      });

      test('Pause preserves a terminal Watch failure before native setup',
          () async {
        final video = await open([], grant: false);
        final failure = player.state.mediaEvent;
        expect(failure.state, MediaState.error);
        expect(video.videoController, isNotNull);
        expect(video.videoController!.videoPlayerController, isNull);

        video.handleCommand(MediaCommand(MediaCommandType.pause));
        await _flush();

        expect(player.state.mediaEvent, same(failure));
        expect(nativeSources, isEmpty);
      });

      test('Pause reaches the initialized Watch controller', () async {
        final video = await open([], grant: true, redirectToApproved: true);
        final events = <BetterPlayerEventType>[];
        video.videoController!.addEventsListener((event) {
          events.add(event.betterPlayerEventType);
        });

        video.handleCommand(MediaCommand(MediaCommandType.pause));
        await _flush();

        expect(events, contains(BetterPlayerEventType.pause));
      });

      for (final host in [origin, '$approved:8443/companion']) {
        test(
            'indexed-only Watch uses an inline MPD without fetching a synthetic URL from $host',
            () async {
          if (host != origin) {
            await db.setMediaCompanionOrigin(selected, '$approved:8443',
                enabled: true);
          }
          final video = create(Video(
              videoId: 'ABCDEFGHIJK',
              lengthSeconds: 60,
              isListed: true,
              adaptiveFormats: [
                adaptive('$host/videoplayback?itag=134', '134', height: 360),
                adaptive('$host/videoplayback?itag=140', '140'),
              ]));
          addTearDown(video.close);
          await video.playVideo(false);
          await _flush();
          expect(manifestRequests, isEmpty);
          final source = nativeSources.single;
          final manifest = source['inlineDashManifest'];
          expect(manifest, contains('$host/videoplayback?itag=134'));
          expect(manifest, contains('$host/videoplayback?itag=140'));
          expect(video.canCheckOtherAudioTracks, isFalse);
          if (host != origin) {
            expect(source['mediaCompanions']['origins'], ['$approved:8443']);
          }
        });
      }

      test(
          'indexed-only Watch rejects restricted, incomplete or ambiguous media',
          () {
        final v = adaptive(picture, '134', height: 360);
        final a = adaptive(audio, '140');
        final entry = Video(
            videoId: 'ABCDEFGHIJK',
            isListed: true,
            lengthSeconds: 60,
            adaptiveFormats: [v, a]);
        final granted = selected.copyWith(mediaCompanionOrigins: [approved]);
        expect(fallbackWatchDashManifest(entry, granted), isNotNull);
        var blocked = false;
        expect(
            fallbackWatchDashManifest(entry, selected,
                onBlockedMediaOrigin: () => blocked = true),
            isNull);
        expect(blocked, isTrue);
        for (final invalid in [
          entry.copyWith(isListed: false),
          entry.copyWith(isListed: null),
          entry.copyWith(liveNow: true),
          entry.copyWith(isUpcoming: true),
          entry.copyWith(paid: true),
          entry.copyWith(lengthSeconds: 0),
          entry.copyWith(dashUrl: '$unapproved/dash.mpd'),
          entry.copyWith(hlsUrl: '$origin/live.m3u8'),
          entry.copyWith(formatStreams: _video('startup').formatStreams),
          entry.copyWith(adaptiveFormats: [v]),
          entry.copyWith(adaptiveFormats: [a]),
          entry.copyWith(
              adaptiveFormats: [v, adaptive(audio, '140')..index = '550-999']),
          entry.copyWith(adaptiveFormats: [
            v,
            adaptive('$approved/api/v1/auth/videoplayback', '140')
          ]),
          entry.copyWith(adaptiveFormats: [
            v,
            adaptive('$approved:8443/videoplayback', '140')
          ]),
          entry.copyWith(adaptiveFormats: [
            v,
            a,
            adaptive('$unapproved/videoplayback?itag=141', '141')
          ]),
          entry.copyWith(adaptiveFormats: [
            v,
            a,
            adaptive('$approved/videoplayback?itag=141', '141')
              ..audioTrack = const AudioTrack(id: 'fr.1', displayName: 'French')
          ]),
        ]) {
          expect(fallbackWatchDashManifest(invalid, granted), isNull);
        }
        expect(
            fallbackWatchDashManifest(
                entry, granted.copyWith(gatewayEnabled: true)),
            isNull);
      });

      for (final (combined, rightPort, watchStatus) in [
        (false, true, 200),
        (true, true, 200),
        (false, false, 200),
        (true, true, 403),
        (true, true, 429),
        (true, true, 503),
      ]) {
        test(
            'missing check with Companion indexes, combined=$combined port=$rightPort status=$watchStatus',
            () async {
          const companion = '$approved:8443';
          const audioUrl = '$companion/companion/videoplayback?itag=140';
          const videoUrl = '$companion/companion/videoplayback?itag=134';
          await db.setMediaCompanionOrigin(
              selected, rightPort ? companion : approved,
              enabled: true);
          service.httpClient.close();
          service = Service(httpClient: MockClient((request) async {
            probes.add(request);
            if (request.url.path == dashPath) {
              return http.Response('No check ID.', 400, request: request);
            }
            return http.Response(
                '<video id="player"><source type="application/dash+xml" '
                'src="$companion/companion$dashQuery"></video>',
                watchStatus,
                headers: {if (watchStatus == 503) 'retry-after': '60'},
                request: request);
          }));
          final video = create(_video('startup', heights: combined ? [360] : [])
              .copyWith(dashUrl: '$origin$dashPath', adaptiveFormats: [
            adaptive(videoUrl, '134', height: 360),
            adaptive(audioUrl, '140'),
          ]));
          addTearDown(video.close);
          await video.playVideo(false);
          await _flush();
          expect(probes.map((r) => r.url.path), [dashPath, '/watch']);
          expect(probes.every((r) => r.url.origin == origin), isTrue);
          if (rightPort && watchStatus == 200) {
            final source = nativeSources.single;
            expect(source['uri'], '$origin$dashQuery');
            expect(source['mediaCompanions']['origins'], [companion]);
            final manifest = video
                .videoController!.betterPlayerDataSource!.inlineDashManifest;
            expect(manifest, contains(videoUrl));
            expect(manifest, contains(audioUrl));
          } else {
            expect(nativeSources, isEmpty);
            expect(player.state.mediaEvent.state, MediaState.error);
          }
        });
      }

      for (final (grant, hasPicture, hasAudio) in [
        (true, true, true),
        (true, false, true),
        (true, true, false),
        (false, true, true),
      ]) {
        test(
            'blocked redirect with grant=$grant video=$hasPicture audio=$hasAudio',
            () async {
          final video = await open([
            if (hasPicture) adaptive(picture, '134', height: 360),
            if (hasAudio) adaptive(audio, '140'),
            adaptive('$unapproved/videoplayback?itag=137', '137', height: 720),
            adaptive('$unapproved/videoplayback?itag=251', '251'),
            adaptive('$approved/api/v1/auth/track', '250'),
          ], grant: grant);
          if (grant && hasPicture && hasAudio) {
            final source = nativeSources.single;
            expect(source['uri'], '$origin$dashQuery');
            expect(source['mediaCompanions']['origin'], origin);
            expect(source['mediaCompanions']['origins'], [approved]);
            expect(source['playbackCache']['origin'], origin);
            final manifest = video
                .videoController!.betterPlayerDataSource!.inlineDashManifest;
            expect(
                manifest,
                contains(
                    '<BaseURL>${picture.replaceAll('&', '&amp;')}</BaseURL>'));
            expect(
                manifest,
                contains(
                    '<BaseURL>${audio.replaceAll('&', '&amp;')}</BaseURL>'));
            expect(manifest, isNot(contains(unapproved)));
            expect(manifest, isNot(contains('/api/v1/auth/')));
          } else {
            expect(nativeSources, isEmpty);
            expect(
                player.state.mediaEvent.value,
                isA<RecordingPlaybackFailure>().having(
                    (failure) => failure.reason,
                    'reason',
                    PlaybackFailureReason.separateMediaHost));
          }
        });
      }
    });

    group('ChocolateMoo selected companion track manifest', () {
      const origin = 'https://eu.yt.chocolatemoo53.com';
      const approved = 'https://media.example';
      const otherApproved = 'https://other-media.example';
      const unapproved = 'https://unapproved.example';
      const hlsPath = '/api/manifest/hls_playlist/startup';
      const audio = '$approved/videoplayback?sig=a%2Fb&part=1&part=2';
      const picture = '$approved/videoplayback?sig=x%2By&part=2&part=1';
      const signedManifest = '$approved/manifest.mpd?sig=a%2Fb&part=1&part=2';

      Future<_VideoPlayer> open(List<AdaptiveFormat> formats,
          {bool grant = true,
          String? requested = '1',
          bool live = false,
          bool listed = true,
          bool advertiseHls = false,
          bool progressive = false,
          bool advertiseProgressive = false,
          bool normalStart = false,
          bool serverDefault = false,
          bool retry = false,
          bool refreshed = false,
          bool grantOther = false,
          String? watchAudioTrack,
          String manifestTarget = signedManifest}) async {
        mockMediaCompanionTransport();
        final selector = BackendSelector('PREFS',
            const [BackendOption('0', 'First'), BackendOption('1', 'Second')],
            preferenceField: 'current_companion');
        final preferred = selector.withSelection(
            const Server(
                url: origin, customHeaders: {'X-Test-Instance': 'frontend'}),
            serverDefault ? null : '0');
        await db.upsertServer(preferred);
        await db.useServer(preferred);
        if (grant) {
          await db.setMediaCompanionOrigin(preferred, approved, enabled: true);
        }
        if (grantOther) {
          await db.setMediaCompanionOrigin(preferred, otherApproved,
              enabled: true);
        }
        final saved = await db.getCurrentlySelectedServer();
        await settings.setUseDash(!progressive);
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          manifestRequests.add(request.url);
          if (serverDefault) {
            expect(request.headers['cookie'], isNull);
          } else if (requested != null) {
            expect(Uri.decodeComponent(request.headers['cookie']!),
                contains('"current_companion":${normalStart ? 0 : 1}'));
          }
          return http.Response('', 302,
              request: request, headers: {'location': manifestTarget});
        }));

        final route = retry
            ? BackendPlayback(saved, backendRetries: 1).next()!
            : normalStart || serverDefault
                ? BackendPlayback(saved)
                : BackendPlayback.manual(saved, requested);
        final entry = Video(
            videoId: 'startup',
            lengthSeconds: 60,
            isListed: listed,
            liveNow: live,
            dashUrl: '$origin$dashPath',
            hlsUrl: advertiseHls ? '$origin$hlsPath' : null,
            formatStreams: progressive || advertiseProgressive
                ? _video('startup', heights: [360], serverUrl: origin)
                    .formatStreams
                : [],
            adaptiveFormats: formats,
            backendPlayback: refreshed ? route.withFreshMedia() : route);
        final video = await createWatch(entry);
        if (watchAudioTrack != null) {
          player.switchAudio(true);
          player.rememberWatchAudioTrack(entry, watchAudioTrack);
          player.switchAudio(false);
          expect(
              player.watchAudioPreferenceFor(entry)?.trackId, watchAudioTrack);
        }
        await video.playVideo(false);
        await _flush();
        return video;
      }

      const plain =
          '$origin/videoplayback?id=one&itag=140&sig=x%2By&part=1&part=2';
      const compressed = '$plain&xtags=drc%3D1';

      for (final first in [true, false]) {
        test('uses standard audio for a DRC pair (compressed first $first)',
            () async {
          final video = await open([
            adaptive(picture, '134', height: 360),
            adaptive(first ? compressed : plain, '140'),
            adaptive(first ? plain : compressed, '140'),
          ], serverDefault: !first, retry: first, advertiseHls: true);

          expect(manifestRequests, isEmpty);
          expect(sources, ['$origin$dashQuery']);
          final body =
              video.videoController!.betterPlayerDataSource!.inlineDashManifest;
          expect(body, contains(plain.replaceAll('&', '&amp;')));
          expect(body, isNot(contains('xtags')));
          if (first) {
            expect(
                nativeSources.single['playbackCache']['networkOnly'], isTrue);
          }
        });
      }

      for (final (reason, variant) in [
        ('other language', '$plain&xtags=lang%3Dfr'),
        ('other ID', compressed.replaceFirst('id=one', 'id=two')),
        ('other itag', compressed.replaceFirst('itag=140', 'itag=139')),
        ('duplicate hint', '$compressed&xtags=drc%3D1'),
        ('extra language', '$compressed&language=fr'),
        ('partial segment', '$compressed&range=5000-5999'),
        ('invalid encoding', '$compressed&other=%FF'),
        ('third rendition', compressed),
        ('declared track', compressed),
        ('saved language', compressed),
        ('live', compressed),
        ('restricted', compressed),
      ]) {
        test('keeps published DASH for ambiguous DRC audio ($reason)',
            () async {
          await open([
            adaptive(picture, '134', height: 360),
            adaptive(plain, '140'),
            adaptive(variant, '140')
              ..audioTrack = reason == 'declared track'
                  ? const AudioTrack(id: 'fr.1', displayName: 'French')
                  : null,
            if (reason == 'third rendition')
              adaptive('$plain&xtags=lang%3Den', '140'),
          ],
              watchAudioTrack: reason == 'saved language' ? 'fr.1' : null,
              live: reason == 'live',
              listed: reason != 'restricted');

          expect(manifestRequests, [Uri.parse('$origin$dashQuery')]);
          expect(sources, [signedManifest]);
        });
      }

      test('a DRC pair never grants an unapproved picture host', () async {
        await open([
          adaptive(picture, '134', height: 360),
          adaptive(plain, '140'),
          adaptive(compressed, '140'),
        ], grant: false);

        expect(manifestRequests, isEmpty);
        expect(nativeSources, isEmpty);
        expect(
            player.state.mediaEvent.value,
            isA<RecordingPlaybackFailure>().having((failure) => failure.reason,
                'reason', PlaybackFailureReason.separateMediaHost));
      });

      test('uses byte-indexed metadata on ordinary server-default Watch',
          () async {
        await settings.setLastVideoQuality(360);
        final video = await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ],
            serverDefault: true,
            advertiseHls: true,
            grantOther: true,
            manifestTarget: '$otherApproved/manifest.mpd');

        expect(manifestRequests, isEmpty);
        expect(sources, ['$origin$dashQuery']);
        expect(initialDashHeights, [360]);
        expect(nativeSources.single['mediaCompanions']['origins'],
            [approved, otherApproved]);
        final manifest =
            video.videoController!.betterPlayerDataSource!.inlineDashManifest;
        expect(manifest, contains(audio.replaceAll('&', '&amp;')));
        expect(manifest, contains(picture.replaceAll('&', '&amp;')));
        expect(manifest, contains('indexRange="500-999"'));
        expect(manifest, isNot(contains(otherApproved)));
      });

      test('keeps indexed DASH after listening to the sole labeled Watch track',
          () async {
        const track = AudioTrack(id: 'en.1', displayName: 'English');
        final video = await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140')..audioTrack = track,
        ], serverDefault: true, advertiseHls: true, watchAudioTrack: track.id);

        expect(manifestRequests, isEmpty);
        expect(sources, ['$origin$dashQuery']);
        expect(
            video.videoController!.betterPlayerDataSource!.inlineDashManifest,
            contains(audio.replaceAll('&', '&amp;')));
      });

      test('indexed DASH only lists renditions supported by the native decoder',
          () async {
        nativeDashHeights = [360];
        final video = await open([
          adaptive(picture, '134', height: 360),
          adaptive('$approved/unsupported', '136', height: 720),
          adaptive(audio, '140'),
        ], serverDefault: true);
        final source = video.videoController!.betterPlayerDataSource!;
        expect(source.inlineDashManifest, contains('height="720"'));
        expect(video.getVideoTracks(), anyElement(startsWith('720p')));
        expect(await video.prepareVideoTracks(), isTrue);
        expect(video.getVideoTracks(), ['360p']);
        expect(manifestRequests, isEmpty);
        expect(nativeDashSelections, isEmpty);
      });

      test('starts with the saved companion even if the generic MPD can play',
          () async {
        final video = await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ],
            normalStart: true,
            grantOther: true,
            manifestTarget: '$otherApproved/manifest.mpd');

        expect(manifestRequests, isEmpty);
        expect(sources, ['$origin$dashQuery']);
        final manifest =
            video.videoController!.betterPlayerDataSource!.inlineDashManifest;
        expect(manifest, contains(audio.replaceAll('&', '&amp;')));
        expect(manifest, contains(picture.replaceAll('&', '&amp;')));
        expect(manifest, isNot(contains(otherApproved)));
      });

      for (final retry in [false, true]) {
        test(
            'prefers chosen tracks to generic HLS '
            'when switching companions (retry: $retry)', () async {
          final video = await open([
            adaptive(picture, '134', height: 360),
            adaptive(audio, '140'),
          ], advertiseHls: true, retry: retry);

          expect(sources, ['$origin$dashQuery']);
          expect(manifestRequests, isEmpty);
          final manifest =
              video.videoController!.betterPlayerDataSource!.inlineDashManifest;
          expect(manifest, contains(picture.replaceAll('&', '&amp;')));
          expect(manifest, contains(audio.replaceAll('&', '&amp;')));
          expect(nativeSources.single['playbackCache']['networkOnly'], isTrue);
        });
      }

      for (final condition in ['incomplete', 'live', 'unlisted', 'DASH off']) {
        test('keeps generic HLS first when $condition', () async {
          await open([
            adaptive(picture, '134', height: 360),
            if (condition != 'incomplete') adaptive(audio, '140'),
          ],
              live: condition == 'live',
              listed: condition != 'unlisted',
              progressive: condition == 'DASH off',
              advertiseHls: true);

          final hls = '$origin$hlsPath?local=true';
          expect(sources, [hls]);
          expect(manifestRequests, [Uri.parse(hls)]);
          expect(nativeSources.single['inlineDashManifest'], isNull);
        });
      }

      test('reports exhaustion if the only indexed DASH source fails',
          () async {
        failedSources.add('$origin$dashQuery');
        await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ], normalStart: true);

        expect(manifestRequests, isEmpty);
        expect(sources, ['$origin$dashQuery']);
        expect(player.state.mediaEvent.state, MediaState.error);
      });

      test('mounts admitted signed tracks without requesting the generic DASH',
          () async {
        final video = await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
          adaptive('$unapproved/videoplayback?itag=136', '136', height: 720),
          adaptive('$approved/api/v1/auth/track', '251'),
        ]);

        expect(manifestRequests, isEmpty);
        expect(nativeSources.single['uri'], '$origin$dashQuery');
        expect(nativeSources.single['mediaCompanions']['origins'], [approved]);
        expect(nativeSources.single['playbackCache']['networkOnly'], isTrue,
            reason: 'The manual choice must test the new companion directly.');
        final manifest =
            video.videoController!.betterPlayerDataSource!.inlineDashManifest;
        expect(manifest, contains(picture.replaceAll('&', '&amp;')));
        expect(manifest, contains(audio.replaceAll('&', '&amp;')));
        expect(manifest, isNot(contains(unapproved)));
        expect(manifest, isNot(contains('/api/v1/auth/')));
      });

      test('mounts same-origin tracks without an external companion grant',
          () async {
        final video = await open([
          adaptive('$origin/videoplayback?itag=134', '134', height: 360),
          adaptive('$origin/videoplayback?itag=140', '140'),
        ], grant: false);

        expect(manifestRequests, isEmpty);
        expect(nativeSources.single['mediaCompanions'], isNull);
        expect(
            video.videoController!.betterPlayerDataSource!.inlineDashManifest,
            contains('$origin/videoplayback?itag=140'));
      });

      test('opens refreshed same-origin Watch tracks without old cache spans',
          () async {
        await open([
          adaptive('$origin/videoplayback?itag=134', '134', height: 360),
          adaptive('$origin/videoplayback?itag=140', '140'),
        ], grant: false, normalStart: true, refreshed: true);

        expect(manifestRequests, isEmpty);
        expect(nativeSources.single['mediaCompanions'], isNull);
        expect(nativeSources.single['playbackCache']['networkOnly'], isTrue);
      });

      test('tries selected companion media before the generic DASH redirect',
          () async {
        failedSources.add('$origin$dashQuery');
        await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ],
            normalStart: true,
            advertiseProgressive: true,
            grantOther: true,
            manifestTarget: '$otherApproved/manifest.mpd');

        expect(manifestRequests, isEmpty);
        expect(sources, ['$origin$dashQuery', '$origin/startup-360.mp4']);
      });

      for (final alternative in ['HLS', 'combined progressive']) {
        test('uses $alternative when server-default track indexes are invalid',
            () async {
          final hasHls = alternative == 'HLS';
          await open([
            adaptive(picture, '134', height: 360),
            adaptive(audio, '140')..index = '0-0',
          ],
              serverDefault: true,
              advertiseHls: hasHls,
              advertiseProgressive: !hasHls);

          final hls = '$origin$hlsPath?local=true';
          expect(sources, [hasHls ? hls : '$origin/startup-360.mp4']);
          expect(manifestRequests, [if (hasHls) Uri.parse(hls)]);
          expect(nativeSources.single['inlineDashManifest'], isNull);
        });
      }

      for (final caseName in ['incomplete', 'unapproved']) {
        test('skips the only published DASH when the indexes are $caseName',
            () async {
          await open([
            adaptive(picture, '134', height: 360),
            if (caseName == 'unapproved')
              adaptive('$unapproved/videoplayback?itag=140', '140'),
          ], serverDefault: true);

          expect(manifestRequests, isEmpty);
          expect(sources, isEmpty);
          expect(player.state.mediaEvent.state, MediaState.error);
          expect(
              player.state.mediaEvent.value,
              isA<RecordingPlaybackFailure>().having(
                  (failure) => failure.reason,
                  'reason',
                  caseName == 'unapproved'
                      ? PlaybackFailureReason.separateMediaHost
                      : null));
        });
      }

      test('reports the omitted companion after an admitted fallback fails',
          () async {
        final hls = '$origin$hlsPath?local=true';
        failedSources.add(hls);
        await open([
          adaptive(picture, '134', height: 360),
          adaptive('$unapproved/videoplayback?itag=140', '140'),
        ], serverDefault: true, advertiseHls: true);

        expect(sources, [hls]);
        expect(manifestRequests, [Uri.parse(hls)]);
        expect(
            player.state.mediaEvent.value,
            isA<RecordingPlaybackFailure>().having((failure) => failure.reason,
                'reason', PlaybackFailureReason.separateMediaHost));
      });

      for (final caseName in ['multiple audio languages', 'live']) {
        test('uses generic DASH when the attempt is $caseName', () async {
          final multipleLanguages = caseName == 'multiple audio languages';
          final video = await open([
            adaptive(picture, '134', height: 360),
            adaptive(audio, '140')
              ..audioTrack = multipleLanguages
                  ? const AudioTrack(id: 'en.1', displayName: 'English')
                  : null,
            if (multipleLanguages)
              adaptive('$approved/videoplayback?itag=141', '141')
                ..audioTrack =
                    const AudioTrack(id: 'fr.1', displayName: 'French'),
          ], live: caseName == 'live');

          expect(manifestRequests, [Uri.parse('$origin$dashQuery')]);
          expect(sources, [signedManifest]);
          expect(nativeSources.single['headers'], isEmpty);
          expect(
              video.videoController!.betterPlayerDataSource!.inlineDashManifest,
              isNull);
        });
      }

      test('skips the generic DASH after indexed and combined sources fail',
          () async {
        failedSources.addAll(['$origin$dashQuery', '$origin/startup-360.mp4']);
        await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ], advertiseProgressive: true, advertiseHls: true);

        final hls = '$origin$hlsPath?local=true';
        expect(sources, [
          '$origin$dashQuery',
          '$origin/startup-360.mp4',
          hls,
        ]);
        expect(manifestRequests, [Uri.parse(hls)]);
        expect(player.state.mediaEvent.state, isNot(MediaState.error));
      });

      test('uses indexed tracks from the ChocolateMoo backup instance',
          () async {
        mockMediaCompanionTransport();
        await settings.setUseDash(true);
        final primary = await db.getCurrentlySelectedServer();
        final backup = Server(url: origin, profileId: db.profileId);
        await db.upsertServer(backup);
        await db.setMediaCompanionOrigin(backup, approved, enabled: true);
        await PlaybackInstanceFallback.save(db, backup.accountId);

        const id = 'watch_video';
        const backupDash = '$origin/api/manifest/dash/id/$id';
        final original = _video(id, heights: [360]).copyWith(
            isListed: true,
            queueEntryId: 'entry-1',
            playbackConnection: BackendPlayback(primary));
        final fallback = Video(
          videoId: original.videoId,
          lengthSeconds: 60,
          isListed: true,
          dashUrl: backupDash,
          adaptiveFormats: [
            adaptive(picture, '134', height: 360),
            adaptive(audio, '140'),
          ],
        );

        final requests = <Uri>[];
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          requests.add(request.url);
          if (request.url.path == '/api/v1/videos/$id') {
            return http.Response(jsonEncode(fallback.toJson()), 200,
                request: request,
                headers: {'content-type': 'application/json'});
          }
          return http.Response('', 302,
              request: request, headers: {'location': signedManifest});
        }));

        final primarySource = original.formatStreams!.single.url;
        transientSources.add(primarySource);
        final video = await createWatch(original);
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();

        expect(requests.map((uri) => '${uri.origin}${uri.path}'),
            ['$origin/api/v1/videos/$id']);
        expect(sources, [primarySource, '$backupDash?local=true']);
        expect(nativeSources.last['mediaCompanions']['origins'], [approved]);
        expect(nativeSources.last['playbackCache']['origin'], origin);
        expect(nativeSources.last['initialPositionMs'], 12000);
        expect((await db.getCurrentlySelectedServer()).accountId,
            primary.accountId);
        final manifest =
            video.videoController!.betterPlayerDataSource!.inlineDashManifest;
        expect(manifest, contains(audio.replaceAll('&', '&amp;')));
        expect(manifest, contains(picture.replaceAll('&', '&amp;')));
      });

      test('tries an admitted backup when a ChocolateMoo track is unapproved',
          () async {
        mockMediaCompanionTransport();
        await settings.setUseDash(true);
        final backup = await db.getCurrentlySelectedServer();
        const primary = Server(url: origin);
        await db.upsertServer(primary);
        await db.useServer(primary);
        final selected = await db.getCurrentlySelectedServer();
        await db.setMediaCompanionOrigin(selected, approved, enabled: true);
        await PlaybackInstanceFallback.save(db, backup.accountId);

        const id = 'aqz-KE-bpKQ';
        final entry = Video(
          videoId: id,
          lengthSeconds: 60,
          isListed: true,
          queueEntryId: 'entry-1',
          dashUrl: '$origin/api/manifest/dash/id/$id',
          adaptiveFormats: [
            adaptive(picture, '134', height: 360),
            adaptive('$unapproved/videoplayback?itag=140', '140'),
          ],
          playbackConnection:
              BackendPlayback(await db.getCurrentlySelectedServer()),
        );
        final fallback =
            _video(id, heights: [360], serverUrl: backup.url).copyWith(
          isListed: true,
        );
        final backupDetails = Uri.parse('${backup.url}/api/v1/videos/$id');
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          manifestRequests.add(request.url);
          if (request.url.origin == backupDetails.origin &&
              request.url.path == backupDetails.path) {
            return http.Response(jsonEncode(fallback.toJson()), 200,
                request: request,
                headers: {'content-type': 'application/json'});
          }
          return http.Response('', 302,
              request: request, headers: {'location': signedManifest});
        }));

        final video = await createWatch(entry);
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();

        expect(manifestRequests.map((uri) => '${uri.origin}${uri.path}'),
            [backupDetails.toString()]);
        expect(sources, [fallback.formatStreams!.single.url]);
        expect(nativeSources.single['initialPositionMs'], 12000);
        expect((await db.getCurrentlySelectedServer()).accountId,
            selected.accountId);
      });

      test('keeps a preferred progressive rendition ahead of inline DASH',
          () async {
        await open([
          adaptive(picture, '134', height: 360),
          adaptive(audio, '140'),
        ], progressive: true);

        expect(manifestRequests, isEmpty);
        expect(sources, ['$origin/startup-360.mp4']);
      });
    });

    for (final outcome in [
      'no signed source',
      'access denied',
      'metadata denied',
      'first complete indexes',
      'playable stream'
    ]) {
      test('Watch DASH recovery handles an alternate backend with $outcome',
          () async {
        final selector = BackendSelector('COMPANION_ID', [
          const BackendOption('1', 'First'),
          const BackendOption('2', 'Second'),
        ]);
        final server = selector.withSelection(const Server(url: nerdVpn), '1');
        await db.upsertServer(server);
        await db.useServer(server);
        final selected = await db.getCurrentlySelectedServer();
        final firstIndexes = outcome == 'first complete indexes';
        final entry = Video(
          videoId: 'startup',
          dashUrl: '$nerdVpn$dashPath',
          isListed: firstIndexes ? true : null,
          lengthSeconds: firstIndexes ? 0 : null,
          formatStreams: [],
          adaptiveFormats: [],
          backendPlayback: BackendPlayback(selected, backendRetries: 1),
        );
        final requests = <String>[];
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          final path = request.url.path;
          final backend = request.headers['cookie'];
          requests.add('$path $backend');
          if (path == dashPath) {
            return http.Response('No check ID.', 400, request: request);
          }
          if (path == '/api/v1/videos/startup') {
            if (outcome == 'metadata denied') {
              return http.Response('', 403, request: request);
            }
            final replacement = switch (outcome) {
              'playable stream' =>
                _video('startup', heights: [360], serverUrl: nerdVpn),
              'first complete indexes' => entry.copyWith(
                    lengthSeconds: 635,
                    liveNow: false,
                    adaptiveFormats: [
                      adaptive(
                          '$nerdVpn/videoplayback?id=clip&itag=134&sig=b%2Fo',
                          '134',
                          height: 360),
                      adaptive(
                          '$nerdVpn/videoplayback?id=clip&itag=140&sig=a%2Fb',
                          '140'),
                    ]),
              _ => entry,
            };
            return http.Response(jsonEncode(replacement.toJson()), 200,
                request: request,
                headers: {'content-type': 'application/json'});
          }
          expect(path, '/watch');
          final status = backend == 'COMPANION_ID=1'
              ? 503
              : outcome == 'access denied'
                  ? 403
                  : 200;
          return http.Response('', status, request: request);
        }));
        final video = await createWatch(entry);
        await video.playVideo(false);
        await _flush();

        expect(requests, [
          '$dashPath COMPANION_ID=1',
          '/watch COMPANION_ID=1',
          '/api/v1/videos/startup COMPANION_ID=2',
          if (outcome == 'no signed source' || outcome == 'access denied') ...[
            '$dashPath COMPANION_ID=2',
            '/watch COMPANION_ID=2',
          ],
        ]);
        if (firstIndexes) {
          expect(sources, ['$nerdVpn$dashQuery']);
          final source = video.videoController!.betterPlayerDataSource!;
          expect(source.inlineDashManifest, contains('indexRange'));
          expect(source.headers?['Cookie'], 'COMPANION_ID=2');
          expect(player.state.mediaEvent.state, isNot(MediaState.error));
          return;
        }
        if (outcome == 'playable stream') {
          expect(sources, ['$nerdVpn/startup-360.mp4']);
          expect(player.state.mediaEvent.state, isNot(MediaState.error));
          video.switchVideo(Video(
              videoId: 'next', backendPlayback: BackendPlayback(selected)));
          await _flush();
          final next =
              player.state.mediaEvent.value as RecordingPlaybackFailure;
          expect(next.error, isNot(isA<InvidiousServiceError>()));
          return;
        }
        expect(nativeSources, isEmpty);
        final failure =
            player.state.mediaEvent.value as RecordingPlaybackFailure;
        expect(
            failure.stage,
            outcome == 'metadata denied'
                ? RecordingFailureStage.metadata
                : RecordingFailureStage.video);
        expect(
            failure.error,
            isA<InvidiousServiceError>().having((error) => error.statusCode,
                'response status', outcome == 'no signed source' ? 503 : 403));
        if (outcome == 'no signed source') {
          // The next explicit play of the same item starts a fresh attempt.
          await video.playVideo(false);
          final fresh =
              player.state.mediaEvent.value as RecordingPlaybackFailure;
          expect(fresh.error, isNot(isA<InvidiousServiceError>()));
        }
      });
    }

    for (final (hasAudio, hasProgressive) in [
      (true, false),
      (false, true),
      (false, false),
    ]) {
      test(
          'blocked public DASH redirect with audio=$hasAudio and combined=$hasProgressive',
          () async {
        const origin = 'https://instance.example';
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          manifestRequests.add(request.url);
          return http.Response('', 302,
              headers: {'location': 'https://media.example/manifest'});
        }));
        final video = await createStartupVideo(
            serverUrl: origin,
            heights: hasProgressive ? [360] : [],
            adaptiveFormats: [
              adaptive('$origin/videoplayback?itag=134', '134', height: 360),
              if (hasAudio) adaptive('$origin/videoplayback?itag=140', '140'),
              adaptive('https://media.example/audio', '251'),
            ]);
        addTearDown(video.close);

        await video.playVideo(false);
        await _flush();

        expect(manifestRequests, [Uri.parse('$origin$dashQuery')]);
        if (hasAudio) {
          expect(sources, ['$origin$dashQuery']);
          final manifest =
              video.videoController!.betterPlayerDataSource!.inlineDashManifest;
          expect(manifest, contains('$origin/videoplayback?itag=134'));
          expect(manifest, contains('$origin/videoplayback?itag=140'));
          expect(manifest, isNot(contains('media.example')));
        } else if (hasProgressive) {
          expect(sources, ['$origin/startup-360.mp4']);
          expect(player.state.mediaEvent.state, isNot(MediaState.error));
        } else {
          expect(sources, isEmpty);
          expect(player.state.mediaEvent.state, MediaState.error);
          expect(
              player.state.mediaEvent.value,
              isA<RecordingPlaybackFailure>().having(
                  (failure) => failure.reason,
                  'reason',
                  PlaybackFailureReason.separateMediaHost));
        }
      });
    }

    test('restores the saved Watch position if NerdVPN returns zero length',
        () async {
      await db.saveProgress(
          Progress(0.35, 'startup', positionSeconds: 21, durationSeconds: 60));
      const server = Server(url: nerdVpn);
      await db.upsertServer(server);
      await db.useServer(server);
      final entry = Video(
          videoId: 'startup',
          lengthSeconds: 0,
          isListed: true,
          adaptiveFormats: [],
          formatStreams: [],
          dashUrl: '$nerdVpn$dashPath',
          playbackConnection:
              BackendPlayback(await db.getCurrentlySelectedServer()));
      final watch = await createWatch(entry);
      await watch.playVideo(false);
      await _flush();
      expect(nativeSources.single['initialPositionMs'], 21000);
      expect(player.duration, const Duration(seconds: 60));
      await player.saveProgress(30);
      final saved = db.getVideoPlaybackProgress('startup');
      expect(saved.positionSeconds, 30);
      expect(saved.durationSeconds, 60);
    });

    group('NerdVPN indexed startup', () {
      const dash = '$nerdVpn$dashQuery';
      const picture = '$nerdVpn/videoplayback?id=clip&itag=134&sig=b%2Fo';
      const audio = '$nerdVpn/videoplayback?id=clip&itag=140&sig=a%2Fb';
      Future<_VideoPlayer> open(
          {bool automatic = false,
          List<int> heights = const [360],
          bool selector = false,
          bool drc = false,
          bool urlLanguage = false,
          String videoUrl = picture,
          bool label = false,
          bool incomplete = false,
          bool metadataRetry = false,
          bool retry = false}) async {
        final server = selector || retry || metadataRetry
            ? BackendSelector('COMPANION_ID', const [
                BackendOption('1', 'First'),
                BackendOption('2', 'Second')
              ]).withSelection(const Server(url: nerdVpn), '1')
            : const Server(url: nerdVpn);
        await db.upsertServer(server);
        await db.useServer(server);
        if (!automatic) await settings.setUseDash(true);
        final saved = await db.getCurrentlySelectedServer();
        final initial = BackendPlayback(saved, backendRetries: 1);
        final route = metadataRetry
            ? initial.nextAfterMetadataFailure(TimeoutException('video'))!
            : retry
                ? initial.next()!
                : initial;
        final entry = _video('startup', heights: heights, serverUrl: nerdVpn)
            .copyWith(
                isListed: true,
                liveNow: false,
                lengthSeconds: 60,
                dashUrl: '$nerdVpn$dashPath',
                playbackConnection: route,
                adaptiveFormats: [
              adaptive(videoUrl, '134', height: 360)
                ..index = incomplete ? '700-999' : '500-999',
              adaptive(audio, '140')
                ..audioTrack = label
                    ? const AudioTrack(id: 'fr.1', displayName: 'French')
                    : null,
              if (urlLanguage)
                adaptive(
                    '$nerdVpn/videoplayback?id=clip&itag=251&xtags=lang%3Dfr',
                    '251'),
              if (drc) adaptive('$audio&xtags=drc%3D1', '140')
            ]);
        final cubit = await createWatch(entry);
        await cubit.playVideo(false);
        await _flush();
        return cubit;
      }

      for (final selected in [true, false]) {
        test(
            'uses the signed API ranges on an initial tap (selector $selected)',
            () async {
          final cubit = await open(selector: selected, drc: selected);
          expect(sources, [dash]);
          expect(manifestRequests, isEmpty);
          final source = cubit.videoController!.betterPlayerDataSource!;
          expect(source.inlineDashManifest,
              contains(picture.replaceAll('&', '&amp;')));
          expect(source.inlineDashManifest,
              contains(audio.replaceAll('&', '&amp;')));
          expect(source.inlineDashManifest, isNot(contains('xtags')));
          if (selected) expect(source.headers?['Cookie'], 'COMPANION_ID=1');
        });
      }

      test('starts from the first indexes after a metadata timeout', () async {
        final cubit = await open(metadataRetry: true);
        expect(sources, [dash]);
        expect(manifestRequests, isEmpty);
        final source = cubit.videoController!.betterPlayerDataSource!;
        expect(source.inlineDashManifest, contains('indexRange="500-999"'));
        expect(source.headers?['Cookie'], 'COMPANION_ID=2');
      });

      test('reserves both DASH slots before advertising progressive qualities',
          () async {
        final cubit = await open(
            automatic: true,
            heights: const [2160, 1440, 1080, 960, 720, 480, 360, 240, 144]);
        final streams =
            cubit.videoController!.betterPlayerDataSource!.resolutions!;
        expect(streams, hasLength(8));
        expect(streams.values, contains(sources.single));
      });

      test('keeps progressive first with no explicit DASH preference',
          () async {
        await open(automatic: true, drc: true);
        expect(sources, ['$nerdVpn/startup-360.mp4']);
        expect(manifestRequests, isEmpty);
      });

      for (final kind in [
        'language',
        'URL language',
        'missing index',
        'retry'
      ]) {
        test('keeps the signed manifest for $kind', () async {
          await open(
              label: kind == 'language',
              urlLanguage: kind == 'URL language',
              incomplete: kind == 'missing index',
              retry: kind == 'retry');
          expect(manifestRequests, [Uri.parse(dash)]);
          expect(sources, [dash]);
        });
      }

      for (final url in [
        picture.replaceFirst('id=clip', 'id=other'),
        '$nerdVpn/videoplayback/id/other/itag/134',
        '$nerdVpn/videoplayback/itag/137?id=clip',
        '$nerdVpn/videoplayback/id/clip/itag/134/range/5000-5999',
        '$picture&range=5000-5999',
        picture.replaceFirst('itag=134', 'itag=137')
      ]) {
        test('keeps the signed manifest for inconsistent video identity $url',
            () async {
          await open(videoUrl: url);
          expect(manifestRequests, [Uri.parse(dash)]);
          expect(sources, [dash]);
        });

        test('skips mixed indexes after a missing signature for $url',
            () async {
          service.httpClient.close();
          service = Service(httpClient: MockClient((request) async {
            manifestRequests.add(request.url);
            return request.url.path == '/watch'
                ? http.Response('<html></html>', 200, request: request)
                : http.Response('No check ID.', 400, request: request);
          }));
          await open(videoUrl: url);
          expect(manifestRequests.map((uri) => uri.path), [dashPath, '/watch']);
          expect(sources, ['$nerdVpn/startup-360.mp4']);
        });
      }

      for (final height in [360, 720]) {
        test('indexed DASH keeps the matching fast fallback at ${height}p',
            () async {
          await settings.setLastVideoQuality(height);
          await open();
          expect(sources, [dash]);
          expect(manifestRequests, isEmpty);
          expect(nativeSources.single['fastDashStartupFallback'],
              height == 360 ? true : null);
        });
      }

      test('a failed indexed source preserves the signed manifest route',
          () async {
        await db.useServer(const Server(url: nerdVpn));
        final server = await db.getCurrentlySelectedServer();
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          final url = request.url;
          manifestRequests.add(url);
          if (url.path == '/watch') {
            final id = url.queryParameters['v']!;
            return http.Response(
                '<video id="player"><source type="application/dash+xml" '
                'src="/api/manifest/dash/id/$id?local=true&amp;check=$id">'
                '</video>',
                200,
                request: request);
          }
          return url.queryParameters.containsKey('check')
              ? http.Response('<MPD type="static"/>', 200, request: request)
              : http.Response('No check ID.', 400, request: request);
        }));
        final earlier = dash.replaceFirst('startup', 'earlier');
        final previous = await service.dashManifestResolver
            .resolve(earlier, 'earlier', server);
        expect(previous, '$earlier&check=earlier');
        manifestRequests.clear();

        failedSources.add(dash);
        await open();
        expect(manifestRequests, [
          Uri.parse('$nerdVpn/watch?v=startup&quality=dash&local=true'),
          Uri.parse('$dash&check=startup'),
        ]);
        expect(sources, [dash, '$dash&check=startup']);
      });

      test('keeps the published MPD behind a failed generated source',
          () async {
        failedSources.add(dash);
        await open();
        expect(manifestRequests, [Uri.parse(dash)]);
        expect(sources, [dash, dash, '$nerdVpn/startup-360.mp4']);
        expect(
            nativeSources.first['inlineDashManifest'], contains('indexRange'));
      });

      test('a rate limit ends playback before the signed MPD fallback',
          () async {
        rateLimitedSources.add(dash);
        await open();
        expect(manifestRequests, isEmpty);
        expect(sources, [dash]);
        expect(
            nativeSources.single['inlineDashManifest'], contains('indexRange'));
      });
    });

    test('onion API tracks provide HD without the protected browser manifest',
        () async {
      const onion = 'http://$nerdVpnOnionHost';
      service.httpClient.close();
      service = Service(httpClient: MockClient((request) async {
        manifestRequests.add(request.url);
        return http.Response('', 302,
            headers: {'location': '$nerdVpn/companion$dashQuery'},
            request: request);
      }));
      await settings.setLastVideoQuality(720);
      final video = await createStartupVideo(
          serverUrl: onion, adaptiveFormats: adaptiveFormats());
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(manifestRequests, isEmpty);
      expect(sources, ['$onion$dashQuery']);
      final source = video.videoController!.betterPlayerDataSource!;
      expect(source.inlineDashManifest, contains('height="720"'));
      expect(
          source.inlineDashManifest,
          contains(
              '$onion/videoplayback?itag=136&amp;host=rr1.googlevideo.com'));
      expect(
          source.inlineDashManifest, contains('$onion/videoplayback?itag=140'));
      expect(source.inlineDashManifest, isNot(contains(nerdVpn)));
      expect(source.inlineDashManifest, isNot(contains('unrelated.example')));
      expect(source.useAsmsAudioTracks, isFalse);
      expect(video.videoController!.betterPlayerAsmsTracks.map((t) => t.height),
          [360, 720]);
      expect(initialDashHeights, [720]);
      expect(video.isUsingDash(), isTrue);
      expect(video.isOnionPlayback, isTrue);
    });

    for (final (live, enabled, foreignAudio) in [
      (true, true, false),
      (false, false, false),
      (false, true, true),
    ]) {
      test(
          'onion generated DASH respects live=$live enabled=$enabled foreignAudio=$foreignAudio',
          () async {
        const onion = 'http://$nerdVpnOnionHost';
        await settings.setUseDash(enabled);
        final video = await createStartupVideo(
            serverUrl: onion,
            liveNow: live,
            adaptiveFormats: adaptiveFormats(foreignAudio: foreignAudio));
        addTearDown(video.close);

        await video.playVideo(false);
        await _flush();
        expect(
            video.videoController!.betterPlayerDataSource!.inlineDashManifest,
            enabled && !live ? '<MPD type="static"/>' : isNull);
        expect(manifestRequests,
            enabled ? [Uri.parse('$onion$dashQuery')] : isEmpty);
        expect(
            sources, [enabled ? '$onion$dashQuery' : '$onion/startup-360.mp4']);
      });
    }

    for (final redirect in [false, true]) {
      test(
          'closing Watch retires the pending DASH request (redirect: $redirect)',
          () async {
        await settings.setUseDash(true);
        final started = Completer<void>();
        final release = Completer<void>();
        service.httpClient.close();
        service = Service(httpClient: MockClient((request) async {
          manifestRequests.add(request.url);
          if (manifestRequests.length == 1) {
            started.complete();
            await release.future;
            return redirect
                ? http.Response('', 302,
                    headers: {'location': '/moved.mpd'}, request: request)
                : http.Response('No check ID.', 400, request: request);
          }
          return http.Response('<MPD type="static"/>', 200, request: request);
        }));
        final video = await createStartupVideo();
        final playback = video.playVideo(false);
        try {
          await started.future;
          await video.close();
          await playback;
        } finally {
          release.complete();
        }
        await pumpEventQueue();
        final original = Uri.parse('$nerdVpn$dashQuery');
        expect(manifestRequests, [original]);
        expect(sources, isEmpty);

        final next = original.replace(path: '/api/manifest/dash/id/next');
        final server = await db.getCurrentlySelectedServer();
        expect(
            await service.dashManifestResolver
                .resolve(next.toString(), 'next', server),
            next.toString());
        expect(manifestRequests, [original, next]);
      });
    }

    test('starts progressive without probing DASH and can enable DASH',
        () async {
      final video = await createStartupVideo();
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$nerdVpn/startup-360.mp4']);
      expect(manifestRequests, isEmpty);
      expect(video.isUsingDash(), isFalse);
      expect(video.getVideoTracks()[video.selectedVideoTrack()], '360p');
      expect(db.getSettings(useDashSettingName), isNull);

      video.toggleDash();
      await _flush();
      expect(sources.last, '$nerdVpn$dashQuery');
      expect(manifestRequests, [Uri.parse('$nerdVpn$dashQuery')]);
      expect(video.isUsingDash(), isTrue);
      expect(db.getSettings(useDashSettingName)?.value, 'true');
    });

    test('a NerdVPN media 429 stops before DASH until a new play', () async {
      const progressive = '$nerdVpn/startup-360.mp4';
      rateLimitedSources.add(progressive);
      final video = await createStartupVideo();
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, [progressive]);
      expect(manifestRequests, isEmpty);

      rateLimitedSources.clear();
      await video.playVideo(false);
      await _flush();
      expect(sources, [progressive, progressive]);
      expect(manifestRequests, isEmpty);
    });

    test('a failed progressive startup tries DASH before another quality',
        () async {
      failedSources.add('$nerdVpn/startup-360.mp4');
      final video = await createStartupVideo();
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$nerdVpn/startup-360.mp4', '$nerdVpn$dashQuery']);
      expect(manifestRequests, [Uri.parse('$nerdVpn$dashQuery')]);
      expect(video.isUsingDash(), isTrue);
      expect(db.getSettings(useDashSettingName), isNull);
    });

    test('a remembered matching height starts at that progressive quality',
        () async {
      await settings.setLastVideoQuality(480);
      final video = await createStartupVideo();
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$nerdVpn/startup-480.mp4']);
      expect(manifestRequests, isEmpty);
      expect(video.getVideoTracks()[video.selectedVideoTrack()], '480p');
      expect(settings.state.lastVideoQuality, 480);
    });

    for (final height in [0, 720]) {
      test('retains DASH for remembered quality $height without a match',
          () async {
        await settings.setLastVideoQuality(height);
        final video = await createStartupVideo();
        addTearDown(video.close);

        await video.playVideo(false);
        await _flush();
        expect(sources, ['$nerdVpn$dashQuery']);
        expect(video.isUsingDash(), isTrue);
        expect(settings.state.lastVideoQuality, height);
      });
    }

    test('retains explicitly enabled DASH', () async {
      await settings.setUseDash(true);
      final video = await createStartupVideo();
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$nerdVpn$dashQuery']);
      expect(video.isUsingDash(), isTrue);
    });

    for (final serverUrl in [
      'https://invidious.dvbeckwitt.duckdns.org',
      'http://$nerdVpnOnionHost',
    ]) {
      test('keeps DASH priority on $serverUrl', () async {
        final video = await createStartupVideo(serverUrl: serverUrl);
        addTearDown(video.close);

        await video.playVideo(false);
        await _flush();
        expect(sources, ['$serverUrl$dashQuery']);
        expect(video.isUsingDash(), isTrue);
      });
    }

    test('keeps DASH priority for live NerdVPN streams', () async {
      final video = await createStartupVideo(liveNow: true);
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$nerdVpn$dashQuery']);
      expect(video.isUsingDash(), isTrue);
    });

    test('onion progressive fallback shows DASH off and can retry DASH',
        () async {
      const onion = 'http://$nerdVpnOnionHost';
      failedSources.add('$onion$dashQuery');
      final video = await createStartupVideo(serverUrl: onion);
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$onion$dashQuery', '$onion/startup-360.mp4']);
      expect(video.isUsingDash(), isFalse);
      expect(settings.state.useDash, isTrue,
          reason: 'A failed source must not change the saved preference');

      failedSources.clear();
      video.toggleDash();
      await _flush();
      expect(sources.last, '$onion$dashQuery');
      expect(video.isUsingDash(), isTrue);
      expect(settings.state.useDash, isTrue);
    });

    test('keeps DASH priority on TV without an in-player toggle', () async {
      app_main.isTv = true;
      final video = await createStartupVideo();
      addTearDown(video.close);

      await video.playVideo(false);
      await _flush();
      expect(sources, ['$nerdVpn$dashQuery']);
      expect(video.isUsingDash(), isTrue);
    });
  });
}
