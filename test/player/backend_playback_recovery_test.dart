import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/playback_network_handoff.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/caption.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' show UriAudioSource;
import 'package:river_player/river_player.dart'
    show BetterPlayerEvent, BetterPlayerEventType;

import '../support/media_companion_transport.dart';
import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _staticDashManifest = '''<?xml version="1.0" encoding="UTF-8"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static"
 mediaPresentationDuration="PT60S" minBufferTime="PT1.5S">
 <Period>
  <AdaptationSet mimeType="video/mp4">
   <Representation id="137" width="1920" height="1080" bandwidth="1000000"
    frameRate="30" codecs="avc1.640028">
    <BaseURL>../../../videoplayback?itag=137&amp;signature=fixture%2Bvideo</BaseURL>
    <SegmentBase indexRange="100-200"><Initialization range="0-99"/></SegmentBase>
   </Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4" lang="en" label="English">
   <Representation id="140" bandwidth="128000" codecs="mp4a.40.2">
    <BaseURL>../../../videoplayback?itag=140&amp;signature=fixture%2Baudio</BaseURL>
    <SegmentBase indexRange="100-200"><Initialization range="0-99"/></SegmentBase>
   </Representation>
  </AdaptationSet>
 </Period>
</MPD>''';

class _VideoWithoutAutostart extends VideoPlayerCubit {
  _VideoWithoutAutostart(super.initialState, super.player, super.settings);

  @override
  void onInit() {}
}

class _RecoveryApp extends TestAppCubit {
  _RecoveryApp(super.initialState);

  void updateSession(AppState session) => emit(session);
}

class _WatchNetworkHandoffFake extends PlaybackNetworkHandoff {
  _WatchNetworkHandoffFake(this.result) : super(readRoute: () async => null);

  final PlaybackNetworkRecovery result;
  int calls = 0;
  Completer<void>? held;

  @override
  Future<PlaybackNetworkRecovery> recover({
    required Object occurrence,
    required bool transportFailure,
    required bool Function() isCurrent,
  }) async {
    calls++;
    if (held != null) await held!.future;
    return isCurrent() ? result : PlaybackNetworkRecovery.stale;
  }
}

class _RecoveryPlayer extends TestPlayerCubit {
  _RecoveryPlayer(super.initialState, super.settings);

  _WatchNetworkHandoffFake? networkHandoff;

  @override
  PlaybackNetworkHandoff get decoderPlaybackNetworkHandoff =>
      networkHandoff ?? super.decoderPlaybackNetworkHandoff;

  final networkRefreshRequests = <Video>[];

  @override
  Future<Video> refreshNetworkHandoffPlayback(Video video,
      {required bool Function() isCurrent}) async {
    networkRefreshRequests.add(video);
    if (!isCurrent()) throw StateError('Playback changed');
    final refreshed = video.copyWith(formatStreams: [
      for (final stream in video.formatStreams ?? const [])
        FormatStream.fromJson(
            {...stream.toJson(), 'url': '${stream.url}?fresh'}),
    ]);
    emit(state.copyWith(currentlyPlaying: refreshed));
    return refreshed;
  }

  final refreshRequests = <Video>[];
  final refreshResults = <Video>[];
  final refreshStarted = Completer<void>();
  Completer<void>? heldRefresh;
  Object? refreshError;
  bool interrupted = false;

  @override
  bool get playbackInterrupted => interrupted;

  @override
  bool get shouldStartPlayback => super.shouldStartPlayback && !interrupted;

  @override
  Future<Video?> refreshCurrentPlayback(Video video,
      {required bool Function() isCurrent}) async {
    refreshRequests.add(video);
    if (!refreshStarted.isCompleted) refreshStarted.complete();
    if (heldRefresh != null) await heldRefresh!.future;
    if (!isCurrent()) throw StateError('Playback changed');
    if (refreshError != null) throw refreshError!;
    if (refreshResults.isEmpty) return null;
    final replacement = refreshResults.removeAt(0);
    emit(state.copyWith(currentlyPlaying: replacement));
    return replacement;
  }
}

class _RetryService extends Service {
  _RetryService({super.httpClient});
  final retriedVideos = <Video>[];
  final visited = <String>[];
  Completer<void>? heldRetry;
  Completer<void>? heldManual;
  final manualStarted = Completer<void>();
  final metadataStarted = Completer<void>();
  Completer<void>? heldMetadata;
  Video? metadataResult;
  Object? metadataError;
  int metadataCalls = 0;
  int qualityMetadataCalls = 0;
  Completer<void>? heldQualityMetadata;
  Video? qualityMetadata;
  Object? qualityMetadataError;

  @override
  Future<Video> refreshPlaybackVideo(Video video,
      {required bool Function() isCurrent}) async {
    qualityMetadataCalls++;
    if (heldQualityMetadata != null) await heldQualityMetadata!.future;
    if (!isCurrent()) throw StateError('Playback changed');
    if (qualityMetadataError != null) throw qualityMetadataError!;
    return qualityMetadata ?? (throw StateError('No quality metadata set'));
  }

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    metadataCalls++;
    if (!metadataStarted.isCompleted) metadataStarted.complete();
    if (heldMetadata != null) await heldMetadata!.future;
    if (metadataError != null) throw metadataError!;
    return metadataResult ?? (throw StateError('No metadata response set'));
  }

  @override
  Future<Video> getVideoForBackend(String videoId, BackendPlayback request,
      {void Function(BackendPlayback request)? onBackendRequest,
      bool Function()? isCurrent,
      bool playbackOnly = false}) async {
    onBackendRequest?.call(request);
    if (!manualStarted.isCompleted) manualStarted.complete();
    if (heldManual != null) await heldManual!.future;
    return _video(videoId, request);
  }

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) async =>
      [];
  int? sourceCount;

  @override
  Future<Video?> retryVideoBackend(Video video,
      {required bool Function() isCurrent,
      void Function(BackendPlayback request)? onRetry,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    retriedVideos.add(video);
    if (!isCurrent()) return null;
    final next = video.backendPlayback?.next();
    if (next == null) return null;
    visited.add(next.label);
    onRetry?.call(next);
    if (heldRetry != null) await heldRetry!.future;
    if (!isCurrent()) return null;
    return _video(video.videoId, next, sources: sourceCount ?? 1);
  }
}

class _WatchBackupService extends Service {
  final Future<void> Function() afterBackup;

  _WatchBackupService(http.Client client, this.afterBackup)
      : super(httpClient: client);

  @override
  Future<Video?> fetchRecordingOnSavedBackup(Video original,
      {required Server primary,
      required Server target,
      required bool Function() isCurrent}) async {
    final video = await super.fetchRecordingOnSavedBackup(original,
        primary: primary, target: target, isCurrent: isCurrent);
    await afterBackup();
    return video;
  }
}

Video _video(String id, BackendPlayback? playback, {int sources = 1}) {
  final backend = playback == null
      ? 'default'
      : playback.server.backendSelector?.selectedValue(playback.server) ??
          'default';
  return Video(
      videoId: id,
      lengthSeconds: 60,
      isListed: true,
      backendPlayback: playback,
      formatStreams: [
        for (var i = sources; i > 0; i--)
          FormatStream('https://instance.example/$id-$backend-$i.mp4', '$i',
              'video/mp4', 'medium', 'mp4', 'h264', '${i}p', '${i}p', '640x360')
      ]);
}

Future<void> _flush() async {
  for (var i = 0; i < 20; i++) {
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
  late _RecoveryApp app;
  late TestSettingsCubit settings;
  late _RecoveryPlayer player;
  late _RetryService retryService;
  late Service previousService;
  late Server preferred;
  late List<Map<dynamic, dynamic>> sources;
  late Map<String, bool> failedUrls;
  final mediaStatus = <String, int>{};
  late Set<String> instanceRetryableUrls;
  late Set<String> blockedInstanceRetryUrls;
  late Set<String> nadekoRefusedUrls;
  int? nextSetupRefusal;
  late Map<String, Completer<void>> heldSources;
  late Map<int, Completer<void>> heldSeeks;
  late List<int> seeks;
  late List<double> speeds;
  Completer<void>? heldSpeed;
  late List<double> pitches;
  late int createCalls;
  late int disposeCalls;
  late int playCalls;
  late bool rejectPlay;
  late bool nativePlaying;
  late int nativePosition;

  Future<void> error(
          {required bool retryable,
          bool instanceRetryable = false,
          bool networkTransportFailure = false,
          bool instanceRetryDisallowed = false,
          bool mediaOriginBlocked = false,
          bool nadekoMediaRefused = false,
          int? refusalStatus,
          int? httpStatus,
          int? errorPositionMs}) =>
      messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeErrorEnvelope(
              code: 'VideoError',
              message: 'Playback failed',
              details: {
                'backendRetryable': retryable,
                'networkTransportFailure': networkTransportFailure,
                'instanceRetryable': instanceRetryable,
                'instanceRetryDisallowed': instanceRetryDisallowed,
                'mediaOriginBlocked': mediaOriginBlocked,
                if (refusalStatus != null) 'refusalStatus': refusalStatus,
                if (httpStatus != null) 'httpStatus': httpStatus,
                'nadekoMediaRefused': nadekoMediaRefused,
                if (errorPositionMs != null) ...{
                  'key': sources.last['key'],
                  'positionMs': errorPositionMs,
                },
              }),
          (_) {});

  setUp(() async {
    previousService = service;
    service = retryService = _RetryService();
    db = await SembastSqfDb.createInMemory();
    final selector = BackendSelector(
        'backend',
        const [
          BackendOption('a', 'Backend A'),
          BackendOption('b', 'Backend B'),
          BackendOption('c', 'Backend C'),
        ],
        automaticFallback: true);
    preferred = selector.withSelection(
        Server(url: 'https://instance.example', backendSelector: selector),
        'a');
    await db.upsertServer(preferred);
    await db.useServer(preferred);
    app = _RecoveryApp(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setUseDash(false);
    player = _RecoveryPlayer(PlayerState.init(null), settings);
    sources = [];
    failedUrls = {};
    mediaStatus.clear();
    instanceRetryableUrls = {};
    blockedInstanceRetryUrls = {};
    nadekoRefusedUrls = {};
    heldSources = {};
    heldSeeks = {};
    seeks = [];
    speeds = [];
    heldSpeed = null;
    pitches = [];
    createCalls = 0;
    disposeCalls = 0;
    playCalls = 0;
    rejectPlay = false;
    nativePlaying = false;
    nativePosition = 0;
    messenger.setMockMessageHandler(
        wakelock,
        (_) async =>
            const StandardMessageCodec().encodeMessage(<Object?>[null]));
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'create':
          createCalls++;
          return {'textureId': 1};
        case 'dispose':
          disposeCalls++;
        case 'position':
          return nativePosition;
        case 'seekTo':
          nativePosition = call.arguments['location'] as int;
          seeks.add(nativePosition);
          final held = heldSeeks.remove(nativePosition);
          if (held != null) await held.future;
        case 'setPitch':
          pitches.add((call.arguments['pitch'] as num).toDouble());
        case 'setSpeed':
          speeds.add((call.arguments['speed'] as num).toDouble());
          if (heldSpeed != null) await heldSpeed!.future;
        case 'play':
          if (rejectPlay) throw PlatformException(code: 'PlayUnavailable');
          playCalls++;
          nativePlaying = true;
        case 'pause':
          nativePlaying = false;
        case 'setDataSource':
          final source = Map<dynamic, dynamic>.of(call.arguments['dataSource']);
          sources.add(source);
          final refusal = nextSetupRefusal;
          nextSetupRefusal = null;
          if (refusal != null) {
            throw PlatformException(code: 'VideoError', details: {
              'refusalStatus': refusal,
              'instanceRetryDisallowed': true,
            });
          }
          final held = heldSources[source['uri']];
          if (held != null) await held.future;
          final retryable = failedUrls[source['uri']];
          if (retryable != null) {
            await error(
                retryable: retryable,
                httpStatus: mediaStatus[source['uri']],
                instanceRetryable:
                    instanceRetryableUrls.contains(source['uri']),
                instanceRetryDisallowed:
                    blockedInstanceRetryUrls.contains(source['uri']),
                nadekoMediaRefused: nadekoRefusedUrls.contains(source['uri']));
          } else {
            final initialPosition = source['initialPositionMs'] as int?;
            if (initialPosition != null) nativePosition = initialPosition;
            await messenger.handlePlatformMessage(
                events.name,
                const StandardMethodCodec().encodeSuccessEnvelope({
                  'event': 'initialized',
                  'key': source['key'],
                  'duration': 60000,
                  'width': 640,
                  'height': 360,
                  'isLiveStream': false,
                  if (initialPosition != null) 'position': initialPosition,
                }),
                (_) {});
          }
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
    retryService.httpClient.close();
    service = previousService;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(events, null);
    messenger.setMockMessageHandler(wakelock, null);
  });

  _VideoWithoutAutostart cubit({int count = 1, bool session = true}) {
    final current = _video('video', session ? BackendPlayback(preferred) : null,
        sources: count);
    player.emit(player.state.copyWith(currentlyPlaying: current));
    return _VideoWithoutAutostart(
        VideoPlayerState(
            video: current,
            colors: ColorScheme.fromSeed(seedColor: Colors.blue),
            overFlowTextColor: Colors.white,
            key: GlobalKey()),
        player,
        settings);
  }

  for (final duringSetup in [true, false]) {
    test(
        'Watch native refusal preserves status and resume position, setup=$duringSetup',
        () async {
      final video = cubit(count: 2);
      final recording = player.state.currentlyPlaying!;
      const resume = Duration(milliseconds: 11670);
      player.emit(player.state
          .copyWith(videos: [recording], position: resume, isAudio: true));
      try {
        await player.requestAudioMode(false);
        expect(player.state.isAudio, isFalse);
        expect(player.state.startAt, resume);
        if (duringSetup) {
          nextSetupRefusal = 403;
        }
        await video.playVideo(false, startAt: player.state.startAt);
        if (!duringSetup) {
          await error(
              retryable: false,
              instanceRetryDisallowed: true,
              refusalStatus: 403,
              errorPositionMs: 0);
        }
        await _flush();
        expect(player.playbackStatus, MediaState.error);
        expect(player.state.position, resume);
        expect(player.state.videos, [recording]);
        expect(player.state.currentlyPlaying, same(recording));
        expect(
            player.recordingPlaybackFailure?.error,
            isA<InvidiousServiceError>()
                .having((e) => e.statusCode, 'status', 403));
        expect(sources, hasLength(1));
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        await video.close();
      }
    });
  }

  for (final paused in [false, true]) {
    test(
        'Watch reopens the same effective route after network handoff, paused=$paused',
        () async {
      final handoff = _WatchNetworkHandoffFake(PlaybackNetworkRecovery.retry);
      player.networkHandoff = handoff;
      addTearDown(handoff.dispose);
      final video = cubit();
      try {
        await video.playVideo(false);
        await _flush();
        if (paused) video.pause();
        await _flush();
        nativePosition = 27000;
        await error(
            retryable: true,
            networkTransportFailure: true,
            errorPositionMs: nativePosition);
        await _flush();

        expect(handoff.calls, 1);
        expect(player.networkRefreshRequests.single.backendPlayback?.server,
            preferred);
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
        expect(sources, hasLength(2));
        expect(sources.last['uri'], '${sources.first['uri']}?fresh');
        expect(nativePosition, 27000);
        expect(nativePlaying, !paused);
        expect(video.state.video?.videoId, 'video');
      } finally {
        await video.close();
      }
    });
  }

  test('Watch leaves a persistent default-network outage actionable', () async {
    final handoff = _WatchNetworkHandoffFake(PlaybackNetworkRecovery.offline);
    player.networkHandoff = handoff;
    addTearDown(handoff.dispose);
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      await error(retryable: true, networkTransportFailure: true);
      await _flush();
      expect(handoff.calls, 1);
      expect(player.state.mediaEvent.state, MediaState.error);
      expect(
          player.playbackFailureReason, PlaybackFailureReason.networkOffline);
      expect(player.networkRefreshRequests, isEmpty);
      expect(player.refreshRequests, isEmpty);
      expect(retryService.retriedVideos, isEmpty);
      expect(sources, hasLength(1));
    } finally {
      await video.close();
    }
  });

  test('Watch retains ordinary recovery for actual server errors', () async {
    final handoff = _WatchNetworkHandoffFake(PlaybackNetworkRecovery.retry);
    player.networkHandoff = handoff;
    addTearDown(handoff.dispose);
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      await error(retryable: true);
      await _flush();
      expect(handoff.calls, 0);
      expect(player.networkRefreshRequests, isEmpty);
      expect(player.refreshRequests, hasLength(1));
    } finally {
      await video.close();
    }
  });

  test('retired Watch network handoff cannot reopen after a skip', () async {
    final handoff = _WatchNetworkHandoffFake(PlaybackNetworkRecovery.retry)
      ..held = Completer<void>();
    player.networkHandoff = handoff;
    addTearDown(handoff.dispose);
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      await error(retryable: true, networkTransportFailure: true);
      await _flush();
      await error(retryable: true, networkTransportFailure: true);
      await _flush();
      expect(handoff.calls, 1);

      final replacement = _video('next', BackendPlayback(preferred));
      player.emit(player.state.copyWith(currentlyPlaying: replacement));
      video.switchVideo(replacement);
      await _flush();
      handoff.held!.complete();
      await _flush();

      expect(player.networkRefreshRequests, isEmpty);
      expect(player.refreshRequests, isEmpty);
      expect(sources, hasLength(2));
      expect(sources.last['uri'], contains('/next-'));
    } finally {
      if (!handoff.held!.isCompleted) handoff.held!.complete();
      await video.close();
    }
  });
  test('Watch releases its decoder after Android detaches the activity',
      () async {
    final video = cubit();
    await video.playVideo(false);
    expect(nativePlaying, isTrue);
    final releaseAttempt = Completer<void>();
    messenger.setMockMessageHandler(wakelock, (_) async {
      if (!releaseAttempt.isCompleted) releaseAttempt.complete();
      // R8 renames the native exception class in signed Android releases.
      return const StandardMessageCodec().encodeMessage(
          ['j', 'K1.j: wakelock requires a foreground activity', null]);
    });
    await video.close();
    await releaseAttempt.future;
    await _flush();
    expect(video.isClosed, isTrue);
    expect(video.videoController, isNull);
    expect(nativePlaying, isFalse);
  });

  test('Watch reports an unexpected wake-lock failure during cleanup',
      () async {
    final diagnostics = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = diagnostics.add;
    try {
      messenger.setMockMessageHandler(
          wakelock,
          (_) async => const StandardMessageCodec().encodeMessage(
              ['unexpected', 'Unrelated platform failure', null]));
      await cubit().close();
      await _flush();
    } finally {
      FlutterError.onError = previous;
    }
    expect(
        diagnostics.single.exception,
        isA<PlatformException>()
            .having((error) => error.code, 'code', 'unexpected'));
  });

  test('Watch keeps Nadeko advice for a Music-only unavailable response', () {
    final failure = RecordingPlaybackFailure(
        error: InvidiousServiceError('Server error',
            statusCode: 500, errorCode: 'This video is unavailable'),
        instance: const Server(id: 'nadeko', url: 'https://inv.nadeko.net'),
        stage: RecordingFailureStage.metadata);
    expect(failure.showsNadekoAdvice, isTrue);
    expect(failure.offersNadekoInstanceChoice, isTrue);
  });

  for (final (duringStartup, listed, marked, knownOrigin) in [
    (true, true, true, true),
    (false, false, true, true),
    (false, true, false, true),
    (false, true, false, false),
  ]) {
    test(
        'Watch Nadeko advice uses the attempted origin (startup=$duringStartup, listed=$listed, marked=$marked, knownOrigin=$knownOrigin)',
        () async {
      final origin = knownOrigin
          ? preferred.copyWith(url: 'https://inv.nadeko.net')
          : preferred;
      await db.upsertServer(origin);
      await db.useServer(origin);
      final recording =
          _video('video', BackendPlayback(origin)).copyWith(isListed: listed);
      final uri = '${origin.url}/videoplayback?itag=18';
      recording.formatStreams!.single.url = uri;
      player.emit(player.state.copyWith(
          currentlyPlaying: recording, videos: [recording], isHidden: false));
      final video = _VideoWithoutAutostart(
          VideoPlayerState(
              video: recording,
              colors: ColorScheme.fromSeed(seedColor: Colors.blue),
              overFlowTextColor: Colors.white,
              key: GlobalKey()),
          player,
          settings);
      try {
        if (duringStartup) {
          failedUrls[uri] = false;
          blockedInstanceRetryUrls.add(uri);
          nadekoRefusedUrls.add(uri);
        }
        await video.playVideo(false);
        if (!duringStartup) {
          expect(nativePlaying, isTrue);
          await error(
              retryable: false,
              instanceRetryDisallowed: true,
              nadekoMediaRefused: marked);
        }
        await _flush();
        expect(player.playbackFailureReason,
            marked ? PlaybackFailureReason.nadekoMediaRefused : isNull);
        final failure = player.recordingPlaybackFailure;
        if (knownOrigin) {
          expect(failure?.stage, RecordingFailureStage.video);
          expect(failure?.instance?.url, origin.url);
          expect(failure?.showsNadekoAdvice, !marked);
          expect(failure?.offersNadekoInstanceChoice, isTrue);
        } else {
          expect(failure?.showsNadekoAdvice, isNot(true));
        }
        expect(player.canChangePlaybackInstance, listed);
        expect(nativePlaying, isFalse);
        expect(sources, hasLength(1));
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        await video.close();
      }
    });
  }

  Future<({Video current, Video remote, String uri})> savedVideo(
      {bool metadataFree = false,
      bool document = false,
      Server? account,
      String videoId = 'video'}) async {
    final owner = account ?? preferred;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final documents =
        await Directory.systemTemp.createTemp('videre-video-saved-source-');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(pathProvider, null);
      await documents.delete(recursive: true);
    });
    final audio = AdaptiveFormat(
        null,
        '128000',
        null,
        '${owner.url}/videoplayback?itag=251&sig=audio',
        '251',
        'audio/webm; codecs="opus"',
        '12345',
        '1700000000000',
        'RECTANGULAR',
        'webm',
        'opus',
        null,
        null,
        audioTrack: const AudioTrack(
            id: 'en.1', displayName: 'English', audioIsDefault: true));
    final rendition = AdaptiveFormat(
        null,
        '1000000',
        null,
        '${owner.url}/videoplayback?itag=248&sig=video',
        '248',
        'video/webm; codecs="vp9"',
        '54321',
        '1700000000000',
        'RECTANGULAR',
        'webm',
        'vp9',
        '1080p',
        '1080');
    final remote = _video(videoId, BackendPlayback(owner))
        .copyWith(adaptiveFormats: [audio, rendition]);
    final proof = DownloadPlaybackProvenance.create(
        video: remote,
        server: owner,
        audioOnly: false,
        container: DownloadContainer.webm,
        audio: audio,
        videoFormat: rendition,
        byteLength: 32100,
        sha256: 'a' * 64)!;
    const tree = 'content://documents/tree/primary%3AVidere';
    final download = DownloadedVideo(
        videoId: videoId,
        title: 'Saved video',
        profileId: owner.profileId,
        accountId: owner.accountId,
        lengthSeconds: 60,
        quality: '1080p',
        downloadComplete: true,
        container: DownloadContainer.webm,
        playbackProvenance: proof,
        storageUri:
            document ? '$tree/document/primary%3AVidere%2Fvideo.webm' : null,
        folderUri: document ? tree : null);
    await db.upsertDownload(download);
    final path = await download.effectivePath;
    final uri = document ? path : Uri.file(path).toString();
    final current = metadataFree
        ? (await prepareDownloadedPlaybackVideo(
            database: db,
            video: Video(videoId: videoId, queueEntryId: 'saved-entry'),
            server: owner,
            audioOnly: false,
            requireSelectedAccount: account == null,
            isCurrent: () => true))!
        : remote;
    return (current: current, remote: remote, uri: uri);
  }

  for (final savedOnPin in [false, true]) {
    test(
        'Watch handoff respects download ownership on its pinned instance '
        '(savedOnPin=$savedOnPin)', () async {
      const pinned = Server(id: 'watch-pin', url: 'https://watch.example');
      await db.upsertServer(pinned);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(pinned)));
      final saved =
          await savedVideo(document: true, account: savedOnPin ? pinned : null);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final handoff = BackendPlayback(plan.primary, activityRoute: plan)
        ..allowInitialPlaybackHandoff();
      final video = Video(
          videoId: saved.remote.videoId,
          isListed: true,
          playbackConnection: handoff,
          playbackSourceId: Object(),
          dashUrl: '${pinned.url}/manifest.mpd');
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);

      await player.playVideo([video], audio: false);

      final mounted = player.state.currentlyPlaying!;
      expect(mounted.playbackConnection?.server.accountId, pinned.accountId);
      expect(mounted.playbackConnection?.activityRoute, same(plan));
      expect(mounted.downloadPlaybackOnly, savedOnPin);
      expect((await db.getCurrentlySelectedServer()).accountId,
          preferred.accountId);
    });
  }

  test('a saved Watch handoff follows a changed Video primary and backup',
      () async {
    final saved = await savedVideo(
        metadataFree: true, document: true, videoId: 'recording01');
    Future<void> pin(Server primary, {Server? backup}) =>
        InstanceActivityPreferences.save(
            db,
            InstanceActivity.video,
            InstanceActivityPreference(
                primaryChoice: InstanceActivityPreferences.choiceId(primary),
                backups: [
                  if (backup != null)
                    InstanceActivityPreferences.choiceId(backup)
                ]));
    await pin(preferred);
    final old = await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
        publicContent: true);
    final video = saved.current.copyWith(
        isListed: true,
        playbackConnection: BackendPlayback(old.primary, activityRoute: old)
          ..allowInitialPlaybackHandoff());
    const primary = Server(id: 'new-primary', url: 'https://new.example');
    const backup = Server(id: 'new-backup', url: 'https://backup.example');
    await db.upsertServer(primary);
    await db.upsertServer(backup);
    await pin(primary, backup: backup);
    final origins = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (request.url.path != '/api/v1/videos/${video.videoId}') {
        return http.Response('[]', 200, request: request, headers: headers);
      }
      final origin = request.url.origin;
      origins.add(origin);
      return origin == backup.url
          ? http.Response(
              jsonEncode(Video(
                      videoId: video.videoId,
                      isListed: true,
                      dashUrl: '${backup.url}/manifest.mpd')
                  .toJson()),
              200,
              request: request,
              headers: headers)
          : http.Response('{"error":"Temporarily unavailable"}', 503,
              request: request, headers: headers);
    });
    addTearDown(client.close);
    service = Service(httpClient: client, wait: (_) async {});
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);

    await player.playVideo([video], audio: false);

    expect(origins, [primary.url, primary.url, backup.url]);
    final mounted = player.state.currentlyPlaying!;
    expect(mounted.playbackConnection?.server.accountId, backup.accountId);
    expect(mounted.downloadPlaybackOnly, isFalse);
  });

  _VideoWithoutAutostart savedCubit(Video current) {
    player.emit(player.state.copyWith(currentlyPlaying: current));
    return _VideoWithoutAutostart(
        VideoPlayerState(
            video: current,
            colors: ColorScheme.fromSeed(seedColor: Colors.blue),
            overFlowTextColor: Colors.white,
            key: GlobalKey()),
        player,
        settings);
  }

  for (final lateMetadata in [false, true]) {
    test(
        'Watch retains legacy download chapters from ${lateMetadata ? 'late Details' : 'known'} metadata',
        () async {
      final saved =
          await savedVideo(metadataFree: lateMetadata, document: true);
      final download = db.getDownloadByVideoId(saved.remote.videoId)!;
      expect(download.chapters, isNull);
      final online = saved.remote
          .copyWith(description: '0:00 Introduction\n0:30 Chapter two');
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      await player
          .playVideo([lateMetadata ? saved.current : online], audio: false);
      final mounted = player.state.currentlyPlaying!;
      final command = player.state.mediaCommand;
      expect(mounted.downloadPlaybackOnly, isTrue);
      if (lateMetadata) {
        expect(player.watchChapters, isEmpty);
        await player.rememberWatchDownloadChapters(
            online.copyWith(lengthSeconds: 59), download);
        expect(db.getDownloadByVideoId(download.videoId)?.chapters, isNull);
        expect(player.watchChapters, isEmpty);
        await player.rememberWatchDownloadChapters(online, download);
        expect(player.state.currentlyPlaying!.playbackSourceId,
            same(mounted.playbackSourceId));
        expect(player.state.mediaCommand, same(command));
      }
      expect(player.watchChapters.map((chapter) => chapter.title),
          ['Introduction', 'Chapter two']);
      await _flush();
      expect(db.getDownloadByVideoId(download.videoId)?.chapters?.last.start,
          const Duration(seconds: 30));

      final video = savedCubit(player.state.currentlyPlaying!);
      try {
        await video.playVideo(false);
        await _flush();
        expect(sources.single['uri'], saved.uri);
      } finally {
        await video.close();
      }
    });
  }

  Video onlineQualities(Video remote) => remote.copyWith(
        dashUrl: 'https://instance.example/manifest.mpd',
        formatStreams: [
          for (final height in [360, 720])
            FormatStream(
                'https://instance.example/video-$height.mp4',
                '$height',
                'video/mp4',
                'medium',
                'mp4',
                'h264',
                '${height}p',
                '${height}p',
                '1280x$height'),
        ],
        adaptiveFormats: [
          ...remote.adaptiveFormats!,
          AdaptiveFormat.fromJson({
            ...remote.adaptiveFormats!.last.toJson(),
            'qualityLabel': '1440p',
            'resolution': '1440',
            'itag': '271',
            'url':
                'https://instance.example/videoplayback?itag=271&sig=fixture',
          }),
        ],
      );

  test(
      'saved quality metadata is optional and never replaces the local decoder',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    final held = retryService.heldQualityMetadata = Completer<void>();
    retryService.qualityMetadata = onlineQualities(saved.remote);
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      expect(video.getVideoTracks(), ['1080p']);
      expect(retryService.qualityMetadataCalls, 0);
      final preparing = video.prepareVideoTracks();
      final duplicate = video.prepareVideoTracks();
      await _flush();
      expect(retryService.qualityMetadataCalls, 1);
      expect(sources.single['uri'], saved.uri);
      expect(nativePlaying, isTrue);
      held.complete();
      expect(await preparing, isTrue);
      expect(await duplicate, isTrue);
      expect(video.getVideoTracks(), ['1440p', '1080p', '720p', '360p']);
      expect(sources, hasLength(1));
      expect(player.refreshRequests, isEmpty);
      expect(video.state.video, same(saved.current));
      expect(player.state.currentlyPlaying, same(saved.current));
      await video.selectVideoTrack(video.getVideoTracks().indexOf('1080p'));
      expect(sources, hasLength(1),
          reason: 'Choosing the current saved rendition is a no-op');
    } finally {
      if (!held.isCompleted) held.complete();
      await video.close();
    }
  });

  test(
      'saved quality selection uses admitted network sources with latest paused seek',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    retryService.qualityMetadata = onlineQualities(saved.remote);
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      expect(await video.prepareVideoTracks(), isTrue);
      video.pause();
      await video.seek(const Duration(seconds: 23));
      final previousPlays = playCalls;
      await video.selectVideoTrack(video.getVideoTracks().indexOf('720p'));
      await _flush();
      expect(sources.map((source) => source['uri']),
          [saved.uri, 'https://instance.example/video-720.mp4']);
      expect(sources.last['initialPositionMs'], 23000);
      expect((sources.last['playbackCache'] as Map?)?['download'], isNull);
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlays);
      expect(player.refreshRequests, isEmpty);
      expect(player.state.currentlyPlaying, same(saved.current));
    } finally {
      await video.close();
    }
  });

  test(
      'failed online quality restores the healthy saved rendition without a refresh loop',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    retryService.qualityMetadata = onlineQualities(saved.remote);
    failedUrls['https://instance.example/video-720.mp4'] = false;
    var failures = 0;
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      expect(await video.prepareVideoTracks(), isTrue);
      video.pause();
      await video.seek(const Duration(seconds: 23));
      await video.selectVideoTrack(video.getVideoTracks().indexOf('720p'),
          onQualityFailure: () => failures++);
      await _flush();
      expect(sources.map((source) => source['uri']),
          [saved.uri, 'https://instance.example/video-720.mp4', saved.uri]);
      expect(sources.last['initialPositionMs'], 23000);
      expect((sources.last['playbackCache'] as Map)['download'], isNotNull);
      expect(nativePlaying, isFalse);
      expect(failures, 1);
      expect(player.state.mediaEvent.state, isNot(MediaState.error));
      expect(player.refreshRequests, isEmpty);
      expect(retryService.qualityMetadataCalls, 1);
    } finally {
      await video.close();
    }
  });

  for (final admitted in [true, false]) {
    test(
        'online quality playback failure ${admitted ? 'restores saved playback' : 'cannot restore across changed credentials'}',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      retryService.qualityMetadata = onlineQualities(saved.remote);
      var failures = 0;
      try {
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();
        expect(await video.prepareVideoTracks(), isTrue);
        await video.selectVideoTrack(video.getVideoTracks().indexOf('720p'),
            onQualityFailure: () => failures++);
        await _flush();
        expect(sources, hasLength(2));
        video.pause();
        await video.seek(const Duration(seconds: 31));
        if (!admitted) {
          await db.upsertServer(preferred
              .copyWith(customHeaders: {'X-Account': 'changed'}, inUse: true));
        }
        await error(retryable: false);
        await _flush();
        expect(sources, hasLength(admitted ? 3 : 2));
        if (admitted) {
          expect(sources.last['uri'], saved.uri);
          expect(sources.last['initialPositionMs'], 31000);
          expect(nativePlaying, isFalse);
          expect(failures, 1);
          expect(player.state.mediaEvent.state, isNot(MediaState.error));
        } else {
          expect(failures, 0);
          expect(player.state.mediaEvent.state, MediaState.error);
        }
        expect(player.refreshRequests, isEmpty);
        expect(retryService.qualityMetadataCalls, 1);
      } finally {
        await video.close();
      }
    });
  }

  test(
      'saved quality metadata failure keeps the local source playable and can retry',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    retryService.qualityMetadataError = const SocketException('Offline');
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      expect(await video.prepareVideoTracks(), isFalse);
      expect(sources.single['uri'], saved.uri);
      expect(video.getVideoTracks(), ['1080p']);
      expect(nativePlaying, isTrue);
      expect(player.state.mediaEvent.state, isNot(MediaState.error));
      retryService.qualityMetadataError = null;
      retryService.qualityMetadata = onlineQualities(saved.remote);
      expect(await video.prepareVideoTracks(), isTrue);
      expect(retryService.qualityMetadataCalls, 2);
    } finally {
      await video.close();
    }
  });

  for (final change in ['credentials', 'proxy', 'playback']) {
    test('late saved quality metadata cannot outlive $change changes',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      final held = retryService.heldQualityMetadata = Completer<void>();
      retryService.qualityMetadata = onlineQualities(saved.remote);
      try {
        await video.playVideo(false);
        await _flush();
        final preparing = video.prepareVideoTracks();
        await _flush();
        if (change == 'credentials') {
          await db.upsertServer(preferred
              .copyWith(customHeaders: {'X-Account': 'changed'}, inUse: true));
        } else if (change == 'proxy') {
          await NetworkProxy.instance
              .initialize(saved: '{}', configureNative: false);
        } else {
          await video.stopForProxyChange();
        }
        held.complete();
        expect(await preparing, isFalse);
        expect(video.getVideoTracks(), isNot(contains('1440p')));
        expect(sources, hasLength(1));
      } finally {
        if (!held.isCompleted) held.complete();
        await video.close();
      }
    });
  }

  test(
      'prepared saved quality cannot select a source after account admission changes',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    retryService.qualityMetadata = onlineQualities(saved.remote);
    try {
      await video.playVideo(false);
      await _flush();
      expect(await video.prepareVideoTracks(), isTrue);
      await db.upsertServer(preferred
          .copyWith(customHeaders: {'X-Account': 'changed'}, inUse: true));
      await video.selectVideoTrack(video.getVideoTracks().indexOf('720p'));
      await _flush();
      expect(sources.single['uri'], saved.uri);
    } finally {
      await video.close();
    }
  });

  for (final toggle in [false, true]) {
    test(
        'saved video can ${toggle ? 'enable DASH' : 'select an adaptive quality'} without losing paused position',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      retryService.httpClient.close();
      service = retryService = _RetryService(
          httpClient:
              MockClient((_) async => http.Response(_staticDashManifest, 200)))
        ..qualityMetadata = onlineQualities(saved.remote);
      try {
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();
        expect(await video.prepareVideoTracks(), isTrue);
        video.pause();
        await video.seek(const Duration(seconds: 26));
        if (toggle) {
          await video.toggleDash();
        } else {
          await video.selectVideoTrack(video.getVideoTracks().indexOf('1440p'));
        }
        await _flush();
        expect(sources, hasLength(2));
        expect(sources.last['formatHint'], 'dash');
        expect(sources.last['initialPositionMs'], 26000);
        if (!toggle) expect(sources.last['initialDashHeight'], 1440);
        expect(nativePlaying, isFalse);
        expect(player.refreshRequests, isEmpty);
      } finally {
        await video.close();
      }
    });
  }

  for (final duringSetup in [true, false]) {
    test(
        'native quality refusal restores only the saved rendition, setup=$duringSetup',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      var requests = 0;
      retryService.httpClient.close();
      service = retryService = _RetryService(httpClient: MockClient((_) async {
        requests++;
        return http.Response(_staticDashManifest, 200);
      }))
        ..qualityMetadata = onlineQualities(saved.remote);
      var failures = 0;
      try {
        await video.playVideo(false);
        await _flush();
        expect(await video.prepareVideoTracks(), isTrue);
        video.pause();
        await video.seek(const Duration(seconds: 27));
        if (duringSetup) nextSetupRefusal = 403;
        await video.selectVideoTrack(video.getVideoTracks().indexOf('1440p'),
            onQualityFailure: () => failures++);
        if (!duringSetup) {
          await _flush();
          await error(
              retryable: false,
              instanceRetryDisallowed: true,
              refusalStatus: 403);
        }
        await _flush();
        expect(sources, hasLength(3));
        expect(sources.first['uri'], saved.uri);
        expect(sources[1]['formatHint'], 'dash');
        expect(sources.last['uri'], saved.uri);
        expect(sources.last['initialPositionMs'], 27000);
        expect(failures, 1);
        expect(requests, 1);
        expect(nativePlaying, isFalse);
        expect(player.playbackStatus, isNot(MediaState.error));
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        await video.close();
      }
    });
  }

  for (final status in [401, 403, 429]) {
    test('DASH $status refusal restores only the admitted saved rendition',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      var requests = 0;
      retryService.httpClient.close();
      service = retryService = _RetryService(httpClient: MockClient((_) async {
        requests++;
        return http.Response('Refused', status);
      }))
        ..qualityMetadata = onlineQualities(saved.remote);
      var failures = 0;
      try {
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();
        expect(await video.prepareVideoTracks(), isTrue);
        video.pause();
        await video.seek(const Duration(seconds: 27));
        await video.selectVideoTrack(video.getVideoTracks().indexOf('1440p'),
            onQualityFailure: () => failures++);
        await _flush();
        expect(sources.map((source) => source['uri']), [saved.uri, saved.uri]);
        expect(sources.last['initialPositionMs'], 27000);
        expect(nativePlaying, isFalse);
        expect(failures, 1);
        expect(requests, 1);
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
        expect(player.state.mediaEvent.state, isNot(MediaState.error));
      } finally {
        await video.close();
      }
    });
  }

  test(
      'failed saved rollback after a DASH refusal cannot make another network request',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    var requests = 0;
    retryService.httpClient.close();
    service = retryService = _RetryService(httpClient: MockClient((_) async {
      requests++;
      return http.Response('Refused', 403);
    }))
      ..qualityMetadata = onlineQualities(saved.remote);
    try {
      await video.playVideo(false);
      await _flush();
      expect(await video.prepareVideoTracks(), isTrue);
      failedUrls[saved.uri] = true;
      await video.selectVideoTrack(video.getVideoTracks().indexOf('1440p'));
      await _flush();
      expect(sources.map((source) => source['uri']), [saved.uri, saved.uri]);
      expect(requests, 1);
      expect(player.refreshRequests, isEmpty);
      expect(retryService.retriedVideos, isEmpty);
      expect(player.state.mediaEvent.state, MediaState.error);
    } finally {
      await video.close();
    }
  });

  test('returning to saved quality retires the pending DASH lookup', () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    final response = Completer<http.Response>();
    final paths = <String>[];
    retryService.httpClient.close();
    service = retryService = _RetryService(httpClient: MockClient((req) async {
      paths.add(req.url.path);
      if (paths.length == 1) return response.future;
      return http.Response(_staticDashManifest, 200, request: req);
    }))
      ..qualityMetadata = onlineQualities(saved.remote);
    try {
      await video.playVideo(false);
      await _flush();
      expect(await video.prepareVideoTracks(), isTrue);
      await video.selectVideoTrack(video.getVideoTracks().indexOf('1440p'));
      await _flush();
      expect(paths, ['/manifest.mpd']);
      expect(sources.single['uri'], saved.uri);

      await video.selectVideoTrack(video.getVideoTracks().indexOf('1080p'));
      await _flush();
      expect(video.getVideoTracks(), contains('1440p'));
      response.complete(http.Response('No check ID.', 400));
      await _flush();
      expect(paths, ['/manifest.mpd'],
          reason: 'The abandoned quality must not request a signed Watch URL.');
      expect(sources.map((source) => source['uri']), [saved.uri, saved.uri]);
      expect(player.state.mediaEvent.state, isNot(MediaState.error));
    } finally {
      if (!response.isCompleted) response.complete(http.Response('', 200));
      await video.close();
    }
  });

  for (final change in ['generation', 'credentials']) {
    test(
        'late DASH refusal cannot restore saved playback after $change changes',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      final response = Completer<http.Response>();
      var requests = 0;
      retryService.httpClient.close();
      service = retryService = _RetryService(httpClient: MockClient((_) {
        requests++;
        return response.future;
      }))
        ..qualityMetadata = onlineQualities(saved.remote);
      var failures = 0;
      try {
        await video.playVideo(false);
        await _flush();
        expect(await video.prepareVideoTracks(), isTrue);
        await video.selectVideoTrack(video.getVideoTracks().indexOf('1440p'),
            onQualityFailure: () => failures++);
        await _flush();
        expect(requests, 1);
        if (change == 'generation') {
          await video.stopForProxyChange();
        } else {
          await db.upsertServer(preferred
              .copyWith(customHeaders: {'X-Account': 'changed'}, inUse: true));
        }
        response.complete(http.Response('Refused', 403));
        await _flush();
        expect(sources.single['uri'], saved.uri);
        expect(requests, 1);
        expect(failures, 0);
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
        expect(
            player.state.mediaEvent.state,
            change == 'generation'
                ? isNot(MediaState.error)
                : MediaState.error);
      } finally {
        if (!response.isCompleted) {
          response.complete(http.Response('Refused', 403));
        }
        await video.close();
      }
    });
  }

  for (final document in [false, true]) {
    test(
        'saved ${document ? 'SAF' : 'private'} video plays the whole local mux first',
        () async {
      final saved = await savedVideo(document: document);
      final video = savedCubit(saved.current);
      try {
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();
        expect(sources, hasLength(1));
        expect(sources.single['uri'], saved.uri);
        expect(sources.single['formatHint'], 'other');
        expect(sources.single['initialPositionMs'], 12000);
        final cache = sources.single['playbackCache'] as Map;
        final descriptor = cache['download'] as Map;
        expect(descriptor['uri'], saved.uri);
        expect(descriptor['remoteUri'], saved.remote.adaptiveFormats!.last.url);
        expect(descriptor['byteLength'], 32100);
        expect(descriptor['sha256'], 'a' * 64);
        expect(saved.uri, startsWith(document ? 'content:' : 'file:'));
        expect(nativePosition, 12000);
        expect(nativePlaying, isTrue);
        expect(retryService.metadataCalls, 0);
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        await video.close();
      }
    });
  }

  test('playback snapshots the profile backend retry limit', () async {
    final selector = BackendSelector('backend', [
      for (final id in ['a', 'b', 'c', 'd', 'e', 'f']) BackendOption(id, id)
    ]);
    final account = selector.withSelection(
        preferred.copyWith(backendSelector: selector), 'a');
    await db.upsertServer(account);
    await db.useServer(account);
    expect(PlaybackInstanceFallback.preference(db), isNull);

    Future<List<String>> attemptedBackends(
        {bool playback = true, bool music = false, int? changeLimitTo}) async {
      final attempted = <String>{};
      final client = MockClient((request) async {
        expect(request.url.origin, account.url);
        if (attempted.isEmpty && changeLimitTo != null) {
          await PlaybackInstanceFallback.saveBackendRetries(db, changeLimitTo);
        }
        attempted.add(request.headers['Cookie']!);
        return http.Response('{"error":"Backend unavailable"}', 502,
            request: request, headers: {'content-type': 'application/json'});
      });
      try {
        final api = Service(httpClient: client, wait: (_) async {});
        final load = music ? api.getMusicVideo : api.getVideo;
        await expectLater(
            load('recording01',
                loadObserver: playback
                    ? VideoLoadObserver(isCurrent: () => true, onRetry: () {})
                    : null),
            throwsA(isA<InvidiousServiceError>()));
      } finally {
        client.close();
      }
      return attempted.toList();
    }

    const usual = ['backend=a', 'backend=b', 'backend=c'];
    expect(PlaybackInstanceFallback.backendRetries(db), 2);
    expect(await attemptedBackends(), usual);

    await PlaybackInstanceFallback.saveBackendRetries(db, 4);
    expect(await attemptedBackends(music: true, changeLimitTo: 0),
        [...usual, 'backend=d', 'backend=e']);
    expect(PlaybackInstanceFallback.backendRetries(db), 0);
    expect(await attemptedBackends(), ['backend=a']);
    expect(await attemptedBackends(playback: false), usual);
    final manual = BackendPlayback.manual(
        await db.getCurrentlySelectedServer(), 'c',
        backendRetries: PlaybackInstanceFallback.backendRetries(db));
    expect(manual.label, 'c');
    expect(manual.next(), isNull);
  });

  for (final (label, firstMissing, nextMissing) in [
    ('after both decoder opens fail', false, false),
    ('when neither first instance advertises a playable rendition', true, true),
    (
      'when the decoder fails and the first backup has no rendition',
      false,
      true
    ),
  ]) {
    test('Watch admits two ordered backups at the intended position $label',
        () async {
      const first = Server(
          id: 'activity-a',
          url: 'https://first.example',
          customHeaders: {'X-Activity-Account': 'A'});
      const next = Server(
          id: 'activity-b',
          url: 'https://second.example',
          customHeaders: {'X-Activity-Account': 'B'});
      const last = Server(
          id: 'activity-c',
          url: 'https://third.example',
          customHeaders: {'X-Activity-Account': 'C'});
      for (final server in [first, next, last]) {
        await db.upsertServer(server);
      }
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(first),
              backups: [
                InstanceActivityPreferences.choiceId(next),
                InstanceActivityPreferences.choiceId(last),
              ]));
      const id = 'recording01';
      final requests = <(String, String?)>[];
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/videos/$id');
        requests
            .add((request.url.origin, request.headers['X-Activity-Account']));
        final missing = request.url.origin == first.url && firstMissing ||
            request.url.origin == next.url && nextMissing;
        final video =
            _video(id, null).copyWith(adaptiveFormats: [], formatStreams: [
          if (!missing)
            FormatStream('${request.url.origin}/media.mp4', '18', 'video/mp4',
                'medium', 'mp4', 'h264', '360p', '360p', '640x360'),
        ]);
        return http.Response(jsonEncode(video.toJson()), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final primary = await service.getActivityVideo(id, plan);
      failedUrls['${first.url}/media.mp4'] = true;
      failedUrls['${next.url}/media.mp4'] = true;
      player.emit(
          player.state.copyWith(currentlyPlaying: primary, isHidden: false));
      final controller = _VideoWithoutAutostart(
          VideoPlayerState(
              video: primary,
              colors: ColorScheme.fromSeed(seedColor: Colors.blue),
              overFlowTextColor: Colors.white,
              key: GlobalKey()),
          player,
          settings);
      try {
        await controller.playVideo(false, startAt: const Duration(seconds: 23));
        await _flush();
        expect(requests, [(first.url, 'A'), (next.url, 'B'), (last.url, 'C')]);
        expect(sources.map((source) => source['uri']), [
          if (!firstMissing) '${first.url}/media.mp4',
          if (!nextMissing) '${next.url}/media.mp4',
          '${last.url}/media.mp4',
        ]);
        expect(sources.last['initialPositionMs'], 23000);
        expect(nativePlaying, isTrue);
        expect(player.state.currentlyPlaying!.videoId, id);
        expect(
            player.state.currentlyPlaying!.playbackConnection!.server.accountId,
            last.accountId);
        expect((await db.getCurrentlySelectedServer()).accountId,
            preferred.accountId);
        expect(plan.hasBackups, isFalse);
        final listen = await resolveAudioPlaybackSources(
            video: player.state.currentlyPlaying,
            offlineVideo: null,
            watchAudio: (trackId: null, progressiveUrl: null),
            sessionId: 'listen-handoff',
            isCurrent: () => true);
        final audio = listen!.sources.single as UriAudioSource;
        expect(audio.uri.toString(), '${last.url}/media.mp4');
        expect(audio.headers?['X-Activity-Account'], 'C');
        expect(requests, hasLength(3));
      } finally {
        await controller.close();
      }
    });
  }

  test('Watch metadata and backend recovery share the instance budget',
      () async {
    final primary = await db.getCurrentlySelectedServer();
    final backups = [
      for (final label in ['one', 'two', 'three'])
        Server(id: label, url: 'https://$label.example'),
    ];
    for (final account in backups) {
      await db.upsertServer(account);
    }
    await PlaybackInstanceFallback.saveBackendRetries(db, 4);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
          backups: backups.map(InstanceActivityPreferences.choiceId),
        ));
    const id = 'recording01';
    final destinations = <String>[];
    final client = MockClient((request) async {
      destinations.add(request.url.origin);
      return http.Response('{"error":"Temporarily unavailable"}', 503,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, wait: (_) async {});
    final plan = await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
        publicContent: true);
    BackendPlayback? request;
    await expectLater(
        api.getActivityVideo(id, plan,
            onBackendRequest: (value) => request = value),
        throwsA(isA<InvidiousServiceError>()));
    final selection =
        Video(videoId: id, isListed: true, playbackConnection: request);
    expect(
        await api.fetchPlaybackInstanceFallback(selection,
            isCurrent: () => true),
        isNull);
    expect(
        await api.fetchPlaybackInstanceFallback(selection,
            isCurrent: () => true),
        isNull);
    expect(destinations, [
      for (var i = 0; i < 4; i++) primary.url,
      backups[0].url,
      backups[1].url,
    ]);
  });

  test('backups on cooldown do not consume playback attempts', () async {
    final primary = await db.getCurrentlySelectedServer();
    const coolingFirst =
        Server(id: 'cooling-first', url: 'https://one.example');
    const coolingSecond =
        Server(id: 'cooling-second', url: 'https://two.example');
    const healthy = Server(id: 'healthy', url: 'https://three.example');
    const backups = [coolingFirst, coolingSecond, healthy];
    for (final backup in backups) {
      await db.upsertServer(backup);
    }
    await PlaybackInstanceFallback.saveBackendRetries(db, 4);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            backups: backups.map(InstanceActivityPreferences.choiceId)));

    const id = 'recording01';
    final destinations = <String>[];
    final client = MockClient((request) async {
      final origin = request.url.origin;
      destinations.add(origin);
      const headers = {'content-type': 'application/json'};
      if (origin == healthy.url) {
        return http.Response(jsonEncode(_video(id, null).toJson()), 200,
            request: request, headers: headers);
      }
      if (origin == primary.url) {
        return http.Response('{"error":"Temporarily unavailable"}', 503,
            request: request, headers: headers);
      }
      return http.Response('{"error":"Too many requests"}', 429,
          request: request, headers: {...headers, 'retry-after': '60'});
    });
    addTearDown(client.close);
    final api = Service(
        httpClient: client, now: () => DateTime.utc(2026), wait: (_) async {});
    for (final cooling in [coolingFirst, coolingSecond]) {
      final warmup = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: false, originatingAccount: cooling);
      await expectLater(
          api.getActivityVideo(id, warmup),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 429)));
    }
    expect(destinations, [coolingFirst.url, coolingSecond.url]);
    destinations.clear();

    final plan = await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
        publicContent: true);
    BackendPlayback? request;
    await expectLater(
        api.getActivityVideo(id, plan,
            onBackendRequest: (value) => request = value),
        throwsA(isA<InvidiousServiceError>()));
    final selection =
        Video(videoId: id, isListed: true, playbackConnection: request);
    final recovered = await api.fetchPlaybackInstanceFallback(selection,
        isCurrent: () => true);

    expect(
        destinations, [for (var i = 0; i < 4; i++) primary.url, healthy.url]);
    expect(recovered?.playbackConnection?.server.accountId, healthy.accountId);
  });

  for (final activity in [InstanceActivity.music, InstanceActivity.video]) {
    for (final status in [503, 403]) {
      test('ranked ${activity.name} backups after HTTP $status', () async {
        const first = Server(id: 'a-ranked', url: 'https://one.example');
        const duplicate = Server(id: 'b-ranked', url: 'https://one.example/b');
        const healthy = Server(id: 'c-ranked', url: 'https://two.example');
        for (final account in [first, duplicate, healthy]) {
          await db.upsertServer(account);
        }
        await InstanceActivityPreferences.save(
            db,
            activity,
            InstanceActivityPreference(
                backups: [InstanceActivityPreferences.rankedSaved]));
        final plan = await ActivityInstanceRoute.resolve(db, activity,
            publicContent: true);
        const id = 'recording01';
        final destinations = <String>[];
        final client = MockClient((request) async {
          destinations.add(request.url.origin);
          final failed = request.url.origin == first.url;
          return http.Response(
              failed
                  ? '{"error":"Request failed"}'
                  : jsonEncode(_video(id, null).toJson()),
              failed ? status : 200,
              request: request,
              headers: {'content-type': 'application/json'});
        });
        addTearDown(client.close);
        final api = Service(httpClient: client, wait: (_) async {});
        final original = await api.getActivityVideo(id, plan);
        destinations.clear();
        final recovery = api.fetchPlaybackInstanceFallback(
            original.copyWith(isListed: true),
            isCurrent: () => true);
        if (status == 403) {
          await expectLater(
              recovery,
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'status', 403)));
          expect(destinations, [first.url]);
        } else {
          final recovered = await recovery;
          expect(recovered?.playbackConnection?.server.accountId,
              healthy.accountId);
          expect(destinations, [first.url, healthy.url]);
        }
        expect(await db.getCurrentlySelectedServer(), plan.primary);
      });
    }
  }

  for (final (cooldownAfterOpening, named) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
        'Best saved skips a cooling instance '
        '(late=$cooldownAfterOpening, named=$named)', () async {
      final primary = await db.getCurrentlySelectedServer();
      const cooling = Server(id: 'a-ranked', url: 'https://one.example');
      const healthy = Server(id: 'b-ranked', url: 'https://two.example');
      const unused = Server(id: 'c-ranked', url: 'https://three.example');
      for (final backup in [cooling, healthy, unused]) {
        await db.upsertServer(backup);
      }
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              backups: [InstanceActivityPreferences.bestSaved]));

      const id = 'recording01';
      final destinations = <String>[];
      final client = MockClient((request) async {
        destinations.add(request.url.origin);
        const headers = {'content-type': 'application/json'};
        if (request.url.origin == cooling.url) {
          return http.Response('{"error":"Too many requests"}', 429,
              request: request, headers: {...headers, 'retry-after': '60'});
        }
        return http.Response(jsonEncode(_video(id, null).toJson()), 200,
            request: request, headers: headers);
      });
      addTearDown(client.close);
      final api = Service(
          httpClient: client,
          now: () => DateTime.utc(2026),
          wait: (_) async {});
      Future<void> coolBackup() async {
        final warmup = await ActivityInstanceRoute.resolve(
            db, InstanceActivity.video,
            publicContent: false, originatingAccount: cooling);
        await expectLater(
            api.getActivityVideo(id, warmup),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', 429)));
      }

      if (!cooldownAfterOpening) await coolBackup();
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true,
          recentlyFailed: api.backendHealth.hasRecentInstanceStartupFailure);
      final original = await api.getActivityVideo(id, plan);
      final request = original.playbackConnection!;
      final offered = named
          ? await api.savedRecordingBackupFor(request, videoId: id)
          : null;
      if (named) expect(offered?.accountId, cooling.accountId);
      if (cooldownAfterOpening) await coolBackup();
      destinations.clear();

      final publicVideo = original.copyWith(isListed: true);
      Future<Video?> recover() =>
          api.fetchPlaybackInstanceFallback(publicVideo, isCurrent: () => true);
      Future<Video?> openNamed(Server target) =>
          api.fetchRecordingOnSavedBackup(publicVideo,
              primary: primary, target: target, isCurrent: () => true);
      final Video? recovered;
      if (named) {
        expect(await openNamed(offered!), isNull);
        expect(destinations, isEmpty);
        final replacement =
            await api.savedRecordingBackupFor(request, videoId: id);
        expect(replacement?.accountId, healthy.accountId);
        recovered = await openNamed(replacement!);
      } else {
        recovered = await recover();
      }

      expect(destinations, [healthy.url]);
      expect(
          recovered?.playbackConnection?.server.accountId, healthy.accountId);
      expect(await recover(), isNull);
      expect(destinations, [healthy.url]);
      expect(await db.getCurrentlySelectedServer(), primary);
    });
  }

  for (final (label, isPublic, unbound, confirmed) in [
    ('public', true, false, false),
    ('confirmed Watch link', false, true, true),
    ('unconfirmed Watch link', false, true, false),
    ('account-bound', false, false, false),
  ]) {
    test('Best saved can recheck an initially empty $label route', () async {
      final primary = await db.getCurrentlySelectedServer();
      const backup = Server(id: 'ranked-backup', url: 'https://backup.example');
      await db.upsertServer(backup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              backups: [InstanceActivityPreferences.bestSaved]));

      const id = 'recording01';
      final destinations = <String>[];
      final client = MockClient((request) async {
        destinations.add(request.url.origin);
        return http.Response(jsonEncode(_video(id, null).toJson()), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      var clock = DateTime.utc(2026);
      final api = Service(httpClient: client, now: () => clock);
      api.backendHealth.recordInstanceStartupFailure(backup);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: isPublic,
          originatingAccount: isPublic || unbound ? null : primary,
          captureUnboundWatchRoute: unbound,
          recentlyFailed: api.backendHealth.hasRecentInstanceStartupFailure);
      expect(plan.backups, isEmpty);
      final original = await api.getActivityVideo(id, plan);
      destinations.clear();
      if (confirmed) plan.confirmPublicWatch();
      clock = clock.add(const Duration(minutes: 5));
      final eligible = isPublic || confirmed;
      if (eligible) {
        for (var attempt = 0; attempt < 4; attempt++) {
          expect(plan.reserveSameInstanceRetry(), isTrue);
        }
        expect(plan.reserveSameInstanceRetry(), isFalse);
      }

      final request = original.playbackConnection!;
      final recovered = await api.fetchPlaybackInstanceFallback(
          original.copyWith(isListed: true),
          isCurrent: () => true);
      expect(destinations, [if (eligible) backup.url]);
      expect(recovered?.playbackConnection?.server.accountId,
          eligible ? backup.accountId : isNull);
      expect(await api.savedRecordingBackupFor(request, videoId: id), isNull);
    });
  }

  test('opening a queued public video retries HTTP 500 on its backup',
      () async {
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    const backup = Server(id: 'queue-backup', url: 'https://backup.example');
    await db.upsertServer(backup);
    await InstanceActivityPreferences.save(
        db,
        InstanceActivity.video,
        InstanceActivityPreference(
            backups: [InstanceActivityPreferences.choiceId(backup)]));
    const id = 'recording01';
    final selected = Video(videoId: id, isListed: true, queueEntryId: 'queued');
    final requests = <String>[];
    final client = MockClient((request) async {
      const headers = {'content-type': 'application/json'};
      if (request.url.path != '/api/v1/videos/$id') {
        return http.Response('[]', 200, request: request, headers: headers);
      }
      final host = request.url.origin;
      requests.add(host);
      return host == backup.url
          ? http.Response(
              jsonEncode(_video(id, null).copyWith(
                  title: 'Loaded on backup', adaptiveFormats: []).toJson()),
              200,
              request: request,
              headers: headers)
          : http.Response('{"error":"Could not open this video"}', 500,
              request: request, headers: headers);
    });
    addTearDown(client.close);
    service = Service(httpClient: client, wait: (_) async {});

    await player.playVideo([selected], audio: false);

    expect(requests, [preferred.url, preferred.url, backup.url]);
    expect(player.state.currentQueueId, 'queued');
    expect(player.state.currentlyPlaying?.title, 'Loaded on backup');
    expect(player.state.currentlyPlaying?.playbackConnection?.server.accountId,
        backup.accountId);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, preferred.accountId);
  });

  for (final (transportFirst, allowOtherFailure, explicitRefusal) in [
    (true, false, false),
    (false, false, false),
    (false, true, false),
    (false, false, true),
  ]) {
    test(
        'Watch separates retryable video failures from access refusals '
        '(transport first: $transportFirst, other eligible: $allowOtherFailure, '
        'refusal: $explicitRefusal)', () async {
      const first = Server(id: 'video-primary', url: 'https://primary.example');
      const next = Server(id: 'video-backup', url: 'https://backup.example');
      await db.upsertServer(first);
      await db.upsertServer(next);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(first),
              backups: [InstanceActivityPreferences.choiceId(next)]));
      const id = 'recording01';
      const primaryFirst = 'https://primary.example/first.m3u8?local=true';
      const primarySecond = 'https://primary.example/second.mp4';
      const backupMedia = 'https://backup.example/backup.mp4';
      FormatStream stream(String url, String tag, String resolution) =>
          FormatStream(url, tag, 'video/mp4', 'medium', 'mp4', 'h264',
              resolution, resolution, '640x360');
      final requests = <String>[];
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/videos/$id');
        requests.add(request.url.origin);
        final backup = request.url.origin == next.url;
        final sources = [
          stream(backup ? backupMedia : primarySecond, '18', '360p')
        ];
        return http.Response(
            jsonEncode(_video(id, null)
                .copyWith(
                    hlsUrl: backup ? null : primaryFirst,
                    adaptiveFormats: [],
                    formatStreams: sources)
                .toJson()),
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.video,
          publicContent: true);
      final primary = await service.getActivityVideo(id, plan);
      failedUrls[primaryFirst] = transportFirst;
      failedUrls[primarySecond] = !transportFirst;
      if (allowOtherFailure) {
        instanceRetryableUrls
            .add(transportFirst ? primarySecond : primaryFirst);
      }
      if (explicitRefusal) {
        blockedInstanceRetryUrls
            .add(transportFirst ? primarySecond : primaryFirst);
      }
      player.emit(
          player.state.copyWith(currentlyPlaying: primary, isHidden: false));
      final controller = _VideoWithoutAutostart(
          VideoPlayerState(
              video: primary,
              colors: ColorScheme.fromSeed(seedColor: Colors.blue),
              overFlowTextColor: Colors.white,
              key: GlobalKey()),
          player,
          settings);
      try {
        await controller.playVideo(false);
        await _flush();
        expect(requests, [first.url, if (!explicitRefusal) next.url]);
        expect(sources.map((source) => source['uri']),
            [primaryFirst, primarySecond, if (!explicitRefusal) backupMedia]);
        expect(nativePlaying, !explicitRefusal);
      } finally {
        await controller.close();
      }
    });
  }

  test('reliability ranks retries without changing an admitted backup',
      () async {
    const first = Server(id: 'first-backup', url: 'https://one.example');
    const second = Server(id: 'second-backup', url: 'https://two.example');
    await db.upsertServer(first);
    await db.upsertServer(second);
    final selected = await db.getCurrentlySelectedServer();
    final accounts = await db.getServers();

    Future<void> observe(Server account,
        {int? backend, bool success = true}) async {
      final saved = Completer<void>();
      final before = PlaybackReliability.account(db, account).attempts;
      void changed() {
        if (!saved.isCompleted &&
            PlaybackReliability.account(db, account).attempts > before) {
          saved.complete();
        }
      }

      PlaybackReliability.revision.addListener(changed);
      try {
        PlaybackReliability.record(db, account,
            backendIndex: backend, success: success);
        await saved.future.timeout(const Duration(seconds: 2));
      } finally {
        PlaybackReliability.revision.removeListener(changed);
      }
    }

    await observe(selected, backend: 2);
    final route = BackendPlayback(selected, reliabilityOwner: db);
    expect(route.label, 'Backend A');
    expect(route.next()?.label, 'Backend C');

    await PlaybackInstanceFallback.save(db, PlaybackInstanceFallback.bestSaved);
    Server? backup() => PlaybackInstanceFallback.target(db, selected, accounts);
    expect(backup()?.accountId, first.accountId);
    await observe(second);
    expect(backup()?.accountId, second.accountId);
    final staged = BackendPlayback.instanceFallback(selected, backup()!);
    await observe(second, success: false);
    await observe(first);
    expect(backup()?.accountId, first.accountId);
    expect(staged.matchesPlaybackConnection(db, selected), isTrue);
  });

  test('a failed backup startup informs the next best-instance attempt',
      () async {
    const first = Server(id: 'first-backup', url: 'https://one.example');
    const second = Server(id: 'second-backup', url: 'https://two.example');
    await db.upsertServer(first);
    await db.upsertServer(second);
    await PlaybackInstanceFallback.save(db, PlaybackInstanceFallback.bestSaved);
    final selected = await db.getCurrentlySelectedServer();
    final original = _video('recording01', BackendPlayback(selected))
        .copyWith(isListed: true);
    final origins = <String>[];
    final client = MockClient((request) async {
      origins.add(request.url.origin);
      const headers = {'content-type': 'application/json'};
      return request.url.origin == first.url
          ? http.Response('{"error":"Temporarily unavailable"}', 503,
              request: request, headers: headers)
          : http.Response(
              jsonEncode(Video(videoId: original.videoId).toJson()), 200,
              request: request, headers: headers);
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);

    await expectLater(
        api.fetchPlaybackInstanceFallback(original, isCurrent: () => true),
        throwsA(isA<InvidiousServiceError>()));
    expect(origins, [first.url]);

    final next = await api.fetchPlaybackInstanceFallback(original,
        isCurrent: () => true);
    expect(next?.playbackConnection?.server.accountId, second.accountId);
    expect(origins, [first.url, second.url]);
    expect(await db.getCurrentlySelectedServer(), selected);
  });

  test('backup metadata, media and refresh use only the opted-in account',
      () async {
    const target = Server(
        id: 'backup',
        url: 'https://backup.example',
        customHeaders: {'X-Backup': 'backup-fixture'});
    await db.upsertServer(target);
    final selected = await db.getCurrentlySelectedServer();
    final original = _video('recording01', BackendPlayback(selected)).copyWith(
        isListed: true,
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        queueEntryId: 'selected-occurrence');
    final oldRendition = original.formatStreams!.single;
    const targetMedia = 'https://backup.example/videoplayback?itag=18';
    final loaded = Video(videoId: original.videoId, formatStreams: [
      oldRendition,
      FormatStream(targetMedia, '18', 'video/mp4', 'medium', 'mp4', 'h264',
          '360p', '360p', '640x360'),
    ]);
    final requests = <http.Request>[];
    var response = loaded;
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(response.toJson()), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);

    expect(
        await api.fetchPlaybackInstanceFallback(original,
            isCurrent: () => true),
        isNull);
    expect(requests, isEmpty);
    await PlaybackInstanceFallback.save(db, target.accountId);

    final alternate = (await api.fetchPlaybackInstanceFallback(original,
        isCurrent: () => true))!;
    expect(alternate.queueEntryId, original.queueEntryId);
    expect(alternate.musicMetadata, same(original.musicMetadata));
    expect(alternate.playbackConnection!.matches(selected), isFalse);
    expect(await db.getCurrentlySelectedServer(), selected);
    expect(
        (await api.refreshPlaybackVideo(alternate, isCurrent: () => true))
            .playbackConnection,
        same(alternate.playbackConnection));
    expect(requests, hasLength(2));
    for (final request in requests) {
      expect(request.url.origin, target.url);
      expect(request.headers['X-Backup'], 'backup-fixture');
      expect(request.headers['Cookie'], isNull);
    }

    final sources = (await resolveAudioPlaybackSources(
        video: alternate,
        offlineVideo: null,
        sessionId: 'backup-test',
        isCurrent: () => true))!;
    final admitted = sources.sources.single as UriAudioSource;
    expect(admitted.uri.toString(), targetMedia);
    expect(admitted.headers?['X-Backup'], 'backup-fixture');
    expect(admitted.headers?['Cookie'], isNull);

    response = loaded.copyWith(videoId: 'othermed001');
    await expectLater(
        api.fetchPlaybackInstanceFallback(original, isCurrent: () => true),
        throwsFormatException);
    expect(requests, hasLength(3));

    await PlaybackInstanceFallback.save(db, null);
    await expectLater(
        api.refreshPlaybackVideo(alternate, isCurrent: () => true),
        throwsStateError);
    expect(requests, hasLength(3));
  });

  test('shared backup metadata and captions retire with profile consent',
      () async {
    final selected = (await db.getCurrentlySelectedServer())
        .copyWith(customHeaders: {'X-Source': 'source-fixture'});
    await db.upsertServer(selected);
    final profile = await db.createProfile('Backup owner');
    final destination = db.forProfile(profile.id);
    final target = Server(
        profileId: profile.id,
        id: selected.accountId,
        url: 'https://backup.example',
        customHeaders: {'X-Backup': 'backup-fixture'});
    await destination.useServer(target);
    final selectedBackup = await destination.getCurrentlySelectedServer();
    await PlaybackInstanceFallback.saveSharing(destination, true);
    await PlaybackInstanceFallback.save(
        db, PlaybackInstanceFallback.choiceId(db, target));
    final original = _video('recording01', BackendPlayback(selected))
        .copyWith(isListed: true, queueEntryId: 'source-queue-entry');
    final context = GatewayRequestContext.forAccount(
        target.profileId, target.accountId, target.url)!;
    final refreshStarted = Completer<void>();
    final refreshResponse = Completer<void>();
    final captionsStarted = Completer<void>();
    final captionsResponse = Completer<void>();
    final requests = <String>[];
    final client = MockClient((request) async {
      expect(request.url.origin, target.url);
      expect(request.headers['X-Backup'], 'backup-fixture');
      expect(request.headers['X-Source'], isNull);
      expect(request.headers['Cookie'], isNull);
      expect(request.headers[gatewayContextHeader], context.encoded);
      requests.add(request.url.path);
      if (request.url.path == '/api/v1/transcripts/${original.videoId}') {
        captionsStarted.complete();
        await captionsResponse.future;
        return http.Response('', 404, request: request);
      }
      expect(request.url.path, '/api/v1/videos/${original.videoId}');
      if (requests.where((path) => path.contains('/videos/')).length == 2) {
        refreshStarted.complete();
        await refreshResponse.future;
      }
      return http.Response(
          jsonEncode(Video(videoId: original.videoId).toJson()), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);

    final alternate = (await api.fetchPlaybackInstanceFallback(original,
        isCurrent: () => true))!;
    expect(alternate.queueEntryId, original.queueEntryId);
    final route = alternate.playbackConnection!;
    expect(route.server.profileId, profile.id);
    expect(route.preferredServer.profileId, selected.profileId);
    expect(route.matchesPlaybackConnection(db, selected), isTrue);
    final caption = Caption('English', 'en', '');
    await expectLater(
        api.getTranscript(original.videoId, caption, serverOverride: target),
        throwsStateError);

    final refresh = api.refreshPlaybackVideo(alternate, isCurrent: () => true);
    final captions = api.getSharedPlaybackCaptions(original.videoId, caption,
        server: route.server,
        isCurrent: () => route.matchesPlaybackConnection(db, selected));
    final rejected = Future.wait([
      expectLater(refresh, throwsStateError),
      expectLater(captions, throwsStateError),
    ]);
    await Future.wait([refreshStarted.future, captionsStarted.future])
        .timeout(const Duration(seconds: 3));
    await PlaybackInstanceFallback.saveSharing(destination, false);
    refreshResponse.complete();
    captionsResponse.complete();
    await rejected;
    expect(route.matchesPlaybackConnection(db, selected), isFalse);
    expect(
        await api.fetchPlaybackInstanceFallback(original,
            isCurrent: () => true),
        isNull);
    expect(requests, hasLength(3));
    expect(db.profileId, selected.profileId);
    expect(await db.getCurrentlySelectedServer(), selected);
    expect(await destination.getCurrentlySelectedServer(), selectedBackup);
  });

  test('saved-only video needs no remote metadata when its local mux opens',
      () async {
    final saved = await savedVideo(metadataFree: true);
    final video = savedCubit(saved.current);
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 16));
      await _flush();
      expect(sources, hasLength(1));
      expect(sources.single['uri'], saved.uri);
      expect(sources.single['formatHint'], 'other');
      expect(sources.single['initialPositionMs'], 16000);
      final cache = sources.single['playbackCache'] as Map;
      expect(cache['resources'], isEmpty);
      expect((cache['download'] as Map).containsKey('remoteUri'), isFalse);
      expect(saved.current.adaptiveFormats, isNull);
      expect(saved.current.formatStreams, isNull);
      expect(retryService.metadataCalls, 0);
      expect(player.refreshRequests, isEmpty);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test('unavailable saved mux falls back to the existing remote source',
      () async {
    final saved = await savedVideo();
    failedUrls[saved.uri] = true;
    final video = savedCubit(saved.current);
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      expect(sources.map((source) => source['uri']),
          [saved.uri, saved.remote.formatStreams!.first.url]);
      expect(sources.every((source) => source['initialPositionMs'] == 12000),
          isTrue);
      expect((sources.first['playbackCache'] as Map)['download'], isNotNull);
      expect((sources.last['playbackCache'] as Map?)?['download'], isNull);
      expect(retryService.metadataCalls, 0);
      expect(player.refreshRequests, isEmpty);
      expect(retryService.retriedVideos, isEmpty);
      expect(nativePosition, 12000);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test(
      'unavailable saved-only video lazily refreshes an admitted online source',
      () async {
    final saved = await savedVideo(metadataFree: true);
    failedUrls[saved.uri] = true;
    final refreshed = saved.remote;
    player.refreshResults.add(refreshed);
    final video = savedCubit(saved.current);
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 18));
      await _flush();
      expect(player.refreshRequests, [saved.current]);
      expect(sources.map((source) => source['uri']),
          [saved.uri, refreshed.formatStreams!.first.url]);
      expect(sources.every((source) => source['initialPositionMs'] == 18000),
          isTrue);
      expect(video.state.video, same(refreshed));
      expect(player.state.currentlyPlaying, same(refreshed));
      expect(retryService.retriedVideos, isEmpty);
      expect(nativePosition, 18000);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  for (final startAt in [const Duration(seconds: 11), null]) {
    test(
        'a saved video removed before decoder setup retains its ${startAt == null ? 'history' : 'requested'} position',
        () async {
      final saved = await savedVideo(metadataFree: true);
      final video = savedCubit(saved.current);
      await db.deleteDownload(db.getDownloadByVideoId(saved.current.videoId)!);
      await db.saveProgress(Progress(0.25, saved.current.videoId));
      player.refreshResults.add(saved.remote);
      try {
        await video.playVideo(false, startAt: startAt);
        await _flush();
        final resume = startAt ?? const Duration(seconds: 15);
        expect(player.refreshRequests, [saved.current]);
        expect(sources.single['uri'], saved.remote.formatStreams!.first.url);
        expect(sources.single['initialPositionMs'], resume.inMilliseconds);
        expect(nativePosition, resume.inMilliseconds);
      } finally {
        await video.close();
      }
    });
  }

  test('pause during saved-only fallback preserves the latest seek and intent',
      () async {
    final saved = await savedVideo(metadataFree: true);
    failedUrls[saved.uri] = true;
    final refreshed = saved.remote;
    player.refreshResults.add(refreshed);
    final held = player.heldRefresh = Completer<void>();
    final video = savedCubit(saved.current);
    final loading =
        video.playVideo(false, startAt: const Duration(seconds: 12));
    try {
      await player.refreshStarted.future.timeout(const Duration(seconds: 5));
      expect(player.refreshRequests, [saved.current]);
      video.pause();
      await video.seek(const Duration(seconds: 21));
      held.complete();
      await loading;
      await _flush();
      expect(sources.map((source) => source['uri']),
          [saved.uri, refreshed.formatStreams!.first.url]);
      expect(sources.last['initialPositionMs'], 21000);
      expect(nativePosition, 21000);
      expect(nativePlaying, isFalse);
      expect(playCalls, 0);
      expect(retryService.retriedVideos, isEmpty);
    } finally {
      if (!held.isCompleted) held.complete();
      await loading;
      await video.close();
    }
  });

  for (final change in ['headers', 'instance', 'proxy']) {
    test('direct video admission rejects a stale $change snapshot', () async {
      final video = cubit();
      try {
        if (change == 'proxy') {
          await NetworkProxy.instance
              .initialize(saved: '{}', configureNative: false);
        } else {
          final updated = change == 'instance'
              ? preferred.copyWith(url: 'https://other.example')
              : preferred
                  .copyWith(customHeaders: {'Cookie': 'backend=a; login=new'});
          await db.upsertServer(updated);
          await db.useServer(updated);
        }
        await video.playVideo(false);
        await _flush();
        expect(sources, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
        expect(player.state.mediaEvent.state, MediaState.error);
      } finally {
        await video.close();
      }
    });
  }

  test('ordinary startup still plays without requesting another backend',
      () async {
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      expect(nativePlaying, isTrue);
      expect(playCalls, 1);
      expect(retryService.retriedVideos, isEmpty);
      expect(player.state.requestedBackend?.label, 'Backend A');
    } finally {
      await video.close();
    }
  });

  test('switching an online video to DASH retains its clock and paused state',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final remote = _video('video', BackendPlayback(preferred))
        .copyWith(dashUrl: 'https://instance.example/manifest.mpd');
    retryService.httpClient.close();
    service = retryService = _RetryService(
        httpClient:
            MockClient((_) async => http.Response(_staticDashManifest, 200)));
    final video = savedCubit(remote);
    try {
      await video.playVideo(false);
      await _flush();
      video.pause();
      const nearEnd = Duration(milliseconds: 55400);
      await video.seek(nearEnd);
      await video.toggleDash();
      await _flush();
      expect(sources.last['formatHint'], 'dash');
      expect(sources.last['initialPositionMs'], nearEnd.inMilliseconds);
      expect(nativePlaying, isFalse);
    } finally {
      await video.close();
    }
  });

  test('subtitle timing persists by video and leaves transport untouched',
      () async {
    final video = cubit();
    const step = VideoPlayerCubit.subtitleTimingStep;
    const start = Duration(seconds: 12);
    final original = video.state.video!;
    final next = _video('replacement', BackendPlayback(preferred));
    try {
      await video.playVideo(false, startAt: start);
      await _flush();
      final originalTarget = video.subtitleTimingTarget!;
      final controller = video.videoController!;
      final playCount = playCalls;

      await video.adjustSubtitleTiming(originalTarget, shift: -step);
      expect(controller.subtitleOffset.value, -step);
      await Future.wait([
        video.adjustSubtitleTiming(originalTarget, shift: step),
        video.adjustSubtitleTiming(originalTarget, shift: step),
      ]);
      expect(controller.subtitleOffset.value, step);
      expect(video.position(), start);
      expect(seeks, isEmpty);
      expect(sources, hasLength(1));
      expect(playCalls, playCount);
      expect(nativePlaying, isTrue);

      video.switchVideo(next);
      await _flush();
      expect(video.videoController, same(controller));
      expect(controller.subtitleOffset.value, Duration.zero);
      final nextTarget = video.subtitleTimingTarget!;
      await video.adjustSubtitleTiming(nextTarget, shift: -step);
      await video.adjustSubtitleTiming(originalTarget, shift: -step);
      expect(controller.subtitleOffset.value, -step);

      video.switchVideo(original);
      await _flush();
      expect(controller.subtitleOffset.value, step);
      await video.adjustSubtitleTiming(video.subtitleTimingTarget!);
      expect(controller.subtitleOffset.value, Duration.zero);

      video.switchVideo(next);
      await _flush();
      expect(controller.subtitleOffset.value, -step);
      video.switchVideo(original);
      await _flush();
      expect(controller.subtitleOffset.value, Duration.zero);

      final preSwitchTarget = video.subtitleTimingTarget!;
      app.updateSession(
          app.state.copyWith(sessionRevision: app.state.sessionRevision + 1));
      final reopenedTarget = video.subtitleTimingTarget!;
      expect(reopenedTarget.sessionRevision, app.state.sessionRevision);
      expect(reopenedTarget.generation, preSwitchTarget.generation);
      await video.adjustSubtitleTiming(preSwitchTarget, shift: -step);
      expect(controller.subtitleOffset.value, Duration.zero);
      await video.adjustSubtitleTiming(reopenedTarget, shift: step);
      expect(controller.subtitleOffset.value, step);
      expect(video.videoController, same(controller));

      app.updateSession(app.state.copyWith(
          sessionRevision: app.state.sessionRevision + 1,
          routeRevision: app.state.routeRevision + 1));
      expect(video.subtitleTimingTarget, isNull);
      await video.adjustSubtitleTiming(reopenedTarget, shift: -step);
      expect(controller.subtitleOffset.value, step);
    } finally {
      await video.close();
    }
  });

  test('Android VOD starts at resume and a reused source can start at zero',
      () async {
    final video = cubit();
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      expect(sources.single['initialPositionMs'], 12000);
      expect(sources.single['startPlaying'], isTrue);
      expect(video.position(), const Duration(seconds: 12));
      expect(player.state.position, const Duration(seconds: 12));
      expect(seeks, isEmpty);

      video.switchVideo(_video('replacement', BackendPlayback(preferred)));
      await _flush();
      expect(sources.last['initialPositionMs'], 0);
      expect(sources.last['startPlaying'], isNull);
      expect(video.position(), Duration.zero);
      expect(seeks, isEmpty);
    } finally {
      await video.close();
    }
  });

  test('early seeks wait for initialization and override the native start',
      () async {
    final held = heldSources['https://instance.example/video-a-1.mp4'] =
        Completer<void>();
    final video = cubit();
    final loading =
        video.playVideo(false, startAt: const Duration(seconds: 12));
    try {
      await _flush();
      await video.seek(const Duration(seconds: 10));
      await video.seek(const Duration(seconds: 25));
      video.pause();
      expect(sources.single['initialPositionMs'], 12000);
      expect(seeks, isEmpty);
      held.complete();
      await loading;
      await _flush();
      expect(seeks, [25000]);
      expect(nativePlaying, isFalse);
    } finally {
      if (!held.isCompleted) held.complete();
      await loading;
      await video.close();
    }
  });

  test('new video discards a seek queued during backend recovery', () async {
    final video = cubit();
    final held = retryService.heldRetry = Completer<void>();
    try {
      await video.playVideo(false);
      await error(retryable: true);
      await _flush();
      await video.seek(const Duration(seconds: 25));
      video.switchVideo(_video('replacement', BackendPlayback(preferred)));
      await _flush();
      held.complete();
      await _flush();
      expect(
          sources.last['uri'], 'https://instance.example/replacement-a-1.mp4');
      expect(seeks, isNot(contains(25000)));
    } finally {
      if (!held.isCompleted) held.complete();
      await video.close();
    }
  });

  test('native play failure stays terminal without an unhandled setup future',
      () async {
    rejectPlay = true;
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      expect(retryService.retriedVideos, isEmpty);
      expect(player.state.mediaEvent.state, MediaState.error);
    } finally {
      await video.close();
    }
  });

  test('exhausts formats before retrying with the effective server headers',
      () async {
    failedUrls['https://instance.example/video-a-1.mp4'] = true;
    failedUrls['https://instance.example/video-a-2.mp4'] = true;
    final video = cubit(count: 2);
    try {
      await video.playVideo(false);
      await _flush();
      expect(sources.map((source) => source['uri']), [
        'https://instance.example/video-a-1.mp4',
        'https://instance.example/video-a-2.mp4',
        'https://instance.example/video-b-1.mp4',
      ]);
      expect(retryService.visited, ['Backend B']);
      expect((sources.last['headers'] as Map)['Cookie'], 'backend=b');
      expect((await db.getCurrentlySelectedServer()).customHeaders,
          preferred.customHeaders);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test('recovered metadata survives a decoder remount', () async {
    failedUrls['https://instance.example/video-a-1.mp4'] = true;
    final video = cubit();
    _VideoWithoutAutostart? replacement;
    try {
      await video.playVideo(false);
      await _flush();
      expect(retryService.visited, ['Backend B']);
      final recovered = video.state.video!;
      expect(player.state.currentlyPlaying, same(recovered));
      await video.close();
      player.switchAudio(true);
      player.switchAudio(false);
      replacement = _VideoWithoutAutostart(
          VideoPlayerState(
              video: player.state.currentlyPlaying,
              colors: ColorScheme.fromSeed(seedColor: Colors.blue),
              overFlowTextColor: Colors.white,
              key: GlobalKey()),
          player,
          settings);
      await replacement.playVideo(false);
      await _flush();
      expect(sources.last['uri'], 'https://instance.example/video-b-1.mp4');
      expect(retryService.visited, ['Backend B']);
    } finally {
      if (!video.isClosed) await video.close();
      await replacement?.close();
    }
  });

  for (final nativeEvent in ['completed', 'pause']) {
    test('retired Watch $nativeEvent cannot act on Listen for the same video',
        () async {
      final video = cubit();
      addTearDown(video.close);
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      final selected = player.state.currentlyPlaying;

      Future<void> emitNativeEvent() async {
        await messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec()
                .encodeSuccessEnvelope({'event': nativeEvent}),
            (_) {});
        await _flush();
      }

      player.switchAudio(true);
      expect(player.state.isAudio, isTrue);
      final listenEvent = player.state.mediaEvent;
      await emitNativeEvent();

      expect(player.state.currentlyPlaying, same(selected));
      expect(player.state.mediaEvent, same(listenEvent));
      expect(sources, hasLength(1));

      // A round trip before the widget unmounts can retain this decoder.
      player.switchAudio(false);
      expect(player.state.isAudio, isFalse);
      await emitNativeEvent();
      if (nativeEvent == 'completed') {
        expect(player.state.mediaEvent.state, MediaState.completed);
      } else {
        expect(player.state.mediaEvent.type, MediaEventType.pause);
      }
      expect(sources, hasLength(1));
    });
  }

  Future<void> reportBuffer(List<List<int>> ranges) async {
    await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'event': 'bufferingUpdate',
          'values': ranges,
        }),
        (_) {});
    await _flush();
  }

  test('a new source reports its first progress and buffer immediately',
      () async {
    final video = cubit();
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.progress));
    await reportBuffer([
      [0, 20000]
    ]);
    expect(video.state.bufferPosition, const Duration(seconds: 20));

    final next = _video('replacement', BackendPlayback(preferred));
    player.emit(player.state.copyWith(currentlyPlaying: next));
    video.switchVideo(next);
    await _flush();
    expect(sources, hasLength(2));
    video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.progress));
    final progress = player.state.mediaEvent.type;
    await reportBuffer([
      [0, 7000]
    ]);
    expect((progress, video.state.bufferPosition),
        (MediaEventType.progress, const Duration(seconds: 7)));
  });

  test('a short video finishes buffering even inside one progress interval',
      () async {
    final video = cubit();
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    await reportBuffer([
      [0, 20000]
    ]);
    await reportBuffer([
      [0, 60000]
    ]);
    expect(video.state.bufferPosition, const Duration(minutes: 1));
  });

  test('progress bursts publish one tick and no blank playing events',
      () async {
    final video = cubit();
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    final updates = <MediaEventType?>[];
    final sub = player.stream
        .map((s) => s.mediaEvent)
        .distinct()
        .listen((event) => updates.add(event.type));
    addTearDown(sub.cancel);
    for (var i = 0; i < 60; i++) {
      video.forwardEvent(BetterPlayerEvent(BetterPlayerEventType.progress));
    }
    await _flush();
    expect(updates, [MediaEventType.progress]);
  });

  test('native progress polls cannot end buffering or delay the next sample',
      () async {
    final video = cubit();
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    Future<void> report(String event) async {
      await messenger.handlePlatformMessage(
          events.name,
          const StandardMethodCodec().encodeSuccessEnvelope({'event': event}),
          (_) {});
      await _flush();
    }

    await report('bufferingStart');
    expect(video.videoController!.isBuffering(), isTrue);
    expect(player.playbackStatus, MediaState.buffering);
    final progress = BetterPlayerEvent(BetterPlayerEventType.progress);
    video.onVideoListener(progress);
    expect(player.playbackStatus, MediaState.buffering);
    video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.seekTo));
    expect(player.state.mediaEvent.type, MediaEventType.progress);
    expect(player.playbackStatus, MediaState.buffering);
    await report('bufferingEnd');
    expect(video.videoController!.isBuffering(), isFalse);
    expect(player.playbackStatus, MediaState.playing);
    video.onVideoListener(progress);
    expect(player.state.mediaEvent.type, MediaEventType.progress);
  });

  test('controls and track notifications keep a buffering decoder buffering',
      () async {
    final video = cubit();
    addTearDown(video.close);
    await video.playVideo(false);
    await _flush();
    video.forwardEvent(BetterPlayerEvent(BetterPlayerEventType.bufferingStart));
    final waiting = player.state.mediaEvent;
    for (final type in [
      BetterPlayerEventType.controlsVisible,
      BetterPlayerEventType.changedTrack,
      BetterPlayerEventType.changedResolution,
      BetterPlayerEventType.hideFullscreen,
      BetterPlayerEventType.changedPlayerVisibility,
      BetterPlayerEventType.setVolume,
    ]) {
      video.forwardEvent(BetterPlayerEvent(type));
      expect(player.state.mediaEvent, same(waiting), reason: type.name);
    }
    video.forwardEvent(BetterPlayerEvent(BetterPlayerEventType.bufferingEnd));
    expect(player.state.mediaEvent.state, MediaState.playing);
  });

  test('empty native buffering ranges reset progress without throwing',
      () async {
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      for (final ranges in <List<List<int>>>[
        [
          [0, 20000],
          [0, 10000]
        ],
        [],
      ]) {
        await reportBuffer(ranges);
        expect(video.state.bufferPosition,
            ranges.isEmpty ? Duration.zero : const Duration(seconds: 20));
      }
    } finally {
      await video.close();
    }
  });

  for (final (approved, status, cooldown, webPlayer) in [
    (false, null, false, true),
    (true, null, false, false),
    (true, 502, false, true),
    (true, 503, false, true),
    (true, 503, true, false),
    (true, 401, false, false),
    (true, 403, false, false),
    (true, 429, false, false),
  ]) {
    test(
        'partial metadata keeps DASH usable with consent=$approved, status=$status, cooldown=$cooldown',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const origin = 'https://media.example';
      const id = 'emptyclip01';
      const manifest = '/api/manifest/dash/id/$id';
      const target = '$origin/companion$manifest?local=true';
      mockMediaCompanionTransport();
      final account = Server(
          url: preferred.url, customHeaders: const {'X-Instance': 'frontend'});
      await db.upsertServer(account);
      await db.useServer(account);
      final instance = approved
          ? await db.setMediaCompanionOrigin(account, origin, enabled: true)
          : account;
      final requests = <Uri>[];
      retryService.httpClient.close();
      service =
          retryService = _RetryService(httpClient: MockClient((request) async {
        requests.add(request.url);
        return http.Response('', 302,
            request: request, headers: const {'location': target});
      }));
      if (status != null && status < 500) {
        nextSetupRefusal = status;
      } else if (status != null) {
        failedUrls[target] = !cooldown;
        mediaStatus[target] = status;
        if (cooldown) blockedInstanceRetryUrls.add(target);
      }
      final video = cubit();
      try {
        video.switchVideo(Video(
            videoId: id,
            isListed: true,
            lengthSeconds: 0,
            formatStreams: [],
            adaptiveFormats: [],
            dashUrl: '${instance.url}$manifest',
            playbackConnection: BackendPlayback(instance)));
        await _flush();
        expect(requests, [Uri.parse('${instance.url}$manifest?local=true')]);
        expect(player.recordingPlaybackFailure?.webPlayerVideoId,
            webPlayer ? id : isNull);
        if (!approved) {
          expect(sources, isEmpty);
          expect(player.playbackFailureReason,
              PlaybackFailureReason.separateMediaHost);
          return;
        }
        expect(sources.single['uri'], target);
        expect(sources.single['headers'], isNot(contains('X-Instance')));
        expect(nativePlaying, status == null);
        if (status != null) {
          expect(
              player.recordingPlaybackFailure?.error,
              isA<InvidiousServiceError>()
                  .having((e) => e.statusCode, 'status', status));
        }
      } finally {
        await video.close();
      }
    });
  }

  for (final challenge in [false, true]) {
    test(
        'a failed Watch backup offers its own web player after restoring the primary (challenge=$challenge)',
        () async {
      const id = 'emptyclip01';
      const backup = Server(id: 'second', url: 'https://backup.example');
      await db.upsertServer(backup);
      await PlaybackInstanceFallback.save(db, backup.accountId);
      final primary = _video(id, null, sources: 0)
          .copyWith(playbackConnection: BackendPlayback(preferred));
      const manifest = '/api/manifest/dash/id/$id';
      final paths = <String>[];
      final client = MockClient((request) async {
        expect(request.url.origin, backup.url);
        paths.add(request.url.path);
        if (request.url.path == manifest) {
          return http.Response('', 502,
              request: request,
              headers: {if (challenge) 'www-authenticate': 'Basic'});
        }
        return http.Response(
            '{"videoId":"$id","lengthSeconds":0,"isListed":true,'
            '"formatStreams":[],"adaptiveFormats":[],"dashUrl":"${backup.url}$manifest"}',
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      final video = cubit();
      player.emit(
          player.state.copyWith(currentlyPlaying: primary, isHidden: false));
      try {
        video.switchVideo(primary);
        await _flush();
        expect(paths, ['/api/v1/videos/$id', manifest]);
        expect(video.state.video, same(primary));
        expect(player.state.currentlyPlaying, same(primary));
        expect(player.recordingPlaybackFailure?.instance?.url, backup.url);
        expect(player.recordingPlaybackFailure?.webPlayerVideoId,
            challenge ? isNull : id);
      } finally {
        await video.close();
      }
    });
  }

  test('recovered DASH response reaches native playback with its signed base',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const original =
        'https://instance.example/companion/api/manifest/dash/id/dash-video?local=true';
    const signed = '$original&check=fixture%2Bsignature';
    final requests = <http.Request>[];
    retryService.httpClient.close();
    service =
        retryService = _RetryService(httpClient: MockClient((request) async {
      requests.add(request);
      expect(request.headers['Cookie'], 'backend=a');
      if (request.url.path == '/watch') {
        return http.Response(
            '<video id="player"><source type="application/dash+xml" '
            'src="${signed.replaceAll('&', '&amp;')}"></video>',
            200,
            request: request);
      }
      return request.url.queryParameters.containsKey('check')
          ? http.Response(_staticDashManifest, 200, request: request)
          : http.Response('No check ID.', 400, request: request);
    }));
    final video = cubit();
    try {
      video.switchVideo(_video('dash-video', BackendPlayback(preferred))
          .copyWith(formatStreams: [], dashUrl: original));
      await _flush();

      expect(requests.map((request) => request.url.path), [
        '/companion/api/manifest/dash/id/dash-video',
        '/watch',
        '/companion/api/manifest/dash/id/dash-video',
      ]);
      expect(sources, hasLength(1));
      expect(createCalls, 1);
      expect(sources.single['uri'], signed);
      expect(sources.single['inlineDashManifest'], _staticDashManifest);
      expect(sources.single['fastDashStartupFallback'], isNull);
      expect((sources.single['headers'] as Map)['Cookie'], 'backend=a');
      final controller = video.videoController!;
      expect(controller.betterPlayerDataSource!.useAsmsAudioTracks, isTrue);
      expect(controller.betterPlayerAsmsAudioTracks!.single.language, 'en');
      expect(controller.betterPlayerAsmsTracks.single.height, 1080);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  for (final (live, height, expected) in [
    (false, 360, true),
    (false, 720, false),
    (true, 360, false),
  ]) {
    test('DASH fast fallback respects live=$live and quality=$height',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await settings.setUseDash(true);
      await settings.setLastVideoQuality(height);
      retryService.httpClient.close();
      service =
          retryService = _RetryService(httpClient: MockClient((request) async {
        return http.Response(_staticDashManifest, 200, request: request);
      }));
      final video = cubit();
      try {
        video.switchVideo(
            _video('dash-video', BackendPlayback(preferred)).copyWith(
          liveNow: live,
          dashUrl: 'https://instance.example/manifest.mpd',
          formatStreams: [
            FormatStream(
                'https://instance.example/video.mp4',
                '18',
                'video/mp4',
                'medium',
                'mp4',
                'h264',
                '360p',
                '360p',
                '640x360'),
          ],
        ));
        await _flush();
        expect(sources.single['formatHint'], 'dash');
        expect(
            sources.single['fastDashStartupFallback'], expected ? true : null);
      } finally {
        await video.close();
      }
    });
  }

  test('advertised live video keeps network DASH even for a static response',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    retryService.httpClient.close();
    service =
        retryService = _RetryService(httpClient: MockClient((request) async {
      return http.Response(_staticDashManifest, 200, request: request);
    }));
    final video = cubit();
    try {
      video.switchVideo(_video('live-video', BackendPlayback(preferred))
          .copyWith(
              formatStreams: [],
              liveNow: true,
              dashUrl: 'https://instance.example/manifest.mpd'));
      await _flush();
      expect(sources, hasLength(1));
      expect(sources.single['uri'],
          'https://instance.example/manifest.mpd?local=true');
      expect(sources.single['inlineDashManifest'], isNull);
      expect(video.videoController!.betterPlayerDataSource!.inlineDashManifest,
          isNull);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  for (final cancel in ['stop', 'new video']) {
    test('a late downloaded DASH manifest cannot reopen after $cancel',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final response = Completer<http.Response>();
      final started = Completer<http.Request>();
      retryService.httpClient.close();
      service =
          retryService = _RetryService(httpClient: MockClient((request) async {
        started.complete(request);
        return response.future;
      }));
      final video = cubit();
      try {
        video.switchVideo(_video('old-video', BackendPlayback(preferred))
            .copyWith(
                formatStreams: [],
                dashUrl: 'https://instance.example/old.mpd'));
        final request = await started.future;
        await _flush();
        expect(createCalls, 1);
        expect(video.videoController!.videoPlayerController, isNull);
        expect(video.videoController!.betterPlayerDataSource, isNull);
        expect(sources, isEmpty);
        expect(playCalls, 0);
        if (cancel == 'stop') {
          await video.stopForProxyChange();
        } else {
          video.switchVideo(_video('new-video', BackendPlayback(preferred)));
          await _flush();
        }
        response.complete(
            http.Response(_staticDashManifest, 200, request: request));
        await _flush();
        if (cancel == 'stop') {
          expect(sources, isEmpty);
          expect(disposeCalls, 1);
          expect(video.videoController, isNull);
        } else {
          expect(sources.map((source) => source['uri']),
              ['https://instance.example/new-video-a-1.mp4']);
          expect(sources.single['inlineDashManifest'], isNull);
          expect(video.state.video!.videoId, 'new-video');
        }
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        if (!response.isCompleted) {
          response.complete(http.Response('Unavailable', 503));
        }
        await video.close();
      }
    });
  }

  test('typed manifest failure can recover before a native source is installed',
      () async {
    retryService.httpClient.close();
    service =
        retryService = _RetryService(httpClient: MockClient((request) async {
      expect(request.headers['Cookie'], 'backend=a');
      return http.Response('Unavailable', 503);
    }));
    final video = cubit();
    try {
      video.switchVideo(_video('dash-video', BackendPlayback(preferred))
          .copyWith(
              formatStreams: [],
              dashUrl: 'https://instance.example/manifest.mpd'));
      await _flush();
      expect(retryService.visited, ['Backend B']);
      expect(
          sources.single['uri'], 'https://instance.example/dash-video-b-1.mp4');
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test('gateway manifest rejection ends playback without retrying sources',
      () async {
    retryService.httpClient.close();
    service = retryService = _RetryService(httpClient: MockClient((_) async {
      throw const NerdVpnAccessRequired('unavailable');
    }));
    final video = cubit();
    try {
      video.switchVideo(_video('dash-video', BackendPlayback(preferred))
          .copyWith(
              formatStreams: [],
              dashUrl: 'https://instance.example/manifest.mpd'));
      await _flush();
      expect(retryService.visited, isEmpty);
      expect(retryService.retriedVideos, isEmpty);
      expect(sources, isEmpty);
      expect(player.state.mediaEvent.state, MediaState.error);
    } finally {
      await video.close();
    }
  });

  for (final (status, retryAfter) in [
    (401, null),
    (403, null),
    (429, null),
    (503, '10'),
    (503, 'invalid'),
  ]) {
    test('manifest refusal $status/$retryAfter cannot fall back to playback',
        () async {
      var requests = 0;
      retryService.httpClient.close();
      service = retryService = _RetryService(httpClient: MockClient((_) async {
        requests++;
        return http.Response('Refused', status,
            headers: {if (retryAfter != null) 'retry-after': retryAfter});
      }));
      await settings.setUseDash(true);
      final video = cubit();
      try {
        video.switchVideo(_video('dash-video', BackendPlayback(preferred))
            .copyWith(dashUrl: 'https://instance.example/manifest.mpd'));
        await _flush();
        expect(requests, 1);
        expect(sources, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
        expect(player.state.mediaEvent.state, MediaState.error);
      } finally {
        await video.close();
      }
    });
  }

  test('generic decoder errors and videos without a session do not retry',
      () async {
    for (final withSession in [true, false]) {
      sources.clear();
      failedUrls[withSession
          ? 'https://instance.example/video-a-1.mp4'
          : 'https://instance.example/video-default-1.mp4'] = !withSession;
      final video = cubit(session: withSession);
      try {
        await video.playVideo(false);
        await _flush();
        expect(retryService.retriedVideos, isEmpty);
        expect(player.state.mediaEvent.state, MediaState.error);
      } finally {
        await video.close();
      }
    }
  });

  test('a later codec failure does not inherit earlier transport eligibility',
      () async {
    failedUrls['https://instance.example/video-a-1.mp4'] = true;
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      expect(retryService.visited, ['Backend B']);
      await error(retryable: false);
      await _flush();
      expect(retryService.visited, ['Backend B']);
      expect(retryService.retriedVideos, hasLength(1));
      expect(player.state.mediaEvent.state, MediaState.error);
    } finally {
      await video.close();
    }
  });

  test('video admission honors a pause requested before metadata arrives',
      () async {
    final video = cubit();
    player.pause();
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();

      expect(sources, hasLength(1));
      expect(playCalls, 0);
      expect(nativePlaying, isFalse);
      expect(player.state.isPlaying, isFalse);
    } finally {
      await video.close();
    }
  });

  test('terminal video failure publishes pause without hiding the error',
      () async {
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      expect(player.state.isPlaying, isTrue);
      await error(retryable: false);
      await _flush();

      expect(nativePlaying, isFalse);
      expect(player.state.isPlaying, isFalse);
      expect(player.state.mediaEvent.state, MediaState.error);
      expect(retryService.retriedVideos, isEmpty);
      final failure = player.state.mediaEvent;
      video.handleCommand(const MediaCommand(MediaCommandType.mute));
      expect(player.state.muted, isTrue);
      expect(player.state.mediaEvent, same(failure));
      video.handleCommand(const MediaCommand(MediaCommandType.seek,
          value: Duration(seconds: 4)));
      await _flush();
      expect(player.state.mediaEvent, same(failure));
      expect(player.state.isPlaying, isFalse);
    } finally {
      await video.close();
    }
  });

  test('offline video retry keeps the parent resume position without metadata',
      () async {
    const offline = DownloadedVideo(
        videoId: 'offline',
        title: 'Offline',
        storageUri: 'content://test/download.mp4',
        lengthSeconds: 60,
        quality: '360p');
    final video = cubit();
    player.emit(player.state.copyWith(
        currentlyPlaying: null,
        offlineCurrentlyPlaying: offline,
        offlineVideos: [offline],
        startAt: const Duration(seconds: 33)));
    try {
      video.switchToOfflineVideo(offline);
      await _flush();

      expect(sources.single['uri'], 'content://test/download.mp4');
      expect(nativePosition, 33000);
      expect(retryService.metadataCalls, 0);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test('changing the saved instance keeps the decoder and fences old metadata',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const localSubtitles = MethodChannel('videre/watch_local_subtitles');
    final subtitleCalls = <String>[];
    messenger.setMockMethodCallHandler(localSubtitles, (call) async {
      subtitleCalls.add(call.method);
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(localSubtitles, null);
    });
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    final old = await db.getCurrentlySelectedServer();
    const next = Server(id: 'next', url: 'https://next.example');
    await db.upsertServer(next);
    final video = cubit();
    final mounted = video.state.video!;
    final candidate = _video('replacement', null);
    final oldStarted = Completer<void>();
    final oldResponse = Completer<http.Response>();
    final requested = <String>[];
    final nextStream = '${next.url}/replacement.mp4';
    final metadata = candidate.copyWith(title: 'New source', formatStreams: [
      FormatStream(nextStream, '18', 'video/mp4', 'medium', 'mp4', 'h264',
          '360p', '360p', '640x360')
    ]).toJson();
    final client = MockClient((request) async {
      if (!request.url.path.endsWith('/videos/${candidate.videoId}')) {
        return http.Response('[]', 200, request: request);
      }
      requested.add(request.url.origin);
      if (request.url.origin == old.url) {
        if (!oldStarted.isCompleted) oldStarted.complete();
        return oldResponse.future;
      }
      return http.Response(jsonEncode(metadata), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    service = Service(httpClient: client);
    addTearDown(client.close);
    player.emit(player.state.copyWith(videos: [mounted], isHidden: false));
    Future<void>? pending;
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      final controller = video.videoController;
      final generation = player.backendPlaybackGeneration;
      final positionGeneration = player.playbackPositionGeneration;
      final occurrence = player.state.currentQueueId!;
      player.reportVideoDecoderDuration(
          occurrence, positionGeneration, Duration.zero);
      expect(nativePlaying, isTrue);
      expect(video.canManageLocalSubtitles, isTrue);
      expect(player.canSeekCurrentMedia, isFalse);
      pending = player.switchToVideo(candidate);
      await oldStarted.future.timeout(const Duration(seconds: 5));
      expect(player.backendPlaybackGeneration, isNot(generation));
      final abandonedPositionGeneration = player.playbackPositionGeneration;
      expect(abandonedPositionGeneration, isNot(positionGeneration));
      expect(player.state.currentlyPlaying, same(mounted));

      await db.useServer(next);
      PlayerCubit.prepareRuntimePlayersForInstanceSwitch(db.profileId);
      expect(player.backendPlaybackGeneration, generation);
      expect(player.playbackPositionGeneration, positionGeneration);
      expect(video.videoController, same(controller));
      expect(nativePlaying, isTrue);
      expect(sources, hasLength(1));
      expect(video.canManageLocalSubtitles, isTrue);
      await video.pickLocalSubtitle();
      expect(subtitleCalls, ['attachment', 'pick']);

      player.reportVideoDecoderDuration(
          occurrence, abandonedPositionGeneration, const Duration(seconds: 60));
      expect(player.canSeekCurrentMedia, isFalse);
      player.reportVideoDecoderDuration(
          occurrence, positionGeneration, const Duration(seconds: 60));
      expect(player.canSeekCurrentMedia, isTrue);

      oldResponse.complete(http.Response(
          jsonEncode(candidate.copyWith(title: 'Stale source').toJson()), 200,
          headers: {'content-type': 'application/json'}));
      await pending;
      expect(player.state.currentlyPlaying, same(mounted));
      expect(player.state.mediaEvent.state, isNot(MediaState.loading));

      await player.switchToVideo(candidate);
      expect(requested, [old.url, next.url]);
      expect(player.state.currentlyPlaying?.title, 'New source');
      expect(player.state.currentlyPlaying?.playbackConnection?.server.url,
          next.url);
      video.handleCommand(player.state.mediaCommand!);
      await _flush();
      expect(sources.last['uri'], nextStream);
      expect(nativePlaying, isTrue);
    } finally {
      if (!oldResponse.isCompleted) {
        oldResponse.complete(http.Response('Unavailable', 503));
      }
      await pending;
      await video.close();
    }
  });

  for (final (action, followsCurrent, handoff, mounted) in [
    ('retry after changing the current instance', true, false, true),
    (
      'retry a manual companion after changing the Video primary',
      false,
      false,
      true
    ),
    ('play open details after changing the Video primary', false, true, false),
    (
      'play the already mounted source after changing the Video primary',
      false,
      true,
      true
    ),
  ]) {
    test('public Watch uses the new instance on $action', () async {
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      final old = await db.getCurrentlySelectedServer();
      const next = Server(id: 'next', url: 'https://next.example');
      await db.upsertServer(next);
      Future<void> pin(Server account) => InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(account)));

      if (!followsCurrent) await pin(old);
      final route = followsCurrent
          ? null
          : await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
              publicContent: true);
      final connection = !followsCurrent && !handoff
          ? BackendPlayback.manual(old, 'b', activityRoute: route)
          : BackendPlayback(old, activityRoute: route);
      final recording = _video('recording01', connection).copyWith(
          queueEntryId: 'watch-entry',
          adaptiveFormats: [],
          playbackConnection: connection,
          playbackSourceId: Object());
      const position = Duration(seconds: 17);
      if (handoff) {
        connection.allowInitialPlaybackHandoff();
      }
      if (mounted) {
        player.emit(player.state.copyWith(
            currentlyPlaying: recording,
            videos: [recording],
            position: position,
            isHidden: false,
            mediaEvent: MediaEvent(
                state: handoff ? MediaState.playing : MediaState.error)));
      }
      if (followsCurrent) {
        await db.useServer(next);
      } else {
        await pin(next);
      }

      final stream = '${next.url}/videoplayback?itag=18';
      final metadata =
          recording.copyWith(title: 'Loaded from B', formatStreams: [
        FormatStream(stream, '18', 'video/mp4', 'medium', 'mp4', 'h264', '360p',
            '360p', '640x360')
      ]).toJson();
      final requested = <String>[];
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/videos/${recording.videoId}')) {
          requested.add(request.url.origin);
        }
        final success = request.url.origin == next.url;
        return http.Response(
            success
                ? jsonEncode(metadata)
                : '{"error":"Old instance unavailable"}',
            success ? 200 : 500,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);

      if (handoff) {
        await player.playVideo([recording], audio: false);
      } else {
        await player.retryCurrentVideo();
      }
      expect(requested, [next.url]);
      expect(player.state.currentlyPlaying?.title, 'Loaded from B');
      expect(player.state.currentlyPlaying?.playbackConnection?.server.url,
          next.url);
      final command = player.state.mediaCommand!.value as SwitchVideoValue;
      expect(command.video.formatStreams!.single.url, stream);
      expect(player.state.currentQueueId, 'watch-entry');
      if (!handoff) expect(player.state.startAt, position);
    });
  }

  for (final (label, publicRecording, revoke, pauseAndSeek) in [
    ('keeps an unknown recording on its origin', false, false, false),
    ('opens the exact saved backup once', true, false, false),
    ('checks consent after the backup responds', true, true, false),
    ('keeps newer pause and seek intent', true, false, true),
  ]) {
    test('Watch overlay 404 $label', () async {
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      final origin = await db.getCurrentlySelectedServer();
      const backup = Server(url: 'https://backup.example', id: 'watch-backup');
      await db.upsertServer(backup);
      await PlaybackInstanceFallback.save(db, backup.accountId);
      final recording = _video('recording01', BackendPlayback(origin)).copyWith(
          queueEntryId: 'watch-entry', isListed: publicRecording ? true : null);
      final other = _video('other-recording', BackendPlayback(origin));
      const position = Duration(seconds: 17);
      const newPosition = Duration(seconds: 24);
      player.emit(player.state.copyWith(
          currentlyPlaying: recording,
          videos: [recording, other],
          position: position,
          isHidden: false));
      final requested = <String>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (!request.url.path.endsWith('/videos/${recording.videoId}')) {
          return http.Response('[]', 200, request: request, headers: headers);
        }
        requested.add(request.url.origin);
        return request.url.origin == origin.url
            ? http.Response('Not found', 404, request: request)
            : http.Response(
                jsonEncode(recording.copyWith(title: 'Backup result').toJson()),
                200,
                request: request,
                headers: headers);
      });
      addTearDown(client.close);
      service = _WatchBackupService(client, () async {
        if (revoke) await PlaybackInstanceFallback.save(db, null);
        if (pauseAndSeek) {
          player.pause();
          player.seek(newPosition);
        }
      });

      await player.retryCurrentVideo();
      expect(requested, [origin.url]);
      final failed = player.recordingPlaybackFailure!;
      expect(failed.stage, RecordingFailureStage.metadata);
      expect(failed.watchBackup?.target.accountId,
          publicRecording ? backup.accountId : isNull);
      if (publicRecording) {
        final tryBackup = player.tryWatchRecordingBackup(failed);
        await player.tryWatchRecordingBackup(failed);
        await tryBackup;
        expect(requested, [origin.url, backup.url]);
        if (revoke) {
          expect(player.state.currentlyPlaying?.title, recording.title);
          expect(player.state.mediaEvent.state, MediaState.error);
          expect(player.recordingPlaybackFailure?.watchBackup, isNull);
        } else {
          expect(player.state.currentlyPlaying?.title, 'Backup result');
          expect(
              player
                  .state.currentlyPlaying?.playbackConnection?.server.accountId,
              backup.accountId);
          expect(player.state.startAt, pauseAndSeek ? newPosition : position);
          expect(player.requestedPlaying, !pauseAndSeek);
        }
      } else {
        await db.useServer(backup);
        await player.retryCurrentVideo();
        expect(requested, [origin.url]);
      }
      expect(player.state.currentQueueId, 'watch-entry');
      expect(player.state.videos.map((video) => video.videoId),
          [recording.videoId, other.videoId]);
    });
  }

  for (final pauseDuringRetry in [false, true]) {
    test('manual video Play reloads once and honors pause=$pauseDuringRetry',
        () async {
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      final video = cubit();
      final queued = video.state.video!.copyWith(queueEntryId: 'entry');
      video.emit(video.state.copyWith(video: queued));
      player.emit(player.state.copyWith(
          currentlyPlaying: queued, videos: [queued], isHidden: false));
      try {
        await video.playVideo(false, startAt: const Duration(seconds: 12));
        await _flush();
        await error(retryable: false);
        await _flush();
        expect(player.state.isPlaying, isFalse);
        final initialPlayCalls = playCalls;
        final position = player.state.position;
        retryService.heldMetadata = Completer<void>();
        retryService.metadataResult =
            _video('video', BackendPlayback(preferred));

        player.play();
        video.handleCommand(player.state.mediaCommand!);
        await _flush();
        expect(retryService.metadataCalls, 1);
        video.handleCommand(const MediaCommand(MediaCommandType.play));
        await _flush();
        expect(retryService.metadataCalls, 1);
        expect(playCalls, initialPlayCalls);
        expect(player.state.isPlaying, isFalse);
        if (pauseDuringRetry) {
          player.pause();
          video.handleCommand(player.state.mediaCommand!);
        }
        retryService.heldMetadata!.complete();
        await _flush();
        // The old decoder remains stale until it receives the actual switch.
        video.handleCommand(const MediaCommand(MediaCommandType.play));
        expect(retryService.metadataCalls, 1);
        expect(playCalls, initialPlayCalls);
        expect(player.state.mediaCommand!.type, MediaCommandType.switchVideo);
        video.handleCommand(player.state.mediaCommand!);
        await _flush();

        expect(sources, hasLength(2));
        expect(nativePosition, position.inMilliseconds);
        expect(nativePlaying, !pauseDuringRetry);
        expect(player.state.isPlaying, !pauseDuringRetry);
        expect(player.state.currentlyPlaying!.queueEntryId, 'entry');
      } finally {
        if (retryService.heldMetadata?.isCompleted == false) {
          retryService.heldMetadata!.complete();
        }
        await _flush();
        await video.close();
      }
    });
  }

  test('failed manual video retry retains its item and permits another Play',
      () async {
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    final video = cubit();
    final queued = video.state.video!.copyWith(queueEntryId: 'entry');
    video.emit(video.state.copyWith(video: queued));
    player.emit(player.state
        .copyWith(currentlyPlaying: queued, videos: [queued], isHidden: false));
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 12));
      await _flush();
      await error(retryable: false);
      await _flush();
      retryService.metadataError = StateError('Unavailable');
      player.play();
      video.handleCommand(player.state.mediaCommand!);
      await _flush();

      expect(retryService.metadataCalls, 1);
      expect(player.state.videos, [queued]);
      expect(player.state.currentlyPlaying!.queueEntryId, 'entry');
      expect(player.state.position, const Duration(seconds: 12));
      expect(player.state.isHidden, isFalse);
      expect(player.state.isPlaying, isFalse);
      expect(player.state.mediaEvent.state, MediaState.error);
      expect(sources, hasLength(1));
      // BlocListener delivers the parent's failure-triggered Pause after the
      // parent has published its terminal error.
      expect(player.state.mediaCommand!.type, MediaCommandType.pause);
      video.handleCommand(player.state.mediaCommand!);
      expect(player.state.mediaEvent.state, MediaState.error);

      retryService.metadataError = null;
      retryService.metadataResult = _video('video', BackendPlayback(preferred));
      player.play();
      video.handleCommand(player.state.mediaCommand!);
      await _flush();
      expect(retryService.metadataCalls, 2);
      expect(player.state.mediaCommand!.type, MediaCommandType.switchVideo);
      video.handleCommand(player.state.mediaCommand!);
      await _flush();
      expect(sources, hasLength(2));
      expect(nativePosition, 12000);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  for (final rewind in [false, true]) {
    test(
        'Watch resumes the alternate EU companion at ${rewind ? 'an explicit zero' : 'the final native playhead'} after a retryable media failure',
        () async {
      const origin = 'https://eu.yt.chocolatemoo53.com';
      const id = 'recording01';
      final selector = BackendSelector(
          'PREFS',
          const [
            BackendOption('0', 'Backend1'),
            BackendOption('1', 'Backend2')
          ],
          preferenceField: 'current_companion');
      final account = selector.withSelection(const Server(url: origin), '0');
      await db.upsertServer(account);
      await db.useServer(account);
      final alternateRequested = Completer<void>();
      final releaseAlternate = Completer<void>();
      final client = MockClient((request) async {
        expect(request.url.origin, origin);
        expect(request.url.path, '/api/v1/videos/$id');
        final companion = request.url.queryParameters['companion'];
        if (companion == '2') {
          alternateRequested.complete();
          await releaseAlternate.future;
        }
        final metadata =
            _video(id, null).copyWith(adaptiveFormats: [], formatStreams: [
          FormatStream('$origin/media-${companion ?? 'shared'}.mp4', '18',
              'video/mp4', 'medium', 'mp4', 'h264', '360p', '360p', '640x360'),
        ]);
        return http.Response(jsonEncode(metadata.toJson()), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      final video = savedCubit(await service.getVideo(id));
      try {
        await video.playVideo(false);
        await video.videoController!.setSpeed(1.75);
        video.setPitchSemitones(-12);
        await video.seek(const Duration(seconds: 10));
        // Native playback advanced before the transport failed. The Dart
        // position poll has not received the final 240 ms.
        const errorPositionMs = 10240;
        nativePosition = errorPositionMs;
        video.pause();
        await _flush();
        expect(video.position(), const Duration(seconds: 10));
        final previousPlayCalls = playCalls;
        await error(retryable: true, errorPositionMs: errorPositionMs);
        await alternateRequested.future.timeout(const Duration(seconds: 3));
        if (rewind) await video.seek(Duration.zero);
        releaseAlternate.complete();
        await _flush();
        expect(sources.map((source) => source['uri']),
            ['$origin/media-1.mp4', '$origin/media-2.mp4']);
        expect(sources.last['initialPositionMs'], rewind ? 0 : errorPositionMs);
        expect(nativePosition, rewind ? 0 : errorPositionMs);
        expect(speeds.last, 1.75);
        expect(pitches.last, 0.5);
        expect(nativePlaying, isFalse);
        expect(playCalls, previousPlayCalls);
        expect(video.state.video!.backendPlayback!.label, 'Backend2');
        expect(
            selector.selectedValue(await db.getCurrentlySelectedServer()), '0');
      } finally {
        if (!releaseAlternate.isCompleted) releaseAlternate.complete();
        await video.close();
      }
    });
  }

  test('Watch HLS first load seeks once before playing', () async {
    final video = savedCubit(_video('video', null)
        .copyWith(hlsUrl: 'https://instance.example/playlist.m3u8'));
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 10));
      expect(sources.single['initialPositionMs'], isNull);
      expect(sources.single['startPlaying'], isNull);
      expect(seeks, [10000]);
      expect(playCalls, 1);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test('Watch HLS recovery seeks only to the failed playhead', () async {
    final original = _video('video', null);
    final video = savedCubit(original);
    player.refreshResults.add(
        original.copyWith(hlsUrl: 'https://instance.example/playlist.m3u8'));
    try {
      await video.playVideo(false, startAt: const Duration(seconds: 10));
      nativePosition = 20240;
      await error(retryable: true, errorPositionMs: nativePosition);
      await _flush();
      expect(sources.last['uri'], contains('playlist.m3u8'));
      expect(seeks, [20240]);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  for (final interrupt in [false, true]) {
    test(
        'Watch HLS recovery retains the latest position during speed setup, interrupt=$interrupt',
        () async {
      final original = _video('video', null);
      final video = savedCubit(original);
      player.refreshResults.addAll([
        original.copyWith(hlsUrl: 'https://instance.example/playlist.m3u8'),
        original,
      ]);
      final restore = Completer<void>();
      try {
        await video.playVideo(false, startAt: const Duration(seconds: 10));
        nativePosition = 20240;
        heldSpeed = restore;
        await error(retryable: true, errorPositionMs: nativePosition);
        await _flush();
        expect(sources.last['uri'], contains('playlist.m3u8'));
        if (interrupt) {
          // This decoder failed before it acknowledged its resume target.
          await error(retryable: true, errorPositionMs: 0);
          await _flush();
        } else {
          await video.seek(const Duration(seconds: 32));
        }
        restore.complete();
        await _flush();
        if (interrupt) {
          expect(sources, hasLength(3));
          expect(sources.last['initialPositionMs'], 20240);
        } else {
          expect(nativePosition, 32000);
          expect(seeks, [32000]);
        }
        expect(nativePlaying, isTrue);
      } finally {
        if (!restore.isCompleted) restore.complete();
        await video.close();
      }
    });
  }

  for (final hls in [true, false]) {
    test(
        'Watch retains the unacknowledged resume of ${hls ? 'HLS' : 'a video with unknown length'} during recovery',
        () async {
      const resume = Duration(seconds: 23);
      final original = _video('video', null).copyWith(
          hlsUrl: hls ? 'https://instance.example/playlist.m3u8' : null,
          lengthSeconds: hls ? 60 : 0);
      final video = savedCubit(original);
      final seek = heldSeeks[resume.inMilliseconds] = Completer<void>();
      final refresh = player.heldRefresh = Completer<void>();
      player.refreshResults.add(_video('video', null));
      final opening = video.playVideo(false, startAt: resume);
      try {
        await _flush();
        expect(sources.single['initialPositionMs'], isNull);
        expect(seeks, [resume.inMilliseconds]);
        expect(video.position(), Duration.zero);
        await error(retryable: true);
        await player.refreshStarted.future;
        seek.complete();
        await opening;
        expect(playCalls, 0,
            reason: 'An opening that has failed cannot resume during refresh.');
        refresh.complete();
        await _flush();
        expect(sources.last['initialPositionMs'], resume.inMilliseconds);
        expect(video.position(), resume);
      } finally {
        if (!seek.isCompleted) seek.complete();
        if (!refresh.isCompleted) refresh.complete();
        await opening;
        await video.close();
      }
    });
  }

  test('standard Invidious refreshes its current route after a transient error',
      () async {
    final video = cubit(session: false);
    try {
      final original = video.state.video!;
      final refreshed = original.copyWith(
          formatStreams: _video('refreshed', null).formatStreams);
      player.refreshResults.add(refreshed);
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 18));
      await error(retryable: true);
      await _flush();
      expect(player.refreshRequests, [original]);
      expect(retryService.retriedVideos, isEmpty);
      expect(sources.last['uri'],
          'https://instance.example/refreshed-default-1.mp4');
      expect(seeks.last, 18000);
      expect(nativePlaying, isTrue);
      expect(player.state.currentlyPlaying, same(refreshed));
      expect(video.state.video, same(refreshed));
    } finally {
      await video.close();
    }
  });

  test('refresh preserves quality, speed, pitch and the latest paused seek',
      () async {
    final video = cubit(count: 2);
    final held = player.heldRefresh = Completer<void>();
    try {
      final original = video.state.video!;
      player.refreshResults.add(original.copyWith(
          formatStreams:
              _video('refreshed', original.backendPlayback, sources: 2)
                  .formatStreams));
      await video.playVideo(false);
      await video.selectVideoTrack(0);
      video.setSpeed(1.75);
      video.setPitchSemitones(-12);
      await video.seek(const Duration(seconds: 23));
      await _flush();
      await error(retryable: true);
      await _flush();
      video.pause();
      await video.seek(const Duration(seconds: 27));
      final previousPlayCalls = playCalls;
      held.complete();
      await _flush();
      expect(sources.last['uri'], 'https://instance.example/refreshed-a-2.mp4');
      expect(sources.last['initialPositionMs'], 27000);
      expect(nativePosition, 27000);
      expect(seeks.last, 23000);
      expect(speeds.last, 1.75);
      expect(pitches.last, 0.5);
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
      expect(
          video.state.video!.backendPlayback, same(original.backendPlayback));
      expect(retryService.retriedVideos, isEmpty);
    } finally {
      if (!held.isCompleted) held.complete();
      await video.close();
    }
  });

  test('failed refreshed source uses the remaining refresh before alternates',
      () async {
    final video = cubit();
    try {
      final original = video.state.video!;
      player.refreshResults.addAll([
        original.copyWith(
            formatStreams: _video('refreshed-one', original.backendPlayback)
                .formatStreams),
        original.copyWith(
            formatStreams: _video('refreshed-two', original.backendPlayback)
                .formatStreams),
      ]);
      failedUrls['https://instance.example/refreshed-one-a-1.mp4'] = true;
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 19));
      await error(retryable: true);
      await _flush();
      expect(player.refreshRequests, hasLength(2));
      expect(retryService.retriedVideos, isEmpty);
      expect(sources.map((source) => source['uri']), [
        'https://instance.example/video-a-1.mp4',
        'https://instance.example/refreshed-one-a-1.mp4',
        'https://instance.example/refreshed-two-a-1.mp4',
      ]);
      expect(seeks.last, 19000);
      expect(nativePlaying, isTrue);
    } finally {
      await video.close();
    }
  });

  test('focus loss during refresh gates play and seek before a pause arrives',
      () async {
    final video = cubit();
    final held = player.heldRefresh = Completer<void>();
    try {
      final original = video.state.video!;
      player.refreshResults.add(original.copyWith(
          formatStreams:
              _video('refreshed', original.backendPlayback).formatStreams));
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 14));
      await error(retryable: true);
      await _flush();
      player.interrupted = true;
      final previousPlayCalls = playCalls;
      video.play();
      held.complete();
      await _flush();
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
      await video.seek(const Duration(seconds: 17));
      video.play();
      await _flush();
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
      player.interrupted = false;
      video.play();
      await _flush();
      expect(nativePlaying, isTrue);
      expect(seeks.last, 17000);
    } finally {
      if (!held.isCompleted) held.complete();
      await video.close();
    }
  });

  test('parent pause during refresh wins before its decoder command arrives',
      () async {
    final video = cubit();
    final held = player.heldRefresh = Completer<void>();
    try {
      final original = video.state.video!;
      player.refreshResults.add(original.copyWith(
          formatStreams:
              _video('refreshed', original.backendPlayback).formatStreams));
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 14));
      await error(retryable: true);
      await _flush();
      player.pause();
      final previousPlayCalls = playCalls;
      held.complete();
      await _flush();
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
      expect(seeks.last, 14000);
      expect(player.state.mediaCommand!.type, MediaCommandType.pause);
    } finally {
      if (!held.isCompleted) held.complete();
      await video.close();
    }
  });

  for (final (status, retryAfter) in [
    (401, null),
    (403, null),
    (429, null),
    (503, const Duration(seconds: 10)),
  ]) {
    test('refresh refusal $status/$retryAfter never switches backend',
        () async {
      final video = cubit();
      player.refreshError = InvidiousServiceError('Unavailable',
          statusCode: status, retryAfter: retryAfter);
      try {
        await video.playVideo(false);
        await error(retryable: true, httpStatus: 502);
        await _flush();
        expect(player.refreshRequests, hasLength(1));
        expect(retryService.retriedVideos, isEmpty);
        expect(sources, hasLength(1));
        expect(player.state.mediaEvent.state, MediaState.error);
        expect(player.recordingPlaybackFailure?.stage,
            RecordingFailureStage.metadata);
        expect(
            player.recordingPlaybackFailure?.error, same(player.refreshError));
        expect(nativePlaying, isFalse);
      } finally {
        await video.close();
      }
    });
  }

  test('new video cancels refresh and duplicate errors cannot start another',
      () async {
    final video = cubit();
    final held = player.heldRefresh = Completer<void>();
    try {
      final original = video.state.video!;
      player.refreshResults.add(original.copyWith(
          formatStreams:
              _video('stale', original.backendPlayback).formatStreams));
      await video.playVideo(false);
      await error(retryable: true);
      await error(retryable: true);
      await _flush();
      expect(player.refreshRequests, hasLength(1));
      video.switchVideo(_video('replacement', BackendPlayback(preferred)));
      await _flush();
      held.complete();
      await _flush();
      expect(sources.map((source) => source['uri']), [
        'https://instance.example/video-a-1.mp4',
        'https://instance.example/replacement-a-1.mp4',
      ]);
      expect(video.state.video!.videoId, 'replacement');
      expect(retryService.retriedVideos, isEmpty);
    } finally {
      if (!held.isCompleted) held.complete();
      await video.close();
    }
  });

  test('paused quality change retains position, speed and paused intent',
      () async {
    final video = cubit(count: 2);
    try {
      await video.playVideo(false);
      await video.videoController!.setSpeed(1.75);
      video.seek(const Duration(seconds: 12));
      video.pause();
      await _flush();
      final previousPlayCalls = playCalls;
      video.selectVideoTrack(0);
      await _flush();
      expect(sources.last['uri'], 'https://instance.example/video-a-2.mp4');
      expect(seeks.last, 12000);
      expect(speeds.last, 1.75);
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
    } finally {
      await video.close();
    }
  });

  test('quality change retains a user seek awaiting native completion',
      () async {
    final video = cubit(count: 2);
    final held = heldSeeks[18000] = Completer<void>();
    Future<void>? seeking;
    try {
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 12));
      video.pause();
      await _flush();
      seeking = video.seek(const Duration(seconds: 18));
      await _flush();
      final previousPlayCalls = playCalls;
      await video.selectVideoTrack(0);
      await _flush();
      expect(sources.last['uri'], 'https://instance.example/video-a-2.mp4');
      expect(sources.last['initialPositionMs'], 18000);
      expect(seeks.last, 18000,
          reason: 'Quality changes must restore the latest requested seek.');
      held.complete();
      await seeking;
      await _flush();
      expect(video.position(), const Duration(seconds: 18));
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
    } finally {
      if (!held.isCompleted) held.complete();
      await seeking;
      await video.close();
    }
  });

  for (final interruption in ['pause', 'parent pause', 'focus']) {
    test('$interruption during quality setup prevents stale autoplay',
        () async {
      final video = cubit(count: 2);
      final held = heldSources['https://instance.example/video-a-2.mp4'] =
          Completer<void>();
      try {
        await video.playVideo(false);
        video.setSpeed(1.75);
        video.setPitchSemitones(-12);
        await video.seek(const Duration(seconds: 12));
        await video.selectVideoTrack(0);
        await _flush();
        if (interruption == 'pause') {
          video.pause();
        } else if (interruption == 'parent pause') {
          // Do not deliver the queued command to the decoder. Admission must
          // already honor the parent's latest intent at this point.
          player.pause();
        } else {
          player.interrupted = true;
        }
        await video.seek(const Duration(seconds: 18));
        final previousPlayCalls = playCalls;
        held.complete();
        await _flush();
        expect(sources.last['uri'], 'https://instance.example/video-a-2.mp4');
        expect(seeks.last, 18000);
        expect(speeds.last, 1.75);
        expect(pitches.last, 0.5);
        expect(nativePlaying, isFalse);
        expect(playCalls, previousPlayCalls);
      } finally {
        if (!held.isCompleted) held.complete();
        await video.close();
      }
    });
  }

  test('pause during a failed source survives ordinary format fallback',
      () async {
    const first = 'https://instance.example/video-a-1.mp4';
    failedUrls[first] = false;
    final held = heldSources[first] = Completer<void>();
    final video = cubit(count: 2);
    try {
      final loading = video.playVideo(false);
      await _flush();
      video.pause();
      held.complete();
      await loading;
      await _flush();
      expect(sources, hasLength(2));
      expect(retryService.retriedVideos, isEmpty);
      expect(nativePlaying, isFalse);
      expect(playCalls, 0);
    } finally {
      await video.close();
    }
  });

  for (final pauseDuringSwitch in [false, true]) {
    test(
        'DASH child origin block advances once and resumes, pause=$pauseDuringSwitch',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await settings.setUseDash(true);
      retryService.httpClient.close();
      service = retryService = _RetryService(
          httpClient: MockClient((request) async =>
              http.Response(_staticDashManifest, 200, request: request)));
      final video = cubit();
      final original = video.state.video!
          .copyWith(dashUrl: 'https://instance.example/manifest.mpd');
      final held = heldSources['https://instance.example/video-a-1.mp4'] =
          Completer<void>();
      final heldSeek = heldSeeks[18000] = Completer<void>();
      Future<void>? seeking;
      try {
        video.switchVideo(original);
        await _flush();
        expect(sources.single['formatHint'], 'dash');
        await video.seek(const Duration(seconds: 12));
        if (pauseDuringSwitch) {
          seeking = video.seek(const Duration(seconds: 18));
          await _flush();
        }
        final previousPlayCalls = playCalls;
        await error(retryable: false, mediaOriginBlocked: true);
        await _flush();
        expect(sources.last['initialPositionMs'],
            pauseDuringSwitch ? 18000 : 12000);
        if (pauseDuringSwitch) {
          video.pause();
          await video.seek(const Duration(seconds: 25));
        }
        held.complete();
        heldSeek.complete();
        await seeking;
        await _flush();
        expect(
            video.position(), Duration(seconds: pauseDuringSwitch ? 25 : 12));
        expect(nativePlaying, !pauseDuringSwitch);
        if (pauseDuringSwitch) expect(playCalls, previousPlayCalls);
        await error(retryable: false, mediaOriginBlocked: true);
        await _flush();
        expect(sources.map((source) => source['uri']), [
          'https://instance.example/manifest.mpd?local=true',
          'https://instance.example/video-a-1.mp4',
        ]);
        expect(player.playbackFailureReason,
            PlaybackFailureReason.separateMediaHost);
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        if (!held.isCompleted) held.complete();
        if (!heldSeek.isCompleted) heldSeek.complete();
        await seeking;
        await video.close();
      }
    });
  }

  for (final change in ['mode', 'credentials', 'queue']) {
    test('late media-source fallback cannot autoplay after $change changes',
        () async {
      final video = cubit(count: 2);
      final held = heldSources['https://instance.example/video-a-2.mp4'] =
          Completer<void>();
      try {
        await video.playVideo(false);
        await error(retryable: false, mediaOriginBlocked: true);
        await _flush();
        expect(sources, hasLength(2));
        final previousPlayCalls = playCalls;
        switch (change) {
          case 'mode':
            player.switchAudio(true);
          case 'credentials':
            await db.upsertServer((await db.getCurrentlySelectedServer())
                .copyWith(authToken: 'replacement'));
          case 'queue':
            player.emit(player.state.copyWith(
                currentlyPlaying: _video('next', BackendPlayback(preferred))));
        }
        held.complete();
        await _flush();
        expect(playCalls, previousPlayCalls);
        expect(player.refreshRequests, isEmpty);
        expect(retryService.retriedVideos, isEmpty);
      } finally {
        if (!held.isCompleted) held.complete();
        await video.close();
      }
    });
  }

  test('a refused replacement manifest keeps its own terminal reason',
      () async {
    retryService.httpClient.close();
    service = retryService = _RetryService(
        httpClient: MockClient((request) async =>
            http.Response('Refused', 429, headers: {'retry-after': '60'})));
    final video = cubit();
    try {
      video.switchVideo(video.state.video!
          .copyWith(dashUrl: 'https://instance.example/manifest.mpd'));
      await _flush();
      expect(sources.single['uri'], 'https://instance.example/video-a-1.mp4');
      await error(retryable: false, mediaOriginBlocked: true);
      await _flush();
      expect(sources, hasLength(1));
      expect(player.state.mediaEvent.state, MediaState.error);
      expect(player.playbackFailureReason, isNull);
      expect(
          player.recordingPlaybackFailure?.stage, RecordingFailureStage.video);
      expect(
          player.recordingPlaybackFailure?.error,
          isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'raw status', 429));
      expect(player.refreshRequests, isEmpty);
      expect(retryService.retriedVideos, isEmpty);
    } finally {
      await video.close();
    }
  });

  test('a pause while retry metadata is pending prevents autoplay', () async {
    final video = cubit();
    try {
      await video.playVideo(false);
      retryService.heldRetry = Completer<void>();
      await error(retryable: true);
      await _flush();
      expect(retryService.visited, ['Backend B']);
      expect(player.state.requestedBackend?.label, 'Backend B');
      expect(player.state.mediaEvent.value, 'Backend B');
      video.pause();
      final previousPlayCalls = playCalls;
      retryService.heldRetry!.complete();
      await _flush();
      expect(sources, hasLength(2));
      expect(nativePlaying, isFalse);
      expect(playCalls, previousPlayCalls);
      expect(player.state.requestedBackend?.label, 'Backend B');
    } finally {
      await video.close();
    }
  });

  test('stopping invalidates pending metadata and duplicate native failures',
      () async {
    final video = cubit();
    await video.playVideo(false);
    retryService.heldRetry = Completer<void>();
    await error(retryable: true);
    await error(retryable: true);
    await _flush();
    expect(retryService.visited, ['Backend B']);
    await video.stopForProxyChange();
    retryService.heldRetry!.complete();
    await _flush();
    expect(sources, hasLength(1));
    expect(video.videoController, isNull);
    await video.close();
  });

  test('new video supersedes an older backend response', () async {
    final video = cubit();
    try {
      await video.playVideo(false);
      retryService.heldRetry = Completer<void>();
      await error(retryable: true);
      await _flush();
      video.switchVideo(_video('new-video', BackendPlayback(preferred)));
      await _flush();
      retryService.heldRetry!.complete();
      await _flush();
      expect(video.state.video!.videoId, 'new-video');
      expect(sources.map((source) => source['uri']), [
        'https://instance.example/video-a-1.mp4',
        'https://instance.example/new-video-a-1.mp4',
      ]);
    } finally {
      await video.close();
    }
  });

  test('manual metadata supersedes an in-flight automatic native recovery',
      () async {
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    final video = cubit();
    try {
      await video.playVideo(false);
      retryService.heldRetry = Completer<void>();
      await error(retryable: true);
      await _flush();
      expect(retryService.visited, ['Backend B']);
      final automaticRequest = player.state.requestedBackend!;
      final originalGeneration = player.backendPlaybackGeneration;
      retryService.heldManual = Completer<void>();
      final selecting = player.selectBackend('c',
          expectedVideoId: 'video', expectedRequest: automaticRequest);
      await retryService.manualStarted.future;
      final manualRequest = player.state.requestedBackend!;
      expect(player.backendPlaybackGeneration, greaterThan(originalGeneration));
      expect(manualRequest.label, 'Backend C');
      expect(player.state.backendRecovery!.phase, BackendRecoveryPhase.trying);

      // The old recovery result and its decoder errors must not install B,
      // fail C, or replace C's progress message while its metadata is pending.
      retryService.heldRetry!.complete();
      await error(retryable: false);
      await _flush();
      expect(sources, hasLength(1));
      expect(player.state.requestedBackend, same(manualRequest));
      expect(player.state.backendRecovery!.phase, BackendRecoveryPhase.trying);

      retryService.heldManual!.complete();
      await selecting;
      video.handleCommand(player.state.mediaCommand!);
      await _flush();
      expect(sources.map((source) => source['uri']), [
        'https://instance.example/video-a-1.mp4',
        'https://instance.example/video-c-1.mp4',
      ]);
      expect(video.state.video!.backendPlayback, same(manualRequest));
      expect(player.state.requestedBackend, same(manualRequest));
      expect(retryService.visited, ['Backend B']);
    } finally {
      if (retryService.heldRetry?.isCompleted == false) {
        retryService.heldRetry!.complete();
      }
      if (retryService.heldManual?.isCompleted == false) {
        retryService.heldManual!.complete();
      }
      await _flush();
      await video.close();
    }
  });

  test('a successful replacement clears the previous HTTP failure', () async {
    const failed = 'https://instance.example/video-a-1.mp4';
    failedUrls[failed] = true;
    mediaStatus[failed] = 502;
    final video = cubit(count: 2);
    try {
      await video.playVideo(false);
      await _flush();
      expect(nativePlaying, isTrue);
      expect(sources, hasLength(2));
      await error(retryable: false);
      await _flush();
      expect(player.playbackStatus, MediaState.error);
      expect(player.recordingPlaybackFailure?.error, isNull);
    } finally {
      await video.close();
    }
  });

  test('repeated backend failures share the two-alternative budget', () async {
    for (final backend in ['a', 'b', 'c']) {
      final url = 'https://instance.example/video-$backend-1.mp4';
      failedUrls[url] = true;
      mediaStatus[url] = backend == 'c' ? 502 : 503;
    }
    final video = cubit();
    try {
      await video.playVideo(false);
      await _flush();
      expect(retryService.visited, ['Backend B', 'Backend C']);
      expect(sources, hasLength(3));
      expect(player.state.mediaEvent.state, MediaState.error);
      expect(player.recordingPlaybackFailure?.webPlayerVideoId, isNull);
      expect(
          player.recordingPlaybackFailure?.error,
          isA<InvidiousServiceError>()
              .having((e) => e.statusCode, 'last status', 502));
      expect(nativePlaying, isFalse);
    } finally {
      await video.close();
    }
  });
}
