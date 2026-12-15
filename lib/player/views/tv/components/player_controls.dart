import 'package:clipious/utils/motion.dart';
import 'package:clipious/player/views/components/playlist_loading_notice.dart';
import 'package:clipious/player/states/tv_player_controls.dart';
import 'package:clipious/player/views/components/remote_control.dart';
import 'package:clipious/player/views/components/seek_preview.dart';
import 'package:clipious/player/views/components/sponsor_skip_notice.dart';
import 'package:clipious/player/views/components/video_display_mode_controls.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/backend_recovery.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/player/views/components/player_backend_picker.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/components/backend_request_indicator.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/player/views/tv/components/player_settings.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/utils/views/tv/components/tv_horizontal_item_list.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';
import 'package:clipious/videos/views/components/watch_chapter_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../../utils.dart';
import '../../../../utils/models/paginated_list.dart';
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

  void onVideoQueueSelected(
      BuildContext context, TvPlayerControlsCubit cubit, Video video) {
    cubit.playFromQueue(video);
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
          var videos =
              context.select((PlayerCubit value) => value.state.videos);
          var isPlaying =
              context.select((PlayerCubit value) => value.state.isPlaying);
          var position =
              context.select((PlayerCubit value) => value.state.position);
          final failureReason = context
              .select((PlayerCubit value) => value.playbackFailureReason);
          final recordingFailure = context
              .select((PlayerCubit cubit) => cubit.recordingPlaybackFailure);
          final errored = context.select((PlayerCubit value) =>
                  value.state.mediaEvent.state == MediaState.error) ||
              failureReason != null;
          final recovery = context
              .select((PlayerCubit cubit) => cubit.state.backendRecovery);
          final failedRecovery = recovery?.phase == BackendRecoveryPhase.failed;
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
                          event.logicalKey == LogicalKeyboardKey.arrowUp &&
                          _replayFocus.parent != null) {
                        _replayFocus.requestFocus();
                        return KeyEventResult.handled;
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
                            if (playerState.displayControls &&
                                backendIndicator != null)
                              backendIndicator,
                            playerState.displayControls
                                ? Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8.0, vertical: 16),
                                    child: _TvTransportControls(
                                      focusNode: _transportFocus,
                                      onFocusTitle: showTitleInstance
                                          ? () {
                                              _titleInstanceFocus
                                                  .requestFocus();
                                              cubit.showUi();
                                            }
                                          : null,
                                      transport: Row(
                                        children: [
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 16.0),
                                            child: TvButton(
                                              onPressed: (context) =>
                                                  player.togglePlaying(),
                                              unfocusedColor:
                                                  Colors.transparent,
                                              autofocus: true,
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.all(8.0),
                                                child: Icon(
                                                  isPlaying
                                                      ? Icons.pause
                                                      : Icons.play_arrow,
                                                  size: 50,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Visibility(
                                            visible: videos.length > 1,
                                            child: Padding(
                                              padding: const EdgeInsets.only(
                                                  right: 16.0),
                                              child: TvButton(
                                                onPressed: (context) =>
                                                    player.playPrevious(),
                                                unfocusedColor:
                                                    Colors.transparent,
                                                child: const Padding(
                                                  padding: EdgeInsets.all(8.0),
                                                  child: Icon(
                                                    Icons.skip_previous,
                                                    size: 50,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 16.0),
                                            child: TvButton(
                                              unfocusedColor:
                                                  Colors.transparent,
                                              onPressed: (context) =>
                                                  cubit.fastRewind(),
                                              child: const Padding(
                                                padding: EdgeInsets.all(8.0),
                                                child: Icon(
                                                  Icons.fast_rewind,
                                                  size: 50,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 16.0),
                                            child: TvButton(
                                              onPressed: (context) =>
                                                  cubit.fastForward(),
                                              unfocusedColor:
                                                  Colors.transparent,
                                              child: const Padding(
                                                padding: EdgeInsets.all(8.0),
                                                child: Icon(
                                                  Icons.fast_forward,
                                                  size: 50,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Visibility(
                                            visible: videos.length > 1,
                                            child: TvButton(
                                              onPressed: (context) =>
                                                  player.playNext(),
                                              unfocusedColor:
                                                  Colors.transparent,
                                              child: const Padding(
                                                padding: EdgeInsets.all(8.0),
                                                child: Icon(
                                                  Icons.skip_next,
                                                  size: 50,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Expanded(child: Container()),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 16.0),
                                            child: Tooltip(
                                              message:
                                                  locals.remoteControlTitle,
                                              child: TvButton(
                                                onPressed: (context) =>
                                                    RemoteControlButton.show(
                                                        context, player),
                                                unfocusedColor:
                                                    Colors.transparent,
                                                child: const Padding(
                                                  padding: EdgeInsets.all(8.0),
                                                  child: Icon(Icons.cast,
                                                      size: 30),
                                                ),
                                              ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 16.0),
                                            child: TvButton(
                                              onPressed: (context) =>
                                                  cubit.displayQueue(),
                                              unfocusedColor:
                                                  Colors.transparent,
                                              child: const Padding(
                                                padding: EdgeInsets.all(8.0),
                                                child: Icon(
                                                  Icons.video_library,
                                                  size: 30,
                                                ),
                                              ),
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                                right: 16.0),
                                            child: TvButton(
                                              onPressed: (context) =>
                                                  cubit.displaySettings(),
                                              unfocusedColor:
                                                  Colors.transparent,
                                              child: const Padding(
                                                padding: EdgeInsets.all(8.0),
                                                child: Icon(
                                                  Icons.settings,
                                                  size: 30,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.start,
                              children: [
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
                                                padding: const EdgeInsets.only(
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
                                        child: player.progress >= 0
                                            ? Container(
                                                decoration: BoxDecoration(
                                                    color: Colors.black
                                                        .withValues(alpha: 0.5),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            5)),
                                                child:
                                                    AnimatedFractionallySizedBox(
                                                  alignment:
                                                      Alignment.centerLeft,
                                                  duration: AppMotion.duration(
                                                      context),
                                                  widthFactor: player.progress,
                                                  child: Container(
                                                    height: 8,
                                                    decoration: BoxDecoration(
                                                        color: Colors.white,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(5)),
                                                  ),
                                                ))
                                            : const SizedBox.shrink()),
                                if (!(currentlyPlaying?.liveNow ?? false))
                                  Padding(
                                    padding: const EdgeInsets.only(left: 16.0),
                                    child: Text(
                                      '${prettyDurationCustom(position)} / ${prettyDurationCustom(player.duration)}',
                                      style: textTheme.titleLarge
                                          ?.copyWith(color: Colors.white),
                                    ),
                                  )
                              ],
                            )
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (playerState.seekPreviewPosition != null &&
                      !(currentlyPlaying?.liveNow ?? false) &&
                      playerState.seekPreviewVideoId ==
                          (currentlyPlaying?.videoId ??
                              player.state.offlineCurrentlyPlaying?.videoId))
                    Positioned(
                      bottom: 96,
                      left: 0,
                      right: 0,
                      child: Center(
                          child: SeekPreview(
                        video: currentlyPlaying,
                        position: playerState.seekPreviewPosition!,
                        duration: player.duration,
                        width: 480,
                      )),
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
                                      TvHorizontalVideoList(
                                          communityBrowse: false,
                                          onSelect: (ctx, video) =>
                                              onVideoQueueSelected(
                                                  ctx, cubit, video),
                                          paginatedVideoList:
                                              FixedItemList(videos)),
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
                                    onPressed: !player.state.hasVideo
                                        ? null
                                        : player.retryCurrentVideo,
                                    icon: const Icon(Icons.refresh),
                                    label: Text(locals.retry),
                                  ),
                                  if (canChooseInstance)
                                    Shortcuts(
                                      shortcuts: {
                                        for (final key in selectKeys)
                                          SingleActivator(key):
                                              const ActivateIntent(),
                                      },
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
                                  TextButton.icon(
                                    onPressed: () =>
                                        AddServerScreen.showConnectionHelp(
                                      context,
                                      failedInstance:
                                          recordingFailure?.instance ??
                                              currentlyPlaying
                                                  ?.playbackConnection
                                                  ?.server ??
                                              requestedBackend?.server,
                                    ),
                                    icon: const Icon(Icons.wifi_find),
                                    label: Text(locals.connectionHelp),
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

class _TvTransportControls extends StatelessWidget {
  const _TvTransportControls({
    required this.focusNode,
    required this.onFocusTitle,
    required this.transport,
  });

  final FocusScopeNode focusNode;
  final VoidCallback? onFocusTitle;
  final Widget transport;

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
      if (player.skipFullscreenChapter(forward: forward)) controls.showUi();
    }

    Widget chapterButton(String label, VoidCallback? activate) {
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(label),
              ),
            ),
          ),
        ),
      );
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

    return FocusScope(
      node: focusNode,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasChapterActions || canCycleVideoDisplay)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: topRow(Wrap(
                spacing: 8,
                children: [
                  if (hasOfflineChapters)
                    chapterButton(
                      locals.videoChapters,
                      () => controls.showChapterList(
                        () => WatchChapterList.showOffline(context, tv: true),
                      ),
                    ),
                  if (hasChapterActions) ...[
                    chapterButton(
                      locals.previousChapter,
                      targets.previous ? () => skipChapter(false) : null,
                    ),
                    chapterButton(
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
      ),
    );
  }
}
