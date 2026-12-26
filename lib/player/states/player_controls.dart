import 'dart:async';
import 'dart:math';

import 'package:bloc/bloc.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:logging/logging.dart';
import 'package:screen_brightness/screen_brightness.dart';

import '../../main.dart';
import 'player.dart';

part 'player_controls.freezed.dart';

final log = Logger('PlayerControlControllers');

class PlayerControlsCubit extends Cubit<PlayerControlsState>
    with WidgetsBindingObserver {
  final PlayerCubit player;
  final _timers = <String, Timer>{};
  (String?, int)? _scrubOwner;
  Future<double?>? _brightnessStart;
  double _brightnessStartY = 0;
  bool _ownsBrightness = false;
  StreamSubscription<double>? _systemBrightnessChanges;
  Future<void>? _brightnessReset;
  bool _observingBrightnessLifecycle = false;

  PlayerControlsCubit(super.initialState, this.player) {
    onReady();
  }

  void onReady() {
    log.fine("Controls ready!");

    emit(state.copyWith(
        duration: player.duration,
        position: player.state.position,
        buffer: player.state.bufferedPosition,
        errored: player.playbackStatus == MediaState.error,
        muted: player.state.muted,
        fullScreenState: player.state.fullScreenState));
    showControls();
  }

  void onStreamEvent(MediaEvent event) {
    if (_scrubOwner != null && _scrubOwner != _currentOwner) cancelScrub();
    log.fine('Event: ${event.state}, ${event.type}');
    switch (event.state) {
      case MediaState.buffering:
        setBuffer(event.value ?? Duration.zero);
        break;
      case MediaState.loading:
        emit(state.copyWith(buffering: true, buffer: Duration.zero));
        break;
      case MediaState.ready:
        // A paused decoder need not emit progress after loading completes.
        // Metadata events also use ready, before the decoder itself is ready.
        if (event.type == null) emit(state.copyWith(buffering: false));
        break;
      case MediaState.error:
        hideControls();
        setErrored();
        break;
      default:
        break;
    }

    switch (event.type) {
      case MediaEventType.miniDisplayChanged:
        cancelScrub();
        hideControls();
        break;
      case MediaEventType.progress:
        if (!state.draggingPositionSlider) {
          emit(state.copyWith(
              position: event.value, buffering: false, errored: false));
        }
        break;
      case MediaEventType.seek:
        if (!state.draggingPositionSlider && event.value is Duration) {
          emit(state.copyWith(position: player.state.position));
        }
        hideControlsDebounce();
        break;
      case MediaEventType.fullScreenChanged:
        setFullScreenState(event.value);
        break;
      case MediaEventType.volumeChanged:
        setMuted(!event.value);
        break;
      case MediaEventType.durationChanged:
        setDuration(event.value);
        break;
      case MediaEventType.bufferChanged:
        setBuffer(event.value);
        break;
      case MediaEventType.pause:
      case MediaEventType.play:
        emit(state.copyWith());
        break;
      default:
        break;
    }
  }

  void setErrored() {
    emit(state.copyWith(errored: true));
  }

  void _debounce(String name, Duration delay, VoidCallback callback) {
    if (isClosed) return;
    _timers.remove(name)?.cancel();
    _timers[name] = Timer(delay, () {
      _timers.remove(name);
      callback();
    });
  }

  @override
  Future<void> close() async {
    // Mini and expanded controls can exist together; each owns its timers.
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    final reset = releaseBrightness();
    _stopObservingBrightness();
    await super.close();
    await reset;
    if (_ownsBrightness) await releaseBrightness();
  }

  void hideControls() {
    if (isClosed) return;
    // we don't want the controls to disappear if we're dragging the position slider
    if (!state.draggingPositionSlider) {
      emit(state.copyWith(displayControls: false));
      log.info("Hiding controls ${state.displayControls}");
    } else {
      hideControlsDebounce();
    }
  }

  void hideControlsDebounce() {
    _debounce(
      'player-controls-hide',
      const Duration(seconds: 3),
      hideControls,
    );
  }

  void showControls() {
    if (isTv || !player.state.isMini && !state.justDoubleTappedSkip) {
      emit(state.copyWith(displayControls: true));
    }
    hideControlsDebounce();
  }

  (String?, int) get _currentOwner =>
      (player.state.currentQueueId, player.playbackPositionGeneration);

  Duration _bounded(Duration position, Duration duration) {
    if (position.isNegative || duration.isNegative) return Duration.zero;
    return position > duration ? duration : position;
  }

  void onScrubStart(double value) {
    _scrubOwner = _currentOwner;
    onScrubDrag(value);
  }

  void onScrubDrag(double value) {
    if (_scrubOwner == null) return;
    if (_scrubOwner != _currentOwner || !value.isFinite) {
      cancelScrub();
      return;
    }
    final target =
        _bounded(Duration(milliseconds: value.round()), state.duration);
    emit(state.copyWith(position: target, draggingPositionSlider: true));
  }

  void cancelScrub() {
    if (_scrubOwner == null) return;
    _scrubOwner = null;
    emit(state.copyWith(
        position: player.state.position, draggingPositionSlider: false));
    hideControlsDebounce();
  }

  void onScrubEnd(double value) {
    if (_scrubOwner == null) return;
    if (_scrubOwner != _currentOwner || !value.isFinite) {
      cancelScrub();
      return;
    }
    _scrubOwner = null;
    onScrubbed(value);
  }

  void onScrubbed(double value) {
    if (value.isFinite) seekTo(Duration(milliseconds: value.round()));
  }

  void seekTo(Duration position) {
    final target = _bounded(position, state.duration);
    player.seek(target);
    emit(state.copyWith(position: target, draggingPositionSlider: false));
    hideControlsDebounce();
  }

  void removeError() {
    emit(state.copyWith(errored: false));
  }

  void setDuration(Duration duration) {
    if (duration <= Duration.zero) cancelScrub();
    emit(state.copyWith(
        duration: duration,
        position: state.draggingPositionSlider
            ? _bounded(state.position, duration)
            : state.position));
  }

  void setFullScreenState(FullScreenState fsState) {
    if (state.fullScreenState == fsState) return;
    cancelScrub();
    emit(state.copyWith(fullScreenState: fsState));
  }

  void setMuted(bool muted) {
    emit(state.copyWith(muted: muted));
  }

  void setBuffer(Duration buffer) {
    emit(state.copyWith(buffer: buffer));
  }

  void doubleTapFastForward() {
    player.fastForward();
    emit(state.copyWith(
        doubleTapFastForwardedOpacity: 1, justDoubleTappedSkip: true));
    _debounce('fast-forward', const Duration(milliseconds: 250), () {
      emit(state.copyWith(doubleTapFastForwardedOpacity: 0));
    });
    // Keep a third tap from reopening controls during a seek.
    _debounce('preventControlsShowing', const Duration(seconds: 1), () {
      emit(state.copyWith(justDoubleTappedSkip: false));
    });
  }

  void doubleTapRewind() {
    player.rewind();
    emit(state.copyWith(
        doubleTapRewindedOpacity: 1, justDoubleTappedSkip: true));
    _debounce('fast-rewind', const Duration(milliseconds: 250), () {
      emit(state.copyWith(doubleTapRewindedOpacity: 0));
    });
    _debounce('preventControlsShowing', const Duration(seconds: 1), () {
      emit(state.copyWith(justDoubleTappedSkip: false));
    });
  }

  void startBrightnessAdjustments(DragStartDetails details) {
    _brightnessStartY = details.localPosition.dy;
    _brightnessStart = _readBrightness();
    _observeAndroidBrightness();
  }

  Future<double?> _readBrightness() async {
    try {
      final reset = _brightnessReset;
      if (reset != null) await reset;
      return await ScreenBrightness().application;
    } catch (error, stack) {
      log.warning('Could not read player brightness', error, stack);
      return null;
    }
  }

  Future<void> updateBrightness(
      DragUpdateDetails details, BoxConstraints constraints) async {
    final start = _brightnessStart;
    if (start == null) return;
    final movedBy =
        (_brightnessStartY - details.localPosition.dy) / constraints.maxHeight;
    if (movedBy.abs() <= 0.05 && !state.showBrightnessSlider) return;
    final initial = await start;
    if (initial == null || start != _brightnessStart) return;
    final value = (initial + movedBy).clamp(0.0, 1.0);
    try {
      _ownsBrightness = true;
      await ScreenBrightness().setApplicationScreenBrightness(value);
      if (start == _brightnessStart) {
        emit(state.copyWith(
            systemBrightness: value, showBrightnessSlider: true));
      }
    } catch (error, stack) {
      log.warning('Could not set player brightness', error, stack);
      if (_brightnessStart == null || start == _brightnessStart) {
        await releaseBrightness();
      }
    }
  }

  void stopBrightnessAdjustments() {
    _brightnessStart = null;
    if (!isClosed && state.showBrightnessSlider) {
      emit(state.copyWith(showBrightnessSlider: false));
    }
    if (!_ownsBrightness) _stopObservingBrightness();
  }

  void _observeAndroidBrightness() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _systemBrightnessChanges ??=
        ScreenBrightness().onSystemScreenBrightnessChanged.listen(
      (_) => unawaited(releaseBrightness()),
      onError: (Object error, StackTrace stack) {
        log.warning('Could not observe Android brightness', error, stack);
        _cancelSystemBrightnessChanges();
        unawaited(releaseBrightness());
      },
      onDone: () {
        _systemBrightnessChanges = null;
        unawaited(releaseBrightness());
      },
    );
    if (!_observingBrightnessLifecycle) {
      WidgetsBinding.instance.addObserver(this);
      _observingBrightnessLifecycle = true;
    }
  }

  void _stopObservingBrightness() {
    _cancelSystemBrightnessChanges();
    if (_observingBrightnessLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
      _observingBrightnessLifecycle = false;
    }
  }

  void _cancelSystemBrightnessChanges() {
    final changes = _systemBrightnessChanges;
    _systemBrightnessChanges = null;
    unawaited(changes?.cancel());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Quick Settings can take focus without an immediately reported brightness
    // change. Release the override, and retry if resuming after a failed reset.
    final reset = _brightnessReset;
    if (state == AppLifecycleState.resumed && reset != null) {
      unawaited(reset.then((_) async {
        if (!isClosed && _brightnessStart == null) await releaseBrightness();
      }));
      return;
    }
    unawaited(releaseBrightness());
  }

  Future<void> releaseBrightness() async {
    stopBrightnessAdjustments();
    if (!_ownsBrightness) return;
    await (_brightnessReset ??= _resetBrightness().whenComplete(() {
      _brightnessReset = null;
    }));
  }

  Future<void> _resetBrightness() async {
    try {
      // Returning the window to Android also restores adaptive brightness.
      await ScreenBrightness().resetApplicationScreenBrightness();
      _ownsBrightness = false;
      if (_brightnessStart == null) _stopObservingBrightness();
    } catch (error, stack) {
      // Keep listening until Android can accept the reset, for example after
      // reattaching the Activity on resume.
      log.warning('Could not release player brightness', error, stack);
    }
  }

  Future<void> startVolumeAdjustments(DragStartDetails details) async {
    await FlutterVolumeController.updateShowSystemUI(false);
    final currentVolume = await FlutterVolumeController.getVolume();
    if (isClosed) return;
    emit(state.copyWith(
        systemVolume: currentVolume ?? 0,
        screenControlStartValue: currentVolume ?? 0,
        screenControlStart: details.localPosition.dy));
  }

  Future<void> updateVolume(
      DragUpdateDetails details, BoxConstraints constraints) async {
    // Set upper and lower bounds (75% of the screen for full volume, bottom 25% for zero volume)
    // percentage of the screen we moved since we started dragging
    double movedBy = (state.screenControlStart - details.localPosition.dy) /
        constraints.maxHeight;

    if (movedBy.abs() > 0.05 || state.showVolumeSlider) {
      double volume = min(1, max(0, state.screenControlStartValue + movedBy));

      if (isClosed) return;
      // A delayed platform reply must not show the slider after the drag ends.
      emit(state.copyWith(systemVolume: volume, showVolumeSlider: true));
      await FlutterVolumeController.setVolume(volume);
    }
  }

  void stopVolumeAdjustments() {
    emit(state.copyWith(showVolumeSlider: false));
  }
}

@freezed
sealed class PlayerControlsState with _$PlayerControlsState {
  const factory PlayerControlsState(
      {@Default(false) bool errored,
      @Default(Duration.zero) Duration position,
      @Default(Duration(seconds: 1)) Duration duration,
      @Default(Duration.zero) Duration buffer,
      @Default(FullScreenState.notFullScreen) FullScreenState fullScreenState,
      @Default(false) bool displayControls,
      @Default(false) bool muted,
      @Default(false) bool buffering,
      @Default(false) bool draggingPositionSlider,
      @Default(0) double doubleTapFastForwardedOpacity,
      @Default(0) double doubleTapRewindedOpacity,
      @Default(false) bool justDoubleTappedSkip,
      @Default(0) double screenControlStart,
      @Default(0) double screenControlStartValue,
      // system setting adjustments
      @Default(false) bool showBrightnessSlider,
      @Default(0) double systemBrightness,
      @Default(false) bool showVolumeSlider,
      @Default(0) double systemVolume}) = _PlayercontrolsState;
}
