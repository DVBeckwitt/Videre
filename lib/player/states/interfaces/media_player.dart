import 'package:bloc/bloc.dart';
import 'package:flutter/cupertino.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/network/network_proxy.dart';

import '../../../videos/models/video.dart';
import '../../models/media_command.dart';
import '../player.dart';

enum FullScreenState {
  fullScreen,
  notFullScreen,
}

abstract class MediaPlayerCubit<T extends MediaPlayerState> extends Cubit<T> {
  final PlayerCubit player;
  int _parentPlaybackGeneration = 0;
  int get parentPlaybackGeneration => _parentPlaybackGeneration;
  int? _manualRetryGeneration;
  final _sampleClock = Stopwatch()..start();
  int _nextProgressMs = 0;
  int _nextBufferMs = 0;
  Duration? _lastBuffer;

  @protected
  void bindPlaybackGeneration() {
    _parentPlaybackGeneration = player.backendPlaybackGeneration;
  }

  @protected
  Future<void> retryAfterFailure(
      {required bool audio, required int Function() decoderGeneration}) async {
    final generation = decoderGeneration();
    if (isClosed ||
        player.state.isAudio != audio ||
        parentPlaybackGeneration != player.backendPlaybackGeneration ||
        _manualRetryGeneration == generation) {
      return;
    }
    _manualRetryGeneration = generation;
    final queueId = player.state.currentQueueId;
    try {
      final retry = player.retryCurrentVideo();
      final parent = player.backendPlaybackGeneration;
      await retry;
      if (!isClosed &&
          generation == decoderGeneration() &&
          parent == player.backendPlaybackGeneration &&
          queueId == player.state.currentQueueId &&
          player.state.mediaEvent.state == MediaState.error) {
        // A failed metadata retry keeps this decoder available for a later Play.
        _parentPlaybackGeneration = parent;
      }
    } catch (_) {
      // Keep the actionable playback error without exposing request details.
    } finally {
      if (_manualRetryGeneration == generation) _manualRetryGeneration = null;
    }
  }

  // A decoder can be reused across tracks. Never let its previous source
  // suppress the first position or buffered range of the next one.
  @protected
  void resetPlaybackSamples() {
    _nextProgressMs = _nextBufferMs = 0;
    _lastBuffer = null;
  }

  @protected
  bool sampleProgress() {
    final now = _sampleClock.elapsedMilliseconds;
    if (now < _nextProgressMs) return false;
    _nextProgressMs = now + Duration.millisecondsPerSecond;
    return true;
  }

  @protected
  bool sampleBuffer(Duration end, Duration? length) {
    final now = _sampleClock.elapsedMilliseconds;
    final previous = _lastBuffer;
    // Native players may report a reset or the last range only once.
    if (previous != null && now < _nextBufferMs) {
      if (end == previous) return false;
      final full = length != null && length > Duration.zero && end >= length;
      if (previous > Duration.zero && end > previous && !full) {
        return false;
      }
    }
    _lastBuffer = end;
    _nextBufferMs = now + Duration.millisecondsPerSecond;
    return true;
  }

  MediaPlayerCubit(super.initialState, this.player) {
    NetworkProxy.instance.addBeforeApply(_proxyChanging);
    player.addBeforeProfileSwitch(stopForProxyChange);
  }

  Future<void> _proxyChanging() async {
    player.hide();
    await stopForProxyChange();
  }

  /// Invalidates pending setup before disposing the active native player.
  Future<void> stopForProxyChange() async => disposeControllers();

  @override
  Future<void> close() async {
    NetworkProxy.instance.removeBeforeApply(_proxyChanging);
    player.removeBeforeProfileSwitch(stopForProxyChange);
    await super.close();
  }

  void disposeControllers();

  void switchVideo(Video video, {Duration? startAt});

  void togglePlaying();

  void toggleControls(bool visible);

  double getAspectRatio();

  @protected
  Duration? get mountedDuration => null;

  @mustCallSuper
  void playVideo(bool offline) {
    final duration = mountedDuration ??
        Duration(
            seconds: state.offlineVideo?.lengthSeconds ??
                state.video?.lengthSeconds ??
                1);
    player.setEvent(MediaEvent<Duration>(
        state: MediaState.ready,
        type: MediaEventType.durationChanged,
        value: duration));
    player.setEvent(MediaEvent<double>(
        state: MediaState.ready,
        type: MediaEventType.aspectRatioChanged,
        value: getAspectRatio()));
  }

  void switchToOfflineVideo(DownloadedVideo v);

  bool isPlaying();

  void handleCommand(MediaCommand command) {
    if (command.canExecute?.call() == false) return;
    switch (command.type) {
      case MediaCommandType.speed:
        setSpeed(command.value);
        break;
      case MediaCommandType.pitch:
        setPitchSemitones(command.value);
        break;
      case MediaCommandType.switchVideo:
        SwitchVideoValue val = command.value;
        switchVideo(val.video, startAt: val.startAt);
        break;
      case MediaCommandType.switchToOfflineVideo:
        DownloadedVideo offlineVideo = command.value;
        switchToOfflineVideo(offlineVideo);
        break;
      case MediaCommandType.play:
        play();
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.play));
        break;
      case MediaCommandType.pause:
        pause();
        player.setEvent(const MediaEvent(
            state: MediaState.playing, type: MediaEventType.pause));
        break;
      case MediaCommandType.mute:
        toggleVolume(false);
        player.setEvent(const MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.volumeChanged,
            value: false));
        break;
      case MediaCommandType.unmute:
        toggleVolume(true);
        player.setEvent(const MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.volumeChanged,
            value: true));
        break;
      case MediaCommandType.seek:
        seek(command.value);
        player.setEvent(MediaEvent(
            state: MediaState.playing,
            type: MediaEventType.seek,
            value: command.value));
        break;
      case MediaCommandType.enterFullScreen:
        onEnterFullScreen();
        break;
      case MediaCommandType.exitFullScreen:
        onExitFullScreen();
        break;
    }
  }

  void play();

  void pause();

  void seek(Duration position);

  Duration position();

  Duration? bufferedPosition();

  List<String> getVideoTracks();

  List<String> getAudioTracks();

  List<String> getSubtitles();

  int selectedVideoTrack();

  int selectedAudioTrack();

  int selectedSubtitle();

  selectVideoTrack(int index);

  selectAudioTrack(int index);

  selectSubtitle(int index);

  bool isMuted();

  void toggleVolume(bool soundOn);

  @mustCallSuper
  void setSpeed(double d) {
    player.setEvent(MediaEvent<double>(
        state: MediaState.ready, type: MediaEventType.speedChanged, value: d));
  }

  double getSpeed();

  void setPitchSemitones(int semitones);

  int getPitchSemitones();

  bool hasDashToggle();

  bool isUsingDash();

  void toggleDash();

  Duration duration();

  void onEnterFullScreen() {}

  void onExitFullScreen() {}
}

abstract class MediaPlayerState {
  Video? get video;
  DownloadedVideo? get offlineVideo;
  bool? get playNow;
  bool? get disableControls;

  const MediaPlayerState();
}
