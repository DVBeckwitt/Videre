import 'package:clipious/utils/motion.dart';
import 'package:clipious/player/views/components/playlist_loading_notice.dart';
import 'package:clipious/player/states/tv_player_controls.dart';
import 'package:clipious/player/views/components/remote_control.dart';
import 'package:clipious/player/views/components/seek_preview.dart';
import 'package:clipious/player/views/components/watch_chapter_markers.dart';
import 'package:clipious/player/views/components/sponsor_skip_notice.dart';
import 'package:clipious/player/views/components/video_display_mode_controls.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/player/views/components/player_backend_picker.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/components/backend_request_indicator.dart';
import 'package:clipious/player/views/tv/components/player_settings.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:clipious/videos/views/components/watch_chapter_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../../utils.dart';
import '../../../models/playback_queue.dart';
import '../../../states/player.dart';
import '../../../states/video_player.dart';
import '../../components/playback_instance_control.dart';
import '../../components/watch_caption_clearance.dart';

class TvPlayerControls extends StatefulWidget {
  final VideoPlayerCubit? videoPlayer;

  const TvPlayerControls({super.key, this.videoPlayer});

  @override
  State<TvPlayerControls> createState() => _TvPlayerControlsState();
}

class _TvPlayerControlsState extends State<TvPlayerControls> {
  final _titleInstanceFocus = FocusNode(debugLabel: 'Watch playback instance');
  final _transportFocus = FocusScopeNode(debugLabel: 'Watch transport');
  final _replayFocus = FocusNode(debugLabel: 'SponsorBlock Play once');
  final _dismissSponsorFocus =
      FocusNode(debugLabel: 'Close SponsorBlock notice');

  @override
  void dispose() {
    _titleInstanceFocus.dispose();
    _transportFocus.dispose();
    _replayFocus.dispose();
    _dismissSponsorFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    TextTheme textTheme = Theme.of(context).textTheme;
    var locals = AppLocalizations.of(context)!;
    var player = context.read<PlayerCubit>();
    return BlocProvider(
      create: (context) =>
          TvPlayerControlsCubit(const TvPlayerControlsState(), player),
      child: BlocBuilder<TvPlayerControlsCubit, TvPlayerControlsState>(
        builder: (context, playerState) {
          var cubit = context.read<TvPlayerControlsCubit>();
          var currentlyPlaying = context
              .select((PlayerCubit value) => value.state.currentlyPlaying);
          final showSkip = context
              .select((PlayerCubit value) => value.state.videos.length > 1);
          var isPlaying =
              context.select((PlayerCubit value) => value.state.isPlaying);
          final visible = playerState.controlsOpacity > 0;
          final duration = context.select(
                  (PlayerCubit value) => visible ? value.duration : null) ??
              player.duration;
          final failureReason = context
              .select((PlayerCubit value) => value.playbackFailureReason);
          final recordingFailure = context
              .select((PlayerCubit cubit) => cubit.recordingPlaybackFailure);
          final errored = context.select(
              (PlayerCubit value) => value.playbackStatus == MediaState.error);
          final recovery = context
              .select((PlayerCubit cubit) => cubit.state.backendRecovery);
          final failedRecovery = recovery?.phase == BackendRecoveryPhase.failed;
          final timelineVisible = visible &&
              !playerState.showSettings &&
              !playerState.showQueue &&
              !errored &&
              recovery == null;
          final chapters = context.select((PlayerCubit player) =>
              timelineVisible && player.canOpenWatchChapters
                  ? player.watchChapters
                  : const <VideoChapter>[]);
          final preview = context.select((PlayerCubit _) =>
              timelineVisible && currentlyPlaying?.liveNow != true
                  ? cubit.currentSeekPreview
                  : null);
          final timelineWidth =
              MediaQuery.sizeOf(context).width - 2 * TvOverscan.horizontal;
          final showTitleInstance =
              playerState.displayControls && !errored && !failedRecovery;
          final canChooseBackend = context.select(
              (PlayerCubit cubit) => canChoosePlayerBackend(cubit.state));
          final canChooseInstance = context
              .select((PlayerCubit cubit) => cubit.canChangePlaybackInstance);
          final requestedBackend = context
              .select((PlayerCubit cubit) => cubit.state.requestedBackend);
          final backendIndicatorOpacity =
              playerState.showSettings || playerState.showQueue
                  ? 0.0
                  : playerState.controlsOpacity;
          final backendIndicator = requestedBackend == null
              ? null
              : ExcludeSemantics(
                  excluding: backendIndicatorOpacity == 0,
                  child: AnimatedOpacity(
                    opacity: backendIndicatorOpacity,
                    duration: AppMotion.fadeDuration(context),
                    child: BackendRequestIndicator(
                      playback: requestedBackend,
                      overlay: true,
                    ),
                  ),
                );

          return BlocListener<PlayerCubit, PlayerState>(
            listenWhen: (previous, current) =>
                previous.mediaEvent != current.mediaEvent,
            listener: (BuildContext context, state) {
              cubit.onStreamEvent(state.mediaEvent);
            },
            child: Focus(
              autofocus: true,
              onFocusChange: (focused) {
                if (!focused) cubit.cancelSeekPress();
              },
              onKeyEvent: failedRecovery || (recovery == null && errored)
                  ? null
                  : (node, event) {
                      // The timeline normally handles the remote itself.
                      // Let Up reach the notice without opening transport.
                      // A detached node would queue focus for the next notice.
                      if (!playerState.displayControls &&
                          !playerState.showQueue &&
                          !playerState.showSettings &&
                          event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.arrowUp) {
                        if (_replayFocus.parent != null) {
                          _replayFocus.requestFocus();
                          return KeyEventResult.handled;
                        }
                        if ((node.hasPrimaryFocus ||
                                _transportFocus.hasPrimaryFocus) &&
                            !event.synthesized &&
                            player.canOpenWatchChapters) {
                          cubit.showChapterList(() =>
                              WatchChapterList.showCurrent(context, tv: true));
                          return KeyEventResult.handled;
                        }
                      }
                      if (_titleInstanceFocus.hasFocus &&
                          event.logicalKey == LogicalKeyboardKey.arrowDown) {
                        if (event is KeyDownEvent) {
                          _transportFocus.requestFocus();
                          cubit.showUi();
                        }
                        return KeyEventResult.handled;
                      }
                      if (_replayFocus.hasFocus ||
                          _dismissSponsorFocus.hasFocus) {
                        final key = event.logicalKey;
                        if (key == LogicalKeyboardKey.arrowDown) {
                          if (event is KeyDownEvent) node.requestFocus();
                          return KeyEventResult.handled;
                        }
                        if (key == LogicalKeyboardKey.arrowLeft ||
                            key == LogicalKeyboardKey.arrowRight) {
                          if (event is KeyDownEvent) {
                            final towardDismiss =
                                Directionality.of(context) == TextDirection.ltr
                                    ? LogicalKeyboardKey.arrowRight
                                    : LogicalKeyboardKey.arrowLeft;
                            (key == towardDismiss
                                    ? _dismissSponsorFocus
                                    : _replayFocus)
                                .requestFocus();
                          }
                          return KeyEventResult.handled;
                        }
                      }
                      return cubit.handleRemoteEvents(node, event);
                    },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: AnimatedOpacity(
                      opacity: playerState.controlsOpacity,
                      duration: AppMotion.fadeDuration(context),
                      child: Container(
                        decoration: BoxDecoration(
                            gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                              Colors.black.withValues(alpha: 1),
                              Colors.black.withValues(alpha: 0),
                              Colors.black.withValues(alpha: 1)
                            ])),
                      ),
                    ),
                  ),
                  Positioned(
                      child: TvOverscan(
                    child: playerState.showSettings
                        ? const TvPlayerSettings()
                        : const SizedBox.shrink(),
                  )),
                  Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: playerState.showSettings
                          ? const SizedBox.shrink()
                          : AnimatedOpacity(
                              opacity: playerState.controlsOpacity,
                              duration: AppMotion.fadeDuration(context),
                              child: TvOverscan(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      currentlyPlaying?.title ?? '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.headlineLarge
                                          ?.copyWith(color: Colors.white),
                                    ),
                                    Visibility(
                                      visible: showTitleInstance,
                                      maintainState: true,
                                      child: Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: PlaybackInstanceButton(
                                          key: const ValueKey(
                                              'tv-watch-instance-quick'),
                                          focusNode: _titleInstanceFocus,
                                        ),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.only(top: 16.0),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          WatchArtworkScope(
                                            video: currentlyPlaying,
                                            child: ChannelAvatar(
                                              name: currentlyPlaying?.author ??
                                                  '',
                                              images: currentlyPlaying
                                                  ?.authorThumbnails,
                                              size: 40,
                                            ),
                                          ),
                                          Flexible(
                                            child: Padding(
                                              padding:
                                                  const EdgeInsetsDirectional
                                                      .only(start: 8, end: 20),
                                              child: Text(
                                                currentlyPlaying?.author ?? '',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: textTheme.headlineSmall
                                                    ?.copyWith(
                                                        color: Colors.white),
                                              ),
                                            ),
                                          )
                                        ],
                                      ),
                                    )
                                  ],
                                ),
                              ),
                            )),
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: AnimatedOpacity(
                      opacity: playerState.controlsOpacity,
                      duration: AppMotion.fadeDuration(context),
                      child: FocusScope(
                        node: _transportFocus,
                        skipTraversal: !playerState.displayControls,
                        child: WatchCaptionClearance(
                          controller: widget.videoPlayer?.videoController,
                          reserveChildHeight: playerState.displayControls,
                          padding: const EdgeInsets.symmetric(
                            vertical: TvOverscan.vertical,
                            horizontal: TvOverscan.horizontal,
                          ),
                          safeInsets: EdgeInsets.only(
                            left: TvOverscan.horizontal,
                            right: TvOverscan.horizontal,
                            bottom: 8 +
                                (playerState.displayControls
                                    ? 0
                                    : TvOverscan.vertical),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              if (preview != null)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: SeekPreview(
                                    video: currentlyPlaying,
                                    position: preview,
                                    duration: duration,
                                    chapterTitle:
                                        _chapterAt(chapters, preview)?.title,
                                    width:
                                        playerState.displayControls ? 320 : 480,
                                  ),
                                ),
                              if (playerState.displayControls &&
                                  backendIndicator != null)
                                backendIndicator,
                              playerState.displayControls
                                  ? Padding(
                                      key: const ValueKey('tv-watch-transport'),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8.0, vertical: 16),
                                      child: _TvTransportControls(
                                        onFocusTitle: showTitleInstance
                                            ? () {
                                                _titleInstanceFocus
                                                    .requestFocus();
                                                cubit.showUi();
                                              }
                                            : null,
                                        isPlaying: isPlaying,
                                        showSkip: showSkip,
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.start,
                                children: [
                                  if (playerState.displayControls &&
                                      chapters.isNotEmpty &&
                                      player.state.offlineCurrentlyPlaying ==
                                          null)
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                          maxWidth: timelineWidth / 3),
                                      child: Padding(
                                        padding:
                                            const EdgeInsetsDirectional.only(
                                                end: 12),
                                        child:
                                            _openChaptersButton(context, cubit),
                                      ),
                                    ),
                                  (currentlyPlaying?.liveNow ?? false)
                                      ? Container(
                                          decoration: BoxDecoration(
                                            color: Colors.red,
                                            borderRadius:
                                                BorderRadius.circular(30),
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8.0, vertical: 2),
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: [
                                                const Icon(
                                                  Icons.podcasts,
                                                  size: 15,
                                                ),
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          left: 8.0),
                                                  child: Text(
                                                    locals.streamIsLive,
                                                    style: textTheme.bodyLarge,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        )
                                      : Expanded(
                                          child: _TvProgress(
                                            key: ValueKey(visible),
                                            visible: visible,
                                            duration: duration,
                                            chapters: chapters,
                                            showCurrent: preview == null,
                                          ),
                                        ),
                                  if (!(currentlyPlaying?.liveNow ?? false))
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(left: 16.0),
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: timelineWidth / 2,
                                        ),
                                        child: Builder(builder: (context) {
                                          context.select((PlayerCubit p) =>
                                              visible
                                                  ? p.state.position.inSeconds
                                                  : null);
                                          return Text(
                                            '${prettyDurationCustom(player.state.position)} / ${prettyDurationCustom(duration)}',
                                            textAlign: TextAlign.end,
                                            style: textTheme.titleLarge
                                                ?.copyWith(color: Colors.white),
                                          );
                                        }),
                                      ),
                                    )
                                ],
                              )
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                      left: 0,
                      bottom: 50,
                      right: 0,
                      child: AnimatedSwitcher(
                          duration: AppMotion.duration(context),
                          child: playerState.showQueue
                              ? TvOverscan(
                                  child: FocusScope(
                                  autofocus: true,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        locals.videoQueue,
                                        style: textTheme.titleLarge,
                                      ),
                                      const _TvQueueVideos(),
                                      const PlaylistLoadingNotice(),
                                    ],
                                  ),
                                ))
                              : const SizedBox.shrink())),
                  if (!playerState.showSettings &&
                      !playerState.showQueue &&
                      !errored &&
                      !failedRecovery)
                    Positioned.fill(
                      child: Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TvOverscan(
                          child: SponsorSkipNoticeView(
                            actionFocus: _replayFocus,
                            dismissFocus: _dismissSponsorFocus,
                          ),
                        ),
                      ),
                    ),
                  if (recovery != null && !failedRecovery)
                    Positioned.fill(
                        child: BackendRecoveryNotice(recovery: recovery)),
                  if (failedRecovery || (recovery == null && errored))
                    Positioned.fill(
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: 0.8),
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 24),
                            child: FocusScope(
                              autofocus: true,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      playbackFailureText(locals, failureReason,
                                          recovery: recovery,
                                          failure: recordingFailure),
                                      style:
                                          const TextStyle(color: Colors.white),
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                  TextButton.icon(
                                    autofocus: true,
                                    onFocusChange: revealFocusedRetry,
                                    onPressed: !player.state.hasVideo
                                        ? null
                                        : player.retryCurrentVideo,
                                    icon: const Icon(Icons.refresh),
                                    label: Text(locals.retry),
                                  ),
                                  if (canChooseInstance)
                                    Shortcuts(
                                      shortcuts: selectKeyShortcuts,
                                      child: TextButton.icon(
                                        key: const ValueKey(
                                            'player-instance-error-open'),
                                        onPressed: () =>
                                            showPlayerInstancePicker(context,
                                                player: player),
                                        icon: const Icon(Icons.language),
                                        label: Text(recordingFailure
                                                    ?.offersNadekoInstanceChoice ==
                                                true
                                            ? locals.chooseInstance
                                            : locals.switchPlaybackInstance),
                                      ),
                                    ),
                                  if (recordingFailure != null) ...[
                                    if (recordingFailure.watchBackup
                                        case final backup?)
                                      TextButton.icon(
                                        onPressed: () =>
                                            player.tryWatchRecordingBackup(
                                                recordingFailure),
                                        icon: const Icon(Icons.dns_outlined),
                                        label: Text(recordingBackupActionLabel(
                                            locals, backup.target)),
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
                                      onPressed: () => showPlayerBackendPicker(
                                          context,
                                          player: player),
                                      icon: const Icon(Icons.dns_outlined),
                                      label: Text(locals.backendChoose),
                                    ),
                                  RecordingConnectionHelpButton(
                                    failure: recordingFailure,
                                    fallback: currentlyPlaying
                                            ?.playbackConnection?.server ??
                                        requestedBackend?.server,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (!playerState.displayControls && backendIndicator != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 48,
                      child: TvOverscan(child: backendIndicator),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

Widget _openChaptersButton(
        BuildContext context, TvPlayerControlsCubit controls) =>
    _chapterButton(
      AppLocalizations.of(context)!.videoChapters,
      () => controls.showChapterList(
        () => WatchChapterList.showCurrent(context, tv: true),
      ),
    );

Widget _chapterButton(String label, VoidCallback? activate) {
  return Semantics(
    button: true,
    enabled: activate != null,
    onTap: activate,
    child: IntrinsicWidth(
      child: Opacity(
        opacity: activate == null ? 0.5 : 1,
        child: TvButton(
          unfocusedColor: Colors.transparent,
          onPressed: activate == null ? null : (_) => activate(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(label),
          ),
        ),
      ),
    ),
  );
}

VideoChapter? _chapterAt(List<VideoChapter> chapters, Duration position) {
  final index = VideoChapter.activeIndexAt(chapters, position);
  return index < 0 ? null : chapters[index];
}

class _TvProgress extends StatelessWidget {
  const _TvProgress({
    super.key,
    required this.visible,
    required this.duration,
    required this.chapters,
    required this.showCurrent,
  });

  final bool visible;
  final Duration duration;
  final List<VideoChapter> chapters;
  final bool showCurrent;

  @override
  Widget build(BuildContext context) {
    const radius = BorderRadius.all(Radius.circular(5));
    final current = context.select((PlayerCubit player) =>
        showCurrent && chapters.isNotEmpty
            ? _chapterAt(chapters, player.state.position)
            : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (current case final chapter?)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '${prettyDurationCustom(chapter.start)} · ${chapter.title}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: Colors.white),
            ),
          ),
        Container(
          height: 8,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.5),
            borderRadius: radius,
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Builder(
                  builder: (context) => AnimatedFractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        duration: AppMotion.duration(context),
                        widthFactor: visible
                            ? context
                                .select((PlayerCubit player) => player.progress)
                            : context.read<PlayerCubit>().progress,
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                              color: Colors.white, borderRadius: radius),
                        ),
                      )),
              if (chapters.isNotEmpty)
                WatchChapterMarkers(
                  chapters: chapters,
                  duration: duration,
                  textDirection: TextDirection.ltr,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TvTransportControls extends StatelessWidget {
  const _TvTransportControls({
    required this.onFocusTitle,
    required this.isPlaying,
    required this.showSkip,
  });

  final VoidCallback? onFocusTitle;
  final bool isPlaying;
  final bool showSkip;

  @override
  Widget build(BuildContext context) {
    final targets = context.select((PlayerCubit player) {
      final targets = player.fullscreenChapterTargets;
      return (previous: targets.previous != null, next: targets.next != null);
    });
    final hasOfflineChapters =
        context.select((PlayerCubit player) => player.canOpenOfflineChapters);
    final canCycleVideoDisplay = context.select(
        (PlayerCubit cubit) => cubit.state.hasVideo && !cubit.state.isAudio);
    final hasChapterActions =
        targets.previous || targets.next || hasOfflineChapters;
    final locals = AppLocalizations.of(context)!;
    final player = context.read<PlayerCubit>();
    final controls = context.read<TvPlayerControlsCubit>();

    void skipChapter(bool forward) {
      if (player.skipFullscreenChapter(forward: forward)) {
        controls.clearSeekPreview();
        controls.showUi();
      }
    }

    Widget topRow(Widget child) => Focus(
          canRequestFocus: false,
          onKeyEvent: (_, event) {
            if (event.logicalKey != LogicalKeyboardKey.arrowUp ||
                onFocusTitle == null) {
              return KeyEventResult.ignored;
            }
            if (event is KeyDownEvent) onFocusTitle!();
            return KeyEventResult.handled;
          },
          child: child,
        );

    Widget button(Widget child, ValueChanged<BuildContext> onPressed,
        {bool? autofocus, bool trailingSpace = true, String? tooltip}) {
      Widget control = TvButton(
        autofocus: autofocus,
        onPressed: onPressed,
        unfocusedColor: Colors.transparent,
        child: child,
      );
      if (tooltip != null) control = Tooltip(message: tooltip, child: control);
      return trailingSpace
          ? Padding(padding: const EdgeInsets.only(right: 16), child: control)
          : control;
    }

    const inset = EdgeInsets.all(8);
    final transport = Row(
      children: [
        button(
          Padding(
            padding: inset,
            child: Icon(isPlaying ? Icons.pause : Icons.play_arrow, size: 50),
          ),
          (_) => player.togglePlaying(),
          autofocus: true,
        ),
        Visibility(
          visible: showSkip,
          child: button(
            const Padding(
                padding: inset, child: Icon(Icons.skip_previous, size: 50)),
            (_) => player.playPrevious(),
          ),
        ),
        button(
          const Padding(
              padding: inset, child: Icon(Icons.fast_rewind, size: 50)),
          (_) => controls.fastRewind(),
        ),
        button(
          const Padding(
              padding: inset, child: Icon(Icons.fast_forward, size: 50)),
          (_) => controls.fastForward(),
        ),
        Visibility(
          visible: showSkip,
          child: button(
            const Padding(
                padding: inset, child: Icon(Icons.skip_next, size: 50)),
            (_) => player.playNext(),
            trailingSpace: false,
          ),
        ),
        Expanded(child: Container()),
        button(
          const Padding(padding: inset, child: Icon(Icons.cast, size: 30)),
          (context) => RemoteControlButton.show(context, player),
          tooltip: locals.remoteControlTitle,
        ),
        button(
          const Padding(
              padding: inset, child: Icon(Icons.video_library, size: 30)),
          (_) => controls.displayQueue(),
        ),
        button(
          const Padding(padding: inset, child: Icon(Icons.settings, size: 30)),
          (_) => controls.displaySettings(),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasChapterActions || canCycleVideoDisplay)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: topRow(Wrap(
              spacing: 8,
              children: [
                if (hasOfflineChapters) _openChaptersButton(context, controls),
                if (hasChapterActions) ...[
                  _chapterButton(
                    locals.previousChapter,
                    targets.previous ? () => skipChapter(false) : null,
                  ),
                  _chapterButton(
                    locals.nextChapter,
                    targets.next ? () => skipChapter(true) : null,
                  ),
                ],
                if (canCycleVideoDisplay)
                  VideoDisplayModeCycleButton(
                    key: const ValueKey('player-video-display-cycle'),
                    settings: player.settings,
                    tv: true,
                    onInteract: controls.showUi,
                  ),
              ],
            )),
          ),
        if (hasChapterActions || canCycleVideoDisplay)
          transport
        else
          topRow(transport),
      ],
    );
  }
}

/// The TV queue is already loaded and may change while it has focus.
class _TvQueueVideos extends StatelessWidget {
  const _TvQueueVideos();

  @override
  Widget build(BuildContext context) =>
      BlocSelector<PlayerCubit, PlayerState, List<Video>>(
        selector: (state) => state.videos,
        builder: (context, videos) {
          final visible = filteredVideos(videos);
          if (visible.isEmpty) return const SizedBox.shrink();
          return SizedBox(
            height: 250,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: visible.length,
              findChildIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final index = visible
                    .indexWhere((video) => playbackQueueId(video) == key.value);
                return index < 0 ? null : index;
              },
              itemBuilder: (context, index) {
                final video = visible[index];
                return TvVideoItem(
                  key: ValueKey(playbackQueueId(video)),
                  video: video,
                  autoFocus: index == 0,
                  onSelect: (context, selected) => context
                      .read<TvPlayerControlsCubit>()
                      .playFromQueue(selected),
                );
              },
            ),
          );
        },
      );
}
