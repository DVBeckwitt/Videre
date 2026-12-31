import 'dart:async';
import 'dart:convert';
import 'dart:io' show sleep;

import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/media_handler.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/replay_gain.dart';
import 'package:clipious/music/models/song_transition.dart';
import 'package:clipious/music/services/browse_music_opening.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/models/manual_music_preparation.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/sleep_timer.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/runtime_audio_player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart'
    show
        AndroidMediaFailure,
        PlayerException,
        ProcessingState,
        ProgressiveAudioSource;
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _server = Server(url: 'https://instance.example');

Video _song(String id) => Video(
        videoId: id,
        title: id,
        lengthSeconds: 120,
        queueEntryId: 'queue-$id',
        playbackConnection: BackendPlayback(_server),
        playbackSourceId: Object(),
        musicMetadata: MusicMetadata(title: id, artist: 'Artist'),
        adaptiveFormats: [
          AdaptiveFormat(
              null,
              '128000',
              null,
              '${_server.url}/$id',
              '140',
              'audio/mp4',
              '100',
              '1',
              'RECTANGULAR',
              'mp4',
              'mp4a',
              null,
              null),
        ]);

class _Queue extends TestPlayerCubit {
  final listeners = <ValueChanged<List<IdedVideo>>>{};
  final events = <MediaEvent>[];
  @override
  IdedVideo? automaticMusicSuccessor;
  bool useParentSelectionCommands = false;
  bool _committingFixtureSelection = false;
  @override
  bool get isCommittingMusicSelection => useParentSelectionCommands
      ? super.isCommittingMusicSelection
      : _committingFixtureSelection;
  set isCommittingMusicSelection(bool value) =>
      _committingFixtureSelection = value;
  MediaCommand? committedCommand;
  @override
  bool isManualMusicSelectionCommand(MediaCommand command) =>
      useParentSelectionCommands
          ? super.isManualMusicSelectionCommand(command)
          : isCommittingMusicSelection && identical(command, committedCommand);
  String? automaticTarget;
  bool useParentHandoff = false;
  VoidCallback? onNaturalCompletion;
  VoidCallback? onPublishedReady;
  Video? refreshedCurrent;
  _Queue(super.initialState, super.settings);
  RuntimeAudioPlayer? browseRuntime;

  @override
  PausedBrowseMusicAudio? takeBrowseMusicAudio(Video video) =>
      browseRuntime?.takeBrowseMusicAudio(video);

  @override
  Future<Video?> refreshCurrentPlayback(Video video,
      {required bool Function() isCurrent}) async {
    final refreshed = refreshedCurrent;
    if (refreshed != null && isCurrent()) return refreshed;
    return super.refreshCurrentPlayback(video, isCurrent: isCurrent);
  }

  @override
  bool isAutomaticMusicHandoffTo(String queueId) => useParentHandoff
      ? super.isAutomaticMusicHandoffTo(queueId)
      : queueId == automaticTarget;

  @override
  void addAdjacentMusicListener(ValueChanged<List<IdedVideo>> listener) =>
      listeners.add(listener);

  @override
  void removeAdjacentMusicListener(ValueChanged<List<IdedVideo>> listener) =>
      listeners.remove(listener);

  void publish(List<IdedVideo> adjacent) {
    for (final listener in listeners.toList()) {
      listener(adjacent);
    }
  }

  void select(Video video) => emit(state.copyWith(currentlyPlaying: video));

  void selectLocal(DownloadedVideo song, List<DownloadedVideo> queue,
          {Duration? startAt}) =>
      emit(state.copyWith(
          videos: [],
          currentlyPlaying: null,
          offlineVideos: queue,
          offlineCurrentlyPlaying: song,
          startAt: startAt));

  @override
  void setEvent(MediaEvent event) {
    final successor = automaticMusicSuccessor;
    if (event.state == MediaState.completed && successor != null) {
      automaticTarget = playbackQueueId(successor);
    }
    events.add(event);
    emit(state.copyWith(mediaEvent: event));
    if (event.state == MediaState.ready) onPublishedReady?.call();
    if (event.state == MediaState.completed) onNaturalCompletion?.call();
  }
}

class _ManualAudio extends AudioPlayerCubit {
  _ManualAudio(super.initialState, super.player, super.settings);

  Duration? idleLimit;
  Duration? zeroByteLimit;
  @override
  Duration get musicOpeningIdleLimit =>
      idleLimit ?? super.musicOpeningIdleLimit;
  @override
  Duration get musicZeroByteOpeningLimit =>
      zeroByteLimit ?? super.musicZeroByteOpeningLimit;
}

class _Decoder {
  final String id;
  final Map<Object?, Object?>? androidLoadControl;
  final loads = <String>[];
  final loadedUris = <String>[];
  final playedTracks = <String>[];
  final playVolumes = <double>[];
  final playMusicGains = <double>[];
  final pauseVolumes = <double>[];
  final playPositions = <Duration>[];
  Duration position = Duration.zero;
  final volumes = <double>[];
  final seeks = <Duration>[];
  int currentIndex = 0;
  bool holdSeekEvent = false;
  final loadPositions = <Duration>[];
  double get volume => volumes.lastOrNull ?? 1;
  double speed = 1;
  int speedSetCalls = 0;
  double pitch = 1;
  Completer<void>? pauseGate;
  Completer<void>? speedSetGate;
  Completer<void>? pitchSetGate;
  double musicGain = 1;
  bool playing = false;
  bool advanceNativePosition = true;
  int nativeProgressReads = 0;
  FutureOr<Map<String, Object?>?> Function()? progressOverride;
  String? sourceId;
  int? loadRevision;
  int idleReads = 0;
  Completer<void>? nextNativeProgressRead;
  int lastNativePositionMs = 0;
  int? fixedNativePositionMs;
  ProcessingStateMessage nativeState = ProcessingStateMessage.idle;
  Duration nativeDuration = const Duration(minutes: 2);
  final nativeClock = Stopwatch()..start();
  final playClock = Stopwatch();
  int pauses = 0;
  bool disposed = false;
  _Decoder(this.id, this.androidLoadControl);

  MethodChannel get channel =>
      MethodChannel('com.ryanheise.just_audio.methods.$id');
  MethodChannel get events =>
      MethodChannel('com.ryanheise.just_audio.events.$id');
  MethodChannel get data => MethodChannel('com.ryanheise.just_audio.data.$id');

  Future<void> report(ProcessingStateMessage state, Duration position) async {
    this.position = position;
    nativeState = state;
    playClock.reset();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope({
              'processingState': state.index,
              'updateTime': DateTime.now().millisecondsSinceEpoch,
              'updatePosition': position.inMicroseconds,
              'bufferedPosition': nativeDuration.inMicroseconds,
              'duration': nativeDuration.inMicroseconds,
              'currentIndex': currentIndex,
            }),
            (_) {});
  }
}

Future<void> _until(bool Function() predicate, String description) async {
  final elapsed = Stopwatch()..start();
  while (!predicate() && elapsed.elapsed < const Duration(seconds: 4)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(predicate(), isTrue, reason: description);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const mainChannel = MethodChannel('com.ryanheise.just_audio.methods');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _Queue player;
  late _ManualAudio audio;
  late Video current;
  late Video next;
  late Video previous;
  late List<_Decoder> decoders;
  late TargetPlatform? originalTarget;
  Completer<void>? loadGate;
  String? heldTrack;
  Map<String, int>? initialOpeningProgress;
  String? failingTrack;
  String? decoderRejectedTrack;
  late Set<String> retryableTracks;
  late Set<String> blockedTracks;
  Future<Object?> Function(_Decoder, MethodCall)? albumMethod;

  Iterable<_Decoder> loaded(String id) =>
      decoders.where((d) => d.loads.contains(id));

  setUp(() async {
    originalTarget = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    decoders = [];
    loadGate = null;
    heldTrack = null;
    initialOpeningProgress = null;
    failingTrack = null;
    decoderRejectedTrack = null;
    retryableTracks = {};
    blockedTracks = {};
    albumMethod = null;
    messenger.setMockMethodCallHandler(mainChannel, (call) async {
      if (call.method == 'init') {
        final configuration = call.arguments['audioLoadConfiguration'] as Map?;
        final decoder = _Decoder(call.arguments['id'] as String,
            configuration?['androidLoadControl'] as Map<Object?, Object?>?);
        decoder.musicGain =
            (call.arguments['androidMusicGain'] as num?)?.toDouble() ?? 1;
        final options = call.arguments['androidMusicPlayerOptions'] as Map?;
        if (options != null) {
          decoder.volumes.add(options['volume'] as double);
          decoder.speed = options['speed'] as double;
          decoder.pitch = options['pitch'] as double;
        }
        decoders.add(decoder);
        messenger.setMockMethodCallHandler(decoder.events, (_) async => null);
        messenger.setMockMethodCallHandler(decoder.data, (_) async => null);
        messenger.setMockMethodCallHandler(decoder.channel, (method) async {
          if (albumMethod != null &&
              const {
                'getPlaylistItem',
                'appendLocalSuccessor',
                'trimLocalSuccessor'
              }.contains(method.method)) {
            return albumMethod!(decoder, method);
          }
          if (method.method == 'load') {
            decoder.loadRevision =
                method.arguments['videreLoadRevision'] as int?;
            decoder.nativeState = ProcessingStateMessage.loading;
            final playlist = method.arguments['audioSource'] as Map;
            final child = (playlist['children'] as List).single as Map;
            decoder.sourceId = child['id'] as String;
            final uri = child['uri'] as String;
            decoder.loadedUris.add(uri);
            final id = Uri.parse(uri).pathSegments.last;
            decoder.loads.add(id);
            final start = Duration(
                microseconds: method.arguments['initialPosition'] as int? ?? 0);
            decoder.loadPositions.add(start);
            if (id == heldTrack) await loadGate?.future;
            if (id == decoderRejectedTrack) {
              throw PlatformException(
                  code: '4001',
                  message: 'Decoder init failed',
                  details: {'androidMediaFailure': 'decoder', 'index': 0});
            }
            if (retryableTracks.contains(id) || blockedTracks.contains(id)) {
              throw PlatformException(
                  code: '2002',
                  message: 'Stream unavailable: $id',
                  details: {
                    'backendRetryable': retryableTracks.contains(id),
                    'mediaOriginBlocked': blockedTracks.contains(id),
                    'index': 0
                  });
            }
            if (id == failingTrack) {
              throw PlatformException(code: '400', message: 'Warm load failed');
            }
            final duration = decoder.nativeDuration;
            if (!decoder.disposed) {
              await decoder.report(ProcessingStateMessage.ready, start);
            }
            return {'duration': duration.inMicroseconds};
          }
          final playReady = method.method == 'playReady';
          if (playReady &&
              (decoder.loadRevision == null ||
                  method.arguments['videreLoadRevision'] !=
                      decoder.loadRevision ||
                  (decoder.nativeState != ProcessingStateMessage.ready &&
                      decoder.nativeState !=
                          ProcessingStateMessage.buffering))) {
            return false;
          }
          if (method.method == 'play' || playReady) {
            decoder.playing = true;
            decoder.playClock
              ..reset()
              ..start();
            decoder.playVolumes.add(decoder.volume);
            decoder.playMusicGains.add(decoder.musicGain);
            decoder.playPositions.add(decoder.position);
            decoder.playedTracks.add(decoder.loads.last);
            if (playReady) return true;
          }
          if (method.method == 'pause') {
            await decoder.pauseGate?.future;
            decoder.playing = false;
            decoder.playClock.stop();
            decoder.pauses++;
            decoder.pauseVolumes.add(decoder.volume);
          }
          if (method.method == 'setVolume') {
            decoder.volumes.add((method.arguments['volume'] as num).toDouble());
          }
          if (method.method == 'setAndroidMusicGain') {
            decoder.musicGain = (method.arguments['gain'] as num).toDouble();
          }
          if (method.method == 'setSpeed') {
            decoder.speedSetCalls++;
            await decoder.speedSetGate?.future;
            decoder.speed = method.arguments['speed'] as double;
          }
          if (method.method == 'setPitch') {
            await decoder.pitchSetGate?.future;
            decoder.pitch = method.arguments['pitch'] as double;
          }
          if (method.method == 'seek') {
            decoder.currentIndex =
                method.arguments['index'] as int? ?? decoder.currentIndex;
            final position =
                Duration(microseconds: method.arguments['position'] as int);
            decoder.seeks.add(position);
            if (decoder.holdSeekEvent) {
              decoder.position = position;
            } else {
              await decoder.report(ProcessingStateMessage.ready, position);
            }
          }
          if (method.method == 'getNetworkOpeningProgress') {
            expect(method.arguments['audioSourceId'], decoder.sourceId);
            decoder.idleReads++;
            if (decoder.loads.last != heldTrack) return null;
            return decoder.idleReads == 1 && initialOpeningProgress != null
                ? initialOpeningProgress
                : {'idleMillis': 12000};
          }
          if (method.method == 'getPlaybackProgress') {
            decoder.nativeProgressReads++;
            final pending = decoder.nextNativeProgressRead;
            decoder.nextNativeProgressRead = null;
            if (pending != null) await pending.future;
            final duration = decoder.nativeDuration;
            final elapsed = decoder.playing && decoder.advanceNativePosition
                ? decoder.playClock.elapsedMilliseconds
                : 0;
            decoder.lastNativePositionMs = decoder.fixedNativePositionMs ??
                (decoder.position.inMilliseconds + elapsed)
                    .clamp(0, duration.inMilliseconds)
                    .toInt();
            final override = decoder.progressOverride;
            final fields = await override?.call();
            if (override != null && fields == null) return null;
            return {
              'positionMillis': decoder.lastNativePositionMs,
              'bufferedPositionMillis': duration.inMilliseconds,
              'durationMillis': duration.inMilliseconds,
              'sampledAtMillis': decoder.nativeClock.elapsedMilliseconds,
              'sourceRevision': decoder.loads.length,
              'playWhenReady': decoder.playing,
              'isPlaying': decoder.playing,
              'processingState': decoder.nativeState.index,
              'suppressionReason': 0,
              'seekPending': false,
              'hasError': false,
              ...?fields,
            };
          }
          return <String, Object?>{};
        });
      }
      if (call.method == 'disposePlayer') {
        decoders.firstWhere((d) => d.id == call.arguments['id']).disposed =
            true;
      }
      return <String, Object?>{};
    });
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(_server);
    await db.useServer(_server);
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    current = _song('current');
    previous = _song('previous');
    next = _song('next');
    player = _Queue(
        PlayerState.init([previous, current, next]).copyWith(
            isPlaying: true,
            isAudio: true,
            isHidden: false,
            currentlyPlaying: current),
        settings);
    audio = _ManualAudio(AudioPlayerState(video: current), player, settings);
    await _until(
        () => loaded('current').any((d) => d.playedTracks.contains('current')),
        'Current song starts playing');
  });

  tearDown(() async {
    if (loadGate != null && !loadGate!.isCompleted) loadGate!.complete();
    await audio.close();
    expect(player.listeners, isEmpty);
    expect(decoders.every((decoder) => decoder.disposed), isTrue);
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    messenger.setMockMethodCallHandler(mainChannel, null);
    for (final decoder in decoders) {
      messenger.setMockMethodCallHandler(decoder.channel, null);
      messenger.setMockMethodCallHandler(decoder.events, null);
      messenger.setMockMethodCallHandler(decoder.data, null);
    }
    debugDefaultTargetPlatformOverride = originalTarget;
  });

  Future<(_Decoder, _Decoder)> prepareTransition(SongTransitionMode mode,
      {int seconds = 1}) async {
    await settings.setSongTransitionSeconds(seconds);
    await settings.setSongTransitionMode(mode);
    player.automaticMusicSuccessor = next;
    player.publish([next]);
    await _until(() => loaded('next').isNotEmpty, 'Next song was preloaded');
    return (loaded('current').single, loaded('next').single);
  }

  void expectOriginalPlaying(_Decoder original) {
    expect(original.playing, isTrue);
    expect(original.disposed, isFalse);
    expect(original.loads, [current.videoId]);
    expect(original.playedTracks, [current.videoId]);
    expect(original.pauses, 0);
    expect(original.seeks, isEmpty);
    expect(audio.state.video?.queueEntryId, current.queueEntryId);
    expect(player.state.currentQueueId, current.queueEntryId);
  }

  for (final scenario in [
    'cold handoff',
    'companion handoff',
    'manual handoff',
    'cold buffering',
    'manual buffering',
    'cancelled buffering',
    'expired buffering',
    'failed load',
    'leaving viewport',
  ]) {
    test('paused browse decoder handles $scenario', () async {
      final failPreload = scenario == 'failed load';
      final leaveViewport = scenario == 'leaving viewport';
      final companion = scenario == 'companion handoff';
      final buffering = scenario.endsWith('buffering');
      final manual = scenario.startsWith('manual');
      final cancelled = scenario == 'cancelled buffering';
      final expired = scenario == 'expired buffering';
      final promotionBuffered = Completer<void>();
      _Decoder? pausedDecoder;
      const proxy = MethodChannel('videre/proxy');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(proxy, (call) async {
        calls.add(call.method);
        if (call.method == 'promotePausedPlayback' && buffering) {
          await pausedDecoder!
              .report(ProcessingStateMessage.buffering, Duration.zero);
          // Deliver the resumed reader's event before acknowledging promotion.
          await Future<void>.delayed(Duration.zero);
          promotionBuffered.complete();
        }
        return switch (call.method) {
          'beginPausedPlayback' => 'reserved',
          'markPausedPlaybackReady' => true,
          'promotePausedPlayback' => true,
          'probeCompanionMusicOpening' => Uint8List(64),
          _ => null,
        };
      });
      final owner = _Queue(
          PlayerState.init([next]).copyWith(isAudio: true, isHidden: false),
          settings);
      final runtime = owner.browseRuntime = RuntimeAudioPlayer(owner);
      try {
        final id = companion ? 'fixture1234' : next.videoId;
        final signedUrl = '${_server.url}/$id?sig=a%2fb&part=1&part=2';
        var target = next.copyWith(
            videoId: id,
            isListed: true,
            playbackSourceId: PreparedMusicSource(),
            adaptiveFormats: [
              AdaptiveFormat(
                  null,
                  '128000',
                  null,
                  signedUrl,
                  '140',
                  'audio/mp4',
                  '100',
                  '1',
                  'RECTANGULAR',
                  'mp4',
                  'mp4a',
                  null,
                  null),
            ]);
        late final BrowseMusicDecoderOffer offer;
        BrowseMusicOpeningRequest? opening;
        if (companion) {
          var server = await db.getCurrentlySelectedServer();
          server = await db.setMediaCompanionOrigin(
              server, 'https://media.example',
              enabled: true);
          final route = await ActivityInstanceRoute.resolve(
              db, InstanceActivity.music,
              publicContent: false, originatingAccount: server);
          target = target.copyWith(
              playbackConnection:
                  BackendPlayback(server, activityRoute: route));
          final browse = BrowseMusicOpening.forTesting(() => Duration.zero);
          opening = browse.start(target,
              isCurrent: () => true,
              companionConsent: () => true,
              onBuffered: (ready) => offer = ready)!;
          addTearDown(opening.cancel);
          await opening.done;
        } else {
          final plan = (await resolveAudioPlaybackSources(
              video: target,
              offlineVideo: null,
              sessionId: 'browse',
              isCurrent: () => true))!;
          offer = BrowseMusicDecoderOffer(target, plan,
              plan.sources.first as ProgressiveAudioSource, (_) => true);
        }
        if (failPreload) failingTrack = target.videoId;
        if (leaveViewport) {
          heldTrack = target.videoId;
          loadGate = Completer<void>();
        }
        var visible = true;
        final leave = runtime.prepareBrowseMusicAudio(offer,
            visible: () => visible, consent: () => true);
        expect(leave, isNotNull);
        await _until(() => loaded(target.videoId).isNotEmpty,
            'The source is handed to the native decoder before selection');
        final paused = loaded(target.videoId).single;
        pausedDecoder = paused;
        expect(paused.playedTracks, isEmpty);
        expect(paused.loadPositions, [Duration.zero]);
        expect(paused.loadedUris, [signedUrl]);
        if (leaveViewport) {
          visible = false;
          leave?.call();
          loadGate!.complete();
        }
        if (failPreload || leaveViewport) {
          await _until(
              () => paused.disposed, 'Unused speculative decoder retired');
          expect(
              runtime.retainBrowseMusicAudio(
                  target.playbackSourceId, () => true),
              isNull);
          expect(
              calls,
              containsAllInOrder(
                  ['beginPausedPlayback', 'cancelPausedPlayback']));
          expect(calls, isNot(contains('promotePausedPlayback')));
          return;
        }
        await _until(() => paused.nativeState == ProcessingStateMessage.ready,
            'The admitted native source reached ready while paused');
        await _until(() => calls.contains('markPausedPlaybackReady'),
            'The native lease acknowledges this Ready source');
        await Future<void>.delayed(Duration.zero);
        if (opening != null) {
          opening.cancel();
          await opening.released;
        }
        var tapCurrent = true;
        if (!manual && !cancelled) {
          // The real parent completes its selection when Ready is published.
          // A pre-admitted decoder stream must not retire the tap while its
          // exact source and native lease are still being revalidated.
          owner.onPublishedReady = () {
            expect(calls, contains('promotePausedPlayback'));
            expect(paused.nativeState, ProcessingStateMessage.ready);
            tapCurrent = false;
          };
        }
        final release = runtime.retainBrowseMusicAudio(
            target.playbackSourceId, () => tapCurrent);
        expect(release, isNotNull);
        visible = false;
        if (cancelled) {
          final handoff = runtime.takeBrowseMusicAudio(target)!;
          try {
            var settled = false;
            final result = handoff
                .promote(target, offer.plan, () => tapCurrent)
                .then((reused) {
              settled = true;
              return reused;
            });
            await promotionBuffered.future.timeout(const Duration(seconds: 2));
            await Future<void>.delayed(Duration.zero);
            expect(handoff.decoder.processingState, ProcessingState.buffering);
            expect(settled, isFalse);
            expect(paused.loads, [target.videoId]);
            tapCurrent = false;
            await handoff.revoke();
            expect(await result.timeout(const Duration(seconds: 1)), isFalse);
            expect(paused.playedTracks, isEmpty);
          } finally {
            await handoff.revoke();
            await handoff.decoder.dispose();
          }
          return;
        }
        if (manual) {
          player.browseRuntime = runtime;
          final selection =
              audio.prepareMusicSelection(target, Duration.zero, () => true);
          if (buffering) {
            await promotionBuffered.future.timeout(const Duration(seconds: 2));
            await Future<void>.delayed(Duration.zero);
            expectOriginalPlaying(loaded(current.videoId).single);
            expect(paused.loads, [target.videoId]);
            expect(paused.playedTracks, isEmpty);
            await paused.report(ProcessingStateMessage.ready, Duration.zero);
          }
          expect(await selection, isTrue);
          expect(paused.playedTracks, isEmpty);
          expect(loaded(current.videoId).single.playing, isTrue);
          final command = MediaCommand(MediaCommandType.switchVideo,
              value: SwitchVideoValue(video: target, startAt: Duration.zero));
          player.committedCommand = command;
          player.isCommittingMusicSelection = true;
          try {
            player.select(target);
            audio.handleCommand(command);
          } finally {
            player.isCommittingMusicSelection = false;
            player.committedCommand = null;
          }
        } else {
          owner.select(target);
          if (buffering) {
            await promotionBuffered.future.timeout(const Duration(seconds: 2));
            await Future<void>.delayed(Duration.zero);
            expect(paused.playedTracks, isEmpty);
            expect(owner.events.any((event) => event.state == MediaState.ready),
                isFalse);
            if (!expired) {
              await paused.report(ProcessingStateMessage.ready, Duration.zero);
            }
          }
        }
        await _until(() => paused.playedTracks.isNotEmpty,
            'Foreground playback uses the prepared native decoder');
        expect(paused.loads, [target.videoId, if (expired) target.videoId]);
        expect(paused.loadedUris, [signedUrl, if (expired) signedUrl]);
        expect(loaded(target.videoId), [paused]);
        expect(calls.where((method) => method.endsWith('PausedPlayback')),
            ['beginPausedPlayback', 'promotePausedPlayback']);
        release?.call();
      } finally {
        await runtime.close();
        await owner.close();
        messenger.setMockMethodCallHandler(proxy, null);
      }
    });
  }

  test('sleep fade cancellation restores gain and a new timer can stop',
      () async {
    final decoder = loaded('current').single;
    final commands =
        player.stream.map((state) => state.mediaCommand).distinct();
    final subscription = commands.listen((command) {
      if (command?.type == MediaCommandType.pause) {
        audio.handleCommand(command!);
      }
    });

    try {
      player.sleep(
          const SleepTimer(duration: Duration(seconds: 2), stopVideo: false),
          fadeOut: true);
      await _until(
          () => decoder.volume <= .5, 'The first fade reaches halfway');
      expect(decoder.volume, closeTo(.5, .11));
      expect(decoder.playing, isTrue);

      player.cancelSleep();
      await _until(() => decoder.volume == 1, 'Cancellation restores gain');
      expect(decoder.playing, isTrue);

      player.sleep(
          const SleepTimer(duration: Duration(seconds: 4), stopVideo: false),
          fadeOut: true);
      await _until(() => decoder.volume <= .5, 'The new fade reaches halfway');
      expect(decoder.volume, closeTo(.5, .11));
      expect(decoder.playing, isTrue);
      expect(player.state.hasTimer, isTrue);

      await _until(() => decoder.pauseVolumes.isNotEmpty && decoder.volume == 1,
          'The decoder pauses before its volume is restored');
      expect(decoder.pauseVolumes, [0]);
      expect(decoder.playing, isFalse);
      expect(player.state.hasTimer, isFalse);
    } finally {
      player.cancelSleep();
      await subscription.cancel();
    }
  });

  test('finish-song sleep fade starts at the end of the song at expiry',
      () async {
    final decoder = loaded('current').single;
    player.sleep(
        const SleepTimer(duration: Duration(seconds: 1), stopVideo: false),
        finishSong: true,
        fadeOut: true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(decoder.volume, 1);
    expect(player.state.hasTimer, isTrue);

    await _until(() => (player.sleepRemaining?.inSeconds ?? 0) > 60,
        'The deadline hands off to the current song');
    expect(decoder.playing, isTrue);
    await decoder.report(
        ProcessingStateMessage.ready, const Duration(seconds: 90));
    await _until(() => (decoder.volume - .5).abs() < .04,
        'The finish-song fade uses the remaining playback time');

    player.cancelSleep();
    await _until(() => decoder.volume == 1, 'Cancellation restores gain');
  });

  test('track-count sleep fades only on the final track', () async {
    final decoder = loaded('current').single;
    player.sleepAfterTracks(2, fadeOut: true);
    await decoder.report(
        ProcessingStateMessage.ready, const Duration(seconds: 90));
    await _until(() => audio.state.audioPosition >= const Duration(seconds: 90),
        'The decoder reached the fade window on a nonfinal track');
    expect(decoder.volume, 1);

    // The queue test double records decoder events without applying progress.
    await player.onProgress(audio.state.audioPosition);
    player.sleepAfterTracks(1, fadeOut: true);
    await decoder.report(
        ProcessingStateMessage.ready, const Duration(seconds: 105));
    await _until(() => (decoder.volume - .5).abs() < .04,
        'The last track fades from the position where the timer was armed');

    player.cancelSleep();
    await _until(() => decoder.volume == 1, 'Cancelling restores decoder gain');
    expect(decoder.playing, isTrue);
  });

  MediaCommand switchCommand(Video song, Duration startAt) =>
      MediaCommand(MediaCommandType.switchVideo,
          value: SwitchVideoValue(video: song, startAt: startAt));

  void commitManual(Video song, {Duration startAt = Duration.zero}) {
    final command = switchCommand(song, startAt);
    player.committedCommand = command;
    player.isCommittingMusicSelection = true;
    try {
      player.select(song);
      audio.handleCommand(command);
    } finally {
      player.isCommittingMusicSelection = false;
      player.committedCommand = null;
    }
  }

  for (final (scenario, gap, movement, accepts) in [
    ('400ms', 400, 400, true),
    ('700ms', 700, 700, true),
    ('missed reply', 340, 276, true),
    ('missed reply before long gap', 2100, 1800, false),
    ('position jump', 600, 4000, false),
    ('stale time', 2100, 2100, false),
    ('unchanged position', 500, 0, false),
    ('seek pending', 500, 500, false),
    ('silent or stopped decoder', 500, 500, false),
    ('source changed', 500, 500, false),
    ('configured ramp', 500, 500, false),
  ]) {
    test('manual handoff with sparse native progress: $scenario', () async {
      if (scenario == 'configured ramp') {
        await settings.setManualReadyCrossfadeSeconds(1);
      }
      final outgoing = loaded('current').single;
      player.publish([next]);
      await _until(() => player.isMusicStandbyBuffered!(next), 'Standby ready');
      final incoming = loaded('next').single;
      final beforePauses = incoming.pauses;
      final missing = scenario.startsWith('missed reply');
      var samples = 0;
      incoming.progressOverride = () {
        if (!incoming.playing) return {};
        final second = samples++ > 0;
        if (missing && samples == 2) return null;
        return {
          'sampledAtMillis': 1000 + (second ? gap : 0),
          'positionMillis': second ? movement : 0,
          'seekPending': second && scenario == 'seek pending',
          'isPlaying':
              incoming.playing && scenario != 'silent or stopped decoder',
          'sourceRevision': second && scenario == 'source changed' ? 2 : 1,
        };
      };
      player.captureManualMusicReadiness!();
      bool? admitted;
      final pending = audio
          .prepareMusicSelection(next, Duration.zero, () => true)
          .then((value) => admitted = value);
      try {
        // Only two valid reports can prove movement. All later replies
        // repeat the second value and cannot rescue a rejected pair.
        await _until(() => admitted != null || samples >= (missing ? 4 : 3),
            'Pair evaluated');
        expect(admitted == true, accepts);
        expect(incoming.seeks, isEmpty);
        if (accepts) {
          expect(incoming.playVolumes, [1.0]);
          expect(incoming.pauses, beforePauses);
          expect(outgoing.volume, 0);
        }
      } finally {
        audio.cancelMusicSelection();
        await pending;
      }
    });
  }

  for (final scenario in [
    'one missing',
    'one timeout',
    'both missing',
    'error',
    'still playing',
    'revision changed during silent retry',
    'seek pending',
    'revision changed',
    'cancelled',
    'superseded'
  ]) {
    test('manual Off paused cutoff: $scenario', () async {
      final outgoing = loaded('current').single;
      player.publish([next]);
      await _until(() => player.isMusicStandbyBuffered!(next), 'Standby ready');
      final incoming = loaded('next').single..fixedNativePositionMs = 37;
      var pausedReads = 0;
      final lateReply = Completer<Map<String, Object?>?>();
      incoming.progressOverride = () {
        if (incoming.playing) {
          return scenario == 'revision changed during silent retry' &&
                  pausedReads > 0
              ? {'sourceRevision': incoming.loads.length + 1}
              : {};
        }
        pausedReads++;
        if (pausedReads == 1) {
          if (scenario == 'one timeout') return lateReply.future;
          if (scenario == 'revision changed during silent retry') {
            return {'positionMillis': 37};
          }
          if (scenario == 'still playing') return {'isPlaying': true};
          if (scenario == 'error') return {'hasError': true};
          if (scenario == 'seek pending') return {'seekPending': true};
          return null;
        }
        if (scenario == 'cancelled' || scenario == 'superseded') {
          return lateReply.future;
        }
        if (scenario == 'both missing') return null;
        if (scenario == 'revision changed') {
          return {'sourceRevision': incoming.loads.length + 1};
        }
        incoming.fixedNativePositionMs = null;
        return {'positionMillis': 37};
      };
      player.captureManualMusicReadiness!();
      final budget = MusicStartupBudget(deadline: const Duration(seconds: 6));
      bool? admitted;
      final result = budget
          .run(() =>
              audio.prepareMusicSelection(next, Duration.zero, () => true))
          .then((value) => admitted = value, onError: (Object error) {
        if (error is! ManualMusicSourceFailure) throw error;
        return admitted = false;
      });
      try {
        if (scenario == 'cancelled' || scenario == 'superseded') {
          await _until(
              () => pausedReads == 2 || admitted != null, 'Paused re-read');
          expect(pausedReads, 2);
          expect(outgoing.volume, 1);
          if (scenario == 'cancelled') {
            audio.cancelMusicSelection();
          } else {
            player.captureManualMusicReadiness!();
            final replacement = audio.prepareMusicSelection(
                previous, Duration.zero, () => true);
            expect(await replacement, isTrue);
          }
          lateReply.complete({'positionMillis': 0});
        }
        final accepts = scenario == 'one missing' || scenario == 'one timeout';
        expect(await result, accepts);
        expect(
            pausedReads,
            const {
              'error',
              'seek pending',
              'still playing',
              'revision changed during silent retry'
            }.contains(scenario)
                ? 1
                : 2);
        if (accepts) {
          commitManual(next);
          await _until(
              () => outgoing.disposed && incoming.playing, 'Incoming promoted');
          expect(incoming.playPositions.last, const Duration(milliseconds: 37));
        } else {
          expect(incoming.seeks, isEmpty);
          if (scenario != 'superseded') expectOriginalPlaying(outgoing);
        }
      } finally {
        if (!lateReply.isCompleted) lateReply.complete({'positionMillis': 0});
        audio.cancelMusicSelection();
        await result;
      }
    });
  }

  for (final recover in [false, true]) {
    test(
        'manual Off cuts immediately and restores old audio on a frozen READY, recover=$recover',
        () async {
      final outgoing = loaded('current').single;
      player.publish([next]);
      await _until(
          () => player.isMusicStandbyBuffered!(next), 'Incoming is prepared');
      final incoming = loaded('next').single..fixedNativePositionMs = 17;
      player.captureManualMusicReadiness!();
      final budget =
          MusicStartupBudget(deadline: const Duration(milliseconds: 3200));
      final pending = budget.run(
          () => audio.prepareMusicSelection(next, Duration.zero, () => true));
      // Attach the expectation before the intentionally short attempt deadline.
      final result = recover
          ? pending
          : pending.then((_) => false,
              onError: (Object e) => e is ManualMusicSourceFailure);
      await _until(
          () =>
              incoming.playing && incoming.volume == 1 && outgoing.volume == 0,
          'Immediate cut has no gain ramp');
      await _until(
          () =>
              outgoing.volume == 1 && incoming.volume == 0 && incoming.playing,
          'Still-frozen incoming warms silently with outgoing restored');
      expectOriginalPlaying(outgoing);
      if (recover) {
        incoming.fixedNativePositionMs = null;
        expect(await result, isTrue);
        commitManual(next);
        await _until(
            () => outgoing.disposed && incoming.playing && incoming.volume == 1,
            'Only verified incoming remains after cut');
        expect(incoming.playPositions.last, const Duration(milliseconds: 17));
        expect(incoming.loads, ['next']);
      } else {
        expect(await result, isTrue);
        expectOriginalPlaying(outgoing);
        await _until(() => incoming.disposed, 'Unproven decoder released');
        expect(audio.state.error, isNull);
      }
    });
  }

  test(
      'superseding an Off cut restores old audio and discards late confirmation',
      () async {
    final outgoing = loaded('current').single;
    player.publish([next]);
    await _until(
        () => player.isMusicStandbyBuffered!(next), 'Incoming is prepared');
    final incoming = loaded('next').single..fixedNativePositionMs = 0;
    player.captureManualMusicReadiness!();
    final pending =
        audio.prepareMusicSelection(next, Duration.zero, () => true);
    await _until(() => incoming.playing && outgoing.volume == 0, 'Cut started');
    audio.cancelMusicSelection();
    expect(await pending, isFalse);
    await _until(() => incoming.disposed && outgoing.volume == 1,
        'Cancelled cut decoder released and old gain restored');
    expectOriginalPlaying(outgoing);
  });

  for (final readyAtTap in [true, false]) {
    test('manual crossfade uses the decoder readiness at the tap ($readyAtTap)',
        () async {
      await settings.setManualReadyCrossfadeSeconds(readyAtTap ? 1 : 0);
      await settings.setManualLoadingCrossfadeSeconds(readyAtTap ? 0 : 1);
      final outgoing = loaded('current').single;
      if (!readyAtTap) {
        heldTrack = 'next';
        loadGate = Completer<void>();
      }
      player.publish([next]);
      await _until(
          () => loaded('next').isNotEmpty, 'Adjacent native load started');
      if (readyAtTap) {
        await _until(() => player.isMusicStandbyBuffered!(next),
            'Native decoder is ready before tap');
      }
      player.captureManualMusicReadiness!();
      if (!readyAtTap) {
        // A real decoder may finish preloading while row metadata resolves.
        // Its state at the later preparation call does not change tap policy.
        expect(outgoing.volume, 1);
        loadGate!.complete();
        await _until(() => player.isMusicStandbyBuffered!(next),
            'Standby became ready after tap');
      }
      final incoming = loaded('next').single;
      expect(await audio.prepareMusicSelection(next, Duration.zero, () => true),
          isTrue);
      commitManual(next);
      await _until(
          () =>
              outgoing.volume < 1 && incoming.volume > 0 && !outgoing.disposed,
          'Both songs overlap');
      expect(outgoing.volume + incoming.volume, closeTo(1, .015));
      expect(incoming.playPositions, [Duration.zero]);
      expect(incoming.playVolumes, [0]);
      expect(incoming.seeks, isEmpty);
      expect(incoming.loads, ['next']);
      await _until(() => outgoing.disposed && incoming.volume == 1,
          'Old decoder retires at end of ramp');
      expect(incoming.playing, isTrue);
      expect(audio.state.video?.queueEntryId, next.queueEntryId);
    });
  }

  for (final reused in [false, true]) {
    test(
        'a stale Music route cannot start a manual ${reused ? 'cut' : 'crossfade'}',
        () async {
      await settings.setManualLoadingCrossfadeSeconds(reused ? 0 : 1);
      await settings.setRememberPlayBackSpeed(true);
      await settings.setLastSpeed(1.25, music: true);
      final server = await db.getCurrentlySelectedServer();
      final digest = 'a' * 64;
      final selected = next.copyWith(
          isListed: true,
          playbackConnection: BackendPlayback(server),
          playbackSourceId: reused
              ? ReusedMusicAudio(
                  CachedMusicPlayback(cachedMusicOwner(server)!, digest),
                  cachedMusicPreference(server, MusicStreamingQuality.auto))
              : PreparedMusicSource());
      final media = reused ? digest : next.videoId;
      heldTrack = media;
      final load = loadGate = Completer<void>();
      final tune = Completer<void>();
      player.captureManualMusicReadiness!();
      try {
        final prepared =
            audio.prepareMusicSelection(selected, Duration.zero, () => true);
        await _until(
            () => loaded(media).isNotEmpty, 'Selection reached native load');
        final incoming = loaded(media).single..speedSetGate = tune;
        load.complete();
        await _until(() => incoming.speedSetCalls > 0,
            'Ready selection is waiting for native tuning before play');
        final volumeChangesBeforeRevocation = incoming.volumes.length;
        await db.upsertServer(server.copyWith(authToken: 'changed-test-token'));
        tune.complete();
        expect(await prepared, isFalse);
        await _until(() => incoming.disposed, 'Stale decoder is released');
        expect(incoming.playedTracks, isEmpty);
        expect(incoming.volumes.skip(volumeChangesBeforeRevocation),
            everyElement(0.0));
        expect(player.state.currentQueueId, current.queueEntryId);
      } finally {
        if (!load.isCompleted) load.complete();
        if (!tune.isCompleted) tune.complete();
      }
    });
  }

  test('unready selection stays silent through loading and a superseding tap',
      () async {
    await settings.setManualLoadingCrossfadeSeconds(3);
    final outgoing = loaded('current').single;
    heldTrack = 'next';
    loadGate = Completer<void>();
    player.captureManualMusicReadiness!();
    final first = audio.prepareMusicSelection(next, Duration.zero, () => true);
    await _until(
        () => loaded('next').isNotEmpty, 'Selected decoder is loading');
    final superseded = loaded('next').single;
    expect(superseded.playing, isFalse);
    expect(outgoing.volume, 1);
    expectOriginalPlaying(outgoing);
    player.captureManualMusicReadiness!();
    final second =
        audio.prepareMusicSelection(previous, Duration.zero, () => true);
    loadGate!.complete();
    expect(await first, isFalse);
    expect(await second, isTrue);
    commitManual(previous);
    final winner = loaded('previous').single;
    await _until(
        () => superseded.disposed && winner.volume > 0 && outgoing.volume < 1,
        'Latest tap alone overlaps');
    expect(superseded.playedTracks, isEmpty);
    await settings.setMusicPlaybackVolume(.5);
    await _until(() => (winner.volume + outgoing.volume - .5).abs() <= .01,
        'Music volume scales both streams');
    audio.pause();
    await _until(() => outgoing.disposed && !winner.playing,
        'Pause retires the tail and pauses the selection');
    expect(winner.volume, .5);
    expect(winner.playPositions, [Duration.zero]);
  });

  test(
      'manual ready without native advancement keeps the current song at full gain',
      () async {
    await settings.setManualReadyCrossfadeSeconds(1);
    final outgoing = loaded('current').single;
    player.publish([next]);
    await _until(
        () => player.isMusicStandbyBuffered!(next), 'Next decoder ready');
    final frozen = loaded('next').single..advanceNativePosition = false;
    player.captureManualMusicReadiness!();
    final attempt =
        MusicStartupBudget(deadline: const Duration(milliseconds: 650));
    final pending = attempt.run(
        () => audio.prepareMusicSelection(next, Duration.zero, () => true));
    await expectLater(pending, throwsA(isA<ManualMusicSourceFailure>()));
    expect(outgoing.volume, 1);
    expectOriginalPlaying(outgoing);
    await _until(() => frozen.disposed, 'Failed ready decoder released');
    expect(frozen.nativeProgressReads, greaterThan(1));
    expect(audio.state.error, isNull);
  });

  test('a long wait for native advancement does not shorten the manual fade',
      () async {
    await settings.setManualReadyCrossfadeSeconds(1);
    final outgoing = loaded('current').single;
    player.publish([next]);
    await _until(() => player.isMusicStandbyBuffered!(next), 'Standby loaded');
    final incoming = loaded('next').single..fixedNativePositionMs = 0;
    player.captureManualMusicReadiness!();
    final selection =
        audio.prepareMusicSelection(next, Duration.zero, () => true);
    await _until(() => incoming.nativeProgressReads > 1,
        'Waiting for a genuine advance');
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    expect(outgoing.volume, 1);
    expect(incoming.volume, lessThan(.02));
    incoming.fixedNativePositionMs = null;
    expect(await selection, isTrue);
    commitManual(next);
    await _until(() => outgoing.volume < .95, 'Music begins to overlap');
    expect(outgoing.volume, greaterThan(.65));
    expect(incoming.volume, lessThan(.35));
    // Stop only the native media clock. Dart still observes READY and Play.
    incoming.fixedNativePositionMs = incoming.lastNativePositionMs;
    await Future<void>.delayed(const Duration(milliseconds: 350));
    final held = outgoing.volume;
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(outgoing.volume, closeTo(held, .01));
    expect(outgoing.disposed, isFalse);
    expect(outgoing.playing, isTrue);
    incoming.fixedNativePositionMs = null;
    await _until(
        () => outgoing.disposed, 'Resumed native progress completes the fade');
    expect(incoming.playPositions, [Duration.zero]);
  });

  test(
      'rapid confirmed selections release the previous tail without replaying a start',
      () async {
    await settings.setManualLoadingCrossfadeSeconds(6);
    _Decoder foreground = loaded('current').single;
    for (final id in ['tap1', 'tap2', 'tap3', 'tap4']) {
      final selection = _song(id);
      player.captureManualMusicReadiness!();
      expect(
          await audio.prepareMusicSelection(
              selection, Duration.zero, () => true),
          isTrue);
      commitManual(selection);
      final picked = loaded(id).single;
      await _until(() => picked.volume > .02, 'Picked song is audible');
      expect(picked.playPositions, [Duration.zero]);
      expect(picked.seeks, isEmpty);
      expect(foreground.playing, isTrue);
      expect(decoders.where((decoder) => decoder.playing && !decoder.disposed),
          hasLength(2));
      foreground = picked;
    }
    audio.seek(const Duration(seconds: 8));
    await _until(() => decoders.where((d) => !d.disposed).length == 1,
        'Seek retires all tails');
    expect(foreground.volume, 1);
    expect(foreground.seeks.last, const Duration(seconds: 8));
  });

  test(
      'a queued stale switch to the same song and offset cannot consume the committed decoder',
      () async {
    final old = loaded('current').single;
    const at = Duration(seconds: 15);
    final stale = switchCommand(next, at);
    expect(await audio.prepareMusicSelection(next, at, () => true), isTrue);
    final reserved = loaded('next').single;
    final beforePauses = reserved.pauses;
    final beforeSeeks = List.of(reserved.seeks);

    final committed = switchCommand(next, at);
    player.select(next);
    player.isCommittingMusicSelection = true;
    player.committedCommand = committed;
    try {
      audio.handleCommand(stale);
      await Future<void>.delayed(Duration.zero);
      expect(audio.state.video?.queueEntryId, current.queueEntryId);
      expect(old.disposed, isFalse);
      expect(old.playing, isTrue);
      expect(old.loads, [current.videoId]);
      expect(old.playedTracks, [current.videoId]);
      expect(old.pauses, 0);
      expect(old.seeks, isEmpty);
      expect(reserved.loads, [next.videoId]);
      expect(reserved.playedTracks, isEmpty);
      expect(reserved.pauses, beforePauses);
      expect(reserved.seeks, beforeSeeks);
      expect(decoders, hasLength(2));
      audio.handleCommand(committed);
    } finally {
      player.isCommittingMusicSelection = false;
      player.committedCommand = null;
    }
    await _until(() => reserved.playedTracks.isNotEmpty,
        'The exact switch command promotes the reserved decoder');
    expect(old.disposed, isTrue);
    expect(reserved.loads, [next.videoId]);
    expect(reserved.playedTracks, [next.videoId]);
    expect(audio.audioPlayer!.position, greaterThanOrEqualTo(at));
  });

  test('a failed remote decoder returns its source for manual Music recovery',
      () async {
    decoderRejectedTrack = next.videoId;
    final original = loaded('current').single;
    await expectLater(
        audio.prepareMusicSelection(next, Duration.zero, () => true),
        throwsA(isA<ManualMusicSourceFailure>()
            .having((failure) => failure.failedRemoteSource?.route.server.url,
                'attempted remote source', _server.url)
            .having(
                (failure) =>
                    (failure.cause as PlayerException).androidMediaFailure,
                'native classification',
                AndroidMediaFailure.decoder)));
    expect(loaded(next.videoId).single.playedTracks, isEmpty);
    expectOriginalPlaying(original);
  });

  test(
      'manual selection keeps the current decoder audible until a prepared alternate source is committed',
      () async {
    final original = loaded('current').single;
    const at = Duration(seconds: 23);
    final selected = next.copyWith(adaptiveFormats: [
      ...next.adaptiveFormats!,
      AdaptiveFormat(null, '64000', null, '${_server.url}/alternate', '139',
          'audio/mp4', '100', '1', 'RECTANGULAR', 'mp4', 'mp4a', null, null),
    ]);
    retryableTracks.add(next.videoId);
    heldTrack = 'alternate';
    loadGate = Completer<void>();
    final prepared = audio.prepareMusicSelection(selected, at, () => true);
    await _until(() => loaded('alternate').isNotEmpty,
        'Manual preparation reaches the second format after the first fails');
    final staged = loaded('alternate').single;
    expect(staged, isNot(same(original)));
    expectOriginalPlaying(original);
    expect(staged.playedTracks, isEmpty);
    await original.report(
        ProcessingStateMessage.ready, const Duration(seconds: 32));
    await _until(
        () => audio.audioPlayer!.position >= const Duration(seconds: 32),
        'The original song advances during the alternate source load');
    loadGate!.complete();
    expect(await prepared, isTrue);
    expectOriginalPlaying(original);
    expect(staged.playedTracks, isEmpty);
    expect([...staged.loadPositions, ...staged.seeks], contains(at));
    final previousLoads =
        decoders.fold<int>(0, (total, d) => total + d.loads.length);
    commitManual(selected, startAt: at);
    await _until(() => staged.playedTracks.contains('alternate'),
        'Commit plays the prepared alternate rendition');
    expect(decoders.fold<int>(0, (total, d) => total + d.loads.length),
        previousLoads);
    expect(staged.playedTracks, ['alternate']);
    expect(original.disposed, isTrue);
    expect(audio.audioPlayer!.position, greaterThanOrEqualTo(at));
    expect(audio.state.error, isNull);
  });

  for (final cancel in [false, true]) {
    test(
        'a ${cancel ? 'cancelled' : 'failed'} manual load leaves the audible song untouched',
        () async {
      final original = loaded('current').single;
      heldTrack = next.videoId;
      loadGate = Completer<void>();
      if (!cancel) failingTrack = next.videoId;
      var currentRequest = true;
      final prepared = audio.prepareMusicSelection(
          next, Duration.zero, () => currentRequest);
      await _until(
          () => loaded('next').isNotEmpty, 'A separate source is loading');
      final staged = loaded('next').single;
      expectOriginalPlaying(original);
      if (cancel) {
        currentRequest = false;
        audio.cancelMusicSelection();
        await _until(() => staged.disposed,
            'Cancel releases the still-loading candidate');
      }
      loadGate!.complete();
      expect(await prepared, isFalse);
      await _until(() => staged.disposed, 'Rejected candidate was released');
      expect(staged.playedTracks, isEmpty);
      expectOriginalPlaying(original);
      expect(player.events.where((e) => e.state == MediaState.error), isEmpty);
      expect(audio.state.error, isNull);
    });
  }

  for (final borrowed in [false, true]) {
    test('manual zero-byte stall keeps outgoing audio, standby=$borrowed',
        () async {
      final original = loaded('current').single;
      final selected = next.copyWith(adaptiveFormats: [
        ...next.adaptiveFormats!,
        AdaptiveFormat(null, '64000', null, '${_server.url}/recovered', '139',
            'audio/mp4', '100', '1', 'RECTANGULAR', 'mp4', 'mp4a', null, null),
      ]);
      heldTrack = next.videoId;
      final held = loadGate = Completer<void>();
      initialOpeningProgress = {'idleMillis': 1, 'zeroByteMillis': 12000};
      audio
        ..idleLimit = const Duration(milliseconds: 35)
        ..zeroByteLimit = const Duration(milliseconds: 10);
      final budget = MusicStartupBudget();
      try {
        if (borrowed) {
          player.publish([selected]);
          await _until(() => loaded('next').isNotEmpty, 'Standby is loading');
          await Future<void>.delayed(const Duration(milliseconds: 60));
          expect(loaded('next').single.idleReads, 0);
        }
        expectOriginalPlaying(original);
        final ready = await budget
            .run(() => audio.prepareMusicSelection(
                selected, Duration.zero, () => true))
            .timeout(const Duration(seconds: 4));
        expect(ready, isTrue);
        expect(budget.retriedStalledOpening, isTrue);
        final retired = loaded('next').single;
        expect(retired.idleReads, 1);
        expect(retired.disposed, isTrue);
        expect(retired.playedTracks, isEmpty);
        expectOriginalPlaying(original);
        commitManual(selected);
        await _until(() => loaded('recovered').single.playing,
            'The replacement format starts');
      } finally {
        held.complete();
      }
    });
  }

  test(
      'a blocked manual selection tries remaining formats without rotating the playing song',
      () async {
    final original = loaded('current').single;
    final selected = next.copyWith(adaptiveFormats: [
      ...next.adaptiveFormats!,
      AdaptiveFormat(null, '64000', null, '${_server.url}/last', '139',
          'audio/mp4', '100', '1', 'RECTANGULAR', 'mp4', 'mp4a', null, null),
    ]);
    blockedTracks.addAll(['next', 'last']);
    final failures = <ManualMusicSourceFailure>[];
    expect(
        await audio.prepareMusicSelection(selected, Duration.zero, () => true,
            onSourceFailure: failures.add),
        isFalse);
    expect(failures.single.reason, PlaybackFailureReason.separateMediaHost);
    expect(loaded('last'), hasLength(1));
    expectOriginalPlaying(original);
    expect(player.events.where((event) => event.state == MediaState.error),
        isEmpty);
  });

  test('a blocked manual source cannot open a fallback with stale credentials',
      () async {
    final original = loaded('current').single;
    final selected = next.copyWith(adaptiveFormats: [
      ...next.adaptiveFormats!,
      AdaptiveFormat(null, '64000', null, '${_server.url}/last', '139',
          'audio/mp4', '100', '1', 'RECTANGULAR', 'mp4', 'mp4a', null, null),
    ]);
    blockedTracks.add('next');
    heldTrack = 'next';
    final held = loadGate = Completer<void>();
    try {
      final pending =
          audio.prepareMusicSelection(selected, Duration.zero, () => true);
      await _until(() => loaded('next').isNotEmpty, 'First source is loading');
      await db.upsertServer((await db.getCurrentlySelectedServer())
          .copyWith(authToken: 'changed-test-token'));
      held.complete();
      expect(await pending, isFalse);
      expect(loaded('last'), isEmpty);
      expectOriginalPlaying(original);
    } finally {
      if (!held.isCompleted) held.complete();
    }
  });

  test(
      'exhausting retryable native sources releases the manual slot and reports the final cause',
      () async {
    final original = loaded('current').single;
    final selected = next.copyWith(adaptiveFormats: [
      ...next.adaptiveFormats!,
      AdaptiveFormat(null, '64000', null, '${_server.url}/last', '139',
          'audio/mp4', '100', '1', 'RECTANGULAR', 'mp4', 'mp4a', null, null),
    ]);
    retryableTracks.addAll(['next', 'last']);
    heldTrack = 'last';
    loadGate = Completer<void>();
    final pending =
        audio.prepareMusicSelection(selected, Duration.zero, () => true);
    final checkedFailure = expectLater(
        pending,
        throwsA(isA<ManualMusicSourceFailure>().having(
            (e) => e.cause,
            'cause',
            isA<PlayerException>()
                .having((e) => e.backendRetryable, 'retryable', isTrue)
                .having((e) => e.message, 'last failed rendition',
                    contains('last')))));
    await _until(
        () => loaded('last').isNotEmpty, 'All admitted formats were attempted');
    expectOriginalPlaying(original);
    final failedDecoder = loaded('last').single;
    loadGate!.complete();
    await checkedFailure;
    expectOriginalPlaying(original);
    expect(failedDecoder.playedTracks, isEmpty);
    expect(player.events.where((e) => e.state == MediaState.error), isEmpty);

    // The same occurrence can be prepared again immediately with fresh media.
    retryableTracks.clear();
    expect(
        await audio.prepareMusicSelection(selected, Duration.zero, () => true),
        isTrue);
    commitManual(selected);
    await _until(
        () => loaded('next')
            .any((d) => d != failedDecoder && d.playedTracks.contains('next')),
        'A fresh decoder owns the retried selection');
    expect(failedDecoder.disposed, isTrue);
  });

  test(
      'a later manual tap wins even if the first decoder finishes loading last',
      () async {
    final original = loaded('current').single;
    heldTrack = next.videoId;
    loadGate = Completer<void>();
    var target = next;
    final first = audio.prepareMusicSelection(
        next, Duration.zero, () => identical(target, next));
    await _until(
        () => loaded('next').isNotEmpty, 'The first selection is in flight');
    final stale = loaded('next').single;
    target = previous;
    const start = Duration(seconds: 8);
    final second = audio.prepareMusicSelection(
        previous, start, () => identical(target, previous));
    expect(await second.timeout(const Duration(seconds: 4)), isTrue);
    final winner = loaded('previous').single;
    expectOriginalPlaying(original);
    commitManual(previous, startAt: start);
    await _until(() => winner.playedTracks.contains('previous'),
        'Latest selection starts without waiting for the earlier load');
    loadGate!.complete();
    expect(await first, isFalse);
    expect(stale.playedTracks, isEmpty);
    expect(stale.disposed, isTrue);
    expect(winner.loads, ['previous']);
    expect(winner.playedTracks, ['previous']);
    expect(audio.state.video?.queueEntryId, previous.queueEntryId);
  });

  test(
      'a manually prepared song survives the previous queue automatically advancing',
      () async {
    final selected = _song('manual');
    final first = loaded('current').single;
    heldTrack = selected.videoId;
    loadGate = Completer<void>();
    final pending =
        audio.prepareMusicSelection(selected, Duration.zero, () => true);
    await _until(() => loaded('manual').isNotEmpty,
        'Manual candidate is preparing independently');
    final staged = loaded('manual').single;
    await first.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((event) => event.state == MediaState.completed),
        'The old queue can complete normally');
    player.automaticTarget = next.queueEntryId;
    player.select(next);
    audio.switchVideo(next);
    await _until(
        () => loaded('next').any((d) => d.playedTracks.contains('next')),
        'The old queue advances before the manual candidate is ready');
    expect(staged.playedTracks, isEmpty);

    loadGate!.complete();
    expect(await pending, isTrue);
    player.automaticTarget = null;
    commitManual(selected);
    await _until(() => staged.playedTracks.contains('manual'),
        'Only the explicit manual commit promotes the candidate');
    expect(staged.loads, ['manual']);
    expect(staged.playedTracks, ['manual']);
    expect(audio.state.video?.queueEntryId, selected.queueEntryId);
  });

  test(
      'automatic advancement to the same occurrence leaves the ready manual decoder reserved',
      () async {
    final outgoing = loaded('current').single;
    expect(await audio.prepareMusicSelection(next, Duration.zero, () => true),
        isTrue);
    final reserved = loaded('next').single;
    expectOriginalPlaying(outgoing);
    player.automaticMusicSuccessor = next;
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(() => player.isAutomaticMusicHandoffTo(next.queueEntryId!),
        'The natural queue boundary selected the same occurrence');
    player.select(next);
    audio.switchVideo(next, startAt: Duration.zero);
    await _until(
        () => loaded('next').any((d) => d.playedTracks.contains('next')),
        'Natural handoff reached a playing decoder');
    expect(reserved.playedTracks, isEmpty);
    expect(reserved.disposed, isFalse);
    final automatic = loaded('next').singleWhere((d) => d != reserved);
    expect(automatic.playedTracks.last, 'next');

    commitManual(next);
    await _until(() => reserved.playedTracks.contains('next'),
        'Only the matching manual commit consumed the reservation');
    expect(reserved.loads, ['next']);
    expect(reserved.playedTracks, ['next']);
    expect(automatic.disposed, isTrue);
  });

  Future<(_Decoder, _Decoder)> overlap() async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.crossfade);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
    await _until(
        () => incoming.playing && outgoing.volume < 1 && incoming.volume > 0,
        'Both decoders are audible before the outgoing song completes');
    return (outgoing, incoming);
  }

  test(
      'manual fade takes over an already audible automatic mix at its actual levels',
      () async {
    await settings.setManualLoadingCrossfadeSeconds(1);
    final (old, automatic) =
        await prepareTransition(SongTransitionMode.crossfade, seconds: 8);
    await old.report(
        ProcessingStateMessage.ready, const Duration(seconds: 114));
    await _until(() => automatic.volume > .40 && old.volume < .60,
        'Automatic successor is already audible');
    final oldGain = old.volume;
    final before = old.volumes.length;
    final previousVolumeEvents = automatic.volumes.length;
    player.captureManualMusicReadiness!();
    expect(
        await audio.prepareMusicSelection(previous, Duration.zero, () => true),
        isTrue);
    commitManual(previous);
    await _until(() => old.disposed && !automatic.playing,
        'Selected track finishes taking over');
    final retiredTail = automatic.volumes.skip(previousVolumeEvents);
    expect(retiredTail.any((level) => level > 0 && level < .38), isTrue);
    final restoredPrimary = old.volumes.skip(before);
    expect(
        restoredPrimary.any((level) => level > oldGain && level < .98), isTrue);
    expect(loaded('previous').single.playPositions, [Duration.zero]);
  });

  test('sleep fade scales both decoders in an active crossfade', () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(seconds: 117));
    await _until(
        () => incoming.playing && outgoing.volume < 1 && incoming.volume > 0,
        'Both decoders have audible transition gain');
    expect(outgoing.volume + incoming.volume, closeTo(1, .01));

    try {
      player.sleep(
          const SleepTimer(duration: Duration(seconds: 2), stopVideo: false),
          fadeOut: true);
      await _until(() => outgoing.volume + incoming.volume <= .51,
          'Both decoders reach halfway through the sleep fade');
      expect(outgoing.volume, greaterThan(0));
      expect(incoming.volume, greaterThan(0));
      expect(outgoing.volume + incoming.volume, closeTo(.5, .11));
    } finally {
      player.cancelSleep();
    }

    await _until(() => (outgoing.volume + incoming.volume - 1).abs() < .01,
        'Cancellation restores the transition gain');
  });

  for (final seconds in [0, 23]) {
    test(
        'cancelling a manual selection at ${seconds}s preserves the automatic successor crossfade',
        () async {
      await settings.setSongTransitionMode(SongTransitionMode.crossfade);
      await settings.setSongTransitionSeconds(1);
      player.automaticMusicSuccessor = next;
      player.publish([next, previous]);
      await _until(
          () => loaded('next').isNotEmpty && loaded('previous').isNotEmpty,
          'Both adjacent songs were prepared');
      final original = loaded('current').single;
      final nextNeighbor = loaded('next').single;
      final previousNeighbor = loaded('previous').single;

      expect(
          await audio.prepareMusicSelection(
              next, Duration(seconds: seconds), () => true),
          isTrue);
      audio.cancelMusicSelection();
      expectOriginalPlaying(original);
      // The queue did not change, so it won't publish its neighbors again.
      await original.report(
          ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
      await _until(
          () =>
              loaded('next')
                  .any((d) => d.playing && !d.disposed && d.volume > 0) &&
              original.volume < 1,
          'The automatic successor still overlaps the original song before EOF');
      final successor =
          loaded('next').singleWhere((d) => d.playing && !d.disposed);
      expect(successor, same(nextNeighbor));
      expect(nextNeighbor.loads, [next.videoId]);
      expect(successor.playPositions.single, Duration.zero);
      expect(player.state.currentQueueId, current.queueEntryId);
      expect(loaded('previous'), [previousNeighbor]);
      expect(previousNeighbor.disposed, isFalse);
      expect(previousNeighbor.playedTracks, isEmpty);
    });
  }

  test(
      'cancelling a zero-position selection returns its still-loading neighbor to the crossfade',
      () async {
    await settings.setSongTransitionMode(SongTransitionMode.crossfade);
    await settings.setSongTransitionSeconds(1);
    heldTrack = next.videoId;
    loadGate = Completer<void>();
    player.automaticMusicSuccessor = next;
    player.publish([next]);
    await _until(() => loaded('next').isNotEmpty,
        'The queue neighbor has begun its native load');
    final original = loaded('current').single;
    final loadingNeighbor = loaded('next').single;
    var currentRequest = true;
    final prepared =
        audio.prepareMusicSelection(next, Duration.zero, () => currentRequest);
    currentRequest = false;
    audio.cancelMusicSelection();
    expect(await prepared.timeout(const Duration(seconds: 4)), isFalse);
    expect(loadingNeighbor.disposed, isFalse);
    expect(loadingNeighbor.playedTracks, isEmpty);
    expectOriginalPlaying(original);

    loadGate!.complete();
    await original.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
    await _until(
        () =>
            loadingNeighbor.playing &&
            loadingNeighbor.volume > 0 &&
            original.volume < 1,
        'After loading, the original neighbor joins the crossfade');
    expect(loaded('next'), [loadingNeighbor]);
    expect(loadingNeighbor.loads, [next.videoId]);
    expect(loadingNeighbor.playPositions, [Duration.zero]);
    expect(player.state.currentQueueId, current.queueEntryId);
  });

  test(
      'cancelling after the queue changes does not restore an evicted automatic successor',
      () async {
    final (original, _) = await prepareTransition(SongTransitionMode.crossfade);
    expect(await audio.prepareMusicSelection(next, Duration.zero, () => true),
        isTrue);
    player.automaticMusicSuccessor = previous;
    player.publish([previous]);
    await _until(() => loaded('previous').isNotEmpty,
        'New queue successor reached the decoder');
    final loadsBeforeCancellation =
        loaded('next').expand((d) => d.loads).length;
    audio.cancelMusicSelection();
    await original.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
    await _until(
        () =>
            loaded('previous')
                .any((d) => d.playing && !d.disposed && d.volume > 0) &&
            original.volume < 1,
        'Only the successor from the updated queue crossfades');
    expect(loaded('next').every((d) => d.disposed && d.playedTracks.isEmpty),
        isTrue);
    expect(loaded('next').expand((d) => d.loads),
        hasLength(loadsBeforeCancellation));
  });

  void selectNext({required bool automatic, Duration? startAt}) {
    player.automaticTarget = automatic ? next.queueEntryId : null;
    player.automaticMusicSuccessor = null;
    player.select(next);
    audio.switchVideo(next, startAt: startAt);
  }

  for (final seekable in [false, true]) {
    test(
        'an Android Files item plays from its grant without saving a session, '
        'seekable=$seekable', () async {
      final uri = Uri.parse('content://files/document/temporary.mp3');
      final saved = player.savedSession;
      await player.playOpenedAudio((
        uri: uri,
        title: 'Temporary',
        indexedTrack: null,
        seekable: seekable
      ), isCurrent: () => true);

      final entry = player.state.offlineCurrentlyPlaying!;
      expect(entry.storageUri, uri.toString());
      expect(isOpenedAudioPlaybackId(entry.videoId), isTrue);
      audio.handleCommand(player.state.mediaCommand!);
      await _until(
          () => loaded('temporary.mp3')
              .any((decoder) => decoder.playedTracks.contains('temporary.mp3')),
          'The audio decoder plays the temporary content URI');
      expect(player.savedSession, saved);
      expect(LocalMusicLibrary.instance.trackById(entry.videoId), isNull);
      expect(player.canSeekCurrentMedia, seekable);
      final seeks = loaded('temporary.mp3').expand((decoder) => decoder.seeks);
      const target = Duration(seconds: 12);
      if (!seekable) {
        final position = player.state.position;
        player.seek(target);
        expect(player.state.position, position);
      }
      audio.seek(target);
      if (seekable) {
        await _until(() => seeks.contains(target),
            'The seekable Files item accepts a seek');
        final files = loaded('temporary.mp3');
        for (final decoder in files.where((d) => !d.disposed)) {
          await decoder.report(
              ProcessingStateMessage.completed, decoder.nativeDuration);
        }
        await _until(
            () =>
                audio.audioPlayer!.processingState == ProcessingState.completed,
            'The seekable Files item reaches EOF');
        final loads = files.expand((d) => d.loads).length;
        player.play();
        audio.handleCommand(player.state.mediaCommand!);
        await _until(() => seeks.last == Duration.zero,
            'Play rewinds the existing seekable decoder');
        expect(files.expand((d) => d.loads), hasLength(loads));
        expect(player.state.mediaEvent.state, MediaState.playing);
      } else {
        await Future<void>.delayed(Duration.zero);
        expect(seeks, isEmpty);
        final files = loaded('temporary.mp3');
        final beforeRetry = files.expand((d) => d.loads).length;
        await player.onProgress(target);
        await player.retryCurrentVideo();
        final retry = player.state.mediaCommand!;
        expect(retry.type, MediaCommandType.switchToOfflineVideo);
        audio.handleCommand(retry);
        await _until(
            () =>
                files.expand((d) => d.loads).length > beforeRetry &&
                !audio.state.loading,
            'Retry reopens a sequential Files item');
        expect(
            files.expand((d) => d.loadPositions), everyElement(Duration.zero));
        await settings.setRepeatMode(PlayerRepeat.repeatOne);
        for (final decoder in files.where((d) => !d.disposed)) {
          await decoder.report(
              ProcessingStateMessage.completed, decoder.nativeDuration);
        }
        await _until(
            () =>
                audio.audioPlayer!.processingState == ProcessingState.completed,
            'The sequential Files item reaches EOF');
        final loads = files.expand((d) => d.loads).length;
        player.playNext(userInitiated: false);
        await _until(
            () => player.state.mediaCommand?.type == MediaCommandType.play,
            'Repeat One dispatches Play after EOF');
        audio.handleCommand(player.state.mediaCommand!);
        await _until(() => files.expand((d) => d.loads).length > loads,
            'Replay reopens a sequential Files item at the beginning');
        expect(
            files.expand((d) => d.loadPositions), everyElement(Duration.zero));
      }
    });
  }

  Future<void> replaceCompletedFilesItem({required bool playFirst}) async {
    final uri = Uri.parse('content://files/document/retired.mp3');
    await player.playOpenedAudio(
        (uri: uri, title: 'Retired', indexedTrack: null, seekable: false),
        isCurrent: () => true);
    audio.handleCommand(player.state.mediaCommand!);
    final files = loaded('retired.mp3');
    await _until(() => files.any((d) => d.playedTracks.contains('retired.mp3')),
        'The outgoing Files item is playing');
    for (final decoder in files.where((d) => !d.disposed)) {
      await decoder.report(
          ProcessingStateMessage.completed, decoder.nativeDuration);
    }
    await _until(
        () => audio.audioPlayer!.processingState == ProcessingState.completed,
        'The outgoing Files item reaches EOF');
    final oldGeneration = audio.parentPlaybackGeneration;
    final loads = files.expand((d) => d.loads).length;
    audio.handleCommand(
        MediaCommand(MediaCommandType.play, canExecute: () => false));
    await Future<void>.delayed(Duration.zero);
    expect(files.expand((d) => d.loads), hasLength(loads));
    final requested = Completer<void>();
    final details = Completer<http.Response>();
    final previous = service;
    final client = MockClient((request) async {
      if (!request.url.path.endsWith('/replacement')) {
        return http.Response('', 404);
      }
      if (!requested.isCompleted) requested.complete();
      return details.future;
    });
    service = Service(httpClient: client);
    addTearDown(() {
      service = previous;
      client.close();
    });
    void play() {
      player.play();
      final command = player.state.mediaCommand!;
      expect(command.type, MediaCommandType.play);
      expect(command.canExecute, isNull);
      audio.handleCommand(command);
    }

    if (playFirst) play();
    final switching = player.switchToVideo(const Video(videoId: 'replacement'));
    try {
      await _until(
          () => requested.isCompleted, 'Replacement metadata is pending');
      expect(player.backendPlaybackGeneration, isNot(oldGeneration));
      if (!playFirst) {
        expect(player.state.mediaEvent.state, MediaState.loading);
        play();
      }
      await Future<void>.delayed(Duration.zero);
      expect(audio.parentPlaybackGeneration, oldGeneration);
      expect(files.expand((d) => d.loads), hasLength(loads));
      expect(player.state.mediaEvent.state, MediaState.loading);
    } finally {
      details.complete(
          http.Response(jsonEncode(_song('replacement').toJson()), 200));
      await switching;
    }
    expect(player.state.currentlyPlaying?.videoId, 'replacement');
  }

  test('Play during replacement metadata cannot reopen a completed Files item',
      () => replaceCompletedFilesItem(playFirst: false));
  test('Replacing a completed Files item cancels an in-flight replay',
      () => replaceCompletedFilesItem(playFirst: true));

  Future<List<LocalMusicTrack>> scanDeviceMusic(
      {bool Function()? canRead,
      bool tagged = false,
      bool Function(String)? canSeekProviderTrack,
      Map<String, int> durationsMs = const {},
      Map<String, Map<String, Object>?>? tagsByTitle,
      Map<String, String?>? albumKeys}) async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    const tree = 'content://provider.example/tree/music';
    final titles = albumKeys?.keys ?? tagsByTitle?.keys ?? ['Intro', 'Finale'];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getFolder':
        case 'forgetFolder':
          return null;
        case 'pickFolder':
        case 'pickProviderFolder':
          return {
            'uri': tree,
            'name': 'Music',
            'selectionId': 'folder-grant',
            if (call.method == 'pickProviderFolder') 'isDocumentProvider': true,
          };
        case 'checkFolderAccess':
          return canRead?.call() ?? true;
        case 'canSeekProviderTrack':
          expect(call.arguments['treeUri'], tree);
          expect(call.arguments['selectionId'], 'folder-grant');
          return canSeekProviderTrack!(call.arguments['uri'] as String);
        case 'listTracks':
          expect(call.arguments['treeUri'], tree);
          return [
            for (final title in titles)
              {
                'uri': '$tree/document/$title.mp3',
                'title': title,
                'artist': 'Device artist',
                if (albumKeys != null) ...{
                  'album': 'Same displayed album',
                  'albumKey': albumKeys[title],
                },
                'durationMs': durationsMs[title] ?? 120000,
                if (tagsByTitle?[title] case final tags?)
                  'replayGain': tags
                else if (tagged)
                  'replayGain': {
                    'trackGainDb': title == 'Intro' ? -6.0 : 6.0,
                    'trackPeak': 0.75,
                    if (albumKeys != null) ...{
                      'albumGainDb': -2.0,
                      'albumPeak': 0.95,
                    },
                  },
              }
          ];
        default:
          throw UnsupportedError(call.method);
      }
    });
    final library = LocalMusicLibrary.instance;
    addTearDown(() async {
      await library.disable();
      messenger.setMockMethodCallHandler(channel, null);
    });
    expect(
        await (canSeekProviderTrack == null
            ? library.chooseFolder()
            : library.chooseProviderFolder()),
        isTrue);
    expect(library.tracks.map((track) => track.title), titles);
    return library.tracks;
  }

  test('closing an Android Files page only retires its own queue', () async {
    final tracks = await scanDeviceMusic();
    final track = tracks.first;
    final file = (
      uri: Uri.parse(track.uri),
      title: track.title,
      indexedTrack: track,
      seekable: false
    );
    player.manualMusicPreparer = null;

    final retire = await player.playOpenedAudio(file, isCurrent: () => true);
    expect(retire, isNotNull);
    final occurrence = player.state.currentQueueId;
    expect(occurrence, track.playbackId);
    expect(player.canSeekCurrentMedia, isTrue);

    await player.playLocalMusic(tracks);
    expect(player.state.currentQueueId, occurrence);
    retire!();
    expect(player.state.isClosing, isFalse);
    expect(player.state.offlineVideos, hasLength(2));

    final retireReopened =
        await player.playOpenedAudio(file, isCurrent: () => true);
    expect(retireReopened, isNotNull);
    retireReopened!();
    expect(player.state.isClosing, isTrue);
  });

  test('decoder preamps distinguish valid, missing and malformed gain tags',
      () async {
    final tracks = await scanDeviceMusic(tagsByTitle: {
      'Tagged': {'trackGainDb': -3.0, 'trackPeak': 0.125},
      'Untagged': null,
      'Malformed': {'trackGainDb': 'bogus', 'trackPeak': 0.125},
    });
    final queue = [
      for (final track in tracks) localMusicPlaybackEntry(track, db.profileId)
    ];
    final sound = player.musicSound;
    await db.forProfile(db.profileId).saveSetting(
          SettingsValue(musicPreampSettingName, '-6'),
        );
    await sound.setReplayGainMode(ReplayGainMode.track);
    player.selectLocal(queue.first, queue);
    audio.switchToOfflineVideo(queue.first);
    player.publish(queue.skip(1).toList());

    await _until(
      () => loaded('Tagged.mp3')
          .any((decoder) => decoder.playedTracks.contains('Tagged.mp3')),
      'The tagged recording enters playback',
    );
    final tagged = loaded('Tagged.mp3').single;
    expect(tagged.playMusicGains.last, closeTo(0.354813, 0.000001));

    for (final (index, title) in [(1, 'Untagged'), (2, 'Malformed')]) {
      final song = queue[index];
      player.selectLocal(song, queue);
      audio.switchToOfflineVideo(song);
      await _until(
        () => loaded('$title.mp3')
            .any((decoder) => decoder.playedTracks.contains('$title.mp3')),
        'The $title recording enters playback',
      );
      final decoder = loaded('$title.mp3')
          .lastWhere((decoder) => decoder.playedTracks.contains('$title.mp3'));
      expect(decoder.playMusicGains.last, closeTo(0.501187, 0.000001));
      await sound.setMusicUntaggedPreampDb(-4);
      await _until(
        () => closeTo(0.630957, 0.000001).matches(decoder.musicGain, {}),
        'The without-gain preamp applies to $title',
      );
      await sound.setMusicUntaggedPreampDb(-6);
    }

    player.selectLocal(queue.first, queue);
    audio.switchToOfflineVideo(queue.first);
    await _until(
      () => loaded('Tagged.mp3').any(
        (decoder) => !decoder.disposed && decoder.playing,
      ),
      'The tagged recording is active again',
    );
    final active = loaded('Tagged.mp3')
        .lastWhere((decoder) => !decoder.disposed && decoder.playing);
    await sound.setMusicUntaggedPreampDb(-4);
    expect(active.musicGain, closeTo(0.354813, 0.000001));
    await sound.setMusicTaggedPreampDb(-10);
    await _until(
      () => closeTo(0.223872, 0.000001).matches(active.musicGain, {}),
      'The tagged preamp applies to the active decoder',
    );
  });

  test(
      'tapping a real device queue row promotes the buffered song with its own ReplayGain',
      () async {
    final tracks = await scanDeviceMusic(tagged: true);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    player.manualMusicPreparer = null;
    await player.playLocalMusic(tracks);
    player.manualMusicPreparer = audio;
    player.useParentSelectionCommands = true;
    final queue = player.state.offlineVideos;
    await settings.setManualReadyCrossfadeSeconds(2);
    await player.musicSound.setReplayGainMode(ReplayGainMode.track);
    audio.switchToOfflineVideo(queue.first);
    await _until(() => loaded('Intro.mp3').any((d) => d.playing),
        'Local queue is playing');
    player.publish([queue.last]);
    await _until(() => player.isMusicStandbyBuffered!(queue.last),
        'Next local track is prepared');
    final old = loaded('Intro.mp3').single;
    final selected = loaded('Finale.mp3').single;
    final commands =
        player.stream.map((s) => s.mediaCommand).distinct().listen((command) {
      if (command != null && player.isManualMusicSelectionCommand(command)) {
        audio.handleCommand(command);
      }
    });
    try {
      await player.selectQueueOccurrence(playbackQueueId(queue.last));
      await _until(() => old.volume < .95 && selected.volume > .05,
          'Selecting the real queue occurrence activates the ready setting');
      expect(player.state.currentQueueId, playbackQueueId(queue.last));
      expect(selected.playPositions, [Duration.zero]);
      expect(selected.playMusicGains.single, closeTo(1 / .75, .001));
      expect(old.musicGain, closeTo(.501187, .001));
      expect(old.disposed, isFalse);
      await _until(() => old.disposed, 'Prior local decoder is released');
    } finally {
      await commands.cancel();
    }
  });

  test('contextual ReplayGain updates current and preloaded device songs',
      () async {
    final album = 'a' * 64;
    final albumKeys = {'Intro': album, 'Finale': album, 'Other': 'b' * 64};
    final tracks = await scanDeviceMusic(tagged: true, albumKeys: albumKeys);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    player.manualMusicPreparer = null;
    await player.playLocalMusic(tracks);
    player.manualMusicPreparer = audio;
    final queue = player.state.offlineVideos;
    final intro = queue.first;
    final finale = queue[1];
    final other = queue.last;
    await player.musicSound.setReplayGainMode(ReplayGainMode.contextual);
    await player.musicSound.setMusicTaggedPreampDb(4);
    audio.switchToOfflineVideo(intro);
    player.publish([finale]);
    await _until(
        () =>
            loaded('Intro.mp3')
                .any((d) => d.playedTracks.contains('Intro.mp3')) &&
            loaded('Finale.mp3').isNotEmpty,
        'Both decoders are loaded');
    final currentDecoder = loaded('Intro.mp3').single;
    final standby = loaded('Finale.mp3').single;
    // The current decoder stays mounted when moving from online to device
    // music. A newly allocated device standby uses the normal buffer.
    expect(currentDecoder, same(loaded('current').single));
    expect(
        standby.androidLoadControl,
        containsPair('bufferForPlaybackDuration',
            const Duration(milliseconds: 2500).inMicroseconds));
    final introTrackGain = closeTo(0.794328, 0.000001);
    expect(currentDecoder.playMusicGains.last, introTrackGain);
    expect(standby.musicGain, 1 / 0.75);
    final playsBeforeQueueEdits = currentDecoder.playedTracks.length;

    // No new adjacent window is published when a farther queue item changes.
    player.removeVideoFromQueue(other.videoId);
    await _until(
        () =>
            currentDecoder.musicGain == 1 / 0.95 &&
            standby.musicGain == 1 / 0.95,
        'Both decoders switch to album gain');

    albumKeys['Finale'] = 'b' * 64;
    await LocalMusicLibrary.instance.refresh();
    await _until(
        () =>
            introTrackGain.matches(currentDecoder.musicGain, {}) &&
            standby.musicGain == 1 / 0.75,
        'An album identity change is picked up with the queue held constant');

    albumKeys['Finale'] = album;
    await LocalMusicLibrary.instance.refresh();
    await _until(() => currentDecoder.musicGain == 1 / 0.95,
        'The common album identity is restored');

    final repeatedIntro = localMusicPlaybackEntry(tracks.first, db.profileId,
        occurrenceId: '${intro.videoId}#2');
    player.selectLocal(intro, [intro, repeatedIntro]);
    await _until(() => introTrackGain.matches(currentDecoder.musicGain, {}),
        'Two occurrences of a single recording use track gain');
    expect(currentDecoder.playedTracks, hasLength(playsBeforeQueueEdits));
    expect(standby.playedTracks, isEmpty);

    player.selectLocal(finale, [intro, finale]);
    audio.switchToOfflineVideo(finale);
    await _until(() => standby.playMusicGains.isNotEmpty,
        'The preloaded decoder enters playback');
    expect(standby.playMusicGains.first, 1 / 0.95);
  });

  test(
      'provider tracks probe on selection and only seek with the current grant',
      () async {
    final probed = <String>[];
    var canRead = true;
    final tracks = await scanDeviceMusic(
        canRead: () => canRead,
        canSeekProviderTrack: (uri) {
          probed.add(uri);
          return uri.endsWith('/Finale.mp3');
        });
    final queue = [
      for (final track in tracks) localMusicPlaybackEntry(track, db.profileId)
    ];
    player.publish(queue);
    expect(probed, isEmpty);
    const start = Duration(seconds: 25);
    final first = queue.first;
    player.selectLocal(first, queue, startAt: start);
    audio.switchToOfflineVideo(first);
    await _until(() => loaded('Intro.mp3').singleOrNull?.playing == true,
        'Sequential provider outside the saved position can play');
    final decoder = loaded('Intro.mp3').single;
    expect(probed, [tracks.first.uri]);
    expect(loaded('Finale.mp3'), isEmpty);
    expect(decoder.loadPositions[decoder.loads.indexOf('Intro.mp3')],
        Duration.zero);
    expect(player.canSeekCurrentMedia, isFalse);
    expect(player.musicAbRepeat.value, isNull);
    final position = player.state.position;
    player.seek(start);
    audio.seek(start);
    expect(player.state.position, position);
    expect(decoder.seeks, isEmpty);

    final second = queue.last;
    expect(
        await audio.prepareMusicSelection(second, start, () => true), isTrue);
    final prepared = loaded('Finale.mp3').single;
    player.selectLocal(second, queue, startAt: start);
    expect(player.canSeekCurrentMedia, isFalse);
    player.isCommittingMusicSelection = true;
    try {
      audio.switchToOfflineVideo(second);
    } finally {
      player.isCommittingMusicSelection = false;
    }
    await _until(() => prepared.playing, 'Explicit selection reuses its probe');
    expect(probed, tracks.map((track) => track.uri));
    expect(prepared.loadPositions, [start]);
    expect(player.canSeekCurrentMedia, isTrue);
    const destination = Duration(seconds: 48);
    audio.seek(destination);
    await _until(() => prepared.seeks.contains(destination),
        'The seekable provider decoder receives the seek');

    canRead = false;
    await LocalMusicLibrary.instance.revalidate();
    expect(player.state.currentQueueId, isNull);
    audio.seek(start);
    expect(prepared.seeks, [destination]);
  });

  for (final (reverting, pauseAfterSeek) in [
    (false, false),
    (true, false),
    (true, true)
  ]) {
    test(
        'manual seek keeps the outgoing album song during ${reverting ? 'boundary reversion' : 'native confirmation'}, pause=$pauseAfterSeek',
        () async {
      const outgoingDuration = Duration(minutes: 2);
      const incomingDuration = Duration(seconds: 10);
      final tracks = await scanDeviceMusic(
          albumKeys: {'Intro': 'a' * 64, 'Finale': 'a' * 64},
          durationsMs: {'Finale': incomingDuration.inMilliseconds});
      final boundaryRead = Completer<void>();
      final release = Completer<void>();
      bool acceptBoundary = !reverting;
      bool trimmedOutgoing = false;
      _Decoder? appended;
      albumMethod = (decoder, call) async {
        switch (call.method) {
          case 'getPlaylistItem':
            final index = decoder.currentIndex;
            if (index == 1 && !boundaryRead.isCompleted) {
              boundaryRead.complete();
              await release.future;
            }
            return {
              'nativeRevision': 1,
              'index': index,
              'automaticIndex': index == 1 && acceptBoundary ? 1 : -1,
              'mime': 'audio/mpeg',
              'encoderDelay': 576,
              'sampleRate': 44100,
              'channels': 2,
              'seekable': true,
            };
          case 'appendLocalSuccessor':
            appended = decoder;
            return true;
          case 'trimLocalSuccessor':
            trimmedOutgoing = call.arguments['index'] == 0;
            return true;
        }
        throw UnsupportedError(call.method);
      };
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      player.manualMusicPreparer = null;
      await player.playLocalMusic(tracks);
      player.manualMusicPreparer = audio;
      player.useParentHandoff = true;
      final songs = player.state.offlineVideos;
      player.automaticMusicSuccessor = songs.last;
      audio.switchToOfflineVideo(songs.first);
      await _until(
          () => appended != null, 'Android appended the second album song');
      final decoder = appended!;
      final waveform = audio.mountedMusicWaveform;
      expect(waveform?.duration, outgoingDuration);
      decoder.nativeDuration = incomingDuration;
      decoder.currentIndex = 1;
      await decoder.report(ProcessingStateMessage.ready, Duration.zero);
      await boundaryRead.future.timeout(const Duration(seconds: 4));
      if (reverting) {
        decoder.pauseGate = Completer<void>();
        release.complete();
        await _until(() => audio.audioPlayer!.playing == false,
            'Gapless reversion is pausing the decoder');
      }
      const target = Duration(seconds: 24);
      decoder.holdSeekEvent = true;
      try {
        expect(player.state.currentQueueId, playbackQueueId(songs.first));
        player.seek(target);
        expect(player.state.mediaCommand?.value, target);
        expect(audio.mountedMusicWaveform, waveform);
        audio.handleCommand(player.state.mediaCommand!);
        await _until(() => decoder.seeks.contains(target),
            'Android received the user seek');
        expect(decoder.currentIndex, 0);
        if (pauseAfterSeek) {
          player.pause();
          audio.handleCommand(player.state.mediaCommand!);
        }
      } finally {
        if (!release.isCompleted) release.complete();
        decoder.pauseGate?.complete();
      }
      await pumpEventQueue();
      expect(player.state.currentQueueId, playbackQueueId(songs.first));
      expect(decoder.position, target);
      expect(decoder.playing, !pauseAfterSeek);
      expect(
          player.events.where((e) => e.state == MediaState.completed), isEmpty);
      decoder.holdSeekEvent = false;
      decoder.nativeDuration = outgoingDuration;
      await decoder.report(ProcessingStateMessage.ready, target);
      if (pauseAfterSeek) return;
      acceptBoundary = true;
      decoder.nativeDuration = incomingDuration;
      decoder.currentIndex = 1;
      await decoder.report(ProcessingStateMessage.ready, Duration.zero);
      await _until(
          () => player.state.currentQueueId == playbackQueueId(songs.last),
          'The next natural album boundary still advances the queue');
      audio.handleCommand(player.state.mediaCommand!);
      await _until(
          () =>
              audio.mountedMusicWaveform?.source.uri.toString() ==
              tracks.last.uri,
          'The successor waveform is mounted');
      expect(audio.mountedMusicWaveform?.duration, incomingDuration);
      expect(trimmedOutgoing, isTrue);
    });
  }

  for (final mode in [SongTransitionMode.fade, SongTransitionMode.crossfade]) {
    test('device album preservation bypasses ${mode.name} at automatic EOF',
        () async {
      final tracks = await scanDeviceMusic(
          albumKeys: {'Intro': 'a' * 64, 'Finale': 'a' * 64});
      final queue = [
        for (final track in tracks) localMusicPlaybackEntry(track, db.profileId)
      ];
      player.selectLocal(queue.first, queue);
      audio.switchToOfflineVideo(queue.first);
      await _until(() => loaded('Intro.mp3').any((decoder) => decoder.playing),
          'Outgoing album track is playing');
      final outgoing = loaded('Intro.mp3').single;
      await settings.setPreserveAlbumTransitions(true);
      await settings.setSongTransitionMode(mode);
      player.automaticMusicSuccessor = queue.last;
      player.publish([queue.last]);
      await _until(
          () => loaded('Finale.mp3').isNotEmpty, 'Successor preloaded');
      final incoming = loaded('Finale.mp3').single;

      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(outgoing.volume, 1);
      expect(incoming.playedTracks, isEmpty);

      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => player.isAutomaticMusicHandoffTo(queue.last.videoId),
          'Queue accepts natural EOF');
      player.selectLocal(queue.last, queue);
      player.automaticMusicSuccessor = null;
      audio.switchToOfflineVideo(queue.last);
      await _until(() => incoming.playing, 'The preloaded successor plays');
      expect(incoming.playVolumes, [1.0]);
      expect(incoming.playPositions, [Duration.zero]);
      expect(loaded('Finale.mp3'), [incoming]);
    });
  }

  test(
      'device crossfade retains the playing document through a reconstructed queue entry',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    await settings.setLastSpeed(2, music: false);
    await settings.setLastPitch(-3, music: false);
    await settings.setLastSpeed(1.25, music: true);
    await settings.setLastPitch(12, music: true);
    await player.musicSound.setReplayGainMode(ReplayGainMode.track);
    final tracks = await scanDeviceMusic(tagged: true);
    final queue = [
      for (final track in tracks) localMusicPlaybackEntry(track, db.profileId)
    ];
    player.selectLocal(queue.first, queue);
    audio.switchToOfflineVideo(queue.first);
    await _until(
        () => loaded('Intro.mp3')
            .any((d) => d.playedTracks.contains('Intro.mp3')),
        'Local track owns playback');
    final outgoing = loaded('Intro.mp3').single;
    await settings.setSongTransitionMode(SongTransitionMode.crossfade);
    await settings.setSongTransitionSeconds(1);
    player.automaticMusicSuccessor = queue.last;
    player.publish([queue.last]);
    await _until(
        () => loaded('Finale.mp3').isNotEmpty, 'Device neighbor preloaded');
    final incoming = loaded('Finale.mp3').single;
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
    await _until(
        () => incoming.playing && incoming.volume > 0 && outgoing.volume < 1,
        'Both document decoders overlap');
    expect((outgoing.speed, outgoing.pitch), (1.25, 2.0));
    expect((incoming.speed, incoming.pitch), (1.25, 2.0));
    expect(outgoing.playMusicGains.last, closeTo(0.501187, 0.000001));
    expect(incoming.playMusicGains.single, closeTo(1 / 0.75, 0.000001));
    await incoming.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 500));
    final seekCount = incoming.seeks.length;
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(() => player.isAutomaticMusicHandoffTo(queue.last.videoId),
        'Queue accepts native EOF');

    final refreshed = localMusicPlaybackEntry(tracks.last, db.profileId);
    expect(
        identical(queue.last.musicMetadata, refreshed.musicMetadata), isFalse);
    player.events.clear();
    player.selectLocal(refreshed, queue);
    player.automaticMusicSuccessor = null;
    audio.switchToOfflineVideo(refreshed);
    await _until(
        () => player.events
            .any((e) => e.type == MediaEventType.aspectRatioChanged),
        'The reconstructed document completed foreground admission');
    expect(loaded('Finale.mp3'), [incoming]);
    expect(incoming.playedTracks, ['Finale.mp3']);
    expect(incoming.seeks.skip(seekCount), isEmpty);
    expect(incoming.volume, 1);
    expect(incoming.musicGain, closeTo(1 / 0.75, 0.000001));
    await player.musicSound.setMusicTaggedPreampDb(-6);
    await _until(() => incoming.musicGain == 1,
        'Preamp is applied to the promoted decoder');
    expect((incoming.speed, incoming.pitch), (1.25, 2.0));
    expect(player.state.speed, 1.25);
    expect(player.state.pitchSemitones, 12);
    expect(settings.state.playbackSpeed(music: false), 2);
    expect(settings.state.playbackPitch(music: false), -3);
    expect(outgoing.disposed, isTrue);
    expect(audio.audioPlayer!.position,
        greaterThanOrEqualTo(const Duration(milliseconds: 500)));
  });

  test('a revoked device grant cannot start a preloaded document', () async {
    var canRead = true;
    final tracks = await scanDeviceMusic(canRead: () => canRead);
    final entry = localMusicPlaybackEntry(tracks.last, db.profileId);
    player.publish([entry]);
    await _until(() => loaded('Finale.mp3').isNotEmpty,
        'Document buffered before grant revocation');
    canRead = false;
    await LocalMusicLibrary.instance.revalidate();
    expect(LocalMusicLibrary.instance.trackById(entry.videoId), isNull);

    final rebuilt = localMusicPlaybackEntry(tracks.last, db.profileId);
    player.selectLocal(rebuilt, [rebuilt]);
    audio.switchToOfflineVideo(rebuilt);
    await _until(() => audio.state.error != null,
        'Unavailable grant fails source admission');
    expect(
        loaded('Finale.mp3')
            .every((d) => !d.playedTracks.contains('Finale.mp3')),
        isTrue);
  });

  test(
      'crossfade overlaps before EOF and adopts the playing neighbor without rewinding',
      () async {
    final (outgoing, incoming) = await overlap();
    expect(outgoing.playing, isTrue);
    expect(outgoing.volume, inExclusiveRange(0, 1));
    expect(incoming.volume, inExclusiveRange(0, 1));
    expect(incoming.playVolumes.single, lessThan(1));
    expect(player.state.currentQueueId, current.queueEntryId);
    expect(
        player.events.where((e) => e.state == MediaState.completed), isEmpty);

    await incoming.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 520));
    final seeksBefore = incoming.seeks.length;
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((e) => e.state == MediaState.completed),
        'Queue received native EOF');
    selectNext(automatic: true);
    await _until(
        () => outgoing.disposed && !audio.state.loading && incoming.volume == 1,
        'The current song retires and the existing neighbor reaches full volume');
    expect(incoming.playedTracks, ['next']);
    expect(incoming.loads, ['next']);
    expect(incoming.seeks.skip(seeksBefore), isEmpty);
    expect(audio.audioPlayer!.position,
        greaterThanOrEqualTo(const Duration(milliseconds: 520)));
  });

  for (final scenario in [
    'delayed EOF',
    'rewind during delayed EOF',
    'Music instance preference change',
    'cache eviction at EOF',
  ]) {
    test('cached crossfade preserves the audible opening after $scenario',
        () async {
      final queue = TestPlayerCubit(PlayerState.init(null), settings);
      queue.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(queue);
      final a = _song('overlap-a').copyWith(formatStreams: []);
      final b = _song('overlap-b').copyWith(
          formatStreams: [], playbackSourceId: null, playbackConnection: null);
      final digest = 'd' * 64;
      var cacheAvailable = true;
      const channel = MethodChannel('videre/proxy');
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'musicOpening':
            return cacheAvailable && call.arguments['contentId'] == b.videoId
                ? 'complete'
                : 'missing';
          case 'cachedMusicSongs':
            expect(call.arguments['currentRangesOnly'], isTrue);
            return [
              {
                'videoId': b.videoId,
                'title': b.title,
                'artist': 'Artist',
                'lengthSeconds': 120,
                'rendition': digest
              }
            ];
          case 'playbackCacheStatus':
            return {'enabled': true, 'supported': true};
          default:
            throw MissingPluginException();
        }
      });
      AudioPlayerCubit? mounted;
      final commands =
          queue.stream.map((s) => s.mediaCommand).distinct().listen((command) {
        if (command != null) mounted?.handleCommand(command);
      });
      try {
        await settings.setSongTransitionMode(SongTransitionMode.crossfade);
        await settings.setSongTransitionSeconds(10);
        await queue.playVideo([a, b], audio: true);
        mounted = AudioPlayerCubit(
            AudioPlayerState(video: queue.state.currentlyPlaying),
            queue,
            settings);
        await _until(() => loaded(a.videoId).any((d) => d.playing),
            'The current song starts');
        final outgoing = loaded(a.videoId).single;
        if (scenario == 'delayed EOF') {
          final startup =
              queue.musicStartupBudgetFor(queue.state.currentlyPlaying)!;
          outgoing.advanceNativePosition = false;
          await _until(() => outgoing.nativeProgressReads > 0,
              'The initial native playhead sample arrives');
          expect(outgoing.lastNativePositionMs, 0);
          expect(startup.finished, isFalse);
          expect(loaded(digest), isEmpty);
          outgoing.advanceNativePosition = true;
        }
        await _until(() => loaded(digest).isNotEmpty,
            'The complete cached successor is staged');
        if (scenario == 'delayed EOF') {
          expect(
              outgoing.playClock.elapsed, lessThan(const Duration(seconds: 3)),
              reason:
                  'Native advancement releases priority before the second periodic sample.');
        }
        final incoming = loaded(digest).last;
        await outgoing.report(
            ProcessingStateMessage.ready, const Duration(seconds: 112));
        await _until(
            () =>
                incoming.playing && incoming.volume > 0 && outgoing.volume < 1,
            'Both songs are audible');
        await incoming.report(
            ProcessingStateMessage.ready, const Duration(seconds: 6));
        await _until(() => incoming.lastNativePositionMs >= 6000,
            'Native progress confirms six seconds of the successor');
        final previousSeeks = incoming.seeks.length;
        final instanceChanged = scenario == 'Music instance preference change';
        final cacheExpired = scenario == 'cache eviction at EOF';
        final rewound = scenario == 'rewind during delayed EOF';
        if (instanceChanged) {
          // Pinning the current instance repopulates the speculative window
          // even though the same cached recording is still available.
          await InstanceActivityPreferences.save(
              db,
              InstanceActivity.music,
              InstanceActivityPreference(
                  primaryChoice:
                      InstanceActivityPreferences.choiceId(_server)));
          await _until(() => incoming.disposed && loaded(digest).length > 1,
              'The Music instance edit replaces the standby decoder');
        } else if (cacheExpired) {
          cacheAvailable = false;
        } else {
          // Dart's timers stop running while native playback continues.
          sleep(const Duration(milliseconds: 400));
          if (rewound) {
            await incoming.report(ProcessingStateMessage.ready, Duration.zero);
          }
        }
        await outgoing.report(
            ProcessingStateMessage.completed, const Duration(seconds: 120));
        final selectedSource = cacheExpired ? b.videoId : digest;
        await _until(
            () =>
                queue.state.currentQueueId == playbackQueueId(b) &&
                !mounted!.state.loading &&
                loaded(selectedSource)
                    .any((d) => !d.disposed && d.playing && d.volume == 1),
            'The queue selected the admitted successor');
        expect(CachedMusicPlayback.of(queue.state.currentlyPlaying),
            cacheExpired ? isNull : isNotNull);
        final active =
            loaded(selectedSource).singleWhere((d) => !d.disposed && d.playing);
        expect(identical(active, incoming), !instanceChanged && !cacheExpired);
        expect(active.playedTracks.where((track) => track == selectedSource),
            hasLength(rewound ? 2 : 1));
        if (rewound || instanceChanged || cacheExpired) {
          expect(active.playPositions.last,
              greaterThanOrEqualTo(const Duration(seconds: 6)));
          expect(
              active.playPositions.last, lessThan(const Duration(seconds: 7)));
        } else {
          expect(incoming.seeks.skip(previousSeeks), isEmpty);
        }
      } finally {
        await commands.cancel();
        await mounted?.close();
        await queue.close();
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
  }

  test('a standby that only advanced while muted starts at zero at EOF',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(seconds: 115));
    await _until(() => incoming.nativeProgressReads >= 2,
        'Android reported progress from the muted standby');
    expect(incoming.volume, 0);
    sleep(const Duration(milliseconds: 400));
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((e) => e.state == MediaState.completed),
        'The outgoing song completed');
    selectNext(automatic: true);
    await _until(
        () =>
            !audio.state.loading &&
            outgoing.disposed &&
            incoming.playing &&
            incoming.volume == 1,
        'The foreground track starts');
    expect(incoming.playVolumes, [0, 1]);
    expect(incoming.playPositions.last, Duration.zero);
  });

  test('crossfade keeps the outgoing tail audible until native audio advances',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
    incoming.advanceNativePosition = false;
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(seconds: 115));
    await _until(() => incoming.playing && incoming.nativeProgressReads >= 3,
        'Play has been requested while the native position stays still');
    expect(incoming.volume, 0);
    expect(outgoing.volume, 1);
    expect(player.state.currentQueueId, current.queueEntryId);

    incoming.advanceNativePosition = true;
    await _until(() => incoming.volume > 0 && outgoing.volume < 1,
        'Confirmed native progress allows the crossfade to begin');
  });

  test('an audible crossfade survives a delayed Android progress reply',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(seconds: 115));
    await _until(() => incoming.volume > 0 && outgoing.volume < 1,
        'The next song becomes audible');

    final seeksBefore = incoming.seeks.length;
    final pending = Completer<void>();
    incoming.nextNativeProgressRead = pending;
    try {
      await _until(() => incoming.nextNativeProgressRead == null,
          'The scheduled native query is waiting on its reply');
      final reads = incoming.nativeProgressReads;
      await _until(
          () => incoming.nativeProgressReads > reads || !incoming.playing,
          'The withheld reply times out');
      expect(incoming.playing, isTrue);
      expect(incoming.volume, greaterThan(0));
      expect(incoming.seeks.skip(seeksBefore), isEmpty);
    } finally {
      pending.complete();
    }

    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((e) => e.state == MediaState.completed),
        'The outgoing song reports EOF');
    selectNext(automatic: true);
    await _until(
        () => outgoing.disposed && !audio.state.loading && incoming.volume == 1,
        'The queue adopts the audible decoder');
    expect(incoming.playedTracks, ['next']);
    expect(incoming.loads, ['next']);
    expect(incoming.seeks.skip(seeksBefore), isEmpty);
  });

  test('a buffering crossfade standby loses its audible handoff at EOF',
      () async {
    final (outgoing, incoming) = await overlap();
    final previousGainUpdates = incoming.volumes.length;
    await incoming.report(
        ProcessingStateMessage.buffering, const Duration(milliseconds: 170));
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((event) => event.state == MediaState.completed),
        'The outgoing decoder completes normally');
    expect(incoming.volume, 0);
    expect(
        incoming.volumes.skip(previousGainUpdates).where((gain) => gain == 1),
        isEmpty);
  });

  for (final outgoingBuffers in [false, true]) {
    test(
        'an audible crossfade waits for EOF when the ${outgoingBuffers ? 'current song buffers' : 'next song stalls'}',
        () async {
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 115));
      await _until(() => incoming.volume > 0 && outgoing.volume < 1,
          'The start of the next song becomes audible');

      await incoming.report(
          ProcessingStateMessage.ready, const Duration(milliseconds: 500));
      await _until(() => incoming.lastNativePositionMs >= 500,
          'The incoming decoder confirmed the audible half second');
      if (outgoingBuffers) {
        await outgoing.report(
            ProcessingStateMessage.buffering, const Duration(seconds: 115));
      } else {
        incoming.fixedNativePositionMs = 500;
      }
      await _until(
          () => !incoming.playing && incoming.seeks.lastOrNull == Duration.zero,
          'The next song is muted and rewound for the ordinary handoff');
      expect(outgoing.volume, 1);

      incoming.fixedNativePositionMs = null;
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 116));
      // Leave time for the resumed standby to prove native progress and mix in
      // again while the outgoing song is still inside its crossfade window.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(incoming.playedTracks, ['next']);
      expect(incoming.volume, 0);
      expect(outgoing.volume, 1);

      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(
          () =>
              player.events.any((event) => event.state == MediaState.completed),
          'The outgoing song completes');
      selectNext(automatic: true);
      await _until(() => outgoing.disposed && !audio.state.loading,
          'The next song starts normally at the handoff');
      expect(incoming.playedTracks, ['next', 'next']);
      expect(incoming.playPositions.last,
          greaterThanOrEqualTo(const Duration(milliseconds: 500)));
      expect(incoming.playPositions.last, lessThan(const Duration(seconds: 1)));
      expect(incoming.volume, 1);
    });
  }

  for (final scenario in [
    'playing recovery',
    'paused recovery',
    'quality switch'
  ]) {
    test('$scenario preserves an audible crossfade opening', () async {
      final switchingQuality = scenario == 'quality switch';
      final paused = scenario == 'paused recovery';
      if (switchingQuality) {
        current = current.copyWith(adaptiveFormats: [
          ...current.adaptiveFormats!,
          AdaptiveFormat(
              null,
              '64000',
              null,
              '${_server.url}/current-low',
              '139',
              'audio/mp4',
              '100',
              '1',
              'RECTANGULAR',
              'mp4',
              'mp4a',
              null,
              null),
        ]);
        player.select(current);
        audio.switchVideo(current);
        await _until(
            () =>
                player.musicAudioQuality?.choices.length == 2 &&
                !audio.state.loading,
            'The current recording offers two qualities');
      }
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      final priorLoads = outgoing.loads.length;
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 115));
      await _until(
          () => incoming.playing && incoming.volume > 0 && outgoing.volume < 1,
          'The successor is audible');
      const heard = Duration(seconds: 4);
      await incoming.report(ProcessingStateMessage.ready, heard);
      await _until(() => incoming.lastNativePositionMs >= heard.inMilliseconds,
          'Native progress confirms the heard opening');
      if (paused) {
        audio.pause();
        await _until(() => !incoming.playing && !outgoing.playing,
            'Both decoders are paused before recovery');
      }

      if (switchingQuality) {
        final menu = player.musicAudioQuality!;
        expect(await menu.select(menu.choices.last), isTrue);
        expect(outgoing.loads.last, 'current-low');
      } else {
        player.refreshedCurrent = current.copyWith(playbackSourceId: Object());
        audio.onPlaybackError(PlayerException(2002, 'Connection lost', 0,
            backendRetryable: true));
      }
      await _until(
          () => outgoing.loads.length == priorLoads + 1 && !audio.state.loading,
          'The outgoing recording reloads on the same queue occurrence');
      expect(audio.state.error, isNull);
      if (paused) audio.play();
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 116));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(incoming.playedTracks, ['next'],
          reason: 'Recovery must not begin a second audible overlap');

      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => player.automaticTarget == next.queueEntryId,
          'The recovered outgoing recording reaches EOF');
      selectNext(automatic: true);
      await _until(
          () => outgoing.disposed && !audio.state.loading && incoming.playing,
          'The previously audible standby becomes the foreground decoder');
      expect(incoming.playPositions.last, greaterThanOrEqualTo(heard));
      expect(incoming.seeks, isEmpty,
          reason: 'The healthy decoder retains its paused audio buffer');
    });
  }

  for (final scenario in [
    'shorter transition',
    'slower playback',
    'a temporarily unavailable successor',
    'slower playback with a short successor',
  ]) {
    test('$scenario preserves an audible crossfade opening', () async {
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      final shortSuccessor =
          scenario == 'slower playback with a short successor';
      final outgoingPosition = Duration(seconds: shortSuccessor ? 116 : 115);
      if (shortSuccessor) {
        incoming.nativeDuration = const Duration(seconds: 9);
        await incoming.report(ProcessingStateMessage.ready, Duration.zero);
      }
      await outgoing.report(ProcessingStateMessage.ready, outgoingPosition);
      await _until(
          () => incoming.playing && incoming.volume > 0 && outgoing.volume < 1,
          'The successor is audible');
      const heard = Duration(seconds: 4);
      await incoming.report(ProcessingStateMessage.ready, heard);
      await _until(() => incoming.lastNativePositionMs >= heard.inMilliseconds,
          'Native progress confirms the heard opening');

      switch (scenario) {
        case 'shorter transition':
          await settings.setSongTransitionSeconds(2);
        case 'slower playback':
          audio.setSpeed(0.5);
        case 'a temporarily unavailable successor':
          player.automaticMusicSuccessor = null;
        case 'slower playback with a short successor':
          // The remaining tail still fits the configured six seconds, but
          // exceeds half the successor's duration at this speed.
          audio.setSpeed(0.75);
          await outgoing.report(ProcessingStateMessage.ready, outgoingPosition);
      }
      await _until(() => !incoming.playing && outgoing.volume == 1,
          'The interrupted overlap stops and the outgoing gain is restored');
      player.automaticMusicSuccessor = next;
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 119));
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(incoming.playedTracks, ['next'],
          reason: 'Reentering the window must not start the opening again');

      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => player.automaticTarget == next.queueEntryId,
          'The outgoing recording reaches EOF');
      selectNext(automatic: true);
      await _until(
          () => outgoing.disposed && !audio.state.loading && incoming.playing,
          'The previously audible standby becomes the foreground decoder');
      expect(incoming.playPositions.last, greaterThanOrEqualTo(heard));
      expect(incoming.seeks, isEmpty);
    });
  }

  for (final mode in [
    SongTransitionMode.seamless,
    SongTransitionMode.fade,
    SongTransitionMode.pause,
  ]) {
    test('switching to $mode preserves the opening heard during crossfade',
        () async {
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 115));
      await _until(() => incoming.playing && incoming.volume > 0,
          'The incoming song is audible');
      const heard = Duration(seconds: 4);
      await incoming.report(ProcessingStateMessage.ready, heard);
      await _until(() => incoming.lastNativePositionMs >= heard.inMilliseconds,
          'Native progress confirms the heard opening');

      await settings.setSongTransitionMode(mode);
      await _until(() => !incoming.playing,
          'The previous overlap stops when the preference changes');
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => player.automaticTarget == next.queueEntryId,
          'The current song reaches natural EOF');
      selectNext(automatic: true);
      await _until(
          () => outgoing.disposed && !audio.state.loading && incoming.playing,
          'The same successor becomes the foreground decoder');
      expect(incoming.playPositions.last, greaterThanOrEqualTo(heard));
    });
  }

  for (final buffers in [
    'never',
    'before first sample',
    'before second sample'
  ]) {
    test('a crossfade stalled at EOF preserves its audible position ($buffers)',
        () async {
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 115));
      await _until(() => incoming.playing && incoming.volume > 0,
          'The incoming song is audible');
      const earlier = Duration(seconds: 4);
      incoming.fixedNativePositionMs = earlier.inMilliseconds;
      await incoming.report(ProcessingStateMessage.ready, earlier);
      await _until(
          () => incoming.lastNativePositionMs == earlier.inMilliseconds,
          'Native progress confirms the audible opening');

      const heard = Duration(milliseconds: 5500);
      final buffersAfterFirst = buffers == 'before second sample';
      player.onNaturalCompletion = () {
        incoming.fixedNativePositionMs =
            buffersAfterFirst ? 5000 : heard.inMilliseconds;
        if (buffers == 'before first sample') {
          incoming.nativeState = ProcessingStateMessage.buffering;
        }
        selectNext(automatic: true);
      };
      // Model a Dart scheduling delay while native audio keeps playing.
      sleep(const Duration(milliseconds: 400));
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      if (buffersAfterFirst) {
        await _until(() => incoming.lastNativePositionMs == 5000,
            'The first confirmation sees an advancing successor');
        incoming.fixedNativePositionMs = heard.inMilliseconds;
        incoming.nativeState = ProcessingStateMessage.buffering;
      }
      await _until(
          () => outgoing.disposed && !audio.state.loading && incoming.playing,
          'The stalled successor plays after the automatic handoff');
      expect(incoming.playedTracks, ['next', 'next']);
      expect(incoming.playPositions.last, heard);
    });
  }

  test('a crossfade standby that stalls after EOF loses its deferred handoff',
      () async {
    final (outgoing, incoming) = await overlap();
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((event) => event.state == MediaState.completed),
        'The outgoing decoder completes before the queue switches');
    expect(incoming.volume, 1);

    final previousReads = incoming.nativeProgressReads;
    incoming.fixedNativePositionMs = incoming.lastNativePositionMs;
    await _until(() => !incoming.playing && incoming.volume == 0,
        'The unresponsive native standby falls back to an ordinary handoff');
    expect(incoming.nativeProgressReads, greaterThan(previousReads));
    expect(player.state.currentQueueId, current.queueEntryId);
  });

  test('a duration correction before buffering preserves an audible crossfade',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.crossfade, seconds: 10);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(seconds: 114));
    await _until(() => incoming.volume > 0 && outgoing.volume < 1,
        'The successor is audible');
    const heard = Duration(seconds: 2);
    await incoming.report(ProcessingStateMessage.ready, heard);
    await _until(() => incoming.lastNativePositionMs >= heard.inMilliseconds,
        'Native progress confirms the audible opening');

    // A longer native timeline still fits inside the configured ten-second
    // transition but moves playback behind the start of the active fade.
    outgoing.nativeDuration = const Duration(seconds: 123);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(seconds: 116));
    await _until(() => audio.state.audioLength == outgoing.nativeDuration,
        'The primary decoder publishes the corrected timeline');
    audio.onPositionChanged(const Duration(seconds: 116));
    await outgoing.report(
        ProcessingStateMessage.buffering, const Duration(seconds: 116));
    await _until(() => !incoming.playing, 'Buffering suspends the overlap');
    await outgoing.report(
        ProcessingStateMessage.completed, outgoing.nativeDuration);
    await _until(() => player.automaticTarget == next.queueEntryId,
        'The outgoing song reaches natural EOF');
    selectNext(automatic: true);
    await _until(
        () => outgoing.disposed && !audio.state.loading && incoming.playing,
        'The successor becomes the foreground decoder');
    expect(incoming.playPositions.last, greaterThanOrEqualTo(heard));
    expect(incoming.playPositions.last,
        lessThan(heard + const Duration(seconds: 1)));
  });

  test('the active Music timeline follows the decoder duration', () async {
    final outgoing = loaded('current').single;
    const decoded = Duration(milliseconds: 115400);
    outgoing.nativeDuration = decoded;
    await outgoing.report(ProcessingStateMessage.ready, Duration.zero);
    await _until(() => player.duration == decoded,
        'The active timeline uses the mounted decoder duration');
    expect(audio.state.audioLength, decoded);
    expect(player.state.currentlyPlaying?.lengthSeconds, 120);

    outgoing.nativeDuration = Duration.zero;
    await outgoing.report(ProcessingStateMessage.ready, Duration.zero);
    await _until(() => player.observedMusicDuration == null,
        'An unknown decoder duration clears the last observed value');
    expect(player.duration, const Duration(minutes: 2));

    player.select(next);
    player.reportMusicDecoderDuration(
        current.queueEntryId!, player.playbackPositionGeneration, decoded);
    expect(player.duration, const Duration(minutes: 2));
  });

  test(
      'automatic handoff plays a ready standby without pausing EOF or resetting unchanged tuning',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.seamless);
    await _until(() => player.isMusicStandbyBuffered?.call(next) == true,
        'The next song reached native ready');
    final pause = outgoing.pauseGate = Completer<void>();
    final speed = incoming.speedSetGate = Completer<void>();
    final pitch = incoming.pitchSetGate = Completer<void>();
    player.events.clear();
    player.onNaturalCompletion = () => selectNext(automatic: true);

    try {
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => incoming.playing,
          'The ready standby can play without extra native acknowledgements');
      expect(incoming.loads, [next.videoId]);
      expect(player.events.where((event) => event.state == MediaState.loading),
          isEmpty);
    } finally {
      pause.complete();
      speed.complete();
      pitch.complete();
    }
  });

  test(
      'automatic handoff publishes loading if the ready standby needs another load',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.seamless);
    await _until(() => player.isMusicStandbyBuffered?.call(next) == true,
        'The next song reached native ready');
    final release = loadGate = Completer<void>();
    heldTrack = next.videoId;
    player.events.clear();
    player.onNaturalCompletion = () {
      selectNext(automatic: true);
      unawaited(
          incoming.report(ProcessingStateMessage.buffering, Duration.zero));
    };

    try {
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => incoming.loads.length == 2,
          'Source admission has to reopen a standby that lost readiness');
      expect(audio.state.loading, isTrue);
      expect(player.events.where((event) => event.state == MediaState.loading),
          isNotEmpty);
      expect(incoming.playing, isFalse);
    } finally {
      release.complete();
    }
    await _until(() => incoming.playing, 'The replacement is allowed to play');
  });

  test(
      'standby promotion publishes the mounted duration and ignores old events',
      () async {
    final (_, incoming) = await prepareTransition(SongTransitionMode.seamless);
    const native = Duration(milliseconds: 115400);
    incoming.nativeDuration = native;
    await incoming.report(ProcessingStateMessage.ready, Duration.zero);
    selectNext(automatic: false);
    await _until(() => !audio.state.loading && incoming.playing,
        'The prepared decoder becomes the active Music source');

    Iterable<MediaEvent> durationEvents() =>
        player.events.where((e) => e.type == MediaEventType.durationChanged);
    expect(durationEvents().last.value, native);
    expect(player.duration, native);
    final count = durationEvents().length;
    audio.onDurationChanged(const Duration(minutes: 2));
    expect(durationEvents(), hasLength(count));
    expect(player.duration, native);
  });

  for (final when in [
    'before crossfade',
    'during crossfade',
    'while reserved'
  ]) {
    test('changing streaming quality $when preserves the handoff', () async {
      final alreadyAudible = when == 'during crossfade';
      next = next.copyWith(adaptiveFormats: [
        ...next.adaptiveFormats!,
        AdaptiveFormat(null, '64000', null, '${_server.url}/next-low', '139',
            'audio/mp4', '100', '1', 'RECTANGULAR', 'mp4', 'mp4a', null, null),
      ]);
      final (outgoing, _) =
          await prepareTransition(SongTransitionMode.crossfade);
      if (when == 'while reserved') {
        expect(
            await audio.prepareMusicSelection(next, Duration.zero, () => true),
            isTrue);
      }
      if (!alreadyAudible) {
        await settings
            .setMusicStreamingQuality(MusicStreamingQuality.dataSaver);
      }
      if (when == 'while reserved') audio.cancelMusicSelection();
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(milliseconds: 119450));
      final rendition = alreadyAudible ? 'next' : 'next-low';
      await _until(
          () => loaded(rendition).any((d) => d.playing && d.volume > 0),
          'The preferred stream overlaps before EOF');
      final incoming = loaded(rendition).singleWhere((d) => d.playing);
      if (alreadyAudible) {
        await settings
            .setMusicStreamingQuality(MusicStreamingQuality.dataSaver);
      }
      await incoming.report(
          ProcessingStateMessage.ready, const Duration(milliseconds: 470));
      final previousSeeks = incoming.seeks.length;
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(() => player.automaticTarget == next.queueEntryId,
          'The queue receives the outgoing EOF');
      selectNext(automatic: true);
      await _until(
          () =>
              outgoing.disposed && !audio.state.loading && incoming.volume == 1,
          'The incoming decoder is promoted');
      expect(incoming.playedTracks, [rendition]);
      expect(incoming.seeks.length, previousSeeks);
      expect(audio.audioPlayer!.position,
          greaterThanOrEqualTo(const Duration(milliseconds: 470)));
      expect(player.musicAudioQuality?.effective?.bitrate,
          alreadyAudible ? 128000 : 64000);
    });
  }

  test(
      'fade lowers the first song before EOF and raises the next song after it',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.fade);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119420));
    await _until(() => outgoing.volume > 0 && outgoing.volume < 1,
        'The outgoing song fades');
    expect(incoming.playedTracks, isEmpty);

    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((e) => e.state == MediaState.completed),
        'Queue reached the boundary');
    selectNext(automatic: true);
    await _until(
        () => incoming.playing, 'The next song starts after the first ends');
    expect(incoming.playVolumes.single, closeTo(0, .05));
    await incoming.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 500));
    await _until(() => incoming.volume > 0 && incoming.volume < 1,
        'The new decoder fades in');
    await incoming.report(
        ProcessingStateMessage.ready, const Duration(seconds: 2));
    await _until(() => incoming.volume == 1, 'The gain returns to normal');
    expect(incoming.loads, ['next']);
  });

  test(
      'pause mode keeps the neighbor silent and permits an immediate manual skip',
      () async {
    final (outgoing, incoming) =
        await prepareTransition(SongTransitionMode.pause, seconds: 6);
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119600));
    await Future<void>.delayed(const Duration(milliseconds: 90));
    expect(incoming.playedTracks, isEmpty);
    expect(outgoing.volume, 1);
    selectNext(automatic: false);
    await _until(() => incoming.playing && outgoing.disposed,
        'Manual skip bypasses the six-second automatic pause');
    expect(incoming.playVolumes, [1.0]);
  });

  test(
      'seeking away during a crossfade restores the current song and releases the overlap',
      () async {
    final (outgoing, incoming) = await overlap();
    audio.seek(const Duration(seconds: 20));
    await _until(
        () => (incoming.disposed || !incoming.playing) && outgoing.volume == 1,
        'Seeking away from the boundary cancels the overlap');
    expect(outgoing.seeks.last, const Duration(seconds: 20));
    expect(player.state.currentQueueId, current.queueEntryId);
  });

  for (final interruption in [
    'pause',
    'duck',
    'focus loss',
    'pause then focus loss'
  ]) {
    test('resuming after $interruption does not replay an audible crossfade',
        () async {
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 115));
      await _until(() => incoming.volume > 0 && outgoing.volume < 1,
          'The opening of the next song is audible');
      const heard = Duration(seconds: 4);
      await incoming.report(ProcessingStateMessage.ready, heard);
      await _until(() => incoming.lastNativePositionMs >= heard.inMilliseconds,
          'Four seconds of the successor reached the native playhead');
      final previousSeeks = incoming.seeks.length;
      final focus = interruption == 'duck'
          ? AudioInterruptionType.duck
          : AudioInterruptionType.pause;
      final paused = interruption.startsWith('pause');
      if (paused) {
        audio.pause();
      } else {
        audio.handleAudioInterruption(AudioInterruptionEvent(true, focus));
      }
      await _until(() => incoming.disposed || !incoming.playing,
          'The interrupted standby stops');
      if (interruption == 'pause then focus loss') {
        audio.handleAudioInterruption(AudioInterruptionEvent(true, focus));
        await _until(() => incoming.disposed,
            'Android focus loss retires even an already paused overlap');
        audio.handleAudioInterruption(AudioInterruptionEvent(false, focus));
      }
      if (paused) {
        audio.play();
      } else {
        audio.handleAudioInterruption(AudioInterruptionEvent(false, focus));
      }
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 116));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(
          loaded('next').expand((decoder) => decoder.playedTracks), ['next']);
      expect(outgoing.volume, 1);
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(
          () => player.events.any((e) => e.state == MediaState.completed),
          'The current song reached EOF');
      selectNext(automatic: true);
      await _until(() => loaded('next').any((d) => !d.disposed && d.playing),
          'The next song begins at its turn');
      final mounted =
          loaded('next').singleWhere((d) => !d.disposed && d.playing);
      expect(mounted.playPositions.last, greaterThanOrEqualTo(heard));
      expect(mounted.playPositions.last,
          lessThan(heard + const Duration(seconds: 1)));
      if (!interruption.contains('focus loss')) {
        expect(mounted, same(incoming));
        expect(incoming.seeks.skip(previousSeeks), isEmpty,
            reason:
                'Seeking flushes decoded samples still in the paused audio output');
        expect(incoming.loads, ['next']);
      }
    });
  }

  for (final action in [
    'cold handoff',
    'muted before pause',
    'manual selection',
    'duplicate queue occurrence',
    'seek within outgoing tail',
    'explicit incoming position',
  ]) {
    test('interrupted crossfade uses the correct position for $action',
        () async {
      final (outgoing, incoming) =
          await prepareTransition(SongTransitionMode.crossfade, seconds: 6);
      await outgoing.report(
          ProcessingStateMessage.ready, const Duration(seconds: 115));
      await _until(() => incoming.volume > 0 && outgoing.volume < 1,
          'The successor is audible');
      const heard = Duration(seconds: 4);
      await incoming.report(ProcessingStateMessage.ready, heard);
      await _until(() => incoming.lastNativePositionMs >= heard.inMilliseconds,
          'Native progress confirms the heard opening');
      if (action == 'muted before pause') {
        audio.toggleVolume(false);
        await _until(() => incoming.volume == 0, 'The incoming song is muted');
        // The decoder continues advancing after its output falls silent.
        await incoming.report(
            ProcessingStateMessage.ready, const Duration(seconds: 7));
        await _until(() => incoming.lastNativePositionMs >= 7000,
            'Native progress includes the muted part of the song');
      }
      audio.pause();
      await _until(
          () => !incoming.playing && !outgoing.playing, 'Both decoders paused');
      if (action == 'cold handoff') {
        player.publish([]);
        await _until(() => incoming.disposed, 'The preloader was evicted');
      }
      if (action == 'duplicate queue occurrence') {
        next = next.copyWith(queueEntryId: 'other-occurrence');
        player.automaticMusicSuccessor = next;
      } else if (action == 'seek within outgoing tail') {
        audio.seek(const Duration(seconds: 118));
      }
      if (action == 'muted before pause') audio.toggleVolume(true);
      audio.play();
      await outgoing.report(
          ProcessingStateMessage.completed, const Duration(minutes: 2));
      await _until(
          () => player.events.any((e) => e.state == MediaState.completed),
          'The original item completed');
      final start = action == 'explicit incoming position'
          ? const Duration(seconds: 12)
          : Duration.zero;
      selectNext(automatic: action != 'manual selection', startAt: start);
      await _until(() => loaded('next').any((d) => !d.disposed && d.playing),
          'A foreground decoder started the selected occurrence');
      final position = loaded('next')
          .singleWhere((d) => !d.disposed && d.playing)
          .playPositions
          .last;
      if (action == 'cold handoff' || action == 'muted before pause') {
        expect(position, greaterThanOrEqualTo(heard));
        expect(position, lessThan(heard + const Duration(seconds: 1)));
      } else {
        expect(position, start);
      }
    });
  }

  test('audio focus loss stops the overlapping song', () async {
    final (outgoing, incoming) = await overlap();
    audio.handleAudioInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.pause));
    await _until(
        () => (incoming.disposed || !incoming.playing) && outgoing.volume == 1,
        'Focus interruption cancels crossfade gains and the background decoder');
    expect(player.state.currentQueueId, current.queueEntryId);
  });

  test('preplaying the next song preserves the outgoing song speed and pitch',
      () async {
    await settings.setRememberPlayBackSpeed(false);
    player.setSpeed(1.25);
    audio.setSpeed(1.25);
    player.setPitchSemitones(2);
    audio.setPitchSemitones(2);
    await overlap();
    expect(player.state.currentQueueId, current.queueEntryId);
    expect(player.state.speed, 1.25);
    expect(player.state.pitchSemitones, 2);
  });

  test(
      'a manual choice during overlap starts the selected song at its requested time',
      () async {
    final (outgoing, incoming) = await overlap();
    await incoming.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 400));
    const requested = Duration(seconds: 11);
    selectNext(automatic: false, startAt: requested);
    await _until(
        () =>
            outgoing.disposed &&
            !audio.state.loading &&
            audio.audioPlayer!.playing &&
            audio.audioPlayer!.position >= requested,
        'The manual selection took over from the preplaying pair');
    expect(audio.audioPlayer!.position, greaterThanOrEqualTo(requested));
    expect(audio.audioPlayer!.position,
        lessThan(requested + const Duration(seconds: 1)));
    expect(decoders.where((d) => !d.disposed && d.playing), hasLength(1));
    expect(
        player.events.where((e) => e.state == MediaState.completed), isEmpty);
  });

  test('muting a crossfade silences both decoders and teardown releases them',
      () async {
    final (outgoing, incoming) = await overlap();
    audio.toggleVolume(false);
    await _until(
        () =>
            outgoing.volume == 0 &&
            (incoming.volume == 0 || incoming.disposed || !incoming.playing),
        'Mute immediately silences both sides of the overlap');
    await outgoing.report(
        ProcessingStateMessage.ready, const Duration(milliseconds: 119800));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(outgoing.volume, 0);
    expect(
        incoming.volume == 0 || incoming.disposed || !incoming.playing, isTrue);
    await audio.stopForProxyChange();
    expect(outgoing.disposed, isTrue);
    expect(incoming.disposed, isTrue);
  });

  test('desktop volume scales both sides of a Music crossfade', () async {
    final (outgoing, incoming) = await overlap();
    await settings.setMusicPlaybackVolume(0.4);
    player.setDesktopVolume(0.5);
    await _until(
        () =>
            outgoing.volume > 0 &&
            incoming.volume > 0 &&
            (outgoing.volume + incoming.volume - 0.2).abs() < 0.003,
        'App gain combines with the Music level without resetting fade gains');
    player.setDesktopVolume(0);
    await _until(() => outgoing.volume == 0 && incoming.volume == 0,
        'Desktop mute silences both decoders');
    expect(settings.state.musicPlaybackVolume, 0.4);
  });

  test('Music volume follows both decoders through automatic promotion',
      () async {
    final (outgoing, incoming) = await overlap();
    await settings.setMusicPlaybackVolume(0.4);
    await _until(
        () =>
            outgoing.volume > 0 &&
            incoming.volume > 0 &&
            (outgoing.volume + incoming.volume - 0.4).abs() < 0.003,
        'The two crossfade gains are scaled to the Music volume');

    await settings.setMusicPlaybackVolume(0);
    await _until(() => outgoing.volume == 0 && incoming.volume == 0,
        'A zero Music volume silences both decoders');
    expect(outgoing.playing, isTrue);
    expect(incoming.playing, isTrue);
    await settings.setMusicPlaybackVolume(0.4);
    await outgoing.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(
        () => player.events.any((e) => e.state == MediaState.completed),
        'Queue received native EOF');
    selectNext(automatic: true);
    await _until(
        () =>
            outgoing.disposed && !audio.state.loading && incoming.volume == 0.4,
        'The promoted decoder keeps the Music volume');
    expect(incoming.playedTracks, ['next']);
  });

  test('switching between Music and ordinary audio applies the right volume',
      () async {
    final firstMusic = loaded('current').single;
    await settings.setMusicPlaybackVolume(0.3);
    await _until(() => firstMusic.volume == 0.3, 'Current Music level changed');

    final ordinary = next.copyWith(musicMetadata: null);
    player.select(ordinary);
    audio.switchVideo(ordinary);
    await _until(
        () =>
            firstMusic.disposed &&
            loaded('next')
                .any((decoder) => decoder.playedTracks.contains('next')),
        'Ordinary audio plays after the Music decoder retires');
    final ordinaryDecoder = loaded('next').single;
    expect(ordinaryDecoder.playVolumes.single, 1);

    await settings.setMusicPlaybackVolume(0.6);
    expect(ordinaryDecoder.volume, 1);
    player.select(current);
    audio.switchVideo(current);
    await _until(
        () =>
            ordinaryDecoder.disposed &&
            loaded('current').any((decoder) =>
                !decoder.disposed && decoder.playedTracks.contains('current')),
        'Music plays again after the ordinary decoder retires');
    final resumedMusic =
        loaded('current').singleWhere((decoder) => !decoder.disposed);
    expect(resumedMusic.playVolumes.single, 0.6);
  });

  test('repeated adjacent snapshots keep one silent decoder per neighbor',
      () async {
    player.publish([next, previous]);
    await _until(
        () => loaded('previous').isNotEmpty && loaded('next').isNotEmpty,
        'Both neighbors reach the native decoder');
    player.publish([next, previous]);
    player.publish([previous, next]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (final track in [next, previous]) {
      final decoder = loaded(track.videoId).single;
      expect(decoder.loads, [track.videoId]);
      expect(decoder.playedTracks, isEmpty);
    }
    expect(player.state.currentQueueId, current.queueEntryId);
  });

  test('online songs shorten only the initial Android playback buffer',
      () async {
    player.publish([previous, next]);
    await _until(
        () => loaded('previous').isNotEmpty && loaded('next').isNotEmpty,
        'The streaming neighbors open alongside the selected track');
    for (final song in [current, previous, next]) {
      final control = loaded(song.videoId).single.androidLoadControl;
      expect(
          control,
          containsPair('bufferForPlaybackDuration',
              const Duration(seconds: 1).inMicroseconds));
      expect(
          control,
          containsPair('bufferForPlaybackAfterRebufferDuration',
              const Duration(seconds: 5).inMicroseconds));
    }
    expect(
        AudioPlayerCubit.usesOnlineMusicBuffer(
            current.copyWith(musicMetadata: null)),
        isFalse);
    expect(
        AudioPlayerCubit.usesOnlineMusicBuffer(
            current.copyWith(downloadPlaybackOnly: true)),
        isFalse);
  });

  for (final direction in ['previous', 'next']) {
    test('Android can rewind the promoted $direction decoder in place',
        () async {
      player.publish([previous, next]);
      await _until(
          () => loaded('previous').isNotEmpty && loaded('next').isNotEmpty,
          'Both adjacent songs are prepared');
      for (final decoder in decoders) {
        expect(
            decoder.androidLoadControl,
            containsPair('backBufferDuration',
                const Duration(seconds: 90).inMicroseconds));
        expect(decoder.androidLoadControl,
            containsPair('targetBufferBytes', null));
        expect(decoder.androidLoadControl,
            containsPair('prioritizeTimeOverSizeThresholds', false));
      }

      final selected = direction == 'previous' ? previous : next;
      final promoted = loaded(selected.videoId).single;
      final other =
          loaded(direction == 'previous' ? 'next' : 'previous').single;
      player.select(selected);
      audio.switchVideo(selected);
      await _until(
          () => promoted.playing, 'The selected standby owns playback');
      await promoted.report(
          ProcessingStateMessage.ready, const Duration(seconds: 75));
      await _until(
          () => audio.audioPlayer!.position >= const Duration(seconds: 75),
          'Position advanced before rewind');
      final seeks = promoted.seeks.length;
      const rewind = Duration(seconds: 15);
      audio.seek(rewind);
      await _until(() => promoted.seeks.length > seeks, 'Native seek received');

      expect(promoted.seeks.skip(seeks), [rewind]);
      expect(promoted.loads, [selected.videoId]);
      expect(promoted.playedTracks, [selected.videoId]);
      expect(promoted.playing, isTrue);
      expect(other.playedTracks, isEmpty);
      expect(other.seeks, isEmpty);
    });
  }

  test(
      'route revocation disposes an in-flight standby despite late load success',
      () async {
    heldTrack = next.videoId;
    loadGate = Completer<void>();
    player.publish([next]);
    await _until(() => loaded('next').isNotEmpty, 'Standby started loading');
    final standby = loaded('next').single;
    final revoked = audio.stopForProxyChange();
    await _until(() => standby.disposed,
        'Stop reaches the native decoder while its load is pending');
    loadGate!.complete();
    await revoked;
    expect(standby.disposed, isTrue);
    expect(standby.playedTracks, isEmpty);
    expect(player.state.currentQueueId, current.queueEntryId);
  });

  test(
      'a failed standby load leaves the current song playing and the neighbor can start cold',
      () async {
    failingTrack = next.videoId;
    player.publish([next]);
    await _until(() => loaded('next').any((d) => d.disposed),
        'Failed standby was released');
    final failed = loaded('next').single;
    expect(failed.playedTracks, isEmpty);
    expect(player.events.where((e) => e.state == MediaState.error), isEmpty);
    expect(loaded('current').single.disposed, isFalse);
    expect(audio.state.error, isNull);

    failingTrack = null;
    player.select(next);
    audio.switchVideo(next);
    await _until(
        () => loaded('next')
            .any((d) => !d.disposed && d.playedTracks.contains('next')),
        'Selecting the neighbor retries through normal playback');
    expect(failed.playedTracks, isEmpty);
    expect(audio.state.video?.queueEntryId, next.queueEntryId);
    expect(audio.state.error, isNull);
  });

  test(
      'pausing at the end reports one completion, and replay can complete again',
      () async {
    const end = Duration(minutes: 2);
    final decoder = loaded('current').single;
    final completions =
        player.events.where((e) => e.state == MediaState.completed);
    await decoder.report(ProcessingStateMessage.completed, end);
    await _until(
        () => completions.isNotEmpty, 'First completion reached the queue');

    // just_audio publishes a new player state when playing changes to false
    // even though the native processing state is still completed.
    final beforePause = decoder.pauses;
    audio.pause();
    await _until(() => decoder.pauses > beforePause, 'Paused at EOF');
    expect(completions, hasLength(1));

    audio.seek(Duration.zero);
    await _until(
        () => audio.audioPlayer!.processingState == ProcessingState.ready,
        'Seeking away from EOF reinstated the source');
    final beforePlay = decoder.playedTracks.length;
    audio.play();
    await _until(
        () => decoder.playedTracks.length > beforePlay, 'Replayed the song');
    await decoder.report(ProcessingStateMessage.completed, end);
    await _until(
        () => completions.length >= 2, 'The replay can finish normally');
    expect(completions, hasLength(2));
  });

  test(
      'a completion from a replaced source cannot finish its still-loading successor',
      () async {
    heldTrack = next.videoId;
    loadGate = Completer<void>();
    player.select(next);
    audio.switchVideo(next);
    await _until(() => loaded('next').isNotEmpty,
        'Next load reached the native decoder');
    final decoder = loaded('next').single;
    final completions =
        player.events.where((e) => e.state == MediaState.completed);
    final nativeCompletion = audio.audioPlayer!.processingStateStream
        .firstWhere((state) => state == ProcessingState.completed);
    await decoder.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await nativeCompletion.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);
    expect(completions, isEmpty);

    loadGate!.complete();
    await _until(() => decoder.playedTracks.contains('next'),
        'The selected song is now admitted');
    await decoder.report(
        ProcessingStateMessage.completed, const Duration(minutes: 2));
    await _until(() => completions.isNotEmpty,
        'The selected song finished after admission');
    expect(completions, hasLength(1));
  });
}
