import 'dart:async';
import 'dart:math';

import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/components/motion_animation.dart';

import 'package:clipious/globals.dart';
import 'package:clipious/main.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/watch_audio_track.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/player/views/components/player_backend_picker.dart';
import 'package:clipious/player/views/components/playback_instance_control.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/player/views/components/backend_request_indicator.dart';
import 'package:clipious/player/views/components/video_retry_notice.dart';
import 'package:clipious/player/views/components/sleep_timer.dart';
import 'package:clipious/player/views/components/playback_speed_controls.dart';
import 'package:clipious/player/views/components/playback_speed_quick_controls.dart';
import 'package:clipious/player/views/components/flow_watch_transport.dart';
import 'package:clipious/player/views/components/flow_video_gestures.dart';
import 'package:clipious/player/views/components/fullscreen_video_zoom.dart';
import 'package:clipious/player/views/components/minimize_on_swipe_down.dart';
import 'package:clipious/player/views/components/remote_control.dart';
import 'package:clipious/player/views/components/system_setting_slider.dart';
import 'package:clipious/player/views/components/seek_preview.dart';
import 'package:clipious/player/views/components/sponsor_skip_notice.dart';
import 'package:clipious/player/views/components/subtitle_failure_notice.dart';
import 'package:clipious/player/views/components/subtitle_size_picker.dart';
import 'package:clipious/player/views/components/subtitle_timing_picker.dart';
import 'package:clipious/player/views/components/video_display_mode_controls.dart';
import 'package:clipious/player/views/components/watch_caption_clearance.dart';
import 'package:clipious/player/views/components/video_display_mode_picker.dart';
import 'package:clipious/player/views/components/watch_local_subtitle_actions.dart';
import 'package:clipious/settings/models/video_left_hold.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/videos/views/components/watch_chapter_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:river_player/river_player.dart';

import '../../../utils.dart';
import '../../../videos/models/video.dart';
import '../../states/audio_player.dart';
import '../../states/player_controls.dart';
import '../../states/video_player.dart';

class PlayerControls extends StatefulWidget {
  final MediaPlayerCubit? mediaPlayerCubit;

  const PlayerControls({super.key, this.mediaPlayerCubit});

  @override
  State<PlayerControls> createState() => _PlayerControlsState();
}

class _PlayerControlsState extends State<PlayerControls> {
  bool _touchLocked = false;

  MediaPlayerCubit? get mediaPlayerCubit => widget.mediaPlayerCubit;

  bool _isExpandedVideo(PlayerState state) =>
      !state.isMini &&
      !state.isPip &&
      !state.isAudio &&
      !state.isHidden &&
      !state.isClosing;

  bool _inFullscreenVideo(PlayerState state) =>
      state.fullScreenState == FullScreenState.fullScreen &&
      _isExpandedVideo(state);

  bool _canSwipeToFullscreen(PlayerState state) =>
      state.fullScreenState != FullScreenState.fullScreen &&
      _isExpandedVideo(state) &&
      state.hasVideo &&
      !state.isDragging;

  void _lockTouchControls(PlayerCubit player, PlayerControlsCubit controls) {
    if (!_inFullscreenVideo(player.state) ||
        controls.state.draggingPositionSlider) {
      return;
    }
    setState(() => _touchLocked = true);
  }

  Future<void> showPlaybackSpeedSelection(
      BuildContext context, MediaPlayerCubit player) async {
    Navigator.of(context).pop();
    await showPlaybackSpeedSheet(
      context,
      initialSpeed: player.getSpeed(),
      onChanged: player.setSpeed,
      initialPitchSemitones: player.getPitchSemitones(),
      onPitchChanged: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
          ? player.setPitchSemitones
          : null,
    );
  }

  Future<void> showPlayerTrackSelection(
      BuildContext context, PlayerControlsState _,
      {required List<String> tracks,
      required int selected,
      required Function(int index) onSelected,
      String? help,
      String? unavailableMessage,
      WidgetBuilder? buildExtraContent,
      bool announceSelection = false}) async {
    final widgets = <Widget>[
      if (unavailableMessage != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Text(unavailableMessage),
        ),
      if (help != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
          child: Text(help, key: const ValueKey('onion-quality-help')),
        ),
    ];

    for (int i = 0; i < tracks.length; i++) {
      widgets.add(ListTile(
          selected: announceSelection && selected == i,
          enabled: unavailableMessage == null,
          onTap: unavailableMessage != null
              ? null
              : () {
                  Navigator.of(context).pop();
                  onSelected(i);
                },
          leading:
              selected == i ? const Icon(Icons.check) : const SizedBox.shrink(),
          title: Text(tracks[i] == '0p'
              ? AppLocalizations.of(context)!.musicAudioQualityAuto
              : tracks[i])));
    }

    showSafeModalBottomSheet(
      showDragHandle: true,
      isScrollControlled: true,
      context: context,
      builder: (context) {
        return PlayerModalBackHandler(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ...widgets,
                if (buildExtraContent != null) buildExtraContent(context),
              ],
            ),
          ),
        );
      },
    );
  }

  void showOptionMenu(BuildContext context, PlayerControlsState controls) {
    late MediaPlayerCubit pc;
    var player = context.read<PlayerCubit>();
    if (mediaPlayerCubit != null) {
      pc = mediaPlayerCubit!;
    } else if (player.state.isAudio) {
      pc = context.read<AudioPlayerCubit>();
    } else {
      pc = context.read<VideoPlayerCubit>();
    }
    var locals = AppLocalizations.of(context)!;
    var videoTracks = pc.getVideoTracks();
    final audioTracks = List<String>.of(pc.getAudioTracks());
    final subtitles = List<String>.of(pc.getSubtitles());
    final watchPlayer = pc is VideoPlayerCubit ? pc : null;
    final watchVideo =
        watchPlayer?.canManageLocalSubtitles == true ? watchPlayer : null;
    final currentSubtitleScope =
        watchVideo == null ? null : captureWatchLocalSubtitleScope(watchVideo);
    final queueId = player.state.currentQueueId;
    final generation = player.backendPlaybackGeneration;
    final modeGeneration = player.playbackPositionGeneration;
    final source = player.state.currentlyPlaying;
    final profile = db.profileId;
    final watchAudioPlayer = pc is AudioPlayerCubit &&
            player.state.isAudio &&
            source != null &&
            source.musicMetadata == null
        ? pc
        : null;
    final watchAudioTracks = List<WatchAudioTrack>.of(
        watchAudioPlayer?.watchAudioTracks ?? const []);
    final savedTrack =
        watchAudioPlayer == null ? null : player.savedWatchAudioTrackId;
    var preparingQuality = false;
    bool current() =>
        !pc.isClosed &&
        !player.isClosed &&
        player.state.currentQueueId == queueId &&
        player.backendPlaybackGeneration == generation;
    bool watchAudioCurrent() =>
        context.mounted &&
        current() &&
        modeGeneration == player.playbackPositionGeneration &&
        db.profileId == profile &&
        player.state.isAudio &&
        !player.state.isClosing &&
        !player.state.isHidden &&
        player.state.currentlyPlaying?.videoId == source?.videoId &&
        player.state.currentlyPlaying?.musicMetadata == null;
    void qualityFailure() {
      if (context.mounted && current()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(locals.couldntLoadVideo)));
      }
    }

    showSafeModalBottomSheet(
      isScrollControlled: true,
      showDragHandle: true,
      context: context,
      builder: (ctx) {
        return PlayerModalBackHandler(
            child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PlaybackSpeedQuickControls(
                initialSpeed: pc.getSpeed(),
                onChanged: pc.setSpeed,
                onAdvanced: () => showPlaybackSpeedSelection(context, pc),
              ),
              if (player.canReloadCurrentVideo)
                ListTile(
                  key: const ValueKey('player-reload'),
                  leading: const Icon(Icons.refresh),
                  title: Text(locals.reloadPlayback),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    if (current()) player.reloadCurrentVideo();
                  },
                ),
              PlaybackInstanceMenuTile(
                key: const ValueKey('player-instance-open'),
                pickerContext: context,
                player: player,
                closeMenu: true,
                isCurrent: current,
              ),
              if (pc is VideoPlayerCubit)
                ListTile(
                  key: const ValueKey('player-video-display-open'),
                  leading: const Icon(Icons.aspect_ratio),
                  title: Text(locals.videoDisplay),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showVideoDisplayModePicker(context);
                  },
                ),
              if (canChoosePlayerBackend(player.state))
                ListTile(
                  key: const ValueKey('player-backend-open'),
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(locals.backendChoose),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showPlayerBackendPicker(context, player: player);
                  },
                ),
              if (subtitles.isNotEmpty || watchVideo != null)
                ListTile(
                  key: const ValueKey('player-subtitles-open'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    if (!current() ||
                        !listEquals(subtitles, pc.getSubtitles()) ||
                        currentSubtitleScope?.call() == false) {
                      return;
                    }
                    showPlayerTrackSelection(
                      context,
                      controls,
                      tracks: subtitles,
                      selected: pc.selectedSubtitle(),
                      onSelected: (index) {
                        if (current() &&
                            currentSubtitleScope?.call() != false &&
                            listEquals(subtitles, pc.getSubtitles())) {
                          pc.selectSubtitle(index);
                        }
                      },
                      buildExtraContent: watchVideo == null
                          ? null
                          : (sheetContext) => WatchLocalSubtitleActions(
                                video: watchVideo,
                                isCurrent: currentSubtitleScope!,
                                onChanged: () {
                                  if (ModalRoute.of(sheetContext)?.isCurrent ==
                                      true) {
                                    Navigator.of(sheetContext).pop();
                                  }
                                },
                              ),
                    );
                  },
                  leading: const Icon(Icons.subtitles),
                  title: Text(locals.subtitles),
                ),
              if (pc is VideoPlayerCubit && pc.hasSubtitleTracks)
                ListTile(
                  key: const ValueKey('player-subtitle-size-open'),
                  leading: const Icon(Icons.format_size),
                  title: Text(locals.subtitleFontSize),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showSubtitleSizePicker(context);
                  },
                ),
              if (watchPlayer != null &&
                  watchPlayer.hasSubtitleTracks &&
                  watchPlayer.subtitleTimingTarget != null)
                ListTile(
                  key: const ValueKey('player-subtitle-timing-open'),
                  leading: const Icon(Icons.timer_outlined),
                  title: Text(locals.subtitleTiming),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    if (current())
                      showSubtitleTimingPicker(context, watchPlayer);
                  },
                ),
              if (videoTracks.isNotEmpty ||
                  watchPlayer?.canPrepareDashQuality == true)
                ListTile(
                  onTap: () async {
                    if (preparingQuality) return;
                    preparingQuality = true;
                    final source =
                        watchPlayer?.videoController?.betterPlayerDataSource;
                    bool sourceCurrent() =>
                        current() &&
                        identical(
                            source,
                            watchPlayer
                                ?.videoController?.betterPlayerDataSource);
                    final ready = pc is! VideoPlayerCubit ||
                        await pc.prepareVideoTracks();
                    preparingQuality = false;
                    if (!context.mounted || !ctx.mounted || !sourceCurrent()) {
                      return;
                    }
                    final tracks = pc.getVideoTracks();
                    Navigator.of(ctx).pop();
                    if (!ready) {
                      ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(locals.couldntLoadVideo)));
                    }
                    showPlayerTrackSelection(
                      context,
                      controls,
                      tracks: tracks,
                      selected: pc.selectedVideoTrack(),
                      unavailableMessage: ready &&
                              pc is VideoPlayerCubit &&
                              pc.state.video != null &&
                              tracks.length < 2
                          ? locals.videoQualityUnavailable
                          : null,
                      onSelected: (index) {
                        if (sourceCurrent()) {
                          final selected =
                              pc.getVideoTracks().indexOf(tracks[index]);
                          if (pc is VideoPlayerCubit) {
                            pc.selectVideoTrack(selected,
                                onQualityFailure: qualityFailure);
                          } else {
                            pc.selectVideoTrack(selected);
                          }
                        }
                      },
                      help: pc is VideoPlayerCubit && pc.isOnionPlayback
                          ? locals.onionVideoQualityHint
                          : null,
                    );
                  },
                  leading: const Icon(Icons.hd),
                  title: Text(locals.quality),
                ),
              if (watchAudioPlayer != null &&
                  watchAudioTracks.isNotEmpty &&
                  (watchAudioTracks.length > 1 ||
                      watchAudioPlayer.selectedWatchAudioTrackId == null ||
                      savedTrack != null))
                ListTile(
                  key: const ValueKey('player-audio-track-open'),
                  leading: const Icon(Icons.music_note),
                  title: Text(locals.playbackAudioTrack),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    if (!watchAudioCurrent() ||
                        !listEquals(watchAudioTracks,
                            watchAudioPlayer.watchAudioTracks)) {
                      return;
                    }
                    final labels = [
                      for (final track in watchAudioTracks)
                        track.label.trim().isEmpty
                            ? locals.audio
                            : track.label.trim(),
                    ];
                    final trackIds = <String?>[
                      null,
                      for (final track in watchAudioTracks) track.id,
                    ];
                    final selectedId = preferredWatchAudioTrack(
                            savedTrack, watchAudioTracks,
                            preferredLabel: player.savedWatchAudioLabel) ??
                        savedTrack;
                    showPlayerTrackSelection(
                      context,
                      controls,
                      tracks: [
                        locals.downloadDefaultAudio,
                        for (final (index, label) in labels.indexed)
                          labels.indexOf(label) == labels.lastIndexOf(label)
                              ? label
                              : '$label (${watchAudioTracks[index].id})',
                      ],
                      selected: trackIds.indexOf(selectedId),
                      announceSelection: true,
                      onSelected: (index) async {
                        if (!watchAudioCurrent() ||
                            !listEquals(watchAudioTracks,
                                watchAudioPlayer.watchAudioTracks)) {
                          return;
                        }
                        final changed = await watchAudioPlayer
                            .selectWatchAudioTrack(trackIds[index]);
                        if (!changed &&
                            context.mounted &&
                            watchAudioCurrent()) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                              SnackBar(
                                  content: Text(
                                      locals.playbackAudioTrackSwitchFailed)));
                        }
                      },
                    );
                  },
                ),
              if (pc is! AudioPlayerCubit && audioTracks.isNotEmpty)
                ListTile(
                  onTap: () {
                    Navigator.of(context).pop();
                    if (!current() ||
                        !listEquals(audioTracks, pc.getAudioTracks())) {
                      return;
                    }
                    showPlayerTrackSelection(
                      context,
                      controls,
                      tracks: audioTracks,
                      selected: pc.selectedAudioTrack(),
                      onSelected: (index) {
                        // A queued recording can replace this one while the
                        // picker is open. Its old indexes belong to this exact
                        // track list, never the replacement recording.
                        if (current() &&
                            listEquals(audioTracks, pc.getAudioTracks())) {
                          pc.selectAudioTrack(index);
                        }
                      },
                    );
                  },
                  leading: const Icon(Icons.music_note),
                  title: Text(locals.audio),
                ),
              if (pc.hasDashToggle() &&
                  !(player.state.currentlyPlaying?.liveNow ?? false))
                ListTile(
                  onTap: () async {
                    if (preparingQuality) return;
                    preparingQuality = true;
                    final ready = pc is! VideoPlayerCubit ||
                        await pc.prepareVideoTracks();
                    preparingQuality = false;
                    if (!context.mounted || !ctx.mounted || !current()) return;
                    Navigator.of(ctx).pop();
                    if (!ready) {
                      ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(locals.couldntLoadVideo)));
                      return;
                    }
                    if (pc is VideoPlayerCubit) {
                      pc.toggleDash(onQualityFailure: qualityFailure);
                    } else {
                      pc.toggleDash();
                    }
                  },
                  leading: Icon(
                    Icons.stream,
                    color: pc.isUsingDash() ? Colors.green : null,
                  ),
                  title: Text(locals.useDash),
                ),
              player.state.hasTimer
                  ? ListTile(
                      leading: const Icon(Icons.bedtime_off),
                      title: Text(locals.cancelSleepTimer),
                      onTap: () {
                        Navigator.of(context).pop();
                        player.cancelSleep();
                      },
                    )
                  : ListTile(
                      leading: const Icon(Icons.bedtime),
                      title: Text(locals.sleepTimer),
                      onTap: () async {
                        Navigator.of(context).pop();
                        final sleepTimer = await SleepTimerSheet.show(context);
                        if (sleepTimer != null) {
                          player.sleep(sleepTimer);
                        }
                      })
            ],
          ),
        ));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final video = mediaPlayerCubit;
    return BlocListener<PlayerCubit, PlayerState>(
      listenWhen: (_, current) => _touchLocked && !_inFullscreenVideo(current),
      listener: (context, state) => setState(() => _touchLocked = false),
      child: video is VideoPlayerCubit
          ? BlocBuilder<VideoPlayerCubit, VideoPlayerState>(
              bloc: video,
              buildWhen: (previous, current) =>
                  previous.subtitleFailed != current.subtitleFailed,
              builder: (context, _) {
                final controller = video.videoController;
                return controller == null
                    ? _buildControls(context)
                    : ListenableBuilder(
                        listenable: controller.hasActiveSubtitleTrack,
                        builder: (context, _) => _buildControls(context),
                      );
              },
            )
          : _buildControls(context),
    );
  }

  Widget _buildControls(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    var textTheme = Theme.of(context).textTheme;
    var player = context.read<PlayerCubit>();
    final videoId = context.select((PlayerCubit cubit) =>
        cubit.state.currentlyPlaying?.videoId ??
        cubit.state.offlineCurrentlyPlaying?.videoId);
    return Theme(
      data: ThemeData(
          useMaterial3: true,
          colorScheme: darkColorScheme,
          sliderTheme: SliderThemeData(
              inactiveTrackColor: darkColorScheme.secondaryContainer),
          progressIndicatorTheme: ProgressIndicatorThemeData(
              circularTrackColor:
                  darkColorScheme.secondaryContainer.withValues(alpha: 0.8))),
      child: BlocProvider(
        // Drop an in-progress drag when the queue advances to another video.
        key: ValueKey(videoId),
        create: (context) =>
            PlayerControlsCubit(const PlayerControlsState(), player),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final playerState = context.watch<PlayerControlsCubit>().state;

            bool isMini =
                context.select((PlayerCubit cubit) => cubit.state.isMini);
            final isDragging =
                context.select((PlayerCubit cubit) => cubit.state.isDragging);
            bool isPlaying =
                context.select((PlayerCubit cubit) => cubit.state.isPlaying);
            Video? currentlyPlaying = context
                .select((PlayerCubit cubit) => cubit.state.currentlyPlaying);
            final canCycleVideoDisplay = context.select((PlayerCubit cubit) =>
                cubit.state.hasVideo && !cubit.state.isAudio);
            final flowWatch = !isTv &&
                currentlyPlaying != null &&
                !context.select((PlayerCubit cubit) => cubit.state.isAudio) &&
                playerState.fullScreenState != FullScreenState.fullScreen;
            bool hasQueue =
                context.select((PlayerCubit cubit) => cubit.state.hasQueue);
            bool isPip =
                context.select((PlayerCubit cubit) => cubit.state.isPip);
            final recovery = context
                .select((PlayerCubit cubit) => cubit.state.backendRecovery);
            final retryingBackend =
                recovery?.phase == BackendRecoveryPhase.trying;
            final failedRecovery =
                recovery?.phase == BackendRecoveryPhase.failed;
            final failureReason = context
                .select((PlayerCubit cubit) => cubit.playbackFailureReason);
            final recordingFailure = context
                .select((PlayerCubit cubit) => cubit.recordingPlaybackFailure);
            final canChooseBackend = context.select(
                (PlayerCubit cubit) => canChoosePlayerBackend(cubit.state));
            final canChooseInstance = context
                .select((PlayerCubit cubit) => cubit.canChangePlaybackInstance);
            final requestedBackend = context
                .select((PlayerCubit cubit) => cubit.state.requestedBackend);
            final retryingMetadata = context.select((PlayerCubit cubit) =>
                PlayerRetryIndicator.visibleFor(cubit.state));
            int totalFastForward = context
                .select((PlayerCubit cubit) => cubit.state.totalFastForward);
            int totalRewind =
                context.select((PlayerCubit cubit) => cubit.state.totalRewind);

            bool screenControlsEnabled = context.select(
                (SettingsCubit settings) => settings.state.screenControls);
            final leftHold = context.select(
                (SettingsCubit settings) => settings.state.videoLeftHold);

            String videoTitle = context.select((PlayerCubit cubit) =>
                cubit.state.currentlyPlaying?.title ??
                cubit.state.offlineCurrentlyPlaying?.title ??
                '');

            bool hasTimer =
                context.select((PlayerCubit cubit) => cubit.state.hasTimer);

            bool isPausedAndDone = playerState.position.inMilliseconds >
                    player.duration.inMilliseconds * 0.99 &&
                context.select((SettingsCubit value) =>
                    value.state.playerRepeatMode == PlayerRepeat.noRepeat);

            var cubit = context.read<PlayerControlsCubit>();
            final videoPlayer = mediaPlayerCubit;
            final flowGestures = !kIsWeb &&
                defaultTargetPlatform == TargetPlatform.android &&
                !isTv &&
                !isMini &&
                !isPip &&
                videoPlayer is VideoPlayerCubit;
            final gestureOccurrence = context.select((PlayerCubit player) => (
                  player.state.currentQueueId,
                  player.playbackOccurrenceRevision
                ));
            final chapterActions = context.select((PlayerCubit player) {
              final targets = player.fullscreenChapterTargets;
              return (
                previous: targets.previous != null,
                next: targets.next != null
              );
            });
            final hasChapterActions =
                chapterActions.previous || chapterActions.next;
            void skipChapter(bool forward) {
              if (player.skipFullscreenChapter(forward: forward)) {
                cubit.hideControlsDebounce();
              }
            }

            final fullscreenVideo = context.select(
              (PlayerCubit cubit) => _inFullscreenVideo(cubit.state),
            );
            final hasOfflineChapters = fullscreenVideo &&
                context.select(
                    (PlayerCubit player) => player.canOpenOfflineChapters);
            final canLockTouch = flowGestures && fullscreenVideo;
            final touchLocked = canLockTouch && _touchLocked;
            final centerExitsFullscreen = flowGestures && fullscreenVideo;
            final swipeToFullscreen = flowGestures &&
                context.select((PlayerCubit player) =>
                    _canSwipeToFullscreen(player.state));
            final zoom = FullscreenVideoZoomScope.maybeOf(context);
            final indicatorStyle = Theme.of(context).textTheme.bodySmall;
            final indicatorLineHeight = MediaQuery.textScalerOf(context)
                    .scale(indicatorStyle?.fontSize ?? 12) *
                (indicatorStyle?.height ?? 1.33);
            final requestIndicatorTop =
                playerState.fullScreenState == FullScreenState.fullScreen
                    ? 52.0
                    : 8.0;
            final showRequestedBackend =
                requestedBackend != null && !isMini && !isPip;
            final retryTop = showRequestedBackend && playerState.displayControls
                ? requestIndicatorTop + indicatorLineHeight + 16
                : 0.0;

            // to allow or not dragging to adjust brightness and volume
            var canDragToAdjustDeviceSettings = screenControlsEnabled &&
                playerState.fullScreenState == FullScreenState.fullScreen &&
                !playerState.displayControls;
            final canAdjustBrightness =
                canDragToAdjustDeviceSettings && fullscreenVideo;
            // The expanded surface follows the finger until release. Its
            // legacy drag changes isMini mid-gesture, so only use its callbacks
            // for standalone/compact surfaces or a drag that began there and
            // is already in progress.
            final scopedMinimize = !isMini &&
                MinimizeDragScope.maybeOf(context) != null &&
                (context
                        .findAncestorWidgetOfExactType<MinimizeOnSwipeDown>()
                        ?.enabled ??
                    false);
            final canDragPlayer =
                playerState.fullScreenState != FullScreenState.fullScreen &&
                    !playerState.displayControls &&
                    (!scopedMinimize || isDragging);
            final watchVideo =
                videoPlayer is VideoPlayerCubit ? videoPlayer : null;
            final showLegacyActions =
                !flowWatch && !isMini && !isPip && playerState.displayControls;
            final showLegacyTimeline = !flowWatch &&
                (playerState.displayControls ||
                    playerState.justDoubleTappedSkip) &&
                !(currentlyPlaying?.liveNow ?? false);
            final captionInsets = fullscreenVideo
                ? MediaQuery.paddingOf(context)
                : EdgeInsets.zero;
            final captionController = watchVideo?.videoController;
            final captionFont = context
                .select((SettingsCubit cubit) => cubit.state.subtitleSize);
            final captionLineHeight =
                captionController?.hasActiveSubtitleTrack.value == true
                    ? MediaQuery.textScalerOf(context).scale(captionFont) * 1.4
                    : 0.0;
            final compactCaptionControls = constraints.maxHeight < 240 &&
                (captionLineHeight > 0 ||
                    watchVideo?.state.subtitleFailed == true);

            return MultiBlocListener(
              listeners: [
                BlocListener<PlayerCubit, PlayerState>(
                  listenWhen: (previous, current) =>
                      previous.mediaEvent != current.mediaEvent,
                  listener: (_, state) => cubit.onStreamEvent(state.mediaEvent),
                ),
                BlocListener<PlayerCubit, PlayerState>(
                  listenWhen: (previous, current) =>
                      _inFullscreenVideo(previous) &&
                      !_inFullscreenVideo(current),
                  listener: (_, state) => unawaited(cubit.releaseBrightness()),
                ),
                BlocListener<SettingsCubit, SettingsState>(
                  listenWhen: (previous, current) =>
                      previous.screenControls && !current.screenControls,
                  listener: (_, state) => unawaited(cubit.releaseBrightness()),
                ),
              ],
              child: _PlayerSurface(
                lockedChild: touchLocked
                    ? WatchCaptionClearance(
                        controller: watchVideo?.videoController,
                        safeInsets: captionInsets.copyWith(
                            bottom: captionInsets.bottom + 8),
                        reserveChildHeight: false,
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          child: SafeArea(
                            child: Align(
                              alignment: AlignmentDirectional.topEnd,
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: FilledButton.tonalIcon(
                                  autofocus: true,
                                  onPressed: () {
                                    setState(() => _touchLocked = false);
                                    cubit.showControls();
                                  },
                                  icon: const Icon(Icons.lock_open),
                                  label: Semantics(
                                    liveRegion: true,
                                    child:
                                        Text(locals.playerUnlockTouchControls),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    : null,
                wrapVideoGestures: flowGestures
                    ? (child) => FlowVideoGestures(
                          key: ValueKey(gestureOccurrence),
                          video: currentlyPlaying,
                          duration: playerState.duration,
                          readPosition: () => player.state.position,
                          canSeek: playerState.duration > Duration.zero &&
                              currentlyPlaying?.liveNow != true &&
                              !playerState.errored &&
                              !playerState.draggingPositionSlider &&
                              !retryingBackend,
                          toggleControls: () {
                            if (cubit.state.displayControls) {
                              cubit.hideControls();
                            } else {
                              cubit.showControls();
                            }
                          },
                          togglePlayback: () {
                            if (!player.state.isPlaying && isPausedAndDone) {
                              player.seek(Duration.zero);
                            }
                            player.togglePlaying();
                          },
                          skipChapter: hasChapterActions &&
                                  !playerState.draggingPositionSlider
                              ? (forward) =>
                                  player.skipFullscreenChapter(forward: forward)
                              : null,
                          enterFullscreen: swipeToFullscreen
                              ? () {
                                  if (_canSwipeToFullscreen(player.state)) {
                                    player.setFullScreen(
                                        FullScreenState.fullScreen,
                                        fromSwipe: true);
                                  }
                                }
                              : null,
                          exitFullscreen: centerExitsFullscreen
                              ? () => player
                                  .setFullScreen(FullScreenState.notFullScreen)
                              : null,
                          rewind: cubit.doubleTapRewind,
                          fastForward: cubit.doubleTapFastForward,
                          seek: (position) => cubit
                              .onScrubbed(position.inMilliseconds.toDouble()),
                          child: child,
                        )
                    : null,
                leftHold: flowGestures ? leftHold : VideoLeftHold.fastForward,
                holdPlayer: !touchLocked &&
                        !isMini &&
                        !isPip &&
                        isPlaying &&
                        !playerState.errored &&
                        videoPlayer is VideoPlayerCubit
                    ? videoPlayer
                    : null,
                // Keep the active recognizer until it settles even if controls
                // appear mid-drag. Disposing it would skip end/cancel entirely.
                onVerticalDragEnd: canDragPlayer
                    ? player.videoDraggedEnd
                    : isDragging
                        ? (_) => player.videoDragCancelled()
                        : null,
                // Keep vertical arena ownership even when the raw listener
                // moves the surface, so a vertical pull cannot become a seek.
                onVerticalDragUpdate: canDragPlayer
                    ? player.videoDragged
                    : scopedMinimize
                        ? (_) {}
                        : null,
                onVerticalDragStart:
                    canDragPlayer ? player.videoDragStarted : null,
                onVerticalDragCancel: canDragPlayer || isDragging
                    ? player.videoDragCancelled
                    : null,
                child: SafeArea(
                  top:
                      playerState.fullScreenState == FullScreenState.fullScreen,
                  bottom:
                      playerState.fullScreenState == FullScreenState.fullScreen,
                  left:
                      playerState.fullScreenState == FullScreenState.fullScreen,
                  right:
                      playerState.fullScreenState == FullScreenState.fullScreen,
                  child: Stack(
                    fit: StackFit.expand,
                    alignment: Alignment.topCenter,
                    children: [
                      if (!isMini && !isPip)
                        Positioned(
                            left: 0,
                            right: 0,
                            top: 0,
                            bottom: 0,
                            child: Row(
                              textDirection: centerExitsFullscreen
                                  ? TextDirection.ltr
                                  : null,
                              children: [
                                Expanded(
                                    child: GestureDetector(
                                        behavior: HitTestBehavior.translucent,
                                        onVerticalDragStart: canAdjustBrightness
                                            ? cubit.startBrightnessAdjustments
                                            : null,
                                        onVerticalDragUpdate:
                                            canAdjustBrightness
                                                ? (details) {
                                                    cubit.updateBrightness(
                                                        details, constraints);
                                                  }
                                                : null,
                                        // Outside fullscreen, let the outer
                                        // player drag recognizer own this drag.
                                        onVerticalDragEnd: playerState
                                                    .fullScreenState ==
                                                FullScreenState.fullScreen
                                            ? (_) => cubit
                                                .stopBrightnessAdjustments()
                                            : null,
                                        onVerticalDragCancel:
                                            canAdjustBrightness
                                                ? cubit
                                                    .stopBrightnessAdjustments
                                                : null,
                                        onTap: flowGestures
                                            ? null
                                            : playerState.justDoubleTappedSkip
                                                ? cubit.doubleTapRewind
                                                : playerState.displayControls
                                                    ? cubit.hideControls
                                                    : cubit.showControls,
                                        onDoubleTap: flowGestures ||
                                                playerState.justDoubleTappedSkip
                                            ? null
                                            : cubit.doubleTapRewind,
                                        child: DoubleTapButton(
                                            stepText:
                                                '-$totalRewind ${locals.secondsShortForm}',
                                            opacity: playerState
                                                .doubleTapRewindedOpacity,
                                            icon: Icons.fast_rewind))),
                                if (centerExitsFullscreen) const Spacer(),
                                Expanded(
                                    child: GestureDetector(
                                        onVerticalDragStart:
                                            canDragToAdjustDeviceSettings
                                                ? (details) {
                                                    cubit
                                                        .startVolumeAdjustments(
                                                            details);
                                                  }
                                                : null,
                                        onVerticalDragUpdate:
                                            canDragToAdjustDeviceSettings
                                                ? (details) {
                                                    cubit.updateVolume(
                                                        details, constraints);
                                                  }
                                                : null,
                                        onVerticalDragEnd: playerState
                                                    .fullScreenState ==
                                                FullScreenState.fullScreen
                                            ? (_) =>
                                                cubit.stopVolumeAdjustments()
                                            : null,
                                        onVerticalDragCancel:
                                            playerState.fullScreenState ==
                                                    FullScreenState.fullScreen
                                                ? cubit.stopVolumeAdjustments
                                                : null,
                                        onTap: flowGestures
                                            ? null
                                            : playerState.justDoubleTappedSkip
                                                ? cubit.doubleTapFastForward
                                                : playerState.displayControls
                                                    ? cubit.hideControls
                                                    : cubit.showControls,
                                        behavior: HitTestBehavior.translucent,
                                        onDoubleTap: flowGestures ||
                                                playerState.justDoubleTappedSkip
                                            ? null
                                            : cubit.doubleTapFastForward,
                                        child: DoubleTapButton(
                                          stepText:
                                              '+$totalFastForward ${locals.secondsShortForm}',
                                          opacity: playerState
                                              .doubleTapFastForwardedOpacity,
                                          icon: Icons.fast_forward,
                                        ))),
                              ],
                            )),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        top: 0,
                        child: isMini || isPip
                            ? const SizedBox.shrink()
                            : playerState.displayControls
                                ? GestureDetector(
                                    onTap: flowGestures
                                        ? null
                                        : cubit.hideControls,
                                    child: Container(
                                      decoration: flowWatch
                                          ? const BoxDecoration(
                                              gradient: LinearGradient(
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                                colors: [
                                                  Colors.black54,
                                                  Colors.black26,
                                                  Colors.black54
                                                ],
                                              ),
                                            )
                                          : const BoxDecoration(
                                              color: Color(0x66000000)),
                                    ),
                                  )
                                : const SizedBox.expand(),
                      ),
                      Positioned.fill(
                        child: CustomMultiChildLayout(
                          delegate: _WatchTransportLayout(
                            controller: captionController,
                            safeInsets: captionInsets,
                            lineHeight: captionLineHeight,
                            compact: compactCaptionControls,
                          ),
                          children: [
                            if (!isMini &&
                                !isPip &&
                                playerState.displayControls)
                              LayoutId(
                                id: _WatchTransportSlot.header,
                                child: Theme(
                                  data: Theme.of(context).copyWith(
                                    materialTapTargetSize:
                                        compactCaptionControls
                                            ? MaterialTapTargetSize.shrinkWrap
                                            : Theme.of(context)
                                                .materialTapTargetSize,
                                    iconButtonTheme: compactCaptionControls
                                        ? IconButtonThemeData(
                                            style: IconButton.styleFrom(
                                                visualDensity:
                                                    VisualDensity.compact),
                                          )
                                        : Theme.of(context).iconButtonTheme,
                                  ),
                                  child: LayoutBuilder(
                                    builder: (_, header) => Row(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (flowWatch) ...[
                                          IconButton(
                                            key: const ValueKey(
                                                'watch-minimize'),
                                            tooltip: MaterialLocalizations.of(
                                                    context)
                                                .backButtonTooltip,
                                            onPressed: player.showMiniPlayer,
                                            icon: const Icon(Icons
                                                .keyboard_arrow_down_rounded),
                                          ),
                                          const Spacer(),
                                        ],
                                        if (playerState.fullScreenState ==
                                            FullScreenState.fullScreen)
                                          Expanded(
                                              child: Container(
                                            height: kMinInteractiveDimension,
                                            alignment: AlignmentDirectional
                                                .centerStart,
                                            padding: const EdgeInsetsDirectional
                                                .only(start: 8.0),
                                            child: Text(
                                              videoTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: textTheme.bodyMedium
                                                  ?.copyWith(
                                                      color: Colors.white
                                                          .withValues(
                                                              alpha: 0.8)),
                                            ),
                                          )),
                                        ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxWidth: max(
                                                0,
                                                header.maxWidth -
                                                    (flowWatch
                                                        ? kMinInteractiveDimension
                                                        : 0)),
                                          ),
                                          child: Wrap(
                                            alignment: WrapAlignment.end,
                                            crossAxisAlignment:
                                                WrapCrossAlignment.center,
                                            children: [
                                              if (canCycleVideoDisplay)
                                                VideoDisplayModeCycleButton(
                                                  key: const ValueKey(
                                                      'player-video-display-cycle'),
                                                  settings: player.settings,
                                                  compact:
                                                      compactCaptionControls,
                                                  onInteract: cubit
                                                      .hideControlsDebounce,
                                                ),
                                              if (canLockTouch)
                                                IconButton(
                                                  tooltip: locals
                                                      .playerLockTouchControls,
                                                  onPressed: playerState
                                                          .draggingPositionSlider
                                                      ? null
                                                      : () =>
                                                          _lockTouchControls(
                                                              player, cubit),
                                                  icon: const Icon(Icons.lock),
                                                ),
                                              RemoteControlButton(
                                                  watchOutput: true,
                                                  player: player),
                                              if (zoom != null)
                                                ListenableBuilder(
                                                  listenable: zoom,
                                                  builder: (context, child) =>
                                                      zoom.scale > 1
                                                          ? IconButton(
                                                              tooltip: locals
                                                                  .resetVideoZoom,
                                                              onPressed:
                                                                  zoom.reset,
                                                              icon: const Icon(Icons
                                                                  .zoom_out_map),
                                                            )
                                                          : const SizedBox
                                                              .shrink(),
                                                ),
                                              IconButton(
                                                  onPressed: () =>
                                                      player.enterPip(),
                                                  icon: const Icon(Icons
                                                      .picture_in_picture)),
                                              IconButton(
                                                  tooltip:
                                                      MaterialLocalizations.of(
                                                              context)
                                                          .showMenuTooltip,
                                                  onPressed: () =>
                                                      showOptionMenu(
                                                          context, playerState),
                                                  icon: const Icon(
                                                      Icons.more_vert)),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (!isMini &&
                                !isPip &&
                                playerState.displayControls &&
                                !playerState.draggingPositionSlider)
                              LayoutId(
                                id: _WatchTransportSlot.center,
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    if (hasQueue)
                                      IconButton(
                                          onPressed: () {
                                            player.playPrevious();
                                            cubit.removeError();
                                            cubit.hideControlsDebounce();
                                          },
                                          icon: const Icon(
                                            Icons.skip_previous,
                                            size: 20,
                                          )),
                                    IconButton(
                                        onPressed: () => player.rewind(),
                                        icon: const Icon(
                                          Icons.fast_rewind,
                                          size: 30,
                                        )),
                                    IconButton(
                                      style: flowWatch
                                          ? IconButton.styleFrom(
                                              backgroundColor: Colors.black45,
                                              foregroundColor: Colors.white,
                                              minimumSize: Size.square(
                                                  compactCaptionControls
                                                      ? 48
                                                      : 60),
                                            )
                                          : null,
                                      onPressed: () {
                                        if (isPlaying) {
                                          player.pause();
                                        } else if (isPausedAndDone) {
                                          player.seek(Duration.zero);
                                          player.play();
                                        } else {
                                          player.play();
                                        }
                                      },
                                      icon: Icon(
                                          isPlaying
                                              ? Icons.pause
                                              : isPausedAndDone
                                                  ? Icons.refresh
                                                  : Icons.play_arrow,
                                          size: compactCaptionControls
                                              ? 32
                                              : flowWatch
                                                  ? 38
                                                  : 55),
                                    ),
                                    IconButton(
                                        onPressed: () => player.fastForward(),
                                        icon: const Icon(
                                          Icons.fast_forward,
                                          size: 30,
                                        )),
                                    if (hasQueue)
                                      IconButton(
                                          onPressed: () {
                                            player.playNext();
                                            cubit.removeError();
                                            cubit.hideControlsDebounce();
                                          },
                                          icon: const Icon(
                                            Icons.skip_next,
                                            size: 20,
                                          )),
                                  ],
                                ),
                              ),
                            LayoutId(
                              id: _WatchTransportSlot.bottom,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (watchVideo != null &&
                                      !isPip &&
                                      constraints.maxWidth >= 280 &&
                                      constraints.maxHeight >= 100)
                                    SubtitleFailureNotice(
                                        player: watchVideo,
                                        compact: compactCaptionControls),
                                  if (flowWatch && !isMini && !isPip)
                                    FlowWatchTransport(
                                      position: playerState.position,
                                      duration: playerState.duration,
                                      buffer: playerState.buffer,
                                      sponsorIntervals: context.select(
                                        (PlayerCubit cubit) =>
                                            cubit.state.sponsorSegments,
                                      ),
                                      showActions: playerState.displayControls,
                                      showTime: playerState
                                              .justDoubleTappedSkip ||
                                          playerState.draggingPositionSlider,
                                      isLive: currentlyPlaying.liveNow == true,
                                      muted: playerState.muted,
                                      onToggleMute: () {
                                        player.setMuted(!playerState.muted);
                                        cubit.hideControlsDebounce();
                                      },
                                      onFullscreen: () => player.setFullScreen(
                                          FullScreenState.fullScreen),
                                      onInteract: cubit.hideControlsDebounce,
                                      onScrub: cubit.onScrubDrag,
                                      onScrubFinished: cubit.onScrubbed,
                                    ),
                                  if (showLegacyActions || showLegacyTimeline)
                                    Stack(
                                      alignment: Alignment.bottomCenter,
                                      children: [
                                        if (showLegacyActions)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                bottom: 15),
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                if (hasChapterActions) ...[
                                                  if (hasOfflineChapters)
                                                    IconButton(
                                                      key: const ValueKey(
                                                          'watch-open-chapters'),
                                                      tooltip:
                                                          locals.videoChapters,
                                                      icon: const Icon(Icons
                                                          .segment_rounded),
                                                      onPressed: () =>
                                                          WatchChapterList
                                                              .showOffline(
                                                                  context),
                                                    ),
                                                  IconButton(
                                                    tooltip:
                                                        locals.previousChapter,
                                                    onPressed: chapterActions
                                                            .previous
                                                        ? () =>
                                                            skipChapter(false)
                                                        : null,
                                                    icon: const Icon(
                                                        Icons.skip_previous),
                                                  ),
                                                  IconButton(
                                                    tooltip: locals.nextChapter,
                                                    onPressed: chapterActions
                                                            .next
                                                        ? () =>
                                                            skipChapter(true)
                                                        : null,
                                                    icon: const Icon(
                                                        Icons.skip_next),
                                                  ),
                                                  const Spacer(),
                                                ],
                                                playerState.muted
                                                    ? IconButton(
                                                        onPressed: () {
                                                          player
                                                              .setMuted(false);
                                                          cubit
                                                              .hideControlsDebounce();
                                                        },
                                                        icon: const Icon(
                                                            Icons.volume_off))
                                                    : IconButton(
                                                        onPressed: () {
                                                          player.setMuted(true);
                                                          cubit
                                                              .hideControlsDebounce();
                                                        },
                                                        icon: const Icon(
                                                            Icons.volume_up)),
                                                switch (playerState
                                                    .fullScreenState) {
                                                  FullScreenState.fullScreen =>
                                                    IconButton(
                                                        onPressed: () => player
                                                            .setFullScreen(
                                                                FullScreenState
                                                                    .notFullScreen),
                                                        icon: const Icon(Icons
                                                            .fullscreen_exit)),
                                                  FullScreenState
                                                        .notFullScreen =>
                                                    IconButton(
                                                        onPressed: () => player
                                                            .setFullScreen(
                                                                FullScreenState
                                                                    .fullScreen),
                                                        icon: const Icon(
                                                            Icons.fullscreen)),
                                                }
                                              ],
                                            ),
                                          ),
                                        if (showLegacyTimeline)
                                          Container(
                                            decoration: playerState
                                                    .justDoubleTappedSkip
                                                ? BoxDecoration(
                                                    gradient: LinearGradient(
                                                        begin: Alignment
                                                            .bottomCenter,
                                                        end:
                                                            Alignment.topCenter,
                                                        colors: [
                                                        Colors.black.withValues(
                                                            alpha: 1),
                                                        Colors.black.withValues(
                                                            alpha: 0)
                                                      ]))
                                                : null,
                                            child: Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 16.0, right: 8),
                                                child: Row(
                                                  children: [
                                                    Expanded(
                                                      child: SizedBox(
                                                          height: 25,
                                                          child: Slider(
                                                            min: 0,
                                                            value: min(
                                                                playerState
                                                                    .position
                                                                    .inMilliseconds
                                                                    .toDouble(),
                                                                playerState
                                                                    .duration
                                                                    .inMilliseconds
                                                                    .toDouble()),
                                                            max: playerState
                                                                .duration
                                                                .inMilliseconds
                                                                .toDouble(),
                                                            secondaryTrackValue: min(
                                                                playerState
                                                                    .buffer
                                                                    .inMilliseconds
                                                                    .toDouble(),
                                                                playerState
                                                                    .duration
                                                                    .inMilliseconds
                                                                    .toDouble()),
                                                            onChangeStart: cubit
                                                                .onScrubDrag,
                                                            onChangeEnd: cubit
                                                                .onScrubbed,
                                                            onChanged: cubit
                                                                .onScrubDrag,
                                                          )),
                                                    ),
                                                    Text(
                                                      '${prettyDurationCustom(playerState.position)} / ${prettyDurationCustom(playerState.duration)}',
                                                      style: textTheme.bodySmall
                                                          ?.copyWith(
                                                              color:
                                                                  Colors.white),
                                                    ),
                                                  ],
                                                )),
                                          ),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!isMini &&
                          !isPip &&
                          playerState.draggingPositionSlider &&
                          !(currentlyPlaying?.liveNow ?? false))
                        Positioned(
                          bottom: 48,
                          left: 0,
                          right: 0,
                          child: Center(
                              child: SeekPreview(
                            video: currentlyPlaying,
                            position: playerState.position,
                            duration: playerState.duration,
                            width: min(320, constraints.maxWidth * 0.8),
                          )),
                        ),
                      if (playerState.buffering &&
                          recovery == null &&
                          !retryingMetadata)
                        const Center(
                          child: FractionallySizedBox(
                            heightFactor: 0.3,
                            child: AspectRatio(
                                aspectRatio: 1,
                                child: MotionLoadingIndicator(
                                    child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ))),
                          ),
                        ),
                      // show icon when sleep is enabled or not
                      MotionAnimation(
                          builder: (context, controller) => Positioned(
                                  right: 20,
                                  bottom: 20,
                                  child: Icon(hasTimer
                                      ? Icons.bedtime_outlined
                                      : Icons.bedtime_off_outlined))
                              .animate(
                                  controller: controller,
                                  target: hasTimer ? 1 : 0)
                              .fadeIn(
                                  duration: AppMotion.fadeDuration(context),
                                  curve: animationCurve)
                              .slideY(
                                  duration: AppMotion.duration(context),
                                  curve: animationCurve,
                                  begin: 2,
                                  end: 0)
                              .fadeOut(
                                  delay: const Duration(seconds: 3),
                                  duration: AppMotion.fadeDuration(context),
                                  curve: animationCurve)
                              .slideY(
                                  delay: const Duration(seconds: 3),
                                  duration: AppMotion.duration(context),
                                  curve: animationCurve,
                                  begin: 0,
                                  end: 2)),

                      Positioned(
                              top: constraints.maxHeight * 0.15,
                              bottom: constraints.maxHeight * 0.15,
                              right: 20,
                              child: SystemSettingsSlider(
                                  type: SystemSliderType.brightness,
                                  value: playerState.systemBrightness))
                          .animate(
                            target: playerState.showBrightnessSlider ? 1 : 0,
                          )
                          .slideX(
                              begin: 2,
                              end: 0,
                              duration: AppMotion.duration(
                                  context, animationDuration ~/ 2),
                              curve: animationCurve)
                          .fade(
                              begin: 0,
                              end: 1,
                              duration: AppMotion.fadeDuration(
                                  context, animationDuration * 0.75),
                              curve: animationCurve),
                      Positioned(
                              top: constraints.maxHeight * 0.15,
                              bottom: constraints.maxHeight * 0.15,
                              left: 20,
                              child: SystemSettingsSlider(
                                  type: SystemSliderType.volume,
                                  value: playerState.systemVolume))
                          .animate(
                            target: playerState.showVolumeSlider ? 1 : 0,
                          )
                          .slideX(
                              begin: -2,
                              end: 0,
                              duration: AppMotion.duration(
                                  context, animationDuration ~/ 2),
                              curve: animationCurve)
                          .fade(
                              begin: 0,
                              end: 1,
                              duration: AppMotion.fadeDuration(
                                  context, animationDuration * 0.75),
                              curve: animationCurve),
                      if (!isMini &&
                          !isPip &&
                          !playerState.errored &&
                          !failedRecovery &&
                          failureReason == null)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: playerState.displayControls
                              ? max(48.0, retryTop)
                              : 0,
                          child: const Center(child: SponsorSkipNoticeView()),
                        ),
                      // Recovery status stays visible when the controls fade.
                      if (recovery != null && !failedRecovery)
                        Positioned.fill(
                          top: retryTop,
                          child: BackendRecoveryNotice(
                            recovery: recovery,
                            compact: isMini || isPip,
                          ),
                        ),
                      if (failedRecovery ||
                          (recovery == null &&
                              (playerState.errored ||
                                  failureReason != null ||
                                  recordingFailure != null)))
                        Positioned.fill(
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: 0.8),
                            child: Center(
                              child: isMini || isPip
                                  ? const Icon(Icons.error_outline,
                                      color: Colors.white)
                                  : SingleChildScrollView(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 36),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Semantics(
                                            liveRegion: true,
                                            child: Text(
                                              playbackFailureText(
                                                  locals, failureReason,
                                                  recovery: recovery,
                                                  failure: recordingFailure),
                                              style: const TextStyle(
                                                  color: Colors.white),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          Wrap(
                                            alignment: WrapAlignment.center,
                                            children: [
                                              TextButton.icon(
                                                onPressed: () {
                                                  cubit.removeError();
                                                  player.retryCurrentVideo();
                                                },
                                                icon: const Icon(Icons.refresh),
                                                label: Text(locals.retry),
                                              ),
                                              if (canChooseInstance)
                                                TextButton.icon(
                                                  key: const ValueKey(
                                                      'player-instance-error-open'),
                                                  onPressed: () =>
                                                      showPlayerInstancePicker(
                                                          context,
                                                          player: player),
                                                  icon: const Icon(
                                                      Icons.language),
                                                  label: Text(recordingFailure
                                                              ?.offersNadekoInstanceChoice ==
                                                          true
                                                      ? locals.chooseInstance
                                                      : locals
                                                          .switchPlaybackInstance),
                                                ),
                                              if (recordingFailure != null) ...[
                                                if (recordingFailure.watchBackup
                                                    case final backup?)
                                                  TextButton.icon(
                                                    onPressed: () {
                                                      cubit.removeError();
                                                      player
                                                          .tryWatchRecordingBackup(
                                                              recordingFailure);
                                                    },
                                                    icon: const Icon(
                                                        Icons.dns_outlined),
                                                    label: Text(
                                                        recordingBackupActionLabel(
                                                            locals,
                                                            backup.target)),
                                                  ),
                                                RecordingFailureDetailsButton(
                                                    failure: recordingFailure),
                                                RecordingMediaHostButton(
                                                    failure: recordingFailure),
                                                RecordingConnectionActionButton(
                                                    failure: recordingFailure),
                                              ],
                                              if (canChooseBackend)
                                                TextButton.icon(
                                                  key: const ValueKey(
                                                      'player-backend-error-open'),
                                                  onPressed: () =>
                                                      showPlayerBackendPicker(
                                                          context,
                                                          player: player),
                                                  icon: const Icon(
                                                      Icons.dns_outlined),
                                                  label: Text(
                                                      locals.backendChoose),
                                                ),
                                              if (currentlyPlaying != null)
                                                TextButton.icon(
                                                  onPressed: () =>
                                                      AddServerScreen
                                                          .showConnectionHelp(
                                                    context,
                                                    failedInstance:
                                                        recordingFailure
                                                                ?.instance ??
                                                            currentlyPlaying
                                                                .playbackConnection
                                                                ?.server ??
                                                            requestedBackend
                                                                ?.server,
                                                  ),
                                                  icon: const Icon(
                                                      Icons.wifi_find),
                                                  label: Text(
                                                      locals.connectionHelp),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                            ),
                          ),
                        ),
                      if (showRequestedBackend)
                        Positioned(
                          left: flowWatch ? 54 : 8,
                          right: 152,
                          top: requestIndicatorTop,
                          // Request details belong to the controls. Recovery
                          // notices above retain their independent lifetime.
                          child: ExcludeSemantics(
                            excluding: !playerState.displayControls,
                            child: AnimatedOpacity(
                              opacity: playerState.displayControls ? 1 : 0,
                              duration: AppMotion.fadeDuration(context),
                              child: BackendRequestIndicator(
                                playback: requestedBackend,
                                overlay: true,
                                compact: flowWatch || retryingBackend,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

enum _WatchTransportSlot { header, center, bottom }

class _WatchTransportLayout extends MultiChildLayoutDelegate {
  _WatchTransportLayout({
    required this.controller,
    required this.safeInsets,
    required this.lineHeight,
    required this.compact,
  });

  final BetterPlayerController? controller;
  final EdgeInsets safeInsets;
  final double lineHeight;
  final bool compact;

  @override
  void performLayout(Size size) {
    final width = BoxConstraints.tightFor(width: size.width);
    final bottom = layoutChild(
        _WatchTransportSlot.bottom, width.copyWith(maxHeight: size.height));
    final bottomTop = size.height - bottom.height;
    positionChild(_WatchTransportSlot.bottom, Offset(0, bottomTop));
    var headerBottom = 0.0;
    if (hasChild(_WatchTransportSlot.header)) {
      final header = layoutChild(
          _WatchTransportSlot.header, width.copyWith(maxHeight: bottomTop));
      positionChild(_WatchTransportSlot.header, Offset.zero);
      headerBottom = header.height;
    }
    final gap = compact ? 4.0 : 8.0;
    var captionTop = headerBottom;
    if (hasChild(_WatchTransportSlot.center)) {
      final available = max(0.0, bottomTop - headerBottom);
      // Reserve two caption lines without changing positions from cue to cue.
      final captionRoom = lineHeight == 0
          ? 0.0
          : min(2 * lineHeight + gap, max(0.0, available - 44));
      final center = layoutChild(_WatchTransportSlot.center,
          width.copyWith(maxHeight: available - captionRoom));
      final top = max(
          headerBottom,
          min((size.height - center.height) / 2,
              bottomTop - captionRoom - center.height));
      positionChild(_WatchTransportSlot.center, Offset(0, top));
      captionTop = top + center.height;
    }
    final player = controller;
    final insets = safeInsets.copyWith(
        top: safeInsets.top + captionTop,
        bottom: safeInsets.bottom + bottom.height + gap);
    if (player != null && player.subtitleControlInsets.value != insets) {
      // The caption drawer is a sibling and may only rebuild after layout.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        player.setSubtitleControlInsets(insets);
      });
    }
  }

  @override
  bool shouldRelayout(_WatchTransportLayout oldDelegate) =>
      controller != oldDelegate.controller ||
      safeInsets != oldDelegate.safeInsets ||
      lineHeight != oldDelegate.lineHeight ||
      compact != oldDelegate.compact;
}

class _PlayerSurface extends StatefulWidget {
  const _PlayerSurface({
    required this.lockedChild,
    required this.wrapVideoGestures,
    required this.holdPlayer,
    required this.leftHold,
    required this.onVerticalDragStart,
    required this.onVerticalDragUpdate,
    required this.onVerticalDragEnd,
    required this.onVerticalDragCancel,
    required this.child,
  });

  final Widget? lockedChild;
  final Widget Function(Widget)? wrapVideoGestures;
  final VideoPlayerCubit? holdPlayer;
  final VideoLeftHold leftHold;
  final GestureDragStartCallback? onVerticalDragStart;
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;
  final GestureDragCancelCallback? onVerticalDragCancel;
  final Widget child;

  @override
  State<_PlayerSurface> createState() => _PlayerSurfaceState();
}

class _PlayerSurfaceState extends State<_PlayerSurface> {
  ({
    VoidCallback release,
    VoidCallback cancel,
    bool left,
    double? rewindRate,
  })? _hold;

  bool _holdsLeft(Offset position) => position.dx < context.size!.width / 3;

  void _startHold(LongPressStartDetails details) {
    final left = _holdsLeft(details.localPosition);
    final mode = left ? widget.leftHold : VideoLeftHold.fastForward;
    if (mode == VideoLeftHold.off) return;
    final rewindRate = mode.rewindRate;
    var ended = false;
    VoidCallback? release;
    void onEnded() {
      ended = true;
      if (mounted && release != null && identical(_hold?.release, release)) {
        setState(() => _hold = null);
      }
    }

    final player = widget.holdPlayer;
    final ({VoidCallback release, VoidCallback cancel})? callbacks;
    if (rewindRate == null) {
      final stop = player?.startSpeedBoost(onEnded: onEnded);
      callbacks = stop == null ? null : (release: stop, cancel: stop);
    } else {
      callbacks = player?.startRewindHold(rate: rewindRate, onEnded: onEnded);
    }
    if (callbacks case (release: final onRelease, cancel: final onCancel)
        when !ended) {
      release = onRelease;
      setState(() => _hold = (
            release: onRelease,
            cancel: onCancel,
            left: left,
            rewindRate: rewindRate,
          ));
    }
  }

  void _stopHold({required bool canceled}) {
    final hold = _hold;
    _hold = null;
    if (canceled) {
      hold?.cancel();
    } else {
      hold?.release();
    }
  }

  void _endHold() {
    if (_hold != null) setState(() => _stopHold(canceled: false));
  }

  void _cancelHold() {
    if (_hold != null) setState(() => _stopHold(canceled: true));
  }

  @override
  void didUpdateWidget(covariant _PlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.holdPlayer != oldWidget.holdPlayer ||
        (_hold?.left == true && widget.leftHold != oldWidget.leftHold)) {
      _stopHold(canceled: true);
    }
  }

  @override
  void dispose() {
    _stopHold(canceled: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Replacing the surface drops pending gestures as well as new input.
    if (widget.lockedChild case final lockedChild?) return lockedChild;

    // Keep the recognizer above the overlays so auto-hide cannot end the hold.
    final canHold = widget.holdPlayer != null;
    final hold = _hold;
    final rewindRate = hold?.rewindRate;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: {
        if (canHold)
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            // A deliberate hold should respond sooner than the platform's
            // 500 ms context-menu gesture, without stealing taps or drags.
            () => LongPressGestureRecognizer(
                duration: const Duration(milliseconds: 200)),
            (recognizer) => recognizer
              ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
              ..onLongPressDown = (details) {
                final width = context.size!.width;
                final point = details.localPosition;
                final left = _holdsLeft(point);
                // Keep center taps and gestures on a disabled side available.
                if ((!left && point.dx <= width * 2 / 3) ||
                    (left && widget.leftHold == VideoLeftHold.off)) {
                  recognizer.resolve(GestureDisposition.rejected);
                }
              }
              ..onLongPressStart = _startHold
              ..onLongPressUp = _endHold
              ..onLongPressCancel = _cancelHold,
          ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: widget.onVerticalDragStart,
        onVerticalDragUpdate: widget.onVerticalDragUpdate,
        onVerticalDragEnd: widget.onVerticalDragEnd,
        onVerticalDragCancel: widget.onVerticalDragCancel,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            widget.wrapVideoGestures?.call(widget.child) ?? widget.child,
            if (hold != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Align(
                    alignment: const Alignment(0, -0.55),
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.all(Radius.circular(20)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        child: DefaultTextStyle(
                          style: const TextStyle(color: Colors.white),
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 10,
                            children: [
                              Text(rewindRate == null
                                  ? '2×'
                                  : AppLocalizations.of(context)!
                                      .videoRewindHoldIndicator(
                                          MaterialLocalizations.of(context)
                                              .formatDecimal(
                                                  rewindRate.toInt()))),
                              if (rewindRate != null)
                                BlocSelector<PlayerCubit, PlayerState, int>(
                                  selector: (state) => state.position.inSeconds,
                                  builder: (context, seconds) => Text(
                                      prettyDurationCustom(
                                          Duration(seconds: seconds))),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class DoubleTapButton extends StatelessWidget {
  final double opacity;
  final IconData icon;
  final String stepText;

  const DoubleTapButton(
      {super.key,
      required this.opacity,
      required this.icon,
      required this.stepText});

  @override
  Widget build(BuildContext context) {
    var textTheme = Theme.of(context).textTheme;
    return AnimatedContainer(
      curve: Curves.easeInOutQuad,
      margin: EdgeInsets.all(opacity == 1 ? 50 : 0),
      decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: opacity == 1 ? 0.3 : 0),
          shape: BoxShape.circle),
      duration: AppMotion.duration(context, const Duration(milliseconds: 150)),
      height: double.infinity,
      child: AnimatedOpacity(
        opacity: opacity,
        duration: AppMotion.fadeDuration(
            context, Duration(milliseconds: opacity == 1 ? 150 : 500)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 50,
            ),
            Text(
              stepText,
              style: textTheme.bodySmall
                  ?.copyWith(color: Colors.white.withValues(alpha: 0.8)),
            )
          ],
        ),
      ),
    );
  }
}
