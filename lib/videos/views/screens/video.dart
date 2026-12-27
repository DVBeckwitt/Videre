import 'dart:async';

import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/utils/views/components/motion_animation.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/views/components/device_widget.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/videos/states/video.dart' hide log;
import 'package:clipious/videos/states/video.dart' as watch show log;
import 'package:clipious/videos/views/components/add_to_playlist_button.dart';
import 'package:clipious/videos/views/components/download_modal_sheet.dart';
import 'package:clipious/videos/views/components/inner_view.dart';
import 'package:clipious/videos/views/components/inner_view_tablet.dart';
import 'package:clipious/videos/views/components/video_share_button.dart';

import '../../../app/states/app.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/minimize_on_swipe_down.dart';
import '../../../player/views/components/video_retry_notice.dart';
import '../../../utils.dart';
import '../../models/video.dart';
import '../../models/watch_video_selection.dart';
import '../components/backend_status.dart';
import '../components/watch_recording_failure.dart';
import '../components/add_to_queue_button.dart';
import '../components/flow_watch_body.dart';
import '../components/play_button.dart';
import '../components/video_thumbnail.dart';
import '../components/watch_notes_button.dart';
import '../components/watch_notes_pane.dart';

@RoutePage()
class VideoScreen extends StatefulWidget {
  final String videoId;
  final bool? playNow;
  final Duration? startAt;
  final WatchVideoSelection? selection;

  const VideoScreen(
      {super.key,
      required this.videoId,
      this.playNow,
      this.startAt,
      this.selection});

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  ({String title, Widget panel})? _notes;
  bool _autoplayStarted = false;
  bool _leavingForPlayback = false;
  late VideoCubit _video;

  @override
  void initState() {
    super.initState();
    _video = _openVideoCubit();
    _scheduleAutoplay();
  }

  @override
  void didUpdateWidget(covariant VideoScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoId == widget.videoId &&
        oldWidget.selection == widget.selection &&
        oldWidget.startAt == widget.startAt &&
        oldWidget.playNow == widget.playNow) {
      return;
    }
    unawaited(_video.close());
    _autoplayStarted = _leavingForPlayback = false;
    _notes = null;
    _video = _openVideoCubit();
    _scheduleAutoplay();
  }

  bool _shouldAutoplay(SettingsCubit settings) =>
      widget.playNow ?? settings.state.autoplayVideoOnLoad;

  VideoCubit _openVideoCubit() {
    final downloads = context.read<DownloadManagerCubit>();
    final player = context.read<PlayerCubit>();
    final settings = context.read<SettingsCubit>();
    final selection = widget.selection;
    final prepare = _shouldAutoplay(settings) &&
        widget.startAt == null &&
        selection?.publicContent == true;
    if (prepare) {
      final prepared = WatchCardPreparation.take(
          selection!, widget.videoId, downloads, player, settings);
      if (prepared != null) return prepared;
    }
    return VideoCubit(
        VideoState.init(videoId: widget.videoId), downloads, player, settings,
        startAt: widget.startAt,
        selection: selection,
        prepareAutoplay: prepare);
  }

  @override
  void dispose() {
    unawaited(_video.close());
    super.dispose();
  }

  void _scheduleAutoplay() {
    final cubit = _video;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_video, cubit)) unawaited(_autoplay(cubit));
    });
  }

  Future<void> _autoplay(VideoCubit cubit) async {
    if (_autoplayStarted ||
        cubit.isClosed ||
        cubit.state.loadingVideo ||
        cubit.state.video == null ||
        cubit.state.error.isNotEmpty) {
      return;
    }
    if (!_shouldAutoplay(cubit.settings)) {
      await cubit.showDeferredDetails();
      return;
    }
    final route = ModalRoute.of(context);
    bool current() =>
        mounted && identical(_video, cubit) && route?.isCurrent != false;
    if (route?.isCurrent == false) {
      // The user left or opened another page while metadata was in flight.
      // A later return to this page should still show the manual controls.
      setState(() => _autoplayStarted = true);
      await cubit.showDeferredDetails();
      return;
    }
    setState(() {
      _autoplayStarted = true;
      _leavingForPlayback = route?.canPop == true;
    });
    var committed = false;
    try {
      committed = await cubit.startWatchAutoplay(
          isCurrent: current, selectedByUser: widget.playNow == true);
    } catch (error) {
      watch.log
          .fine('Could not hand off Watch playback (${error.runtimeType})');
    }
    if (mounted && current() && committed && _leavingForPlayback) {
      try {
        final popped = await AutoRouter.of(context).maybePop();
        if (popped && !current()) return;
      } catch (error) {
        watch.log.fine('Could not close Watch details (${error.runtimeType})');
      }
    }
    if (!mounted || !identical(_video, cubit)) return;
    if (!committed) {
      if (current()) {
        cubit.reportAutoplayFailure();
      } else {
        unawaited(cubit.showDeferredDetails());
      }
    }
    if (_leavingForPlayback) setState(() => _leavingForPlayback = false);
  }

  void _openNotes(String title, Widget panel, bool _) =>
      setState(() => _notes = (title: title, panel: panel));

  void _closeNotes() {
    if (_notes == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _notes = null);
  }

  Widget _preview(BuildContext context, Video video, VideoCubit cubit,
      {bool inNotes = false}) {
    final restart = context.select(
        (PlayerCubit p) => cubit.canRestartVideo(p.state.currentlyPlaying));
    final play = PlayButton(
      watchStyle: true,
      icon: restart ? Icons.refresh : null,
      hasAudio: video.liveNow != true,
      onPressed: (audio) {
        if (inNotes) _closeNotes();
        cubit.playOrRestartVideo(audio);
      },
    );
    return VideoThumbnailView(
      videoId: video.videoId,
      images: video.videoThumbnails,
      deArrowThumbnail: video.deArrowThumbnailUrl,
      musicThumbnails: video.musicMetadata?.thumbnails,
      decoration: const BoxDecoration(color: Colors.black),
      child: inNotes
          ? Center(child: FittedBox(fit: BoxFit.scaleDown, child: play))
          : Stack(
              alignment: Alignment.center,
              children: [
                play,
                Positioned(
                  left: 6,
                  top: 6,
                  child: IconButton(
                    tooltip:
                        MaterialLocalizations.of(context).backButtonTooltip,
                    onPressed: () => AutoRouter.of(context).maybePop(),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black54,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                ),
                Positioned(
                  right: 5,
                  bottom: 3,
                  child: AddToQueueButton(videos: [video]),
                ),
              ],
            ),
    );
  }

  Widget _notesView(BuildContext context, Widget? preview,
      ({String title, Widget panel}) notes) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: BlocListener<AppCubit, AppState>(
        listenWhen: (previous, current) =>
            previous.sessionRevision != current.sessionRevision ||
            previous.profileId != current.profileId ||
            (!previous.globalLoading && current.globalLoading) ||
            (!previous.sessionRecoveryRequired &&
                current.sessionRecoveryRequired),
        listener: (_, __) => _closeNotes(),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => Column(
              key: const ValueKey('watch-preview-notes'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview != null)
                  Center(
                    child: ConstrainedBox(
                      constraints:
                          BoxConstraints(maxHeight: constraints.maxHeight / 2),
                      child: preview,
                    ),
                  ),
                Expanded(
                  child: WatchNotesPane(
                    title: notes.title,
                    onClose: _closeNotes,
                    child: notes.panel,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void downloadVideo(BuildContext context, VideoState state) {
    var cubit = context.read<VideoCubit>();
    if (state.video != null) {
      DownloadModalSheet.showVideoModalSheet(
        context,
        state.video!,
        onDownloadStarted: (isDownloadStarted) {
          if (isDownloadStarted) {
            cubit.initStreamListener();
          }
        },
        onDownload: cubit.onDownload,
      );
    }
  }

  void openDownloadManager(BuildContext context) {
    var cubit = context.read<VideoCubit>();
    AutoRouter.of(context)
        .push(const DownloadManagerRoute())
        .then((value) => cubit.getDownloadStatus());
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    ColorScheme colorScheme = Theme.of(context).colorScheme;

    final deviceType = getDeviceType();

    final autoplay = _shouldAutoplay(context.read<SettingsCubit>());
    final (distractionFreeMode, hideComments, showSuggestedVideos) =
        context.select((SettingsCubit cubit) => (
              cubit.state.distractionFreeMode,
              cubit.state.hideCommentsByDefault,
              cubit.state.showSuggestedVideos,
            ));
    return BlocProvider<VideoCubit>.value(
      value: _video,
      child: BlocConsumer<VideoCubit, VideoState>(
        bloc: _video,
        listenWhen: (previous, current) =>
            (previous.error.isNotEmpty && current.loadingVideo) ||
            (current.video != null &&
                !current.loadingVideo &&
                current.error.isEmpty &&
                (previous.loadingVideo || previous.video == null)),
        listener: (context, state) {
          if (state.loadingVideo) {
            setState(() => _autoplayStarted = false);
          } else {
            _scheduleAutoplay();
          }
        },
        builder: (context, videoState) {
          // A transient autoplay route needs only loader and retry feedback.
          // Mounting tabs, comments and recommendations while it exits would
          // compete with the first media requests. Root/detail routes stay full.
          if (_leavingForPlayback ||
              (autoplay &&
                  !_autoplayStarted &&
                  videoState.error.isEmpty &&
                  ModalRoute.of(context)?.canPop == true)) {
            return Scaffold(
              appBar: AppBar(),
              body: SafeArea(
                child: Column(children: [
                  VideoBackendStatus(state: videoState),
                  Expanded(
                    child: Center(
                      child: showVideoMetadataRetry(videoState)
                          ? const VideoRetryNotice()
                          : const MotionLoadingIndicator(
                              child: CircularProgressIndicator()),
                    ),
                  )
                ]),
              ),
            );
          }
          final content = OrientationBuilder(builder: (context, orientation) {
            final video = videoState.video;
            final cubit = context.read<VideoCubit>();
            final onStartAt = video == null ||
                    video.liveNow == true ||
                    videoState.loadingVideo ||
                    videoState.error.isNotEmpty
                ? null
                : (Duration position) =>
                    cubit.playOrRestartVideo(false, startAt: position);
            if (_notes case final notes?) {
              return _notesView(
                context,
                video == null
                    ? null
                    : _preview(context, video, cubit, inNotes: true),
                notes,
              );
            }
            if (deviceType == DeviceType.phone &&
                orientation == Orientation.portrait &&
                video != null &&
                !videoState.loadingVideo &&
                videoState.error.isEmpty) {
              final downloadInLibrary = videoState.isDownloaded ||
                  videoState.downloading ||
                  videoState.downloadFailed;
              return Scaffold(
                backgroundColor: colorScheme.surface,
                body: SafeArea(
                  child: MinimizeOnSwipeDown(
                    key: const ValueKey('flow-watch-details'),
                    enabled: true,
                    scrollable: true,
                    onSwipeDown: () => AutoRouter.of(context).maybePop(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _preview(context, video, cubit),
                        VideoBackendStatus(state: videoState),
                        FlowWatchBody(
                          key: ValueKey(video.videoId),
                          video: video,
                          dislikes: videoState.dislikes,
                          estimatedLikes: videoState.estimatedLikes,
                          onStartAt: onStartAt,
                          onOpenNotes: _openNotes,
                          onCloseNotes: _closeNotes,
                          onDownload: downloadInLibrary
                              ? () => openDownloadManager(context)
                              : () => downloadVideo(context, videoState),
                          downloadIcon:
                              videoState.downloadedVideo?.downloadComplete ==
                                          true &&
                                      !videoState.downloadFailed
                                  ? Icons.download_done_rounded
                                  : videoState.downloadFailed
                                      ? Icons.error_outline_rounded
                                      : videoState.downloading
                                          ? Icons.downloading_rounded
                                          : Icons.download_rounded,
                          extraAction: !showSuggestedVideos
                              ? null
                              : Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: BlocSelector<SettingsCubit,
                                      SettingsState, bool>(
                                    selector: (state) =>
                                        state.playRecommendedNext,
                                    builder: (context, enabled) => FilterChip(
                                      label: Text(locals.addRecommendedToQueue),
                                      selected: enabled,
                                      onSelected:
                                          cubit.togglePlayRecommendedNext,
                                    ),
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }
            // we only show the tablet specific view for landscape tablets, phone portrait view is fine here
            var showTabletView = deviceType == DeviceType.tablet &&
                getOrientation() == Orientation.landscape;

            final destinations = [
              NavigationDestination(
                  icon: const Icon(Icons.info), label: locals.info),
              NavigationDestination(
                  icon: const Icon(Icons.chat_bubble), label: locals.comments),
              if (showSuggestedVideos)
                NavigationDestination(
                    icon: const Icon(Icons.schema), label: locals.recommended),
            ];

            return AnimatedOpacity(
              duration: AppMotion.fadeDuration(context),
              opacity: videoState.opacity,
              child: AutoTabsRouter.tabBar(
                  animatePageTransition: AppMotion.allowsMovement(context),
                  key: ValueKey(videoState.video),
                  physics: deviceType == DeviceType.phone &&
                          (distractionFreeMode || !hideComments)
                      ? const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        )
                      : const NeverScrollableScrollPhysics(),
                  routes: [
                    VideoInfoRoute(
                        video: videoState.video,
                        dislikes: videoState.dislikes,
                        titleAndChannelInfo: deviceType == DeviceType.phone),
                    if (!distractionFreeMode)
                      CommentsRoute(video: videoState.video),
                    if (showSuggestedVideos)
                      RecommendedRoute(video: videoState.video)
                  ],
                  builder: (context, child, controller) {
                    final tabsRouter = AutoTabsRouter.of(context);
                    return Scaffold(
                      appBar: AppBar(
                        actions: videoState.loadingVideo ||
                                videoState.video == null
                            ? [
                                WatchNotesButton(
                                  videoId: widget.videoId,
                                  onOpenPanel: _openNotes,
                                  onClosePanel: _closeNotes,
                                )
                              ]
                            : [
                                WatchNotesButton(
                                  videoId: widget.videoId,
                                  onStartAt: onStartAt,
                                  onOpenPanel: _openNotes,
                                  onClosePanel: _closeNotes,
                                ),
                                AnimatedSwitcher(
                                    duration: AppMotion.duration(context),
                                    child: videoState.downloading
                                        ? GestureDetector(
                                            onTap: () =>
                                                openDownloadManager(context),
                                            child: Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                IconButton(
                                                  icon: Icon(
                                                    Icons.add,
                                                    color: colorScheme.surface,
                                                  ),
                                                  onPressed: () {},
                                                ),
                                                SizedBox(
                                                    height: 15,
                                                    width: 15,
                                                    child:
                                                        TweenAnimationBuilder(
                                                            duration: AppMotion
                                                                .duration(
                                                                    context),
                                                            tween: Tween<
                                                                    double>(
                                                                begin: 0,
                                                                end: videoState
                                                                    .downloadProgress),
                                                            builder: (context,
                                                                value, child) {
                                                              return MotionLoadingIndicator(
                                                                  child:
                                                                      CircularProgressIndicator(
                                                                value: videoState
                                                                            .downloadProgress ==
                                                                        0
                                                                    ? null
                                                                    : value,
                                                                strokeWidth: 2,
                                                              ));
                                                            }))
                                              ],
                                            ),
                                          )
                                        : Stack(
                                            children: [
                                              IconButton(
                                                  onPressed: videoState
                                                              .isDownloaded ||
                                                          videoState
                                                              .downloadFailed
                                                      ? () =>
                                                          openDownloadManager(
                                                              context)
                                                      : () => downloadVideo(
                                                          context, videoState),
                                                  icon: videoState.downloadedVideo
                                                                  ?.downloadComplete ==
                                                              true &&
                                                          !videoState
                                                              .downloadFailed
                                                      ? const Icon(
                                                          Icons.download_done)
                                                      : const Icon(
                                                          Icons.download)),
                                              Positioned(
                                                  right: 5,
                                                  top: 5,
                                                  child: videoState
                                                          .downloadFailed
                                                      ? const Icon(
                                                          Icons.error,
                                                          size: 15,
                                                          color: Colors.red,
                                                        )
                                                      : const SizedBox.shrink())
                                            ],
                                          )),
                                Visibility(
                                  visible: videoState.video != null,
                                  child: VideoShareButton(
                                      video: videoState.video!),
                                ),
                                AddToPlayListButton(
                                    videoId: videoState.videoId,
                                    video: videoState.video)
                              ],
                      ),
                      backgroundColor: colorScheme.surface,
                      bottomNavigationBar: showTabletView ||
                              videoState.loadingVideo ||
                              distractionFreeMode
                          ? null
                          : MotionAnimation.fadeIn(
                              child: NavigationBar(
                                animationDuration: AppMotion.duration(
                                    context, const Duration(milliseconds: 500)),
                                onDestinationSelected:
                                    tabsRouter.setActiveIndex,
                                selectedIndex: tabsRouter.activeIndex,
                                destinations: destinations,
                              ),
                            ),
                      body: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.only(
                              left: innerHorizontalPadding,
                              right: innerHorizontalPadding,
                              top: 8),
                          child: Container(
                            color: colorScheme.surface,
                            width: double.infinity,
                            height: double.infinity,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                VideoBackendStatus(state: videoState),
                                Expanded(
                                    child: AnimatedSwitcher(
                                        duration: AppMotion.duration(context),
                                        child: videoState.error.isNotEmpty
                                            ? Center(
                                                child:
                                                    WatchRecordingFailureView(
                                                  cubit: cubit,
                                                  state: videoState,
                                                ),
                                              )
                                            : videoState.loadingVideo
                                                ? showVideoMetadataRetry(
                                                        videoState)
                                                    ? const Center(
                                                        child:
                                                            VideoRetryNotice())
                                                    : const DeviceWidget(
                                                        portraitTabletAsPhone:
                                                            true,
                                                        phone:
                                                            VideoPlaceHolder(),
                                                        tablet:
                                                            TabletVideoPlaceHolder())
                                                : DeviceWidget(
                                                    portraitTabletAsPhone: true,
                                                    phone: VideoInnerView(
                                                      video: videoState.video!,
                                                      playNow: widget.playNow,
                                                      videoController:
                                                          videoState,
                                                      child: child,
                                                    ),
                                                    tablet:
                                                        VideoTabletInnerView(
                                                      video: videoState.video!,
                                                      playNow: widget.playNow,
                                                      videoController:
                                                          videoState,
                                                      tabController: controller,
                                                      child: child,
                                                    ),
                                                  ))),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
            );
          });
          return WatchArtworkScope(video: videoState.video, child: content);
        },
      ),
    );
  }
}
