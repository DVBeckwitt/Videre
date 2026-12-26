import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/video_player/video_player.dart';

/// Shared playback and visibility lifecycle for the built-in control layouts.
abstract class StockPlayerControlsState<T extends StatefulWidget>
    extends BetterPlayerControlsState<T> {
  BetterPlayerController? _player;
  VideoPlayerController? _video;
  StreamSubscription<bool>? _visibility;
  Timer? _hide, _initialShow, _afterToggle;
  bool displayTapped = false;
  bool wasLoading = false;
  bool _hadError = false;
  double? previousVolume;

  @override
  BetterPlayerController get betterPlayerController => _player!;

  VideoPlayerController get videoController => _video!;

  @override
  VideoPlayerValue get latestValue => videoController.value;

  Widget buildControls();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind(BetterPlayerController.of(context));
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A controller can replace its native video without changing the provider.
    _bind(BetterPlayerController.of(context));
  }

  void _bind(BetterPlayerController player) {
    final video = player.videoPlayerController;
    if (_player == player && _video == video) return;
    _detach();
    _player = player;
    _video = video;
    previousVolume = null;
    displayTapped = false;
    if (video == null) return;
    video.addListener(_update);
    controlsNotVisible =
        !isVideoFinished(video.value) && !player.controlsAlwaysVisible;
    if (video.value.isPlaying || player.betterPlayerConfiguration.autoPlay) {
      startHideTimer();
    }
    if (betterPlayerControlsConfiguration.showControlsOnInitialize) {
      _initialShow = Timer(const Duration(milliseconds: 200),
          () => changePlayerControlsNotVisible(false));
    }
    _visibility = player.controlsVisibilityStream.listen((show) {
      _initialShow?.cancel();
      _afterToggle?.cancel();
      if (show) {
        cancelAndRestartTimer();
      } else {
        cancelHideTimer();
        changePlayerControlsNotVisible(true);
      }
    });
  }

  void _detach() {
    _video?.removeListener(_update);
    _visibility?.cancel();
    _hide?.cancel();
    _initialShow?.cancel();
    _afterToggle?.cancel();
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_video == null) return const SizedBox.shrink();
    wasLoading = isLoading(latestValue);
    _hadError = latestValue.hasError;
    return buildLTRDirectionality(buildControls());
  }

  void _update() {
    final value = latestValue;
    final finished = isVideoFinished(value);
    if (!controlsNotVisible ||
        finished ||
        wasLoading ||
        isLoading(value) ||
        _hadError != value.hasError) {
      setState(() {
        if (finished && !betterPlayerController.isLiveStream()) {
          controlsNotVisible = false;
        }
      });
    }
  }

  void cancelHideTimer() => _hide?.cancel();

  void startHideTimer() {
    cancelHideTimer();
    if (betterPlayerController.controlsAlwaysVisible) return;
    _hide = Timer(
        const Duration(seconds: 3), () => changePlayerControlsNotVisible(true));
  }

  @override
  void cancelAndRestartTimer() {
    _initialShow?.cancel();
    displayTapped = true;
    changePlayerControlsNotVisible(false);
    startHideTimer();
  }

  void toggleFullScreen() {
    changePlayerControlsNotVisible(true);
    betterPlayerController.toggleFullScreen();
    _afterToggle?.cancel();
    _afterToggle = Timer(betterPlayerControlsConfiguration.controlsHideTime,
        cancelAndRestartTimer);
  }

  void playPause({bool allowUninitializedLive = false}) {
    final player = betterPlayerController;
    if (latestValue.isPlaying) {
      changePlayerControlsNotVisible(false);
      cancelHideTimer();
      player.pause();
      return;
    }
    cancelAndRestartTimer();
    if (!latestValue.initialized &&
        !(allowUninitializedLive &&
            player.betterPlayerDataSource?.liveStream == true)) {
      return;
    }
    if (isVideoFinished(latestValue)) player.seekTo(Duration.zero);
    player.play();
    player.cancelNextVideoTimer();
  }
}
