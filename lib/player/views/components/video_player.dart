import 'package:clipious/main.dart' show isTv;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/motion.dart';
import 'package:river_player/river_player.dart';

import '../../../videos/models/video.dart';
import '../../models/backend_recovery.dart';
import '../../models/media_command.dart';
import '../../models/media_event.dart';
import '../../states/interfaces/media_player.dart';
import '../../states/player.dart';
import '../tv/components/player_controls.dart';
import 'fullscreen_video_zoom.dart';
import 'player_controls.dart';

class VideoPlayer extends StatefulWidget {
  final Video? video;
  final DownloadedVideo? offlineVideo;
  final bool miniPlayer;
  final bool? playNow;
  final bool? disableControls;
  final Duration? startAt;

  const VideoPlayer(
      {super.key,
      this.video,
      required this.miniPlayer,
      this.playNow,
      this.disableControls,
      this.offlineVideo,
      this.startAt})
      : assert(video == null || offlineVideo == null,
            'cannot provide both video and offline video\n');

  @override
  State<VideoPlayer> createState() => _VideoPlayerState();
}

class _VideoPlayerState extends State<VideoPlayer>
    with SingleTickerProviderStateMixin {
  final GlobalKey _betterPlayerKey = GlobalKey();
  final _zoom = FullscreenVideoZoom();
  late final AnimationController _fullscreenBounce;
  late final _fullscreenScale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(begin: 0.975, end: 1.016)
          .chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 55,
    ),
    TweenSequenceItem(
      tween: Tween(begin: 1.016, end: 1.0)
          .chain(CurveTween(curve: Curves.easeInOut)),
      weight: 45,
    ),
  ]).animate(_fullscreenBounce);

  @override
  void initState() {
    super.initState();
    _fullscreenBounce = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 180), value: 1);
  }

  @override
  void dispose() {
    _fullscreenBounce.dispose();
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    Color overFlowTextColor =
        Theme.of(context).textTheme.bodyMedium?.color ?? Colors.black;

    var player = context.read<PlayerCubit>();
    var settings = context.read<SettingsCubit>();
    final displayMode =
        context.select((SettingsCubit cubit) => cubit.state.videoDisplayMode);
    final animateFullscreen = AppMotion.allowsMovement(context);
    final canZoom = !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        !isTv &&
        context.select((PlayerCubit cubit) =>
            cubit.state.fullScreenState == FullScreenState.fullScreen &&
            !cubit.state.isPip &&
            !cubit.state.isMini);

    return BlocProvider(
      create: (context) => VideoPlayerCubit(
          VideoPlayerState(
              startAt: widget.startAt,
              overFlowTextColor: overFlowTextColor,
              colors: colorScheme,
              key: _betterPlayerKey,
              video: widget.video,
              offlineVideo: widget.offlineVideo,
              disableControls: widget.disableControls),
          player,
          settings),
      child: BlocBuilder<VideoPlayerCubit, VideoPlayerState>(
        builder: (context, playerState) {
          var cubit = context.read<VideoPlayerCubit>();
          final controller = cubit.videoController;
          final failed = context.select((PlayerCubit player) =>
              player.playbackStatus == MediaState.error ||
              player.state.backendRecovery?.phase ==
                  BackendRecoveryPhase.failed);
          final Widget surface;
          if (failed && controller?.betterPlayerDataSource == null) {
            // A refused source can fail before BetterPlayer mounts its overlay.
            surface = isTv
                ? const TvPlayerControls()
                : PlayerControls(mediaPlayerCubit: cubit);
          } else if (controller == null) {
            surface = const SizedBox.shrink();
          } else {
            surface = FullscreenVideoZoomScope(
              zoom: canZoom ? _zoom : null,
              child: BetterPlayer(
                controller: controller,
                key: _betterPlayerKey,
                fit: displayMode.boxFit,
                videoAspectRatio: displayMode.aspectRatio,
                videoSurfaceBuilder: _zoom.buildSurface,
              ),
            );
          }
          return MultiBlocListener(
            listeners: [
              BlocListener<PlayerCubit, PlayerState>(
                listenWhen: (previous, current) =>
                    previous.mediaCommand != current.mediaCommand &&
                    current.mediaCommand != null,
                listener: (context, state) {
                  final command = state.mediaCommand!;
                  cubit.handleCommand(command);
                  if (command.type == MediaCommandType.enterFullScreen &&
                      command.value == true &&
                      animateFullscreen) {
                    _fullscreenBounce.forward(from: 0);
                  }
                },
              ),
              BlocListener<PlayerCubit, PlayerState>(
                listenWhen: (previous, current) =>
                    previous.fullScreenState != current.fullScreenState ||
                    previous.isPip != current.isPip ||
                    previous.isMini != current.isMini ||
                    previous.currentQueueId != current.currentQueueId,
                listener: (context, state) {
                  _zoom.reset();
                  if (_fullscreenBounce.isAnimating &&
                      state.fullScreenState != FullScreenState.fullScreen) {
                    _fullscreenBounce.value = 1;
                  }
                },
              ),
              BlocListener<SettingsCubit, SettingsState>(
                listenWhen: (previous, current) =>
                    previous.videoDisplayMode != current.videoDisplayMode,
                listener: (context, state) => _zoom.reset(),
              ),
            ],
            child: ScaleTransition(
              scale: animateFullscreen
                  ? _fullscreenScale
                  : const AlwaysStoppedAnimation(1.0),
              child: surface,
            ),
          );
        },
      ),
    );
  }
}
