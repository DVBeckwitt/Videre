import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart'
    show AudioProcessingState, MediaControl;
import 'package:audio_session/audio_session.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/download_playback_provenance.dart';
import 'package:clipious/downloads/services/download_playback_source.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:crypto/crypto.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/music_local_source.dart';
import 'package:clipious/music/services/cached_music.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_background_playback.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_prefetch_network_policy.dart';
import 'package:clipious/music/models/music_content_advisory.dart';
import 'package:clipious/player/models/local_music_playback.dart';
import 'package:clipious/player/models/manual_music_preparation.dart';
import 'package:clipious/music/views/components/music_audio_quality_button.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/media_handler.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/connectivity.dart';
import 'package:clipious/network/playback_network_handoff.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/nerdvpn_origin.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/models/ided_video.dart';
import 'package:clipious/videos/models/sponsor_segment.dart';
import 'package:clipious/videos/models/sponsor_segment_types.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' hide PlayerState;
import 'package:just_audio/just_audio.dart' as native_audio show PlayerState;

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _HeldServerDb extends IDbClient {
  final IDbClient delegate;
  final requested = Completer<void>();
  final selected = Completer<Server>();

  _HeldServerDb(this.delegate);

  @override
  String get profileId => delegate.profileId;

  @override
  DownloadedVideo? getDownloadByVideoId(String id) =>
      delegate.getDownloadByVideoId(id);

  @override
  Future<Server> getCurrentlySelectedServer() {
    if (!requested.isCompleted) requested.complete();
    return selected.future;
  }

  @override
  double getVideoProgress(String videoId) => delegate.getVideoProgress(videoId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MissingMusicCatalog extends MusicCatalogService {
  final MusicAlternateUploadStatus status;
  final Video? alternative;
  final MusicAlternateUploadCursor? remainingCandidates;

  _MissingMusicCatalog([
    this.status = MusicAlternateUploadStatus.exhausted,
    this.alternative,
    this.remainingCandidates,
  ]);

  final originals = <Video>[];
  final routes = <Server?>[];

  @override
  Future<MusicAlternateUploadResult> prepareAlternateUpload(Video original,
      {required bool Function() isCurrent, Server? expectedServer}) async {
    if (isCurrent()) {
      originals.add(original);
      routes.add(expectedServer);
    }
    return MusicAlternateUploadResult(status,
        automatic: alternative, remainingCandidates: remainingCandidates);
  }
}

class _RecordMusicPreparation implements ManualMusicPreparer {
  final entries = <IdedVideo>[];
  final Map<String, ManualMusicSourceFailure> failures;

  _RecordMusicPreparation({this.failures = const {}});

  @override
  Future<bool> prepareMusicSelection(
      IdedVideo entry, Duration startAt, bool Function() isCurrent,
      {bool skipDownload = false,
      void Function(ManualMusicSourceFailure)? onSourceFailure}) async {
    if (!isCurrent()) return false;
    entries.add(entry);
    final failure = entry is Video ? failures[musicTimelineId(entry)] : null;
    if (failure != null) throw failure;
    return false;
  }

  @override
  void cancelMusicSelection() {}
}

class _RecordingPlayer extends TestPlayerCubit {
  final events = <MediaEvent>[];
  int refreshCalls = 0;
  int networkRefreshCalls = 0;
  PlaybackNetworkHandoff? networkHandoff;
  Video? networkRefreshedVideo;

  @override
  PlaybackNetworkHandoff get decoderPlaybackNetworkHandoff =>
      networkHandoff ?? super.decoderPlaybackNetworkHandoff;

  @override
  Future<Video> refreshNetworkHandoffPlayback(Video video,
      {required bool Function() isCurrent}) async {
    if (networkHandoff == null) {
      return super.refreshNetworkHandoffPlayback(video, isCurrent: isCurrent);
    }
    networkRefreshCalls++;
    if (!isCurrent()) throw StateError('Stale network handoff');
    return networkRefreshedVideo!;
  }

  bool realWatchRefresh = false;
  Video? refreshedVideo;
  Object? refreshError;
  Completer<void>? refreshGate;
  Completer<void>? refreshStarted;
  final unavailableOccurrences = <({int generation, String occurrenceId})>[];
  bool playlistTraversal = false;
  bool skipAlternate = false;
  bool interrupted = false;
  int requestedSwitches = 0;
  final recoveryProgress = <Duration>[];
  final backendProgress = <Duration>[];
  String? preparedOpening;
  MusicStartupBudget? startupBudget;
  MusicPlaybackTrace? startupTrace;

  @override
  MusicPlaybackTrace? get musicTraceForCurrentSource =>
      startupTrace ?? super.musicTraceForCurrentSource;

  @override
  MusicStartupBudget? musicStartupBudgetFor(IdedVideo? entry) =>
      startupBudget ?? super.musicStartupBudgetFor(entry);

  _RecordingPlayer(super.initialState, super.settings);

  @override
  String? preparedMusicOpening(Video? video) =>
      preparedOpening ?? super.preparedMusicOpening(video);

  @override
  bool get playbackInterrupted => interrupted || super.playbackInterrupted;

  @override
  bool get canSkipUnavailablePlaylistOccurrence =>
      playlistTraversal || super.canSkipUnavailablePlaylistOccurrence;

  @override
  bool get skipAlternateMusicUpload =>
      playlistTraversal ? skipAlternate : super.skipAlternateMusicUpload;

  @override
  int get backendPlaybackGeneration =>
      super.backendPlaybackGeneration + requestedSwitches;

  @override
  bool trySkipUnavailableMusicOccurrence(
      {required int generation, required String occurrenceId}) {
    unavailableOccurrences
        .add((generation: generation, occurrenceId: occurrenceId));
    return true;
  }

  @override
  bool trySkipStalledMusicOccurrence(
          {required int generation, required String occurrenceId}) =>
      trySkipUnavailableMusicOccurrence(
          generation: generation, occurrenceId: occurrenceId);

  @override
  Future<Video?> refreshCurrentPlayback(Video video,
      {required bool Function() isCurrent}) async {
    refreshCalls++;
    if (refreshStarted case final started? when !started.isCompleted) {
      started.complete();
    }
    if (realWatchRefresh) {
      return super.refreshCurrentPlayback(video, isCurrent: isCurrent);
    }
    await refreshGate?.future;
    if (!isCurrent()) throw StateError('Stale recovery');
    if (refreshError != null) throw refreshError!;
    if (refreshedVideo != null) {
      emit(state.copyWith(currentlyPlaying: refreshedVideo));
    }
    return refreshedVideo;
  }

  @override
  void reportPlaybackRecoveryProgress(Video video, Duration position,
      {required bool playing}) {
    if (playing) recoveryProgress.add(position);
  }

  @override
  void reportBackendPlaybackProgress(
      String videoId, BackendPlayback? request, Duration position,
      {required bool playing}) {
    if (playing) backendProgress.add(position);
  }

  @override
  void setEvent(MediaEvent event) {
    events.add(event);
    emit(state.copyWith(mediaEvent: event));
  }
}

class _MediaSessionPlayer extends PlayerCubit {
  MusicPlaybackTrace? observedTrace;

  @override
  MusicPlaybackTrace? get musicTraceForCurrentSource =>
      observedTrace ?? super.musicTraceForCurrentSource;

  _MediaSessionPlayer(super.initialState, super.settings)
      : super(playbackRecoveryDelay: (_) async {});

  @override
  Future<void> onReady() async {}
}

class _HydratingPlayer extends _MediaSessionPlayer {
  final requests = <({Video video, Duration? startAt})>[];

  _HydratingPlayer(super.initialState, super.settings);

  @override
  Future<void> retryCurrentVideo() async {
    requests.add((video: state.currentlyPlaying!, startAt: state.position));
  }
}

class _NativeAudio implements AudioPlayer {
  @override
  bool get androidMusicGainEnabled => false;

  @override
  bool skipSilenceEnabled = false;

  @override
  Future<void> setSkipSilenceEnabled(bool value) async {
    skipSilenceEnabled = value;
  }

  @override
  double volume = 1;

  @override
  Future<void> setVolume(double value) async {
    volume = value;
  }

  final errors = <Object>[];
  final sources = <AudioSource>[];
  final sourcePositions = <Duration?>[];

  @override
  AudioSource? get audioSource => sources.lastOrNull;
  final seeks = <Duration>[];
  Completer<void>? nextSeek;
  bool clampNextSeekToEnd = false;
  double nativeSpeed = 1;
  double nativePitch = 1;
  bool nativePlaying = false;
  ProcessingState nativeProcessingState = ProcessingState.ready;
  Duration nativePosition = Duration.zero;
  Duration? nativeDuration;
  int playCalls = 0;
  Completer<void>? focusGate;
  final focusRequested = Completer<void>();
  bool grantFocus = true;
  void Function()? atDispatch;
  int pauseCalls = 0;
  int stopCalls = 0;
  bool disposed = false;
  void Function()? onLoad;
  Completer<void>? loadGate;
  Completer<void>? speedGate;
  Duration loadDuration = const Duration(minutes: 2);
  Completer<void>? progressGate;
  Object? progressError;
  int progressCalls = 0;
  final openingTransfers = <({int revision, int bytes})?>[];
  final progressSamples = <NativePlaybackProgress?>[];
  Future<({Duration idle, Duration? zeroByteFor})?> Function(
      ProgressiveAudioSource)? readOpening;
  final advisorySources = <AudioSource>[];
  Future<int?> Function(AudioSource source)? readAdvisory;

  @override
  ProcessingState get processingState => nativeProcessingState;

  // Recovery tests do not allocate an Android decoder or native audio session.
  @override
  int? get androidAudioSessionId => null;

  @override
  Stream<int?> get androidAudioSessionIdStream => const Stream<int?>.empty();

  String? defaultAudioAdaptationSetId;

  @override
  Future<String?> getSelectedAudioAdaptationSetId() async =>
      switch (audioSource) {
        DashAudioSource(:final preferredAudioAdaptationSetId) =>
          preferredAudioAdaptationSetId ?? defaultAudioAdaptationSetId,
        _ => null,
      };

  @override
  Future<NativePlaybackProgress?> getNativePlaybackProgress() async {
    progressCalls++;
    final sample = progressSamples.isEmpty ? null : progressSamples.removeAt(0);
    await progressGate?.future;
    if (progressError != null) throw progressError!;
    return sample;
  }

  @override
  Future<({Duration idle, Duration? zeroByteFor})?> getNetworkOpeningProgress(
          ProgressiveAudioSource source) async =>
      readOpening?.call(source);

  @override
  Future<({int revision, int bytes})?> getNetworkOpeningTransfer(
          ProgressiveAudioSource source) async =>
      openingTransfers.isEmpty ? null : openingTransfers.removeAt(0);

  @override
  Future<int?> getCurrentFileAdvisory(AudioSource source) async {
    advisorySources.add(source);
    return readAdvisory?.call(source);
  }

  @override
  double get speed => nativeSpeed;

  @override
  double get pitch => nativePitch;

  @override
  bool get playing => nativePlaying;

  @override
  Duration get position => nativePosition;

  @override
  Duration? get duration => nativeDuration;

  @override
  Future<Duration?> setAudioSource(AudioSource source,
      {bool preload = true,
      int? initialIndex,
      Duration? initialPosition}) async {
    sources.add(source);
    sourcePositions.add(initialPosition);
    onLoad?.call();
    nativePosition = initialPosition ?? Duration.zero;
    await loadGate?.future;
    if (errors.isNotEmpty) throw errors.removeAt(0);
    return nativeDuration = loadDuration;
  }

  @override
  Future<void> setSpeed(double value) async {
    nativeSpeed = value;
    await speedGate?.future;
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    final held = nextSeek;
    nextSeek = null;
    final atEnd = clampNextSeekToEnd;
    clampNextSeekToEnd = false;
    seeks.add(position ?? Duration.zero);
    if (held != null) await held.future;
    nativePosition = atEnd ? loadDuration : position ?? Duration.zero;
    nativeProcessingState =
        atEnd ? ProcessingState.completed : ProcessingState.ready;
  }

  @override
  Future<void> setPitch(double value) async => nativePitch = value;

  @override
  Future<bool> playReady({
    required bool Function() canPlay,
    required void Function(Object) onError,
    bool preferAndroidMusicOffload = false,
  }) async {
    if (!canPlay()) return false;
    if (!focusRequested.isCompleted) focusRequested.complete();
    await focusGate?.future;
    if (!grantFocus || !canPlay()) return false;
    await play();
    return true;
  }

  @override
  Future<void> play() async {
    atDispatch?.call();
    playCalls++;
    nativePlaying = true;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    nativePlaying = false;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    nativePlaying = false;
  }

  @override
  Future<void> dispose() async => disposed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HeldOffloadAudio extends _NativeAudio {
  final offloadRequested = Completer<void>();
  final releaseOffload = Completer<void>();

  @override
  bool get androidMusicStartup => true;

  @override
  Future<void> preferAndroidMusicOffload() {
    offloadRequested.complete();
    return releaseOffload.future;
  }
}

class _Audio extends AudioPlayerCubit {
  final _NativeAudio native;

  _Audio(super.initialState, super.player, super.settings, this.native);

  Duration? openLimit;
  Duration? stalledReopenLimit;
  @override
  Duration get musicStalledReopenLimit =>
      stalledReopenLimit ?? super.musicStalledReopenLimit;
  Duration? idleLimit;
  Duration? zeroByteLimit;
  Duration? alternateProbeLimit;
  @override
  Duration get musicOpeningIdleLimit =>
      idleLimit ?? super.musicOpeningIdleLimit;
  @override
  Duration get musicZeroByteOpeningLimit =>
      zeroByteLimit ?? super.musicZeroByteOpeningLimit;
  @override
  Duration get musicAlternateOpeningProbeLimit =>
      alternateProbeLimit ?? super.musicAlternateOpeningProbeLimit;
  @override
  Duration get musicNativeOpenLimit => openLimit ?? super.musicNativeOpenLimit;

  @override
  void onInit() {}

  @override
  void initPlayer() => audioPlayer ??= native;
}

class _RetryService extends Service {
  final requested = Completer<void>();
  Completer<void>? held;
  int retryCalls = 0;
  int metadataCalls = 0;
  int refreshMetadataCalls = 0;
  Video? refreshMetadataResult;
  Completer<void>? refreshMetadataGate;
  int instanceFallbackCalls = 0;
  Video? instanceFallbackVideo;
  Video? metadataResult;
  Object? metadataError;
  Object? backendRetryError;
  Completer<void>? metadataGate;
  bool stripMusicMetadata = false;
  final retryVideos = <Video>[];

  @override
  Future<Video> getVideo(String videoId,
      {Server? serverOverride,
      void Function(BackendPlayback request)? onBackendRequest,
      VideoLoadObserver? loadObserver}) async {
    metadataCalls++;
    await metadataGate?.future;
    if (metadataError != null) throw metadataError!;
    final result = metadataResult;
    if (result == null) {
      throw StateError('Direct audio admission must not fetch metadata');
    }
    if (result.backendPlayback != null) {
      onBackendRequest?.call(result.backendPlayback!);
    }
    return result;
  }

  @override
  Future<Video> refreshPlaybackVideo(Video video,
      {required bool Function() isCurrent}) async {
    if (!isCurrent()) throw StateError('Stale recovery');
    refreshMetadataCalls++;
    return video.copyWith(
        playbackConnection: video.playbackConnection ?? video.backendPlayback,
        playbackSourceId: Object());
  }

  @override
  Future<Video> loadCachedMusicQualityDetails(Video video,
      {required bool Function() isCurrent}) async {
    refreshMetadataCalls++;
    await refreshMetadataGate?.future;
    if (!isCurrent()) throw StateError('Stale recovery');
    return refreshMetadataResult ??
        video.copyWith(
            playbackConnection:
                video.playbackConnection ?? video.backendPlayback,
            playbackSourceId: Object());
  }

  @override
  Future<Video?> fetchPlaybackInstanceFallback(Video original,
      {required bool Function() isCurrent,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    instanceFallbackCalls++;
    return isCurrent() ? instanceFallbackVideo : null;
  }

  @override
  Future<List<SponsorSegment>> getSponsorSegments(
          String videoId, List<SponsorSegmentType> categories) async =>
      [];

  @override
  Future<Video?> retryVideoBackend(Video video,
      {required bool Function() isCurrent,
      void Function(BackendPlayback request)? onRetry,
      MissingMusicPlaybackRecovery? missingMusic}) async {
    retryCalls++;
    retryVideos.add(video);
    if (!requested.isCompleted) requested.complete();
    final next = video.backendPlayback?.next();
    if (next == null) return null;
    onRetry?.call(next);
    if (held != null) await held!.future;
    if (!isCurrent()) return null;
    if (backendRetryError case final error?) throw error;
    return video.copyWith(
        backendPlayback: next,
        musicMetadata: stripMusicMetadata ? null : video.musicMetadata,
        title: stripMusicMetadata ? 'Upload' : video.title,
        author: stripMusicMetadata ? 'Channel' : video.author);
  }
}

Video _video(String id, Server server) => Video(
      videoId: id,
      lengthSeconds: 120,
      isListed: true,
      backendPlayback: BackendPlayback(server),
      formatStreams: [
        FormatStream('${server.url}/$id.mp4', '18', 'video/mp4', 'medium',
            'mp4', 'h264', '360p', '360p', '640x360'),
      ],
      adaptiveFormats: [],
    );

PlayerException _retryable() =>
    PlayerException(2002, 'Transport failure', 0, backendRetryable: true);

AdaptiveFormat _adaptive(String url, {String bitrate = '128000'}) =>
    AdaptiveFormat(null, bitrate, null, url, '140', 'audio/mp4', '100', '1',
        'RECTANGULAR', 'mp4', 'mp4a', null, null);

NativePlaybackProgress _progress(int seconds, int position,
        {int revision = 1,
        bool playing = true,
        ProcessingState processing = ProcessingState.ready}) =>
    NativePlaybackProgress(
        position: Duration(seconds: position),
        bufferedPosition: const Duration(seconds: 100),
        duration: const Duration(seconds: 120),
        sampledAtMillis: seconds * 1000,
        sourceRevision: revision,
        playWhenReady: playing,
        isPlaying: playing && processing == ProcessingState.ready,
        processingState: processing,
        suppressionReason: 0,
        seekPending: false,
        hasError: false);

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documents;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _RecordingPlayer player;
  late Service originalService;
  late _RetryService retryService;
  late Server preferred;
  final players = <_Audio>[];

  setUp(() async {
    originalService = service;
    service = retryService = _RetryService();
    documents = await Directory.systemTemp.createTemp('videre-audio-retry-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    db = await SembastSqfDb.createInMemory();
    final selector = BackendSelector(
        'ROUTE',
        const [
          BackendOption('0', 'First'),
          BackendOption('1', 'Second'),
          BackendOption('2', 'Third'),
        ],
        automaticFallback: true);
    preferred = selector.withSelection(
        const Server(
            url: 'https://instance.example',
            customHeaders: {'Cookie': 'login=kept', 'X-Instance': 'kept'}),
        '0');
    await db.upsertServer(preferred);
    await db.useServer(preferred);
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _RecordingPlayer(
        PlayerState.init(null).copyWith(isAudio: true), settings);
  });

  tearDown(() async {
    for (final audio in players) {
      await audio.close();
    }
    players.clear();
    await _flush();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    retryService.httpClient.close();
    service = originalService;
    messenger.setMockMethodCallHandler(pathProvider, null);
    await documents.delete(recursive: true);
  });

  _Audio create(_NativeAudio native,
      {Video? video, DownloadedVideo? offlineVideo}) {
    final current = video ?? _video('first', preferred);
    player.emit(player.state.copyWith(
        currentlyPlaying: current, offlineCurrentlyPlaying: offlineVideo));
    final audio = _Audio(
        AudioPlayerState(video: current, offlineVideo: offlineVideo),
        player,
        settings,
        native);
    players.add(audio);
    return audio;
  }

  Future<Server> enableBackup(Video source, {String? sharingProfile}) async {
    final owner = sharingProfile == null ? db : db.forProfile(sharingProfile);
    final target = const Server(
            id: 'music-backup',
            url: 'https://backup.example',
            customHeaders: {'X-Backup': 'backup-only'})
        .copyWith(profileId: owner.profileId);
    await owner.upsertServer(target);
    if (sharingProfile != null) {
      await PlaybackInstanceFallback.saveSharing(owner, true);
    }
    await PlaybackInstanceFallback.save(
        db, PlaybackInstanceFallback.choiceId(db, target));
    final selected = await db.getCurrentlySelectedServer();
    retryService.instanceFallbackVideo = _video(source.videoId, target)
        .copyWith(
            backendPlayback: null,
            playbackConnection:
                BackendPlayback.instanceFallback(selected, target),
            playbackSourceId: Object(),
            queueEntryId: source.queueEntryId,
            musicMetadata: source.musicMetadata);
    return target;
  }

  for (final explicit in [false, true]) {
    test('cache evicted on cold open (explicit offline pin: $explicit)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final server = await db.getCurrentlySelectedServer();
      final pin = CachedMusicPlayback(cachedMusicOwner(server)!, 'b' * 64,
          currentRangesOnly: true);
      final song = Video(
          videoId: 'evicted',
          isListed: true,
          playbackConnection: BackendPlayback(server),
          playbackSourceId: explicit
              ? pin
              : ReusedMusicAudio(pin,
                  cachedMusicPreference(server, MusicStreamingQuality.auto)),
          musicMetadata: const MusicMetadata(title: 'Evicted', artist: 'Band'));
      player.refreshedVideo = song.copyWith(
          playbackSourceId: Object(),
          adaptiveFormats: [_adaptive('${server.url}/audio')]);
      final native = _NativeAudio()
        ..errors.add(PlayerException(1, 'Missing bytes', 0));
      final audio = create(native, video: song);
      await audio.playVideo(false);
      expect((native.sources.first as ProgressiveAudioSource).uri.scheme,
          'videre-cache');
      expect(player.refreshCalls, explicit ? 0 : 1);
      expect(native.sources.length, explicit ? 1 : 2);
      expect(native.playCalls, explicit ? 0 : 1);
    });
  }

  Future<Video> savedAudio({AudioTrack? track}) async {
    final format = AdaptiveFormat(
        null,
        '128000',
        null,
        '${preferred.url}/saved-audio',
        '251',
        'audio/webm',
        '4',
        '1',
        '',
        'webm',
        'opus',
        null,
        null,
        audioTrack: track);
    final video =
        _video('saved-song', preferred).copyWith(adaptiveFormats: [format]);
    final download = DownloadedVideo(
        videoId: video.videoId,
        title: 'Saved song',
        profileId: preferred.profileId,
        accountId: preferred.accountId,
        audioOnly: true,
        container: DownloadContainer.webm,
        audioTrackId: track?.id,
        lengthSeconds: 120,
        quality: 'audio',
        downloadComplete: true,
        playbackProvenance: DownloadPlaybackProvenance.create(
            video: video,
            server: preferred,
            audioOnly: true,
            container: DownloadContainer.webm,
            audio: format,
            byteLength: 4,
            sha256: sha256.convert([1, 2, 3, 4]).toString()));
    expect(download.playbackProvenance, isNotNull);
    await File(await download.downloadPath).writeAsBytes([1, 2, 3, 4]);
    await db.upsertDownload(download);
    return video;
  }

  test('compatible saved audio precedes admitted network sources', () async {
    final video = await savedAudio();
    final native = _NativeAudio();
    final audio = create(native, video: video);
    await audio.playVideo(false, startAt: const Duration(seconds: 21));
    final loaded = native.sources.single as ProgressiveAudioSource;
    expect(loaded.uri.scheme, 'file');
    expect(loaded.headers, isNull);
    expect(loaded.playbackCache?['download'], isA<Map>());
    expect(native.sourcePositions.single, const Duration(seconds: 21));
    expect(retryService.metadataCalls, 0);
    expect(retryService.retryCalls, 0);
  });

  test('Watch uses a saved rendition only when it proves the chosen track',
      () async {
    const english =
        AudioTrack(id: 'en', displayName: 'English', audioIsDefault: true);
    const french = AudioTrack(id: 'fr', displayName: 'French');
    final saved = await savedAudio(track: english);
    final dub = _adaptive('${preferred.url}/other-language')
      ..audioTrack = french;
    final video =
        saved.copyWith(adaptiveFormats: [...saved.adaptiveFormats!, dub]);
    Future<AudioPlaybackSources> open(String trackId) async =>
        (await resolveAudioPlaybackSources(
            video: video,
            offlineVideo: null,
            sessionId: 'watch-language-download',
            watchAudio: (trackId: trackId, progressiveUrl: null),
            isCurrent: () => true))!;

    final matching = await open(english.id);
    expect((matching.sources.first as UriAudioSource).uri.scheme, 'file');
    expect(matching.watchTrackIds.values, everyElement(english.id));

    final alternate = await open(french.id);
    expect(
        (alternate.sources.single as UriAudioSource).uri.toString(), dub.url);
    expect(alternate.watchTrackIds.values, [french.id]);
  });

  const explicitFile = DownloadedVideo(
      videoId: 'explicit-audio',
      title: 'Local copy',
      musicMetadata: MusicMetadata(title: 'Local copy', artist: 'Artist'),
      lengthSeconds: 120,
      quality: 'audio',
      audioOnly: true,
      accountId: 'original-download-account',
      storageUri: 'content://documents/music/track.m3u8',
      downloadComplete: true);
  Video explicitSong(DownloadedVideo file) =>
      _video(file.videoId, preferred).copyWith(
          musicMetadata: file.musicMetadata,
          explicitMusicDownload: musicDownloadFingerprint(file));

  test('ordinary saved audio opens a manifest-named SAF document as one file',
      () async {
    final file = explicitFile.copyWith(
        profileId: db.profileId, folderUri: 'content://documents/tree/music');
    await db.upsertDownload(file);

    final plan = await resolveAudioPlaybackSources(
        video: null,
        offlineVideo: file,
        sessionId: 'saved-audio',
        isCurrent: () => true);
    final source = plan!.sources.single as ProgressiveAudioSource;
    expect(source.uri, Uri.parse(file.storageUri!));
  });

  test('explicit ChocolateMoo audio retries open fresh media', () async {
    const origin = 'https://eu.yt.chocolatemoo53.com';
    final selector = BackendSelector(
      'PREFS',
      const [BackendOption('0', 'First'), BackendOption('1', 'Second')],
      preferenceField: 'current_companion',
    );
    final server = selector.withSelection(
        const Server(url: origin).copyWith(backendSelector: selector), '0');
    await db.upsertServer(server);
    await db.useServer(server);
    final selected = await db.getCurrentlySelectedServer();
    AdaptiveFormat audio(String path) => AdaptiveFormat(
        null,
        '128000',
        null,
        '$origin$path?itag=140&clen=12345&lmt=1700000000000',
        '140',
        'audio/mp4',
        '12345',
        '1700000000000',
        'RECTANGULAR',
        'm4a',
        'aac',
        null,
        null);

    Future<AudioPlaybackSources> resolve(BackendPlayback route,
            {String path = '/videoplayback'}) async =>
        (await resolveAudioPlaybackSources(
          video: Video(
              videoId: 'companion-audio',
              adaptiveFormats: [audio(path)],
              backendPlayback: route),
          offlineVideo: null,
          sessionId: 'companion-audio',
          isCurrent: () => true,
        ))!;

    final initial = BackendPlayback(selected);
    final ordinary = await resolve(initial);
    final ordinarySource = ordinary.sources.single as ProgressiveAudioSource;
    expect(ordinarySource.playbackCache, isNotNull);
    expect(ordinarySource.playbackCache!['networkOnly'], isNull);

    final retried = await resolve(BackendPlayback.manual(selected, '0'));
    final retriedSource = retried.sources.single as ProgressiveAudioSource;
    expect(retriedSource.uri, ordinarySource.uri);
    expect(retriedSource.headers, ordinarySource.headers);
    expect(retriedSource.playbackCache!['networkOnly'], isTrue);
    expect(samePreparedAudioSource(ordinary, retried), isFalse);

    for (final route in [
      BackendPlayback.manual(selected, null),
      initial.next()!
    ]) {
      final refreshed =
          (await resolve(route)).sources.single as ProgressiveAudioSource;
      expect(refreshed.playbackCache!['networkOnly'], isTrue);
    }

    for (final path in ['/audio.mpd', '/audio.m3u8']) {
      final ready = await resolve(initial, path: path);
      final fresh =
          await resolve(BackendPlayback.manual(selected, '0'), path: path);
      expect(samePreparedAudioSource(ready, fresh), isFalse, reason: path);
    }
  });

  for (final music in [true, false]) {
    test(
        'edited audio verifies its output bytes and prepared descriptor (Music=$music)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final digest = 'c' * 64;
      var diskDigest = digest;
      var stamp = 'a' * 64;
      final file = explicitFile.copyWith(
          folderUri: 'content://documents/tree/music',
          musicMetadata: music ? explicitFile.musicMetadata : null,
          sponsorEditSignature: 'v2:sha256:$digest');
      await db.upsertDownload(file);
      const storage = MethodChannel('videre/download_storage');
      messenger.setMockMethodCallHandler(storage, (call) async {
        expect(call.method, 'probeMusicFiles');
        final row = (call.arguments['files'] as List).single as Map;
        expect(row['expectedSha256'], digest);
        return diskDigest == row['expectedSha256']
            ? {
                file.videoId: {'identity': stamp, 'byteLength': 42},
              }
            : {};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      Future<AudioPlaybackSources?> resolve() => resolveAudioPlaybackSources(
          video: music ? explicitSong(file) : null,
          offlineVideo: music ? null : file,
          sessionId: 'edited',
          isCurrent: () => true);
      final first = (await resolve())!;
      final source = first.sources.single as ProgressiveAudioSource;
      expect(source.uri.toString(), file.storageUri);
      expect(editedDownloadSourcePin(source),
          musicDownloadFileFingerprint(file, stamp));
      stamp = 'b' * 64;
      final next = (await resolve())!;
      expect(samePreparedAudioSource(first, next), isFalse);
      diskDigest = 'd' * 64;
      await expectLater(resolve(), throwsStateError);
    });
  }

  for (final hasProvenance in [true, false]) {
    test(
        'explicit legacy edits use only a recorded output digest (provenance=$hasProvenance)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final song = await savedAudio();
      final source = db.getDownloadByVideoId(song.videoId)!;
      final cutListHash = 'f' * 64;
      final legacy = source.copyWith(
          musicMetadata: explicitFile.musicMetadata,
          folderUri: 'content://documents/tree/music',
          storageUri: explicitFile.storageUri,
          sponsorEditSignature: cutListHash,
          playbackProvenance: hasProvenance ? source.playbackProvenance : null);
      await db.upsertDownload(legacy);
      const storage = MethodChannel('videre/download_storage');
      final digests = <String?>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        final row = (call.arguments['files'] as List).single as Map;
        digests.add(row['expectedSha256'] as String?);
        return {
          legacy.videoId: {'identity': 'a' * 64, 'byteLength': 4}
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      final plan = await resolveAudioPlaybackSources(
          video: explicitSong(legacy),
          offlineVideo: null,
          sessionId: 'legacy-edit',
          isCurrent: () => true);
      expect((plan!.sources.single as ProgressiveAudioSource).uri.toString(),
          legacy.storageUri);
      expect(
          digests, [hasProvenance ? source.playbackProvenance!.sha256 : null]);
    });
  }

  for (final document in [true, false]) {
    test(
        'explicit Music download resolves one progressive file without an account (SAF=$document)',
        () async {
      final file =
          document ? explicitFile : explicitFile.copyWith(storageUri: null);
      final expected = document
          ? Uri.parse(file.storageUri!)
          : Uri.file(await file.effectivePath);
      await db.upsertDownload(file);
      final video = explicitSong(file);
      final originalDb = db;
      final observed = _HeldServerDb(originalDb)..selected.complete(preferred);
      db = observed;
      try {
        Future<AudioPlaybackSources?> resolve() => resolveAudioPlaybackSources(
            video: video,
            offlineVideo: null,
            sessionId: 'explicit',
            skipDownload: true,
            isCurrent: () => true);
        final plan = (await resolve())!;
        final source = plan.sources.single as ProgressiveAudioSource;
        expect(source.uri, expected);
        expect(source.headers, isNull);
        expect(source.mediaCompanions, isNull);
        expect(source.playbackCache, isNull);
        expect(plan.menuRoute, isNull);
        expect(plan.playbackRoute, isNull);
        expect(plan.qualities, isEmpty);
        await originalDb.upsertDownload(file.copyWith(accountId: 'other'));
        await expectLater(resolve(), throwsStateError);
        expect(observed.requested.isCompleted, isFalse);
      } finally {
        db = originalDb;
      }
    });
  }

  test('seek during final downloaded file verification reaches playback',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final file =
        explicitFile.copyWith(folderUri: 'content://documents/tree/music');
    await db.upsertDownload(file);
    final stamp = 'a' * 64;
    final native = _NativeAudio();
    final verifying = Completer<void>();
    final available = Completer<void>();
    const storage = MethodChannel('videre/download_storage');
    messenger.setMockMethodCallHandler(storage, (call) async {
      expect(call.method, 'probeMusicFiles');
      if (native.sources.isNotEmpty) {
        if (!verifying.isCompleted) verifying.complete();
        await available.future;
      }
      return {
        file.videoId: {'identity': stamp, 'byteLength': 4}
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    final song = explicitSong(file).copyWith(
        explicitMusicDownload: musicDownloadFileFingerprint(file, stamp));
    final audio = create(native, video: song);
    final load = audio.playVideo(false, startAt: const Duration(seconds: 10));
    await verifying.future.timeout(const Duration(seconds: 2));
    audio.seek(const Duration(seconds: 60));
    available.complete();
    await load;
    expect(native.nativePosition, const Duration(seconds: 60));
  });

  test('explicit Music download retries the local file after a native error',
      () async {
    await db.upsertDownload(explicitFile);
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native, video: explicitSong(explicitFile));
    await audio.playVideo(false, startAt: const Duration(seconds: 21));
    expect(native.sources, hasLength(1));
    expect(player.events.last.state, MediaState.error);
    final reloaded = audio.stream
        .firstWhere((state) => !state.loading && state.error == null);
    audio.handleCommand(const MediaCommand(MediaCommandType.play));
    await reloaded.timeout(const Duration(seconds: 5));
    expect(native.sources, hasLength(2));
    expect(
        native.sources
            .cast<ProgressiveAudioSource>()
            .map((s) => s.uri.toString()),
        everyElement(explicitFile.storageUri));
    expect(retryService.metadataCalls, 0);
    expect(retryService.retryCalls, 0);
    expect(player.refreshCalls, 0);
    expect(player.musicAudioQuality, isNull);
  });

  for (final (scenario, repeat, hasNext, sleepAtEnd, autoplay) in [
    ('automatic advance', PlayerRepeat.noRepeat, true, false, true),
    ('repeat one', PlayerRepeat.repeatOne, true, false, true),
    ('single song', PlayerRepeat.repeatAll, false, false, true),
    ('sleep at end', PlayerRepeat.noRepeat, true, true, true),
    ('autoplay disabled', PlayerRepeat.noRepeat, true, false, false),
  ]) {
    test('stalled offline Music with $scenario', () async {
      final advances = hasNext &&
          autoplay &&
          !sleepAtEnd &&
          repeat != PlayerRepeat.repeatOne;
      player.audioSession = await AudioSession.instance;
      app_main.mediaHandler = MediaHandler(player);
      await settings.setAutoplayQueue(autoplay);
      await settings.setRepeatMode(repeat);
      final first = explicitFile.copyWith(
          profileId: db.profileId, queueEntryId: '${explicitFile.videoId}#2');
      final second = first.copyWith(
          videoId: 'next-local-song',
          queueEntryId: 'next-local-song#3',
          storageUri: 'content://documents/music/next.webm');
      await db.upsertDownload(first);
      await db.upsertDownload(second);
      final native = _NativeAudio();
      player.emit(player.state.copyWith(
          isHidden: false,
          offlineCurrentlyPlaying: first,
          offlineVideos: [first, if (hasNext) second],
          playQueue: ListQueue.of([if (hasNext) playbackQueueId(second)])));
      final audio = _Audio(
          AudioPlayerState(offlineVideo: first), player, settings, native);
      players.add(audio);
      await audio.playVideo(true);
      expect(native.nativePlaying, isTrue);
      if (sleepAtEnd) {
        player.sleepAtEndOfTrack();
        expect(player.state.hasTimer, isTrue);
      }

      for (final sample in [
        _progress(0, 10),
        _progress(2, 12),
        for (var time = 4; time <= 24; time += 2) _progress(time, 12),
      ]) {
        native.progressSamples.add(sample);
        await audio.checkForStalledPlayback();
      }
      expect(native.nativePlaying, !advances);
      if (advances && player.state.currentQueueId != playbackQueueId(second)) {
        await player.stream
            .firstWhere(
                (state) => state.currentQueueId == playbackQueueId(second))
            .timeout(const Duration(seconds: 5));
      }
      expect(player.state.currentQueueId,
          playbackQueueId(advances ? second : first));
      expect(native.sources, hasLength(1));
      if (advances) {
        final command = player.state.mediaCommand!;
        expect(command.type, MediaCommandType.switchToOfflineVideo);
        final ready = audio.stream.firstWhere((state) =>
            state.offlineVideo?.videoId == second.videoId &&
            !state.loading &&
            native.nativePlaying);
        audio.handleCommand(command);
        await ready.timeout(const Duration(seconds: 5));
        expect(native.sources, hasLength(2));
        expect((native.sources.last as UriAudioSource).uri.toString(),
            second.storageUri);
        final notification = await app_main.mediaHandler.mediaItem
            .firstWhere((item) => item?.id == playbackQueueId(second))
            .timeout(const Duration(seconds: 5));
        expect(notification?.artist, second.musicMetadata!.artist);
      }
      expect(player.state.hasTimer, sleepAtEnd);
      expect(audio.state.error, isNull);
      expect(player.refreshCalls, 0);
      expect(retryService.metadataCalls, 0);
      expect(retryService.retryCalls, 0);
    });
  }

  for (final offline in [false, true]) {
    test(
        'explicit Music download withdrawn during native setup stays silent (offline queue=$offline)',
        () async {
      await db.upsertDownload(explicitFile);
      final loading = Completer<void>();
      final gate = Completer<void>();
      final native = _NativeAudio()
        ..loadGate = gate
        ..onLoad = loading.complete;
      final audio = offline
          ? create(native,
              offlineVideo: explicitFile.copyWith(
                  explicitMusicDownload:
                      musicDownloadFingerprint(explicitFile)))
          : create(native, video: explicitSong(explicitFile));
      final opening = audio.playVideo(offline, startAt: Duration.zero);
      await loading.future.timeout(const Duration(seconds: 5));
      await db.deleteDownload(explicitFile);
      gate.complete();
      await opening;
      expect(native.playCalls, 0);
      expect(native.sources, hasLength(1));
      expect(player.events.last.state, MediaState.error);
      await db.upsertDownload(explicitFile.copyWith(accountId: 'replacement'));
      await audio.playVideo(offline, startAt: Duration.zero);
      expect(native.sources, hasLength(1));
      expect(native.playCalls, 0);
      expect(player.events.last.state, MediaState.error);
      expect(retryService.metadataCalls, 0);
      expect(retryService.retryCalls, 0);
      expect(player.refreshCalls, 0);
    });
  }

  test('unavailable saved audio tries the original network source once',
      () async {
    final video = await savedAudio();
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native, video: video);
    await audio.playVideo(false, startAt: const Duration(seconds: 21));
    expect(native.sources, hasLength(2));
    expect((native.sources.first as UriAudioSource).uri.scheme, 'file');
    expect((native.sources.last as UriAudioSource).uri.path, '/saved-audio');
    expect(retryService.metadataCalls, 0);
    expect(player.refreshCalls, 0);
    expect(retryService.retryCalls, 0);
  });

  test('saved-only audio lazily loads real metadata after a failed local open',
      () async {
    final remote = await savedAudio();
    final local = (await prepareDownloadedPlaybackVideo(
        database: db,
        video: Video(videoId: remote.videoId),
        server: preferred,
        audioOnly: true,
        isCurrent: () => true))!;
    expect(local.downloadPlaybackOnly, isTrue);
    expect(local.adaptiveFormats, isNull);
    player.refreshedVideo = remote;
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native, video: local);
    await audio.playVideo(false, startAt: const Duration(seconds: 21));
    expect(player.refreshCalls, 1);
    expect(native.sources, hasLength(2));
    expect((native.sources.first as UriAudioSource).uri.scheme, 'file');
    expect((native.sources.last as UriAudioSource).uri.path, '/saved-audio');
    expect(native.sourcePositions, everyElement(const Duration(seconds: 21)));
  });

  test('parent selects a compatible saved song before fetching metadata',
      () async {
    final saved = await savedAudio();
    final sparse = Video(videoId: saved.videoId);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null)
            .copyWith(isAudio: true, isHidden: false, videos: [sparse]),
        settings);
    controller.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(controller);
    try {
      await controller.switchToVideo(sparse,
          startAt: const Duration(seconds: 21));
      expect(retryService.metadataCalls, 0);
      expect(controller.state.currentlyPlaying?.downloadPlaybackOnly, isTrue);
      expect(controller.state.currentlyPlaying?.formatStreams, isNull);
      expect(controller.state.currentlyPlaying?.adaptiveFormats, isNull);
      expect(controller.state.offlineCurrentlyPlaying, isNull);
      expect(controller.state.videos.single.videoId, sparse.videoId);
    } finally {
      await controller.close();
    }
  });

  for (final initiallyPlaying in [true, false]) {
    test(
        'a backward Music seek uses the mounted decoder, playing=$initiallyPlaying',
        () async {
      const start = Duration(milliseconds: 87840);
      const target = Duration(milliseconds: 32115);
      final video = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final controller = _MediaSessionPlayer(
          PlayerState.init([video]).copyWith(
              isAudio: true,
              isHidden: false,
              currentlyPlaying: video,
              position: start),
          settings);
      controller.audioSession = await AudioSession.instance;
      final handler = app_main.mediaHandler = MediaHandler(controller);
      final native = _NativeAudio();
      final audio =
          _Audio(AudioPlayerState(video: video), controller, settings, native);
      final commands = controller.stream
          .map((s) => s.mediaCommand)
          .distinct()
          .listen((command) {
        if (command != null) audio.handleCommand(command);
      });
      try {
        await audio.playVideo(false, startAt: start);
        if (!initiallyPlaying) await handler.pause();
        await _flush();
        expect(native.position, start);
        expect(native.playing, initiallyPlaying);
        expect(native.seeks, isEmpty);
        final source = native.sources.single;
        final transport =
            (native.playCalls, native.pauseCalls, native.stopCalls);
        await handler.seek(target);
        expect(controller.state.position, target);
        await Future<void>.delayed(Duration.zero);
        expect(native.seeks, [target]);
        expect(native.position, target);
        expect(native.sources.single, same(source));
        expect(native.disposed, isFalse);
        expect(
            (native.playCalls, native.pauseCalls, native.stopCalls), transport);
        expect(native.playing, initiallyPlaying);
        expect(controller.state.isPlaying, initiallyPlaying);
        expect(retryService.metadataCalls, 0);
      } finally {
        await commands.cancel();
        await audio.close();
        await controller.close();
      }
    });
  }

  test('a pending player switch supersedes ordinary audio while detaching EQ',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    final staleLoad = audio.playVideo(false);

    // The new selection is waiting for metadata before notifying this decoder.
    player.requestedSwitches++;
    await staleLoad;

    expect(native.sources, isEmpty);
    expect(player.events, isEmpty);

    await audio.playVideo(false);
    expect(native.sources, hasLength(1));
  });

  Future<StreamController<NetworkRouteSnapshot>> observeAudioNetwork() async {
    final routes = StreamController<NetworkRouteSnapshot>.broadcast(sync: true);
    final observation = PlaybackNetworkHandoff(
        changes: routes.stream,
        readRoute: () async => const NetworkRouteSnapshot(
            routeId: 'wifi',
            online: true,
            ready: true,
            blocked: false,
            transports: {'wifi'},
            revision: 1),
        evidenceWait: Duration.zero,
        settleDuration: Duration.zero,
        settleWindow: const Duration(milliseconds: 15));
    player.networkHandoff = observation;
    await _flush();
    observation.begin(player.decoderNetworkPlaybackOccurrence);
    addTearDown(() async {
      observation.dispose();
      await routes.close();
    });
    return routes;
  }

  const mobileRoute = NetworkRouteSnapshot(
      routeId: 'cell',
      online: true,
      ready: true,
      blocked: false,
      transports: {'cellular'},
      revision: 2);
  const offlineRoute = NetworkRouteSnapshot(
      routeId: null,
      online: false,
      ready: false,
      blocked: false,
      transports: {},
      revision: 2);
  PlayerException interruptedConnection() =>
      PlayerException(2001, 'Network interrupted', 0,
          backendRetryable: true, networkTransportFailure: true);

  test('Listen startup refreshes the same instance after a route handoff',
      () async {
    final routes = await observeAudioNetwork();
    final original = _video('first', preferred);
    final fresh = original
        .copyWith(adaptiveFormats: [_adaptive('${preferred.url}/fresh')]);
    player.networkRefreshedVideo = fresh;
    final native = _NativeAudio()..errors.add(interruptedConnection());
    final audio = create(native, video: original);
    native.onLoad = () {
      if (native.sources.length == 1) routes.add(mobileRoute);
    };
    const initial = Duration(seconds: 12);
    await audio.playVideo(false, startAt: initial);
    expect(player.networkRefreshCalls, 1);
    expect(retryService.retryCalls, 0);
    expect(player.refreshCalls, 0);
    expect((native.sources.last as UriAudioSource).sourceUrl,
        '${preferred.url}/fresh');
    expect(native.sourcePositions, [initial, initial]);
    expect(native.nativePlaying, isTrue);
  });

  test(
      'Listen resumes the mounted occurrence at its playhead on network change',
      () async {
    final routes = await observeAudioNetwork();
    final original = _video('first', preferred);
    player.networkRefreshedVideo = original
        .copyWith(adaptiveFormats: [_adaptive('${preferred.url}/fresh')]);
    final native = _NativeAudio();
    final audio = create(native, video: original);
    player.emit(
        player.state.copyWith(videos: [original, _video('next', preferred)]));
    await audio.playVideo(false);
    final queueId = player.state.currentQueueId;
    const position = Duration(seconds: 23);
    native.nativePosition = position;
    routes.add(mobileRoute);
    audio.onPlaybackError(interruptedConnection());
    audio.onPlaybackError(interruptedConnection());
    await _flush();
    expect(player.networkRefreshCalls, 1);
    expect(retryService.retryCalls, 0);
    expect(player.refreshCalls, 0);
    expect(native.sourcePositions.last, position);
    expect(player.state.currentQueueId, queueId);
    expect(native.nativePlaying, isTrue);
  });

  test(
      'offline Listen interruption retains the occurrence without backend retry',
      () async {
    final routes = await observeAudioNetwork();
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    final queueId = player.state.currentQueueId;
    const position = Duration(seconds: 27);
    native.nativePosition = position;
    routes.add(offlineRoute);
    audio.onPlaybackError(interruptedConnection());
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await _flush();
    expect(player.networkRefreshCalls, 0);
    expect(player.refreshCalls, 0);
    expect(retryService.retryCalls, 0);
    expect(player.playbackFailureReason, PlaybackFailureReason.networkOffline);
    expect(player.state.currentQueueId, queueId);
    expect(audio.state.audioPosition, position);
    expect(native.nativePlaying, isFalse);
  });

  test('Pause during a network handoff does not reopen the decoder', () async {
    final routes = await observeAudioNetwork();
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    routes.add(offlineRoute);
    audio.onPlaybackError(interruptedConnection());
    await _flush();
    audio.pause();
    routes.add(const NetworkRouteSnapshot(
        routeId: 'cell',
        online: true,
        ready: true,
        blocked: false,
        transports: {'cellular'},
        revision: 3));
    await _flush();
    expect(player.networkRefreshCalls, 0);
    expect(player.refreshCalls, 0);
    expect(native.sources, hasLength(1));
    expect(native.nativePlaying, isFalse);
  });

  test('background Music handoff honors the automatic reconnect setting',
      () async {
    final routes = await observeAudioNetwork();
    final original = _video('music', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final native = _NativeAudio();
    final audio = create(native, video: original);
    await audio.playVideo(false);
    await settings.setMusicAutoReconnect(false);
    player.emit(player.state.copyWith(isHidden: true));
    routes.add(mobileRoute);
    audio.onPlaybackError(interruptedConnection());
    await _flush();
    expect(player.networkRefreshCalls, 0);
    expect(player.refreshCalls, 0);
    expect(retryService.retryCalls, 0);
    expect(native.sources, hasLength(1));
    expect(native.nativePlaying, isFalse);
    expect(player.playbackFailureReason,
        PlaybackFailureReason.temporaryStreamFailure);
  });

  test('HTTP/backend failures are unchanged by unrelated network evidence',
      () async {
    final routes = await observeAudioNetwork();
    final original = _video('first', preferred);
    player.refreshedVideo = original.copyWith(
        adaptiveFormats: [_adaptive('${preferred.url}/ordinary-refresh')]);
    final native = _NativeAudio();
    final audio = create(native, video: original);
    await audio.playVideo(false);
    routes.add(mobileRoute);
    audio.onPlaybackError(_retryable());
    await _flush();
    expect(player.networkRefreshCalls, 0);
    expect(player.refreshCalls, 1);
    expect((native.sources.last as UriAudioSource).sourceUrl,
        '${preferred.url}/ordinary-refresh');
  });

  test('typed load failure retries with effective headers without saving them',
      () async {
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native);
    await audio.playVideo(false, startAt: const Duration(seconds: 12));

    expect(retryService.retryCalls, 1);
    expect(player.state.requestedBackend?.label, 'Second');
    expect(native.sources, hasLength(2));
    final first = native.sources.first as UriAudioSource;
    final second = native.sources.last as UriAudioSource;
    expect(first.headers, preferred.headersForUrl(first.uri.toString()));
    expect(first.headers?['Cookie'], contains('ROUTE=0'));
    expect(second.headers?['Cookie'], contains('ROUTE=1'));
    expect(second.headers?['Cookie'], contains('login=kept'));
    expect(second.headers?['X-Instance'], 'kept');
    expect(native.sourcePositions,
        [const Duration(seconds: 12), const Duration(seconds: 12)]);
    expect(native.nativePlaying, isTrue);
    final effectiveServer = audio.state.video!.backendPlayback!.server;
    expect(
        second.headers, effectiveServer.headersForUrl(second.uri.toString()));
    expect(second.headers?[gatewayContextHeader], isNotEmpty);
    expect(effectiveServer.customHeaders,
        {'Cookie': 'login=kept; ROUTE=1', 'X-Instance': 'kept'});
    expect(
        effectiveServer.customHeaders, isNot(contains(gatewayContextHeader)));
    expect((await db.getCurrentlySelectedServer()).customHeaders,
        preferred.customHeaders);
    expect(player.events.where((event) => event.state == MediaState.error),
        isEmpty);
    expect(
        player.events
            .where((event) => event.type == MediaEventType.backendRetry),
        hasLength(1));
  });

  test('recovered audio metadata survives a decoder remount', () async {
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native);
    await audio.playVideo(false);
    final recovered = audio.state.video!;
    expect(player.state.currentlyPlaying, same(recovered));
    await audio.close();
    players.remove(audio);
    player.switchAudio(false);
    player.switchAudio(true);
    final replacementNative = _NativeAudio();
    final replacement =
        create(replacementNative, video: player.state.currentlyPlaying);
    await replacement.playVideo(false);
    expect(
        (replacementNative.sources.single as UriAudioSource).headers?['Cookie'],
        contains('ROUTE=1'));
    expect(retryService.retryCalls, 1);
  });

  for (final processing in [ProcessingState.completed, ProcessingState.ready]) {
    test('retired Listen $processing cannot act on Watch for the same video',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false, startAt: const Duration(seconds: 12));
      final selected = player.state.currentlyPlaying;
      native.nativeProcessingState = processing;
      native.nativePlaying = false;
      final event = native_audio.PlayerState(false, processing);

      player.switchAudio(false);
      expect(player.state.isAudio, isFalse);
      player.events.clear();
      audio.onStateStreamChange(event);

      expect(player.state.currentlyPlaying, same(selected));
      expect(player.events, isEmpty);
      expect(native.sources, hasLength(1));

      // Retained playback still delivers the event if it owns the active mode.
      player.switchAudio(true);
      expect(player.state.isAudio, isTrue);
      audio.onStateStreamChange(event);
      if (processing == ProcessingState.completed) {
        expect(player.events.single.state, MediaState.completed);
      } else {
        expect(player.events.last.type, MediaEventType.pause);
      }
      expect(native.sources, hasLength(1));
    });
  }

  test('audio backend recovery retains music catalog labels', () async {
    retryService.stripMusicMetadata = true;
    const music =
        MusicMetadata(title: 'Song', artist: 'Artist', album: 'Album');
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native,
        video: _video('song', preferred).copyWith(musicMetadata: music));
    await audio.playVideo(false, startAt: Duration.zero);
    expect(audio.state.video!.musicMetadata, music);
    expect(audio.state.video!.title, 'Song');
    expect(audio.state.video!.author, 'Artist');
    expect(player.state.currentlyPlaying!.musicMetadata!.album, 'Album');
  });

  test('midstream standard Invidious audio refreshes the same admitted route',
      () async {
    final source = _video('song', preferred).copyWith(
        backendPlayback: null,
        playbackConnection: BackendPlayback(preferred),
        playbackSourceId: Object(),
        queueEntryId: 'song-occurrence');
    final native = _NativeAudio();
    final audio = create(native, video: source);
    await audio.playVideo(false, startAt: const Duration(seconds: 12));
    native.nativePosition = const Duration(seconds: 80);
    native.progressSamples.add(_progress(2, 37));
    player.refreshedVideo =
        source.copyWith(playbackSourceId: Object(), formatStreams: [
      FormatStream('${preferred.url}/fresh.mp4', '18', 'video/mp4', 'medium',
          'mp4', 'h264', '360p', '360p', '640x360')
    ]);
    audio.onPlaybackError(_retryable());
    audio.onPlaybackError(_retryable());
    await _flush();

    expect(player.refreshCalls, 1);
    expect(retryService.retryCalls, 0);
    expect(native.sources, hasLength(2));
    expect(native.sourcePositions.last, const Duration(seconds: 37));
    expect((native.sources.last as UriAudioSource).uri.path, '/fresh.mp4');
    expect(audio.state.video!.queueEntryId, 'song-occurrence');
    expect(audio.state.video!.backendPlayback, isNull);
    expect(native.nativePlaying, isTrue);
  });

  for (final (midstream, status, expectBackup) in [
    (true, 500, true),
    (true, 429, false),
    (false, 408, true),
    (false, 403, false),
  ]) {
    test('audio recovery handles metadata $status (midstream=$midstream)',
        () async {
      final source = _video('songtest001', preferred).copyWith(
          backendPlayback: midstream ? null : BackendPlayback(preferred),
          playbackConnection: BackendPlayback(preferred),
          playbackSourceId: Object(),
          queueEntryId: 'song-occurrence',
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final target = await enableBackup(source);
      final native = _NativeAudio();
      player.emit(player.state.copyWith(isHidden: false));
      final audio = create(native, video: source);
      final error = InvidiousServiceError('Audio metadata request failed',
          statusCode: status);
      if (midstream) {
        await audio.playVideo(false);
        player.refreshError = error;
        native.progressSamples.add(_progress(2, 37));
        final recovered = audio.stream.firstWhere((state) => !state.loading);
        audio.onPlaybackError(_retryable());
        await recovered.timeout(const Duration(seconds: 5));
      } else {
        retryService.backendRetryError = error;
        native.errors.add(_retryable());
        await audio.playVideo(false, startAt: const Duration(seconds: 37));
      }

      expect(player.refreshCalls, midstream ? 1 : 0);
      expect(retryService.retryCalls, midstream ? 0 : 1);
      expect(retryService.instanceFallbackCalls, expectBackup ? 1 : 0);
      expect(
          native.sources.map((source) => (source as UriAudioSource).uri.origin),
          [preferred.url, if (expectBackup) target.url]);
      expect(native.nativePlaying, expectBackup);
      if (expectBackup) {
        expect(native.sourcePositions.last, const Duration(seconds: 37));
        expect(audio.state.video?.queueEntryId, source.queueEntryId);
      }
    });
  }

  for (final (scenario, automatic, retries, useBackup, readyBackend, status)
      in [
    ('same instance', true, 2, false, '2', 200),
    ('native 404', true, 2, false, '2', 200),
    ('native 410 before backup', true, 2, true, null, 200),
    ('native 404 and missing backup', true, 2, true, null, 200),
    ('native 404 and next backup', true, 2, true, null, 200),
    ('disabled', false, 2, false, null, 200),
    ('exhausted', true, 1, false, null, 200),
    ('metadata outage', true, 1, false, null, 503),
    ('before backup', true, 2, true, null, 200),
    ('cooldown', true, 2, true, null, 429),
    ('recovery in progress', true, 2, false, null, 200),
  ]) {
    test('missing Music audio uses the allowed routes ($scenario)', () async {
      final previousCatalog = musicCatalogService;
      final catalog = _MissingMusicCatalog();
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      final selector = BackendSelector(
          'ROUTE',
          const [
            BackendOption('0', 'First'),
            BackendOption('1', 'Second'),
            BackendOption('2', 'Third'),
          ],
          automaticFallback: automatic);
      final primary = selector.withSelection(preferred, '0');
      const backup = Server(id: 'music-backup', url: 'https://backup.example');
      const nextBackup = Server(id: 'next-backup', url: 'https://next.example');
      final secondBackup = scenario == 'native 404 and next backup';
      final backupMissing =
          secondBackup || scenario == 'native 404 and missing backup';
      await db.upsertServer(primary);
      await db.useServer(primary);
      await db.upsertServer(backup);
      if (secondBackup) await db.upsertServer(nextBackup);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(primary),
              backups: [
                if (useBackup) InstanceActivityPreferences.choiceId(backup),
                if (secondBackup)
                  InstanceActivityPreferences.choiceId(nextBackup),
              ]));
      final route = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      final backend = BackendPlayback(primary,
          activityRoute: route, backendRetries: retries);
      final busy = scenario == 'recovery in progress';
      if (busy) {
        expect(backend.acquireRecovery(), isTrue);
        addTearDown(backend.releaseRecovery);
      }
      const id = 'emptysong01';
      const music = MusicMetadata(title: 'Original song', artist: 'Artist');
      final missingStatus = switch (scenario) {
        'native 404' ||
        'native 404 and missing backup' ||
        'native 404 and next backup' =>
          404,
        'native 410 before backup' => 410,
        _ => null,
      };
      final original = _video(id, primary);
      final source = original.copyWith(
          formatStreams:
              missingStatus == null ? const [] : original.formatStreams,
          backendPlayback: backend,
          playbackConnection: backend,
          playbackSourceId: Object(),
          queueEntryId: 'original-occurrence',
          musicMetadata: music);
      final requests = <(String, String?)>[];
      final client = MockClient((request) async {
        final origin = request.url.origin;
        final choice = requestCookieValue(request.headers, 'ROUTE');
        const json = {'content-type': 'application/json'};
        expect(request.url.path, '/api/v1/videos/$id');
        requests.add((origin, choice));
        if (backupMissing && origin == backup.url ||
            secondBackup && origin == primary.url) {
          return http.Response('{"error":"Video unavailable"}', 404,
              headers: json, request: request);
        }
        if (status != 200) {
          return http.Response('{"error":"Metadata unavailable"}', status,
              headers: {...json, if (status == 429) 'retry-after': '30'},
              request: request);
        }
        return http.Response(
            jsonEncode(Video(videoId: id, isListed: true, adaptiveFormats: [
              if (origin == backup.url ||
                  origin == nextBackup.url ||
                  (readyBackend != null && choice == readyBackend))
                _adaptive('$origin/audio.m4a'),
            ], formatStreams: const []).toJson()),
            200,
            headers: json,
            request: request);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      player.emit(player.state.copyWith(isHidden: false));
      player.playlistTraversal = status == 503;
      final native = _NativeAudio();
      if (missingStatus != null) {
        native.errors.add(PlayerException(
            2004, 'Response code: $missingStatus', 0,
            uploadUnavailable: true));
      }
      final audio = create(native, video: source);
      const position = Duration(seconds: 21);
      await audio.playVideo(false, startAt: position);

      expect(requests, [
        if (automatic && !busy) (primary.url, '1'),
        if (status == 503) (primary.url, '1'),
        if (automatic && !busy && retries > 1 && status == 200)
          (primary.url, '2'),
        if (useBackup && status == 200) (backup.url, null),
        if (secondBackup) (nextBackup.url, null),
      ]);
      final ready = status == 200 &&
          (readyBackend != null || useBackup && !backupMissing || secondBackup);
      expect(native.nativePlaying, ready);
      if (ready) {
        expect(native.sourcePositions,
            [if (missingStatus != null) position, position]);
        expect(audio.state.video?.musicMetadata, music);
        expect(audio.state.video?.queueEntryId, source.queueEntryId);
        expect(audio.state.video?.videoId, id);
      }
      final searched = !ready && !busy && status == 200;
      expect(catalog.originals, hasLength(searched ? 1 : 0));
      expect(player.unavailableOccurrences, isEmpty);
      if (searched) {
        expect(catalog.originals.single.musicMetadata, music);
        expect(catalog.originals.single.queueEntryId, source.queueEntryId);
        expect(catalog.originals.single.videoId, id);
      }
      expect(
          selector.selectedValue(await db.getCurrentlySelectedServer()), '0');
    });
  }

  for (final blocked in [false, true]) {
    test(
        'terminal trace preserves ${blocked ? "blocked origin" : "no rendition"} after HTTP 200',
        () async {
      const id = 'emptysong01';
      final statuses = <int>[];
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/videos/$id');
        statuses.add(200);
        return http.Response(
            jsonEncode(Video(videoId: id, isListed: true, adaptiveFormats: [
              if (blocked) _adaptive('https://unapproved.example/audio')
            ], formatStreams: const []).toJson()),
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      final catalog = _MissingMusicCatalog();
      final originalCatalog = musicCatalogService;
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = originalCatalog);
      final rows = <String>[];
      final trace = MusicPlaybackTrace(permitted: () => true, write: rows.add);
      final details = await trace.run(() => service.getMusicVideo(id));
      final video = details.copyWith(
          musicMetadata:
              const MusicMetadata(title: 'Fixture', artist: 'Artist'));
      final controller = _MediaSessionPlayer(
          PlayerState.init(null).copyWith(
              isAudio: true,
              isHidden: false,
              videos: [video],
              currentlyPlaying: video),
          settings)
        ..observedTrace = trace;
      app_main.mediaHandler = MediaHandler(controller);
      final native = _NativeAudio();
      final audio =
          _Audio(AudioPlayerState(video: video), controller, settings, native);
      try {
        await audio.playVideo(false);
        expect(native.sources, isEmpty);
        expect(statuses, blocked ? [200] : [200, 200, 200]);
        final finalRow = rows.where((row) => row.contains('outcome=')).single;
        expect(finalRow, contains('outcome=failed'));
        expect(finalRow,
            contains(blocked ? 'fault=blockedOrigin' : 'fault=noRendition'));
        expect(rows.join(), isNot(contains('missingRecording')));
      } finally {
        await audio.close();
        await controller.close();
      }
    });
  }

  for (final (primaryEmpty, firstBackup, lastHasAudio) in [
    (false, 'empty', true),
    (false, 'blocked host', true),
    (true, 'empty', true),
    (true, 'blocked host', true),
    (true, 'private recording', true),
    (true, 'empty', false),
    (true, 'incomplete metadata', true),
    (true, 'incomplete metadata', false),
    (true, 'both incomplete', false),
  ]) {
    test(
        'Music tries backups for empty audio '
        '(primary empty=$primaryEmpty, first backup=$firstBackup, '
        'playable final backup=$lastHasAudio)', () async {
      final previousCatalog = musicCatalogService;
      final catalog = _MissingMusicCatalog();
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      const first = Server(id: 'first-backup', url: 'https://first.example');
      const next = Server(id: 'next-backup', url: 'https://next.example');
      await db.upsertServer(first);
      await db.upsertServer(next);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(backups: [
            InstanceActivityPreferences.choiceId(first),
            InstanceActivityPreferences.choiceId(next),
          ]));
      final plan = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      const id = 'songtest001';
      final loaded = _video(id, preferred);
      final source = loaded.copyWith(
          backendPlayback: null,
          formatStreams: primaryEmpty ? const [] : loaded.formatStreams,
          playbackConnection:
              BackendPlayback(plan.primary, activityRoute: plan),
          playbackSourceId: Object(),
          queueEntryId: 'song-occurrence',
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final requests = <String>[];
      final client = MockClient((request) async {
        const headers = {'content-type': 'application/json'};
        if (request.url.path != '/api/v1/videos/$id') {
          return http.Response('[]', 200, headers: headers, request: request);
        }
        final origin = request.url.origin;
        requests.add(origin);
        final incomplete = firstBackup == 'both incomplete' ||
            origin == first.url && firstBackup == 'incomplete metadata';
        final audio = [
          if (origin == next.url && lastHasAudio)
            _adaptive('$origin/audio.mp4'),
          if (origin == first.url && firstBackup == 'blocked host')
            _adaptive('https://unapproved.example/audio.mp4'),
        ];
        return http.Response(
            jsonEncode(Video(
                videoId: id,
                title: origin == first.url && firstBackup == 'private recording'
                    ? Video.privatePlaceholderTitle
                    : null,
                isListed: true,
                lengthSeconds: incomplete ? 0 : null,
                dashUrl: incomplete ? '$origin/api/manifest/dash/id/$id' : null,
                adaptiveFormats: audio,
                formatStreams: const []).toJson()),
            200,
            headers: headers,
            request: request);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});

      final native = _NativeAudio();
      if (!primaryEmpty) native.errors.add(_retryable());
      player.emit(player.state.copyWith(isHidden: false));
      final audio = create(native, video: source);
      const position = Duration(seconds: 37);
      await audio.playVideo(false, startAt: position);

      final reachesLast = const {
        'empty',
        'incomplete metadata',
        'both incomplete'
      }.contains(firstBackup);
      expect(requests, [first.url, if (reachesLast) next.url]);
      expect(native.nativePlaying, reachesLast && lastHasAudio);
      expect(
          catalog.originals.map((video) => video.playbackConnection?.server),
          primaryEmpty && firstBackup == 'empty' && !lastHasAudio
              ? [plan.primary]
              : isEmpty);
      if (firstBackup.contains('incomplete') && !lastHasAudio) {
        expect(player.playbackFailureReason,
            PlaybackFailureReason.temporaryStreamFailure);
        expect(player.recordingPlaybackFailure?.instance?.url, next.url);
        expect(player.recordingPlaybackFailure?.webPlayerVideoId,
            firstBackup == 'both incomplete' ? id : isNull);
      }
      if (reachesLast && lastHasAudio) {
        expect(
            native.sources
                .cast<UriAudioSource>()
                .map((source) => source.uri.origin),
            [if (!primaryEmpty) preferred.url, next.url]);
        expect(native.sourcePositions.last, position);
        expect(audio.state.video?.playbackConnection?.server, next);
      }
    });
  }

  test(
      'Music backup waits for native readiness after same-instance alternatives',
      () async {
    expect(MusicStartupMeasurements.start(), isTrue);
    addTearDown(MusicStartupMeasurements.stop);
    player.startupTrace = MusicPlaybackTrace();
    final source = _video('song', preferred).copyWith(
        isListed: true,
        playbackSourceId: Object(),
        queueEntryId: 'song-occurrence',
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final target = await enableBackup(source);
    final started = Completer<void>();
    final ready = Completer<void>();
    final native = _NativeAudio()
      ..errors.addAll([_retryable(), _retryable(), _retryable()]);
    native.onLoad = () {
      if ((native.sources.last as UriAudioSource).uri.origin == target.url) {
        native.loadGate = ready;
        started.complete();
      }
    };
    final queue = [source, _video('next', preferred)];
    player.emit(player.state.copyWith(isHidden: false, videos: queue));
    final audio = create(native, video: source);
    final playback =
        audio.playVideo(false, startAt: const Duration(seconds: 25));
    addTearDown(() {
      if (!ready.isCompleted) ready.complete();
    });
    await started.future.timeout(const Duration(seconds: 5));

    expect(retryService.retryCalls, 3);
    expect(retryService.instanceFallbackCalls, 1);
    expect(
        native.sources.map((source) => (source as UriAudioSource).uri.origin),
        [preferred.url, preferred.url, preferred.url, target.url]);
    expect(
        player.state.currentlyPlaying?.playbackConnection?.isInstanceFallback,
        isNot(true));
    expect(
        audio.state.video?.playbackConnection?.isInstanceFallback, isNot(true));
    expect(native.nativePlaying, isFalse);
    expect(PlaybackReliability.account(db, target).attempts, 0);

    final recorded = Completer<void>();
    void observeOutcome() {
      if (!recorded.isCompleted &&
          PlaybackReliability.account(db, target).attempts != 0) {
        recorded.complete();
      }
    }

    PlaybackReliability.revision.addListener(observeOutcome);
    addTearDown(
        () => PlaybackReliability.revision.removeListener(observeOutcome));
    ready.complete();
    await playback;
    await _flush();
    expect(PlaybackReliability.account(db, target).attempts, 0);
    native.progressSamples.addAll([_progress(2, 25), _progress(4, 27)]);
    await audio.checkForStalledPlayback();
    expect(PlaybackReliability.account(db, target).attempts, 0);
    expect(MusicStartupMeasurements.summary!.recoveredBy, isEmpty);
    await audio.checkForStalledPlayback();
    await recorded.future.timeout(const Duration(seconds: 5));
    expect(PlaybackReliability.account(db, target).successes, 1);
    expect(
        MusicStartupMeasurements.summary!.recoveredBy.values.single.count, 1);
    expect(PlaybackReliability.account(db, preferred).failures, 3);
    for (final index in [0, 1, 2]) {
      expect(PlaybackReliability.backend(db, preferred, index).failures, 1);
    }
    final mounted = native.sources.last as UriAudioSource;
    expect(mounted.headers?['X-Backup'], 'backup-only');
    expect(mounted.headers?['X-Instance'], isNull);
    expect(mounted.headers?['Cookie'], isNull);
    expect(native.sourcePositions.last, const Duration(seconds: 25));
    expect(player.state.currentlyPlaying, same(audio.state.video));
    expect(player.state.currentlyPlaying?.queueEntryId, source.queueEntryId);
    expect(player.state.videos, queue);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, preferred.accountId);
    expect(native.nativePlaying, isTrue);
  });

  for (final scenario in [
    'primary media refusal',
    'refusal after stream refresh',
    'backup media refusal',
    'missing backup metadata',
    'missing backup metadata (500)',
    'backup sign-in required',
    'unclassified 403',
    'gateway',
    'cooldown',
    'blocked origin',
    'unlisted',
  ]) {
    test('Music traverses saved instances after $scenario', () async {
      const first = Server(id: 'first', url: 'https://first.example');
      const second = Server(id: 'second', url: 'https://second.example');
      final primary = preferred.copyWith(gatewayEnabled: scenario == 'gateway');
      await db.upsertServer(primary);
      await db.useServer(primary);
      await db.upsertServer(first);
      await db.upsertServer(second);
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.music,
          InstanceActivityPreference(
              primaryChoice: InstanceActivityPreferences.choiceId(primary),
              backups: [first, second]
                  .map(InstanceActivityPreferences.choiceId)
                  .toList()));
      final route = await ActivityInstanceRoute.resolve(
          db, InstanceActivity.music,
          publicContent: true);
      const id = 'playsong001';
      final source = _video(id, primary).copyWith(
          isListed: scenario != 'unlisted',
          backendPlayback: null,
          playbackConnection: BackendPlayback(primary, activityRoute: route),
          playbackSourceId: Object(),
          queueEntryId: 'same-occurrence',
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final requests = <String>[];
      final client = MockClient((request) async {
        final origin = request.url.origin;
        requests.add(origin);
        expect(request.url.path, '/api/v1/videos/$id');
        const headers = {'content-type': 'application/json'};
        if (origin == first.url && scenario == 'backup sign-in required') {
          return http.Response('{"error":"Sign in required"}', 403,
              headers: headers, request: request);
        }
        if (origin == first.url &&
            scenario == 'missing backup metadata (500)') {
          return http.Response('{"error":"This video is unavailable"}', 500,
              headers: headers, request: request);
        }
        if (origin == first.url && scenario == 'missing backup metadata') {
          return http.Response('{"error":"Video unavailable"}', 404,
              headers: headers, request: request);
        }
        return http.Response(
            jsonEncode(Video(videoId: id, isListed: true, adaptiveFormats: [
              _adaptive('$origin/videoplayback'),
            ], formatStreams: const []).toJson()),
            200,
            headers: headers,
            request: request);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      player.emit(player.state.copyWith(isHidden: false));
      final native = _NativeAudio();
      final backupRefused = scenario == 'backup media refusal';
      final reconnect = scenario == 'refusal after stream refresh';
      final missing = scenario.startsWith('missing backup metadata');
      final signIn = scenario == 'backup sign-in required';
      final audio = create(native, video: source);
      const position = Duration(seconds: 21);
      if (reconnect) {
        await audio.playVideo(false);
        player.refreshedVideo = source.copyWith(playbackSourceId: Object());
        native.progressSamples.add(_progress(2, position.inSeconds));
      }
      if (backupRefused || missing || signIn) native.errors.add(_retryable());
      if (!missing && !signIn) {
        native.errors.add(PlayerException(2004, 'Response code: 403', 0,
            mediaAccessRefused: scenario != 'unclassified 403',
            mediaOriginBlocked: scenario == 'blocked origin',
            retryAfter:
                scenario == 'cooldown' ? const Duration(seconds: 30) : null));
      }
      if (reconnect) {
        final settled = audio.stream.firstWhere((state) => !state.loading);
        audio.onPlaybackError(_retryable());
        await settled.timeout(const Duration(seconds: 5));
        expect(player.refreshCalls, 1);
      } else {
        await audio.playVideo(false, startAt: position);
      }

      final next = backupRefused || missing;
      final recovered =
          next || reconnect || scenario == 'primary media refusal';
      expect(
          requests, [if (recovered || signIn) first.url, if (next) second.url]);
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.origin), [
        primary.url,
        if (reconnect) primary.url,
        if (recovered && !missing) first.url,
        if (next) second.url
      ]);
      expect(native.nativePlaying, recovered);
      if (recovered) {
        expect(native.sourcePositions.last, position);
        expect(audio.state.video?.queueEntryId, source.queueEntryId);
        expect(audio.state.video?.musicMetadata, source.musicMetadata);
      }
      expect(
          (await db.getCurrentlySelectedServer()).accountId, primary.accountId);
      expect(player.unavailableOccurrences, isEmpty);
    });
  }

  test('a refused backup stream identifies the instance that served it',
      () async {
    final source = _video('song', preferred).copyWith(
        backendPlayback: null,
        playbackConnection: BackendPlayback(preferred),
        playbackSourceId: Object(),
        queueEntryId: 'song-occurrence',
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final target = await enableBackup(source);
    final refused = PlayerException(2004, 'Response code: 403', 0);
    final native = _NativeAudio()..errors.addAll([_retryable(), refused]);
    final queue = [source, _video('next', preferred)];
    player.emit(player.state.copyWith(isHidden: false, videos: queue));
    final audio = create(native, video: source);

    await audio.playVideo(false, startAt: const Duration(seconds: 25));

    expect(
        native.sources
            .cast<UriAudioSource>()
            .map((source) => source.uri.origin),
        [preferred.url, target.url]);
    expect(native.sourcePositions.last, const Duration(seconds: 25));
    expect(native.playCalls, 0);
    expect(retryService.instanceFallbackCalls, 1);
    expect(player.state.currentlyPlaying, same(source));
    expect(player.state.videos, queue);
    final failure = player.recordingPlaybackFailure!;
    expect(failure.error, same(refused));
    expect(failure.instance?.accountId, target.accountId);
    expect(failure.stage, RecordingFailureStage.audio);
  });

  for (final marked in [true, false]) {
    test('Music does not rotate after a Nadeko HTTP 403, marked=$marked',
        () async {
      final nadeko = preferred.copyWith(url: 'https://inv.nadeko.net');
      await db.upsertServer(nadeko);
      await db.useServer(nadeko);
      final source = _video('song', nadeko).copyWith(
          queueEntryId: 'song-occurrence',
          playbackSourceId: Object(),
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      await enableBackup(source);
      final native = _NativeAudio()
        ..errors.add(PlayerException(2004, 'Response code: 403', 0,
            nadekoMediaRefused: marked));
      final audio = create(native, video: source);
      await audio.playVideo(false);
      expect(native.sources, hasLength(1));
      expect(native.playCalls, 0);
      expect(retryService.instanceFallbackCalls, 0);
      expect(
          player.recordingPlaybackFailure?.stage, RecordingFailureStage.audio);
      expect(player.playbackFailureReason,
          marked ? PlaybackFailureReason.nadekoMediaRefused : isNull);
    });
  }

  for (final pending in [true, false]) {
    test(
        'revoking profile sharing retires only the backup audio, pending=$pending',
        () async {
      final source = _video('song', preferred).copyWith(
          isListed: true,
          backendPlayback: null,
          playbackConnection: BackendPlayback(preferred),
          playbackSourceId: Object(),
          queueEntryId: 'song-occurrence',
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final primaryProfile = db.profileId;
      final shared = await db.createProfile('An authorized listener');
      final backup = await enableBackup(source, sharingProfile: shared.id);
      final started = Completer<void>();
      final ready = Completer<void>();
      addTearDown(() {
        if (!ready.isCompleted) ready.complete();
      });
      final native = _NativeAudio()..errors.add(_retryable());
      native.onLoad = () {
        if ((native.sources.last as UriAudioSource).uri.origin == backup.url) {
          if (pending) native.loadGate = ready;
          started.complete();
        }
      };
      final queue = [source, _video('next', preferred)];
      player.emit(player.state.copyWith(isHidden: false, videos: queue));
      final audio = create(native, video: source);
      const startAt = Duration(seconds: 23);
      final playback = audio.playVideo(false, startAt: startAt);
      await started.future.timeout(const Duration(seconds: 5));

      final admitted = native.sources.last as ProgressiveAudioSource;
      expect(admitted.headers?['X-Backup'], 'backup-only');
      expect(admitted.headers?['Cookie'], isNull);
      expect(
          admitted.headers?[gatewayContextHeader],
          GatewayRequestContext.forAccount(
                  shared.id, backup.accountId, backup.url)
              ?.encoded);
      expect(admitted.playbackCache, isNull);
      const advanced = Duration(seconds: 41);
      if (!pending) {
        await playback;
        expect(native.nativePlaying, isTrue);
        native.nativePosition = advanced;
      }

      await PlaybackInstanceFallback.saveSharing(
          db.forProfile(shared.id), false);
      ready.complete();
      await playback;
      await _flush();

      expect(native.stopCalls, 1);
      expect(native.disposed, isTrue);
      expect(native.nativePlaying, isFalse);
      expect(audio.audioPlayer, isNull);
      expect(audio.state.audioPosition, pending ? startAt : advanced);
      expect(player.state.videos, queue);
      expect(player.state.currentQueueId, source.queueEntryId);
      expect(retryService.instanceFallbackCalls, 1);
      expect(db.profileId, primaryProfile);
      expect((await db.getCurrentlySelectedServer()).accountId,
          preferred.accountId);
    });
  }

  for (final (domain, stalled) in [
    ('Music', false),
    ('Watch audio', false),
    ('Music', true),
  ]) {
    test('$domain backup retains the native playhead, stalled=$stalled',
        () async {
      final source = _video('song', preferred).copyWith(
          isListed: true,
          backendPlayback: null,
          playbackConnection: BackendPlayback(preferred),
          playbackSourceId: Object(),
          queueEntryId: 'song-occurrence',
          musicMetadata: domain == 'Music'
              ? const MusicMetadata(title: 'Song', artist: 'Artist')
              : null);
      await enableBackup(source);
      final native = _NativeAudio();
      final queue = [source, _video('next', preferred)];
      player.emit(player.state.copyWith(isHidden: false, videos: queue));
      final audio = create(native, video: source);
      await audio.playVideo(false, startAt: const Duration(seconds: 12));
      native.nativePosition = const Duration(seconds: 80);
      final recovered = audio.stream.firstWhere((state) => !state.loading);
      if (stalled) {
        for (final sample in [
          _progress(0, 10),
          _progress(2, 37),
          for (var time = 4; time <= 24; time += 2) _progress(time, 37),
        ]) {
          native.progressSamples.add(sample);
          await audio.checkForStalledPlayback();
        }
      } else {
        native.progressSamples.add(_progress(2, 37));
        audio.onPlaybackError(_retryable());
        audio.onPlaybackError(_retryable());
      }
      await recovered.timeout(const Duration(seconds: 5));

      expect(player.refreshCalls, 1);
      expect(retryService.retryCalls, 0);
      expect(retryService.instanceFallbackCalls, 1);
      expect(native.sources, hasLength(2));
      expect(native.sourcePositions.last, const Duration(seconds: 37));
      expect(player.state.currentlyPlaying, same(audio.state.video));
      expect(player.state.currentlyPlaying?.queueEntryId, source.queueEntryId);
      expect(player.state.videos, queue);
      expect(native.nativePlaying, isTrue);
    });
  }

  for (final stalled in [false, true]) {
    test('manual Music reconnect retains the native playhead, stalled=$stalled',
        () async {
      await settings.setMusicAutoReconnect(false);
      player.playlistTraversal = true;
      final source = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          queueEntryId: 'song-occurrence');
      final native = _NativeAudio();
      final audio = create(native, video: source);
      await audio.playVideo(false);
      native.nativePosition = const Duration(seconds: 80);
      if (stalled) {
        for (final sample in [
          _progress(0, 10),
          _progress(2, 37),
          for (var time = 4; time <= 24; time += 2) _progress(time, 37),
        ]) {
          native.progressSamples.add(sample);
          await audio.checkForStalledPlayback();
        }
      } else {
        native.progressSamples.add(_progress(2, 37));
        audio.onPlaybackError(_retryable());
      }
      await _flush();

      expect(player.refreshCalls, 0);
      expect(retryService.retryCalls, 0);
      expect(player.unavailableOccurrences, isEmpty);
      expect(native.sources, hasLength(1));
      expect(native.nativePlaying, isFalse);
      expect(audio.state.audioPosition, const Duration(seconds: 37));
      final progress = player.events
          .lastWhere((event) => event.type == MediaEventType.progress);
      expect(progress.value, const Duration(seconds: 37));
      expect(player.state.currentlyPlaying!.queueEntryId, 'song-occurrence');
      expect(player.state.mediaEvent.state, MediaState.error);
    });
  }

  test('Music reconnect setting leaves initial source fallback intact',
      () async {
    await settings.setMusicAutoReconnect(false);
    player.playlistTraversal = true;
    final source = _video('song', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native, video: source);
    await audio.playVideo(false);

    expect(retryService.retryCalls, 1);
    expect(player.unavailableOccurrences, isEmpty);
    expect(native.sources, hasLength(2));
    expect(native.nativePlaying, isTrue);
  });

  for (final outcome in [
    'unavailable',
    'paused',
    'unauthorized',
    'outage',
    'ambiguous',
    'cooldown'
  ]) {
    test('Music terminal refresh failure handles $outcome', () async {
      final previousCatalog = musicCatalogService;
      final catalog = _MissingMusicCatalog(switch (outcome) {
        'ambiguous' => MusicAlternateUploadStatus.choose,
        'cooldown' => MusicAlternateUploadStatus.rateLimited,
        _ => MusicAlternateUploadStatus.exhausted,
      });
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      player.emit(player.state.copyWith(isHidden: false));
      player.playlistTraversal = true;
      final source = _video('song', preferred).copyWith(
          queueEntryId: 'song-occurrence',
          backendPlayback: null,
          playbackConnection: BackendPlayback(preferred),
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final native = _NativeAudio();
      final audio = create(native, video: source);
      await audio.playVideo(false);
      player.refreshGate = Completer<void>();
      player.refreshError = switch (outcome) {
        'unauthorized' => InvidiousServiceError('Refused', statusCode: 401),
        'outage' =>
          InvidiousServiceError('Temporary upstream failure', statusCode: 500),
        _ => InvidiousServiceError('Video unavailable',
            statusCode: 404, errorCode: 'Video unavailable'),
      };
      audio.onPlaybackError(_retryable());
      await _flush();
      if (outcome == 'paused') player.pause();
      player.refreshGate!.complete();
      await _flush();

      expect(player.refreshCalls, 1);
      expect(native.nativePlaying, isFalse);
      expect(player.unavailableOccurrences, [
        if (outcome == 'unavailable' || outcome == 'ambiguous')
          (
            generation: player.backendPlaybackGeneration,
            occurrenceId: 'song-occurrence'
          ),
      ]);
      expect(
          audio.state.error,
          outcome == 'unavailable' || outcome == 'ambiguous'
              ? isNull
              : isNotNull);
      expect(catalog.originals, [
        if (outcome != 'outage' &&
            outcome != 'unauthorized' &&
            outcome != 'paused')
          source,
      ]);
      if (outcome == 'cooldown') {
        expect(player.events.last.value, PlaybackFailureReason.rateLimited);
      }
    });
  }

  for (final refusal in <Object>[
    InvidiousServiceError('Refused', statusCode: 401),
    InvidiousServiceError('Refused', statusCode: 403),
    InvidiousServiceError('Limited', statusCode: 429),
    InvidiousServiceError('Wait',
        statusCode: 503, retryAfter: const Duration(seconds: 10)),
    const HandshakeException('Certificate refused'),
    const SocketException('Privacy refused'),
  ]) {
    test('audio refresh ${refusal.runtimeType} refusal never changes backend',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false);
      player.refreshError = refusal;
      audio.onPlaybackError(_retryable());
      await _flush();
      expect(player.refreshCalls, 1);
      expect(retryService.retryCalls, 0);
      expect(native.sources, hasLength(1));
      expect(audio.state.error, isNotNull);
      expect(player.playbackFailureReason,
          isNot(PlaybackFailureReason.temporaryStreamFailure));
      expect(native.nativePlaying, isFalse);
    });
  }

  for (final userPause in [false, true]) {
    test(
        'audio refresh preserves seek, rate and temporary focus, pause=$userPause',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false, startAt: const Duration(seconds: 12));
      player.refreshGate = Completer<void>();
      player.refreshedVideo =
          audio.state.video!.copyWith(playbackSourceId: Object());
      audio.onPlaybackError(_retryable());
      await _flush();
      expect(player.refreshCalls, 1);
      audio.seek(const Duration(seconds: 45));
      audio.setSpeed(1.75);
      audio.setPitchSemitones(12);
      player.interrupted = true;
      audio.handleAudioInterruption(
          AudioInterruptionEvent(true, AudioInterruptionType.pause));
      native.nativePlaying = false;
      if (userPause) audio.pause();
      player.refreshGate!.complete();
      await _flush();

      expect(native.sources, hasLength(2));
      expect(native.nativePosition, const Duration(seconds: 45));
      expect(native.nativeSpeed, 1.75);
      expect(native.nativePitch, 2);
      expect(native.nativePlaying, isFalse);
      expect(native.playCalls, 1);
      player.interrupted = false;
      audio.handleAudioInterruption(
          AudioInterruptionEvent(false, AudioInterruptionType.pause));
      await _flush();
      expect(native.nativePlaying, !userPause);
      expect(native.playCalls, userPause ? 1 : 2);
    });
  }

  for (final scenario in [
    'gain while loading',
    'gain after admission',
    'user pause before gain',
    'permanent loss before gain',
  ]) {
    test('Music successor opens during a temporary focus loss: $scenario',
        () async {
      final native = _NativeAudio();
      final first = _video('first', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'First', artist: 'Artist'));
      final next = _video('next', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Next', artist: 'Artist'));
      final audio = create(native, video: first);
      await audio.playVideo(false);
      expect(native.playCalls, 1);

      // The parent has started resolving the next occurrence, but its switch
      // command has not reached the previous decoder when Android takes focus.
      player.requestedSwitches++;
      void focus(bool begin, AudioInterruptionType type) {
        final event = AudioInterruptionEvent(begin, type);
        player.handleAudioInterruption(event);
        audio.handleAudioInterruption(event);
      }

      focus(true, AudioInterruptionType.pause);
      await native.pause();
      final loading = Completer<void>();
      native.onLoad = loading.complete;
      native.loadGate = Completer<void>();
      player.emit(player.state.copyWith(currentlyPlaying: next));
      audio.switchVideo(next);
      await loading.future.timeout(const Duration(seconds: 3));
      expect(native.playCalls, 1);
      expect((native.sources.last as UriAudioSource).uri.path, '/next.mp4');
      if (scenario == 'gain while loading') {
        focus(false, AudioInterruptionType.pause);
        expect(native.playCalls, 1);
      }
      native.loadGate!.complete();
      await _flush();
      if (scenario != 'gain while loading') {
        expect(audio.state.loading, isFalse);
        expect(native.nativePlaying, isFalse);
        if (scenario == 'user pause before gain') player.pause();
        if (scenario == 'permanent loss before gain') {
          focus(true, AudioInterruptionType.unknown);
        }
        focus(false, AudioInterruptionType.pause);
        await _flush();
      }
      final resumes = scenario.startsWith('gain');
      expect(native.nativePlaying, resumes);
      expect(native.playCalls, resumes ? 2 : 1);
    });
  }

  test('audio refresh completed during duck is not left paused at duck end',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    audio.onPlaybackError(_retryable());
    await _flush();
    final begin = AudioInterruptionEvent(true, AudioInterruptionType.duck);
    player.handleAudioInterruption(begin);
    audio.handleAudioInterruption(begin);
    player.refreshGate!.complete();
    await _flush();
    expect(native.nativePlaying, isTrue);
    expect(native.sources, hasLength(2));
    final plays = native.playCalls;
    final end = AudioInterruptionEvent(false, AudioInterruptionType.duck);
    player.handleAudioInterruption(end);
    audio.handleAudioInterruption(end);
    await _flush();
    expect(native.nativePlaying, isTrue);
    expect(native.playCalls, plays);
  });

  for (final userPause in [false, true]) {
    test('pause then duck releases the local audio gate, userPause=$userPause',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false);
      final pause = AudioInterruptionEvent(true, AudioInterruptionType.pause);
      player.handleAudioInterruption(pause);
      audio.handleAudioInterruption(pause);
      await native.pause(); // just_audio handles the original focus loss.
      final duck = AudioInterruptionEvent(true, AudioInterruptionType.duck);
      player.handleAudioInterruption(duck);
      audio.handleAudioInterruption(duck);
      if (userPause) {
        player.pause();
        audio.handleCommand(player.state.mediaCommand!);
      }
      final end = AudioInterruptionEvent(false, AudioInterruptionType.duck);
      player.handleAudioInterruption(end);
      audio.handleAudioInterruption(end);
      await _flush();
      expect(native.nativePlaying, !userPause);
      expect(native.sources, hasLength(1));
      if (userPause) {
        player.play();
        audio.handleCommand(player.state.mediaCommand!);
        expect(native.nativePlaying, isTrue);
      }
    });
  }

  test('permanent focus loss during refresh never resumes automatically',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    audio.onPlaybackError(_retryable());
    await _flush();
    player.interrupted = true;
    audio.handleAudioInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.unknown));
    native.nativePlaying = false;
    player.refreshGate!.complete();
    await _flush();
    player.interrupted = false;
    audio.handleAudioInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.unknown));
    await _flush();
    expect(native.nativePlaying, isFalse);
    expect(native.playCalls, 1);
  });

  test('Play after permanent focus loss does not require an interruption end',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    audio.onPlaybackError(_retryable());
    await _flush();
    final loss = AudioInterruptionEvent(true, AudioInterruptionType.unknown);
    player.handleAudioInterruption(loss);
    audio.handleAudioInterruption(loss);
    // just_audio pauses on permanent native focus loss. Android abandons the
    // focus request, so there need not be a later interruption-end event.
    native.nativePlaying = false;
    player.refreshGate!.complete();
    await _flush();
    expect(native.nativePlaying, isFalse);
    expect(native.playCalls, 1);

    player.play();
    audio.play();
    await _flush();
    expect(native.nativePlaying, isTrue);
    expect(native.playCalls, 2);
  });

  test(
      'the latest Play during temporary interruption resumes after focus returns',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.interrupted = true;
    audio.handleAudioInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.pause));
    native.nativePlaying = false;
    audio.pause();
    audio.play();
    expect(native.nativePlaying, isFalse);
    player.interrupted = false;
    audio.handleAudioInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.pause));
    await _flush();
    expect(native.nativePlaying, isTrue);
    expect(native.playCalls, 2);
  });

  test('a late audio refresh cannot replace a newer selection', () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    audio.onPlaybackError(_retryable());
    await _flush();
    audio.switchVideo(_video('replacement', preferred));
    await _flush();
    player.refreshGate!.complete();
    await _flush();
    expect(native.sources, hasLength(2));
    expect(audio.state.video!.videoId, 'replacement');
    expect(
        (native.sources.last as UriAudioSource).uri.path, '/replacement.mp4');
    expect(audio.state.error, isNull);
  });

  test('parent Pause during refresh wins before its child command arrives',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    audio.onPlaybackError(_retryable());
    await _flush();
    player.pause();
    player.refreshGate!.complete();
    await _flush();
    expect(native.sources, hasLength(2));
    expect(native.nativePlaying, isFalse);
    expect(native.playCalls, 1);
  });

  test(
      'a hung Music open retires only the owned load and tries the same recording',
      () async {
    final source = _video('chosen', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
        adaptiveFormats: [_adaptive('${preferred.url}/chosen-audio')]);
    final gate = Completer<void>();
    final native = _NativeAudio()..loadGate = gate;
    native.onLoad = () {
      if (native.sources.length == 2) native.loadGate = null;
    };
    final audio = create(native, video: source)
      ..openLimit = const Duration(milliseconds: 25);
    await audio.playVideo(false);
    expect(native.stopCalls, 1);
    expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
        ['/chosen-audio', '/chosen.mp4']);
    expect(native.playCalls, 1);
    gate.complete();
    await _flush();
    expect(native.playCalls, 1);
    expect(audio.state.error, isNull);
    expect(retryService.metadataCalls, 0);
    expect(retryService.retryCalls, 0);
  });

  for (final refresh in [true, false]) {
    test('Android retries a measured transfer stall once, refresh=$refresh',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final music = _video('chosen', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
          adaptiveFormats: [_adaptive('${preferred.url}/first')]);
      final source = refresh ? music.copyWith(formatStreams: []) : music;
      player.refreshedVideo = source.copyWith(
          playbackSourceId: Object(),
          adaptiveFormats: [_adaptive('${preferred.url}/fresh')]);
      player.startupBudget = MusicStartupBudget();
      final gate = Completer<void>();
      final recovered = Completer<void>();
      final native = _NativeAudio()..loadGate = gate;
      var reads = 0;
      native.readOpening = (pending) async {
        expect(pending, same(native.sources.first));
        // Missing and progressing reads cannot justify interrupting an open.
        expect(native.stopCalls, 0);
        reads++;
        if (reads == 1) return null;
        return (
          idle: reads == 2 ? Duration.zero : const Duration(seconds: 12),
          zeroByteFor: null,
        );
      };
      native.onLoad = () {
        if (native.sources.length == 2) recovered.complete();
      };
      final audio = create(native, video: source)
        ..idleLimit = const Duration(milliseconds: 10);
      final play = audio.playVideo(false);
      await recovered.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(reads, 3);
      expect(native.stopCalls, 1);
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
          ['/first', refresh ? '/fresh' : '/chosen.mp4']);
      expect(player.refreshCalls, refresh ? 1 : 0);
      gate.complete();
      await play;
      expect(native.playCalls, 1);
      expect(audio.state.error, isNull);
    });
  }

  for (final (name, audioAlternative, combined, zeroBytes) in [
    ('an admitted audio rendition without bitrate metadata', true, false, true),
    ('an open that received bytes or lacks byte evidence', true, false, false),
    ('a combined fallback', false, true, true),
    ('a single source', false, false, true),
  ]) {
    test('zero-byte startup grace with $name', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final song = _video('chosen', preferred);
      final source = song.copyWith(
          musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
          adaptiveFormats: [
            _adaptive('${preferred.url}/first'),
            if (audioAlternative)
              _adaptive('${preferred.url}/second', bitrate: ''),
          ],
          formatStreams: combined ? song.formatStreams : []);
      player.refreshedVideo = source.copyWith(
          playbackSourceId: Object(),
          adaptiveFormats: [_adaptive('${preferred.url}/fresh')]);
      final budget = player.startupBudget = MusicStartupBudget();
      final firstLoad = Completer<void>();
      final native = _NativeAudio()..loadGate = firstLoad;
      addTearDown(() {
        if (!firstLoad.isCompleted) firstLoad.complete();
      });
      native.onLoad = () {
        if (native.sources.length > 1) native.loadGate = null;
      };
      var reads = 0;
      native.readOpening = (pending) async {
        expect(pending, same(native.sources.first));
        expect(native.stopCalls, 0);
        return (
          idle: ++reads == 1
              ? const Duration(milliseconds: 1)
              : const Duration(milliseconds: 40),
          zeroByteFor: zeroBytes ? const Duration(milliseconds: 50) : null,
        );
      };
      final audio = create(native, video: source)
        ..idleLimit = const Duration(milliseconds: 40)
        ..zeroByteLimit = const Duration(milliseconds: 20);
      await audio.playVideo(false);
      expect(reads, audioAlternative && zeroBytes ? 1 : 2);
      expect(native.stopCalls, 1);
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path), [
        '/first',
        if (audioAlternative)
          '/second'
        else if (combined)
          '/chosen.mp4'
        else
          '/fresh',
      ]);
      expect(player.refreshCalls, audioAlternative || combined ? 0 : 1);
      expect(budget.retriedStalledOpening, isTrue);
      expect(native.playCalls, 1);
      expect(audio.state.error, isNull);
    });
  }

  for (final (name, consent, cached, firstStarts) in [
    (
      'a verified cached alternative without network consent',
      false,
      true,
      false
    ),
    ('an opted-in Wi-Fi alternative that buffers first', true, false, false),
    (
      'an opted-in Wi-Fi alternative when the first source sends bytes',
      true,
      false,
      true
    ),
    ('a cache miss without network consent', false, false, false),
  ]) {
    test('early opening race with $name', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final network = MusicPrefetchNetworkPolicy.instance;
      const cacheChannel = MethodChannel('videre/proxy');
      final primary = Completer<void>();
      final warmed = Completer<String>();
      addTearDown(() {
        if (!primary.isCompleted) primary.complete();
        if (!warmed.isCompleted) warmed.complete('missing');
        messenger.setMockMethodCallHandler(cacheChannel, null);
        network.suspend();
        debugDefaultTargetPlatformOverride = null;
      });
      if (consent) {
        await settings.setPreloadMusicWhileBrowsing(true);
        await settings.setPreloadMusicOpeningsWhileBrowsing(true);
        await settings.setMusicQueuePrefetchCount(1);
      }
      network.update((wifi: true, online: true), wifiOnly: false);
      final source = _video('chosen', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
          adaptiveFormats: [
            _adaptive('${preferred.url}/first'),
            _adaptive('${preferred.url}/alternate', bitrate: '96000'),
          ]);
      player.startupBudget = MusicStartupBudget();
      final native = _NativeAudio()..loadGate = primary;
      native.onLoad = () {
        if (native.sources.length > 1) native.loadGate = null;
      };
      var reads = 0;
      native.readOpening = (_) async {
        final firstRead = ++reads == 1;
        return (
          idle: const Duration(milliseconds: 1),
          zeroByteFor: firstRead
              ? const Duration(milliseconds: 20)
              : firstStarts
                  ? null
                  : cached || consent
                      ? const Duration(milliseconds: 30)
                      : const Duration(milliseconds: 110),
        );
      };
      final requests = <MethodCall>[];
      messenger.setMockMethodCallHandler(cacheChannel, (call) async {
        requests.add(call);
        switch (call.method) {
          case 'warmMusicOpening':
            expect(call.arguments['uri'], '${preferred.url}/alternate');
            expect(native.stopCalls, 0);
            if (call.arguments['cacheOnly'] == true) {
              expect(call.arguments['wifiOnlyIfIdle'], isNull);
              return cached ? 'buffered' : 'missing';
            }
            expect(call.arguments['wifiOnlyIfIdle'], isTrue);
            return firstStarts ? warmed.future : 'buffered';
          case 'cancelMusicOpening':
            expect(call.arguments['requestId'],
                requests.first.arguments['requestId']);
            warmed.complete('missing');
            primary.complete();
            return null;
          default:
            return null;
        }
      });
      final audio = create(native, video: source)
        ..idleLimit = const Duration(milliseconds: 160)
        ..zeroByteLimit = const Duration(milliseconds: 100)
        ..alternateProbeLimit = const Duration(milliseconds: 15);
      await audio.playVideo(false).timeout(const Duration(seconds: 3));
      expect(reads, 2);
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
          ['/first', if (!firstStarts) '/alternate']);
      expect(requests.map((call) => call.method), [
        'warmMusicOpening',
        if (consent) 'warmMusicOpening',
        if (firstStarts) 'cancelMusicOpening',
      ]);
      expect(native.stopCalls, firstStarts ? 0 : 1);
      expect(native.playCalls, 1);
    });
  }

  test('a suspended transfer probe cannot stop a newer Music selection',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const music = MusicMetadata(title: 'Song', artist: 'Artist');
    final stalled = Completer<({Duration idle, Duration? zeroByteFor})?>();
    final requested = Completer<void>();
    final gate = Completer<void>();
    final native = _NativeAudio()
      ..loadGate = gate
      ..readOpening = (_) {
        requested.complete();
        return stalled.future;
      };
    player.startupBudget = MusicStartupBudget();
    final audio = create(native,
        video: _video('old', preferred)
            .copyWith(musicMetadata: music, adaptiveFormats: [
          _adaptive('${preferred.url}/first'),
          _adaptive('${preferred.url}/alternative', bitrate: '96000'),
        ]))
      ..idleLimit = const Duration(milliseconds: 20)
      ..zeroByteLimit = const Duration(milliseconds: 10);
    final old = audio.playVideo(false);
    await requested.future.timeout(const Duration(seconds: 3));
    native.loadGate = null;
    audio.switchVideo(_video('new', preferred).copyWith(musicMetadata: music));
    await _flush();
    stalled.complete((
      idle: const Duration(milliseconds: 1),
      zeroByteFor: const Duration(seconds: 30),
    ));
    gate.complete();
    await old;
    expect(native.stopCalls, 0);
    expect(player.refreshCalls, 0);
    expect(native.playCalls, 1);
    expect(audio.state.video?.videoId, 'new');
  });

  test('stall recovery requires enough room for both a refresh and an open',
      () {
    final budget = MusicStartupBudget(operationLimit: 3)
      ..reserveRequest()
      ..reserveSource();
    expect(budget.retryStalledOpening(refresh: true), isFalse);
    expect(budget.retryStalledOpening(refresh: false), isTrue);
    expect(budget.retryStalledOpening(refresh: false), isFalse);
  });

  test('an expired Music handoff gets fresh same-recording audio first',
      () async {
    const id = 'abcdefghijk';
    final source = _video(id, preferred).copyWith(
        playbackSourceId: PreparedMusicSource(),
        musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
        formatStreams: [],
        adaptiveFormats: [_adaptive('${preferred.url}/expired')]);
    player.refreshedVideo = source.copyWith(
        playbackSourceId: Object(),
        adaptiveFormats: [_adaptive('${preferred.url}/fresh')]);
    player.startupBudget = MusicStartupBudget();
    final native = _NativeAudio()
      ..errors
          .add(PlayerException(2004, 'Missing', 0, uploadUnavailable: true));
    final audio = create(native, video: source);
    await audio.playVideo(false);
    expect(player.refreshCalls, 1);
    expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
        ['/expired', '/fresh']);
    expect(native.playCalls, 1);
    expect(retryService.instanceFallbackCalls, 0);
    expect(audio.state.video?.videoId, id);
  });

  test(
      'the shared deadline stops a hung decoder before another rendition opens',
      () async {
    final source = _video('chosen', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
        adaptiveFormats: [_adaptive('${preferred.url}/chosen-audio')]);
    final gate = Completer<void>();
    final native = _NativeAudio()..loadGate = gate;
    // Metadata has spent nearly all the selection's original wall time.
    player.startupBudget = MusicStartupBudget(
        deadline: const Duration(minutes: 3),
        elapsed: () =>
            const Duration(minutes: 2, seconds: 59, milliseconds: 975));
    final audio = create(native, video: source);
    await audio.playVideo(false);
    expect(native.sources, hasLength(1));
    expect(native.stopCalls, 1);
    expect(retryService.retryCalls, 0);
    expect(retryService.instanceFallbackCalls, 0);
    expect(audio.state.error, isNotNull);
    gate.complete();
    await _flush();
    expect(native.nativePlaying, isFalse);
  });

  test(
      'a native opening cooldown defers discovery and every remaining same-instance format',
      () async {
    final source = _video('chosen', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
        adaptiveFormats: [_adaptive('${preferred.url}/chosen-audio')]);
    final native = _NativeAudio()
      ..errors.add(PlayerException(2004, 'Rate limited', 0,
          retryAfter: const Duration(seconds: 60), hasInstanceCooldown: true));
    final audio = create(native, video: source);
    await audio.playVideo(false);
    expect(native.sources, hasLength(1));
    expect(retryService.retryCalls, 0);
    expect(retryService.instanceFallbackCalls, 0);
    expect(retryService.musicSpeculationCooldown(preferred)?.inSeconds,
        inInclusiveRange(58, 60));
    expect(audio.state.error, isNotNull);
  });

  test('a superseded hung open cannot stop its successor at the deadline',
      () async {
    final source = _video('old', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Old', artist: 'Artist'));
    final gate = Completer<void>();
    final opened = Completer<void>();
    final native = _NativeAudio()..loadGate = gate;
    native.onLoad = opened.complete;
    final audio = create(native, video: source)
      ..openLimit = const Duration(milliseconds: 150);
    final first = audio.playVideo(false);
    await opened.future;
    native.loadGate = null;
    native.onLoad = null;
    audio.switchVideo(_video('chosen', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist')));
    await first;
    expect(native.stopCalls, 0);
    expect(native.nativePlaying, isTrue);
    expect(audio.state.video?.videoId, 'chosen');
    gate.complete();
    await _flush();
    expect(native.playCalls, 1);
  });

  for (final state in [ProcessingState.ready, ProcessingState.buffering]) {
    test(
        'Music with no first native advancement retries a same-ID format in $state',
        () async {
      final source = _video('chosen', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Chosen', artist: 'Artist'),
          adaptiveFormats: [_adaptive('${preferred.url}/chosen-audio')]);
      final native = _NativeAudio();
      final audio = create(native, video: source);
      await audio.playVideo(false);
      final threshold = state == ProcessingState.ready ? 20 : 60;
      for (var at = 0; at <= threshold; at += 2) {
        native.progressSamples.add(_progress(at, 0, processing: state));
        await audio.checkForStalledPlayback();
      }
      await _flush();
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
          ['/chosen-audio', '/chosen.mp4']);
      expect(native.sourcePositions.last, Duration.zero);
      expect(retryService.metadataCalls, 0);
      expect(player.refreshCalls, 0);
      expect(audio.state.error, isNull);
    });
  }

  test(
      'a proved native audio stall refreshes from actual rather than animated position',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    native.nativePosition = const Duration(seconds: 80);
    for (final sample in [
      _progress(0, 10),
      _progress(2, 12),
      for (var time = 4; time <= 24; time += 2) _progress(time, 12),
    ]) {
      native.progressSamples.add(sample);
      await audio.checkForStalledPlayback();
    }
    await _flush();
    expect(player.refreshCalls, 1);
    expect(native.sources, hasLength(2));
    expect(native.sourcePositions.last, const Duration(seconds: 12));
    expect(retryService.retryCalls, 0);
    expect(
        player.recoveryProgress, isNot(contains(const Duration(seconds: 80))));
  });

  Video musicStallSource() => _video('song', preferred).copyWith(
      queueEntryId: 'stalled-occurrence',
      backendPlayback: null,
      playbackConnection: BackendPlayback(preferred),
      musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));

  Future<void> observeStalledSong(_Audio audio, _NativeAudio native) async {
    for (final sample in [
      _progress(0, 10),
      _progress(2, 12),
      for (var time = 4; time <= 24; time += 2) _progress(time, 12),
    ]) {
      native.progressSamples.add(sample);
      await audio.checkForStalledPlayback();
    }
  }

  for (final (label, outage, interrupted, seeked) in [
    (
      'a repeated measured Music stall skips after a successful remount',
      false,
      false,
      false
    ),
    (
      'a backend outage preserves the stalled song after a successful remount',
      true,
      false,
      false
    ),
    (
      'an interruption blocks a repeat stall from advancing the queue',
      false,
      true,
      false
    ),
    ('seeking clears the repeated Music stall evidence', false, false, true),
  ]) {
    test(label, () async {
      final source = musicStallSource();
      final native = _NativeAudio();
      final audio = create(native, video: source);
      await audio.playVideo(false);
      player.refreshedVideo = source.copyWith(playbackSourceId: Object());
      await observeStalledSong(audio, native);
      await _flush();
      expect(native.sources, hasLength(2));
      expect(native.sourcePositions.last, const Duration(seconds: 12));
      expect(player.unavailableOccurrences, isEmpty);

      // The replacement reached Ready, but still cannot play this passage.
      player.refreshedVideo = null;
      if (outage) {
        player.refreshError =
            InvidiousServiceError('Bad gateway', statusCode: 502);
      }
      if (seeked) audio.seek(const Duration(seconds: 63));
      final refreshGate = player.refreshGate = Completer<void>();
      for (var time = 28; time <= 52; time += 2) {
        native.progressSamples
            .add(_progress(time, seeked ? 63 : 12, revision: 2));
        await audio.checkForStalledPlayback();
      }
      expect(player.refreshCalls, 2);
      player.interrupted = interrupted;
      refreshGate.complete();
      await _flush();
      expect(native.sources, hasLength(2));
      expect(
          player.unavailableOccurrences.map((failure) => failure.occurrenceId),
          [if (!outage && !interrupted && !seeked) 'stalled-occurrence']);
      expect(native.nativePlaying, isFalse);
    });
  }

  for (final (label, first, latest, skips) in [
    (
      'trickling',
      (revision: 1, bytes: 110000),
      (revision: 1, bytes: 110001),
      true
    ),
    (
      'slow but progressing',
      (revision: 1, bytes: 110000),
      (revision: 1, bytes: 110500),
      false
    ),
    ('zero-byte', (revision: 1, bytes: 0), (revision: 1, bytes: 0), false),
    (
      'changed request',
      (revision: 1, bytes: 110000),
      (revision: 2, bytes: 110001),
      false
    ),
  ]) {
    test('bounded Music reopen distinguishes a $label transfer', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final source = musicStallSource();
      final native = _NativeAudio();
      final audio = create(native, video: source)
        ..stalledReopenLimit = const Duration(milliseconds: 45)
        ..openLimit = const Duration(milliseconds: 250);
      await audio.playVideo(false);
      player.refreshedVideo = source.copyWith(playbackSourceId: Object());
      final pendingLoad = native.loadGate = Completer<void>();
      native.onLoad = () => player.refreshedVideo = null;
      native.openingTransfers.addAll([first, latest]);
      try {
        await observeStalledSong(audio, native);
        if (audio.state.loading) {
          await audio.stream
              .firstWhere((state) => !state.loading)
              .timeout(const Duration(seconds: 1));
        }
        expect(native.sources, hasLength(2));
        expect(native.sourcePositions.last, const Duration(seconds: 12));
        expect(
            player.unavailableOccurrences
                .map((failure) => failure.occurrenceId),
            [if (skips) 'stalled-occurrence']);
        expect(native.stopCalls, 1);
        expect(native.nativePlaying, isFalse);
        if (skips) {
          expect(native.openingTransfers, isEmpty);
        } else {
          expect(player.state.mediaEvent.state, MediaState.error);
        }
      } finally {
        pendingLoad.complete();
      }
    });
  }

  for (final (outage, backup) in [
    (false, false),
    (true, false),
    (false, true)
  ]) {
    test(
        'measured trickles exhaust the refreshed plan once '
        '(outage=$outage, backup=$backup)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final route = BackendPlayback(preferred);
      final source = musicStallSource().copyWith(
          playbackConnection: route,
          backendPlayback: outage ? route : null,
          adaptiveFormats: [_adaptive('${preferred.url}/song.m4a')]);
      if (outage) {
        retryService.backendRetryError =
            InvidiousServiceError('Bad gateway', statusCode: 502);
      }
      final backupServer = backup ? await enableBackup(source) : null;
      final native = _NativeAudio();
      player.emit(player.state.copyWith(isHidden: false));
      final audio = create(native, video: source)
        ..stalledReopenLimit = const Duration(milliseconds: 45)
        ..openLimit = const Duration(milliseconds: 250);
      await audio.playVideo(false);
      player.refreshedVideo = source.copyWith(playbackSourceId: Object());
      final pendingLoad = native.loadGate = Completer<void>();
      native.onLoad = () {
        if (backup && native.sources.length == 4) native.loadGate = null;
      };
      native.openingTransfers.addAll([
        (revision: 1, bytes: 110000),
        (revision: 1, bytes: 110001),
        (revision: 2, bytes: 110000),
        (revision: 2, bytes: 110001),
      ]);
      try {
        await observeStalledSong(audio, native);
        if (audio.state.loading) {
          await audio.stream
              .firstWhere((state) => !state.loading)
              .timeout(const Duration(seconds: 1));
        }
        expect(player.refreshCalls, 1);
        expect(native.sources, hasLength(backup ? 4 : 3));
        expect((native.sources[1] as UriAudioSource).uri.path, '/song.m4a');
        expect((native.sources[2] as UriAudioSource).uri.path, '/song.mp4');
        expect(native.sourcePositions.skip(1),
            everyElement(const Duration(seconds: 12)));
        expect(player.unavailableOccurrences.map((item) => item.occurrenceId),
            [if (!outage && !backup) 'stalled-occurrence']);
        expect(retryService.retryCalls, outage ? 1 : 0);
        expect(retryService.instanceFallbackCalls, backup ? 1 : 0);
        if (backupServer != null) {
          expect((native.sources.last as UriAudioSource).uri.host,
              Uri.parse(backupServer.url).host);
          expect(native.nativePlaying, isTrue);
        }
        if (outage) expect(player.state.mediaEvent.state, MediaState.error);
        expect(native.stopCalls, 2);
      } finally {
        pendingLoad.complete();
      }
    });
  }

  for (final (scenario, expected) in [
    ('advanced', 20),
    ('from zero', 20),
    ('stale time', 12),
    ('other source', 12),
    ('seek', 3)
  ]) {
    test('Music error recovery samples the outgoing decoder again: $scenario',
        () async {
      final native = _NativeAudio();
      final song = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final audio = create(native, video: song);
      await audio.playVideo(false);
      player.refreshGate = Completer<void>();
      player.refreshStarted = Completer<void>();
      player.refreshedVideo = song.copyWith(playbackSourceId: Object());
      native.progressSamples
          .add(_progress(14, scenario == 'from zero' ? 0 : 12));
      audio.onPlaybackError(_retryable());
      try {
        await player.refreshStarted!.future.timeout(const Duration(seconds: 3));
        expect(native.nativePlaying, isTrue);
        // The outgoing decoder has buffered audio left while metadata loads.
        native.progressSamples.add(_progress(
            scenario == 'stale time' ? 8 : 22, 20,
            revision: scenario == 'other source' ? 2 : 1));
        if (scenario == 'seek') audio.seek(const Duration(seconds: 3));
      } finally {
        player.refreshGate!.complete();
      }
      await _flush();
      expect(native.sources, hasLength(2));
      expect(native.sourcePositions.last, Duration(seconds: expected));
    });
  }

  for (final scenario in [
    'same occurrence',
    'new seek',
    'next occurrence',
    'mode switch',
    'native seek',
    'healthy snapshot',
    'Watch audio',
    'no snapshot'
  ]) {
    test('a known Music error corrects only its displayed clock: $scenario',
        () async {
      const animated = Duration(milliseconds: 349267);
      const measured = Duration(milliseconds: 343594);
      const seek = Duration(seconds: 75);
      final song = _video('song', preferred).copyWith(
          queueEntryId: 'first',
          musicMetadata: scenario == 'Watch audio'
              ? null
              : const MusicMetadata(title: 'Song', artist: 'Artist'));
      final native = _NativeAudio()..loadDuration = const Duration(minutes: 10);
      final audio = create(native, video: song);
      await audio.playVideo(false);
      // The test parent records events instead of applying ordinary progress.
      audio.onPositionChanged(animated);
      player.emit(player.state.copyWith(position: animated));
      expect(audio.state.audioPosition, animated);
      player.refreshGate = Completer<void>();
      player.refreshStarted = Completer<void>();
      player.refreshedVideo = song.copyWith(playbackSourceId: Object());
      final reading = native.progressGate = Completer<void>();
      if (scenario != 'no snapshot') {
        native.progressSamples.add(NativePlaybackProgress(
            position: measured,
            bufferedPosition: const Duration(minutes: 6),
            duration: const Duration(minutes: 10),
            sampledAtMillis: 95059,
            sourceRevision: 1,
            playWhenReady: true,
            isPlaying: false,
            processingState: ProcessingState.idle,
            suppressionReason: 0,
            seekPending: scenario == 'native seek',
            hasError: scenario != 'healthy snapshot'));
      }
      player.events.clear();
      audio.onPlaybackError(_retryable());
      if (scenario == 'new seek') {
        audio.seek(seek);
        player.emit(player.state.copyWith(position: seek));
      } else if (scenario == 'mode switch') {
        player.switchAudio(false);
        player.switchAudio(true);
      } else if (scenario == 'next occurrence') {
        player.emit(player.state
            .copyWith(currentlyPlaying: song.copyWith(queueEntryId: 'second')));
      }
      reading.complete();
      try {
        await player.refreshStarted!.future.timeout(const Duration(seconds: 3));
        audio.onPositionChanged(animated + const Duration(seconds: 1));
        final expected = scenario == 'same occurrence' ? measured : animated;
        expect(audio.state.audioPosition, expected);
        expect(player.state.position, scenario == 'new seek' ? seek : expected);
        expect(
            player.events.where((event) =>
                event.type == MediaEventType.progress &&
                event.value == measured),
            isEmpty);
        expect(native.seeks, isEmpty);
      } finally {
        player.refreshGate!.complete();
        await _flush();
      }
    });
  }

  for (final (scenario, expected) in [
    ('advancing', 19),
    ('no earlier observation', 19),
    ('idle without an earlier observation', 11),
    ('loading without an earlier observation', 11),
    ('missing twice', 11),
    ('stale revision', 11),
    ('regressed native clock', 11),
    ('stale timestamp', 11),
    ('seek during read', 3),
    ('replacement during read', 2),
    ('new seek', 3),
    ('extrapolated ahead', 19),
  ]) {
    test('Music refresh with a missing first native playhead: $scenario',
        () async {
      final native = _NativeAudio();
      final song = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final audio = create(native, video: song);
      await audio.playVideo(false);
      if (!scenario.endsWith('earlier observation')) {
        for (final sample in [_progress(8, 8), _progress(10, 10)]) {
          native.progressSamples.add(sample);
          await audio.checkForStalledPlayback();
        }
      }
      native.nativePosition =
          Duration(seconds: scenario == 'extrapolated ahead' ? 24 : 11);
      player.refreshGate = Completer<void>();
      player.refreshStarted = Completer<void>();
      player.refreshedVideo = song.copyWith(playbackSourceId: Object());
      native.progressSamples.add(null);
      audio.onPlaybackError(_retryable());
      final duringRead = scenario.endsWith('during read');
      final pausedRead = Completer<void>();
      try {
        await player.refreshStarted!.future.timeout(const Duration(seconds: 3));
        expect(native.nativePlaying, isTrue);
        if (scenario.contains('without an earlier observation')) {
          native.progressSamples.add(_progress(20, 0,
              processing: scenario.startsWith('idle')
                  ? ProcessingState.idle
                  : ProcessingState.loading));
        } else if (scenario != 'missing twice') {
          native.progressSamples.add(_progress(
              scenario == 'stale timestamp' ? 5 : 20,
              scenario == 'regressed native clock' ? 9 : 19,
              revision: scenario == 'stale revision' ? 2 : 1));
        }
        if (duringRead) native.progressGate = pausedRead;
        if (scenario == 'new seek') audio.seek(const Duration(seconds: 3));
      } finally {
        player.refreshGate!.complete();
      }
      if (duringRead) {
        await _flush();
        expect(native.progressSamples, isEmpty);
        if (scenario == 'seek during read') {
          audio.seek(const Duration(seconds: 3));
        } else {
          final replacement = _video('replacement', preferred)
              .copyWith(musicMetadata: song.musicMetadata);
          player.emit(player.state.copyWith(currentlyPlaying: replacement));
          audio.switchVideo(replacement, startAt: const Duration(seconds: 2));
        }
        pausedRead.complete();
      }
      await _flush();
      expect(native.sourcePositions.last, Duration(seconds: expected));
    });
  }

  test('stall recovery preserves audio played while refreshing the stream',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshStarted = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    for (final sample in [
      _progress(0, 10),
      _progress(2, 12),
      for (var time = 4; time <= 22; time += 2) _progress(time, 12),
    ]) {
      native.progressSamples.add(sample);
      await audio.checkForStalledPlayback();
    }
    await player.refreshStarted!.future.timeout(const Duration(seconds: 3));
    expect(player.refreshCalls, 1);
    expect(native.nativePlaying, isTrue);

    // Buffering cleared while metadata was pending. The decoder played
    // eight more seconds before the replacement stream became available.
    native.progressSamples.add(_progress(32, 20));
    player.refreshGate!.complete();
    await _flush();

    expect(native.sourcePositions.last, const Duration(seconds: 20));
    expect(native.nativePlaying, isTrue);
  });

  for (final seekDuringRecovery in [false, true]) {
    test('stall recovery handles EOF without replay, seek=$seekDuringRecovery',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false);
      player.refreshGate = Completer<void>();
      player.refreshStarted = Completer<void>();
      player.refreshedVideo =
          audio.state.video!.copyWith(playbackSourceId: Object());
      for (final sample in [
        _progress(0, 88),
        _progress(2, 90),
        for (var time = 4; time <= 22; time += 2) _progress(time, 90),
      ]) {
        native.progressSamples.add(sample);
        await audio.checkForStalledPlayback();
      }
      await player.refreshStarted!.future.timeout(const Duration(seconds: 3));
      expect(player.refreshCalls, 1);
      native.nativePosition = const Duration(seconds: 120);
      native.nativeProcessingState = ProcessingState.completed;
      const completed = ProcessingState.completed;
      final completion = native_audio.PlayerState(true, completed);
      audio.onStateStreamChange(completion);
      native.progressSamples.add(_progress(60, 120, processing: completed));
      if (seekDuringRecovery) {
        audio.seek(const Duration(seconds: 63));
        native.onLoad =
            () => native.nativeProcessingState = ProcessingState.ready;
      }
      player.refreshGate!.complete();
      await _flush();
      // A queued duplicate from the original decoder is harmless in either case.
      audio.onStateStreamChange(completion);
      expect(
          player.events.where((event) => event.state == MediaState.completed),
          hasLength(seekDuringRecovery ? 0 : 1));
      expect(native.sources, hasLength(seekDuringRecovery ? 2 : 1));
      expect(native.position, Duration(seconds: seekDuringRecovery ? 63 : 120));
    });
  }

  test('native EOF stops stall recovery before Dart receives the state event',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshGate = Completer<void>();
    player.refreshStarted = Completer<void>();
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    for (final sample in [
      _progress(0, 88),
      _progress(2, 90),
      for (var time = 4; time <= 22; time += 2) _progress(time, 90),
    ]) {
      native.progressSamples.add(sample);
      await audio.checkForStalledPlayback();
    }
    await player.refreshStarted!.future.timeout(const Duration(seconds: 3));
    expect(player.refreshCalls, 1);

    const completed = ProcessingState.completed;
    native.progressSamples.add(_progress(60, 120, processing: completed));
    player.refreshGate!.complete();
    await _flush();
    expect(native.sources, hasLength(1));
    expect(player.events.where((event) => event.state == MediaState.completed),
        isEmpty);

    native.nativePosition = const Duration(seconds: 120);
    native.nativeProcessingState = completed;
    final completion = native_audio.PlayerState(false, completed);
    audio.onStateStreamChange(completion);
    audio.onStateStreamChange(completion);
    expect(player.events.where((event) => event.state == MediaState.completed),
        hasLength(1));
    expect(native.seeks, isEmpty);
  });

  test(
      'native progress probes are single flight and a paused late sample is discarded',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    native.progressSamples.add(_progress(0, 10));
    native.progressGate = Completer<void>();
    final probing = audio.checkForStalledPlayback();
    await audio.checkForStalledPlayback();
    expect(native.progressCalls, 1);
    audio.pause();
    native.progressGate!.complete();
    await probing;
    await audio.checkForStalledPlayback();
    expect(native.progressCalls, 1);
    expect(player.refreshCalls, 0);
    expect(player.recoveryProgress, isEmpty);
  });

  test('a timed out native snapshot does not wedge future watchdog probes',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    final lostReply = native.progressGate = Completer<void>();
    native.progressSamples.add(_progress(0, 99));
    final timedOut = audio.checkForStalledPlayback();
    await audio.checkForStalledPlayback();
    expect(native.progressCalls, 1);
    try {
      await timedOut;
      native.progressGate = null;
      native.progressSamples.add(_progress(2, 10));
      await audio.checkForStalledPlayback();
      expect(native.progressCalls, 2);
      expect(player.recoveryProgress, [const Duration(seconds: 10)]);
    } finally {
      lostReply.complete();
      await _flush();
    }
    expect(player.recoveryProgress, [const Duration(seconds: 10)]);
  });

  for (final errorFirst in [false, true]) {
    test(
        'Music recovery retries a user seek that failed before settling (error first: $errorFirst)',
        () async {
      final native = _NativeAudio();
      final song = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final audio = create(native, video: song);
      await audio.playVideo(false);
      player.refreshedVideo = song.copyWith(playbackSourceId: Object());
      const requested = Duration(seconds: 70);
      native.nativePosition = const Duration(seconds: 12);
      final held = native.nextSeek = Completer<void>();
      audio.seek(requested);
      expect(native.seeks, [requested]);
      // The old endpoint can still be queued when the seek fails.
      final eof = native_audio.PlayerState(true, ProcessingState.completed);
      native.nativeProcessingState = ProcessingState.completed;
      audio.onStateStreamChange(eof);
      native.onLoad =
          () => native.nativeProcessingState = ProcessingState.ready;
      native.progressSamples
          .add(_progress(4, 12, processing: ProcessingState.idle));
      if (errorFirst) {
        native.nativeProcessingState = ProcessingState.idle;
        audio.onPlaybackError(_retryable());
      }
      held.completeError(_retryable());
      await _flush();
      if (!errorFirst) {
        audio.onStateStreamChange(eof);
        native.nativeProcessingState = ProcessingState.idle;
        audio.onPlaybackError(_retryable());
        await _flush();
      }
      expect(
          player.events.where((event) => event.state == MediaState.completed),
          isEmpty);
      expect(native.sources, hasLength(2));
      expect(native.sourcePositions.last, requested);
      expect(native.seeks, [requested]);
    });
  }

  for (final failed in [false, true]) {
    test(
        'Music recovery uses measured progress after playback resumes from a seek (failed: $failed)',
        () async {
      final native = _NativeAudio();
      final song = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final audio = create(native, video: song);
      await audio.playVideo(false);
      player.refreshedVideo = song.copyWith(playbackSourceId: Object());
      final held = native.nextSeek = Completer<void>();
      audio.seek(const Duration(seconds: 70));
      if (failed) {
        held.completeError(_retryable());
      } else {
        held.complete();
      }
      await _flush();
      final position = failed ? 12 : 70;
      if (failed) {
        // The original decoder resumed on its own before a later error.
        for (final sample in [
          _progress(0, position),
          _progress(2, position + 2)
        ]) {
          native.progressSamples.add(sample);
          await audio.checkForStalledPlayback();
        }
      }
      native.progressSamples.add(_progress(4, position + 4));
      audio.onPlaybackError(_retryable());
      await _flush();
      expect(native.sources, hasLength(2));
      expect(native.sourcePositions.last, Duration(seconds: position + 4));
    });
  }

  test('Music honors a seek that the decoder settles at EOF exactly once',
      () async {
    final native = _NativeAudio();
    final song = _video('song', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final audio = create(native, video: song);
    await audio.playVideo(false);
    final held = native.nextSeek = Completer<void>();
    native.clampNextSeekToEnd = true;
    audio.seek(const Duration(seconds: 119));
    native.nativeProcessingState = ProcessingState.completed;
    final eof = native_audio.PlayerState(true, ProcessingState.completed);
    audio.onStateStreamChange(eof);
    Iterable<MediaEvent> completions() =>
        player.events.where((event) => event.state == MediaState.completed);
    expect(completions(), isEmpty);
    held.complete();
    await _flush();
    expect(completions(), hasLength(1));
    audio.onStateStreamChange(eof);
    expect(completions(), hasLength(1));
  });

  test('recovery after a seek cannot reuse a pre-seek watchdog sample',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    native.progressGate = Completer<void>();
    native.progressSamples.add(_progress(2, 10));
    final probing = audio.checkForStalledPlayback();
    expect(native.progressCalls, 1);

    audio.seek(const Duration(seconds: 70));
    native.progressSamples.add(_progress(4, 71));
    audio.onPlaybackError(_retryable());
    native.progressGate!.complete();
    await probing;
    await _flush();

    expect(native.sources, hasLength(2));
    expect(native.sourcePositions.last, const Duration(seconds: 71));
  });

  test('native position drops a response captured before a backwards seek',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    native.progressGate = Completer<void>();
    native.progressSamples.add(_progress(0, 80));
    final beforeSeek = audio.sampleMusicVideoPosition();
    audio.seek(const Duration(seconds: 10));
    native.progressGate!.complete();
    expect(await beforeSeek, isNull);
    native.progressSamples.add(_progress(1, 10));
    expect(await audio.sampleMusicVideoPosition(), const Duration(seconds: 10));
  });

  test('native position drops a ready sample during a pending Music seek',
      () async {
    final native = _NativeAudio();
    final song = _video('song', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final audio = create(native, video: song);
    await audio.playVideo(false);
    final seek = native.nextSeek = Completer<void>();
    audio.seek(const Duration(seconds: 10));
    native.progressSamples.add(_progress(0, 80));
    try {
      expect(await audio.sampleMusicVideoPosition(), isNull);
    } finally {
      seek.complete();
    }
  });

  test('native position drops a response across Pause and reads paused time',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    native.progressGate = Completer<void>();
    native.progressSamples.add(_progress(0, 80));
    final beforePause = audio.sampleMusicVideoPosition();
    audio.pause();
    native.progressGate!.complete();
    expect(await beforePause, isNull);
    native.progressSamples.add(_progress(1, 81, playing: false));
    expect(await audio.sampleMusicVideoPosition(), const Duration(seconds: 81));
  });

  test('native position drops a response across a switch to Watch and back',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    native.progressGate = Completer<void>();
    native.progressSamples.add(_progress(0, 80));
    final beforeSwitch = audio.sampleMusicVideoPosition();
    player.switchAudio(false);
    player.switchAudio(true);
    native.progressGate!.complete();
    expect(await beforeSwitch, isNull);
  });

  test('a picture clock request does not suppress the audio stall watchdog',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    native.progressSamples.addAll([_progress(0, 10), _progress(2, 12)]);
    native.progressGate = Completer<void>();
    final picture = audio.sampleMusicVideoPosition();
    final watchdog = audio.checkForStalledPlayback();
    native.progressGate!.complete();
    expect(await picture, const Duration(seconds: 10));
    await watchdog;
    expect(native.progressCalls, 2);
    expect(player.backendProgress, [const Duration(seconds: 12)]);
  });

  test('the next song publishes its first position and buffer immediately',
      () async {
    final native = _NativeAudio()..loadDuration = const Duration(minutes: 2);
    final audio = create(native);
    await audio.playVideo(false);
    audio.onPositionChanged(const Duration(seconds: 80));
    audio.onBufferChanged(const Duration(seconds: 97));

    final next = _video('second', preferred);
    player.emit(player.state.copyWith(currentlyPlaying: next));
    audio.switchVideo(next);
    await _flush();
    expect(native.sources, hasLength(2));
    player.events.clear();
    audio.onPositionChanged(const Duration(seconds: 2));
    audio.onBufferChanged(const Duration(seconds: 9));
    expect(audio.state.audioPosition, const Duration(seconds: 2));
    expect(player.events.map((e) => (e.type, e.value)), [
      (MediaEventType.progress, const Duration(seconds: 2)),
      (MediaEventType.bufferChanged, const Duration(seconds: 9)),
    ]);
  });

  test('audio buffer reports completion and reset between ordinary ticks',
      () async {
    final native = _NativeAudio()..loadDuration = const Duration(seconds: 20);
    final audio = create(native);
    await audio.playVideo(false);
    expect(native.duration, const Duration(seconds: 20));
    player.events.clear();
    for (final second in [2, 3, 4, 20, 20, 0, 0, 0, 7]) {
      audio.onBufferChanged(Duration(seconds: second));
    }
    expect(
        player.events
            .where((e) => e.type == MediaEventType.bufferChanged)
            .map((e) => (e.value as Duration).inSeconds),
        [2, 20, 0, 7]);
  });

  test('alternate recovery progress also requires actual native advancement',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    audio.onPositionChanged(const Duration(seconds: 80));
    expect(player.backendProgress, isEmpty);
    native.progressSamples.addAll([_progress(0, 10), _progress(2, 12)]);
    await audio.checkForStalledPlayback();
    await audio.checkForStalledPlayback();
    expect(player.backendProgress,
        [const Duration(seconds: 10), const Duration(seconds: 12)]);
  });

  for (final seekBeforePlay in [false, true]) {
    test('completed source retains recovery after replay, seek=$seekBeforePlay',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false);
      native.nativeProcessingState = ProcessingState.completed;
      native.nativePosition = const Duration(seconds: 120);
      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.completed));

      // just_audio can still report playing=true at EOF. Completion alone
      // must prevent polling, even before the parent's pause reaches it.
      await audio.checkForStalledPlayback();
      expect(native.progressCalls, 0);
      audio.pause();
      if (seekBeforePlay) audio.seek(const Duration(seconds: 5));
      audio.play();
      expect(native.sources, hasLength(1));
      expect(native.seeks.last,
          seekBeforePlay ? const Duration(seconds: 5) : Duration.zero);

      native.progressSamples.addAll([_progress(0, 5), _progress(2, 7)]);
      await audio.checkForStalledPlayback();
      await audio.checkForStalledPlayback();
      expect(player.backendProgress,
          [const Duration(seconds: 5), const Duration(seconds: 7)]);

      // A subsequent classified transport failure must retain its recovery
      // path; replaying the admitted source must not silently disable it.
      player.refreshedVideo =
          audio.state.video!.copyWith(playbackSourceId: Object());
      audio.onPlaybackError(_retryable());
      await _flush();
      expect(player.refreshCalls, 1);
      expect(native.sources, hasLength(2));
      expect(audio.state.error, isNull);
    });
  }

  test('Play preserves a seek away from EOF before native ready arrives',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    native.nativePosition = const Duration(minutes: 2);
    native.nativeProcessingState = ProcessingState.completed;
    audio.onStateStreamChange(
        native_audio.PlayerState(true, ProcessingState.completed));
    audio.pause();
    const target = Duration(seconds: 45);
    audio.seek(target);
    // just_audio updates its position immediately. Processing state changes
    // only when the native decoder acknowledges the seek.
    native.nativeProcessingState = ProcessingState.completed;
    audio.play();
    expect(native.seeks, [target]);
    expect(native.nativePlaying, isTrue);

    // After the seek is acknowledged, the next natural EOF can replay again.
    native.nativeProcessingState = ProcessingState.ready;
    audio.onStateStreamChange(
        native_audio.PlayerState(true, ProcessingState.ready));
    native.nativePosition = const Duration(minutes: 2);
    native.nativeProcessingState = ProcessingState.completed;
    audio.onStateStreamChange(
        native_audio.PlayerState(true, ProcessingState.completed));
    audio.pause();
    audio.play();
    expect(native.seeks, [target, Duration.zero]);
  });

  test('missing or failed native progress does not cause recovery', () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false);
    await audio.checkForStalledPlayback();
    native.progressError = PlatformException(code: 'Unavailable');
    await audio.checkForStalledPlayback();
    expect(player.refreshCalls, 0);
    expect(native.sources, hasLength(1));
    expect(audio.state.error, isNull);
  });

  test('local music advisory stays with the admitted queue occurrence',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const music = MusicMetadata(title: 'Same title', artist: 'Artist');
    DownloadedVideo file(String id) => DownloadedVideo(
        videoId: id,
        title: music.title,
        lengthSeconds: 120,
        quality: 'audio',
        audioOnly: true,
        musicMetadata: music,
        storageUri: 'content://fixture/audio/$id');
    final first = file('first');
    final second = file('second');
    final unknown = file('unknown');
    const position = Duration(seconds: 19);
    final previous = Completer<int?>();
    final native = _NativeAudio()
      ..readAdvisory =
          (source) async => switch ((source as UriAudioSource).uri.path) {
                '/audio/first' => await previous.future,
                '/audio/second' => 2,
                _ => 0,
              };
    final audio = create(native, offlineVideo: first);
    void show(DownloadedVideo entry) {
      player.emit(player.state.copyWith(
          currentlyPlaying: null,
          offlineCurrentlyPlaying: entry,
          offlineVideos: [first, second, unknown],
          isHidden: false,
          startAt: position));
    }

    show(first);
    await audio.playVideo(true, startAt: position);
    expect(native.nativePlaying, isTrue);
    expect(player.musicContentAdvisory.value, isNull);
    expect(identical(native.sources.single, native.advisorySources.single),
        isTrue);

    show(second);
    audio.switchToOfflineVideo(second);
    await _flush();
    final selected = (
      queueId: playbackQueueId(second),
      generation: player.backendPlaybackGeneration,
      advisory: MusicContentAdvisory.clean,
    );
    expect(player.musicContentAdvisory.value, selected);
    previous.complete(1);
    await _flush();
    expect(player.musicContentAdvisory.value, selected);
    expect(native.nativePlaying, isTrue);
    expect(native.sourcePositions.last, position);

    show(unknown);
    audio.switchToOfflineVideo(unknown);
    await _flush();
    expect(player.musicContentAdvisory.value, isNull);
    expect(native.sources.length, 3);
  });

  testWidgets(
      'a missing native observation cannot block typed failure recovery',
      (tester) async {
    final native = _NativeAudio();
    final audio = create(native);
    await tester.runAsync(() => audio.playVideo(false));
    player.refreshedVideo =
        audio.state.video!.copyWith(playbackSourceId: Object());
    native.progressGate = Completer<void>();
    audio.onPlaybackError(_retryable());
    await tester.pump();
    expect(player.refreshCalls, 0);
    await tester.pump(const Duration(seconds: 3));
    expect(player.refreshCalls, 1);
    expect(native.progressCalls, 1);
    native.progressGate!.complete();
    await tester.pump();
    await tester.runAsync(() => audio.close());
    players.remove(audio);
  });

  test(
      'native music interruption updates transport without replacing the source',
      () async {
    const music =
        MusicMetadata(title: 'Song', artist: 'Artist', album: 'Album');
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred).copyWith(musicMetadata: music));
    await audio.playVideo(false, startAt: const Duration(seconds: 37));
    expect(native.playing, isTrue);
    final beforeStaleEvent = player.events.length;
    audio.onStateStreamChange(
        native_audio.PlayerState(false, ProcessingState.ready));
    expect(player.events.skip(beforeStaleEvent).map((event) => event.type),
        isNot(contains(MediaEventType.pause)));

    native.nativePlaying = false;
    audio.onStateStreamChange(
        native_audio.PlayerState(false, ProcessingState.ready));
    expect(player.events.last.type, MediaEventType.pause);
    native.nativePlaying = true;
    audio.onStateStreamChange(
        native_audio.PlayerState(true, ProcessingState.ready));
    expect(player.events.last.type, MediaEventType.play);
    expect(native.sources, hasLength(1));
    expect(native.sourcePositions.single, const Duration(seconds: 37));
    expect(audio.state.video!.musicMetadata, music);
  });

  for (final offline in [false, true]) {
    test(
        'resumed music publishes the admitted position to MediaSession, offline=$offline',
        () async {
      const position = Duration(seconds: 33);
      const music =
          MusicMetadata(title: 'Song', artist: 'Artist', album: 'Album');
      final video = _video('song', preferred).copyWith(musicMetadata: music);
      const downloaded = DownloadedVideo(
          videoId: 'song',
          title: 'Song',
          lengthSeconds: 120,
          quality: 'audio',
          audioOnly: true,
          musicMetadata: music);
      final controller = _MediaSessionPlayer(
          PlayerState.init(null).copyWith(
              isAudio: true,
              isHidden: false,
              startAt: position,
              position: position,
              videos: offline ? [] : [video],
              currentlyPlaying: offline ? null : video,
              offlineVideos: offline ? [downloaded] : [],
              offlineCurrentlyPlaying: offline ? downloaded : null),
          settings);
      final handler = app_main.mediaHandler = MediaHandler(controller);
      final native = _NativeAudio();
      final audio = _Audio(
          AudioPlayerState(
              video: offline ? null : video,
              offlineVideo: offline ? downloaded : null),
          controller,
          settings,
          native);
      native.onLoad = () {
        audio.onPositionChanged(Duration.zero);
        audio.onStateStreamChange(
            native_audio.PlayerState(false, ProcessingState.ready));
      };
      try {
        await audio.playVideo(offline, startAt: position);
        expect(native.sourcePositions.single, position);
        expect(handler.playbackState.value.playing, isTrue);
        expect(handler.playbackState.value.updatePosition, position);
        expect(controller.state.position, position);
      } finally {
        await audio.close();
        await controller.close();
      }
    });
  }

  testWidgets(
      'Music quality picker shows the effective profile rendition and selects a bitrate',
      (tester) async {
    final video = _video('song', preferred);
    await tester.runAsync(() async =>
        player.emit(player.state.copyWith(currentlyPlaying: video)));
    const low = (itag: '139', bitrate: 64000, codec: 'AAC', trackId: null);
    const high = (itag: '140', bitrate: 128000, codec: 'AAC', trackId: null);
    MusicAudioQuality? selected;
    player.musicAudioQuality = MusicAudioQualityMenu(
        videoId: video.videoId,
        choices: [high, low],
        selected: null,
        effective: high,
        saved: false,
        select: (choice) async {
          selected = choice;
          return true;
        });
    await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
      value: player,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: MusicAudioQualityButton()),
      ),
    ));
    await tester.tap(find.byTooltip('Audio quality'));
    await tester.pumpAndSettle();
    expect(find.text('Use profile default'), findsOneWidget);
    expect(find.text('128 kbps · AAC'), findsNWidgets(2));
    await tester.tap(find.text('64 kbps · AAC'));
    await tester.pumpAndSettle();
    expect(selected, low);
  });

  testWidgets('Music quality lookup stays in a dismissible dialog',
      (tester) async {
    final video = _video('song', preferred);
    player.emit(player.state.copyWith(currentlyPlaying: video));
    final held = Completer<MusicAudioQualityMenu?>();
    var lookups = 0;
    player.loadCachedMusicAudioQuality = () {
      lookups++;
      return held.future;
    };
    await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
      value: player,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: MusicAudioQualityButton()),
      ),
    ));

    await tester.tap(find.byTooltip('Audio quality'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Loading Audio quality…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Close'))
            .autofocus,
        isTrue);
    expect(lookups, 1);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    const quality = (itag: '140', bitrate: 128000, codec: 'AAC', trackId: null);
    final menu = player.musicAudioQuality = MusicAudioQualityMenu(
        videoId: video.videoId,
        choices: [quality],
        selected: null,
        effective: quality,
        saved: false,
        select: (_) async => true);
    held.complete(menu);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SimpleDialog), findsNothing);
    expect(lookups, 1);
  });

  for (final taggedDefault in [false, true]) {
    test('ordinary audio prefers the original language, tagged=$taggedDefault',
        () async {
      final native = _NativeAudio();
      final original =
          _adaptive('https://instance.example/original', bitrate: '128000');
      if (taggedDefault) {
        original.audioTrack = const AudioTrack(
            id: 'en', displayName: 'English', audioIsDefault: true);
      }
      final dub = _adaptive('https://instance.example/dub', bitrate: '256000')
        ..audioTrack = const AudioTrack(id: 'de', displayName: 'German');
      final audio = create(native,
          video: _video('talk', preferred)
              .copyWith(adaptiveFormats: [dub, original]));
      await audio.playVideo(false);
      expect((native.sources.single as UriAudioSource).uri.path, '/original');
    });
  }

  for (final outcome in [
    'granted',
    'denied',
    'paused',
    'interrupted',
    'seek',
    'pause then play',
    'error',
    'retired'
  ]) {
    test(
        'Android Music checks focus before Play and publishes quality afterward ($outcome)',
        () async {
      final platform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = platform);
      final native = _NativeAudio()..focusGate = Completer<void>();
      final song = _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          adaptiveFormats: [
            _adaptive('https://r1.googlevideo.com/low', bitrate: '64000'),
            _adaptive('https://r1.googlevideo.com/high'),
          ]);
      final audio = create(native, video: song);
      bool? menuAtPlay;
      int? eventCountAtPlay;
      native.atDispatch = () {
        menuAtPlay = player.musicAudioQuality != null;
        eventCountAtPlay = player.events.length;
      };
      final opening = audio.playVideo(false);
      await native.focusRequested.future.timeout(const Duration(seconds: 3));
      audio.onStateStreamChange(
          native_audio.PlayerState(false, ProcessingState.ready));
      expect(native.playCalls, 0);
      expect(player.musicAudioQuality, isNull);
      expect(
          player.events.where((event) =>
              event.state == MediaState.ready ||
              event.type == MediaEventType.speedChanged ||
              event.type == MediaEventType.pitchChanged),
          isEmpty);
      if (outcome == 'paused') audio.pause();
      if (outcome == 'pause then play') {
        player.pause();
        audio.pause();
        player.play();
        audio.play();
      }
      if (outcome == 'denied') native.grantFocus = false;
      if (outcome == 'seek') audio.seek(const Duration(seconds: 19));
      if (outcome == 'error') audio.onPlaybackError(StateError('failed'));
      if (outcome == 'retired') {
        player.emit(player.state.copyWith(isAudio: false));
      }
      if (outcome == 'interrupted') {
        audio.handleAudioInterruption(
            AudioInterruptionEvent(true, AudioInterruptionType.pause));
      }
      native.focusGate!.complete();
      await opening;
      if (outcome == 'error' || outcome == 'retired') {
        await _flush();
        expect(native.playCalls, 0);
        expect(player.musicAudioQuality, isNull);
        if (outcome == 'error') expect(audio.state.error, isNotNull);
        return;
      }
      expect(audio.state.error, isNull);
      final dispatched = outcome == 'granted' ||
          outcome == 'seek' ||
          outcome == 'pause then play';
      expect(native.playCalls, dispatched ? 1 : 0);
      expect(
          player.events
              .where((event) => event.state == MediaState.ready)
              .first
              .type,
          MediaEventType.progress);
      if (dispatched) {
        expect(menuAtPlay, isFalse);
        final notifications = player.events.skip(eventCountAtPlay!).take(4);
        expect(notifications.map((event) => event.type), [
          MediaEventType.progress,
          MediaEventType.speedChanged,
          MediaEventType.pitchChanged,
          MediaEventType.play,
        ]);
        expect(notifications.first.value, native.nativePosition);
      }
      if (outcome == 'seek') {
        expect(native.nativePosition, const Duration(seconds: 19));
      }
      expect(player.musicAudioQuality!.choices, hasLength(2));
      if (outcome == 'interrupted') {
        audio.handleAudioInterruption(
            AudioInterruptionEvent(false, AudioInterruptionType.pause));
        await _flush();
        expect(native.playCalls, 1);
      }
    });
  }

  test('Music quality changes the proxied rendition at the paused playhead',
      () async {
    final native = _NativeAudio();
    final low = _adaptive('https://r1.googlevideo.com/low', bitrate: '64000');
    final high = _adaptive('https://r1.googlevideo.com/high');
    final alternate =
        _adaptive('https://r1.googlevideo.com/dub', bitrate: '256000')
          ..audioTrack = const AudioTrack(id: 'dub', displayName: 'Dub');
    final video = _video('song', preferred).copyWith(
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'),
        adaptiveFormats: [
          low,
          high,
          alternate,
          _adaptive('https://unrelated.example/untrusted', bitrate: '192000')
        ]);
    final audio = create(native, video: video);
    await audio.playVideo(false);
    final menu = player.musicAudioQuality!;
    expect(menu.selected, isNull);
    expect(menu.choices.map((option) => option.bitrate), [128000, 64000]);
    expect(menu.effective?.bitrate, 128000);
    audio.pause();
    native.nativePosition = const Duration(seconds: 32);
    expect(await menu.select(menu.choices.last), isTrue);
    expect(native.sourcePositions.last, const Duration(seconds: 32));
    expect(native.nativePlaying, isFalse);
    expect((native.sources.last as UriAudioSource).uri,
        Uri.parse('${preferred.url}/low?host=r1.googlevideo.com'));
    expect(player.musicAudioQuality!.selected?.bitrate, 64000);
    expect(player.state.currentlyPlaying!.videoId, 'song');
    expect(await menu.select(menu.choices.first), isFalse);
    expect(await player.musicAudioQuality!.select(null), isTrue);
    expect(player.musicAudioQuality!.effective?.bitrate, 128000);
    expect(player.musicAudioQuality!.selected, isNull);
    expect(native.nativePlaying, isFalse);
  });

  Future<Video> reusedCacheSong() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final server = await db.getCurrentlySelectedServer();
    final pin = CachedMusicPlayback(cachedMusicOwner(server)!, 'a' * 64,
        currentRangesOnly: true);
    final song = Video(
        videoId: 'cached-song',
        lengthSeconds: 120,
        isListed: true,
        playbackConnection: BackendPlayback(server),
        playbackSourceId: ReusedMusicAudio(
            pin, cachedMusicPreference(server, MusicStreamingQuality.auto)),
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    retryService.refreshMetadataResult =
        song.copyWith(playbackSourceId: Object(), adaptiveFormats: [
      _adaptive('${server.url}/hi'),
      _adaptive('${server.url}/low', bitrate: '64000'),
    ]);
    player.emit(player.state.copyWith(isHidden: false));
    return song;
  }

  test('cached Music fetches quality choices on demand and keeps its playhead',
      () async {
    final song = await reusedCacheSong();
    final native = _NativeAudio();
    final audio = create(native, video: song);
    await audio.playVideo(false);
    expect(retryService.refreshMetadataCalls, 0);
    expect(player.musicAudioQuality, isNull);
    expect(native.nativePlaying, isTrue);
    expect(
        (native.sources.single as UriAudioSource).uri.scheme, 'videre-cache');

    final loadMenu = player.loadCachedMusicAudioQuality!;
    final gate = Completer<void>();
    retryService.refreshMetadataGate = gate;
    final loading = loadMenu();
    expect(loadMenu(), same(loading));
    expect(retryService.refreshMetadataCalls, 1);
    expect(native.nativePlaying, isTrue);
    expect(native.sources, hasLength(1));

    gate.complete();
    final menu = (await loading)!;
    expect(menu.choices.map((choice) => choice.bitrate), [128000, 64000]);
    expect(await menu.select(null), isTrue);
    expect(native.sources, hasLength(1));

    final position = const Duration(seconds: 31);
    native.nativePosition = position;
    native.errors.add(_retryable());
    expect(await menu.select(menu.choices.last), isFalse);
    expect((native.sources.last as UriAudioSource).uri.scheme, 'videre-cache');
    expect(native.sourcePositions.last, position);
    expect(native.nativePlaying, isTrue);

    expect(await menu.select(menu.choices.last), isTrue);
    expect((native.sources.last as UriAudioSource).uri.path, '/low');
    expect(native.sourcePositions.last, position);
    expect(native.nativePlaying, isTrue);
    expect(player.state.currentQueueId, playbackQueueId(song));
    expect(retryService.refreshMetadataCalls, 1);
    expect(retryService.retryCalls, 0);
    expect(retryService.instanceFallbackCalls, 0);
  });

  test('cached Music discards quality choices when playback changes', () async {
    final song = await reusedCacheSong();
    final native = _NativeAudio();
    final audio = create(native, video: song);
    await audio.playVideo(false);
    final gate = Completer<void>();
    retryService.refreshMetadataGate = gate;
    final loading = player.loadCachedMusicAudioQuality!();
    player.requestedSwitches++;
    gate.complete();
    expect(await loading, isNull);
    expect(player.musicAudioQuality, isNull);
    expect(native.sources, hasLength(1));
    expect(native.nativePlaying, isTrue);
  });

  Video multilingualWatch() => _video('watch', preferred).copyWith(
        adaptiveFormats: [
          _adaptive('${preferred.url}/dub', bitrate: '256000')
            ..audioTrack = const AudioTrack(id: 'es.1', displayName: 'Spanish'),
          _adaptive('${preferred.url}/original')
            ..audioTrack = const AudioTrack(
                id: 'en.1', displayName: 'English', audioIsDefault: true),
        ],
      );

  for (final refused in [false, true]) {
    test(
        'Watch HLS ${refused ? 'refusal' : 'rendition failure'} respects fallback policy',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final video = multilingualWatch()
          .copyWith(hlsUrl: '${preferred.url}/api/manifest/hls_playlist/watch');
      final native = _NativeAudio()
        ..errors.add(PlayerException(-1, 'HLS unavailable', 0,
            mediaAccessRefused: refused, renditionUnplayable: !refused));
      final audio = create(native, video: video);
      player.emit(player.state.copyWith(isHidden: false));
      await audio.playVideo(false, startAt: const Duration(seconds: 16));
      expect(native.sources.first, isA<HlsAudioSource>());
      final hls = native.sources.first as HlsAudioSource;
      expect(hls.preferredAudioLanguage, isNull);
      expect(hls.preferredAudioLabel, isNull);
      if (refused) {
        expect(native.sources, hasLength(1));
        expect(native.nativePlaying, isFalse);
      } else {
        expect(native.sources, hasLength(2));
        expect((native.sources.last as UriAudioSource).uri.path, '/original');
        expect(
            native.sourcePositions, everyElement(const Duration(seconds: 16)));
        expect(native.nativePlaying, isTrue);
      }
    });
  }

  for (final scenario in [
    'healthy',
    'rendition unavailable',
    'manifest only',
    'plain 403',
    'cooldown',
  ]) {
    test('ChocolateMoo Music automatic HLS fallback after $scenario', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const origin = 'https://eu.yt.chocolatemoo53.com';
      const account = Server(url: origin);
      await db.upsertServer(account);
      await db.useServer(account);
      final selected = await db.getCurrentlySelectedServer();
      const id = 'music000001';
      const hls = '$origin/api/manifest/hls_variant/fixture';
      final video = _video(id, selected).copyWith(
          queueEntryId: 'music-occurrence',
          playbackConnection: BackendPlayback(selected),
          backendPlayback: null,
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          adaptiveFormats: [
            if (scenario != 'manifest only')
              for (var quality = 0; quality < 5; quality++)
                _adaptive('$origin/direct-$quality',
                    bitrate: '${192000 - quality * 32000}'),
          ],
          formatStreams: [],
          hlsUrl: hls);
      player.emit(player.state
          .copyWith(videos: [video], isHidden: false, playQueue: ListQueue()));
      final native = _NativeAudio();
      if (scenario == 'rendition unavailable') {
        native.errors.add(PlayerException(0, 'Unsupported rendition', 0,
            renditionUnplayable: true));
      } else if (scenario == 'plain 403') {
        native.errors.add(
            PlayerException(0, 'Refused media', 0, mediaAccessRefused: true));
      } else if (scenario == 'cooldown') {
        native.errors.add(
            PlayerException(0, 'Rate limited', 0, hasInstanceCooldown: true));
      }
      final audio = create(native, video: video);
      const position = Duration(seconds: 13);
      await audio.playVideo(false, startAt: position);

      final usesManifest =
          scenario == 'manifest only' || scenario == 'rendition unavailable';
      final refused = scenario == 'plain 403' || scenario == 'cooldown';
      expect(native.sources,
          hasLength(scenario == 'rendition unavailable' ? 2 : 1));
      final opened = native.sources.cast<UriAudioSource>();
      if (scenario != 'manifest only') {
        expect(opened.first, isA<ProgressiveAudioSource>());
        expect(opened.first.sourceUrl, '$origin/direct-0');
      }
      if (usesManifest) {
        expect(opened.last, isA<HlsAudioSource>());
        expect(opened.last.sourceUrl, '$hls?local=true');
        final manifest = opened.last as HlsAudioSource;
        expect(manifest.preferredAudioLanguage, isNull);
        expect(manifest.preferredAudioLabel, isNull);
      }
      expect(native.sourcePositions, everyElement(position));
      expect(native.nativePlaying, !refused);
      expect(player.state.currentQueueId, playbackQueueId(video));
      expect(
          player.state.currentlyPlaying!.playbackConnection!.server, selected);
      expect(player.refreshCalls, 0);
      expect(retryService.retryCalls, 0);
      expect(retryService.metadataCalls, 0);
      expect(retryService.instanceFallbackCalls, 0);
    });
  }

  for (final scenario in [
    'primary',
    'backup',
    'next backup',
    'one-off',
    'authorization refusal',
  ]) {
    test('Watch stale manifest recovery preserves the $scenario route',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const primary = Server(id: 'watch-primary', url: 'https://watch.example');
      const backup = Server(id: 'watch-backup', url: 'https://backup.example');
      const next = Server(id: 'watch-next', url: 'https://next.example');
      final nextBackup = scenario == 'next backup';
      final useBackup = scenario == 'backup' || nextBackup;
      for (final account in [primary, backup, next]) {
        await db.upsertServer(account);
      }
      await InstanceActivityPreferences.save(
          db,
          InstanceActivity.video,
          InstanceActivityPreference(
            primaryChoice: InstanceActivityPreferences.choiceId(primary),
            backups: [
              if (useBackup) InstanceActivityPreferences.choiceId(backup),
              if (nextBackup) InstanceActivityPreferences.choiceId(next),
            ],
          ));
      final plan = scenario == 'one-off'
          ? ActivityInstanceRoute.forPlaybackChoice(
              db, InstanceActivity.video, primary)
          : await ActivityInstanceRoute.resolve(db, InstanceActivity.video,
              publicContent: true);
      final request = BackendPlayback(plan.primary, activityRoute: plan);
      final route =
          useBackup ? request.nextInstance(plan.takeNextBackup()!) : request;
      final chosen = nextBackup ? next : route.server;
      const id = 'watchtest01';
      final original = Video(
          videoId: id,
          queueEntryId: 'watch-occurrence',
          title: 'Watch details',
          isListed: true,
          lengthSeconds: 120,
          playbackConnection: route,
          playbackSourceId: Object(),
          dashUrl: '${route.server.url}/manifest.mpd',
          adaptiveFormats: [],
          formatStreams: []);
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.path == '/manifest.mpd') {
          return http.Response('Manifest unavailable',
              scenario == 'authorization refusal' ? 403 : 404,
              request: request);
        }
        expect(request.url.path, '/api/v1/videos/$id');
        const headers = {'content-type': 'application/json'};
        if (nextBackup && request.url.origin == backup.url) {
          return http.Response('{"error":"Instance unavailable"}', 503,
              request: request, headers: headers);
        }
        return http.Response(
            jsonEncode(Video(videoId: id, isListed: true, adaptiveFormats: [
              _adaptive('${request.url.origin}/audio.m4a'),
            ], formatStreams: const []).toJson()),
            200,
            request: request,
            headers: headers);
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      player.realWatchRefresh = true;
      player.emit(player.state.copyWith(
          videos: [original], isHidden: false, playQueue: ListQueue()));
      final native = _NativeAudio();
      final audio = create(native, video: original);
      const position = Duration(seconds: 19);
      await audio.playVideo(false, startAt: position);

      expect(requests.first,
          Uri.parse('${route.server.url}/manifest.mpd?local=true'));
      expect(player.state.currentQueueId, playbackQueueId(original));
      expect((await db.getCurrentlySelectedServer()).accountId,
          preferred.accountId);
      if (scenario == 'authorization refusal') {
        expect(requests, hasLength(1));
        expect(player.refreshCalls, 0);
        expect(native.sources, isEmpty);
        expect(native.nativePlaying, isFalse);
      } else {
        expect(player.refreshCalls, 1);
        expect(requests.last.origin, chosen.url);
        expect(requests.last.path, '/api/v1/videos/$id');
        final refreshOrigins =
            requests.skip(1).map((request) => request.origin).toList();
        expect(refreshOrigins,
            nextBackup ? [backup.url, backup.url, next.url] : [chosen.url]);
        expect(native.sources, hasLength(1));
        expect((native.sources.single as UriAudioSource).sourceUrl,
            '${chosen.url}/audio.m4a');
        expect(native.sourcePositions, [position]);
        expect(native.nativePlaying, isTrue);
        expect(
            player.state.currentlyPlaying!.playbackConnection!.server, chosen);
        expect(player.state.currentlyPlaying!.playbackConnection!.activityRoute,
            same(plan));
        expect(player.state.currentlyPlaying!.title, original.title);
      }
    });
  }

  for (final (scenario, status, offer) in [
    ('blocked', 302, true),
    ('cooldown', 302, false),
    ('refused', 403, false),
    ('after start', 200, false),
    ('bad gateway', 502, true),
    ('unavailable', 503, true),
    ('gateway timeout', 504, true),
    ('server error', 500, false),
    ('challenge', 502, false),
    ('retry after', 503, false),
    ('account bound', 502, false),
    ('known duration', 502, false),
    ('refresh refused', 502, false),
    ('native transport', 302, false),
    ('native gateway', 302, true),
  ]) {
    test('Listen web player for an incomplete Watch manifest ($scenario)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const id = 'emptyclip01';
      const companion = 'https://companion.example';
      const redirect = '$companion/api/manifest/dash/id/$id';
      final approved =
          scenario == 'native transport' || scenario == 'native gateway';
      if (approved) {
        const proxy = MethodChannel('videre/proxy');
        messenger.setMockMethodCallHandler(proxy, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(proxy, null));
        await db.setMediaCompanionOrigin(preferred, companion, enabled: true);
        preferred = await db.getCurrentlySelectedServer();
      }
      final dash = '${preferred.url}/api/manifest/dash/id/$id';
      final source = _video(id, preferred).copyWith(
          backendPlayback: null,
          playbackConnection: BackendPlayback(preferred),
          watchSource: scenario == 'account bound'
              ? WatchVideoAccount.fromServer(preferred)
              : null,
          lengthSeconds: scenario == 'known duration' ? 120 : 0,
          dashUrl: dash,
          formatStreams: const []);
      final requests = <String>[];
      final client = MockClient((request) async {
        if (request.url.path == '/api/v1/videos/$id') {
          requests.add('${request.url.origin}${request.url.path}');
          return http.Response(jsonEncode(source.toJson()), 200,
              request: request, headers: {'content-type': 'application/json'});
        }
        requests.add(request.url.toString());
        if (scenario == 'after start') {
          return http.Response('<MPD type="static"><Period/></MPD>', 200,
              request: request);
        }
        return http.Response('', status, request: request, headers: {
          if (status == 302) 'location': redirect,
          if (scenario == 'challenge') 'www-authenticate': 'Basic',
          if (scenario == 'cooldown' || scenario == 'retry after')
            'retry-after': '60',
        });
      });
      addTearDown(client.close);
      service = Service(httpClient: client, wait: (_) async {});
      final native = _NativeAudio();
      if (approved) {
        player.realWatchRefresh = true;
        native.errors.addAll(List.generate(
            2,
            (_) => scenario == 'native transport'
                ? _retryable()
                : PlayerException(0, 'Source error', 0,
                    backendRetryable: true, manifestHttpStatus: 502)));
      }
      if (scenario == 'refresh refused') {
        player.refreshError = InvidiousServiceError('Denied', statusCode: 403);
      }
      final audio = create(native, video: source);
      player.emit(player.state.copyWith(videos: [source], isHidden: false));
      await audio.playVideo(false);
      if (scenario == 'after start') {
        expect(native.nativePlaying, isTrue);
        audio.onPlaybackError(
            PlayerException(0, 'Blocked', 0, mediaOriginBlocked: true));
      } else if (approved) {
        expect(native.sources.cast<DashAudioSource>().map((s) => s.sourceUrl),
            [redirect, redirect]);
        expect(player.state.currentlyPlaying?.playbackSourceId, isNotNull);
      } else {
        expect(native.sources, isEmpty);
      }
      expect(requests, [
        '$dash?local=true',
        if (approved) ...[
          '${preferred.url}/api/v1/videos/$id',
          '$dash?local=true'
        ],
      ]);
      final failure = player.recordingPlaybackFailure!;
      expect(failure.instance?.url, preferred.url);
      if (scenario == 'blocked' || scenario == 'after start') {
        expect(failure.reason, PlaybackFailureReason.separateMediaHost);
      }
      if ((offer && status >= 500) || approved) {
        final error = failure.error as PlayerException;
        expect(error.backendRetryable, isTrue);
        final locals = await AppLocalizations.delegate.load(const Locale('en'));
        final details = recordingFailureDetails(locals, error, failure.stage);
        final code = approved ? 502 : status;
        expect(error.manifestHttpStatus, offer ? code : isNull);
        expect(
            details,
            offer
                ? contains(locals.playbackFailureHttpStatus(code))
                : locals.playbackFailureAudio);
        expect(player.refreshCalls, 1);
      }
      expect(failure.webPlayerVideoId, offer ? id : isNull);
    });
  }

  test('Listen checks a published MPD without replacing the playing source',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setUseDash(false);
    final dash = '${preferred.url}/api/manifest/dash/id/watch';
    const body = '<MPD type="static"><Period>'
        '<AdaptationSet id="2" contentType="audio" lang="en">'
        '<Label>English Dubbed</Label><Role value="dub"/></AdaptationSet>'
        '<AdaptationSet id="3" contentType="audio" lang="fr">'
        '<Label>French Original Stable Volume</Label><Role value="original"/></AdaptationSet>'
        '<AdaptationSet id="4" contentType="audio" lang="fr">'
        '<Label>French Original</Label><Role value="original"/>'
        '<Role value="main"/></AdaptationSet></Period></MPD>';
    final video = _video('watch', preferred)
        .copyWith(dashUrl: dash, formatStreams: const [], adaptiveFormats: [
      _adaptive('${preferred.url}/regular')
        ..audioTrack = const AudioTrack(
            id: 'fr.1', displayName: 'French Original', audioIsDefault: true),
    ]);
    final requests = <Uri>[];
    var fail = true;
    final client = MockClient((request) async {
      requests.add(request.url);
      expect(request.url.path, '/api/manifest/dash/id/watch');
      return http.Response(fail ? 'No manifest' : body, fail ? 404 : 200,
          request: request);
    });
    addTearDown(client.close);
    service = Service(httpClient: client, wait: (_) async {});
    final native = _NativeAudio();
    final audio = create(native, video: video);
    player.emit(player.state.copyWith(videos: [video], isHidden: false));
    await audio.playVideo(false);
    final original = native.sources.single;
    const position = Duration(seconds: 19);
    native.nativePosition = position;
    expect(audio.canCheckOtherAudioTracks, isTrue);
    expect(await audio.checkOtherAudioTracks(), isFalse);
    expect(native.sources, [original]);
    expect(native.nativePlaying, isTrue);
    expect(audio.canCheckOtherAudioTracks, isTrue);
    fail = false;
    expect(await audio.checkOtherAudioTracks(), isTrue);
    expect(native.sources, [original]);
    expect(native.nativePosition, position);
    expect(native.nativePlaying, isTrue);
    expect(audio.selectedWatchAudioTrackId, 'fr.1');
    expect(player.savedWatchAudioTrackId, isNull);
    expect(audio.watchAudioTracks.map((track) => track.id),
        unorderedEquals(['fr.1', 'en.dubbed', 'fr.original.stable-volume']));
    expect(requests, hasLength(2));
    expect(
        await audio.selectWatchAudioTrack('fr.original.stable-volume'), isTrue);
    expect(native.sources, hasLength(2));
    expect(
        (native.sources.last as DashAudioSource).preferredAudioAdaptationSetId,
        '3');
    expect(native.sourcePositions.last, position);
    expect(audio.selectedWatchAudioTrackId, 'fr.original.stable-volume');
    expect(requests, hasLength(2));
    player.switchAudio(false);
    expect(
        player.watchManifestFor(video)?.trackId, 'fr.original.stable-volume');
  });

  test('Listen leaves ambiguous main audio to the decoder and resets to auto',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setUseDash(true);
    final dash = '${preferred.url}/api/manifest/dash/id/watch';
    const body = '<MPD type="static"><Period>'
        '<AdaptationSet id="2" contentType="audio" lang="en">'
        '<Label>English Dubbed</Label><Role value="dub"/></AdaptationSet>'
        '<AdaptationSet id="3" contentType="audio" lang="fr">'
        '<Label>French Original Stable Volume</Label><Role value="original"/>'
        '<Role value="main"/></AdaptationSet>'
        '<AdaptationSet id="4" contentType="audio" lang="fr">'
        '<Label>French Original</Label><Role value="original"/>'
        '<Role value="main"/></AdaptationSet></Period></MPD>';
    final video = _video('watch', preferred).copyWith(
        dashUrl: dash, formatStreams: const [], adaptiveFormats: const []);
    final client = MockClient(
        (request) async => http.Response(body, 200, request: request));
    addTearDown(client.close);
    service = Service(httpClient: client, wait: (_) async {});
    final native = _NativeAudio()..defaultAudioAdaptationSetId = '3';
    final audio = create(native, video: video);
    player.emit(player.state.copyWith(videos: [video], isHidden: false));
    expect(player.watchAudioPreferenceFor(video), isNotNull);
    await audio.playVideo(false);
    expect(
        (native.sources.single as DashAudioSource)
            .preferredAudioAdaptationSetId,
        isNull);
    expect(audio.selectedWatchAudioTrackId, 'fr.original.stable-volume');
    expect(audio.defaultWatchAudioTrackId, 'fr.original.stable-volume');
    expect(player.savedWatchAudioTrackId, isNull);
    expect(await audio.selectOriginalWatchAudioTrack(), isTrue);
    expect(
        (native.sources.last as DashAudioSource).preferredAudioAdaptationSetId,
        '4');
    expect(audio.selectedWatchAudioTrackId, 'fr.original');
    expect(audio.defaultWatchAudioTrackId, isNull);
    expect(player.watchAudioPreferenceIsOriginal, isTrue);
    expect(await audio.selectWatchAudioTrack(null), isTrue);
    expect(
        (native.sources.last as DashAudioSource).preferredAudioAdaptationSetId,
        isNull);
    expect(audio.selectedWatchAudioTrackId, 'fr.original.stable-volume');
    expect(audio.defaultWatchAudioTrackId, 'fr.original.stable-volume');
    expect(player.savedWatchAudioTrackId, isNull);
    player.switchAudio(false);
    expect(
        player.watchManifestFor(video)?.trackId, 'fr.original.stable-volume');
  });

  test('published Watch manifest variants remain distinct through Listen',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final url = '${preferred.url}/api/manifest/dash/id/watch?local=true';
    const body = '<MPD type="static"><Period>'
        '<AdaptationSet id="2" contentType="audio" lang="en">'
        '<Label>English Dubbed</Label><Role value="dub"/></AdaptationSet>'
        '<AdaptationSet id="3" contentType="audio" lang="fr">'
        '<Label>French Original Stable Volume</Label><Role value="original"/></AdaptationSet>'
        '<AdaptationSet id="4" contentType="audio" lang="fr">'
        '<Label>French Original</Label><Role value="original"/>'
        '<Role value="main"/></AdaptationSet></Period></MPD>';
    final video = _video('watch', preferred).copyWith(
        dashUrl: url, formatStreams: const [], adaptiveFormats: const []);
    final native = _NativeAudio()..defaultAudioAdaptationSetId = '4';
    final audio = create(native, video: video);
    player.emit(player.state
        .copyWith(videos: [video], isHidden: false, isAudio: false));
    player.rememberWatchManifestAudio(video, (
      url: url,
      dash: true,
      inlineDashManifest: body,
      generated: false,
      language: 'fr',
      label: 'French Original Stable Volume',
      trackId: 'fr.original.stable-volume'
    ));
    await player.saveWatchAudioChoice(video, 'fr.original.stable-volume',
        label: 'French Original Stable Volume');
    player.switchAudio(true);
    await audio.playVideo(false, startAt: const Duration(seconds: 13));
    expect(
        (native.sources.last as DashAudioSource).preferredAudioAdaptationSetId,
        '3');
    expect(audio.selectedWatchAudioTrackId, 'fr.original.stable-volume');
    expect(
        audio.watchAudioTracks.map((track) => track.id),
        unorderedEquals(
            ['en.dubbed', 'fr.original.stable-volume', 'fr.original']));
    expect(await audio.selectWatchAudioTrack('fr.original'), isTrue);
    expect(
        (native.sources.last as DashAudioSource).preferredAudioAdaptationSetId,
        '4');
    expect(audio.selectedWatchAudioTrackId, 'fr.original');
    player.switchAudio(false);
    expect(player.watchAudioPreferenceFor(video)?.trackId, 'fr.original');
    expect(player.watchManifestFor(video)?.label, 'French Original');
    expect(player.watchManifestFor(video)?.inlineDashManifest, body);

    player.switchAudio(true);
    player.rememberWatchAudioTrack(video, 'en.other');
    await player.saveWatchAudioChoice(video, 'en.other');
    player.switchAudio(false);
    expect(player.watchManifestFor(video), isNull);
    expect(player.watchAudioPreferenceFor(video)?.trackId, 'en.other');
  });

  test('Watch audio selection preserves queue, seeks and Pause across reload',
      () async {
    final video = multilingualWatch();
    final queue = [video, _video('next', preferred)];
    final native = _NativeAudio();
    final audio = create(native, video: video);
    player.emit(player.state.copyWith(videos: queue, isHidden: false));
    await audio.playVideo(false, startAt: const Duration(seconds: 16));

    expect((native.sources.single as UriAudioSource).uri.path, '/original');
    expect(audio.selectedWatchAudioTrackId, 'en.1');
    expect(player.savedWatchAudioTrackId, isNull);
    expect(audio.watchAudioTracks.map((track) => track.id),
        unorderedEquals(['en.1', 'es.1']));
    expect(player.musicAudioQuality, isNull);

    final mounting = Completer<void>();
    final gate = Completer<void>();
    native.onLoad = mounting.complete;
    native.loadGate = gate;
    native.nativePosition = const Duration(seconds: 24);
    final switching = audio.selectWatchAudioTrack('es.1');
    await mounting.future;
    expect((native.sources.last as UriAudioSource).uri.path, '/dub');
    expect(native.sourcePositions.last, const Duration(seconds: 24));
    expect(await audio.selectWatchAudioTrack('en.1'), isFalse);
    final reads = native.progressCalls;
    native.progressSamples.add(_progress(1, 24));
    final positionDuringLoad = await audio.sampleMusicVideoPosition();
    final readsDuringLoad = native.progressCalls - reads;
    native.progressSamples.clear();
    audio.pause();
    audio.seek(const Duration(seconds: 27));
    gate.complete();
    expect(await switching, isTrue);
    expect(positionDuringLoad, isNull);
    expect(readsDuringLoad, 0);
    expect(native.nativePosition, const Duration(seconds: 27));
    expect(native.nativePlaying, isFalse);
    expect(audio.selectedWatchAudioTrackId, 'es.1');
    expect(player.savedWatchAudioTrackId, 'es.1');
    expect(player.savedWatchAudioLabel, 'Spanish');
    expect(player.state.videos, queue);
    expect(player.state.currentQueueId, playbackQueueId(video));

    native.onLoad = null;
    native.loadGate = null;
    player.refreshedVideo = video.copyWith(adaptiveFormats: [
      _adaptive('${preferred.url}/refreshed-other', bitrate: '320000')
        ..audioTrack = const AudioTrack(
            id: 'fr.1', displayName: 'French', audioIsDefault: true),
      _adaptive('${preferred.url}/refreshed-dub')
        ..audioTrack = const AudioTrack(id: 'es.4', displayName: 'Spanish'),
    ]);
    audio.onPlaybackError(_retryable());
    await _flush();
    expect(player.refreshCalls, 1);
    expect((native.sources.last as UriAudioSource).uri.path, '/refreshed-dub');
    expect(audio.selectedWatchAudioTrackId, 'es.4');
    expect(native.nativePosition, const Duration(seconds: 27));
    expect(native.nativePlaying, isFalse);
    expect(await audio.selectWatchAudioTrack(null), isTrue);
    expect(
        (native.sources.last as UriAudioSource).uri.path, '/refreshed-other');
    expect(player.savedWatchAudioTrackId, isNull);
    expect(native.nativePlaying, isFalse);
  });

  test('a failed Watch alternate reopens the previous track at its playhead',
      () async {
    final native = _NativeAudio();
    final audio = create(native, video: multilingualWatch());
    player.emit(player.state.copyWith(isHidden: false));
    const position = Duration(seconds: 34);
    await audio.playVideo(false, startAt: position);
    expect(native.nativePlaying, isTrue);
    native.errors.add(_retryable());

    final database = db;
    final held = _HeldServerDb(database);
    db = held;
    addTearDown(() => db = database);
    final switching = audio.selectWatchAudioTrack('es.1');
    await held.requested.future.timeout(const Duration(seconds: 5));
    expect(native.nativePlaying, isTrue);
    const stoppedAt = Duration(seconds: 44);
    native.nativePosition = stoppedAt;
    held.selected.complete(preferred);
    expect(await switching, isFalse);
    expect(native.sources.map((source) => (source as UriAudioSource).uri.path),
        ['/original', '/dub', '/original']);
    expect(native.sourcePositions, [position, stoppedAt, stoppedAt]);
    expect(native.nativePlaying, isTrue);
    expect(audio.selectedWatchAudioTrackId, 'en.1');
    expect(player.savedWatchAudioTrackId, isNull);
    expect(audio.state.error, isNull);
    expect(retryService.retryCalls, 0);
    expect(await audio.selectWatchAudioTrack('unverified'), isFalse);
    expect(native.sources, hasLength(3));
  });

  for (final seekDuringSelection in [false, true]) {
    test('an audio track selection respects EOF, seek=$seekDuringSelection',
        () async {
      final native = _NativeAudio();
      final audio = create(native, video: multilingualWatch());
      player.emit(player.state.copyWith(isHidden: false));
      await audio.playVideo(false, startAt: const Duration(seconds: 117));

      final database = db;
      final held = _HeldServerDb(database);
      db = held;
      addTearDown(() => db = database);
      final switching = audio.selectWatchAudioTrack('es.1');
      await held.requested.future.timeout(const Duration(seconds: 5));
      native.nativePosition = const Duration(seconds: 120);
      native.nativeProcessingState = ProcessingState.completed;
      final completed =
          native_audio.PlayerState(true, ProcessingState.completed);
      audio.onStateStreamChange(completed);
      if (seekDuringSelection) {
        audio.seek(const Duration(seconds: 65));
        native.onLoad =
            () => native.nativeProcessingState = ProcessingState.ready;
      }
      held.selected.complete(preferred);
      final switched = await switching;
      audio.onStateStreamChange(completed);
      expect(
          native.position, Duration(seconds: seekDuringSelection ? 65 : 120));
      expect(native.seeks, isEmpty);
      expect(switched, seekDuringSelection);
      expect(native.sources, hasLength(seekDuringSelection ? 2 : 1));
      expect(
          player.events.where((event) => event.state == MediaState.completed),
          hasLength(seekDuringSelection ? 0 : 1));
    });
  }

  test('audio admitted at a deferred seek to EOF waits for explicit replay',
      () async {
    final native = _NativeAudio();
    final audio = create(native, video: multilingualWatch());
    player.emit(player.state.copyWith(isHidden: false));
    await audio.playVideo(false, startAt: const Duration(seconds: 117));

    final database = db;
    final held = _HeldServerDb(database);
    db = held;
    addTearDown(() => db = database);
    final switching = audio.selectWatchAudioTrack('es.1');
    await held.requested.future.timeout(const Duration(seconds: 5));
    const end = Duration(seconds: 120);
    audio.seek(end);
    native.onLoad =
        () => native.nativeProcessingState = ProcessingState.completed;
    held.selected.complete(preferred);

    expect(await switching, isTrue);
    expect(native.sourcePositions.last, end);
    expect(native.position, end);
    expect(native.seeks, isEmpty);
    expect(native.nativePlaying, isFalse);
    expect(player.events.where((event) => event.state == MediaState.completed),
        hasLength(1));

    audio.play();
    expect(native.seeks, [Duration.zero]);
    expect(native.nativePlaying, isTrue);
  });

  for (final (longer, playDuringSelection) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
        'changing an ended audio track keeps explicit transport, longer=$longer play=$playDuringSelection',
        () async {
      final native = _NativeAudio();
      final audio = create(native, video: multilingualWatch());
      player.emit(player.state.copyWith(isHidden: false));
      await audio.playVideo(false, startAt: const Duration(seconds: 117));

      const end = Duration(seconds: 120);
      native.nativePosition = end;
      native.nativeProcessingState = ProcessingState.completed;
      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.completed));
      // At the terminal queue boundary the parent's Play intent can outlive
      // the completed decoder. Changing tracks alone must still stay paused.
      expect(player.shouldStartPlayback, isTrue);
      native.loadDuration = longer ? const Duration(seconds: 130) : end;
      native.onLoad = () => native.nativeProcessingState =
          longer ? ProcessingState.ready : ProcessingState.completed;

      final database = db;
      final held = _HeldServerDb(database);
      db = held;
      addTearDown(() => db = database);
      final switching = audio.selectWatchAudioTrack('es.1');
      await held.requested.future.timeout(const Duration(seconds: 5));
      if (playDuringSelection) audio.play();
      held.selected.complete(preferred);

      expect(await switching, isTrue);
      expect(native.position, playDuringSelection ? Duration.zero : end);
      expect(native.nativePlaying, playDuringSelection);
      expect(native.seeks, isEmpty);
      expect(
          player.events.where((event) => event.state == MediaState.completed),
          hasLength(1));
    });
  }

  test('an alternate rejected before mount still delivers deferred transport',
      () async {
    final native = _NativeAudio();
    final audio = create(native, video: multilingualWatch());
    player.emit(player.state.copyWith(isHidden: false));
    await audio.playVideo(false, startAt: const Duration(seconds: 34));
    audio.pause();
    final database = db;
    final held = _HeldServerDb(database);
    db = held;
    try {
      final switching = audio.selectWatchAudioTrack('es.1');
      await held.requested.future.timeout(const Duration(seconds: 5));
      const position = Duration(seconds: 48);
      audio.seek(position);
      audio.play();
      expect(native.seeks, isEmpty);
      expect(native.nativePlaying, isFalse);

      held.selected.complete(preferred.copyWith(url: 'https://other.example'));
      expect(await switching, isFalse);
      expect(native.sources, hasLength(1));
      expect(native.nativePosition, position);
      expect(native.nativePlaying, isTrue);
      expect(audio.selectedWatchAudioTrackId, 'en.1');
    } finally {
      db = database;
    }
  });

  test('unavailable Music quality falls back and reports the actual rendition',
      () async {
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred).copyWith(
            musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'),
            adaptiveFormats: [
              _adaptive('${preferred.url}/hi'),
              _adaptive('${preferred.url}/lo', bitrate: '64000')
            ]));
    await audio.playVideo(false);
    final menu = player.musicAudioQuality!;
    native.errors.add(_retryable());
    expect(await menu.select(menu.choices.last), isFalse);
    expect(player.musicAudioQuality!.effective?.bitrate, 128000);
    expect(player.musicAudioQuality!.selected, isNull);
    expect(native.nativePlaying, isTrue);
    expect(retryService.retryCalls, 0);
    final oldMenu = player.musicAudioQuality!;
    player.requestedSwitches++;
    final before = native.sources.length;
    expect(await oldMenu.select(oldMenu.choices.last), isFalse);
    expect(native.sources, hasLength(before));
  });

  test('Music streaming default applies on load and after a track override',
      () async {
    await settings.setMusicStreamingQuality(MusicStreamingQuality.dataSaver);
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          adaptiveFormats: [
            _adaptive('${preferred.url}/hi'),
            _adaptive('${preferred.url}/lo', bitrate: '64000'),
            _adaptive('${preferred.url}/unknown', bitrate: ''),
            _adaptive('https://unrelated.example/untrusted', bitrate: '10000'),
          ],
        ));

    await audio.playVideo(false);
    final menu = player.musicAudioQuality!;
    expect(menu.choices.map((quality) => quality.bitrate), [128000, 64000]);
    expect(menu.effective?.bitrate, 64000);
    expect(menu.selected, isNull);
    expect((native.sources.single as UriAudioSource).uri.path, '/lo');

    expect(await menu.select(menu.choices.first), isTrue);
    expect(player.musicAudioQuality!.selected?.bitrate, 128000);
    expect(await player.musicAudioQuality!.select(null), isTrue);
    expect(player.musicAudioQuality!.effective?.bitrate, 64000);
    expect(player.musicAudioQuality!.selected, isNull);

    await settings.setMusicStreamingQuality(MusicStreamingQuality.highest);
    expect(await player.musicAudioQuality!.select(null), isTrue);
    expect(player.musicAudioQuality!.effective?.bitrate, 128000);
    expect(player.musicAudioQuality!.selected, isNull);
    expect(retryService.retryCalls, 0);
  });

  test('proxy audio-only responses route adaptive audio through the instance',
      () async {
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred)
            .copyWith(formatStreams: [], adaptiveFormats: [
          _adaptive('https://r1.googlevideo.com/videoplayback?id=song&itag=140')
        ]));
    await audio.playVideo(false);
    final source = native.sources.single as UriAudioSource;
    expect(source.uri.toString(),
        'https://instance.example/videoplayback?id=song&itag=140&host=r1.googlevideo.com');
    expect(source.headers?['Cookie'], contains('ROUTE=0'));
    expect(source.headers?['X-Instance'], 'kept');
    expect(audio.state.error, isNull);
  });

  for (final legacyProxy in [false, true]) {
    test('adaptive audio stays proxied with saved use-proxy=$legacyProxy',
        () async {
      await db.saveSetting(SettingsValue('use-proxy', '$legacyProxy'));
      final native = _NativeAudio();
      final audio = create(native,
          video: _video('song', preferred).copyWith(adaptiveFormats: [
            _adaptive('https://r1.googlevideo.com/audio-low', bitrate: '64000'),
            _adaptive('https://r1.googlevideo.com/audio'),
          ]));
      await audio.playVideo(false);
      final source = native.sources.single as UriAudioSource;
      expect(source.uri.path, '/audio');
      expect(source.uri.host, 'instance.example');
      expect(source.uri.queryParameters, {'host': 'r1.googlevideo.com'});
      expect(source.headers?['Cookie'], contains('ROUTE=0'));
      expect(audio.state.error, isNull);
    });

    test(
        'combined fallback stays on the instance with saved use-proxy=$legacyProxy',
        () async {
      await db.saveSetting(SettingsValue('use-proxy', '$legacyProxy'));
      final native = _NativeAudio();
      final audio = create(native,
          video: _video('song', preferred).copyWith(adaptiveFormats: [
            _adaptive('https://unrelated.example/unsafe'),
            _adaptive('not-a-url'),
          ]));
      await audio.playVideo(false);
      expect((native.sources.single as UriAudioSource).uri.toString(),
          'https://instance.example/song.mp4');
      expect(audio.state.error, isNull);
    });
  }

  test('audio-only proxy skips invalid URLs and never selects legacy HD720',
      () async {
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred).copyWith(formatStreams: [
          FormatStream('https://instance.example/legacy', '22', 'video/mp4',
              'hd720', 'mp4', 'h264', '720p', '720p', '1280x720'),
        ], adaptiveFormats: [
          _adaptive('https://unrelated.example/unsafe', bitrate: '300000'),
          _adaptive('https://user:password@r1.googlevideo.com/unsafe',
              bitrate: '200000'),
          _adaptive('https://r1.googlevideo.com/audio'),
        ]));
    await audio.playVideo(false);
    expect((native.sources.single as UriAudioSource).uri.toString(),
        'https://instance.example/audio?host=r1.googlevideo.com');
  });

  test('failed adaptive audio tries the combined source before another backend',
      () async {
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native,
        video: _video('song', preferred).copyWith(adaptiveFormats: [
          _adaptive('https://r1.googlevideo.com/audio'),
        ]));
    await audio.playVideo(false, startAt: const Duration(seconds: 37));

    expect(retryService.retryCalls, 0);
    expect(native.sources.map((source) => (source as UriAudioSource).uri.path),
        ['/audio', '/song.mp4']);
    expect(native.sourcePositions,
        [const Duration(seconds: 37), const Duration(seconds: 37)]);
    expect((native.sources.last as UriAudioSource).headers?['Cookie'],
        contains('ROUTE=0'));
    expect(native.playCalls, 1);
    expect(audio.state.error, isNull);
  });

  for (final duringPlayback in [false, true]) {
    test(
        'an origin block tries only remaining admitted formats, during playback=$duringPlayback',
        () async {
      final blocked =
          PlayerException(0, 'Source error', 0, mediaOriginBlocked: true);
      final native = _NativeAudio();
      if (!duringPlayback) native.errors.add(blocked);
      final audio = create(native,
          video: _video('song', preferred).copyWith(
              adaptiveFormats: [_adaptive('${preferred.url}/audio')]));
      await audio.playVideo(false, startAt: const Duration(seconds: 21));
      if (duringPlayback) {
        audio.onPlaybackError(blocked);
        await _flush();
      }
      expect(
          native.sources
              .cast<UriAudioSource>()
              .map((source) => source.uri.path),
          ['/audio', '/song.mp4']);
      expect(native.sourcePositions, everyElement(const Duration(seconds: 21)));
      expect(player.events.where((event) => event.state == MediaState.error),
          isEmpty);
      audio.onPlaybackError(blocked);
      await _flush();
      expect(native.sources, hasLength(2));
      final failure = player.events
          .where((event) => event.state == MediaState.error)
          .single
          .value as RecordingPlaybackFailure;
      expect(failure.reason, PlaybackFailureReason.separateMediaHost);
      expect(failure.instance?.url, preferred.url);
      expect(failure.stage, RecordingFailureStage.audio);
      expect(player.refreshCalls, 0);
      expect(retryService.retryCalls, 0);
    });
  }

  for (final rewound in [false, true]) {
    test(
        'late Music origin block skips the failed same-URL prepared source, rewound=$rewound',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const origin = 'https://eu.yt.chocolatemoo53.com';
      const companion = 'https://eu.yt-comp1.chocolatemoo53.com';
      const media = '$origin/videoplayback?sig=a%2fb&part=1&part=2';
      const account = Server(url: origin);
      const proxy = MethodChannel('videre/proxy');
      messenger.setMockMethodCallHandler(proxy, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(proxy, null));
      await db.upsertServer(account);
      await db.setMediaCompanionOrigin(account, companion, enabled: true);
      await db.useServer(account);
      final selected = await db.getCurrentlySelectedServer();
      final video = _video('song', selected).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        adaptiveFormats: [_adaptive(media)],
        formatStreams: [],
      );
      player.preparedOpening = media;
      final native = _NativeAudio();
      final audio = create(native, video: video);
      await audio.playVideo(false, startAt: Duration.zero);
      final prepared = native.sources.single as UriAudioSource;
      expect(prepared.sourceUrl, player.preparedOpening);
      expect(prepared.mediaCompanions, isNull);

      const beforeSeek = Duration(seconds: 37);
      if (rewound) {
        native.nativePosition = beforeSeek;
        audio.seek(Duration.zero);
        expect(native.seeks, [Duration.zero]);
        expect(native.nativePosition, Duration.zero);
      }
      final position = Duration(seconds: rewound ? 1 : 10);
      // A late decoder event can still expose the position before the seek.
      native.nativePosition =
          rewound ? beforeSeek : const Duration(seconds: 11);
      native.progressSamples.add(_progress(12, position.inSeconds));
      final blocked =
          PlayerException(0, 'Source error', 0, mediaOriginBlocked: true);
      audio.onPlaybackError(blocked);
      await _flush();

      expect(native.sources, hasLength(2));
      final fallback = native.sources.last as UriAudioSource;
      expect(fallback.uri, prepared.uri);
      expect(fallback.mediaCompanions?['origins'], [companion]);
      expect(native.sourcePositions, [Duration.zero, position]);
      expect(audio.state.error, isNull);
      expect(native.playing, isTrue);

      audio.onPlaybackError(blocked);
      await _flush();
      expect(native.sources, hasLength(2));
      expect(player.events.last.value, isA<RecordingPlaybackFailure>());
      expect(player.refreshCalls, 0);
      expect(retryService.retryCalls, 0);
    });
  }

  for (final duringPlayback in [false, true]) {
    test(
        'Music tries remaining renditions before another upload, during playback=$duringPlayback',
        () async {
      final previousCatalog = musicCatalogService;
      final catalog = _MissingMusicCatalog();
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      player.emit(player.state.copyWith(isHidden: false));
      final missing =
          PlayerException(2004, 'Source error', 0, uploadUnavailable: true);
      final native = _NativeAudio();
      if (!duringPlayback) native.errors.add(missing);
      final source = _video('song', preferred).copyWith(
          backendPlayback: BackendPlayback(preferred, backendRetries: 0),
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          adaptiveFormats: [_adaptive('${preferred.url}/audio')]);
      final audio = create(native, video: source);
      const position = Duration(seconds: 21);
      await audio.playVideo(false, startAt: position);
      if (duringPlayback) {
        audio.onPlaybackError(missing);
        await _flush();
      }
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
          ['/audio', '/song.mp4']);
      expect(catalog.originals, isEmpty);
      audio.onPlaybackError(missing);
      await _flush();
      expect(catalog.originals, [source]);
      expect(native.sourcePositions, everyElement(position));
      expect(player.events.last.value, PlaybackFailureReason.uploadUnavailable);
      expect(retryService.instanceFallbackCalls, 0);
      expect(player.unavailableOccurrences, isEmpty);
    });
  }

  for (final skip in [false, true]) {
    test(
        'an unplayable Music decoder exhausts renditions before playlist recovery, skip=$skip',
        () async {
      player
        ..playlistTraversal = true
        ..skipAlternate = skip;
      await settings.setMusicAutoReconnect(false);
      player.emit(player.state.copyWith(isHidden: false));
      final previousCatalog = musicCatalogService;
      final catalog = _MissingMusicCatalog();
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      final native = _NativeAudio();
      final source = _video('song', preferred).copyWith(
          queueEntryId: 'playlist-occurrence',
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
          adaptiveFormats: [_adaptive('${preferred.url}/audio')]);
      final audio = create(native, video: source);
      await audio.playVideo(false, startAt: const Duration(seconds: 21));
      final unsupported =
          PlayerException(1, 'Renderer error', 0, renditionUnplayable: true);
      audio.onPlaybackError(unsupported);
      await _flush();
      expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path),
          ['/audio', '/song.mp4']);
      expect(native.sourcePositions, everyElement(const Duration(seconds: 21)));
      expect(catalog.originals, isEmpty);
      expect(player.unavailableOccurrences, isEmpty);

      audio.onPlaybackError(unsupported);
      await _flush();
      expect(catalog.originals, [if (!skip) source]);
      expect(player.unavailableOccurrences.single.occurrenceId,
          'playlist-occurrence');
      expect(native.nativePlaying, isFalse);
      expect(retryService.instanceFallbackCalls, 0);
    });
  }

  test(
      'a terminal Music error between native ready and source setup is handled once',
      () async {
    // Keep a real rate change pending at admission. An already matching
    // initial rate no longer requires a round trip to Android.
    final native = _NativeAudio()
      ..nativeSpeed = 1.25
      ..speedGate = Completer<void>();
    player
      ..playlistTraversal = true
      ..skipAlternate = true;
    final audio = create(native,
        video: _video('song', preferred).copyWith(
            queueEntryId: 'ready-then-failed',
            musicMetadata:
                const MusicMetadata(title: 'Song', artist: 'Artist')));
    final loading = audio.playVideo(false);
    await _flush();
    expect(native.sources, hasLength(1));
    expect(native.playCalls, 0);
    expect(native.nativeSpeed, 1);
    final error =
        PlayerException(1, 'Renderer error', 0, renditionUnplayable: true);
    audio.onPlaybackError(error);
    audio.onPlaybackError(error);
    native.speedGate!.complete();
    await loading;
    await _flush();
    expect(native.sources, hasLength(1));
    expect(native.playCalls, 0);
    expect(
        player.unavailableOccurrences.single.occurrenceId, 'ready-then-failed');
  });

  test(
      'a playlist song offering no renditions uses the selected failure policy',
      () async {
    expect(MusicStartupMeasurements.start(), isTrue);
    addTearDown(MusicStartupMeasurements.stop);
    player
      ..startupTrace = MusicPlaybackTrace()
      ..playlistTraversal = true
      ..skipAlternate = true;
    final source = _video('no-streams', preferred).copyWith(
        queueEntryId: 'no-renditions',
        formatStreams: [],
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final native = _NativeAudio();
    await create(native, video: source).playVideo(false);
    expect(native.sources, isEmpty);
    expect(player.unavailableOccurrences.single.occurrenceId, 'no-renditions');
    expect(MusicStartupMeasurements.summary!.failures,
        {MusicPlaybackFault.noRendition: 1});
  });

  test('web player requires a public, online, incomplete recording', () {
    const source = Video(
        videoId: 'emptyclip01',
        isListed: true,
        lengthSeconds: 0,
        dashUrl: 'https://instance.example/api/manifest/dash/id/emptyclip01',
        formatStreams: [],
        adaptiveFormats: []);
    expect(RecordingPlaybackFailure.webPlayerIdFor(source), source.videoId);
    for (final excluded in [
      source.copyWith(isListed: null),
      source.copyWith(isListed: false),
      source.copyWith(title: Video.privatePlaceholderTitle),
      source.copyWith(paid: true),
      source.copyWith(premium: true),
      source.copyWith(watchSource: WatchVideoAccount.fromServer(preferred)),
      source.copyWith(liveNow: true),
      source.copyWith(isUpcoming: true),
      source.copyWith(downloadPlaybackOnly: true),
      source.copyWith(explicitMusicDownload: 'saved'),
      source.copyWith(
          playbackSourceId: const CachedMusicPlayback('owner', 'song')),
      source.copyWith(lengthSeconds: 30),
    ]) {
      expect(RecordingPlaybackFailure.webPlayerIdFor(excluded), isNull);
    }
  });

  for (final skip in [false, true]) {
    test('incomplete Music metadata preserves the queue (skip=$skip)',
        () async {
      final previousCatalog = musicCatalogService;
      final catalog = _MissingMusicCatalog();
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      player
        ..playlistTraversal = true
        ..skipAlternate = skip;
      const id = 'emptysong01';
      final source = _video(id, preferred).copyWith(
          queueEntryId: 'same-occurrence',
          backendPlayback: null,
          playbackConnection: BackendPlayback(preferred),
          lengthSeconds: 0,
          dashUrl: '${preferred.url}/api/manifest/dash/id/$id',
          formatStreams: const [],
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final native = _NativeAudio();
      await create(native, video: source).playVideo(false);
      expect(native.sources, isEmpty);
      expect(retryService.retryCalls, 0);
      expect(retryService.instanceFallbackCalls, 0);
      expect(catalog.originals, isEmpty);
      expect(player.unavailableOccurrences, isEmpty);
      expect(player.playbackFailureReason,
          PlaybackFailureReason.temporaryStreamFailure);
      expect(player.recordingPlaybackFailure?.webPlayerVideoId, id);
    });
  }

  test('a rejected alternate decoder offers a remaining ambiguous recording',
      () async {
    player.emit(player.state.copyWith(isHidden: false));
    final original = _video('original001', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final upload = _video('another0001', preferred).copyWith(
        playbackConnection: BackendPlayback(preferred),
        adaptiveFormats: [_adaptive('${preferred.url}/audio')]);
    final uncertain = upload.copyWith(videoId: 'another0002');
    var advances = 0;
    final cursor = MusicAlternateUploadCursor((current) async {
      expect(current(), isTrue);
      advances++;
      return MusicAlternateUploadResult(MusicAlternateUploadStatus.choose,
          choices: [uncertain]);
    });
    final source = MusicAlternateUpload(upload,
            confident: true, remainingCandidates: cursor)
        .playbackFor(original);
    final rejected =
        PlayerException(1, 'Renderer error', 0, renditionUnplayable: true);
    final native = _NativeAudio()..errors.addAll([rejected, rejected]);
    await create(native, video: source).playVideo(false);
    expect(advances, 1);
    expect(cursor.hasNext, isFalse);
    expect(player.alternateMusicUploadChoices.value, [uncertain]);
    expect(musicTimelineId(player.state.currentlyPlaying!), upload.videoId);
    expect(player.events.last.value, PlaybackFailureReason.chooseMusicUpload);
  });

  for (final manual in [true, false]) {
    test(
        'only explicit choices change membership after advancing playback (manual=$manual)',
        () async {
      player.emit(player.state.copyWith(isHidden: false));
      final original = _video('original001', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final upload = _video('another0001', preferred).copyWith(
          playbackConnection: BackendPlayback(preferred),
          adaptiveFormats: [_adaptive('${preferred.url}/audio')]);
      final playback =
          MusicAlternateUpload(upload, confident: true, userSelected: manual)
              .playbackFor(original);
      final library = MusicLibraryService.forProfile(db, db.profileId);
      await library.save(MusicLibraryEntry.song(original));
      final native = _NativeAudio();
      final audio = create(native, video: playback);
      await audio.playVideo(false);
      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.ready));
      Future<void> sample(int seconds, int position) async {
        native.progressSamples.add(_progress(seconds, position));
        await audio.checkForStalledPlayback();
        await _flush();
      }

      await sample(0, 5);
      await sample(2, 5);
      expect(library.savedSong(original.videoId), isNotNull);
      audio.seek(const Duration(seconds: 20));
      await sample(4, 20);
      expect(library.savedSong(original.videoId), isNotNull);
      await sample(6, 22);
      expect(library.savedSong(upload.videoId), manual ? isNotNull : isNull);
      expect(library.savedSong(original.videoId), manual ? isNull : isNotNull);
    });
  }

  test('a muxed-only performance becomes ready on its actual media source',
      () async {
    player.emit(player.state.copyWith(isHidden: false));
    final original = _video('original001', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final alternate = MusicAlternateUpload(_video('another0001', preferred),
        confident: true, sameRecording: false, userSelected: true);
    final native = _NativeAudio()
      ..nativeProcessingState = ProcessingState.buffering;
    final audio = create(native, video: alternate.playbackFor(original));
    await audio.playVideo(false);
    expect(native.sources, hasLength(1));
    expect((native.sources.single as ProgressiveAudioSource).uri.path,
        '/another0001.mp4');
    expect(player.playingAnotherMusicUpload, isFalse);
    native.nativeProcessingState = ProcessingState.ready;
    audio.onStateStreamChange(
        native_audio.PlayerState(true, ProcessingState.ready));
    expect(player.playingAnotherMusicUpload, isTrue);
  });

  test(
      'a missing rendition following a blocked rendition does not trigger upload recovery',
      () async {
    final previousCatalog = musicCatalogService;
    final catalog = _MissingMusicCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previousCatalog);
    player.emit(player.state.copyWith(isHidden: false));
    final native = _NativeAudio()
      ..errors.addAll([
        PlayerException(0, 'Blocked', 0, mediaOriginBlocked: true),
        PlayerException(2004, 'Gone', 0, uploadUnavailable: true),
      ]);
    final source = _video('song', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        adaptiveFormats: [_adaptive('${preferred.url}/audio')]);
    await create(native, video: source).playVideo(false);
    final failure = player.events.last.value as RecordingPlaybackFailure;
    expect(failure.reason, PlaybackFailureReason.separateMediaHost);
    expect(catalog.originals, isEmpty);
  });

  test('direct audio metadata on an unapproved media host reports its cause',
      () async {
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred).copyWith(
          formatStreams: [],
          adaptiveFormats: [_adaptive('https://media.instance.example/audio')],
        ));
    await audio.playVideo(false);
    expect(native.sources, isEmpty);
    final failure = player.events
        .where((event) => event.state == MediaState.error)
        .single
        .value as RecordingPlaybackFailure;
    expect(failure.reason, PlaybackFailureReason.separateMediaHost);
    expect(failure.instance?.url, preferred.url);
    expect(player.refreshCalls, 0);
    expect(retryService.retryCalls, 0);
  });

  test(
      'credentials changed while an origin fallback buffers prevent audio restart',
      () async {
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred)
            .copyWith(adaptiveFormats: [_adaptive('${preferred.url}/audio')]));
    await audio.playVideo(false);
    final initialPlays = native.playCalls;
    final held = native.loadGate = Completer<void>();
    try {
      audio.onPlaybackError(PlayerException(0, 'Media source blocked', 0,
          mediaOriginBlocked: true));
      await _flush();
      expect(native.sources, hasLength(2));
      await db.upsertServer((await db.getCurrentlySelectedServer())
          .copyWith(authToken: 'changed-test-token'));
      held.complete();
      await _flush();
      expect(native.playCalls, initialPlays);
      expect(native.playing, isFalse);
      expect(audio.state.error, isNotNull);
      expect(player.refreshCalls, 0);
      expect(retryService.retryCalls, 0);
    } finally {
      if (!held.isCompleted) held.complete();
    }
  });

  test('a final unrelated decoder error supersedes an earlier origin block',
      () async {
    final native = _NativeAudio()
      ..errors.addAll([
        PlayerException(0, 'Source error', 0, mediaOriginBlocked: true),
        PlayerException(4001, 'Unsupported codec', 0)
      ]);
    final audio = create(native,
        video: _video('song', preferred)
            .copyWith(adaptiveFormats: [_adaptive('${preferred.url}/audio')]));
    await audio.playVideo(false);
    expect(native.sources, hasLength(2));
    final failure = player.events
        .where((event) => event.state == MediaState.error)
        .single
        .value as RecordingPlaybackFailure;
    expect(failure.reason, isNull);
    expect(failure.stage, RecordingFailureStage.audio);
    expect((failure.error as PlayerException).code, 4001);
    expect(retryService.retryCalls, 0);
  });

  for (final (advertised, selected) in [
    ('https://invidious.nerdvpn.de', 'http://$nerdVpnOnionHost'),
    ('http://$nerdVpnOnionHost', 'https://invidious.nerdvpn.de'),
  ]) {
    test('NerdVPN audio fallback stays on selected $selected', () async {
      final account = preferred.copyWith(url: selected);
      await db.upsertServer(account);
      await db.useServer(account);
      const signed = 'sig=a%2Fb%2Bc&x=one&x=two&host=rr1.googlevideo.com';
      final native = _NativeAudio()..errors.add(_retryable());
      final audio = create(native,
          video: _video('song', account).copyWith(
            adaptiveFormats: [
              _adaptive('$advertised/videoplayback?$signed&itag=140'),
            ],
            formatStreams: [
              FormatStream(
                  '$advertised/videoplayback?$signed&itag=18',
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
      await audio.playVideo(false, startAt: const Duration(seconds: 37));

      final sources = native.sources.cast<UriAudioSource>();
      expect(sources.map((source) => source.uri.toString()), [
        '$selected/videoplayback?$signed&itag=140',
        '$selected/videoplayback?$signed&itag=18',
      ]);
      for (final source in sources) {
        expect(source.headers?['Cookie'], contains('ROUTE=0'));
        expect(source.headers?['Cookie'], contains('login=kept'));
        expect(source.headers?['X-Instance'], 'kept');
      }
      expect(retryService.retryCalls, 0);
      expect(native.sourcePositions,
          [const Duration(seconds: 37), const Duration(seconds: 37)]);
      expect(native.playCalls, 1);
      expect(audio.state.error, isNull);
    });
  }

  test(
      'saved direct preference cannot send adaptive audio or credentials to Google',
      () async {
    await db.saveSetting(SettingsValue('use-proxy', 'false'));
    final native = _NativeAudio();
    final audio = create(native,
        video: _video('song', preferred).copyWith(adaptiveFormats: [
          _adaptive('https://r1.googlevideo.com/audio'),
        ]));
    await audio.playVideo(false);
    final source = native.sources.single as UriAudioSource;
    expect(source.uri.toString(),
        'https://instance.example/audio?host=r1.googlevideo.com');
    expect(source.headers?['Cookie'], contains('ROUTE=0'));
    expect(source.headers?['X-Instance'], 'kept');
  });

  test('unknown decoder errors do not switch backends', () async {
    final native = _NativeAudio()
      ..errors.add(PlayerException(4001, 'Unsupported codec', 0));
    final audio = create(native);
    await audio.playVideo(false);
    expect(retryService.retryCalls, 0);
    expect(native.sources, hasLength(1));
    expect(player.events.where((event) => event.state == MediaState.error),
        hasLength(1));
  });

  test('Music submits a remote route only after native playhead advancement',
      () async {
    final original = _video('recording01', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final upload = _video('alternate01', preferred)
        .copyWith(adaptiveFormats: [_adaptive('${preferred.url}/audio')]);
    final source =
        MusicAlternateUpload(upload, confident: true).playbackFor(original);
    final evidence =
        MusicRecommendationPlayability.forProfile(db, db.profileId);
    player.emit(player.state.copyWith(isHidden: false));
    final native = _NativeAudio();
    final audio = create(native, video: source);
    await audio.playVideo(false, startAt: const Duration(seconds: 40));
    expect(audio.state.error, isNull);
    expect(evidence.exactEvidenceForTesting(upload.videoId, preferred), isNull);
    // Neither a UI progress update nor the initial resumed position shows
    // the decoder playing the new source.
    audio.onPositionChanged(const Duration(seconds: 41));
    native.progressSamples.addAll([_progress(1, 40), _progress(2, 40)]);
    await audio.checkForStalledPlayback();
    await audio.checkForStalledPlayback();
    expect(evidence.exactEvidenceForTesting(upload.videoId, preferred), isNull);
    native.progressSamples.add(_progress(3, 41));
    await audio.checkForStalledPlayback();
    expect(evidence.exactEvidenceForTesting(upload.videoId, preferred), isTrue);
    expect(
        evidence.exactEvidenceForTesting(original.videoId, preferred), isNull);
  });

  test('a failed Music decoder advances through ranked uploads until one plays',
      () async {
    final route = BackendPlayback(preferred, backendRetries: 0);
    const music = MusicMetadata(title: 'Song', artist: 'Artist');
    final original = _video('recording01', preferred).copyWith(
        musicMetadata: music,
        playbackConnection: route,
        backendPlayback: route,
        queueEntryId: 'chosen-occurrence');
    Video candidate(String id) => _video(id, preferred).copyWith(
        musicMetadata: music,
        playbackConnection: route,
        backendPlayback: route,
        adaptiveFormats: [_adaptive('${preferred.url}/$id')]);
    final closest = candidate('candidate01');
    final next = candidate('candidate02');
    var cursorReads = 0;
    final cursor = MusicAlternateUploadCursor((active) async {
      expect(active(), isTrue);
      cursorReads++;
      return MusicAlternateUploadResult(MusicAlternateUploadStatus.ready,
          automatic: next);
    });
    final oldCatalog = musicCatalogService;
    final catalog =
        _MissingMusicCatalog(MusicAlternateUploadStatus.ready, closest, cursor);
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = oldCatalog);
    player.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(player);
    player.emit(player.state.copyWith(videos: [original], isHidden: false));
    final decoderFailure = PlayerException(1, 'Decode failed', 0,
        androidMediaFailure: AndroidMediaFailure.decoder);
    final native = _NativeAudio()..errors.add(decoderFailure);
    final first = create(native, video: original);
    await first.playVideo(false);
    expect(catalog.originals, [original]);
    final attempted = player.state.currentlyPlaying!;
    expect(musicTimelineId(attempted), closest.videoId);
    expect(player.musicAlternateUploadReady.value, isFalse);

    // Handle the source-change command with the same native error on the next
    // upload. No second search occurs: the original ranked cursor is consumed.
    native.errors.addAll([decoderFailure, decoderFailure]);
    final second = create(native, video: attempted);
    await second.playVideo(false);
    expect(cursorReads, 1);
    final replacement = player.state.currentlyPlaying!;
    expect(musicTimelineId(replacement), next.videoId);
    expect(replacement.videoId, original.videoId);
    expect(player.state.currentQueueId, original.queueEntryId);
    expect(player.musicAlternateUploadReady.value, isFalse);

    final third = create(native, video: replacement);
    await third.playVideo(false);
    expect(native.sources.cast<UriAudioSource>().map((s) => s.uri.path), [
      '/recording01.mp4',
      '/candidate01',
      '/candidate01.mp4',
      '/candidate02'
    ]);
    expect(native.nativePlaying, isTrue);
    third.onStateStreamChange(
        native_audio.PlayerState(true, ProcessingState.ready));
    expect(player.musicAlternateUploadReady.value, isTrue);
    expect(catalog.originals, hasLength(1));
  });

  test('terminal Music decoder failure lowers confidence until real playback',
      () async {
    final error = PlayerException(1, 'Decoder failed to open', 0,
        androidMediaFailure: AndroidMediaFailure.decoder);
    final native = _NativeAudio()..errors.add(error);
    final source = _video('recording01', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final evidence =
        MusicRecommendationPlayability.forProfile(db, db.profileId);
    evidence.recordPlayback(
        source, source.backendPlayback!, MusicPlayabilityOutcome.played);
    expect(evidence.exactEvidenceForTesting(source.videoId, preferred), isTrue);
    player.emit(player.state.copyWith(isHidden: false));
    final audio = create(native, video: source);
    await audio.playVideo(false);
    expect(audio.state.error, isNotNull);
    expect(
        evidence.exactEvidenceForTesting(source.videoId, preferred), isFalse);
    await audio.playVideo(false);
    expect(
        evidence.exactEvidenceForTesting(source.videoId, preferred), isFalse);
    native.progressSamples.addAll([_progress(1, 0), _progress(2, 1)]);
    await audio.checkForStalledPlayback();
    await audio.checkForStalledPlayback();
    expect(evidence.exactEvidenceForTesting(source.videoId, preferred), isTrue);
  });

  for (final manuallySelected in [false, true]) {
    test(
        'invalid remote Music keeps manual and automatic routes separate, manual=$manuallySelected',
        () async {
      final error = PlayerException(0, 'Source error', 0,
          androidMediaFailure: AndroidMediaFailure.invalidProgressiveMedia);
      final route = manuallySelected
          ? BackendPlayback.manual(preferred, '0')
          : BackendPlayback(preferred, backendRetries: 0);
      const music = MusicMetadata(title: 'Song', artist: 'Artist');
      final source = _video('recording01', preferred)
          .copyWith(backendPlayback: route, musicMetadata: music);
      final alternate = _video('alternate01', preferred).copyWith(
          playbackConnection: route,
          musicMetadata: music,
          adaptiveFormats: [_adaptive('${preferred.url}/alternate')]);
      final previousCatalog = musicCatalogService;
      final catalog =
          _MissingMusicCatalog(MusicAlternateUploadStatus.ready, alternate);
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      final evidence =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      evidence.recordPlayback(source, route, MusicPlayabilityOutcome.played);
      final preparation =
          player.manualMusicPreparer = _RecordMusicPreparation();
      player.emit(player.state.copyWith(isHidden: false));
      final audio = create(_NativeAudio()..errors.add(error), video: source);
      await audio.playVideo(false);
      expect(
          evidence.exactEvidenceForTesting(source.videoId, preferred), isFalse);
      expect(evidence.exactEvidenceForTesting(alternate.videoId, preferred),
          isNull);
      expect(catalog.originals, [if (!manuallySelected) source]);
      expect(catalog.routes, [if (!manuallySelected) preferred]);
      if (!manuallySelected) {
        final selected = (preparation.entries.single as Video).playbackSourceId;
        expect(
            selected,
            isA<MusicAlternateUpload>()
                .having((match) => match.upload.videoId, 'alternate recording',
                    alternate.videoId)
                .having((match) => match.allowSavingMatch, 'saved replacement',
                    isFalse));
      } else {
        expect(preparation.entries, isEmpty);
      }
    });
  }

  for (final (label, candidateError, shouldContinue) in [
    (
      'an invalid media document',
      PlayerException(0, 'Source error', 0,
          androidMediaFailure: AndroidMediaFailure.invalidProgressiveMedia),
      true
    ),
    (
      'an unavailable upload',
      PlayerException(0, 'Source error', 0, uploadUnavailable: true),
      true
    ),
    ('a transport error', _retryable(), false),
    (
      'an origin refusal',
      PlayerException(0, 'Source error', 0, mediaOriginBlocked: true),
      false
    ),
  ]) {
    test('invalid remote Music continues within a verified page after $label',
        () async {
      final invalid = PlayerException(0, 'Source error', 0,
          androidMediaFailure: AndroidMediaFailure.invalidProgressiveMedia);
      final route = BackendPlayback(preferred, backendRetries: 0);
      const music = MusicMetadata(title: 'Song', artist: 'Artist');
      final source = _video('recording01', preferred)
          .copyWith(backendPlayback: route, musicMetadata: music);
      Video alternative(String id) => _video(id, preferred).copyWith(
          playbackConnection: route,
          musicMetadata: music,
          adaptiveFormats: [_adaptive('${preferred.url}/$id')]);
      final first = alternative('alternate01');
      final second = alternative('alternate02');
      var resumed = 0;
      final cursor = MusicAlternateUploadCursor((active) async {
        expect(active(), isTrue);
        resumed++;
        return MusicAlternateUploadResult(MusicAlternateUploadStatus.ready,
            automatic: second);
      });
      final previousCatalog = musicCatalogService;
      final catalog =
          _MissingMusicCatalog(MusicAlternateUploadStatus.ready, first, cursor);
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = previousCatalog);
      final preparation =
          player.manualMusicPreparer = _RecordMusicPreparation(failures: {
        first.videoId: ManualMusicSourceFailure(candidateError,
            failedRemoteSource: (
              route: route,
              quality: MusicStreamingQuality.auto
            ))
      });
      player.emit(player.state.copyWith(isHidden: false));
      final audio = create(_NativeAudio()..errors.add(invalid), video: source);
      await audio.playVideo(false);
      expect(catalog.originals, [source]);
      expect(preparation.entries.cast<Video>().map(musicTimelineId),
          [first.videoId, if (shouldContinue) second.videoId]);
      expect(resumed, shouldContinue ? 1 : 0);
      for (final upload in preparation.entries.cast<Video>()) {
        expect(
            (upload.playbackSourceId! as MusicAlternateUpload).allowSavingMatch,
            isFalse);
      }
      final evidence =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      expect(evidence.exactEvidenceForTesting(first.videoId, preferred),
          shouldContinue ? isFalse : isNull);
      expect(
          evidence.exactEvidenceForTesting(second.videoId, preferred), isNull);
    });
  }

  for (final (label, playback, error) in [
    (
      'pause',
      (_Audio audio) => audio.pause(),
      PlayerException(1, 'Decoder failed', 0,
          androidMediaFailure: AndroidMediaFailure.decoder)
    ),
    (
      'seek',
      (_Audio audio) => audio.seek(const Duration(seconds: 42)),
      PlayerException(1, 'Decoder failed', 0,
          androidMediaFailure: AndroidMediaFailure.decoder)
    ),
    (
      'unclassified HTTP failure',
      (_Audio _) {},
      PlayerException(2004, 'HTTP 404', 0)
    ),
    ('transport failure', (_Audio _) {}, _retryable()),
  ]) {
    test('Music playability evidence survives a $label', () async {
      final source = _video('recording01', preferred).copyWith(
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final evidence =
          MusicRecommendationPlayability.forProfile(db, db.profileId);
      evidence.recordPlayback(
          source, source.backendPlayback!, MusicPlayabilityOutcome.played);
      player.emit(player.state.copyWith(isHidden: false));
      final native = _NativeAudio();
      final audio = create(native, video: source);
      await audio.playVideo(false);
      if (error.backendRetryable) {
        retryService.backendRetryError = const BackendPlaybackFailure();
      }
      playback(audio);
      audio.onPlaybackError(error);
      await _flush();
      expect(
          evidence.exactEvidenceForTesting(source.videoId, preferred), isTrue);
    });
  }

  test('audio buffering and native pause stay coherent in the media session',
      () async {
    final video = _video('ordinary-video', preferred);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [video],
            currentlyPlaying: video),
        settings);
    final handler = app_main.mediaHandler = MediaHandler(controller);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    final observed = <(AudioProcessingState, bool, bool, bool)>[];
    void recordSession() {
      final state = handler.playbackState.value;
      observed.add((
        state.processingState,
        state.playing,
        state.controls.contains(MediaControl.play),
        state.controls.contains(MediaControl.pause),
      ));
    }

    try {
      await audio.playVideo(false, startAt: const Duration(seconds: 37));
      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.buffering));
      await _flush();
      recordSession();

      // Buffered-position updates must not claim that the decoder is ready.
      audio.onBufferChanged(const Duration(seconds: 45));
      await _flush();
      recordSession();

      // Audio focus can pause the native player while it is still buffering.
      native.nativePlaying = false;
      audio.onStateStreamChange(
          native_audio.PlayerState(false, ProcessingState.buffering));
      await _flush();
      recordSession();

      native.nativePlaying = true;
      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.buffering));
      await _flush();
      recordSession();

      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.ready));
      await _flush();
      recordSession();

      expect(observed, [
        (AudioProcessingState.buffering, true, false, true),
        (AudioProcessingState.buffering, true, false, true),
        // On Android, ready/false maps to PAUSED and exposes the Play button.
        (AudioProcessingState.ready, false, true, false),
        (AudioProcessingState.buffering, true, false, true),
        (AudioProcessingState.ready, true, false, true),
      ]);
      expect(controller.state.isPlaying, isTrue);
      expect(native.sources, hasLength(1));
      expect(native.playCalls, 1);
      expect(retryService.retryCalls, 0);
      expect(audio.state.error, isNull);
    } finally {
      await audio.close();
      await controller.close();
    }
  });

  test('rechecks the scope of a queued seek before it reaches native audio',
      () async {
    final video = _video('song', preferred);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [video],
            currentlyPlaying: video),
        settings);
    controller.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(controller);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    try {
      await audio.playVideo(false);
      var current = true;
      final command = MediaCommand(MediaCommandType.seek,
          value: const Duration(seconds: 8), canExecute: () => current);
      audio.handleCommand(command);
      expect(native.seeks, [const Duration(seconds: 8)]);

      current = false;
      audio.handleCommand(command);
      expect(native.seeks, [const Duration(seconds: 8)]);
    } finally {
      await audio.close();
      await controller.close();
    }
  });

  test(
      'terminal audio failure remains actionable until Play reloads the source',
      () async {
    final video = _video('song', preferred);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [video],
            currentlyPlaying: video),
        settings);
    controller.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(controller);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    try {
      await audio.playVideo(false, startAt: const Duration(seconds: 37));
      audio.setSpeed(1.5);
      audio.setPitchSemitones(12);
      expect(controller.state.isPlaying, isTrue);
      audio.onPlaybackError(PlayerException(4001, 'Source failed', 0));
      expect(native.nativePlaying, isFalse);
      expect(controller.state.isPlaying, isFalse);
      expect(controller.state.mediaEvent.state, MediaState.error);
      expect(audio.state.error, isNotNull);
      // A queued Pause from a failed parent Retry must not hide this error.
      audio.handleCommand(const MediaCommand(MediaCommandType.pause));
      expect(controller.state.mediaEvent.state, MediaState.error);

      final failure = controller.state.mediaEvent;
      audio.handleCommand(
          const MediaCommand(MediaCommandType.speed, value: 1.25));
      expect(controller.state.speed, 1.25);
      expect(controller.state.mediaEvent, same(failure));
      audio.handleCommand(const MediaCommand(MediaCommandType.pitch, value: 5));
      expect(controller.state.pitchSemitones, 5);
      audio.setSpeed(1.5);
      audio.setPitchSemitones(12);
      expect(controller.state.mediaEvent, same(failure));

      audio.onStateStreamChange(
          native_audio.PlayerState(true, ProcessingState.ready));
      audio.onDurationChanged(Duration.zero);
      audio.onPositionChanged(Duration.zero);
      audio.onBufferChanged(Duration.zero);
      await _flush();
      expect(controller.state.mediaEvent.state, MediaState.error);
      expect(controller.state.position, const Duration(seconds: 37));
      expect(controller.state.isPlaying, isFalse);

      retryService.metadataResult = video.copyWith(
          formatStreams: _video('fresh-song', preferred).formatStreams,
          backendPlayback: BackendPlayback(preferred),
          playbackSourceId: Object());
      retryService.metadataGate = Completer<void>();
      native.loadGate = Completer<void>();
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      await _flush();
      expect(retryService.metadataCalls, 1);
      expect(native.sources, hasLength(1));
      expect(controller.state.mediaEvent.state, MediaState.loading);
      expect(controller.state.isPlaying, isFalse);
      expect(native.playCalls, 1);

      // Another Play while the retry is pending changes intent, not readiness.
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      expect(retryService.metadataCalls, 1);
      expect(controller.state.isPlaying, isFalse);
      expect(controller.state.mediaEvent.state, MediaState.loading);
      expect(native.playCalls, 1);

      controller.seek(const Duration(seconds: 44));
      retryService.metadataGate!.complete();
      await _flush();
      expect(controller.state.mediaCommand!.type, MediaCommandType.switchVideo);
      audio.handleCommand(controller.state.mediaCommand!);
      await _flush();
      expect(native.sources, hasLength(2));
      expect(
          (native.sources.last as UriAudioSource).uri.path, '/fresh-song.mp4');
      expect(native.sourcePositions.last, const Duration(seconds: 44));

      // A pause while the explicit retry is loading must still win.
      controller.pause();
      audio.handleCommand(controller.state.mediaCommand!);
      native.loadGate!.complete();
      await _flush();
      expect(audio.state.error, isNull);
      expect(native.nativePlaying, isFalse);
      expect(controller.state.isPlaying, isFalse);
      expect(native.nativePosition, const Duration(seconds: 44));
      expect(native.nativeSpeed, 1.5);
      expect(native.nativePitch, 2);

      // Ordinary transport controls retain the admitted source.
      controller.play();
      audio.handleCommand(controller.state.mediaCommand!);
      expect(native.nativePlaying, isTrue);
      expect(controller.state.isPlaying, isTrue);
      controller.pause();
      audio.handleCommand(controller.state.mediaCommand!);
      expect(native.nativePlaying, isFalse);
      expect(controller.state.isPlaying, isFalse);
      expect(native.sources, hasLength(2));
    } finally {
      if (retryService.metadataGate case final gate? when !gate.isCompleted) {
        gate.complete();
      }
      if (native.loadGate case final gate? when !gate.isCompleted) {
        gate.complete();
      }
      await audio.close();
      await controller.close();
    }
  });

  test('Play after sparse music failure requests parent metadata hydration',
      () async {
    const video = Video(videoId: 'song', lengthSeconds: 120);
    const position = Duration(seconds: 33);
    final controller = _HydratingPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            position: position,
            videos: [video],
            currentlyPlaying: video),
        settings);
    app_main.mediaHandler = MediaHandler(controller);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    try {
      await audio.playVideo(false, startAt: position);
      expect(audio.state.error, isNotNull);
      expect(controller.state.mediaEvent.state, MediaState.error);
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      await _flush();
      expect(controller.requests, [(video: video, startAt: position)]);
      expect(native.sources, isEmpty);
      expect(native.playCalls, 0);
      expect(controller.state.isPlaying, isFalse);
      expect(controller.state.mediaEvent.state, MediaState.error);
    } finally {
      await audio.close();
      await controller.close();
    }
  });

  test('terminal audio Play resets exhausted refresh and backend budgets',
      () async {
    final exhaustedRoute = BackendPlayback(preferred).next()!.next()!;
    final initial = _video('song', preferred).copyWith(
        backendPlayback: exhaustedRoute,
        playbackConnection: exhaustedRoute,
        playbackSourceId: Object());
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [initial],
            currentlyPlaying: initial),
        settings);
    controller.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(controller);
    var current = initial;
    for (var attempt = 0; attempt < 2; attempt++) {
      current = (await controller.refreshCurrentPlayback(current,
          isCurrent: () => true))!;
    }
    expect(
        await controller.refreshCurrentPlayback(current, isCurrent: () => true),
        isNull);
    expect(retryService.refreshMetadataCalls, 2);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: current), controller, settings, native);
    try {
      await audio.playVideo(false, startAt: const Duration(seconds: 24));
      audio.onPlaybackError(PlayerException(4001, 'Source failed', 0));
      final freshRoute = BackendPlayback(preferred);
      retryService.metadataResult = _video('song', preferred).copyWith(
          formatStreams: _video('fresh-song', preferred).formatStreams,
          backendPlayback: freshRoute,
          playbackConnection: freshRoute,
          playbackSourceId: Object());
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      await _flush();
      expect(retryService.metadataCalls, 1);
      expect(controller.state.mediaCommand!.type, MediaCommandType.switchVideo);
      audio.handleCommand(controller.state.mediaCommand!);
      await _flush();
      expect(
          (native.sources.last as UriAudioSource).uri.path, '/fresh-song.mp4');
      expect(native.nativePosition, const Duration(seconds: 24));
      expect(controller.state.currentlyPlaying!.backendPlayback!.retries, 0);
      expect(
          await controller.refreshCurrentPlayback(
              controller.state.currentlyPlaying!,
              isCurrent: () => true),
          isNotNull);
      expect(retryService.refreshMetadataCalls, 3);
    } finally {
      await audio.close();
      await controller.close();
    }
  });

  test('failed manual audio metadata retains the item and permits another Play',
      () async {
    final video = _video('song', preferred);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [video],
            currentlyPlaying: video),
        settings);
    controller.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(controller);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    try {
      await audio.playVideo(false, startAt: const Duration(seconds: 24));
      audio.onPlaybackError(PlayerException(4001, 'Source failed', 0));
      retryService.metadataError = StateError('Unavailable');
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      await _flush();
      expect(retryService.metadataCalls, 1);
      expect(controller.state.currentlyPlaying?.videoId, 'song');
      expect(controller.state.position, const Duration(seconds: 24));
      expect(controller.state.mediaEvent.state, MediaState.error);
      expect(native.sources, hasLength(1));
      retryService.metadataError = null;
      retryService.metadataResult = _video('song', preferred);
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      await _flush();
      expect(retryService.metadataCalls, 2);
      expect(controller.state.mediaCommand!.type, MediaCommandType.switchVideo);
      audio.handleCommand(controller.state.mediaCommand!);
      await _flush();
      expect(native.sources, hasLength(2));
      expect(native.nativePlaying, isTrue);
    } finally {
      await audio.close();
      await controller.close();
    }
  });

  test('late manual audio retry cannot replace a newer queue selection',
      () async {
    final video = _video('song', preferred);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [video],
            currentlyPlaying: video),
        settings);
    controller.audioSession = await AudioSession.instance;
    app_main.mediaHandler = MediaHandler(controller);
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    final gate = retryService.metadataGate = Completer<void>();
    try {
      await audio.playVideo(false);
      audio.onPlaybackError(PlayerException(4001, 'Source failed', 0));
      retryService.metadataResult = _video('song', preferred);
      audio.handleCommand(const MediaCommand(MediaCommandType.play));
      await _flush();
      expect(retryService.metadataCalls, 1);
      final replacement = _video('replacement', preferred);
      await controller.switchToVideo(replacement);
      audio.handleCommand(controller.state.mediaCommand!);
      await _flush();
      gate.complete();
      await _flush();
      expect(controller.state.currentlyPlaying?.videoId, 'replacement');
      expect(audio.state.video?.videoId, 'replacement');
      expect(native.sources, hasLength(2));
      expect(
          (native.sources.last as UriAudioSource).uri.path, '/replacement.mp4');
      expect(native.nativePlaying, isTrue);
      expect(retryService.metadataCalls, 1);
    } finally {
      if (!gate.isCompleted) gate.complete();
      await _flush();
      await audio.close();
      await controller.close();
    }
  });

  test('audio admission honors a pause requested before metadata arrives',
      () async {
    final video = _video('song', preferred);
    final controller = _MediaSessionPlayer(
        PlayerState.init(null).copyWith(
            isAudio: true,
            isHidden: false,
            videos: [video],
            currentlyPlaying: video),
        settings);
    app_main.mediaHandler = MediaHandler(controller);
    // The parent retains this request while metadata loads, before the child
    // receives the switch command or mounts with the hydrated video.
    controller.pause();
    final native = _NativeAudio();
    final audio =
        _Audio(AudioPlayerState(video: video), controller, settings, native);
    try {
      await audio.playVideo(false, startAt: const Duration(seconds: 33));
      expect(native.sources, hasLength(1));
      expect(native.playCalls, 0);
      expect(native.nativePlaying, isFalse);
      expect(controller.state.isPlaying, isFalse);
      expect(native.nativePosition, const Duration(seconds: 33));
    } finally {
      await audio.close();
      await controller.close();
    }
  });

  const folder = 'content://media/tree/music';
  const uri = '$folder/document/opaque.m3u8';
  Future<LocalMusicLibrary> grantMusicFolder() async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/local_music');
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
              'getFolder' || 'pickFolder' => {'uri': folder, 'name': 'Music'},
              'listTracks' => [
                  {
                    'uri': uri,
                    'title': 'Audio file',
                    'artist': 'Band',
                    'durationMs': 60000
                  }
                ],
              'forgetFolder' => null,
              _ => throw UnimplementedError(call.method),
            });
    final library = LocalMusicLibrary.instance;
    addTearDown(() async {
      await library.disable();
      messenger.setMockMethodCallHandler(channel, null);
    });
    expect(await library.chooseFolder(), isTrue);
    return library;
  }

  test('device document IDs never select a network playlist decoder', () async {
    final library = await grantMusicFolder();
    final entry = localMusicPlaybackEntry(library.tracks.single, db.profileId)
        .copyWith(storageUri: 'https://other.example/playlist.m3u8');
    final native = _NativeAudio();
    player.emit(player.state.copyWith(offlineCurrentlyPlaying: entry));
    final audio =
        _Audio(AudioPlayerState(offlineVideo: entry), player, settings, native);
    players.add(audio);
    await audio.playVideo(true);
    final source = native.sources.single as ProgressiveAudioSource;
    expect(source.uri.toString(), uri);
    expect(source.headers, isNull);
    expect(source.playbackCache, isNull);
    expect(player.refreshCalls, 0);
  });

  for (final revoke in [false, true]) {
    test('matched Music falls back once on cold open (revoke grant: $revoke)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final library = await grantMusicFolder();
      final remote = _video('DeviceSong1', preferred).copyWith(
          queueEntryId: 'second-copy',
          lengthSeconds: 60,
          musicMetadata:
              const MusicMetadata(title: 'Audio file', artist: 'Band'));
      final local = (await prepareMatchedMusicFile(
          database: db,
          video: remote.copyWith(backendPlayback: null, formatStreams: null),
          primary: preferred,
          isCurrent: () => true))!;
      player.refreshedVideo = remote;
      final native = _NativeAudio();
      final loading = Completer<void>();
      final release = native.loadGate = Completer<void>();
      native.onLoad = loading.complete;
      if (!revoke) native.errors.add(PlayerException(1, 'Missing file', 0));
      final audio = create(native, video: local);
      const position = Duration(seconds: 19);
      final opening = audio.playVideo(false, startAt: position);
      await loading.future;
      expect((native.sources.single as ProgressiveAudioSource).uri.toString(),
          uri);
      expect(player.refreshCalls, 0);
      expect(native.playCalls, 0);
      if (revoke) await library.disable();
      native.onLoad = null;
      release.complete();
      await opening;

      expect(player.refreshCalls, 1);
      expect(native.sources, hasLength(2));
      expect(
          (native.sources.last as UriAudioSource).uri.path, '/DeviceSong1.mp4');
      expect(native.sourcePositions, [position, position]);
      expect(native.playCalls, 1);
      expect(player.state.currentQueueId, 'second-copy');
      expect(
          player.state.currentlyPlaying?.musicMetadata, remote.musicMetadata);
      expect(player.unavailableOccurrences, isEmpty);
    });
  }

  test('offline failures never request online metadata', () async {
    final native = _NativeAudio()..errors.add(_retryable());
    final audio = create(native,
        offlineVideo: const DownloadedVideo(
            videoId: 'offline',
            title: 'Offline',
            lengthSeconds: 120,
            quality: 'audio',
            audioOnly: true));
    await audio.playVideo(true);
    expect(native.sources, hasLength(1));
    expect(retryService.retryCalls, 0);
    expect(player.events.where((event) => event.state == MediaState.error),
        hasLength(1));
    // Resolving a private download path performs real asynchronous directory
    // I/O. Wait for source admission, rather than a fixed number of microtasks.
    final reloaded = audio.stream
        .firstWhere((state) => !state.loading && state.error == null);
    audio.handleCommand(const MediaCommand(MediaCommandType.play));
    await reloaded;
    expect(native.sources, hasLength(2));
    expect(native.nativePlaying, isTrue);
    expect(retryService.metadataCalls, 0);
    expect(player.refreshCalls, 0);
  });

  test(
      'an active playlist skips a deleted pinned Music download without a lookup',
      () async {
    player.playlistTraversal = true;
    final previousCatalog = musicCatalogService;
    final catalog = _MissingMusicCatalog();
    musicCatalogService = catalog;
    addTearDown(() => musicCatalogService = previousCatalog);
    final native = _NativeAudio();
    final entry = _video('saved-song', preferred).copyWith(
        queueEntryId: 'missing-file',
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'),
        explicitMusicDownload: 'a' * 64);
    await create(native, video: entry).playVideo(false);
    expect(player.unavailableOccurrences.single.occurrenceId, 'missing-file');
    expect(catalog.originals, isEmpty);
    expect(native.sources, isEmpty);
    expect(player.refreshCalls, 0);
    expect(retryService.metadataCalls, 0);
  });

  for (final offline in [false, true]) {
    test('audio loading retains the latest seek, offline=$offline', () async {
      final native = _NativeAudio()..loadGate = Completer<void>();
      final sourceLoading = Completer<void>();
      native.onLoad = sourceLoading.complete;
      final audio = create(native,
          offlineVideo: offline
              ? const DownloadedVideo(
                  videoId: 'offline',
                  title: 'Offline',
                  lengthSeconds: 120,
                  quality: 'audio',
                  audioOnly: true)
              : null);
      final loading =
          audio.playVideo(offline, startAt: const Duration(seconds: 12));
      await sourceLoading.future;
      expect(native.sources, hasLength(1));
      audio.seek(const Duration(seconds: 35));
      audio.seek(const Duration(seconds: 45));
      expect(native.seeks, isEmpty);
      audio.pause();
      native.loadGate!.complete();
      await loading;

      expect(native.seeks, [const Duration(seconds: 45)]);
      expect(native.nativePosition, const Duration(seconds: 45));
      expect(audio.state.audioPosition, const Duration(seconds: 45));
      expect(native.nativePlaying, isFalse);
      expect(retryService.retryCalls, 0);
    });
  }

  test('a paused Music opening keeps the latest seek during offload setup',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setMusicAudioOffload(MusicAudioOffload.whenSupported);
    final native = _HeldOffloadAudio()..loadGate = Completer<void>();
    final loading = Completer<void>();
    native.onLoad = loading.complete;
    final song = _video('next-song', preferred).copyWith(
        musicMetadata: const MusicMetadata(title: 'Next', artist: 'Band'));
    final audio = create(native, video: song);
    final opening = audio.playVideo(false);
    await loading.future.timeout(const Duration(seconds: 2));
    audio.pause();
    native.loadGate!.complete();
    await native.offloadRequested.future.timeout(const Duration(seconds: 2));
    const latest = Duration(seconds: 45);
    audio.seek(const Duration(seconds: 16));
    audio.seek(latest);
    native.releaseOffload.complete();
    await opening;

    expect(native.seeks, [latest]);
    expect(native.nativePosition, latest);
    expect(audio.state.audioPosition, latest);
    expect(native.playCalls, 0);
  });

  test('a seek during audio recovery and rate setup survives replacement',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    await audio.playVideo(false, startAt: const Duration(seconds: 12));
    retryService.held = Completer<void>();
    audio.onPlaybackError(_retryable());
    await retryService.requested.future;
    audio.seek(const Duration(seconds: 35));
    expect(native.seeks, isEmpty);
    native.speedGate = Completer<void>();
    retryService.held!.complete();
    await _flush();
    expect(native.sources, hasLength(2));
    audio.seek(const Duration(seconds: 45));
    audio.pause();
    native.speedGate!.complete();
    await _flush();

    expect(native.nativePosition, const Duration(seconds: 45));
    expect(audio.state.audioPosition, const Duration(seconds: 45));
    expect(native.seeks.last, const Duration(seconds: 45));
    expect(native.nativePlaying, isFalse);
    expect(retryService.retryCalls, 1);
  });

  for (final pauseBeforeError in [true, false]) {
    test(
        'midstream recovery retains pause and rate, pauseBefore=$pauseBeforeError',
        () async {
      final native = _NativeAudio();
      final audio = create(native);
      await audio.playVideo(false);
      native.nativePosition = const Duration(seconds: 42);
      audio.setSpeed(1.75);
      audio.setPitchSemitones(12);
      if (pauseBeforeError) audio.pause();
      retryService.held = Completer<void>();
      audio.onPlaybackError(_retryable());
      await retryService.requested.future;
      audio.onPlaybackError(_retryable()); // Same failure must not retry twice.
      audio.onDurationChanged(Duration.zero);
      audio.onPositionChanged(Duration.zero);
      audio.onBufferChanged(Duration.zero);
      expect(audio.state.loading, isTrue);
      expect(player.events.last.type, MediaEventType.backendRetry);
      expect(player.events.last.value, 'Second');
      expect(player.state.requestedBackend?.label, 'Second');
      if (!pauseBeforeError) audio.pause();
      retryService.held!.complete();
      await _flush();

      expect(retryService.retryCalls, 1);
      expect(native.sources, hasLength(2));
      expect(native.sourcePositions.last, const Duration(seconds: 42));
      expect(native.nativeSpeed, 1.75);
      expect(native.nativePitch, 2);
      expect(native.nativePlaying, isFalse);
      expect(native.playCalls, 1);
      expect(player.state.requestedBackend?.label, 'Second');
      expect(player.events.where((event) => event.state == MediaState.error),
          isEmpty);
    });
  }

  for (final stop in [true, false]) {
    test('late metadata cannot revive an old audio source, stop=$stop',
        () async {
      final native = _NativeAudio()..errors.add(_retryable());
      final audio = create(native);
      retryService.held = Completer<void>();
      final loading = audio.playVideo(false);
      await retryService.requested.future;
      audio.seek(const Duration(seconds: 45));
      if (stop) {
        await audio.stopForProxyChange();
      } else {
        audio.switchVideo(_video('replacement', preferred));
        await _flush();
      }
      final sourcesBeforeResponse = native.sources.length;
      retryService.held!.complete();
      await loading;
      await _flush();

      expect(native.sources, hasLength(sourcesBeforeResponse));
      expect(audio.state.video!.videoId, stop ? 'first' : 'replacement');
      expect(player.events.where((event) => event.state == MediaState.error),
          isEmpty);
      if (stop) {
        expect(native.disposed, isTrue);
        expect(native.playCalls, 0);
      } else {
        expect((native.sources.last as UriAudioSource).uri.path,
            '/replacement.mp4');
        expect(native.nativePosition, Duration.zero);
      }
    });
  }

  test('repeated transport failures exhaust the shared two-backend budget',
      () async {
    final native = _NativeAudio()
      ..errors.addAll([_retryable(), _retryable(), _retryable()]);
    final audio = create(native);
    await audio.playVideo(false);
    expect(audio.state.video!.backendPlayback!.retries, 2);
    expect(native.sources, hasLength(3));
    expect(native.playCalls, 0);
    final failure = player.events
        .where((event) => event.state == MediaState.error)
        .single
        .value as RecordingPlaybackFailure;
    expect(failure.reason, PlaybackFailureReason.temporaryStreamFailure);
    expect(failure.stage, RecordingFailureStage.audio);
  });
  for (final changed in ['headers', 'credentials', 'server', 'proxy']) {
    test('stale backend $changed snapshot is rejected before native setup',
        () async {
      final cached = _video('cached', preferred);
      if (changed == 'proxy') {
        await NetworkProxy.instance.initialize(
            saved: '{"enabled":false,"host":"127.0.0.1","port":9150}',
            configureNative: false);
      } else {
        final current = switch (changed) {
          'headers' =>
            preferred.copyWith(customHeaders: {'Cookie': 'login=current'}),
          'credentials' => preferred.copyWith(authToken: 'changed-test-auth'),
          _ => preferred.copyWith(url: 'https://new-instance.example'),
        };
        await db.upsertServer(current);
        await db.useServer(current);
      }
      final native = _NativeAudio();
      final audio = create(native, video: cached);
      await audio.playVideo(false);

      expect(native.sources, isEmpty);
      expect(native.playCalls, 0);
      expect(retryService.retryCalls, 0);
      expect(retryService.metadataCalls, 0);
      expect(player.events.where((event) => event.state == MediaState.error),
          hasLength(1));
    });
  }

  test('stopping during snapshot admission prevents late source setup',
      () async {
    final native = _NativeAudio();
    final audio = create(native);
    final originalDb = db;
    final held = _HeldServerDb(originalDb);
    db = held;
    try {
      final loading = audio.playVideo(false);
      await held.requested.future;
      await audio.stopForProxyChange();
      held.selected.complete(preferred);
      await loading;
      expect(native.sources, isEmpty);
      expect(native.playCalls, 0);
      expect(retryService.retryCalls, 0);
      expect(player.events.where((event) => event.state == MediaState.error),
          isEmpty);
    } finally {
      db = originalDb;
    }
  });
  test('legacy videos without a session use current headers without refetch',
      () async {
    final cached = _video('legacy', preferred).copyWith(backendPlayback: null);
    final current =
        preferred.copyWith(customHeaders: {'Cookie': 'login=current'});
    await db.upsertServer(current);
    await db.useServer(current);
    final native = _NativeAudio();
    final audio = create(native, video: cached);
    await audio.playVideo(false);

    final source = native.sources.single as UriAudioSource;
    expect(source.headers, current.headersForUrl(source.uri.toString()));
    expect(native.playCalls, 1);
    expect(retryService.retryCalls, 0);
    expect(retryService.metadataCalls, 0);
  });
}
