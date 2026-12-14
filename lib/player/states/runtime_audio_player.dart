import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' show AudioPlayer;
import 'package:logging/logging.dart';

import '../models/media_command.dart';
import '../models/music_playback_trace.dart';
import 'audio_player.dart';
import 'player.dart';

class _MusicDecoderPreparation {
  final MusicPlaybackTrace trace;
  AudioPlayer? decoder;
  bool ready = false;

  _MusicDecoderPreparation(this.trace, this.decoder);
}

/// Owns the main Android player's decoder for the life of the Flutter engine.
class RuntimeAudioPlayer {
  final PlayerCubit _player;
  final _retiring = <Future<void>>{};
  late final StreamSubscription<PlayerState> _changes;
  MediaCommand? _lastCommand;
  AudioPlayerCubit? _decoder;
  _MusicDecoderPreparation? _musicPreparation;

  RuntimeAudioPlayer(this._player) {
    _changes = _player.stream.listen(_update);
    _update(_player.state);
  }

  AudioPlayerCubit? get decoder => _decoder;

  void initializeColdMusicDecoder(MusicPlaybackTrace trace) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        _decoder != null ||
        identical(_musicPreparation?.trace, trace)) {
      return;
    }
    cancelColdMusicDecoder();
    final decoder = AudioPlayerCubit.createDecoder(
        musicGain: _player.musicSound.replayGainSupported,
        shouldResume: (decoder) =>
            _decoder?.shouldResumeDecoder(decoder) == true);
    final preparation =
        _musicPreparation = _MusicDecoderPreparation(trace, decoder);
    MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitStart, trace: trace);
    unawaited(_initializeMusicDecoder(preparation, decoder));
  }

  Future<void> _initializeMusicDecoder(
      _MusicDecoderPreparation preparation, AudioPlayer decoder) async {
    try {
      final ready = await decoder.initializeAndroidPlayer();
      if (!identical(_musicPreparation, preparation)) return;
      if (ready) {
        preparation.ready = true;
        MusicPlaybackTrace.event(MusicPlaybackStage.nativeInitReady,
            trace: preparation.trace);
        return;
      }
    } catch (error) {
      if (identical(_musicPreparation, preparation)) {
        Logger('AudioPlayerController')
            .fine('Audio decoder setup failed (${error.runtimeType})');
      }
    }
    if (identical(_musicPreparation, preparation)) {
      preparation.decoder = null;
      _retire(decoder.dispose());
    }
  }

  void cancelColdMusicDecoder([MusicPlaybackTrace? trace]) {
    final preparation = _musicPreparation;
    if (trace != null && !identical(trace, preparation?.trace)) return;
    _musicPreparation = null;
    if (preparation?.decoder case final decoder?) _retire(decoder.dispose());
  }

  AudioPlayer? _takeColdMusicDecoder(MusicPlaybackTrace? trace) {
    final preparation = _musicPreparation;
    if (preparation != null &&
        identical(preparation.trace, trace) &&
        preparation.ready) {
      _musicPreparation = null;
      return preparation.decoder;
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
      final initializedDecoder = _takeColdMusicDecoder(trace);
      if (trace != null &&
          !kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android) {
        MusicPlaybackTrace.event(
            initializedDecoder == null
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
          initializedDecoder: initializedDecoder);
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
    _releaseDecoder();
    await Future.wait(_retiring);
  }
}
