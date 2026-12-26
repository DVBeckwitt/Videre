import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart'
    show AudioPlayer, AudioSource, ProcessingState, ProgressiveAudioSource;
import 'package:logging/logging.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../music/services/browse_music_opening.dart';
import '../../videos/models/video.dart';
import '../audio_playback_sources.dart';
import '../models/media_command.dart';
import '../models/music_playback_trace.dart';
import '../services/paused_media_decoder_slot.dart';
import 'audio_player.dart';
import 'player.dart';

class _MusicDecoderPreparation {
  MusicPlaybackTrace? trace;
  Timer? expiry;
  Object? discoveryVisit;
  AudioPlayer? decoder;
  late final Future<AudioPlayer?> initializing;
  bool claimed = false;
  bool ready = false;

  _MusicDecoderPreparation(this.trace, this.decoder);
}

/// A paused decoder retains the exact browse source until foreground admission.
final class PausedBrowseMusicAudio {
  final BrowseMusicDecoderOffer offer;
  final AudioPlayer decoder;
  final PausedMediaDecoderSlot _slot;
  final bool Function() _consent;
  bool Function()? _selection;
  Timer? _expiry;
  String? _token;
  ProgressiveAudioSource? _mountedSource;
  int? _mountedRevision;
  Future<void>? _revoking;
  Completer<PausedMusicHandoffFailure?>? _promotionReady;
  PausedMusicHandoffFailure? _failure;
  bool _loaded = false;
  bool _cancelled = false;

  PausedBrowseMusicAudio._(this.offer, this.decoder, this._slot, this._consent);

  PausedMusicHandoffFailure? get _admissionFailure {
    if (_cancelled) return PausedMusicHandoffFailure.cancelled;
    if (!_consent()) return PausedMusicHandoffFailure.consentRevoked;
    if (!offer.isAdmitted(offer.video)) {
      return PausedMusicHandoffFailure.routeChanged;
    }
    return null;
  }

  bool get _admitted => _admissionFailure == null;

  PausedMusicHandoffFailure? _decoderFailure({bool requireReady = true}) {
    if (_mountedSource == null ||
        !identical(decoder.audioSource, _mountedSource) ||
        decoder.sourceLoadRevision != _mountedRevision) {
      return PausedMusicHandoffFailure.decoderChanged;
    }
    if (decoder.playing ||
        decoder.position != Duration.zero ||
        decoder.playbackEvent.errorCode != null ||
        !(decoder.processingState == ProcessingState.ready ||
            (!requireReady &&
                decoder.processingState == ProcessingState.buffering))) {
      return PausedMusicHandoffFailure.decoderNotReady;
    }
    return null;
  }

  bool get _ready => _loaded && _decoderFailure() == null;

  void recordFailure(PausedMusicHandoffFailure failure) {
    if (_failure != null) return;
    _failure = failure;
    Logger('MusicPausedHandoff')
        .fine('Paused Music decoder declined: ${failure.name}');
  }

  Future<bool> _load(bool Function() visible) async {
    final source = offer.source;
    final cache = source.playbackCache;
    if (cache == null || !_admitted || !visible()) {
      recordFailure(_admissionFailure ?? PausedMusicHandoffFailure.cancelled);
      return false;
    }
    final token = await PlaybackCache.beginPausedPlayback(
        uri: source.sourceUrl,
        playbackCache: cache,
        mediaCompanions: source.mediaCompanions,
        music: true);
    if (token == null) {
      recordFailure(PausedMusicHandoffFailure.nativeReservationRejected);
      return false;
    }
    if (!_admitted || !visible()) {
      await PlaybackCache.cancelPausedPlayback(token);
      return false;
    }
    _token = token;
    final mounted = _mountedSource = AudioSource.network(source.sourceUrl,
        headers: source.headers,
        mediaCompanions: source.mediaCompanions,
        playbackCache: {...cache, 'pausedPlaybackToken': token},
        progressiveOnly: true) as ProgressiveAudioSource;
    await decoder.setAudioSource(mounted, initialPosition: Duration.zero);
    _mountedRevision = decoder.sourceLoadRevision;
    final failure = _admissionFailure ?? _decoderFailure();
    if (failure != null || !visible()) {
      recordFailure(failure ?? PausedMusicHandoffFailure.cancelled);
      return false;
    }
    if (!await PlaybackCache.markPausedPlaybackReady(token)) {
      recordFailure(PausedMusicHandoffFailure.nativeReadyRejected);
      return false;
    }
    _loaded = true;
    return _ready && _admitted && visible();
  }

  Future<bool> promote(
      Video entry, AudioPlaybackSources plan, bool Function() isCurrent) async {
    PausedMusicHandoffFailure? current({bool requireReady = true}) {
      return _admissionFailure ??
          (_selection?.call() != true || !isCurrent()
              ? PausedMusicHandoffFailure.selectionChanged
              : null) ??
          (!_loaded ? PausedMusicHandoffFailure.decoderNotReady : null) ??
          _decoderFailure(requireReady: requireReady) ??
          offer.matchFailure(entry, plan);
    }

    Future<PausedMusicHandoffFailure?> waitForReady() async {
      final waiter = _promotionReady = Completer<PausedMusicHandoffFailure?>();
      void check() {
        if (waiter.isCompleted) return;
        final failure = current(requireReady: false);
        if (failure != null ||
            decoder.processingState == ProcessingState.ready) {
          waiter.complete(failure);
        }
      }

      void unavailable() {
        if (!waiter.isCompleted) {
          waiter.complete(PausedMusicHandoffFailure.decoderNotReady);
        }
      }

      // Promotion can resume a parked media read and briefly leave Ready.
      // Keep the exact decoder paused until it recovers within the existing
      // selection expiry. Revoking the handoff also settles this waiter.
      final changes = decoder.playerEventStream.listen((_) => check(),
          onError: (Object _, StackTrace __) => unavailable(),
          onDone: unavailable);
      try {
        check();
        return await waiter.future;
      } finally {
        _promotionReady = null;
        await changes.cancel();
      }
    }

    final token = _token;
    var failure = current();
    if (token != null && failure == null) {
      try {
        if (await PlaybackCache.promotePausedPlayback(token)) {
          _token = null;
          failure = current(requireReady: false);
          if (failure == null &&
              decoder.processingState == ProcessingState.buffering) {
            failure = await waitForReady();
            failure ??= current();
          }
          if (failure == null) {
            _expiry?.cancel();
            _slot.release();
            return true;
          }
        } else {
          failure = PausedMusicHandoffFailure.nativePromotionRejected;
        }
      } on Exception {
        failure = PausedMusicHandoffFailure.nativePromotionError;
      }
    }
    recordFailure(failure ?? PausedMusicHandoffFailure.expired);
    await revoke();
    return false;
  }

  Future<void> revoke() => _revoking ??= _revoke();

  Future<void> _revoke() async {
    _cancelled = true;
    _expiry?.cancel();
    final waiter = _promotionReady;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(_failure ?? PausedMusicHandoffFailure.cancelled);
    }
    final token = _token;
    _token = null;
    try {
      if (token != null) {
        await PlaybackCache.cancelPausedPlayback(token);
      }
    } on Exception {
      // The native lease also expires independently of the channel.
    } finally {
      _slot.release();
    }
  }

  Future<void> _dispose() async {
    await revoke();
    await decoder.dispose();
  }
}

/// Owns the main Android player's decoder for the life of the Flutter engine.
class RuntimeAudioPlayer {
  static const _preparationTimeout = Duration(milliseconds: 2500);
  final PlayerCubit _player;
  final _retiring = <Future<void>>{};
  late final StreamSubscription<PlayerState> _changes;
  MediaCommand? _lastCommand;
  AudioPlayerCubit? _decoder;
  _MusicDecoderPreparation? _musicPreparation;
  PausedBrowseMusicAudio? _browseAudio;

  RuntimeAudioPlayer(this._player) {
    _changes = _player.stream.listen(_update);
    _update(_player.state);
  }

  AudioPlayerCubit? get decoder => _decoder;

  VoidCallback? prepareBrowseMusicAudio(BrowseMusicDecoderOffer offer,
      {required bool Function() visible, required bool Function() consent}) {
    if (_browseAudio != null || !visible() || !consent()) return null;
    final slot = PausedMediaDecoderSlot.tryAcquire();
    if (slot == null) return null;
    final idle = _musicPreparation;
    AudioPlayer? reusable;
    if (idle?.trace == null && idle?.ready == true) {
      reusable = idle!.decoder;
      idle.expiry?.cancel();
      _musicPreparation = null;
    } else if (idle?.trace == null) {
      cancelColdMusicDecoder();
    }
    final audio = _browseAudio = PausedBrowseMusicAudio._(
        offer,
        reusable ??
            AudioPlayerCubit.createDecoder(
                musicGain: _player.musicSound.replayGainSupported,
                onlineMusic: true,
                shouldResume: (decoder) =>
                    _decoder?.shouldResumeDecoder(decoder) == true),
        slot,
        consent);
    unawaited(() async {
      try {
        final ready = await audio
            ._load(visible)
            .timeout(_preparationTimeout, onTimeout: () => false);
        if (ready && identical(_browseAudio, audio)) {
          // The native ready acknowledgement starts its own bounded lifetime.
          audio._expiry = Timer(const Duration(seconds: 7),
              () => cancelBrowseMusicAudio(PausedMusicHandoffFailure.expired));
          return;
        }
      } on Object {
        // Speculative preparation has no selection or user-visible result.
      }
      if (identical(_browseAudio, audio)) {
        cancelBrowseMusicAudio(PausedMusicHandoffFailure.preparationFailed);
      }
    }());
    return () {
      if (identical(_browseAudio, audio) &&
          (!audio._admitted || audio._selection?.call() != true)) {
        cancelBrowseMusicAudio();
      }
    };
  }

  bool get hasRetainedBrowseMusicAudio =>
      _browseAudio?._selection?.call() == true;

  VoidCallback? retainBrowseMusicAudio(
      Object? source, bool Function() current) {
    final audio = _browseAudio;
    if (audio == null) return null;
    final failure = source == null ||
            !identical(audio.offer.video.playbackSourceId, source)
        ? PausedMusicHandoffFailure.responseChanged
        : audio._admissionFailure ??
            (!current() ? PausedMusicHandoffFailure.selectionChanged : null) ??
            (!audio._ready ? PausedMusicHandoffFailure.decoderNotReady : null);
    if (failure != null) {
      cancelBrowseMusicAudio(failure);
      return null;
    }
    audio._selection = current;
    return () {
      if (identical(_browseAudio, audio)) cancelBrowseMusicAudio();
    };
  }

  PausedBrowseMusicAudio? takeBrowseMusicAudio(Video video) {
    final audio = _browseAudio;
    if (audio == null) return null;
    final failure = audio._admissionFailure ??
        (audio._selection?.call() != true
            ? PausedMusicHandoffFailure.selectionChanged
            : null) ??
        (!audio._ready ? PausedMusicHandoffFailure.decoderNotReady : null) ??
        (!identical(video.playbackSourceId, audio.offer.video.playbackSourceId)
            ? PausedMusicHandoffFailure.responseChanged
            : null) ??
        (!audio.offer.isAdmitted(video)
            ? PausedMusicHandoffFailure.routeChanged
            : null);
    if (failure != null) {
      cancelBrowseMusicAudio(failure);
      return null;
    }
    _browseAudio = null;
    audio._expiry?.cancel();
    audio._expiry = Timer(const Duration(seconds: 3), () {
      audio.recordFailure(PausedMusicHandoffFailure.expired);
      unawaited(audio.revoke());
    });
    return audio;
  }

  void cancelBrowseMusicAudio(
      [PausedMusicHandoffFailure failure =
          PausedMusicHandoffFailure.cancelled]) {
    final audio = _browseAudio;
    _browseAudio = null;
    if (audio != null) {
      audio.recordFailure(failure);
      _retire(audio._dispose());
    }
  }

  /// Prepare only the empty Android player while the Discover list loads.
  /// No source, media session, audio focus or selection belongs to it yet.
  VoidCallback? prepareForDiscovery() {
    if (_decoder != null || _musicPreparation != null || _browseAudio != null) {
      return null;
    }
    final visit = Object();
    final preparation = _startPreparation(null)..discoveryVisit = visit;
    void release() {
      if (identical(_musicPreparation?.discoveryVisit, visit)) {
        cancelColdMusicDecoder();
      }
    }

    preparation.expiry = Timer(const Duration(seconds: 30), release);
    return release;
  }

  bool get preparingForDiscovery =>
      _musicPreparation != null && _musicPreparation!.trace == null;

  void initializeColdMusicDecoder(MusicPlaybackTrace trace) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        _decoder != null ||
        hasRetainedBrowseMusicAudio ||
        identical(_musicPreparation?.trace, trace)) {
      return;
    }
    final idle = _musicPreparation;
    if (idle != null && idle.trace == null && idle.decoder != null) {
      idle.expiry?.cancel();
      idle.discoveryVisit = null;
      idle.trace = trace;
      if (idle.ready) {
        MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitReady,
            trace: trace);
      }
      return;
    }
    cancelColdMusicDecoder();
    _startPreparation(trace);
  }

  _MusicDecoderPreparation _startPreparation(MusicPlaybackTrace? trace) {
    final decoder = AudioPlayerCubit.createDecoder(
        musicGain: _player.musicSound.replayGainSupported,
        onlineMusic: true,
        shouldResume: (decoder) =>
            _decoder?.shouldResumeDecoder(decoder) == true);
    final preparation =
        _musicPreparation = _MusicDecoderPreparation(trace, decoder);
    if (trace != null) {
      MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitStart,
          trace: trace);
    }
    preparation.initializing = _initializeMusicDecoder(preparation, decoder);
    return preparation;
  }

  Future<AudioPlayer?> _initializeMusicDecoder(
      _MusicDecoderPreparation preparation, AudioPlayer decoder) async {
    bool owned() =>
        preparation.claimed || identical(_musicPreparation, preparation);
    try {
      // A selection can claim this decoder before Android replies. If setup
      // stalls, let the admitted song open on its ordinary decoder.
      final ready = await decoder
          .initializeAndroidPlayer()
          .timeout(_preparationTimeout, onTimeout: () => false);
      if (!owned()) return null;
      if (ready) {
        preparation.ready = true;
        if (preparation.trace case final trace?) {
          MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitReady,
              trace: trace);
          if (preparation.claimed) {
            MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitReused,
                trace: trace);
          }
        }
        return decoder;
      }
    } catch (error) {
      if (owned()) {
        Logger('AudioPlayerController')
            .fine('Audio decoder setup failed (${error.runtimeType})');
      }
    }
    if (owned()) {
      preparation.expiry?.cancel();
      if (!preparation.claimed && preparation.trace == null) {
        _musicPreparation = null;
      }
      if (preparation.claimed) {
        MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitFallback,
            trace: preparation.trace);
      }
      preparation.decoder = null;
      _retire(decoder.dispose());
    }
    return null;
  }

  void cancelColdMusicDecoder([MusicPlaybackTrace? trace]) {
    final preparation = _musicPreparation;
    if (trace != null && !identical(trace, preparation?.trace)) return;
    _musicPreparation = null;
    preparation?.expiry?.cancel();
    if (preparation?.decoder case final decoder?) _retire(decoder.dispose());
  }

  _MusicDecoderPreparation? _takeColdMusicDecoder(MusicPlaybackTrace? trace) {
    final preparation = _musicPreparation;
    if (trace != null &&
        preparation != null &&
        identical(preparation.trace, trace) &&
        preparation.decoder != null) {
      preparation.claimed = true;
      _musicPreparation = null;
      return preparation;
    }
    cancelColdMusicDecoder();
    return null;
  }

  void _update(PlayerState state) {
    final command = state.mediaCommand;
    final changed = _lastCommand != command;
    _lastCommand = command;
    if (!state.isAudio || !state.hasVideo) {
      if (state.hasVideo && _player.state.hasVideo && !_player.state.isAudio) {
        cancelColdMusicDecoder();
        cancelBrowseMusicAudio();
      }
      _releaseDecoder();
      return;
    }

    final existing = _decoder;
    if (existing == null) {
      // Another selection may already have superseded this stream event.
      final current = _player.state;
      if (!current.isAudio || current.currentQueueId != state.currentQueueId) {
        return;
      }
      final music = (state.currentlyPlaying?.musicMetadata ??
              state.offlineCurrentlyPlaying?.musicMetadata) !=
          null;
      final trace = music ? _player.musicTraceForCurrentSource : null;
      final preparation = _takeColdMusicDecoder(
          AudioPlayerCubit.usesOnlineMusicBuffer(
                  state.offlineCurrentlyPlaying ?? state.currentlyPlaying)
              ? trace
              : null);
      if (trace != null &&
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          preparation?.ready != false) {
        MusicPlaybackTrace.event(
            preparation == null
                ? MusicPlaybackStage.nativeInitFallback
                : MusicPlaybackStage.nativeInitReused,
            trace: trace);
      }
      _decoder = AudioPlayerCubit(
          AudioPlayerState(
              video: state.currentlyPlaying,
              offlineVideo: state.offlineCurrentlyPlaying),
          _player,
          _player.settings,
          initializedDecoder:
              preparation?.ready == true ? preparation?.decoder : null,
          preparingDecoder:
              preparation?.ready == false ? preparation?.initializing : null);
    } else if (changed && command != null) {
      existing.handleCommand(command);
    }
  }

  void _releaseDecoder() {
    final closing = _decoder;
    _decoder = null;
    if (closing == null) return;
    _retire(closing.close());
  }

  void _retire(Future<void> release) {
    final released = release.catchError((Object error) {
      Logger('AudioPlayerController')
          .fine('Audio decoder cleanup failed (${error.runtimeType})');
    });
    _retiring.add(released);
    unawaited(released.then((_) => _retiring.remove(released)));
  }

  Future<void> close() async {
    await _changes.cancel();
    cancelColdMusicDecoder();
    cancelBrowseMusicAudio();
    _releaseDecoder();
    await Future.wait(_retiring);
  }
}
