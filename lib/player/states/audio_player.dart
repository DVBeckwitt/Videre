import 'dart:async';
import 'dart:io' show Platform, SocketException;

import 'package:audio_session/audio_session.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:just_audio/just_audio.dart';
import 'package:logging/logging.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../settings/states/settings.dart';
import '../../music/models/music_background_playback.dart';
import '../../music/models/local_music_track.dart';
import '../../music/models/music_alternate_upload.dart';
import '../../music/models/music_content_advisory.dart';
import '../../music/models/replay_gain.dart';
import '../../music/models/song_transition.dart';
import '../../music/services/cached_music.dart';
import '../../music/services/browse_music_opening.dart';
import '../../music/services/local_music_library.dart';
import '../../music/services/music_local_source.dart';
import '../../music/services/music_waveform.dart';
import '../../music/services/music_prefetch_network_policy.dart';
import '../../music/services/music_queue_preparation.dart';
import '../../videos/models/ided_video.dart';
import '../../videos/models/db/progress.dart' show musicHistoryPrivacyRevision;
import '../../network/network_proxy.dart';
import '../../network/activity_instance_route.dart' show InstanceActivity;
import '../../network/nerdvpn_origin.dart';
import '../../network/playback_network_handoff.dart';
import '../audio_playback_sources.dart';
import '../media_source.dart';
import '../models/playback_queue.dart';
import '../models/media_command.dart';
import '../models/media_event.dart';
import '../models/backend_playback.dart';
import '../models/audio_stall_detector.dart';
import '../models/music_startup_budget.dart';
import '../models/music_playback_trace.dart';
import '../models/playback_pitch.dart';
import '../models/music_ab_repeat.dart';
import '../models/music_audio_quality.dart';
import '../models/local_music_playback.dart';
import '../models/manual_music_preparation.dart';
import '../models/playback_instance_fallback.dart';
import '../models/playback_recovery.dart';
import '../models/recording_playback_failure.dart';
import '../models/watch_audio_track.dart';
import 'player.dart'
    show AndroidMusicResumptionPlayer, musicUploadFailureReasonFor;
import 'player.dart' as queue show PlayerState;

import 'runtime_audio_player.dart';

part 'audio_player.freezed.dart';
part 'music_ab_repeat_playback.dart';
part 'song_transition_playback.dart';
part 'manual_music_playback.dart';
part 'manual_song_crossfade.dart';
part 'gapless_album_playback.dart';

Logger log = Logger('AudioPlayerController');

class _MusicDecoderSeek {
  _MusicDecoderSeek(this.sourceRevision, this.position);

  final int sourceRevision;
  final Duration position;
  bool inFlight = true;
  bool deferredEof = false;
}

class _AudioPlaybackStall implements Exception {
  const _AudioPlaybackStall();
}

class _MusicStartupStall extends _AudioPlaybackStall {
  const _MusicStartupStall();
}

/// The existing opening loop must rebuild all signed sources after a verified
/// interface transition, without spending the backend/rendition failure paths.
class _FreshNetworkAudioSource implements Exception {
  const _FreshNetworkAudioSource();
}

bool _networkAudioFailure(Object error) =>
    error is _AudioPlaybackStall ||
    error is SocketException ||
    error is _StalledOpening ||
    error is _StalledMusicReopen ||
    error is PlayerException &&
        error.networkTransportFailure &&
        !error.mediaOriginBlocked &&
        !error.mediaAccessRefused &&
        !error.nadekoMediaRefused &&
        !error.hasInstanceCooldown &&
        error.retryAfter == null;

/// A reopened song delivered network bytes but still could not resume after a
/// measured stall during playback of this occurrence.
class _StalledMusicReopen extends PlayerException {
  _StalledMusicReopen()
      : super(-1, 'Stalled Music source did not resume', null,
            backendRetryable: true);
}

class _StalledOpening extends PlayerException {
  final int next;
  final Uri uri;
  bool get refresh => next < 0;

  _StalledOpening(this.next, this.uri)
      : super(-1, 'Music source stopped delivering audio', null,
            backendRetryable: true);
}

typedef _NextOpening = ({int index, AudioSource? audioOnly});

_NextOpening _nextOpening(List<AudioSource> sources, int index,
    [Set<AudioSource> audioOnlySources = const {}]) {
  final current = sources[index];
  if (current is! ProgressiveAudioSource) return (index: -1, audioOnly: null);
  final next = sources.indexWhere(
      (source) => source is UriAudioSource && source.uri != current.uri,
      index + 1);
  return (
    index: next,
    audioOnly: next >= 0 && audioOnlySources.contains(sources[next])
        ? sources[next]
        : null,
  );
}

class _OpeningProbe {
  final ProgressiveAudioSource source;
  final ValueListenable<bool> wifi;
  final Stream<SettingsState> settingsChanges;
  final Duration networkGrace;
  final bool Function() canUse;
  final bool Function() canWarm;
  final void Function(Duration) onCooldown;
  late final int id = PlaybackCache.nextMusicOpeningRequestId();
  Future<void>? work;
  bool buffered = false;
  bool _warming = false;
  bool _cancelled = false;
  bool _complete = false;
  bool _waitedForDrain = false;
  bool get pending => !_cancelled && !_complete;

  _OpeningProbe(this.source, this.wifi, this.settingsChanges, this.networkGrace,
      this.canUse, this.canWarm, this.onCooldown);

  Future<MusicOpeningState> _read({required bool cacheOnly}) =>
      PlaybackCache.warmMusicOpening(
          uri: source.sourceUrl,
          playbackCache: source.playbackCache!,
          headers: source.headers,
          requestId: id,
          cacheOnly: cacheOnly,
          wifiOnlyIfIdle: !cacheOnly);

  bool _hasOpening(MusicOpeningState state) =>
      state == MusicOpeningState.buffered ||
      state == MusicOpeningState.complete;

  void start(MusicStartupBudget budget) {
    work = _prepare(budget);
  }

  Future<void> _prepare(MusicStartupBudget budget) async {
    Timer? expires;
    StreamSubscription<SettingsState>? changes;
    try {
      final state = await _read(cacheOnly: true)
          .timeout(const Duration(milliseconds: 500));
      if (_cancelled || !canUse()) return;
      if (_hasOpening(state)) {
        buffered = true;
        return;
      }
      if (state != MusicOpeningState.missing ||
          !canWarm() ||
          !budget.reserveOpeningProbe()) {
        return;
      }
      _warming = true;
      wifi.addListener(_networkChanged);
      musicHistoryPrivacyRevision.addListener(_networkChanged);
      changes = settingsChanges.listen((_) => _networkChanged());
      expires = Timer(networkGrace, cancel);
      final warmed = await _read(cacheOnly: false);
      if (!_cancelled && canUse() && canWarm()) buffered = _hasOpening(warmed);
    } on PlatformException catch (error) {
      final millis = error.details;
      if (_warming &&
          !_cancelled &&
          canUse() &&
          error.code == 'MUSIC_PREFETCH_RETRY' &&
          millis is int &&
          millis >= 0) {
        onCooldown(Duration(milliseconds: millis));
      }
    } catch (_) {
      // Preparation is optional and cannot fail the active decoder.
    } finally {
      if (_warming) {
        wifi.removeListener(_networkChanged);
        musicHistoryPrivacyRevision.removeListener(_networkChanged);
      }
      expires?.cancel();
      unawaited(changes?.cancel());
      _warming = false;
      _complete = true;
    }
  }

  void _networkChanged() {
    if (_warming && !canWarm()) cancel();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    buffered = false;
    if (_warming) {
      unawaited(PlaybackCache.cancelMusicOpening(id)
          .onError((Object _, StackTrace __) {}));
    }
  }

  Future<void>? cancelBeforeOpen() {
    if (!_warming || _waitedForDrain) return null;
    _waitedForDrain = true;
    cancel();
    // The worker releases the cache writer before returning. If OS or disk
    // cancellation outlives this grace, Media3's cache lock excludes a
    // second writer for those bytes while the ordinary fallback opens.
    return work?.timeout(const Duration(milliseconds: 300), onTimeout: () {});
  }
}

class _NoAdmittedAudioOrigin implements Exception {
  const _NoAdmittedAudioOrigin();
}

bool _retryableAudioFailure(Object error) =>
    error is _AudioPlaybackStall ||
    (error is PlayerException &&
        error.backendRetryable &&
        !error.hasInstanceCooldown);

bool _watchManifestSource(AudioSource? source) =>
    source is DashAudioSource || source is HlsAudioSource;

bool _refreshableWatchManifestFailure(Object error) =>
    error is PlayerException &&
    !error.hasInstanceCooldown &&
    !error.mediaOriginBlocked &&
    !error.mediaAccessRefused &&
    !error.nadekoMediaRefused &&
    (error.backendRetryable ||
        error.renditionUnplayable ||
        error.uploadUnavailable);

bool _remoteAudioSource(AudioSource? source) =>
    source is UriAudioSource &&
    const {'http', 'https'}.contains(source.uri.scheme) &&
    (source is! ProgressiveAudioSource ||
        source.playbackCache?['download'] == null &&
            source.playbackCache?['cachedMusic'] == null);

MusicPlaybackCache _musicSourceCache(AudioSource? source,
    {required bool standby}) {
  if (standby) return MusicPlaybackCache.standby;
  if (source is ProgressiveAudioSource) {
    if (source.playbackCache?['download'] != null) {
      return MusicPlaybackCache.downloaded;
    }
    if (source.playbackCache?['cachedMusic'] != null) {
      return MusicPlaybackCache.cachedMusic;
    }
  }
  return _remoteAudioSource(source)
      ? MusicPlaybackCache.network
      : MusicPlaybackCache.device;
}

typedef _AudioFormatRoute = ({Uri uri, bool allowsCompanions});

_AudioFormatRoute _audioFormatRoute(UriAudioSource source) =>
    (uri: source.uri, allowsCompanions: source.mediaCompanions != null);

bool _transientAudioOpenFailure(Object error) =>
    error is PlayerException &&
    error.backendRetryable &&
    !error.hasInstanceCooldown &&
    !error.mediaOriginBlocked;

/// A refused public stream can be opened on another opted-in instance.
/// Keep this separate from same-instance retries and missing-upload recovery.
bool _canSwitchAfterMediaRefusal(IdedVideo? entry, Object error) {
  if (error is! PlayerException ||
      !error.mediaAccessRefused ||
      error.hasInstanceCooldown ||
      error.retryAfter != null ||
      error.mediaOriginBlocked ||
      error.nadekoMediaRefused ||
      entry is! Video ||
      entry.musicMetadata == null ||
      entry.playbackSourceId is MusicAlternateUpload ||
      !isKnownPublicRecording(entry)) {
    return false;
  }
  final route = entry.playbackConnection ?? entry.backendPlayback;
  return route != null &&
      !route.manualSelection &&
      route.activityRoute?.activity == InstanceActivity.music &&
      route.activityRoute?.hasBackups == true &&
      !route.server.gatewayEnabled &&
      !isNerdVpnUrl(route.server.url) &&
      !isNadekoPlaybackOrigin(route.server);
}

BackendPlayback? _crossProfileRoute(BackendPlayback? route) => route != null &&
        route.isInstanceFallback &&
        route.server.profileId != route.preferredServer.profileId
    ? route
    : null;

class _StandbyAudio {
  final IdedVideo entry;
  final AudioPlayer decoder;
  final PausedBrowseMusicAudio? browse;
  late Future<AudioPlaybackSources?> ready;
  bool holdsAudiblePosition = false;
  bool failed = false;
  PlayerException? sourceFailure;
  ({
    MusicStartupBudget budget,
    MusicPlaybackTrace? trace,
    bool Function() active,
  })? claim;
  VoidCallback? onClaim;

  _StandbyAudio(this.entry, this.decoder) : browse = null;

  _StandbyAudio.browse(this.entry, PausedBrowseMusicAudio audio)
      : decoder = audio.decoder,
        browse = audio,
        ready = Future.value(audio.offer.plan);

  Future<AudioPlaybackSources?> awaitSelection(MusicStartupBudget? budget,
      MusicPlaybackTrace? trace, bool Function() active) async {
    if (budget == null) return ready;
    final selection = (budget: budget, trace: trace, active: active);
    claim = selection;
    onClaim?.call();
    try {
      return await ready.timeout(budget.remaining,
          onTimeout: () => throw const MusicStartupBudgetExceeded());
    } finally {
      if (claim == selection) claim = null;
    }
  }

  /// The foreground may admit additional formats or a newly finished
  /// download. Never reopen the stalled URL from the very same plan.
  void checkOpening(List<AudioSource> sources, int index) {
    final source = sources[index];
    final error = sourceFailure;
    if (!_remoteAudioSource(source)) return;
    if (error?.hasInstanceCooldown == true) throw error!;
    if (error is _StalledOpening &&
        source is UriAudioSource &&
        source.uri == error.uri) {
      throw _StalledOpening(_nextOpening(sources, index).index, error.uri);
    }
  }

  bool matches(IdedVideo candidate) {
    if (playbackQueueId(entry) != playbackQueueId(candidate)) return false;
    final original = entry;
    final fingerprint = explicitAudioDownloadFingerprint(original);
    final candidateFingerprint = explicitAudioDownloadFingerprint(candidate);
    if (fingerprint != null || candidateFingerprint != null) {
      return fingerprint != null &&
          fingerprint == candidateFingerprint &&
          (original is Video) == (candidate is Video) &&
          original.videoId == candidate.videoId &&
          readyMusicDownload(db, candidate.videoId, fingerprint: fingerprint) !=
              null;
    }
    if (original is DownloadedVideo &&
        isLocalMusicPlaybackId(original.videoId) &&
        !isOpenedAudioPlaybackId(original.videoId)) {
      // Local queue entries are rebuilt from the granted document at selection.
      // Their display metadata can change without changing the playable bytes.
      final track = localMusicTrackForPlayback(original.videoId);
      return candidate is DownloadedVideo &&
          track != null &&
          candidate.audioOnly &&
          original.audioOnly &&
          original.profileId == db.profileId &&
          candidate.profileId == db.profileId &&
          original.storageUri == track.uri &&
          candidate.storageUri == track.uri;
    }
    if (original == candidate) return true;
    return original is Video &&
        candidate is Video &&
        original.videoId == candidate.videoId &&
        original.playbackSourceId != null &&
        identical(original.playbackSourceId, candidate.playbackSourceId) &&
        identical(original.backendPlayback ?? original.playbackConnection,
            candidate.backendPlayback ?? candidate.playbackConnection);
  }
}

class AudioPlayerCubit extends MediaPlayerCubit<AudioPlayerState>
    implements ManualMusicPreparer {
  AudioPlayer? audioPlayer;
  final SettingsCubit settings;
  int _playbackGeneration = 0;
  bool get _ownsParentPlayback =>
      player.state.isAudio &&
      parentPlaybackGeneration == player.backendPlaybackGeneration;
  bool get _selectedSourceIsMusic =>
      (state.video?.musicMetadata ?? state.offlineVideo?.musicMetadata) != null;
  bool _requiresLocalSource(Video? video) =>
      isLocalMusicPlaybackId(video?.videoId) ||
      video?.explicitMusicDownload != null ||
      CachedMusicPlayback.of(video) != null;

  bool get _canSeekAudio {
    final entry = state.offlineVideo ?? state.video;
    return !isLocalMusicPlaybackId(entry?.videoId) ||
        (_ownsParentPlayback &&
            entry != null &&
            playbackQueueId(entry) == player.state.currentQueueId &&
            player.canSeekCurrentMedia);
  }

  double _playbackSpeed = 1;
  int _playbackPitchSemitones = 0;
  int? _loadingGeneration;
  Object? _setupPlaybackError;
  int? _backendMetadataGeneration;
  Duration? _pendingSeek;
  bool _playbackOffline = false;
  bool _wantsToPlay = true;
  bool _terminalErrorSent = false;
  bool _sourceAdmitted = false;
  ({int revision, void Function() confirm})? _pendingMusicReliability;
  ({BackendPlayback route, Duration? startAt})? _crossProfileSource;
  Set<_AudioFormatRoute> _remainingFormats = {};
  BackendPlayback? _remainingFormatRoute;
  MusicStreamingQuality? _playabilityQuality;
  bool _playabilitySeekPending = false;
  bool _downloadReuseFailed = false;
  bool _usingDownloadedSource = false;
  MusicAudioQuality? _qualityPreference;
  MusicAudioQualityMenu? _publishedQuality;
  Future<MusicAudioQualityMenu?> Function()? _publishedCachedQualityLoader;
  List<WatchAudioTrack> _watchAudioTracks = const [];
  String? _selectedWatchAudioTrackId;
  String? _manifestDefaultWatchAudioId;
  bool _manifestAudioOptionsKnown = false;
  ({
    Video video,
    BackendPlayback route,
    int generation,
    WatchManifestSource source,
    List<WatchManifestAudio> options
  })? _discoveredWatchAudio;
  Object? _watchAudioDiscoveryRequest;
  BackendPlayback? _watchAudioRoute;
  bool _selectingWatchAudioTrack = false;
  int _sourceLoadRevision = 0;
  int? _completedSourceRevision;
  int? _seekAwayFromEofRevision;
  _MusicDecoderSeek? _musicDecoderSeek;
  _MusicDecoderSeek? get _currentMusicSeek =>
      _musicDecoderSeek?.sourceRevision == _sourceLoadRevision
          ? _musicDecoderSeek
          : null;
  int _stallRevision = 0;
  final _stallDetector = AudioStallDetector();
  NativePlaybackProgress? _lastMusicProgress;
  int? _stallRecoverySourceRevision;
  int? _reportedProgressRevision;
  Timer? _stallTimer;
  Timer? _startupProgressTimer;
  int? _startupProgressRevision;
  bool _focusInterrupted = false;
  bool _resumeAfterFocus = false;
  bool _deferredFocusResume = false;
  int? _focusGeneration;
  Future<({int revision, NativePlaybackProgress? sample})>?
      _watchdogProgressRequest;
  Future<void>? _disposal;
  final _standbys = <String, _StandbyAudio>{};
  StreamSubscription<SettingsState>? _settingsChanges;
  ({int revision, bool music})? _silenceSource;
  Future<void>? _skipSilenceUpdate;
  Map<String, IdedVideo> _adjacentEntries = const {};
  final _retiring = <Future<void>>{};
  _StandbyAudio? _promoted;
  _ManualMusicDecoder? _manual;
  late final _transition = _SongTransitionPlayback(this);
  final _musicGainDatabase = db;
  final _musicGainProfile = db.profileId;
  late final _abRepeat = _MusicAbRepeatPlayback(this);
  final _localMusicSources = Expando<LocalMusicSourceTag>();
  StreamSubscription<List<IdedVideo>>? _replayGainQueueChanges;
  List<IdedVideo>? _replayGainQueue;
  Set<String> _albumGainOccurrences = const {};
  final _playerSubscriptions = <StreamSubscription<dynamic>>[];
  late final _gapless = _GaplessAlbumPlayback(this);
  Future<AudioPlayer?>? _preparingDecoder;

  AudioPlayerCubit(super.initialState, super.player, this.settings,
      {AudioPlayer? initializedDecoder, Future<AudioPlayer?>? preparingDecoder})
      : _preparingDecoder = preparingDecoder {
    PlaybackInstanceFallback.revision.addListener(_fallbackConsentChanged);
    if (initializedDecoder != null) _bindDecoder(initializedDecoder);
    onInit();
  }

  /// Uses the source the decoder admitted, including its actual clip bounds.
  MountedMusicWaveform? get mountedMusicWaveform {
    final entry = state.offlineVideo ?? state.video;
    if (isClosed ||
        !_ownsParentPlayback ||
        !_sourceAdmitted ||
        _loadingGeneration != null ||
        !player.state.isAudio ||
        player.state.isClosing ||
        player.openingMusicEntry != null ||
        entry == null ||
        (state.offlineVideo?.musicMetadata ?? state.video?.musicMetadata) ==
            null ||
        playbackQueueId(entry) != player.state.currentQueueId) {
      return null;
    }
    final active = audioPlayer?.audioSource;
    final clip = active is ClippingAudioSource ? active : null;
    final source = clip?.child ?? active;
    if (source is! UriAudioSource ||
        (source.uri.scheme != 'file' && source.uri.scheme != 'content')) {
      return null;
    }
    // A queue entry can outlive the Device music grant or its file mapping.
    final deviceId = switch (entry) {
      Video(playbackSourceId: MatchedMusicFile(:final track)) =>
        track.playbackId,
      _ => entry.videoId,
    };
    if (isLocalMusicPlaybackId(deviceId) &&
        localMusicTrackForPlayback(deviceId)?.uri != source.uri.toString()) {
      return null;
    }
    final duration = (clip ?? source).duration;
    return (
      source: (
        uri: source.uri,
        startUs: clip?.start?.inMicroseconds,
        endUs: clip?.end?.inMicroseconds,
      ),
      revision: _sourceLoadRevision,
      duration: duration != null && duration > Duration.zero ? duration : null,
    );
  }

  @override
  Future<void> close() async {
    _gapless.close();
    PlaybackInstanceFallback.revision.removeListener(_fallbackConsentChanged);
    if (identical(player.manualMusicPreparer, this)) {
      player.setMusicOpeningPlaybackReady(false);
      player.awaitMusicStandby = null;
      player.isMusicStandbyBuffered = null;
      player.manualMusicPreparer = null;
      player.hasOpeningMusicCrossfade = null;
      player.captureManualMusicReadiness = null;
    }
    player.removeAdjacentMusicListener(_updateAdjacents);
    player.musicSound.removeListener(_refreshMusicGain);
    LocalMusicLibrary.instance.removeListener(_replayGainCatalogChanged);
    player.sleepTimerGain.removeListener(_refreshPlaybackVolume);
    player.desktopVolume.removeListener(_refreshPlaybackVolume);
    try {
      await stopForProxyChange();
    } finally {
      await _replayGainQueueChanges?.cancel();
      await _settingsChanges?.cancel();
      await super.close();
    }
  }

  void onInit() {
    player.manualMusicPreparer = this;
    player.captureManualMusicReadiness = _transition.captureManualReadiness;
    player.awaitMusicStandby = _awaitMusicStandby;
    player.isMusicStandbyBuffered = _isMusicStandbyBuffered;
    player.hasOpeningMusicCrossfade = () =>
        _ownsParentPlayback &&
        (_transition.incoming != null || _transition.manualFade != null);
    if (_preparingDecoder == null) initPlayer();
    playVideo(state.offlineVideo != null, startAt: player.state.startAt);
    player.addAdjacentMusicListener(_updateAdjacents);
    _gapless.listen();
    player.sleepTimerGain.addListener(_refreshPlaybackVolume);
    player.desktopVolume.addListener(_refreshPlaybackVolume);
    player.musicSound.addListener(_refreshMusicGain);
    if (player.musicSound.replayGainSupported) {
      _replayGainQueueChanges = player.stream
          .map(_musicReplayGainQueue)
          .distinct()
          .listen((_) => _refreshContextualMusicGain());
      LocalMusicLibrary.instance.addListener(_replayGainCatalogChanged);
    }
    var previousQuality = settings.state.musicStreamingQuality;
    var previousVolume = settings.state.musicPlaybackVolume;
    var previousSkipSilence = _skipSilenceRequested(settings.state);
    _settingsChanges = settings.stream.listen((state) {
      _gapless.refresh();
      final volume = state.musicPlaybackVolume;
      if (volume != previousVolume) {
        previousVolume = volume;
        if (_ownsParentPlayback && _transition.primaryIsMusic) {
          _transition.refreshVolume();
        }
      }
      final skipSilence = _skipSilenceRequested(state);
      if (skipSilence != previousSkipSilence) {
        previousSkipSilence = skipSilence;
        final current = audioPlayer;
        if (current != null) unawaited(_syncSkipSilence(current));
      }
      final quality = state.musicStreamingQuality;
      if (quality == previousQuality) return;
      previousQuality = quality;
      for (final slot in _standbys.values) {
        final entry = slot.entry;
        if (entry is! Video ||
            _requiresLocalSource(entry) ||
            slot.failed ||
            slot.decoder.playing) {
          continue;
        }
        if (identical(slot, _transition.incoming)) _transition.stop();
        _refreshStandbyQuality(slot, quality);
      }
    });
  }

  static bool _skipSilenceRequested(SettingsState settings) =>
      settings.musicSkipSilence &&
      settings.songTransitionMode != SongTransitionMode.fade &&
      settings.songTransitionMode != SongTransitionMode.crossfade;

  bool get _silenceSkippingOrUpdating =>
      _skipSilenceUpdate != null || audioPlayer?.skipSilenceEnabled == true;

  Future<void> _syncSkipSilence(AudioPlayer current) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final pending = _skipSilenceUpdate;
    if (pending != null) return pending;

    bool? desired() {
      final source = _silenceSource;
      if (isClosed ||
          !_ownsParentPlayback ||
          !player.state.isAudio ||
          !identical(audioPlayer, current) ||
          source == null ||
          source.revision != _sourceLoadRevision) {
        return null;
      }
      return source.music && _skipSilenceRequested(settings.state);
    }

    final requested = desired();
    if (requested == null || current.skipSilenceEnabled == requested) return;

    // just_audio rolls back its local setting on rejection. Finish each
    // native call before applying a preference changed while it was pending.
    final update = () async {
      bool? value = requested;
      while (value != null && current.skipSilenceEnabled != value) {
        try {
          await current.setSkipSilenceEnabled(value);
        } catch (_) {
          // An optional audio effect must not enter source recovery.
          if (value == desired()) return;
        }
        value = desired();
      }
    }();
    _skipSilenceUpdate = update;
    await update;
    if (identical(_skipSilenceUpdate, update)) _skipSilenceUpdate = null;
  }

  void _refreshPlaybackVolume() {
    if (_ownsParentPlayback) _transition.refreshVolume();
  }

  @override
  void disposeControllers() {
    unawaited(stopForProxyChange());
  }

  @override
  Future<void> stopForProxyChange() {
    _gapless.invalidate();
    _adjacentEntries = const {};
    cancelMusicSelection();
    _abRepeat.detach();
    _transition.stop(release: true);
    final standbys = _standbys.values.toList();
    _standbys.clear();
    for (final slot in standbys) {
      if (!slot.failed) _retire(slot.decoder.dispose());
    }
    return _detachCurrentDecoder();
  }

  void _fallbackConsentChanged() {
    if (isClosed) return;
    _transition.refreshManualConsent();
    if (_manual?.slot.entry case final Video entry) {
      final route =
          _crossProfileRoute(entry.playbackConnection ?? entry.backendPlayback);
      if (route != null && !audioPlaybackRouteIsCurrent(route)) {
        cancelMusicSelection();
      }
    }
    final source = _crossProfileSource;
    final current = audioPlayer;
    if (source == null ||
        current == null ||
        audioPlaybackRouteIsCurrent(source.route)) {
      return;
    }
    final position = _pendingSeek ??
        (_loadingGeneration == null
            ? current.position
            : source.startAt ?? state.audioPosition);
    final showError = !player.isClosed &&
        _ownsParentPlayback &&
        player.state.isAudio &&
        !player.state.isClosing &&
        !player.state.isHidden;
    _abRepeat.detach();
    _transition.stop(release: true);
    _retire(_detachCurrentDecoder(stopFirst: true));
    if (showError) {
      _failPlayback(StateError('Backup playback permission changed'),
          position: position);
    }
  }

  Future<void> _detachCurrentDecoder({bool stopFirst = false}) {
    _discardPreparingDecoder();
    _playbackGeneration++;
    _clearMusicQuality();
    _clearWatchAudioTracks();
    _loadingGeneration = null;
    _backendMetadataGeneration = null;
    _pendingSeek = null;
    _wantsToPlay = false;
    _sourceAdmitted = false;
    _crossProfileSource = null;
    _remainingFormats = {};
    _remainingFormatRoute = null;
    _playabilityQuality = null;
    _resumeAfterFocus = false;
    _deferredFocusResume = false;
    _focusInterrupted = false;
    _sourceLoadRevision++;
    _pendingMusicReliability = null;
    _stopStallWatch(forgetProgress: true);
    _watchdogProgressRequest = null;
    final browse = _promoted?.browse;
    _promoted = null;
    if (browse != null) _retire(browse.revoke());
    final current = audioPlayer;
    audioPlayer = null;
    if (stopFirst && current != null) _retire(Future<void>.sync(current.stop));
    final clearingSound = current == null
        ? Future<void>.value()
        : player.musicSound.detach(current);
    final subscriptions = List.of(_playerSubscriptions);
    _playerSubscriptions.clear();
    if (current == null && subscriptions.isEmpty && _retiring.isEmpty) {
      return _disposal ?? Future<void>.value();
    }
    final retiring = _retiring.toList();
    final previous = _disposal;
    final disposal = () async {
      await clearingSound;
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await current?.dispose();
      await Future.wait(retiring);
      await previous;
    }();
    _disposal = disposal;
    return disposal;
  }

  bool _supportsMusicGain(IdedVideo? entry) =>
      player.musicSound.replayGainSupported &&
      (entry is Video && entry.musicMetadata != null ||
          entry is DownloadedVideo && entry.musicMetadata != null);

  // A focus event can arrive before the widget forwards Pause or Stop
  // to an already paused decoder. Consult the current parent intent.
  bool shouldResumeDecoder(AudioPlayer decoder) =>
      !isClosed &&
      _ownsParentPlayback &&
      _wantsToPlay &&
      player.intendsPlayback &&
      !_terminalErrorSent &&
      identical(audioPlayer, decoder);

  // Android fixes load control at creation. Keep a shared decoder through
  // queue transitions so its ReplayGain and prepared neighbors stay intact.
  static bool usesOnlineMusicBuffer(IdedVideo? entry) =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      entry is Video &&
      entry.musicMetadata != null &&
      entry.liveNow != true &&
      !entry.downloadPlaybackOnly &&
      entry.explicitMusicDownload == null &&
      !isLocalMusicPlaybackId(entry.videoId) &&
      entry.playbackSourceId is! ReusedMusicAudio &&
      CachedMusicPlayback.of(entry) == null &&
      readyAudioDownload(db, entry.videoId) == null;

  AudioPlayer _newDecoder(IdedVideo? entry) => createDecoder(
      musicGain: _supportsMusicGain(entry),
      onlineMusic: usesOnlineMusicBuffer(entry),
      shouldResume: shouldResumeDecoder);

  static AudioPlayer createDecoder(
      {required bool musicGain,
      required bool onlineMusic,
      required bool Function(AudioPlayer) shouldResume}) {
    late final AudioPlayer decoder;
    decoder = AudioPlayer(
        androidMusicGainEnabled: musicGain,
        androidMusicStartup: onlineMusic && !kIsWeb && Platform.isAndroid,
        shouldResumeAfterInterruption: () => shouldResume(decoder),
        // Start online songs sooner while retaining the normal five-second
        // rebuffer protection and the rewind window for prepared songs.
        audioLoadConfiguration: AudioLoadConfiguration(
            androidLoadControl: onlineMusic
                ? const AndroidLoadControl(
                    bufferForPlaybackDuration: Duration(seconds: 1),
                    backBufferDuration: Duration(seconds: 90))
                : const AndroidLoadControl(
                    backBufferDuration: Duration(seconds: 90))),
        // Both transports validate the original instance before routing media.
        useProxyForRequestHeaders: kIsWeb ||
            (defaultTargetPlatform != TargetPlatform.android &&
                defaultTargetPlatform != TargetPlatform.linux));
    return decoder;
  }

  // Cold Android playback on a slow companion took up to 144 s in the
  // December 5 verification. The shared selection deadline may finish sooner.
  @protected
  Duration get musicNativeOpenLimit => const Duration(seconds: 150);

  // Only for a reopened passage with confirmed prior playback and almost
  // no bytes moving on a live transfer. A cold open keeps its full deadline.
  @visibleForTesting
  Duration get musicStalledReopenLimit => const Duration(seconds: 12);

  @protected
  Duration get musicOpeningIdleLimit => const Duration(seconds: 12);

  @protected
  Duration get musicZeroByteOpeningLimit => const Duration(seconds: 8);

  @protected
  Duration get musicAlternateOpeningProbeLimit => const Duration(seconds: 4);

  Future<void> _openAudioSource(AudioPlayer decoder, AudioSource source,
      {required IdedVideo? entry,
      required Duration? position,
      required bool Function() isCurrent,
      MusicStartupBudget? budget,
      BackendPlayback? route,
      _NextOpening? nextOpening,
      _StandbyAudio? standby,
      bool foreground = false,
      bool recoveringStalledSong = false}) async {
    if (foreground && identical(audioPlayer, decoder)) _gapless.invalidate();
    final music = entry is Video && entry.musicMetadata != null ||
        entry is DownloadedVideo && entry.musicMetadata != null;
    if (!music) {
      await decoder.setAudioSource(source, initialPosition: position);
      return;
    }

    if (foreground &&
        (position ?? Duration.zero) == Duration.zero &&
        entry is Video &&
        source is ProgressiveAudioSource) {
      final opening = BrowseMusicOpening.instance.joinSelected(entry, source);
      if (opening != null) {
        await opening;
        if (!isCurrent()) return;
      }
    }
    budget?.reserveSource();
    MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
        trace: foreground ? player.musicTraceForCurrentSource : null,
        candidate: musicCandidateOrdinal(entry),
        cache: _musicSourceCache(source, standby: false));
    final remaining = budget?.remaining;
    final sharedDeadline =
        remaining != null && remaining <= musicNativeOpenLimit;
    final deadline = sharedDeadline ? remaining : musicNativeOpenLimit;
    Timer? watch;
    Timer? reopenWatch;
    _OpeningProbe? probe;
    var opening = true;
    try {
      var attempt = decoder.setAudioSource(source, initialPosition: position);
      // A slow transfer can still be a healthy one. Require a pending Android
      // HTTP open and a foreground owner before using native transfer evidence.
      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          source is ProgressiveAudioSource &&
          _remoteAudioSource(source) &&
          (standby != null ||
              budget != null && !budget.retriedStalledOpening) &&
          nextOpening != null &&
          route != null &&
          (nextOpening.index >= 0 ||
              entry is Video &&
                  (entry.playbackConnection ?? entry.backendPlayback) != null &&
                  entry.playbackSourceId is! MusicAlternateUpload &&
                  !route.isInstanceFallback &&
                  !route.manualSelection &&
                  route.activityRoute?.isPlaybackChoice != true &&
                  route.activityRoute?.canRetrySameInstance != false)) {
        final stalled = Completer<Duration?>();
        final threshold = musicOpeningIdleLimit;
        final zeroByteThreshold = nextOpening.audioOnly != null &&
                musicZeroByteOpeningLimit < threshold
            ? musicZeroByteOpeningLimit
            : null;
        final alternative = nextOpening.audioOnly;
        final identity = alternative is ProgressiveAudioSource
            ? alternative.playbackCache
            : null;
        final mayCheckOpening = zeroByteThreshold != null &&
            musicAlternateOpeningProbeLimit < zeroByteThreshold &&
            (position == null || position == Duration.zero) &&
            alternative is ProgressiveAudioSource &&
            alternative.mediaCompanions == null &&
            identity?['networkOnly'] != true &&
            (identity?['musicOpening'] != null ||
                identity?['musicSong'] != null) &&
            validatedMediaUrl(alternative.sourceUrl, route.server) != null &&
            !route.isInstanceFallback &&
            !route.manualSelection &&
            route.activityRoute?.canRetrySameInstance != false &&
            route.activityRoute?.isPlaybackChoice != true;
        final checkThreshold =
            mayCheckOpening ? musicAlternateOpeningProbeLimit : null;
        final watchClock = Stopwatch()..start();
        final database = db;
        final api = service;
        final handoff = foreground
            ? player.decoderPlaybackNetworkHandoff
            : player.playbackNetworkHandoff;
        final occurrence = foreground
            ? player.decoderNetworkPlaybackOccurrence
            : player.networkPlaybackOccurrence;
        bool handoffPending() => handoff.hasRecentTransition(occurrence);
        bool canRecover() =>
            settings.state.musicAutoReconnect &&
            audioPlaybackRouteIsCurrent(route) &&
            service.recordingRetryCooldown(route.server) == null;
        Future<void> observe() async {
          if (!opening || !isCurrent()) {
            probe?.cancel();
            return;
          }
          final claim = standby?.claim;
          final startup = budget ?? claim?.budget;
          if (startup == null || claim?.active() == false) {
            probe?.cancel();
            // A preload can outlive its first idle interval. Wait for a
            // foreground owner before sampling or spending a retry.
            standby?.onClaim = () {
              standby.onClaim = null;
              watch = Timer(Duration.zero, observe);
            };
            return;
          }
          final progress =
              await Future.sync(() => decoder.getNetworkOpeningProgress(source))
                  .timeout(const Duration(seconds: 1))
                  .onError((Object _, StackTrace __) => null);
          if (!opening || !isCurrent()) {
            probe?.cancel();
            return;
          }
          if (standby?.claim != claim || claim?.active() == false) {
            probe?.cancel();
            watch = Timer(Duration.zero, observe);
            return;
          }
          if (progress == null) {
            probe?.cancel();
            final fallbackThreshold = checkThreshold != null &&
                    watchClock.elapsed < zeroByteThreshold!
                ? zeroByteThreshold
                : threshold;
            final untilRegularCheck = fallbackThreshold - watchClock.elapsed;
            watch = Timer(
                untilRegularCheck > Duration.zero
                    ? untilRegularCheck
                    : threshold,
                observe);
            return;
          }
          var wait = threshold - progress.idle;
          final zeroByteFor = progress.zeroByteFor;
          if (zeroByteFor == null || probe?.canUse() == false) {
            probe?.cancel();
          }
          if (zeroByteThreshold != null && zeroByteFor != null) {
            final zeroByteWait = zeroByteThreshold - zeroByteFor;
            if (zeroByteWait < wait) wait = zeroByteWait;
          }
          if (wait > Duration.zero &&
              zeroByteFor != null &&
              checkThreshold != null) {
            final checkWait = checkThreshold - zeroByteFor;
            if (checkWait > Duration.zero) {
              if (probe == null && checkWait < wait) wait = checkWait;
            } else {
              bool canUse() =>
                  opening &&
                  isCurrent() &&
                  standby?.claim == claim &&
                  claim?.active() != false &&
                  identical(db, database) &&
                  identical(service, api) &&
                  player.shouldStartPlayback &&
                  !startup.finished &&
                  !startup.retriedStalledOpening &&
                  !handoffPending() &&
                  canRecover();
              if (probe == null && canUse()) {
                // Keep this decoder and any outgoing audio in place while
                // testing the exact alternative's cached opening.
                final wifi = player.musicPrefetchNetworkPolicy.wifiAvailable;
                probe = _OpeningProbe(
                    alternative as ProgressiveAudioSource,
                    wifi,
                    settings.stream,
                    zeroByteThreshold! - checkThreshold,
                    canUse,
                    () =>
                        canUse() &&
                        wifi.value &&
                        settings.state.canPreloadMusicOpeningsWhileBrowsing &&
                        !database.musicHistoryRecordingPaused &&
                        api.musicSpeculationCooldown(route.server) == null &&
                        entry is Video &&
                        entry.canRoutePublicly,
                    (delay) =>
                        api.rememberMusicMediaCooldown(route.server, delay))
                  ..start(startup);
              }
              if (probe?.buffered == true) wait = Duration.zero;
            }
          }
          if (wait > Duration.zero) {
            if (probe?.pending == true) {
              // Recheck the active open while optional work is in flight.
              probe?._networkChanged();
              const poll = Duration(milliseconds: 250);
              if (poll < wait) wait = poll;
            }
            watch = Timer(wait, observe);
            return;
          }
          final draining = probe?.cancelBeforeOpen();
          if (draining != null) {
            await draining;
            if (opening && isCurrent()) watch = Timer(Duration.zero, observe);
            return;
          }
          if ((foreground || standby == null) &&
              handoff.canObserveRouteChanges &&
              (handoffPending() ||
                  await handoff.waitForRecentTransition(
                      occurrence, () => opening && isCurrent()))) {
            // The regular opening is stalled while a route change is in
            // progress. Let the foreground recovery evaluate it before an
            // alternative rendition or the Music probe budget is spent.
            probe?.cancel();
            stalled.completeError(PlayerException(
                -1, 'Audio connection interrupted', null,
                backendRetryable: true, networkTransportFailure: true));
            unawaited(decoder.stop().onError((Object _, StackTrace __) {}));
            return;
          }
          if (!opening || !isCurrent()) return;
          if (!canRecover() ||
              !startup.retryStalledOpening(refresh: nextOpening.index < 0)) {
            return;
          }
          probe?.cancel();
          MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
              trace:
                  foreground ? player.musicTraceForCurrentSource : claim?.trace,
              candidate: musicCandidateOrdinal(entry),
              failure: MusicPlaybackFault.noProgress,
              cache: MusicPlaybackCache.network);
          stalled.completeError(_StalledOpening(nextOpening.index, source.uri));
          unawaited(decoder.stop().onError((Object _, StackTrace __) {}));
        }

        watch =
            Timer(checkThreshold ?? zeroByteThreshold ?? threshold, observe);
        attempt = Future.any([attempt, stalled.future]);
      }
      if (recoveringStalledSong &&
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          source is ProgressiveAudioSource &&
          _remoteAudioSource(source) &&
          route != null &&
          musicStalledReopenLimit < deadline) {
        final notResumed = Completer<Duration?>();
        final observationWindow = musicStalledReopenLimit ~/ 3;
        Future<({int revision, int bytes})?> readTransfer() =>
            Future.sync(() => decoder.getNetworkOpeningTransfer(source))
                .timeout(const Duration(seconds: 1), onTimeout: () => null)
                .onError((Object _, StackTrace __) => null);
        bool current() =>
            opening &&
            isCurrent() &&
            _ownsParentPlayback &&
            _pendingSeek == null &&
            _wantsToPlay &&
            !_focusInterrupted &&
            player.shouldStartPlayback &&
            settings.state.musicAutoReconnect &&
            audioPlaybackRouteIsCurrent(route) &&
            service.recordingRetryCooldown(route.server) == null;
        reopenWatch =
            Timer(musicStalledReopenLimit - observationWindow, () async {
          if (!current()) return;
          final first = await readTransfer();
          if (!current() || first == null || first.bytes == 0) return;
          reopenWatch = Timer(observationWindow, () async {
            if (!current()) return;
            final latest = await readTransfer();
            if (!current() ||
                latest == null ||
                first.revision != latest.revision) {
              return;
            }
            // A live range response sometimes drips bytes without providing
            // audio. Require sustained throughput below 1 Kibit/s on the
            // same transfer. Healthy slow progress keeps the usual deadline.
            final gained = latest.bytes - first.bytes;
            final trickleLimit = observationWindow.inMilliseconds * 128 ~/ 1000;
            if (gained < 0 || gained > trickleLimit) return;
            notResumed.completeError(_StalledMusicReopen());
            unawaited(decoder.stop().onError((Object _, StackTrace __) {}));
          });
        });
        attempt = Future.any([attempt, notResumed.future]);
      }
      await attempt.timeout(deadline, onTimeout: () {
        // The owner may have reused this very decoder for a newer selection.
        if (!isCurrent()) throw PlayerInterruptedException('Selection changed');
        MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
            trace: foreground ? player.musicTraceForCurrentSource : null,
            candidate: musicCandidateOrdinal(entry),
            failure: MusicPlaybackFault.openTimeout);
        // stop() invalidates just_audio's activation synchronously. A late load
        // cannot publish READY or Play over the next source. Its platform reply
        // is allowed to settle separately from the bounded selection.
        unawaited(decoder.stop().onError((Object _, StackTrace __) {}));
        if (sharedDeadline) throw const MusicStartupBudgetExceeded();
        throw PlayerException(-1, 'Audio open timed out', null,
            backendRetryable: _remoteAudioSource(source),
            networkTransportFailure: _remoteAudioSource(source));
      });
    } on PlayerException catch (error) {
      if (isCurrent()) _rememberMusicCooldown(error, route, source);
      rethrow;
    } finally {
      opening = false;
      probe?.cancel();
      standby?.onClaim = null;
      watch?.cancel();
      reopenWatch?.cancel();
    }
  }

  void _rememberMusicCooldown(
      PlayerException error, BackendPlayback? route, AudioSource? source) {
    final delay = error.retryAfter;
    if (delay != null &&
        route != null &&
        source is UriAudioSource &&
        _remoteAudioSource(source) &&
        source.uri.origin == Uri.parse(route.server.url).origin &&
        audioPlaybackRouteIsCurrent(route)) {
      service.rememberMusicMediaCooldown(route.server, delay);
    }
  }

  Future<void> _setMusicGain(AudioPlayer decoder, AudioSource source) {
    if (!decoder.androidMusicGainEnabled) return Future<void>.value();
    final tag = source is IndexedAudioSource ? source.tag : null;
    _localMusicSources[decoder] = tag is LocalMusicSourceTag ? tag : null;
    return _applyMusicGain(decoder);
  }

  // The source queue retains played tracks as well as upcoming ones. Using the
  // remaining order would switch modes during normal playback of an album.
  static List<IdedVideo> _musicReplayGainQueue(queue.PlayerState state) =>
      state.videos.isNotEmpty ? state.videos : state.offlineVideos;

  bool _usesAlbumGain(String occurrenceId) {
    final queue = _musicReplayGainQueue(player.state);
    if (_replayGainQueue != queue) {
      _replayGainQueue = queue;
      _albumGainOccurrences = _sameAlbumOccurrences(queue);
    }
    return _albumGainOccurrences.contains(occurrenceId);
  }

  Set<String> _sameAlbumOccurrences(List<IdedVideo> queue) {
    if (queue.length < 2) return const {};
    String? albumKey;
    String? firstTrackId;
    var multipleTracks = false;
    final occurrences = <String>{};
    for (final entry in queue) {
      final key = localMusicTrackForPlayback(entry.videoId)?.albumKey;
      if (key == null || (albumKey != null && key != albumKey)) return const {};
      albumKey ??= key;
      final trackId = localMusicTrackId(entry.videoId);
      firstTrackId ??= trackId;
      if (trackId != firstTrackId) multipleTracks = true;
      occurrences.add(playbackQueueId(entry));
    }
    return multipleTracks ? occurrences : const {};
  }

  void _replayGainCatalogChanged() {
    _replayGainQueue = null;
    _refreshContextualMusicGain();
  }

  void _refreshContextualMusicGain() {
    if (player.musicSound.replayGainMode == ReplayGainMode.contextual) {
      _refreshMusicGain();
    }
  }

  Future<void> _applyMusicGain(AudioPlayer decoder) async {
    if (!decoder.androidMusicGainEnabled ||
        !identical(db, _musicGainDatabase) ||
        db.profileId != _musicGainProfile) {
      return;
    }
    final factor = _musicGainFor(_localMusicSources[decoder]);
    if (decoder.androidMusicGain == factor) return;
    try {
      await decoder.setAndroidMusicGain(factor);
    } catch (error) {
      log.fine('Music gain update failed (${error.runtimeType})');
    }
  }

  double _musicGainFor(LocalMusicSourceTag? source) {
    final sound = player.musicSound;
    final mode = sound.replayGainMode;
    return musicGainFactor(
      mode,
      source?.replayGain,
      taggedPreampDb: sound.musicTaggedPreampDb,
      untaggedPreampDb: sound.musicUntaggedPreampDb,
      albumContext: mode == ReplayGainMode.contextual &&
          source != null &&
          _usesAlbumGain(source.occurrenceId),
    );
  }

  void _refreshMusicGain() {
    _gapless.refresh();
    if (isClosed || !_ownsParentPlayback) return;
    final decoders = {
      if (audioPlayer case final current?) current,
      if (_manual?.slot.decoder case final manual?) manual,
      for (var fade = _transition.manualFade;
          fade != null;
          fade = fade.previous) ...[
        fade.outgoing,
        if (fade.automaticTail case final tail?) tail.slot.decoder,
      ],
      if (_transition.incoming?.decoder case final incoming?) incoming,
      for (final slot in _standbys.values)
        if (!slot.failed) slot.decoder,
    };
    for (final decoder in decoders) {
      unawaited(_applyMusicGain(decoder));
    }
  }

  Future<void> _retire(Future<void> release) {
    final retired = release.onError((Object error, StackTrace _) {
      log.fine('Audio decoder cleanup failed (${error.runtimeType})');
    });
    _retiring.add(retired);
    unawaited(retired.then((_) => _retiring.remove(retired)));
    return retired;
  }

  Future<void> _pauseAndRetire(AudioPlayer old,
      {bool skipCompletedPause = false}) {
    // just_audio keeps Play intent set after the decoder has reached EOF.
    final shouldPause = old.playing &&
        (!skipCompletedPause ||
            old.processingState != ProcessingState.completed);
    final pause = shouldPause ? old.pause() : Future<void>.value();
    // A route change must await the outgoing decoder even if its pause
    // acknowledgement is still in flight.
    final retired = _retire(pause.whenComplete(old.dispose));
    return pause.onError((Object error, StackTrace stack) => retired);
  }

  @override
  Future<bool> prepareMusicSelection(
      IdedVideo entry, Duration startAt, bool Function() isCurrent,
      {bool skipDownload = false,
      void Function(ManualMusicSourceFailure)? onSourceFailure}) async {
    cancelMusicSelection();
    if (isClosed || player.isClosed || audioPlayer == null || !isCurrent()) {
      return false;
    }
    final id = playbackQueueId(entry);
    final adjacent = _standbys[id];
    // The automatic queue keeps its start-at-zero buffer while a manual request
    // loads a different part of the same song.
    final reuse = !skipDownload &&
        player.admitsMusicStandby(entry) &&
        startAt == Duration.zero &&
        adjacent != null &&
        !adjacent.failed &&
        !adjacent.holdsAudiblePosition &&
        !adjacent.decoder.playing &&
        !identical(_transition.incoming, adjacent) &&
        adjacent.matches(entry);
    final browse =
        !reuse && !skipDownload && startAt == Duration.zero && entry is Video
            ? player.takeBrowseMusicAudio(entry)
            : null;
    final slot = reuse
        ? _standbys.remove(id)!
        : browse != null
            ? _StandbyAudio.browse(entry as Video, browse)
            : (_StandbyAudio(entry, _newDecoder(entry))
              ..ready = Future.value(null));
    final request = _manual = _ManualMusicDecoder(
        this, slot, startAt, isCurrent, player.openedAudioTrack,
        borrowedAdjacent: reuse, skipDownload: skipDownload);
    final ready =
        await Future.any([request.prepare(), request.cancelled.future]);
    if (!identical(_manual, request)) return false;
    if (ready &&
        request.inScope &&
        request.startupRouteIsCurrent &&
        request.decoderReady) {
      if (await _transition.startManual(request) &&
          identical(_manual, request)) {
        return true;
      }
    }
    if (!identical(_manual, request)) return false;
    final failure = request.inScope ? request.exhaustedSourceFailure : null;
    final terminalFailure =
        request.inScope ? request.terminalSourceFailure : null;
    cancelMusicSelection();
    if (failure != null) throw failure;
    if (terminalFailure != null) onSourceFailure?.call(terminalFailure);
    return false;
  }

  @override
  void cancelMusicSelection() {
    final request = _manual;
    if (request == null) return;
    _manual = null;
    _transition.cancelManual(request);
    request.cancelled.complete(false);
    final slot = request.slot;
    final entry = slot.entry;
    final id = playbackQueueId(entry);
    final wanted = _adjacentEntries[id];
    final failedDownload = entry is Video &&
        entry.downloadPlaybackOnly &&
        request.exhaustedSourceFailure != null;
    final restore = request.borrowedAdjacent &&
        slot.sourceFailure is! _StalledOpening &&
        !failedDownload &&
        wanted != null &&
        slot.matches(wanted) &&
        request.samePlaybackContext &&
        request.startupRouteIsCurrent &&
        !isClosed &&
        !player.isClosed &&
        !player.state.isClosing &&
        !player.state.isHidden &&
        player.state.isAudio &&
        player.state.currentQueueId != id &&
        !_standbys.containsKey(id);
    if (restore && !request.changedDecoder) {
      // An unchanged queue won't publish its window again. Give it back its
      // original zero-position decoder, including a preload still in flight.
      _standbys[id] = slot;
    } else {
      _retire(slot.browse?.revoke().whenComplete(slot.decoder.dispose) ??
          slot.decoder.dispose());
      if (restore) _stage(wanted);
    }
  }

  void _updateAdjacents(List<IdedVideo> entries) {
    final currentEntry = state.video ?? state.offlineVideo;
    final wanted = <String, IdedVideo>{
      if (!isClosed &&
          audioPlayer != null &&
          player.state.isAudio &&
          !NetworkProxy.instance.isChanging)
        for (final entry in entries.take(2))
          if ((entry is Video && entry.musicMetadata != null ||
                  entry is DownloadedVideo && entry.musicMetadata != null) &&
              player.admitsMusicStandby(entry) &&
              providerMusicTrackForPlayback(entry.videoId) == null &&
              (currentEntry == null ||
                  playbackQueueId(entry) != playbackQueueId(currentEntry)))
            playbackQueueId(entry): entry,
    };
    _adjacentEntries = wanted;
    for (final id in _standbys.keys.toList()) {
      final slot = _standbys[id]!;
      final entry = wanted[id];
      if (entry != null && slot.matches(entry)) continue;
      if (identical(_transition.incoming, slot)) {
        _transition._fallBackToHandoff(slot, release: true);
      }
      _standbys.remove(id);
      if (!slot.failed) _retire(slot.decoder.dispose());
    }
    for (final item in wanted.entries) {
      if (_standbys.containsKey(item.key)) continue;
      final manual = _manual;
      if (manual != null &&
          manual.borrowedAdjacent &&
          manual.slot.matches(item.value)) {
        continue;
      }
      _stage(item.value);
    }
    _gapless.refresh();
  }

  void _stage(IdedVideo entry) {
    final slot = _StandbyAudio(entry, _newDecoder(entry));
    _standbys[playbackQueueId(entry)] = slot;
    slot.ready = _prepare(slot);
  }

  bool _isMusicStandbyBuffered(IdedVideo entry) {
    final slot = _standbys[playbackQueueId(entry)];
    return player.admitsMusicStandby(entry) &&
        slot != null &&
        !slot.failed &&
        slot.matches(entry) &&
        slot.decoder.processingState == ProcessingState.ready;
  }

  Future<bool> _awaitMusicStandby(IdedVideo entry) async {
    final slot = _standbys[playbackQueueId(entry)];
    if (slot == null || !slot.matches(entry)) return false;
    final prepared = await slot.ready;
    if (slot.sourceFailure?.retryAfter case final delay?) {
      throw MusicPreparationCooldown(delay);
    }
    if (slot.sourceFailure case final failure? when failure.uploadUnavailable) {
      throw failure;
    }
    return prepared != null && _isMusicStandbyBuffered(entry);
  }

  void _refreshStandbyQuality(
      _StandbyAudio slot, MusicStreamingQuality quality) {
    slot.ready = slot.ready.then((prepared) {
      if (prepared == null || prepared.streamingQuality == quality) {
        return prepared;
      }
      return _prepare(slot, previous: prepared);
    });
  }

  Future<AudioPlaybackSources?> _prepare(_StandbyAudio slot,
      {AudioPlaybackSources? previous}) async {
    final entry = slot.entry;
    final id = playbackQueueId(entry);
    final owner = db;
    final profileId = owner.profileId;
    final proxy = NetworkProxy.instance.config;
    bool active() =>
        !isClosed &&
        !player.isClosed &&
        identical(db, owner) &&
        db.profileId == profileId &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config) &&
        player.admitsMusicStandby(entry) &&
        (identical(_standbys[id], slot) ||
            identical(_manual?.slot, slot) ||
            identical(_promoted, slot));
    try {
      if (!active()) return null;
      final offline = entry is DownloadedVideo ? entry : null;
      if (offline != null && offline.profileId != profileId) return null;
      final video = entry is Video ? entry : null;
      final sources = await resolveAudioPlaybackSources(
          video: video,
          offlineVideo: offline,
          selectedOriginOnly: player.isRollingMusicStandby(entry),
          skipDownload: player.isRollingMusicStandby(entry) &&
              video != null &&
              !video.downloadPlaybackOnly,
          openedAudioTrack: player.openedAudioTrack,
          isCurrent: active,
          verifyPinnedCompletion: false,
          sessionId:
              'standby:${identityHashCode(slot)}:${DateTime.now().microsecondsSinceEpoch}');
      if (!active()) return null;
      if (sources != null && sources.sources.isNotEmpty) {
        await _setMusicGain(slot.decoder, sources.sources.first);
        if (!active()) return null;
        // Queue traversal starts songs at zero even if they have watch history.
        if (!samePreparedAudioSource(previous, sources)) {
          slot.holdsAudiblePosition = false;
          await _openAudioSource(slot.decoder, sources.sources.first,
              entry: entry,
              position: Duration.zero,
              isCurrent: active,
              nextOpening:
                  _nextOpening(sources.sources, 0, sources.audioOnlySources),
              standby: slot,
              route: sources.playbackRoute);
        }
        if (active()) return sources;
      }
    } catch (error) {
      if (error is PlayerException) {
        slot.sourceFailure = error;
        if (entry is Video && active()) service.discardPreparedMusic(entry);
      }
      // An optional warm failure is silent. A selected song still gets its
      // ordinary admitted sources and recovery policy.
    }
    if (identical(_standbys[id], slot)) {
      slot.failed = true;
      _retire(slot.decoder.dispose());
    }
    return null;
  }

  Duration? _resumePosition(String videoId, int seconds) {
    if (isLocalMusicPlaybackId(videoId)) return null;
    final progress = db.getVideoProgress(videoId);
    return progress > 0 && progress < 0.9
        ? Duration(seconds: (seconds * progress).floor())
        : null;
  }

  void initPlayer() {
    if (audioPlayer == null) {
      _bindDecoder(_newDecoder(state.offlineVideo ?? state.video));
    }
  }

  void _discardPreparingDecoder() {
    final preparation = _preparingDecoder;
    _preparingDecoder = null;
    if (preparation != null) {
      _retire(preparation.then<void>((decoder) async => decoder?.dispose()));
    }
  }

  void _bindDecoder(AudioPlayer current) {
    audioPlayer = current;
    _crossProfileSource = null;
    _silenceSource = null;
    _skipSilenceUpdate = null;
    unawaited(_listenForAudioInterruptions(current));
    bool active() =>
        !isClosed &&
        !_terminalErrorSent &&
        _ownsParentPlayback &&
        identical(audioPlayer, current);
    _playerSubscriptions.addAll([
      current.playbackEventStream.listen((value) {
        if (active()) _gapless.observe(current, value);
      }),
      current.playerStateStream.listen((value) {
        if (active() && !_gapless.awaitingBoundary(current)) {
          onStateStreamChange(value);
        }
      }, onError: (Object error, StackTrace stack) {
        if (active()) onPlaybackError(error);
      }),
      current.errorStream.listen((error) {
        if (active()) onPlaybackError(error);
      }),
      current.positionStream.listen((value) {
        if (active() && !_gapless.awaitingBoundary(current)) {
          onPositionChanged(value);
        }
      }),
      current.durationStream.listen((value) {
        if (active() && !_gapless.awaitingBoundary(current)) {
          onDurationChanged(value);
        }
      }),
      current.bufferedPositionStream.listen((value) {
        if (active() && !_gapless.awaitingBoundary(current)) {
          onBufferChanged(value);
        }
      }),
      current.pitchStream.listen((value) {
        if (active() &&
            !_awaitingBackendMetadata &&
            _loadingGeneration == null) {
          final semitones = semitonesForPitchFactor(value);
          if (semitones != null) _reportPitch(semitones);
        }
      }),
      current.speedStream.listen((value) {
        if (active() &&
            !_awaitingBackendMetadata &&
            _loadingGeneration == null) {
          player.setEvent(MediaEvent<double>(
              state: MediaState.ready,
              type: MediaEventType.speedChanged,
              value: value));
        }
      }),
    ]);
  }

  void _reportPitch(int semitones) {
    player.setEvent(MediaEvent<int>(
        state: MediaState.ready,
        type: MediaEventType.pitchChanged,
        value: semitones));
  }

  Future<void> _listenForAudioInterruptions(AudioPlayer current) async {
    final session = await AudioSession.instance;
    if (isClosed || !identical(audioPlayer, current)) return;
    _playerSubscriptions
        .add(session.interruptionEventStream.listen(handleAudioInterruption));
  }

  @visibleForTesting
  void handleAudioInterruption(AudioInterruptionEvent event) {
    if (isClosed) return;
    _transition.interruption(event);
    if (!_ownsParentPlayback) return;
    final endingDuck = !event.begin && event.type == AudioInterruptionType.duck;
    if (event.type == AudioInterruptionType.duck &&
        (!endingDuck || !_focusInterrupted)) {
      return;
    }
    _stopStallWatch();
    if (event.begin) {
      // Permanent loss abandons Android's focus request and may never produce
      // an end event. Cancel automatic resume, but allow a later explicit Play
      // to reach just_audio, which requests audio focus before playing.
      _focusInterrupted = event.type == AudioInterruptionType.pause;
      _focusGeneration = _playbackGeneration;
      _resumeAfterFocus =
          event.type == AudioInterruptionType.pause && _wantsToPlay;
      if (event.type == AudioInterruptionType.unknown) {
        _wantsToPlay = false;
        _deferredFocusResume = false;
      }
      return;
    }
    _focusInterrupted = false;
    final resume = (event.type == AudioInterruptionType.pause || endingDuck) &&
        _resumeAfterFocus &&
        (_deferredFocusResume || endingDuck) &&
        _focusGeneration == _playbackGeneration;
    _resumeAfterFocus = false;
    _deferredFocusResume = false;
    final generation = _playbackGeneration;
    // just_audio owns ordinary pause/resume, but a later duck cancels its
    // remembered pause. Release that blocking pause on gain, as well as any
    // source recovery explicitly deferred while focus was unavailable.
    if (resume) {
      scheduleMicrotask(() {
        if (!isClosed &&
            generation == _playbackGeneration &&
            _ownsParentPlayback &&
            !_terminalErrorSent &&
            _loadingGeneration == null &&
            _wantsToPlay &&
            !_focusInterrupted &&
            player.shouldStartPlayback) {
          play();
        }
      });
    }
  }

  bool get _awaitingBackendMetadata =>
      _backendMetadataGeneration == _playbackGeneration;

  void _stopStallWatch({bool forgetProgress = false}) {
    _stallTimer?.cancel();
    _stallTimer = null;
    _startupProgressTimer?.cancel();
    _startupProgressTimer = null;
    _stallRevision++;
    _stallDetector.reset(forgetProgress: forgetProgress);
    if (forgetProgress) _lastMusicProgress = null;
  }

  /// Native playhead for the silent Music video and audio-to-Watch handoff.
  Future<Duration?> sampleMusicVideoPosition() async {
    final current = audioPlayer;
    if (current == null) return null;
    bool canSample() =>
        !isClosed &&
        _sourceAdmitted &&
        _ownsParentPlayback &&
        !_terminalErrorSent &&
        _loadingGeneration == null &&
        !_awaitingBackendMetadata &&
        _pendingSeek == null &&
        _currentMusicSeek?.inFlight != true &&
        !_gapless.awaitingBoundary(current);
    if (!canSample()) return null;
    final revision = _sourceLoadRevision;
    final progressRevision = _stallRevision;
    final modeGeneration = player.playbackPositionGeneration;
    final sample = await current
        .getNativePlaybackProgress()
        .timeout(const Duration(milliseconds: 200), onTimeout: () => null)
        .catchError((Object _) => null);
    if (!canSample() ||
        !identical(current, audioPlayer) ||
        revision != _sourceLoadRevision ||
        progressRevision != _stallRevision ||
        modeGeneration != player.playbackPositionGeneration ||
        sample == null ||
        sample.seekPending ||
        sample.hasError ||
        sample.processingState != ProcessingState.ready) {
      return null;
    }
    return sample.position;
  }

  bool _canWatchProgress(AudioPlayer current) =>
      !isClosed &&
      !_terminalErrorSent &&
      _ownsParentPlayback &&
      player.state.isAudio &&
      _sourceAdmitted &&
      (state.video != null || state.offlineVideo != null) &&
      _loadingGeneration == null &&
      !_awaitingBackendMetadata &&
      _wantsToPlay &&
      !_focusInterrupted &&
      !player.playbackInterrupted &&
      player.shouldStartPlayback &&
      identical(audioPlayer, current) &&
      current.processingState != ProcessingState.completed &&
      current.playing;

  void _startStallWatch() {
    final current = audioPlayer;
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        current == null ||
        !_canWatchProgress(current)) {
      return;
    }
    _stallTimer ??= Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(checkForStalledPlayback());
    });
    if (!_selectedSourceIsMusic ||
        _reportedProgressRevision == _sourceLoadRevision ||
        _startupProgressRevision == _sourceLoadRevision) {
      return;
    }
    _startupProgressRevision = _sourceLoadRevision;
    // Require the same native advancement as the regular watchdog before
    // releasing startup priority. Never restart this pair on the same load.
    _startupProgressTimer = Timer(const Duration(milliseconds: 200), () {
      _startupProgressTimer = Timer(const Duration(milliseconds: 550), () {
        _startupProgressTimer = null;
        unawaited(checkForStalledPlayback(startupSample: true));
      });
      unawaited(checkForStalledPlayback(startupSample: true));
    });
  }

  Future<({int revision, NativePlaybackProgress? sample})> _nativeProgress(
      AudioPlayer current) {
    final revision = _sourceLoadRevision;
    return Future<NativePlaybackProgress?>.sync(
            current.getNativePlaybackProgress)
        .catchError((Object _) => null)
        .then((sample) => (revision: revision, sample: sample));
  }

  /// Fresh native snapshots establish progress; the animated Dart position
  /// stream extrapolates time and cannot establish a silent decoder stall.
  @visibleForTesting
  Future<void> checkForStalledPlayback({bool startupSample = false}) async {
    final current = audioPlayer;
    if (current == null || !_canWatchProgress(current)) {
      _stopStallWatch();
      return;
    }
    // Coalesce timer ticks only. Error recovery needs its own fresh playhead
    // because an in-flight watchdog snapshot can predate a completed seek.
    if (_watchdogProgressRequest != null) return;
    final generation = _playbackGeneration;
    final revision = _stallRevision;
    final video = state.video;
    final offlineVideo = state.offlineVideo;
    final request = _watchdogProgressRequest = _nativeProgress(current);
    final result = await request
        .timeout(
            startupSample
                ? const Duration(milliseconds: 350)
                : const Duration(seconds: 3),
            onTimeout: () => (revision: _sourceLoadRevision, sample: null))
        .whenComplete(() {
      if (identical(_watchdogProgressRequest, request)) {
        _watchdogProgressRequest = null;
        _startStallWatch();
      }
    });
    if (generation != _playbackGeneration ||
        revision != _stallRevision ||
        result.revision != _sourceLoadRevision ||
        !identical(state.video, video) ||
        !identical(state.offlineVideo, offlineVideo) ||
        !_canWatchProgress(current)) {
      return;
    }
    final sample = result.sample;
    if (sample == null) {
      // A missing observation breaks the interval. Keep the timer armed so a
      // later native reply can establish a fresh baseline after a transient gap.
      _stallDetector.reset();
      return;
    }
    final playing = sample.playWhenReady &&
        sample.isPlaying &&
        sample.processingState == ProcessingState.ready &&
        sample.suppressionReason == 0 &&
        !sample.seekPending &&
        !sample.hasError;
    player.setEvent(MediaEvent<Duration>(
        type: MediaEventType.playbackSample,
        value: sample.position,
        state: playing
            ? MediaState.playing
            : sample.processingState == ProcessingState.buffering
                ? MediaState.buffering
                : MediaState.pause));
    final route = video?.playbackConnection ?? video?.backendPlayback;
    final stalled = _stallDetector.observe(sample,
        eligible: true,
        watchMusic: _selectedSourceIsMusic,
        fastMusicRecovery: _selectedSourceIsMusic &&
            !_playbackOffline &&
            settings.state.musicAutoReconnect &&
            _remoteAudioSource(current.audioSource) &&
            route != null &&
            audioPlaybackRouteIsCurrent(route) &&
            service.recordingRetryCooldown(route.server) == null,
        recoveringMusic: _stallRecoverySourceRevision == _sourceLoadRevision);
    final advanced = playing &&
        _selectedSourceIsMusic &&
        _stallDetector.confirmsPlayback(sample);
    if (advanced) {
      _playabilitySeekPending = false;
      // A failed seek can supply a recovery target until the original source
      // demonstrates that it resumed playback on its own.
      if (_currentMusicSeek?.inFlight == false) _musicDecoderSeek = null;
      _lastMusicProgress = sample;
    }
    if (advanced && _reportedProgressRevision != _sourceLoadRevision) {
      _reportedProgressRevision = _sourceLoadRevision;
      _startupProgressTimer?.cancel();
      _startupProgressTimer = null;
      if ((offlineVideo ?? video) case final entry?) {
        final quality = _playabilityQuality;
        player.confirmMusicStartup(entry,
            generation: parentPlaybackGeneration,
            remote: !_playbackOffline && !_usingDownloadedSource,
            route: quality != null && _remoteAudioSource(current.audioSource)
                ? _remainingFormatRoute
                : null,
            quality: quality);
      }
      final pending = _pendingMusicReliability;
      if (pending != null && pending.revision == _sourceLoadRevision) {
        _pendingMusicReliability = null;
        pending.confirm();
      }
      if (!_playbackOffline && video != null) {
        player.reportMusicUploadProgress(video);
      }
    }
    if (_playbackOffline) {
      final entry = offlineVideo ?? video;
      if (stalled && _selectedSourceIsMusic && entry != null) {
        // A local decoder stall can advance its queue without resolving any
        // alternate source for this occurrence.
        final skipped = player.trySkipStalledLocalMusicOccurrence(
            generation: parentPlaybackGeneration,
            occurrenceId: playbackQueueId(entry));
        if (skipped && !isClosed && generation == _playbackGeneration) {
          _terminalErrorSent = true;
          _wantsToPlay = false;
          _abRepeat.detach();
          _stopStallWatch();
          unawaited(current.pause());
          emit(state.copyWith(loading: false));
        } else if (!skipped) {
          _stallDetector.reset();
        }
      }
      return;
    }
    if (video == null) return;
    player.reportPlaybackRecoveryProgress(video, sample.position,
        playing: playing);
    player.reportBackendPlaybackProgress(
        video.videoId, video.backendPlayback, sample.position,
        playing: playing);
    if (stalled) {
      final startup = !_stallDetector.hasAdvanced;
      if (startup) {
        MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
            trace: player.musicTraceForCurrentSource,
            candidate: musicCandidateOrdinal(video),
            failure: MusicPlaybackFault.noProgress);
      }
      _beginPlaybackRecovery(current,
          startup ? const _MusicStartupStall() : const _AudioPlaybackStall(),
          stalledAt: sample);
    }
  }

  void onStateStreamChange(PlayerState state) {
    if (_terminalErrorSent ||
        !_ownsParentPlayback ||
        _awaitingBackendMetadata) {
      return;
    }
    log.fine('Player state event $state');
    final buffering = state.processingState == ProcessingState.buffering;
    if (_sourceAdmitted &&
        state.processingState != ProcessingState.completed &&
        (!state.playing ||
            (buffering && _transition.manualFade?.promoted != true))) {
      // During a manual overlap buffering freezes the envelope at the last
      // confirmed position. The outgoing decoder stays audible while it can.
      // Suspending preparation below can retire the audible standby.
      _transition.suspend(
          interrupted: true, keepPausedDecoder: !state.playing && !buffering);
    }
    // EOF hands the prepared successor to the next foreground open. Dropping
    // its standby here would force a second network read on every transition.
    if (state.processingState != ProcessingState.completed) {
      player.setMusicOpeningPlaybackReady(_sourceAdmitted &&
          _loadingGeneration == null &&
          state.processingState == ProcessingState.ready);
    }
    if (!state.playing) {
      _stopStallWatch();
    } else {
      _startStallWatch();
    }
    switch (state.processingState) {
      case ProcessingState.idle:
        // looks like this is causing issues with the player control notification
        // MiniPlayerController.to()?.eventStream.add(MediaEvent(state: MediaState.idle));
        break;
      case ProcessingState.loading:
        if (_sourceLoadRevision == 1 && _selectedSourceIsMusic) {
          player.musicDecoderLoading();
        }
        player.setEvent(const MediaEvent(state: MediaState.loading));
        break;
      case ProcessingState.buffering:
        // Audio focus can interrupt or resume playback before buffering ends.
        final changed = _loadingGeneration == null &&
            state.playing != player.state.isPlaying;
        player.setEvent(MediaEvent(
            state: MediaState.buffering,
            type: changed
                ? (state.playing ? MediaEventType.play : MediaEventType.pause)
                : null));
        break;
      case ProcessingState.ready:
        _gapless.refresh();
        // The initial load publishes Ready with its admitted position below.
        // A raw decoder event here would complete the tap and rebuild the
        // controls while the route, seek and audio focus are still pending.
        if ((_sourceLoadRevision == 1 || _promoted?.browse != null) &&
            _loadingGeneration != null &&
            !_sourceAdmitted &&
            _selectedSourceIsMusic &&
            !kIsWeb &&
            defaultTargetPlatform == TargetPlatform.android &&
            _remoteAudioSource(audioPlayer?.audioSource)) {
          break;
        }
        final video = this.state.video;
        if (_sourceAdmitted &&
            _loadingGeneration == null &&
            audioPlayer?.processingState == ProcessingState.ready) {
          _completedSourceRevision = null;
          _seekAwayFromEofRevision = null;
          if (video != null) player.reportMusicUploadReady(video);
        }
        if (!_playbackOffline && video != null && _loadingGeneration == null) {
          player.reportPlaybackRecoveryReady(video, playing: state.playing);
          player.reportBackendPlaybackReady(
              video.videoId, video.backendPlayback,
              playing: state.playing);
        }
        player.setEvent(const MediaEvent(state: MediaState.ready));
        if (_loadingGeneration == null &&
            state.playing == audioPlayer?.playing) {
          // Ignore a queued ready/paused event if Play already changed the
          // current decoder intent. Otherwise this can drop Android's media
          // foreground state while a cold start is requesting audio focus.
          player.setEvent(MediaEvent(
              state: MediaState.playing,
              type:
                  state.playing ? MediaEventType.play : MediaEventType.pause));
        }
        break;
      case ProcessingState.completed:
        // Play or Pause can emit another completed state while a seek is
        // leaving EOF. Wait for Ready before handling another completion.
        if (!_sourceAdmitted ||
            _loadingGeneration != null ||
            audioPlayer?.processingState != ProcessingState.completed ||
            _completedSourceRevision == _sourceLoadRevision) {
          return;
        }
        final seek = _currentMusicSeek;
        if (seek != null && seek.inFlight) {
          seek.deferredEof = true;
          return;
        }
        if (_seekAwayFromEofRevision == _sourceLoadRevision) return;
        _musicDecoderSeek = null;
        if (_abRepeat.handleCompletion()) return;
        _completedSourceRevision = _sourceLoadRevision;
        _transition.completed();
        // EOF ends progress observation, not admission of the installed source.
        // Replay or a seek away from EOF must retain recovery for that source.
        _stopStallWatch();
        player.setEvent(const MediaEvent(state: MediaState.completed));
        break;
    }
  }

  void onDurationChanged(Duration? duration) {
    if (isClosed ||
        _terminalErrorSent ||
        !_ownsParentPlayback ||
        audioPlayer == null ||
        _awaitingBackendMetadata) {
      return;
    }
    final musicTimeline =
        _selectedSourceIsMusic && state.video?.liveNow != true;
    if (musicTimeline && audioPlayer!.duration != duration) return;
    _abRepeat.syncAvailability();
    if (musicTimeline) {
      _reportMusicSourceDuration(duration);
      return;
    }
    emit(state.copyWith(loading: false));
    player.setEvent(MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.durationChanged,
        value: duration ?? const Duration(seconds: 1)));
  }

  void _reportMusicSourceDuration(Duration? duration) {
    final entry = state.offlineVideo ?? state.video;
    if (!_sourceAdmitted ||
        _loadingGeneration != null ||
        !_selectedSourceIsMusic ||
        entry == null ||
        playbackQueueId(entry) != player.state.currentQueueId ||
        (entry is Video && entry.liveNow == true)) {
      return;
    }
    player.reportMusicDecoderDuration(
        playbackQueueId(entry), player.playbackPositionGeneration, duration);
    if (duration != null &&
        duration > Duration.zero &&
        entry is DownloadedVideo &&
        isLocalMusicPlaybackId(entry.videoId) &&
        entry.lengthSeconds == 0) {
      player.reportLocalMusicDuration(entry.videoId, duration);
    }
    final effectiveDuration = player.duration;
    emit(state.copyWith(loading: false, audioLength: effectiveDuration));
    player.setEvent(MediaEvent<Duration>(
        state: MediaState.playing,
        type: MediaEventType.durationChanged,
        value: effectiveDuration));
  }

  @override
  Duration? get mountedDuration =>
      _sourceAdmitted && _ownsParentPlayback && _selectedSourceIsMusic
          ? player.observedMusicDuration
          : null;

  void onPositionChanged(Duration position) {
    if (_terminalErrorSent ||
        !_ownsParentPlayback ||
        _awaitingBackendMetadata ||
        _loadingGeneration != null ||
        (_currentMusicSeek?.inFlight == true &&
            audioPlayer?.processingState == ProcessingState.completed)) {
      return;
    }
    if (_abRepeat.handlePosition(position)) return;
    if (_sourceAdmitted) player.reportMusicLyricPosition(position);
    final current = audioPlayer;
    if (_sourceAdmitted &&
        current != null &&
        current.processingState != ProcessingState.completed) {
      player.updateSleepTrackFade(
          position, current.duration ?? state.audioLength, current.speed);
    }
    _transition.update(position: position);
    if (isClosed ||
        _terminalErrorSent ||
        !_ownsParentPlayback ||
        current == null ||
        !identical(audioPlayer, current) ||
        _awaitingBackendMetadata ||
        !sampleProgress()) {
      return;
    }
    emit(state.copyWith(audioPosition: position));
    player.setEvent(MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.progress,
        value: position));
  }

  void _reportMusicAbRepeatSeek(Duration position) {
    _lastMusicProgress = null;
    resetPlaybackSamples();
    emit(state.copyWith(audioPosition: position));
    player.setEvent(DecoderSeekEvent(position));
    player.setEvent(MediaEvent<Duration>(
        state: MediaState.playing,
        type: MediaEventType.progress,
        value: position));
  }

  void onPlaybackError(Object error) {
    final current = audioPlayer;
    if (isClosed ||
        !_ownsParentPlayback ||
        !player.state.isAudio ||
        current == null ||
        _terminalErrorSent) {
      return;
    }
    if (_loadingGeneration == _playbackGeneration) {
      // If prepare fails its future owns recovery. A failure after native
      // READY can instead arrive while speed, pitch or admission is pending.
      _setupPlaybackError ??= error;
      return;
    }
    if (_sourceAdmitted &&
        _selectedSourceIsMusic &&
        error is PlayerException &&
        error.hasInstanceCooldown) {
      if (error.retryAfter != null) {
        _rememberMusicCooldown(
            error, _remainingFormatRoute, current.audioSource);
      }
      _failPlayback(error,
          musicUploadFailure: PlaybackFailureReason.rateLimited);
      return;
    }
    final unplayableMusicRendition = error is PlayerException &&
        _selectedSourceIsMusic &&
        (error.renditionUnplayable ||
            error.uploadUnavailable && !_usingDownloadedSource ||
            isTemporaryMusicMediaFailure(error) &&
                _remoteAudioSource(current.audioSource));
    final hasRemainingFormat = error is PlayerException &&
        _remainingFormats.isNotEmpty &&
        (error.mediaOriginBlocked ||
            (!_selectedSourceIsMusic &&
                !error.hasInstanceCooldown &&
                !error.mediaAccessRefused &&
                !error.nadekoMediaRefused &&
                (error.renditionUnplayable || error.uploadUnavailable)));
    final staleWatchManifest = state.video != null &&
        player.watchAudioPreferenceFor(state.video!) != null &&
        _watchManifestSource(current.audioSource) &&
        _refreshableWatchManifestFailure(error);
    if (_playbackOffline ||
        !_sourceAdmitted ||
        (!unplayableMusicRendition &&
            !hasRemainingFormat &&
            !staleWatchManifest &&
            !isAutomaticMusicFile(state.video) &&
            state.video?.playbackSourceId is! ReusedMusicAudio &&
            !_retryableAudioFailure(error) &&
            !_networkAudioFailure(error)) ||
        state.video == null) {
      final entry = state.offlineVideo ?? state.video;
      final route = _remainingFormatRoute;
      final quality = _playabilityQuality;
      if (_sourceAdmitted &&
          _selectedSourceIsMusic &&
          !_playbackOffline &&
          _wantsToPlay &&
          !_focusInterrupted &&
          !_playabilitySeekPending &&
          _remoteAudioSource(current.audioSource) &&
          entry is Video &&
          route != null &&
          quality != null) {
        player.reportTerminalMusicAudioFailure(entry, route, error,
            generation: parentPlaybackGeneration, quality: quality);
      }
      _failPlayback(error,
          unavailableOccurrence: _playbackOffline &&
                  unplayableMusicRendition &&
                  _sourceAdmitted &&
                  entry != null
              ? playbackQueueId(entry)
              : null);
      return;
    }
    if (_usingDownloadedSource) _downloadReuseFailed = true;
    _beginPlaybackRecovery(current, error);
  }

  void _beginPlaybackRecovery(AudioPlayer current, Object error,
      {NativePlaybackProgress? stalledAt}) {
    if (_loadingGeneration != null || _terminalErrorSent || isClosed) return;
    if (state.video case final video? when !_playbackOffline) {
      service.discardPreparedMusic(video);
    }
    final generation = _playbackGeneration;
    final parentGeneration = player.backendPlaybackGeneration;
    final sourceRevision = _sourceLoadRevision;
    final positionGeneration = player.playbackPositionGeneration;
    final occurrence =
        state.video == null ? null : playbackQueueId(state.video!);
    _loadingGeneration = generation;
    _transition.suspend(interrupted: true, keepPausedDecoder: true);
    _stopStallWatch();
    emit(state.copyWith(loading: true));
    Future<void> recover() async {
      // Error callbacks may arrive while the Dart animation still extrapolates
      // progress. Prefer the native playhead; never use a seek target as proof.
      final initialPosition = stalledAt?.position ?? current.position;
      final sample = stalledAt == null
          ? await _nativeProgress(current).timeout(const Duration(seconds: 3),
              onTimeout: () => (revision: sourceRevision, sample: null))
          : null;
      if (isClosed ||
          generation != _playbackGeneration ||
          parentGeneration != player.backendPlaybackGeneration ||
          !identical(audioPlayer, current)) {
        return;
      }
      final measured = sample?.revision == sourceRevision &&
              sample?.sample?.seekPending == false
          ? sample?.sample
          : null;
      // A seek dispatched before the error is not in the loading queue. If it
      // failed or is still outstanding, reapply it on the replacement source.
      _pendingSeek ??= _currentMusicSeek?.position;
      // A ready decoder's animated clock can run ahead before its error is
      // delivered. The normal position stream is suspended during recovery.
      if (_selectedSourceIsMusic &&
          _sourceAdmitted &&
          sourceRevision == _sourceLoadRevision &&
          occurrence != null &&
          _pendingSeek == null &&
          !_playabilitySeekPending &&
          measured != null &&
          measured.hasError &&
          !measured.position.isNegative &&
          player.correctMusicRecoveryPosition(measured.position,
              occurrence: occurrence, generation: positionGeneration) &&
          measured.position < state.audioPosition) {
        emit(state.copyWith(audioPosition: measured.position));
      }
      await _loadAudioSource(current, generation,
          offline: false,
          startAt: measured?.position ?? initialPosition,
          outgoingMusicSample: _selectedSourceIsMusic &&
                  measured != null &&
                  measured.playWhenReady &&
                  (measured.isPlaying || measured.position > Duration.zero)
              ? measured
              : null,
          missingMusicSample: _selectedSourceIsMusic &&
              _sourceAdmitted &&
              sample != null &&
              sample.sample == null &&
              sample.revision == _sourceLoadRevision &&
              _wantsToPlay &&
              current.playing,
          stalledAt: stalledAt,
          firstError: error,
          preserveCrossfade: true,
          allowStreamRefresh: true);
    }

    unawaited(player.duringMusicStartup(state.video, recover));
  }

  void _failPlayback(Object error,
      {Duration? position,
      String? unavailableOccurrence,
      bool afterStall = false,
      Video? failedBackup,
      bool temporaryStreamFailure = false,
      PlaybackFailureReason? musicUploadFailure}) {
    if (isClosed || _terminalErrorSent) return;
    _terminalErrorSent = true;
    _abRepeat.detach();
    final id = player.state.currentQueueId;
    final provider = _ownsParentPlayback
        ? providerMusicTrackForPlayback(
            (state.offlineVideo ?? state.video)?.videoId)
        : null;
    if (id != null && provider != null) {
      player.reportProviderSeekability(
          id, parentPlaybackGeneration, provider.uri,
          canSeek: false);
      unawaited(LocalMusicLibrary.instance.revalidate());
    }
    _remainingFormats = {};
    _remainingFormatRoute = null;
    _playabilityQuality = null;
    _clearMusicQuality();
    _clearWatchAudioTracks();
    _stopStallWatch();
    if (unavailableOccurrence != null &&
        _ownsParentPlayback &&
        _wantsToPlay &&
        !_focusInterrupted &&
        player.shouldStartPlayback &&
        (afterStall || player.canSkipUnavailablePlaylistOccurrence)) {
      // Keep the parent's Play intent for the successor, while stopping the
      // failed decoder before the queue switch can start another one.
      unawaited(audioPlayer?.pause());
      // A successful skip bypasses the normal error event. Finish the failed
      // selection before the successor replaces its trace.
      if (unavailableOccurrence == id && _selectedSourceIsMusic) {
        player.musicTraceForCurrentSource
            ?.finish(MusicPlaybackOutcome.failed, error: error);
      }
      final skipped = afterStall
          ? player.trySkipStalledMusicOccurrence(
              generation: parentPlaybackGeneration,
              occurrenceId: unavailableOccurrence)
          : player.trySkipUnavailableMusicOccurrence(
              generation: parentPlaybackGeneration,
              occurrenceId: unavailableOccurrence);
      if (skipped) {
        _wantsToPlay = false;
        emit(state.copyWith(loading: false));
        return;
      }
    }
    // A failed source is not playing. Publish pause before the error so the
    // controls and notification stop without hiding the actionable failure.
    if (position != null) {
      emit(state.copyWith(audioPosition: position));
      player.setEvent(MediaEvent<Duration>(
          state: MediaState.ready,
          type: MediaEventType.progress,
          value: position));
    }
    pause();
    // Native and metadata exceptions may contain signed URLs or request data.
    log.warning('Audio playback failed (${error.runtimeType})');
    final source = failedBackup ?? state.video;
    if (!_playbackOffline && source != null) {
      service.discardPreparedMusic(source);
    }
    final route = source?.playbackConnection ?? source?.backendPlayback;
    var reason = musicUploadFailure;
    if (!_playbackOffline && isNadekoAudioRefusal(error, route?.server)) {
      reason = PlaybackFailureReason.nadekoMediaRefused;
    } else if (!_playbackOffline &&
        (error is _NoAdmittedAudioOrigin ||
            (error is PlayerException && error.mediaOriginBlocked))) {
      reason = PlaybackFailureReason.separateMediaHost;
    } else if (error is MusicStartupBudgetExceeded) {
      reason = PlaybackFailureReason.temporaryStreamFailure;
    } else if (reason == null &&
        source?.playbackSourceId is MusicAlternateUpload) {
      reason =
          musicUploadFailureReasonFor(classifyMusicAlternateFailure(error));
    } else if (!_playbackOffline &&
        source?.musicMetadata != null &&
        classifyMusicAlternateFailure(error) ==
            MusicAlternateUploadStatus.rateLimited) {
      reason = PlaybackFailureReason.rateLimited;
    } else if (reason == null && temporaryStreamFailure) {
      reason = PlaybackFailureReason.temporaryStreamFailure;
    }
    var allowWebPlayer = error is NoPlayableMusicRendition;
    if (reason == PlaybackFailureReason.separateMediaHost ||
        error is PlayerException &&
            error.backendRetryable &&
            error.manifestHttpStatus != null) {
      final watch = state.video;
      allowWebPlayer = !_sourceAdmitted &&
          watch != null &&
          player.watchAudioPreferenceFor(watch) != null &&
          route != null &&
          service.recordingRetryCooldown(route.server) == null &&
          (error is! PlayerException ||
              !error.mediaAccessRefused &&
                  !error.nadekoMediaRefused &&
                  !error.hasInstanceCooldown &&
                  error.retryAfter == null);
    }
    final details = !_playbackOffline &&
            route != null &&
            (reason == null ||
                reason == PlaybackFailureReason.nadekoMediaRefused ||
                reason == PlaybackFailureReason.temporaryStreamFailure ||
                reason == PlaybackFailureReason.separateMediaHost)
        ? RecordingPlaybackFailure(
            error: reason == PlaybackFailureReason.nadekoMediaRefused
                ? PlaybackFailureReason.nadekoMediaRefused
                : error,
            instance: route.server,
            stage: RecordingFailureStage.audio,
            webPlayerVideoId: allowWebPlayer
                ? RecordingPlaybackFailure.webPlayerIdFor(source)
                : null,
            reason: reason)
        : reason;
    player.setEvent(MediaEvent(state: MediaState.error, value: details));
    emit(state.copyWith(error: 'Audio playback failed', loading: false));
  }

  void _clearMusicQuality() {
    if (identical(player.musicAudioQuality, _publishedQuality)) {
      player.musicAudioQuality = null;
    }
    _publishedQuality = null;
    if (identical(
        player.loadCachedMusicAudioQuality, _publishedCachedQualityLoader)) {
      player.loadCachedMusicAudioQuality = null;
    }
    _publishedCachedQualityLoader = null;
  }

  void _clearWatchAudioTracks() {
    _watchAudioTracks = const [];
    _selectedWatchAudioTrackId = null;
    _manifestDefaultWatchAudioId = null;
    _manifestAudioOptionsKnown = false;
    _watchAudioRoute = null;
    _discoveredWatchAudio = null;
    _watchAudioDiscoveryRequest = null;
  }

  Future<void> _reportFileAdvisory(
    AudioPlayer decoder,
    UriAudioSource source, {
    required String queueId,
    required int generation,
    required bool Function() isCurrent,
  }) async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        !const {'file', 'content'}.contains(source.uri.scheme)) {
      return;
    }
    final int? tag;
    try {
      tag = await decoder.getCurrentFileAdvisory(source);
    } catch (_) {
      // Advisory metadata is optional and cannot fail playback.
      return;
    }
    if (!isCurrent()) return;
    final advisory = MusicContentAdvisory.fromPlatformCode(tag);
    player.reportMusicContentAdvisory(
        queueId: queueId, generation: generation, advisory: advisory);
  }

  bool get _hasCurrentDiscoveredWatchAudio {
    final discovered = _discoveredWatchAudio;
    return discovered != null &&
        identical(discovered.video, state.video) &&
        identical(discovered.route, _watchAudioRoute) &&
        discovered.generation == _playbackGeneration;
  }

  WatchAudioTrack? _equivalentMountedWatchTrack(WatchAudioTrack option) =>
      _watchAudioTracks
          .where((track) =>
              track.id == option.id ||
              (watchAudioLanguage(track.id) != null &&
                  watchAudioLanguage(track.id) ==
                      watchAudioLanguage(option.id) &&
                  track.label.trim().toLowerCase() ==
                      option.label.trim().toLowerCase()))
          .singleOrNull;

  List<WatchAudioTrack> get watchAudioTracks {
    if (!_ownsParentPlayback || !player.state.isAudio) return const [];
    if (!_hasCurrentDiscoveredWatchAudio) return _watchAudioTracks;
    return [
      ..._watchAudioTracks,
      for (final option in _discoveredWatchAudio!.options)
        if (_equivalentMountedWatchTrack(option.choice) == null) option.choice,
    ];
  }

  String? get selectedWatchAudioTrackId =>
      watchAudioTracks.isEmpty ? null : _selectedWatchAudioTrackId;

  String? get originalWatchAudioTrackId =>
      originalWatchAudioId(watchAudioTracks);

  String? get defaultWatchAudioTrackId {
    final video = state.video;
    if (video == null) return null;
    // With an ambiguous manifest, display the confirmed automatic result only
    // while Video default is the current preference. An explicit choice is not
    // evidence of which track the decoder would choose after a reset.
    final automatic = player.savedWatchAudioTrackId == null &&
            !player.hasLocalWatchAudioChoice
        ? selectedWatchAudioTrackId
        : null;
    if (_manifestAudioOptionsKnown) {
      return _manifestDefaultWatchAudioId ?? automatic;
    }
    final defaults = {
      for (final format in video.adaptiveFormats ?? const [])
        if (format.audioTrack?.audioIsDefault == true) format.audioTrack!.id,
      for (final format in video.formatStreams ?? const [])
        if (format.audioTrack?.audioIsDefault == true) format.audioTrack!.id,
    };
    if (defaults.isNotEmpty) return defaults.singleOrNull ?? automatic;
    if (_hasCurrentDiscoveredWatchAudio) {
      final discoveredDefault =
          defaultWatchManifestAudio(_discoveredWatchAudio!.options)?.choice;
      return discoveredDefault == null
          ? automatic
          : _equivalentMountedWatchTrack(discoveredDefault)?.id ??
              discoveredDefault.id;
    }
    return watchAudioTracks
            .where((track) => watchAudioIsOriginal(track.label))
            .singleOrNull
            ?.id ??
        automatic;
  }

  bool get audioPreferenceUnavailable =>
      player.savedWatchAudioTrackId != null &&
      watchAudioTracks.isNotEmpty &&
      preferredWatchAudioTrack(player.savedWatchAudioTrackId, watchAudioTracks,
              preferredLabel: player.savedWatchAudioLabel) ==
          null;

  Future<bool> selectOriginalWatchAudioTrack() async {
    final original = originalWatchAudioTrackId;
    if (original == null) return false;
    return _chooseWatchAudioTrack(original, original: true);
  }

  Future<bool> selectWatchAudioTrack(String? trackId) =>
      _chooseWatchAudioTrack(trackId);

  bool get canCheckOtherAudioTracks {
    final mounted = audioPlayer?.audioSource;
    return watchAudioTracks.length <= 1 &&
        _watchAudioRoute != null &&
        state.video?.dashUrl != null &&
        !_hasCurrentDiscoveredWatchAudio &&
        !(mounted is DashAudioSource &&
            mounted.inlineDashManifest != null &&
            _watchAudioTracks.isNotEmpty);
  }

  Future<bool> checkOtherAudioTracks() async {
    if (!canCheckOtherAudioTracks ||
        _watchAudioDiscoveryRequest != null ||
        _loadingGeneration != null ||
        _selectingWatchAudioTrack) {
      return false;
    }
    final video = state.video;
    final route = _watchAudioRoute;
    if (video == null || route == null) return false;
    final admitted =
        proxiedPlaybackMediaUrl(video.dashUrl, route.server, adaptive: true);
    if (admitted == null || !audioPlaybackRouteIsCurrent(route)) return false;
    final request = _watchAudioDiscoveryRequest = Object();
    final generation = _playbackGeneration;
    final revision = _sourceLoadRevision;
    final database = db;
    final mode = player.playbackPositionGeneration;
    final queue = player.state.currentQueueId;
    bool active() =>
        !isClosed &&
        _ownsParentPlayback &&
        identical(request, _watchAudioDiscoveryRequest) &&
        identical(database, db) &&
        player.playbackPositionGeneration == mode &&
        player.state.currentQueueId == queue &&
        generation == _playbackGeneration &&
        revision == _sourceLoadRevision &&
        identical(video, state.video) &&
        identical(route, _watchAudioRoute) &&
        _loadingGeneration == null &&
        audioPlaybackRouteIsCurrent(route);
    try {
      String? body;
      var originBlocked = false;
      final resolved = await service.dashManifestResolver.resolve(
          admitted, video.videoId, route.server,
          requireManifest: true,
          throwRetryable: true,
          onMediaOriginBlocked: () => originBlocked = true,
          onManifest: (content) => body = content,
          isCurrent: active);
      if (!active() || originBlocked || resolved == null || body == null) {
        return false;
      }
      final options = await watchManifestAudioOptions(body!);
      if (!active() || options.isEmpty) return false;
      _discoveredWatchAudio = (
        video: video,
        route: route,
        generation: generation,
        options: options,
        source: (
          url: resolved,
          dash: true,
          inlineDashManifest: body,
          generated: false,
          language: null,
          label: null,
          trackId: null
        )
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      if (identical(request, _watchAudioDiscoveryRequest)) {
        _watchAudioDiscoveryRequest = null;
      }
    }
  }

  WatchManifestSource? _manifestForWatchSelection(
      Video video, String? trackId) {
    final discovered = _discoveredWatchAudio;
    if (discovered != null &&
        _hasCurrentDiscoveredWatchAudio &&
        identical(discovered.video, video) &&
        (trackId == null ||
            discovered.options.any((option) => option.choice.id == trackId))) {
      return discovered.source;
    }
    return player.watchManifestFor(video);
  }

  Future<bool> _chooseWatchAudioTrack(String? trackId,
      {bool original = false}) async {
    final generation = _playbackGeneration;
    final parentGeneration = player.backendPlaybackGeneration;
    final modeGeneration = player.playbackPositionGeneration;
    final queueId = player.state.currentQueueId;
    final database = db;
    final current = audioPlayer;
    final video = state.video;
    final route = _watchAudioRoute;
    bool active() =>
        !isClosed &&
        !player.isClosed &&
        player.state.isAudio &&
        _ownsParentPlayback &&
        generation == _playbackGeneration &&
        parentGeneration == player.backendPlaybackGeneration &&
        modeGeneration == player.playbackPositionGeneration &&
        queueId == player.state.currentQueueId &&
        identical(database, db) &&
        identical(current, audioPlayer);

    if (!active() ||
        current == null ||
        video == null ||
        route == null ||
        _selectingWatchAudioTrack ||
        _loadingGeneration != null ||
        (trackId != null &&
            !watchAudioTracks.any((track) => track.id == trackId))) {
      return false;
    }
    final label = watchAudioTracks
        .where((track) => track.id == trackId)
        .firstOrNull
        ?.label;
    final uniqueLabel = label != null &&
        watchAudioTracks
                .where((track) =>
                    watchAudioLanguage(track.id) ==
                        watchAudioLanguage(trackId) &&
                    track.label.toLowerCase() == label.toLowerCase())
                .length ==
            1;
    Future<void> saveChoice() => player.saveWatchAudioChoice(
        state.video ?? video, original ? watchOriginalAudioPreference : trackId,
        label: uniqueLabel ? label : null);
    if (trackId == null
        ? player.savedWatchAudioTrackId == null &&
            !player.hasLocalWatchAudioChoice &&
            (defaultWatchAudioTrackId == null ||
                _selectedWatchAudioTrackId == defaultWatchAudioTrackId)
        : _selectedWatchAudioTrackId == trackId) {
      await saveChoice();
      return true;
    }

    final previousRevision = _sourceLoadRevision;
    _selectingWatchAudioTrack = true;
    _loadingGeneration = generation;
    _transition.stop();
    _stopStallWatch();
    try {
      final loaded = await _loadAudioSource(current, generation,
          offline: false,
          startAt: null,
          selectionRoute: route,
          watchSelection: (trackId: trackId));
      if (!active()) return false;
      if (loaded &&
          (trackId == null || _selectedWatchAudioTrackId == trackId)) {
        await saveChoice();
        return true;
      }
      if (_sourceLoadRevision != previousRevision) {
        // Native setup can discard the previous source even when it rejects
        // the new one. Reopen the prior selection using the current intent.
        _loadingGeneration = generation;
        await _loadAudioSource(current, generation,
            offline: false, startAt: _pendingSeek, selectionRoute: route);
      } else {
        // Admission can reject an option while the old decoder is still
        // mounted. Apply transport requests deferred by the selection load.
        final pending = _pendingSeek;
        if (pending != null) {
          _pendingSeek = null;
          seek(pending);
        }
        if (_wantsToPlay &&
            !current.playing &&
            _completedSourceRevision != previousRevision) {
          play();
        }
      }
      return false;
    } finally {
      _selectingWatchAudioTrack = false;
      if (active()) _startStallWatch();
    }
  }

  void _enableCachedMusicQuality(Video video, BackendPlayback route) {
    final generation = _playbackGeneration;
    final database = db;
    final proxyRevision = NetworkProxy.instance.revision;
    bool active() =>
        !isClosed &&
        !player.isClosed &&
        _ownsParentPlayback &&
        _playbackGeneration == generation &&
        !player.state.isHidden &&
        !player.state.isClosing &&
        identical(database, db) &&
        NetworkProxy.instance.revision == proxyRevision &&
        audioPlaybackRouteIsCurrent(route) &&
        route.activityRoute?.hasCurrentPreference != false &&
        identical(video, state.video) &&
        identical(video.playbackSourceId,
            player.state.currentlyPlaying?.playbackSourceId);
    Future<MusicAudioQualityMenu?> lookup() async {
      if (!active() || _loadingGeneration != null) return null;
      final revision = _sourceLoadRevision;
      bool current() =>
          active() &&
          _loadingGeneration == null &&
          _sourceLoadRevision == revision;
      try {
        final online = await service.loadCachedMusicQualityDetails(video,
            isCurrent: current);
        if (!current()) return null;
        final plan = await resolveAudioPlaybackSources(
            video: online,
            offlineVideo: null,
            sessionId: 'music-quality:${identityHashCode(online)}',
            isCurrent: current,
            qualityRoute: route,
            skipDownload: true);
        if (!current() || plan == null || plan.qualities.isEmpty) return null;
        _publishMusicQuality(
            video, route, plan.qualities, null, plan.streamingQuality,
            cachedQuality: (video: online, isCurrent: active));
        return player.musicAudioQuality;
      } catch (_) {
        // A failed menu lookup leaves the cached decoder and its intent intact.
        return null;
      }
    }

    Future<MusicAudioQualityMenu?>? pending;
    Future<MusicAudioQualityMenu?> load() =>
        pending ??= lookup().whenComplete(() => pending = null);
    _publishedCachedQualityLoader = player.loadCachedMusicAudioQuality = load;
  }

  void _publishMusicQuality(
      Video video,
      BackendPlayback route,
      Set<MusicAudioQuality> qualities,
      MusicAudioQuality? effective,
      MusicStreamingQuality streamingQuality,
      {({Video video, bool Function() isCurrent})? cachedQuality}) {
    final generation = _playbackGeneration;
    final queueId = player.state.currentQueueId;
    late final MusicAudioQualityMenu menu;
    menu = MusicAudioQualityMenu(
      videoId: video.videoId,
      choices: List.unmodifiable(qualities),
      selected: _qualityPreference,
      effective: effective,
      saved: _usingDownloadedSource,
      select: (choice) async {
        bool active() =>
            !isClosed &&
            !player.isClosed &&
            player.state.isAudio &&
            _ownsParentPlayback &&
            _playbackGeneration == generation &&
            player.state.currentQueueId == queueId &&
            (cachedQuality?.isCurrent() ?? true) &&
            identical(player.musicAudioQuality, menu);
        final current = audioPlayer;
        if (current == null ||
            !active() ||
            _loadingGeneration != null ||
            (choice != null && !menu.choices.contains(choice))) {
          return false;
        }
        if (choice == menu.selected &&
            (choice != null ||
                streamingQuality == MusicStreamingQuality.forDatabase(db))) {
          return true;
        }
        final previous = _qualityPreference;
        final previousRevision = _sourceLoadRevision;
        _loadingGeneration = generation;
        _transition.suspend(interrupted: true, keepPausedDecoder: true);
        _qualityPreference = choice;
        _stopStallWatch();
        try {
          // The decoder retains the queue and focus intent while replacing
          // just its source. Newer seeks and pauses still win during setup.
          final loaded = await _loadAudioSource(current, generation,
              offline: false,
              startAt: null,
              selectionRoute: route,
              preserveCrossfade: true,
              cachedQuality: cachedQuality);
          if (!loaded && active()) {
            _qualityPreference = previous;
            if (cachedQuality != null) {
              if (_sourceLoadRevision != previousRevision) {
                _loadingGeneration = generation;
                await _loadAudioSource(current, generation,
                    offline: false,
                    startAt: _pendingSeek,
                    selectionRoute: route,
                    cachedQuality: effective == null ? null : cachedQuality);
              } else {
                final pending = _pendingSeek;
                if (pending != null) {
                  _pendingSeek = null;
                  seek(pending);
                }
                if (_wantsToPlay && !current.playing) play();
              }
            }
          }
          return loaded &&
              _playbackGeneration == generation &&
              (choice == null || _qualityPreference == choice);
        } finally {
          if (active()) _startStallWatch();
        }
      },
    );
    _publishedQuality = player.musicAudioQuality = menu;
  }

  Future<bool> _loadAudioSource(AudioPlayer current, int generation,
      {required bool offline,
      required Duration? startAt,
      NativePlaybackProgress? stalledAt,
      NativePlaybackProgress? outgoingMusicSample,
      bool missingMusicSample = false,
      BackendPlayback? selectionRoute,
      ({Video video, bool Function() isCurrent})? cachedQuality,
      ({String? trackId})? watchSelection,
      _StandbyAudio? standby,
      _ManualMusicDecoder? selection,
      bool loadingDeferred = false,
      bool continueOverlap = false,
      bool resumePausedOverlap = false,
      bool preserveCrossfade = false,
      Object? firstError,
      bool allowStreamRefresh = false}) async {
    final browseAudio = standby?.browse;
    _abRepeat.detach();
    var video = state.video;
    final requireResumeFile =
        video != null && player.androidMusicResumeRequiresFile(video);
    final offlineVideo = state.offlineVideo;
    final entry = offline ? offlineVideo : video;
    final fingerprint = explicitAudioDownloadFingerprint(entry);
    final parentGeneration = parentPlaybackGeneration;
    final modeGeneration = player.playbackPositionGeneration;
    final transportIntent = player.transportIntentRevision;
    bool measureOutcome() =>
        selectionRoute == null &&
        watchSelection == null &&
        !player.state.isHidden &&
        !player.state.isClosing;
    var captureCurrentPosition = selectionRoute != null && startAt == null;
    final selectingAfterEof = captureCurrentPosition &&
        _completedSourceRevision == _sourceLoadRevision &&
        _seekAwayFromEofRevision != _sourceLoadRevision;
    if (selectingAfterEof) {
      // Choosing a rendition after completion is not a Play command.
      _wantsToPlay = false;
    }
    final outgoingRevision = _sourceLoadRevision;
    var outgoingProgress = stalledAt ??
        outgoingMusicSample ??
        (missingMusicSample ? _lastMusicProgress : null);
    var awaitingOutgoingSource = missingMusicSample ||
        outgoingProgress != null ||
        captureCurrentPosition &&
            _sourceAdmitted &&
            current.processingState != ProcessingState.completed;
    final stalledAfterRecovery =
        _stallRecoverySourceRevision == _sourceLoadRevision;
    final establishedMusicStall = stalledAt != null &&
        _selectedSourceIsMusic &&
        !offline &&
        !_usingDownloadedSource &&
        video?.downloadPlaybackOnly != true &&
        (firstError is! _MusicStartupStall || stalledAfterRecovery);
    // A prepared Music source and its companion-enabled fallback can share
    // a URI. Re-admit only the source variants that have not been tried.
    Set<_AudioFormatRoute>? remainingAfterError = (firstError
                    is _MusicStartupStall &&
                _remainingFormats.isNotEmpty &&
                (!player.isMusicAudio || settings.state.musicAutoReconnect)) ||
            firstError is PlayerException &&
                (firstError.mediaOriginBlocked ||
                    firstError.uploadUnavailable ||
                    firstError.renditionUnplayable ||
                    isTemporaryMusicMediaFailure(firstError))
        ? _remainingFormats
        : null;
    final queueId = player.state.currentQueueId;
    final database = db;
    Video? instanceFallback;
    Video? failedBackup;
    ({
      Video entry,
      BackendPlayback route,
      MusicStreamingQuality quality,
      Object error
    })? remoteFailure;
    final mountedRoute = _remainingFormatRoute;
    final mountedQuality = _playabilityQuality;
    if (firstError != null &&
        video != null &&
        mountedRoute != null &&
        mountedQuality != null &&
        _remoteAudioSource(current.audioSource)) {
      remoteFailure = (
        entry: video,
        route: mountedRoute,
        quality: mountedQuality,
        error: firstError
      );
    }
    BackendPlayback? originFallbackRoute =
        remainingAfterError == null ? null : _remainingFormatRoute;
    bool active() =>
        !isClosed &&
        parentGeneration == player.backendPlaybackGeneration &&
        player.state.isAudio &&
        (watchSelection == null ||
            modeGeneration == player.playbackPositionGeneration) &&
        generation == _playbackGeneration &&
        identical(audioPlayer, current) &&
        (cachedQuality?.isCurrent() ?? true) &&
        ((originFallbackRoute == null && selectionRoute == null) ||
            (identical(db, database) &&
                player.state.currentQueueId == queueId)) &&
        (offline
            ? identical(state.offlineVideo, offlineVideo)
            : identical(state.video, video));

    bool finishOutgoingSource({bool nativeCompleted = false}) {
      if (!awaitingOutgoingSource || _pendingSeek != null) return false;
      final completed = current.processingState == ProcessingState.completed;
      if (!completed && !nativeCompleted) return false;
      // Let the outgoing decoder finish rather than mounting a replacement
      // at EOF. Its completion event may have already arrived during loading.
      if (_backendMetadataGeneration == generation) {
        _backendMetadataGeneration = null;
      }
      _loadingGeneration = null;
      emit(state.copyWith(loading: false, error: null));
      if (completed) {
        onStateStreamChange(
            PlayerState(current.playing, ProcessingState.completed));
      }
      return true;
    }

    void checkFallbackRoute() {
      final connection = (instanceFallback ?? video)?.playbackConnection;
      final route = connection?.isInstanceFallback == true ||
              connection?.activityRoute != null ||
              isAutomaticMusicFile(video) ||
              video?.playbackSourceId is ReusedMusicAudio ||
              video?.playbackSourceId is PreparedMusicSource ||
              video?.playbackSourceId is MusicAlternateUpload
          ? connection
          : originFallbackRoute;
      if (route != null && !audioPlaybackRouteIsCurrent(route)) {
        throw StateError('Playback context changed');
      }
    }

    Object? failure = remainingAfterError == null ? firstError : null;
    final watchPlayback =
        video != null && player.watchAudioPreferenceFor(video) != null;
    var watchManifestUnavailable = watchPlayback &&
        firstError != null &&
        _watchManifestSource(current.audioSource) &&
        _refreshableWatchManifestFailure(firstError);
    var refreshedWatchManifest = false;
    var failureFromDownload = firstError != null && _usingDownloadedSource;
    var reconnectDisabled = false;
    var eligibleBackupFailure = false;
    var refusedOpening = false;
    var triedBackupForMissingPrimaryRendition = false;
    var missingRenditionRecoveryUnavailable = false;
    final networkOccurrence = player.decoderNetworkPlaybackOccurrence;
    Video? pendingNetworkVideo;

    Future<PlaybackNetworkRecovery> recoverNetworkFailure(
        Object error, Video? source,
        {required bool remote}) async {
      if (!remote ||
          !_networkAudioFailure(error) ||
          !player.decoderPlaybackNetworkHandoff.canObserveRouteChanges ||
          source == null ||
          _playbackOffline ||
          source.downloadPlaybackOnly ||
          source.explicitMusicDownload != null) {
        return PlaybackNetworkRecovery.unchanged;
      }
      bool sameOccurrence() =>
          active() &&
          identical(database, db) &&
          player.decoderNetworkPlaybackOccurrence == networkOccurrence;
      final recovery = await player.decoderPlaybackNetworkHandoff.recover(
          occurrence: networkOccurrence,
          transportFailure: true,
          isCurrent: sameOccurrence);
      if (!sameOccurrence() || finishOutgoingSource()) {
        return PlaybackNetworkRecovery.stale;
      }
      if (recovery == PlaybackNetworkRecovery.offline) {
        _failPlayback(error,
            position: _pendingSeek ?? startAt ?? current.position,
            musicUploadFailure: PlaybackFailureReason.networkOffline);
      }
      if (recovery != PlaybackNetworkRecovery.retry) return recovery;
      if (!_wantsToPlay ||
          !player.intendsPlayback ||
          (_selectedSourceIsMusic && !settings.state.musicAutoReconnect)) {
        // A verified interruption says nothing about the chosen instance.
        // Leave the failed occurrence available for explicit Play without
        // rebuilding media after Pause or against the reconnect setting.
        _failPlayback(error,
            position: _pendingSeek ?? startAt ?? current.position,
            musicUploadFailure: PlaybackFailureReason.temporaryStreamFailure);
        return PlaybackNetworkRecovery.stale;
      }

      // Refresh exactly the source which was being decoded, including an
      // admitted backup, without marking the old route unhealthy. Discard its
      // signed URL/manifest and rebuild the audio list from the fresh response.
      _backendMetadataGeneration = generation;
      try {
        final refreshed = await player.refreshNetworkHandoffPlayback(source,
            isCurrent: sameOccurrence);
        if (!sameOccurrence()) return PlaybackNetworkRecovery.stale;
        pendingNetworkVideo = refreshed.preservingMusicMetadataFrom(source);
        return PlaybackNetworkRecovery.retry;
      } finally {
        if (_backendMetadataGeneration == generation) {
          _backendMetadataGeneration = null;
        }
      }
    }

    MissingMusicPlaybackRecovery? missingMusic;
    if (queueId != null && active()) {
      player.reportMusicContentAdvisory(
          queueId: queueId, generation: parentGeneration, advisory: null);
    }
    var checkedRuntimeNetwork = false;
    try {
      while (active()) {
        if (pendingNetworkVideo case final next?) {
          pendingNetworkVideo = null;
          if (instanceFallback != null) {
            instanceFallback = next;
          } else {
            video = next;
            emit(state.copyWith(
                video: next,
                audioLength: Duration(seconds: next.lengthSeconds ?? 0),
                loading: true,
                error: null));
          }
          remoteFailure = null;
          remainingAfterError = null;
          originFallbackRoute = null;
          failedBackup = null;
          watchManifestUnavailable = false;
          refusedOpening = false;
          failure = null;
        }
        if (!checkedRuntimeNetwork &&
            firstError != null &&
            _networkAudioFailure(firstError) &&
            player.decoderPlaybackNetworkHandoff.canObserveRouteChanges) {
          checkedRuntimeNetwork = true;
          // Both rendition fallback and metadata recovery must wait for the
          // route handoff decision, including startup stalls with alternatives.
          try {
            final recovery = await recoverNetworkFailure(
                firstError, instanceFallback ?? video,
                remote: _remoteAudioSource(current.audioSource));
            if (!active() ||
                recovery == PlaybackNetworkRecovery.stale ||
                recovery == PlaybackNetworkRecovery.inProgress ||
                recovery == PlaybackNetworkRecovery.offline) {
              return false;
            }
            if (recovery == PlaybackNetworkRecovery.retry) {
              failure = null;
              continue;
            }
          } catch (error) {
            if (!active()) return false;
            // Only freshly observed metadata errors enter standard recovery.
            failure = error;
            remoteFailure = null;
            remainingAfterError = null;
          }
        }
        if (failure != null) {
          final source = instanceFallback ?? video;
          if (source != null && isAutomaticMusicFile(source)) {
            if (requireResumeFile) throw failure;
            _downloadReuseFailed = true;
          }
          final route = source?.backendPlayback ?? source?.playbackConnection;
          final canRecoverRoute = selectionRoute == null &&
              watchSelection == null &&
              !failureFromDownload &&
              source?.downloadPlaybackOnly != true &&
              route?.manualSelection != true;
          final recoverWatchManifest = watchManifestUnavailable &&
              selectionRoute == null &&
              watchSelection == null &&
              !failureFromDownload &&
              source?.downloadPlaybackOnly != true &&
              route != null &&
              _refreshableWatchManifestFailure(failure);
          final refreshWatchManifest = recoverWatchManifest &&
              !refreshedWatchManifest &&
              instanceFallback == null;
          final refreshPrepared = canRecoverRoute &&
              settings.state.musicAutoReconnect &&
              source != null &&
              shouldRefreshPreparedMusic(source, failure);
          final missingBackupRendition = canRecoverRoute &&
              canTryBackupForMissingRendition(source, failure);
          final missingBackendRendition = canRecoverRoute &&
              canTryBackendForMissingRendition(source, failure);
          if (missingBackendRendition || missingBackupRendition) {
            missingMusic ??= MissingMusicPlaybackRecovery();
          }
          if (_playbackOffline ||
              (!_retryableAudioFailure(failure) &&
                  !refusedOpening &&
                  !recoverWatchManifest &&
                  !refreshPrepared &&
                  !isAutomaticMusicFile(source) &&
                  source?.playbackSourceId is! ReusedMusicAudio &&
                  !missingBackupRendition &&
                  !missingBackendRendition) ||
              source?.playbackSourceId is MusicAlternateUpload ||
              source == null) {
            throw failure;
          }
          if (allowStreamRefresh &&
              !recoverWatchManifest &&
              player.isMusicAudio &&
              !settings.state.musicAutoReconnect) {
            reconnectDisabled = true;
            throw failure;
          }
          _backendMetadataGeneration = generation;
          Video? next;
          Object? metadataFailure;
          var sameRoute = false;
          try {
            // A confirmed trickle during recovery exhausted this plan.
            // Other admitted routes can still offer a healthy transfer.
            if (!refusedOpening &&
                failure is! _StalledMusicReopen &&
                ((allowStreamRefresh &&
                        instanceFallback == null &&
                        !recoverWatchManifest) ||
                    refreshWatchManifest ||
                    source.downloadPlaybackOnly ||
                    source.playbackSourceId is ReusedMusicAudio ||
                    refreshPrepared ||
                    failure is _StalledOpening && failure.refresh)) {
              try {
                if (refreshWatchManifest) refreshedWatchManifest = true;
                next = await player.refreshCurrentPlayback(source,
                    isCurrent: active);
                sameRoute = next != null;
              } catch (error) {
                if (!active()) return false;
                if (!(missingBackendRendition || missingBackupRendition) ||
                    !isUnavailableMusicVideo(error)) {
                  if (!isPlaybackMetadataRetryable(error)) rethrow;
                  if (missingBackendRendition || missingBackupRendition) {
                    missingMusic?.hasUnconfirmedRoute = true;
                  }
                  if (refreshWatchManifest ||
                      establishedMusicStall ||
                      !isBackendRetryable(error)) {
                    metadataFailure = error;
                  }
                }
              }
            }
            if (!active() || finishOutgoingSource()) return false;
            if (next == null &&
                !refusedOpening &&
                source.backendPlayback != null) {
              try {
                next = await player.retryPlaybackBackend(source,
                    isCurrent: active,
                    missingMusic: missingBackendRendition ? missingMusic : null,
                    onRetry: (request) {
                  if (active() &&
                      player.setRequestedBackend(source.videoId, request)) {
                    player.setEvent(MediaEvent(
                        state: MediaState.loading,
                        type: MediaEventType.backendRetry,
                        value: request.label));
                  }
                });
              } catch (error) {
                if (!active()) return false;
                if (!isPlaybackMetadataRetryable(error)) rethrow;
                metadataFailure = error;
              }
            }
            if (next == null &&
                active() &&
                canRecoverRoute &&
                (route?.isInstanceFallback != true ||
                    route?.activityRoute?.hasBackups == true) &&
                (missingBackupRendition ||
                    refusedOpening ||
                    recoverWatchManifest ||
                    failure is _AudioPlaybackStall ||
                    _transientAudioOpenFailure(failure))) {
              eligibleBackupFailure = true;
              var backupConfirmedMissing = false;
              try {
                instanceFallback = await player.tryPlaybackInstanceFallback(
                    source,
                    isCurrent: active,
                    missingMusic: missingBackupRendition ? missingMusic : null);
              } catch (error) {
                if (!missingBackupRendition ||
                    !isUnavailableMusicVideo(error)) {
                  rethrow;
                }
                instanceFallback = null;
                backupConfirmedMissing = true;
              }
              if (missingBackupRendition) {
                triedBackupForMissingPrimaryRendition |=
                    route?.isInstanceFallback != true;
                // A rejected backup does not establish that this upload lacks
                // a usable rendition on every admitted route.
                missingRenditionRecoveryUnavailable =
                    instanceFallback == null && !backupConfirmedMissing;
              }
            }
          } finally {
            if (_backendMetadataGeneration == generation) {
              _backendMetadataGeneration = null;
            }
          }
          if (!active() || finishOutgoingSource()) return false;
          if (next != null) {
            next = next.preservingMusicMetadataFrom(source);
            video = next;
            if (!sameRoute) player.reportBackendVideoLoaded(next);
            emit(state.copyWith(
                video: next,
                audioLength: Duration(seconds: next.lengthSeconds ?? 0),
                loading: true,
                error: null));
          } else if (instanceFallback == null) {
            // A busy or revoked route may return without spending its retry.
            // Do not treat that as evidence to look for another recording.
            missingRenditionRecoveryUnavailable |= missingBackendRendition &&
                source.backendPlayback?.canRetry == true;
            throw metadataFailure ?? failure;
          }
          failure = null;
        }
        failureFromDownload = false;
        try {
          final staged = standby;
          standby = null;
          final manual = selection;
          selection = null;
          final warmPlan = manual?.admittedPlan ??
              await staged?.awaitSelection(player.musicStartupBudgetFor(entry),
                  player.musicTraceForCurrentSource, active);
          if (!active()) return false;
          final provider =
              providerMusicTrackForPlayback((offlineVideo ?? video)?.videoId);
          final sourceCanSeek = provider == null
              ? !isOpenedAudioPlaybackId(entry?.videoId) || _canSeekAudio
              : manual?.providerCanSeek ??
                  await LocalMusicLibrary.instance
                      .canSeekProviderTrack(provider);
          if (!active()) return false;
          // A manual selection rechecked its source after reaching native ready,
          // immediately before the parent committed it. An adjacent preload
          // can be much older and needs fresh admission at this point.
          var blockedMediaOrigin = false;
          final watch = !offline && video != null
              ? player.watchAudioPreferenceFor(video)
              : null;
          if (watchSelection != null && watch == null) return false;
          final warmSource = warmPlan?.sources.firstOrNull;
          final sessionId =
              '${identityHashCode(this)}:$generation:${DateTime.now().microsecondsSinceEpoch}';
          final plan = manual?.admittedPlan ??
              await resolveAudioPlaybackSources(
                video: cachedQuality?.video ?? instanceFallback ?? video,
                offlineVideo: offline ? offlineVideo : null,
                openedAudioTrack: player.openedAudioTrack,
                sessionId: sessionId,
                isCurrent: active,
                qualityRoute: selectionRoute,
                qualityPreference: _qualityPreference,
                preparedOpening: warmSource is ProgressiveAudioSource &&
                        warmSource.mediaCompanions == null
                    ? warmSource.sourceUrl
                    : player.preparedMusicOpening(video),
                pausedBrowseOffer: staged?.browse?.offer,
                adoptCompanionOpening:
                    (_pendingSeek ?? startAt ?? Duration.zero) == Duration.zero,
                watchAudio: watchSelection == null
                    ? watch
                    : (
                        trackId: watchSelection.trackId,
                        progressiveUrl: watch?.progressiveUrl
                      ),
                explicitWatchSelection: watchSelection != null,
                preferredWatchLabel: watch == null
                    ? null
                    : watchSelection != null
                        ? watchAudioTracks
                            .where(
                                (track) => track.id == watchSelection.trackId)
                            .firstOrNull
                            ?.label
                        : player.savedWatchAudioLabel,
                watchManifest: offline || video == null
                    ? null
                    : watchSelection == null
                        ? player.watchManifestFor(instanceFallback ?? video)
                        : _manifestForWatchSelection(
                            instanceFallback ?? video, watchSelection.trackId),
                preferWatchDash: settings.state.useDash,
                // During a crossfade the incoming song is already audible.
                // Revalidate that rendition without restarting it at zero if
                // the profile default changed in the middle of the overlap.
                streamingQualityOverride:
                    continueOverlap ? warmPlan?.streamingQuality : null,
                skipDownload: cachedQuality != null ||
                    _downloadReuseFailed ||
                    (video != null &&
                        player.androidMusicResumeUsesRemote(video)),
                verifyPinnedCompletion: !continueOverlap,
                onBlockedMediaOrigin: () => blockedMediaOrigin = true,
              );
          if (!active() || finishOutgoingSource() || plan == null) {
            return false;
          }
          final preparedIndex = manual?.sourceIndex ?? 0;
          var prepared = warmPlan != null &&
              current.playbackEvent.errorCode == null &&
              current.processingState == ProcessingState.ready &&
              samePreparedAudioSource(warmPlan, plan, index: preparedIndex);
          final browse = manual == null ? staged?.browse : null;
          if (browse != null) {
            if (video == null) {
              browse.recordFailure(PausedMusicHandoffFailure.responseChanged);
              prepared = false;
            } else if ((_pendingSeek ?? startAt ?? Duration.zero) !=
                Duration.zero) {
              browse.recordFailure(PausedMusicHandoffFailure.requestedSeek);
              prepared = false;
            } else {
              prepared = await browse.promote(video, plan, active);
            }
            if (!prepared) await browse.revoke();
            if (!active()) return false;
          }
          final firstIndex = prepared ? preparedIndex : 0;
          if (!_playbackOffline && video != null) {
            player.setRequestedBackend(video.videoId, video.backendPlayback);
          }
          final (
            sources: admitted,
            :playbackRoute,
            :menuRoute,
            :qualities,
            :sourceQualities,
            :audioOnlySources,
            :watchTracks,
            :watchTrackIds,
            :watchManifestPreparations,
            :streamingQuality
          ) = plan;
          final remaining = remainingAfterError;
          remainingAfterError = null;
          final requestedTrackId = watchSelection?.trackId;
          final sources = requestedTrackId != null
              ? admitted
                  .where((source) => watchTrackIds[source] == requestedTrackId)
                  .toList()
              : cachedQuality != null && _qualityPreference != null
                  ? admitted
                      .where((source) =>
                          sourceQualities[source] == _qualityPreference)
                      .toList()
                  : remaining == null
                      ? admitted
                      : admitted
                          .whereType<UriAudioSource>()
                          .where((source) =>
                              remaining.contains(_audioFormatRoute(source)))
                          .toList();
          MusicAudioQuality? effective;
          String? watchTrackId;
          var actualWatchTracks = watchTracks;
          WatchManifestSource? admittedWatchManifest;
          String? manifestDefaultId;
          var manifestAudioOptionsKnown = false;
          AudioSource? mountedSource;
          PlayerException? otherRenditionFailure = remaining != null &&
                  firstError is PlayerException &&
                  firstError.mediaOriginBlocked
              ? firstError
              : null;
          var reusedPreparedSource = false;
          if (sources.isEmpty) {
            if (_selectedSourceIsMusic) {
              MusicPlaybackTrace.event(
                  blockedMediaOrigin
                      ? MusicPlaybackStage.admission
                      : MusicPlaybackStage.streams,
                  trace: player.musicTraceForCurrentSource,
                  candidate: musicCandidateOrdinal(video),
                  failure: blockedMediaOrigin
                      ? MusicPlaybackFault.blockedOrigin
                      : MusicPlaybackFault.noRendition);
            }
            if (watchSelection != null) return false;
            if (remaining != null) throw firstError!;
            if (video?.downloadPlaybackOnly == true) {
              throw const _AudioPlaybackStall();
            }
            if (blockedMediaOrigin) throw const _NoAdmittedAudioOrigin();
            if (watchPlayback &&
                watchManifestUnavailable &&
                refreshedWatchManifest) {
              throw PlayerException(
                  -1, 'No supported Watch audio rendition', null,
                  renditionUnplayable: true);
            }
            if (!_playbackOffline && video?.musicMetadata != null) {
              const error = NoPlayableMusicRendition();
              final attempted = instanceFallback ?? video;
              if (attempted?.hasIncompletePlaybackMetadata == true) {
                (missingMusic ??= MissingMusicPlaybackRecovery())
                    .hasUnconfirmedRoute = true;
              }
              if (attempted != null && playbackRoute != null) {
                remoteFailure = (
                  entry: attempted,
                  route: playbackRoute,
                  quality: streamingQuality,
                  error: error
                );
              }
              throw error;
            }
            throw StateError('No supported audio source');
          }
          for (var index = firstIndex; index < sources.length; index++) {
            var openingSource = false;
            try {
              final preparation = watchManifestPreparations[sources[index]];
              final source =
                  preparation == null ? sources[index] : await preparation();
              if (!active()) return false;
              // just_audio can carry its native Play intent into a new source.
              // Restore intent only after setup and the latest parent/focus
              // checks, including a Pause whose child command is still queued.
              final continuing = continueOverlap &&
                  prepared &&
                  index == firstIndex &&
                  current.playing &&
                  _wantsToPlay &&
                  player.shouldStartPlayback &&
                  !_focusInterrupted &&
                  !player.playbackInterrupted &&
                  _pendingSeek == null;
              final resumeInPlace = resumePausedOverlap &&
                  prepared &&
                  index == 0 &&
                  staged?.holdsAudiblePosition == true &&
                  !current.playing;
              resumePausedOverlap = false;
              continueOverlap = false;
              if (current.playing && !continuing) await current.pause();
              if (!active()) return false;
              await _setMusicGain(current, sources[index]);
              if (!active() || finishOutgoingSource()) return false;
              // Keep the outgoing source's level until it stops, then apply
              // the new level before a recycled decoder can play again.
              _transition.primaryIsMusic = _selectedSourceIsMusic;
              _transition.applyStartVolume();
              if (captureCurrentPosition) {
                startAt = selectingAfterEof && _wantsToPlay
                    ? Duration.zero
                    : current.position;
                captureCurrentPosition = false;
              }
              // The old stream can resume while its replacement is fetching
              // metadata. Read its paused playhead before replacing it.
              final outgoing = outgoingProgress;
              if ((outgoing != null || missingMusicSample) &&
                  _pendingSeek == null) {
                final finalSample = await current
                    .getNativePlaybackProgress()
                    .timeout(const Duration(milliseconds: 350),
                        onTimeout: () => null)
                    .catchError((Object _) => null);
                if (!active() || finishOutgoingSource()) return false;
                if (finalSample != null &&
                    _sourceLoadRevision == outgoingRevision &&
                    player.state.currentQueueId == queueId &&
                    finalSample.processingState != ProcessingState.idle &&
                    finalSample.processingState != ProcessingState.loading &&
                    (outgoing == null ||
                        finalSample.sourceRevision == outgoing.sourceRevision &&
                            finalSample.sampledAtMillis >
                                outgoing.sampledAtMillis) &&
                    !finalSample.position.isNegative &&
                    !finalSample.seekPending &&
                    !finalSample.hasError) {
                  if (finishOutgoingSource(
                      nativeCompleted: finalSample.processingState ==
                          ProcessingState.completed)) {
                    return false;
                  }
                  // After a missing first read, startAt is extrapolated. The
                  // paused native clock can legitimately be behind that guess.
                  if (outgoing == null ||
                      finalSample.position >= outgoing.position) {
                    startAt = finalSample.position;
                  }
                }
              }
              awaitingOutgoingSource = false;
              outgoingProgress = null;
              missingMusicSample = false;
              final previousRevision = _sourceLoadRevision++;
              resetPlaybackSamples();
              _pendingMusicReliability = null;
              _stopStallWatch(forgetProgress: true);
              _watchdogProgressRequest = null;
              if (preserveCrossfade) {
                _transition.primarySourceReloaded(previousRevision);
              }
              _setupPlaybackError = null;
              final recoveringStalledSong =
                  establishedMusicStall && _pendingSeek == null;
              final start = sourceCanSeek ? _pendingSeek ?? startAt : null;
              checkFallbackRoute();
              player.beginDecoderPlaybackSource();
              final shared = _crossProfileRoute(playbackRoute);
              _crossProfileSource =
                  shared == null ? null : (route: shared, startAt: start);
              if (prepared && index == firstIndex) {
                final target = start ?? Duration.zero;
                if (sourceCanSeek &&
                    !continuing &&
                    !(resumeInPlace && _pendingSeek == null) &&
                    current.position != target) {
                  await current.seek(target);
                }
              } else {
                if (loadingDeferred) {
                  loadingDeferred = false;
                  player.setEvent(const MediaEvent(state: MediaState.loading));
                }
                openingSource = true;
                staged?.checkOpening(sources, index);
                await _openAudioSource(current, source,
                    entry: entry,
                    position: start,
                    budget: player.musicStartupBudgetFor(entry),
                    route: playbackRoute,
                    nextOpening: selectionRoute == null
                        ? _nextOpening(sources, index, audioOnlySources)
                        : null,
                    foreground: true,
                    recoveringStalledSong: recoveringStalledSong,
                    isCurrent: active);
                openingSource = false;
              }
              if (!active()) return false;
              reusedPreparedSource = prepared && index == firstIndex;
              mountedSource = reusedPreparedSource
                  ? warmPlan!.sources[preparedIndex]
                  : source;
              _usingDownloadedSource =
                  sources[index] is ProgressiveAudioSource &&
                      (sources[index] as ProgressiveAudioSource)
                          .playbackCache?['download'] is Map;
              effective = sourceQualities[sources[index]];
              watchTrackId = watchTrackIds[sources[index]];
              if (watch != null &&
                  mountedSource is DashAudioSource &&
                  mountedSource.inlineDashManifest != null) {
                final options = await watchManifestAudioOptions(
                    mountedSource.inlineDashManifest!);
                if (!active()) return false;
                if (options.isNotEmpty) {
                  final nativeId =
                      await current.getSelectedAudioAdaptationSetId();
                  if (!active()) return false;
                  final preferredSet =
                      mountedSource.preferredAudioAdaptationSetId;
                  if (nativeId != null &&
                      preferredSet != null &&
                      nativeId != preferredSet) {
                    throw PlayerException(
                        -1, 'Requested audio adaptation set not selected', null,
                        renditionUnplayable: true);
                  }
                  final setId = nativeId ?? preferredSet;
                  final actual = options
                      .where((option) =>
                          setId != null &&
                          option.track.adaptationSetId == setId)
                      .singleOrNull;
                  if (requestedTrackId != null &&
                      actual != null &&
                      actual.choice.id != requestedTrackId &&
                      watchTrackId != requestedTrackId) {
                    throw PlayerException(
                        -1, 'Requested audio rendition not selected', null,
                        renditionUnplayable: true);
                  }
                  actualWatchTracks =
                      options.map((option) => option.choice).toList();
                  manifestAudioOptionsKnown = true;
                  manifestDefaultId =
                      defaultWatchManifestAudio(options)?.choice.id;
                  watchTrackId = actual?.choice.id;
                  admittedWatchManifest = (
                    url: mountedSource.sourceUrl,
                    dash: true,
                    inlineDashManifest: mountedSource.inlineDashManifest,
                    generated: false,
                    language: actual?.track.language,
                    label: actual?.track.label,
                    trackId: watchTrackId,
                  );
                }
              }
              _remainingFormats = sources
                  .skip(index + 1)
                  .whereType<UriAudioSource>()
                  .map(_audioFormatRoute)
                  .toSet();
              _remainingFormatRoute = playbackRoute;
              _playabilityQuality = measureOutcome() &&
                      cachedQuality == null &&
                      _qualityPreference == null
                  ? streamingQuality
                  : null;
              if (recoveringStalledSong && _remoteAudioSource(mountedSource)) {
                _stallRecoverySourceRevision = _sourceLoadRevision;
              }
              break;
            } catch (error) {
              if (!active()) return false;
              final networkRecovery = await recoverNetworkFailure(
                  error, instanceFallback ?? video,
                  remote: _remoteAudioSource(sources[index]));
              if (!active() ||
                  networkRecovery == PlaybackNetworkRecovery.stale ||
                  networkRecovery == PlaybackNetworkRecovery.inProgress ||
                  networkRecovery == PlaybackNetworkRecovery.offline) {
                return false;
              }
              if (networkRecovery == PlaybackNetworkRecovery.retry) {
                throw const _FreshNetworkAudioSource();
              }
              if (watchPlayback &&
                  _watchManifestSource(sources[index]) &&
                  _refreshableWatchManifestFailure(error)) {
                watchManifestUnavailable = true;
              }
              if (openingSource && _selectedSourceIsMusic) {
                final attempted = instanceFallback ?? video;
                remoteFailure = attempted != null &&
                        playbackRoute != null &&
                        _remoteAudioSource(sources[index])
                    ? (
                        entry: attempted,
                        route: playbackRoute,
                        quality: streamingQuality,
                        error: error
                      )
                    : null;
                MusicPlaybackTrace.event(MusicPlaybackStage.decoder,
                    trace: player.musicTraceForCurrentSource,
                    candidate: musicCandidateOrdinal(video),
                    error: error,
                    route: musicPlaybackRoute(playbackRoute),
                    cache: _musicSourceCache(sources[index], standby: false));
              }
              if (measureOutcome() &&
                  openingSource &&
                  index == sources.length - 1 &&
                  _remoteAudioSource(sources[index]) &&
                  error is! _StalledMusicReopen &&
                  _transientAudioOpenFailure(error)) {
                playbackRoute?.recordDecoderOutcome(database, success: false);
              }
              if (error is _StalledOpening) {
                if (error.refresh) rethrow;
                originFallbackRoute = playbackRoute;
                otherRenditionFailure = error;
                index = error.next - 1;
                continue;
              }
              if (sources[index] is ProgressiveAudioSource &&
                  (sources[index] as ProgressiveAudioSource)
                      .playbackCache?['download'] is Map) {
                _downloadReuseFailed = true;
                failureFromDownload = true;
              } else {
                failureFromDownload = false;
              }
              // An unavailable audio track need not make the whole backend
              // unusable. Try its remaining admitted formats first. Access
              // refusals and other terminal errors stop this attempt.
              final unplayableMusicRendition = openingSource &&
                  _selectedSourceIsMusic &&
                  error is PlayerException &&
                  (error.renditionUnplayable ||
                      (error.uploadUnavailable ||
                              isTemporaryMusicMediaFailure(error)) &&
                          _remoteAudioSource(sources[index]));
              if ((unplayableMusicRendition || error is _StalledMusicReopen) &&
                  index == sources.length - 1 &&
                  otherRenditionFailure != null) {
                // Preserve the earlier route or access error when another
                // rendition is dead or never produces enough audio.
                throw otherRenditionFailure;
              }
              final unplayableWatchRendition = watch != null &&
                  error is PlayerException &&
                  !error.nadekoMediaRefused &&
                  !error.mediaAccessRefused &&
                  (error.renditionUnplayable || error.uploadUnavailable);
              if (index == sources.length - 1 ||
                  error is! PlayerException ||
                  error.hasInstanceCooldown ||
                  (!error.backendRetryable &&
                      !error.mediaOriginBlocked &&
                      !unplayableMusicRendition &&
                      !unplayableWatchRendition)) {
                rethrow;
              }
              if (!unplayableMusicRendition &&
                  error is! _StalledMusicReopen &&
                  _remoteAudioSource(sources[index])) {
                otherRenditionFailure = error;
              }
              if (error.mediaOriginBlocked || unplayableMusicRendition) {
                originFallbackRoute = playbackRoute;
              }
            }
          }
          if (!active()) return false;
          // A speed or pause selection made during recovery wins over the
          // values that were active when the request began.
          // A new Android player already received both settings during
          // activation. Avoid two serial platform calls between native
          // ready and Play, while still applying changes made during load.
          final tuningInitialized = reusedPreparedSource ||
              (_sourceLoadRevision == 1 &&
                  _selectedSourceIsMusic &&
                  !kIsWeb &&
                  defaultTargetPlatform == TargetPlatform.android);
          if (!tuningInitialized || current.speed != _playbackSpeed) {
            await current.setSpeed(_playbackSpeed);
          }
          if (!active()) return false;
          if (!kIsWeb &&
              (defaultTargetPlatform == TargetPlatform.android ||
                  defaultTargetPlatform == TargetPlatform.linux)) {
            final pitch = pitchFactorForSemitones(_playbackPitchSemitones);
            if (!tuningInitialized || current.pitch != pitch) {
              await current.setPitch(pitch);
            }
          }
          if (!active()) return false;
          _silenceSource = (
            revision: _sourceLoadRevision,
            music: switch (entry) {
              Video() => entry.musicMetadata != null && entry.liveNow != true,
              DownloadedVideo() => entry.musicMetadata != null,
              _ => false,
            },
          );
          await _syncSkipSilence(current);
          if (!active()) return false;
          final transition = settings.state.songTransitionMode;
          final preferOffload = settings.state.musicAudioOffload ==
                  MusicAudioOffload.whenSupported &&
              _selectedSourceIsMusic &&
              transition != SongTransitionMode.fade &&
              transition != SongTransitionMode.crossfade &&
              _transition.manualFade == null &&
              !_silenceSkippingOrUpdating &&
              !player.musicSound.enabled;
          if (preferOffload && !current.androidMusicStartup) {
            await current.preferAndroidMusicOffload();
            if (!active()) return false;
          }
          // Seeking the old source while metadata or native setup is pending
          // would be overwritten by the replacement's initial position. Apply
          // the latest request after all asynchronous setup has finished.
          final editedPin = editedDownloadSourcePin(mountedSource);
          final selectedPin = editedPin ?? fingerprint;
          Future<void> applyPendingSeeks() async {
            while (_pendingSeek != null) {
              final position = _pendingSeek!;
              _pendingSeek = null;
              startAt = position;
              if (_crossProfileSource case final shared?) {
                _crossProfileSource = (route: shared.route, startAt: position);
              }
              if (sourceCanSeek && current.position != position) {
                await current.seek(position);
              }
              if (!active()) return;
            }
          }

          // A seek can arrive while Android is verifying the file descriptor.
          // Recheck the same file after applying any intervening seek.
          do {
            if (_pendingSeek != null) {
              await applyPendingSeeks();
              if (!active()) return false;
            }
            if (isAutomaticMusicFile(video)) {
              final confirmed = await resolveAudioPlaybackSources(
                  video: video,
                  offlineVideo: null,
                  sessionId: sessionId,
                  isCurrent: active,
                  verifyPinnedCompletion: false);
              if (!active() || !identical(database, db)) return false;
              if (confirmed == null ||
                  !samePreparedAudioSource(plan, confirmed)) {
                throw UnavailableLocalMusicSource('Music file changed');
              }
            }
            if (entry != null && selectedPin != null) {
              final lookup =
                  editedPin == null ? readyMusicDownload : readyAudioDownload;
              final saved =
                  lookup(database, entry.videoId, fingerprint: selectedPin);
              if (!identical(database, db)) return false;
              if (saved == null) {
                throw UnavailableLocalMusicSource(
                    'Saved Music download changed');
              }
              if (pinnedMusicDownloadFileProof(selectedPin) case final proof?) {
                // Native setup may outlast a delete, replacement, or grant.
                final available = await DownloadStorage().audioFileProof(saved);
                if (!active()) return false;
                if (!identical(database, db)) return false;
                if (available == null) {
                  throw StateError(
                      'Saved Music file is unavailable or was replaced');
                }
                if (available != proof ||
                    lookup(database, entry.videoId, fingerprint: selectedPin) ==
                        null) {
                  throw UnavailableLocalMusicSource(
                      'Saved Music file is unavailable or was replaced');
                }
              }
            }
          } while (_pendingSeek != null);
          // Account or companion consent can change while the replacement is
          // buffering. Verify its owning route again before permitting play.
          checkFallbackRoute();
          if (instanceFallback case final replacement?) {
            if (!player.commitPlaybackInstanceFallback(video!, replacement)) {
              throw StateError('Playback connection changed');
            }
            video = replacement;
            instanceFallback = null;
            emit(state.copyWith(
                video: replacement,
                audioLength:
                    Duration(seconds: replacement.lengthSeconds ?? 0)));
          }
          if (measureOutcome() &&
              active() &&
              current.processingState == ProcessingState.ready) {
            if (_selectedSourceIsMusic) {
              MusicPlaybackTrace.event(MusicPlaybackStage.ready,
                  trace: player.musicTraceForCurrentSource,
                  candidate: musicCandidateOrdinal(video),
                  route: musicPlaybackRoute(playbackRoute),
                  cache: _musicSourceCache(mountedSource,
                      standby: reusedPreparedSource));
            }
            if (playbackRoute != null && _remoteAudioSource(mountedSource)) {
              if (_selectedSourceIsMusic) {
                _pendingMusicReliability = (
                  revision: _sourceLoadRevision,
                  confirm: () => playbackRoute.recordDecoderOutcome(database,
                      success: true)
                );
              } else {
                playbackRoute.recordDecoderOutcome(database, success: true);
              }
            }
          }
          // On a cold Android music open, get Play across the platform
          // channel before rebuilding MediaSession controls and the UI.
          // Keep the admission gate through focus so a queued Ready/paused
          // event, seek, or decoder error cannot race the Play request.
          bool? openingPlay;
          if (_setupPlaybackError == null &&
              _sourceLoadRevision == 1 &&
              _selectedSourceIsMusic &&
              !kIsWeb &&
              defaultTargetPlatform == TargetPlatform.android &&
              _remoteAudioSource(mountedSource) &&
              (!reusedPreparedSource || browse != null) &&
              manual == null &&
              selectionRoute == null &&
              watchSelection == null &&
              firstError == null &&
              current.processingState == ProcessingState.ready &&
              !current.playing &&
              _wantsToPlay &&
              player.shouldStartPlayback &&
              !_focusInterrupted) {
            final revision = _sourceLoadRevision;
            bool sameOpening() =>
                active() &&
                !_terminalErrorSent &&
                revision == _sourceLoadRevision &&
                identical(db, database) &&
                player.state.currentQueueId == queueId;
            if (_ownsParentPlayback) player.completeSleepFadePause?.call();
            int intent;
            do {
              if (_pendingSeek != null) {
                await applyPendingSeeks();
                if (!sameOpening()) return false;
                if (openingPlay == true) break;
              }
              intent = player.transportIntentRevision;
              openingPlay = await current.playReady(
                  preferAndroidMusicOffload: preferOffload,
                  canPlay: () =>
                      sameOpening() &&
                      intent == player.transportIntentRevision &&
                      _pendingSeek == null &&
                      _setupPlaybackError == null &&
                      _wantsToPlay &&
                      player.shouldStartPlayback &&
                      !_focusInterrupted &&
                      current.processingState != ProcessingState.completed &&
                      (playbackRoute == null ||
                          audioPlaybackRouteIsCurrent(playbackRoute)),
                  onError: (error) {
                    if (sameOpening()) onPlaybackError(error);
                  });
              if (!sameOpening()) return false;
            } while (_setupPlaybackError == null &&
                (_pendingSeek != null ||
                    (!openingPlay &&
                        intent != player.transportIntentRevision &&
                        player.shouldStartPlayback &&
                        _wantsToPlay)));
          }
          if (preferOffload &&
              current.androidMusicStartup &&
              openingPlay != true) {
            await current.preferAndroidMusicOffload();
            if (!active()) return false;
            // A paused opening can receive a seek while Android applies
            // offload. Publish the playhead only after that seek settles.
            while (_pendingSeek != null) {
              await applyPendingSeeks();
              if (!active()) return false;
            }
          }
          // Focus can take long enough for another seek to arrive. Publish
          // the admitted position before the rate and Play notifications so
          // MediaSession extrapolates from the latest playhead.
          if (openingPlay == null || _setupPlaybackError == null) {
            final position = current.position;
            emit(state.copyWith(audioPosition: position));
            if (provider != null && queueId != null) {
              player.reportProviderSeekability(
                  queueId, parentGeneration, provider.uri,
                  canSeek: sourceCanSeek);
            }
            player.setEvent(MediaEvent<Duration>(
                state: MediaState.ready,
                type: MediaEventType.progress,
                value: position));
            super.setSpeed(_playbackSpeed);
            _reportPitch(_playbackPitchSemitones);
          }
          _loadingGeneration = null;
          _sourceAdmitted = true;
          if (_setupPlaybackError case final error?) {
            _setupPlaybackError = null;
            if (requireResumeFile ||
                watchSelection != null ||
                cachedQuality != null) {
              throw error;
            }
            final revision = _sourceLoadRevision;
            scheduleMicrotask(() {
              if (active() && revision == _sourceLoadRevision) {
                onPlaybackError(error);
              }
            });
            return false;
          }
          if (openingPlay == true &&
              _wantsToPlay &&
              player.shouldStartPlayback &&
              !_focusInterrupted) {
            _reportPlayDispatched();
          }
          player.setMusicOpeningPlaybackReady(
              current.processingState == ProcessingState.ready);
          if (manual != null &&
              reusedPreparedSource &&
              entry != null &&
              _transition._checkNativeProgress &&
              _transition.manualFade?.promoted == true &&
              identical(_transition.manualFade?.incoming, current) &&
              current.playing &&
              current.processingState == ProcessingState.ready) {
            // The handoff has already observed this exact native source
            // advancing. A rapid next tap may precede the main watchdog tick.
            player.confirmMusicStartup(entry,
                generation: parentGeneration,
                remote: _remoteAudioSource(mountedSource),
                route: _playabilityQuality == null ? null : playbackRoute,
                quality: _playabilityQuality);
          }
          if (video != null &&
              video.playbackSourceId is MusicAlternateUpload &&
              current.processingState == ProcessingState.ready) {
            player.reportMusicUploadReady(video);
          }
          _reportMusicSourceDuration(current.duration);
          _abRepeat.syncAvailability();
          if (queueId != null &&
              (video?.musicMetadata ?? offlineVideo?.musicMetadata) != null &&
              active()) {
            final download = mountedSource is ProgressiveAudioSource
                ? (mountedSource.playbackCache?['download'])
                : null;
            player.setAndroidMusicResumeSource(
                occurrence: queueId,
                video: video,
                offlineVideo: offlineVideo,
                usingSavedDownload: _usingDownloadedSource,
                editedDownloadPin: editedPin,
                savedDownloadSha256:
                    download is Map ? download['sha256'] as String? : null);
          }
          _watchAudioTracks = List.unmodifiable(actualWatchTracks);
          _selectedWatchAudioTrackId = watchTrackId;
          _manifestDefaultWatchAudioId = manifestDefaultId;
          _manifestAudioOptionsKnown = manifestAudioOptionsKnown;
          _watchAudioRoute = watch == null ? null : playbackRoute;
          if (menuRoute != null && video != null) {
            if (_qualityPreference != effective) _qualityPreference = null;
            _publishMusicQuality(
                video, menuRoute, qualities, effective, streamingQuality,
                cachedQuality: cachedQuality);
          } else if (video?.playbackSourceId is ReusedMusicAudio &&
              playbackRoute != null &&
              selectionRoute == null) {
            _enableCachedMusicQuality(video!, playbackRoute);
          }
          final interrupted = _focusInterrupted || player.playbackInterrupted;
          final endedOnAdmission =
              current.processingState == ProcessingState.completed;
          if (endedOnAdmission) {
            // An initial or deferred seek can open directly at EOF. Rewinding
            // is reserved for a later Play command, not source admission.
            _resumeAfterFocus = false;
            _deferredFocusResume = false;
            if (selectingAfterEof && !_wantsToPlay) {
              // The preceding rendition already reported this occurrence's EOF.
              _completedSourceRevision = _sourceLoadRevision;
            }
          } else if (interrupted) {
            // Preserve temporary-focus intent while preventing source setup
            // from starting audio before the interruption has ended.
            _deferredFocusResume = _wantsToPlay;
            if (current.playing) await current.pause();
            if (!active()) return false;
            player.setEvent(const MediaEvent(
                state: MediaState.playing, type: MediaEventType.pause));
          } else if (!_wantsToPlay ||
              !player.shouldStartPlayback ||
              (openingPlay == false && !current.playing)) {
            pause();
          } else if (openingPlay == null) {
            play();
          }
          emit(state.copyWith(loading: false, error: null));
          if (!_playbackOffline && video != null && active()) {
            if (watch != null) {
              player.rememberWatchAudioTrack(video, watchTrackId);
              if (admittedWatchManifest != null) {
                player.rememberListenManifestAudio(
                    video, admittedWatchManifest);
              }
            }
            if (!endedOnAdmission) {
              final playing =
                  _wantsToPlay && player.shouldStartPlayback && !interrupted;
              player.reportPlaybackRecoveryReady(video, playing: playing);
              player.reportBackendPlaybackReady(
                  video.videoId, video.backendPlayback,
                  playing: playing);
            }
          }
          final sourceRevision = _sourceLoadRevision;
          if (queueId != null &&
              provider == null &&
              (video?.musicMetadata ?? offlineVideo?.musicMetadata) != null &&
              mountedSource is UriAudioSource) {
            unawaited(_reportFileAdvisory(current, mountedSource,
                queueId: queueId,
                generation: parentGeneration,
                isCurrent: () =>
                    active() &&
                    !_terminalErrorSent &&
                    modeGeneration == player.playbackPositionGeneration &&
                    sourceRevision == _sourceLoadRevision));
          }
          if (active()) {
            if (selectionRoute == null) super.playVideo(offline);
            if (endedOnAdmission) {
              onStateStreamChange(
                  PlayerState(current.playing, ProcessingState.completed));
            }
          }
          return true;
        } catch (error) {
          if (!active()) return false;
          if (error is _FreshNetworkAudioSource) {
            failure = null;
            continue;
          }
          if (error is PlaybackNetworkRecoveryInProgress ||
              error is PlaybackNetworkOffline) {
            rethrow;
          }
          if (watchSelection != null || cachedQuality != null) {
            // The original track can play throughout source resolution. Restore
            // the position where it stopped, including a newer deferred seek.
            _pendingSeek ??= startAt;
            return false;
          }
          // Keep the attempted route even if recovery subsequently exhausts
          // the remaining backups without committing a replacement.
          failedBackup = instanceFallback;
          refusedOpening = identical(remoteFailure?.error, error) &&
              _canSwitchAfterMediaRefusal(instanceFallback ?? video, error);
          if (instanceFallback != null &&
              !refusedOpening &&
              !canTryBackupForMissingRendition(instanceFallback, error) &&
              (instanceFallback.playbackConnection?.activityRoute?.hasBackups !=
                      true ||
                  !_transientAudioOpenFailure(error))) {
            rethrow;
          }
          failure = error;
        }
      }
    } catch (error) {
      if (active()) {
        if (error is PlaybackNetworkRecoveryInProgress) return false;
        if (finishOutgoingSource()) return false;
        if (error is PlaybackNetworkOffline) {
          _failPlayback(error,
              position: _pendingSeek ?? startAt ?? current.position,
              musicUploadFailure: PlaybackFailureReason.networkOffline);
          return false;
        }
        PlaybackFailureReason? musicFailure;
        final source = video;
        final temporaryMediaFailure = isTemporaryMusicMediaFailure(error);
        final exhaustedSong = entry != null &&
            (!temporaryMediaFailure ||
                (remoteFailure != null &&
                    identical(remoteFailure.error, error) &&
                    !_playabilitySeekPending &&
                    _wantsToPlay &&
                    !_focusInterrupted &&
                    transportIntent == player.transportIntentRevision)) &&
            _selectedSourceIsMusic &&
            selectionRoute == null &&
            watchSelection == null &&
            !missingRenditionRecoveryUnavailable &&
            missingMusic?.hasUnconfirmedRoute != true &&
            (_playbackOffline && error is UnavailableLocalMusicSource ||
                classifyMusicAlternateFailure(error) ==
                    MusicAlternateUploadStatus.exhausted);
        final canFindAlternate = exhaustedSong &&
            source != null &&
            source.musicMetadata != null &&
            (source.playbackSourceId is! MusicAlternateUpload ||
                (source.playbackSourceId as MusicAlternateUpload)
                    .hasRemainingCandidates) &&
            !_playbackOffline &&
            !failureFromDownload &&
            !source.downloadPlaybackOnly &&
            (instanceFallback == null ||
                (triedBackupForMissingPrimaryRendition &&
                    isMissingMusicPlaybackSource(error))) &&
            (!allowStreamRefresh ||
                (player.intendsPlayback && !player.playbackInterrupted));
        final terminal = remoteFailure;
        void recordTerminalEvidence() {
          if (measureOutcome() &&
              _selectedSourceIsMusic &&
              !_playbackOffline &&
              !failureFromDownload &&
              !_playabilitySeekPending &&
              _qualityPreference == null &&
              missingMusic?.hasUnconfirmedRoute != true &&
              !missingRenditionRecoveryUnavailable &&
              _wantsToPlay &&
              !_focusInterrupted &&
              transportIntent == player.transportIntentRevision &&
              _pendingSeek == null &&
              source != null &&
              terminal != null &&
              identical(terminal.error, error)) {
            player.reportTerminalMusicAudioFailure(
                source, terminal.route, error,
                generation: parentGeneration,
                quality: terminal.quality,
                attempted: terminal.entry);
          }
        }

        if (temporaryMediaFailure) recordTerminalEvidence();
        if (canFindAlternate && !player.skipAlternateMusicUpload) {
          if (await player.recoverMusicUpload(source, error,
                  isCurrent: active, position: _pendingSeek ?? startAt) ||
              !active()) {
            return false;
          }
          musicFailure = player.musicUploadFailureReason;
        } else if (exhaustedSong && !_playbackOffline) {
          musicFailure = PlaybackFailureReason.uploadUnavailable;
        }
        // A manual choice can remain available after the queue advances.
        // A refusal, instance failure or cooldown still stops recovery.
        final skipUnavailable = exhaustedSong &&
            (musicFailure == null ||
                musicFailure == PlaybackFailureReason.chooseMusicUpload ||
                musicFailure == PlaybackFailureReason.uploadUnavailable);
        final stalledSource = failedBackup ?? source;
        final stallRoute =
            stalledSource?.playbackConnection ?? stalledSource?.backendPlayback;
        final exhaustedStall = establishedMusicStall &&
            !reconnectDisabled &&
            _pendingSeek == null &&
            settings.state.musicAutoReconnect &&
            stallRoute != null &&
            audioPlaybackRouteIsCurrent(stallRoute) &&
            service.recordingRetryCooldown(stallRoute.server) == null &&
            (skipUnavailable ||
                error is _StalledMusicReopen ||
                stalledAfterRecovery && identical(error, firstError));
        final skipOccurrence =
            establishedMusicStall ? exhaustedStall : skipUnavailable;
        if (!temporaryMediaFailure &&
            (!canFindAlternate ||
                musicFailure == PlaybackFailureReason.uploadUnavailable)) {
          recordTerminalEvidence();
        }
        _failPlayback(error,
            failedBackup: failedBackup,
            position: reconnectDisabled || establishedMusicStall
                ? _pendingSeek ?? startAt
                : null,
            musicUploadFailure: musicFailure,
            afterStall: exhaustedStall,
            unavailableOccurrence:
                skipOccurrence && entry != null ? playbackQueueId(entry) : null,
            temporaryStreamFailure: !failureFromDownload &&
                (isBackendRetryable(error) ||
                    error is NoPlayableMusicRendition &&
                        missingMusic?.hasUnconfirmedRoute == true ||
                    eligibleBackupFailure &&
                        (error is _AudioPlaybackStall ||
                            _transientAudioOpenFailure(error))));
      }
    } finally {
      if (_loadingGeneration == generation) _loadingGeneration = null;
      if (browseAudio != null) _retire(browseAudio.revoke());
    }
    return false;
  }

  @override
  Future<void> playVideo(bool offline, {Duration? startAt}) async {
    if (isClosed || !player.state.isAudio) return;
    if (state.video == null && state.offlineVideo == null) return;
    _abRepeat.detach();
    final generation = ++_playbackGeneration;
    _clearMusicQuality();
    _clearWatchAudioTracks();
    _qualityPreference = null;
    bindPlaybackGeneration();
    final currentVideo = state.video;
    if (!offline &&
        currentVideo != null &&
        player.state.currentQueueId == playbackQueueId(currentVideo)) {
      // Mounting a restored or directly selected occurrence also establishes
      // its route baseline. begin is idempotent for the parent-owned occurrence.
      player.decoderPlaybackNetworkHandoff
          .begin(player.decoderNetworkPlaybackOccurrence);
    }
    _loadingGeneration = generation;
    _backendMetadataGeneration = null;
    _pendingSeek = null;
    _musicDecoderSeek = null;
    _sourceAdmitted = false;
    _remainingFormats = {};
    _remainingFormatRoute = null;
    _playabilityQuality = null;
    _playabilitySeekPending = false;
    _downloadReuseFailed = false;
    _usingDownloadedSource = false;
    if (_preparingDecoder case final preparation?) {
      if (generation == 1) {
        // Finish the empty decoder that was already initializing for this tap.
        // Defer source setup until init completes to preserve activation order.
        final prepared = await preparation;
        if (!identical(_preparingDecoder, preparation)) return;
        _preparingDecoder = null;
        if (isClosed ||
            generation != _playbackGeneration ||
            !_ownsParentPlayback ||
            !player.state.isAudio) {
          if (prepared != null) _retire(prepared.dispose());
          return;
        }
        if (prepared != null) _bindDecoder(prepared);
      } else {
        _discardPreparingDecoder();
      }
    }
    // Focus can change while the parent is resolving the next song and the
    // previous decoder no longer owns its events. Take the current intent
    // and interruption into this source, then gate its native play on gain.
    _wantsToPlay = player.intendsPlayback;
    _focusInterrupted = player.playbackInterrupted;
    _focusGeneration = _focusInterrupted ? generation : null;
    _resumeAfterFocus = _focusInterrupted && _wantsToPlay;
    _deferredFocusResume = false;
    _stopStallWatch(forgetProgress: true);
    _playbackOffline = offline || _requiresLocalSource(state.video);
    _terminalErrorSent = false;
    final entry = (offline ? state.offlineVideo : state.video)!;
    final videoId = entry.videoId;
    final tuning = player.playbackTuningFor(entry);
    _playbackPitchSemitones = tuning.pitch;
    _playbackSpeed = tuning.speed;
    final id = playbackQueueId(entry);
    if (_gapless.adopt(entry, startAt)) {
      final decoder = audioPlayer!;
      resetPlaybackSamples();
      emit(state.copyWith(
          audioLength: decoder.duration ?? Duration.zero,
          audioPosition: decoder.position,
          loading: false,
          error: null));
      onDurationChanged(decoder.duration);
      onBufferChanged(decoder.bufferedPosition);
      player.setEvent(MediaEvent<Duration>(
          state: MediaState.playing,
          type: MediaEventType.progress,
          value: decoder.position));
      super.playVideo(offline);
      onStateStreamChange(
          PlayerState(decoder.playing, decoder.processingState));
      return;
    }
    _gapless.invalidate();
    final provider = providerMusicTrackForPlayback(videoId);
    if (provider != null) {
      player.reportProviderSeekability(
          id, parentPlaybackGeneration, provider.uri,
          canSeek: false);
    }
    final candidate = _standbys[id];
    final reservation = _manual;
    final selection = player.isCommittingMusicSelection &&
            reservation != null &&
            reservation.admittedPlan != null &&
            reservation.inScope &&
            reservation.startupRouteIsCurrent &&
            reservation.startAt == (startAt ?? Duration.zero) &&
            reservation.slot.matches(entry)
        ? reservation
        : null;
    final browse = !offline &&
            selection == null &&
            entry is Video &&
            (startAt ??
                    _resumePosition(videoId, entry.lengthSeconds ?? 0) ??
                    Duration.zero) ==
                Duration.zero
        ? player.takeBrowseMusicAudio(entry)
        : null;
    final standby = selection?.slot ??
        (browse == null
            ? null
            : _StandbyAudio.browse(entry as Video, browse)) ??
        (candidate != null &&
                !candidate.failed &&
                player.admitsMusicStandby(entry) &&
                candidate.matches(entry)
            ? _standbys.remove(id)
            : null);
    if (selection != null) {
      _manual = null;
      _downloadReuseFailed = selection.skipDownload;
    }
    // A native-ready successor can carry its buffer through the automatic
    // handoff. Show loading if fresh source admission requires opening it again.
    final loadingDeferred = standby != null &&
        player.isAutomaticMusicHandoffTo(id) &&
        standby.decoder.processingState == ProcessingState.ready &&
        standby.decoder.playbackEvent.errorCode == null;
    player.setMusicOpeningPlaybackReady(false);
    final manualFade = _transition.promoteManual(selection);
    final handoff = manualFade
        ? Future<({bool continuing, Duration? resumeAt})>.value(
            (continuing: true, resumeAt: null))
        : _transition.switchTo(entry, standby);
    final outgoingBrowse = _promoted?.browse;
    _promoted = standby;
    if (outgoingBrowse != null && !identical(outgoingBrowse, standby?.browse)) {
      _retire(outgoingBrowse.revoke());
    }
    if (standby != null) {
      final old = audioPlayer;
      final subscriptions = List.of(_playerSubscriptions);
      _playerSubscriptions.clear();
      _transition.primaryIsMusic = _selectedSourceIsMusic;
      final volume = _transition.startVolume;
      _bindDecoder(standby.decoder);
      if (entry is Video) {
        final route = _crossProfileRoute(
            entry.playbackConnection ?? entry.backendPlayback);
        if (route != null) {
          _crossProfileSource = (route: route, startAt: startAt);
        }
      }
      for (final subscription in subscriptions) {
        _retire(subscription.cancel());
      }
      // Pause the old audio before the prepared decoder can start. Keep the
      // user's volume settings and rebind the equalizer through the usual path.
      try {
        await Future.wait([
          if (old != null && !manualFade)
            _pauseAndRetire(old, skipCompletedPause: loadingDeferred),
          if (standby.decoder.volume != volume)
            standby.decoder.setVolume(volume),
        ]);
      } catch (error) {
        if (!isClosed && generation == _playbackGeneration) {
          _failPlayback(error);
        }
        return;
      }
      if (isClosed || generation != _playbackGeneration) return;
    } else {
      // The optional PCM processor belongs only to Music decoders.
      if (audioPlayer case final old?
          when old.androidMusicGainEnabled != _supportsMusicGain(entry) ||
              _crossProfileSource != null) {
        final subscriptions = List.of(_playerSubscriptions);
        _playerSubscriptions.clear();
        audioPlayer = null;
        _crossProfileSource = null;
        for (final subscription in subscriptions) {
          _retire(subscription.cancel());
        }
        await Future.wait([
          _pauseAndRetire(old),
          player.musicSound.detach(old),
        ]);
        if (isClosed || generation != _playbackGeneration) return;
      }
      initPlayer();
    }
    final current = audioPlayer;
    if (current == null) {
      _loadingGeneration = null;
      return;
    }
    if (_selectedSourceIsMusic) {
      player.musicSound.attach(current, profileId: db.profileId);
    } else {
      await player.musicSound.detach(current);
      if (isClosed ||
          generation != _playbackGeneration ||
          !_ownsParentPlayback ||
          !identical(audioPlayer, current)) {
        if (_loadingGeneration == generation) _loadingGeneration = null;
        return;
      }
    }
    final audioLength =
        localMusicCueDuration(localMusicTrackForPlayback(videoId)) ??
            Duration(
                seconds: offline
                    ? state.offlineVideo!.lengthSeconds
                    : (state.video!.lengthSeconds ?? 0));
    emit(state.copyWith(
        audioPosition: Duration.zero,
        audioLength: audioLength,
        loading: true,
        error: null));
    if (!loadingDeferred) {
      player.setEvent(const MediaEvent(state: MediaState.loading));
    }
    final overlap = await handoff;
    if (isClosed || generation != _playbackGeneration) return;
    // The parent may have selected an explicit intro skip even at automatic EOF.
    final ordinaryStart = startAt == null || startAt == Duration.zero;
    if (ordinaryStart && overlap.resumeAt != null) {
      startAt = overlap.resumeAt;
    }
    if (!player.state.hasEditedDownloadTimeline) {
      startAt ??= _resumePosition(videoId, audioLength.inSeconds);
    }
    startAt = selection?.audibleCutoff ?? startAt;
    Future<bool> load() => _loadAudioSource(current, generation,
        offline: offline,
        startAt: startAt,
        standby: standby,
        selection: selection,
        loadingDeferred: loadingDeferred,
        continueOverlap: (manualFade || ordinaryStart) && overlap.continuing,
        resumePausedOverlap: ordinaryStart && overlap.resumeAt != null);
    await player.duringMusicStartup(entry, load);
  }

  @override
  double getAspectRatio() {
    return 16 / 9;
  }

  @override
  void switchToOfflineVideo(DownloadedVideo v) {
    emit(state.copyWith(video: null, offlineVideo: v));
    playVideo(true, startAt: player.state.startAt);
  }

  @override
  void switchVideo(Video video, {Duration? startAt}) async {
    emit(state.copyWith(video: video, offlineVideo: null));
    playVideo(false, startAt: startAt);
  }

  @override
  void togglePlaying() {
    var state = this.state.copyWith();
    _wantsToPlay ? pause() : play();
    emit(state);
  }

  void onScrubbed(double value) {
    if (!_canSeekAudio) return;
    player.invalidateSponsorReplay();
    Duration seekTo = Duration(milliseconds: value.toInt());
    seek(seekTo);
    emit(state.copyWith(audioPosition: seekTo));
  }

  void onScrubDrag(double value) {
    if (!_canSeekAudio) return;
    Duration seekTo = Duration(milliseconds: value.toInt());
    emit(state.copyWith(audioPosition: seekTo));
  }

  @override
  void toggleControls(bool visible) {
    emit(state.copyWith(disableControls: !visible));
  }

  @override
  bool isPlaying() {
    return playing;
  }

  @override
  void handleCommand(MediaCommand command) {
    if ((command.type == MediaCommandType.seek ||
            command.type == MediaCommandType.play) &&
        command.canExecute != null &&
        (!_ownsParentPlayback ||
            !_sourceAdmitted ||
            _loadingGeneration == _playbackGeneration ||
            _terminalErrorSent)) {
      return;
    }
    if (_manual?.admittedPlan != null &&
        player.isCommittingMusicSelection &&
        (command.type == MediaCommandType.switchVideo ||
            command.type == MediaCommandType.switchToOfflineVideo) &&
        !player.isManualMusicSelectionCommand(command)) {
      // An older switch may still be queued on the widget's Bloc listener.
      // Only the command that committed this selection can take its decoder.
      return;
    }
    if (_terminalErrorSent && command.type == MediaCommandType.pause) {
      // Parent Retry can publish its error before this queued command arrives.
      // Pause natively without replacing the failure's visible state.
      _wantsToPlay = false;
      _stopStallWatch();
      audioPlayer?.pause();
      return;
    }
    if (command.type == MediaCommandType.play &&
        (_terminalErrorSent ||
            _loadingGeneration == _playbackGeneration ||
            (audioPlayer?.processingState == ProcessingState.completed &&
                !_canSeekAudio))) {
      // An opening or replay reports Play only after its decoder accepts it.
      if (command.canExecute?.call() != false) play();
      return;
    }
    super.handleCommand(command);
  }

  @override
  void play() {
    if (_ownsParentPlayback) player.completeSleepFadePause?.call();
    if (_terminalErrorSent) {
      if (state.offlineVideo == null &&
          state.video?.explicitMusicDownload == null) {
        unawaited(retryAfterFailure(
            audio: true, decoderGeneration: () => _playbackGeneration));
      } else {
        unawaited(playVideo(state.offlineVideo != null,
            startAt: player.state.position));
      }
      return;
    }
    _wantsToPlay = true;
    if (_focusInterrupted || player.playbackInterrupted) {
      // A newer explicit Play supersedes a Pause made during a temporary
      // interruption, without playing before focus returns.
      _focusGeneration = _playbackGeneration;
      _resumeAfterFocus = true;
      _deferredFocusResume = true;
      return;
    }
    if (_loadingGeneration == _playbackGeneration ||
        !player.shouldStartPlayback) {
      return;
    }
    // Play at EOF needs a rewind unless a seek is already leaving EOF.
    final current = audioPlayer;

    if (current?.processingState == ProcessingState.completed &&
        !_canSeekAudio) {
      final entry = state.offlineVideo ?? state.video;
      if (!_ownsParentPlayback ||
          entry == null ||
          playbackQueueId(entry) != player.state.currentQueueId) {
        return;
      }
      if (isOpenedAudioPlaybackId(entry.videoId) ||
          providerMusicTrackForPlayback(entry.videoId) != null) {
        unawaited(playVideo(state.offlineVideo != null));
        return;
      }
    }
    if (current != null &&
        current.processingState == ProcessingState.completed &&
        _currentMusicSeek?.inFlight != true &&
        _seekAwayFromEofRevision != _sourceLoadRevision) {
      if (!_abRepeat.rewindIfActive(current) &&
          current.position != Duration.zero) {
        seek(Duration.zero);
      }
    }
    current?.play();
    _reportPlayDispatched();
  }

  void _reportPlayDispatched() {
    _startStallWatch();
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.play));
  }

  @override
  void seek(Duration position) {
    if (!_canSeekAudio) return;
    _abRepeat.handleSeek(position);
    _transition.seek();
    _playabilitySeekPending = true;
    _stallRecoverySourceRevision = null;
    _stopStallWatch(forgetProgress: true);
    if (_loadingGeneration == _playbackGeneration) {
      _pendingSeek = position;
    } else {
      final current = audioPlayer;
      if (current?.processingState == ProcessingState.completed) {
        final duration = current!.duration ?? state.audioLength;
        _seekAwayFromEofRevision =
            position < duration ? _sourceLoadRevision : null;
      }
      // The active decoder reports source failures through its error stream.
      if (current != null && _selectedSourceIsMusic) {
        unawaited(_seekMusicDecoder(current, position));
      } else {
        unawaited(current?.seek(position).onError<PlayerException>((_, __) {}));
      }
    }
    player.setEvent(
        const MediaEvent(state: MediaState.playing, type: MediaEventType.seek));
    player.setEvent(MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.progress,
        value: position));
    _startStallWatch();
  }

  Future<void> _seekMusicDecoder(AudioPlayer current, Duration position) async {
    final seek =
        _musicDecoderSeek = _MusicDecoderSeek(_sourceLoadRevision, position);
    final index = _gapless.indexForSeek(current, seek);
    try {
      await current.seek(position, index: index);
      if (!identical(_currentMusicSeek, seek)) return;
      _musicDecoderSeek = null;
    } on PlayerException {
      // Android reports the error and releases the native seek separately.
      // Keep the target for recovery. A failed seek cannot confirm that a
      // queued completion belongs to the requested position.
      if (identical(_currentMusicSeek, seek) && seek.deferredEof) {
        _seekAwayFromEofRevision = _sourceLoadRevision;
      }
      return;
    } finally {
      seek.inFlight = false;
      if (index != null) _gapless.refresh();
    }
    if (seek.deferredEof &&
        !isClosed &&
        identical(audioPlayer, current) &&
        current.processingState == ProcessingState.completed) {
      // A seek can itself settle at the end after a native duration clamp.
      _seekAwayFromEofRevision = null;
      onStateStreamChange(
          PlayerState(current.playing, ProcessingState.completed));
    }
  }

  @override
  void pause() {
    _transition.suspend(interrupted: true, keepPausedDecoder: true);
    _wantsToPlay = false;
    _gapless.refresh();
    _resumeAfterFocus = false;
    _deferredFocusResume = false;
    _stopStallWatch();
    final completeFade = player.completeSleepFadePause;
    final paused = audioPlayer?.pause();
    if (completeFade != null) {
      if (paused == null) {
        completeFade();
      } else {
        unawaited(paused.whenComplete(completeFade));
      }
    }
    player.setEvent(const MediaEvent(
        state: MediaState.playing, type: MediaEventType.pause));
  }

  @override
  Duration? bufferedPosition() {
    return audioPlayer?.bufferedPosition;
  }

  @override
  Duration position() {
    return state.audioPosition;
  }

  @override
  List<String> getVideoTracks() {
    return [];
  }

  @override
  List<String> getAudioTracks() {
    return [];
  }

  @override
  List<String> getSubtitles() {
    return [];
  }

  @override
  int selectedAudioTrack() {
    return 0;
  }

  @override
  int selectedSubtitle() {
    return 0;
  }

  @override
  int selectedVideoTrack() {
    return 0;
  }

  @override
  selectAudioTrack(int index) {
    return 0;
  }

  @override
  selectSubtitle(int index) {}

  @override
  selectVideoTrack(int index) {}

  @override
  bool isMuted() {
    return _transition.muted;
  }

  @override
  void toggleVolume(bool soundOn) {
    _transition.setMuted(!soundOn);
  }

  @override
  void setSpeed(double d) {
    super.setSpeed(d);
    _playbackSpeed = d;
    audioPlayer?.setSpeed(d);
    player.rememberPlaybackTuning(state.video ?? state.offlineVideo, speed: d);
  }

  @override
  double getSpeed() {
    return audioPlayer?.speed ?? 1;
  }

  @override
  void setPitchSemitones(int semitones) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.linux)) {
      return;
    }
    _playbackPitchSemitones = clampPitchSemitones(semitones);
    player.rememberPlaybackTuning(state.video ?? state.offlineVideo,
        pitch: _playbackPitchSemitones);
    audioPlayer?.setPitch(pitchFactorForSemitones(_playbackPitchSemitones));
    _reportPitch(_playbackPitchSemitones);
  }

  @override
  int getPitchSemitones() => _playbackPitchSemitones;

  @override
  bool hasDashToggle() {
    return false;
  }

  @override
  void toggleDash() {
    // TODO: implement toggleDash
  }

  @override
  bool isUsingDash() {
    // TODO: implement isUsingDash
    throw UnimplementedError();
  }

  @override
  Duration duration() {
    return audioPlayer?.duration ?? const Duration(milliseconds: 1);
  }

  void onBufferChanged(Duration event) {
    final current = audioPlayer;
    if (isClosed ||
        _terminalErrorSent ||
        _awaitingBackendMetadata ||
        !_ownsParentPlayback ||
        current == null ||
        !sampleBuffer(event, current.duration)) {
      return;
    }
    player.setEvent(MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: event));
  }

  bool get playing => audioPlayer?.playing ?? false;
}

@freezed
sealed class AudioPlayerState extends MediaPlayerState with _$AudioPlayerState {
  const factory AudioPlayerState({
    @Default(Duration(milliseconds: 1)) Duration audioLength,
    @Default(Duration.zero) Duration audioPosition,
    @Default(0) int previousSponsorCheck,
    Video? video,
    DownloadedVideo? offlineVideo,
    bool? playNow,
    bool? disableControls,
    @Default(false) bool loading,
    String? error,
  }) = _AudioPlayerState;

  double get progress =>
      audioPosition.inMilliseconds / audioLength.inMilliseconds;

  const AudioPlayerState._();
}
