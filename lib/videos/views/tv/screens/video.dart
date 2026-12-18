import 'package:clipious/utils/motion.dart';
import 'dart:ui';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/utils/views/components/channel_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/app/views/tv/screens/tv_home.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/view/tv/tv_subscribe_button.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:clipious/utils/views/tv/components/tv_expandable_text.dart';
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:clipious/videos/views/components/video_metrics.dart';

import '../../../../player/states/player.dart';
import '../../../../player/views/components/player_instance_picker.dart';
import '../../../../player/views/components/video_retry_notice.dart';
import '../../../../player/views/tv/screens/tv_player_view.dart';
import '../../../../utils.dart' show selectKeys;
import '../../../models/video.dart';
import '../../../models/watch_video_selection.dart';
import '../../../states/tv_video.dart';
import '../../../states/video.dart';
import '../../components/recommended_videos.dart';
import '../../components/video_thumbnail.dart';
import '../../components/community_browse.dart';
import '../../components/backend_status.dart';
import '../../components/watch_recording_failure.dart';
import '../../components/watch_status_button.dart';

@RoutePage()
class TvVideoScreen extends StatefulWidget {
  final String videoId;
  final Duration? startAt;
  final WatchVideoSelection? selection;
  final bool playNow;

  const TvVideoScreen(
      {super.key,
      required this.videoId,
      this.startAt,
      this.selection,
      this.playNow = false});

  @override
  State<TvVideoScreen> createState() => _TvVideoScreenState();
}

class _TvVideoScreenState extends State<TvVideoScreen> {
  bool _autoplayStarted = false;

  void playVideo(BuildContext context, Video video) {
    final videos = context.read<VideoCubit>().playbackQueue(video);
    AutoRouter.of(context)
        .push(TvPlayerRoute(videos: videos, startAt: widget.startAt));
  }

  void _autoplay(BuildContext context, VideoCubit cubit) {
    final state = cubit.state;
    if (_autoplayStarted ||
        !widget.playNow ||
        state.loadingVideo ||
        state.error.isNotEmpty ||
        state.video == null) {
      return;
    }
    _autoplayStarted = true;
    if (!cubit.settings.state.autoplayVideoOnLoad ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final videos = cubit.playbackQueue(state.video!);
    AutoRouter.of(context)
        .replace(TvPlayerRoute(videos: videos, startAt: widget.startAt));
  }

  void showChannel(BuildContext context, String channelId) {
    AutoRouter.of(context).push(TvChannelRoute(channelId: channelId));
  }

  @override
  Widget build(BuildContext context) {
    TextTheme textTheme = Theme.of(context).textTheme;
    ColorScheme colors = Theme.of(context).colorScheme;
    AppLocalizations locals = AppLocalizations.of(context)!;

    var downloadManager = context.read<DownloadManagerCubit>();
    var player = context.read<PlayerCubit>();
    var settings = context.read<SettingsCubit>();
    return MultiBlocProvider(
      providers: [
        BlocProvider(
            create: (context) => VideoCubit(
                VideoState.init(videoId: widget.videoId),
                downloadManager,
                player,
                settings,
                startAt: widget.startAt,
                selection: widget.selection)),
        BlocProvider(
          create: (context) => TvVideoCubit(const TvVideoState()),
        )
      ],
      child: Scaffold(body: LayoutBuilder(builder: (context, viewport) {
        var tvState = context.watch<TvVideoCubit>().state;
        var videoState = context.watch<VideoCubit>().state;
        final videoCubit = context.read<VideoCubit>();
        if (widget.playNow &&
            !_autoplayStarted &&
            !videoState.loadingVideo &&
            videoState.error.isEmpty &&
            videoState.video != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && context.mounted && !videoCubit.isClosed) {
              _autoplay(context, videoCubit);
            }
          });
        }
        final showDislikes = context.select(
            (SettingsCubit cubit) => cubit.state.useReturnYoutubeDislike);
        var tvCubit = context.read<TvVideoCubit>();
        final distractionFree = context
            .select((SettingsCubit cubit) => cubit.state.distractionFreeMode);

        final content = DefaultTextStyle(
          style: textTheme.bodyLarge!,
          child: AnimatedCrossFade(
            crossFadeState:
                videoState.loadingVideo || videoState.error.isNotEmpty
                    ? CrossFadeState.showFirst
                    : CrossFadeState.showSecond,
            duration: AppMotion.duration(context),
            firstChild: videoState.error.isNotEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        VideoBackendStatus(state: videoState),
                        Flexible(
                          child: WatchRecordingFailureView(
                            cubit: context.read<VideoCubit>(),
                            state: videoState,
                            autofocus: true,
                          ),
                        ),
                      ],
                    ),
                  )
                : Center(
                    child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      VideoBackendStatus(state: videoState),
                      if (showVideoMetadataRetry(videoState))
                        const VideoRetryNotice()
                      else
                        const SizedBox(
                            width: 50,
                            height: 50,
                            child: MotionLoadingIndicator(
                                child: CircularProgressIndicator())),
                    ],
                  )),
            secondChild: videoState.video == null
                ? const SizedBox.shrink()
                : Stack(
                    children: [
                      SizedBox(
                        width: viewport.maxWidth,
                        height: viewport.maxHeight,
                        child: VideoThumbnailView(
                            musicThumbnails:
                                videoState.video!.musicMetadata?.thumbnails,
                            images: videoState.video!.videoThumbnails,
                            deArrowThumbnail:
                                videoState.video!.deArrowThumbnailUrl,
                            videoId: videoState.video!.videoId,
                            decoration: const BoxDecoration()),
                      ),
                      AnimatedPositioned(
                        top: tvState.showImage
                            ? (viewport.maxHeight * 0.4).clamp(0.0, 315.0)
                            : 0,
                        left: 0,
                        right: 0,
                        bottom: 0,
                        duration: AppMotion.duration(context),
                        curve: Curves.easeInOutQuad,
                        child: TweenAnimationBuilder(
                            tween: Tween<double>(
                                begin: 0,
                                end: tvState.showImage ? 0 : overlayBlur),
                            duration: AppMotion.duration(context),
                            curve: Curves.easeInOutQuad,
                            child: TvOverscan(
                              child: Container(
                                decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(20),
                                    color: colors.surface.withValues(
                                        alpha: overlayBackgroundOpacity)),
                                child: Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: SingleChildScrollView(
                                    controller: tvCubit.scrollController,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        VideoBackendStatus(state: videoState),
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.center,
                                          children: [
                                            Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisAlignment:
                                                    MainAxisAlignment.end,
                                                children: [
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            right: 16.0),
                                                    child: TvButton(
                                                      autofocus: true,
                                                      onFocusChanged: (focus) {
                                                        if (focus) {
                                                          tvCubit.scrollUp(
                                                              duration: AppMotion.duration(
                                                                  context,
                                                                  const Duration(
                                                                      milliseconds:
                                                                          125)));
                                                        } else {
                                                          tvCubit.scrollDown();
                                                        }
                                                      },
                                                      onPressed: (context) =>
                                                          playVideo(
                                                              context,
                                                              videoState
                                                                  .video!),
                                                      child: const Padding(
                                                        padding: EdgeInsets.all(
                                                            15.0),
                                                        child: Icon(
                                                          Icons.play_arrow,
                                                          size: 50,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ]),
                                            Expanded(
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        vertical: 4),
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      videoState.video!.title ??
                                                          '',
                                                      maxLines: 1,
                                                      style: textTheme
                                                          .headlineMedium!
                                                          .copyWith(
                                                              color: colors
                                                                  .primary),
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                    VideoMetrics(
                                                      video: videoState.video!,
                                                      dislikes: showDislikes
                                                          ? videoState.dislikes
                                                          : null,
                                                      estimatedLikes:
                                                          showDislikes
                                                              ? videoState
                                                                  .estimatedLikes
                                                              : null,
                                                    )
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        if (videoState.video case final video?
                                            when video.isUpcoming != true &&
                                                player.canPlayVideoOnInstance(
                                                    video))
                                          Shortcuts(
                                            shortcuts: {
                                              for (final key in selectKeys)
                                                SingleActivator(key,
                                                        includeRepeats: false):
                                                    const ActivateIntent(),
                                            },
                                            child: FilledButton.tonalIcon(
                                              onPressed: () async {
                                                final action =
                                                    playbackInstanceAction(
                                                  context,
                                                  video,
                                                  isCurrent: () =>
                                                      !videoCubit.isClosed &&
                                                      identical(
                                                          videoCubit
                                                              .state.video,
                                                          video) &&
                                                      !videoCubit
                                                          .state.loadingVideo,
                                                  onSelect: (choice) =>
                                                      TvPlayerScreen
                                                          .playOnInstance(
                                                              context,
                                                              video,
                                                              choice),
                                                );
                                                await action?.call();
                                              },
                                              icon: const Icon(
                                                  Icons.dns_outlined),
                                              label: Text(
                                                  locals.playOnAnotherInstance),
                                            ),
                                          ),
                                        Padding(
                                          padding: const EdgeInsets.only(
                                              bottom: 10.0),
                                          child: ListView(
                                              physics:
                                                  const NeverScrollableScrollPhysics(),
                                              shrinkWrap: true,
                                              children: [
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          bottom: 12),
                                                  child: WatchStatusButton(
                                                      video: videoState.video!,
                                                      television: true),
                                                ),
                                                Row(
                                                  children: [
                                                    Expanded(
                                                      child: Row(
                                                        children: [
                                                          Flexible(
                                                            child: TvButton(
                                                              onPressed: (context) =>
                                                                  showChannel(
                                                                      context,
                                                                      videoState
                                                                              .video
                                                                              ?.authorId ??
                                                                          ''),
                                                              unfocusedColor:
                                                                  colors
                                                                      .surface
                                                                      .withValues(
                                                                          alpha:
                                                                              0),
                                                              child: Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  ChannelAvatar(
                                                                    name: videoState
                                                                            .video
                                                                            ?.author ??
                                                                        '',
                                                                    images: videoState
                                                                        .video
                                                                        ?.authorThumbnails,
                                                                    size: 40,
                                                                  ),
                                                                  Flexible(
                                                                      child:
                                                                          Padding(
                                                                    padding: const EdgeInsets
                                                                        .only(
                                                                        left:
                                                                            8.0,
                                                                        right:
                                                                            20),
                                                                    child: Text(
                                                                        videoState.video?.author ??
                                                                            '',
                                                                        maxLines:
                                                                            1,
                                                                        overflow:
                                                                            TextOverflow.ellipsis),
                                                                  )),
                                                                ],
                                                              ),
                                                            ),
                                                          ),
                                                          Flexible(
                                                            child: Padding(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .symmetric(
                                                                      horizontal:
                                                                          16.0),
                                                              child: TvSubscribeButton(
                                                                  channelId: videoState
                                                                          .video
                                                                          ?.authorId ??
                                                                      '',
                                                                  channelName:
                                                                      videoState
                                                                          .video
                                                                          ?.author,
                                                                  subCount: videoState
                                                                          .video
                                                                          ?.subCountText ??
                                                                      ''),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                    AnimatedOpacity(
                                                      opacity: tvState.showImage
                                                          ? 1
                                                          : 0,
                                                      duration: AppMotion
                                                          .fadeDuration(
                                                              context),
                                                      child: Icon(
                                                        Icons.expand_more,
                                                        size: 50,
                                                        color: colors.primary
                                                            .withValues(
                                                                alpha: 0.2),
                                                      ),
                                                    )
                                                  ],
                                                ),
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                          right: 40.0),
                                                  child: TvExpandableText(
                                                    text: videoState.video
                                                            ?.displayDescription ??
                                                        '',
                                                    maxLines: 3,
                                                  ),
                                                ),
                                                VideoChannelCommunityLabels(
                                                  authorId: videoState
                                                      .video?.authorId,
                                                  authorUrl: videoState
                                                      .video?.authorUrl,
                                                ),
                                                if (!distractionFree) ...[
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            top: 10.0),
                                                    child: Text(
                                                      locals.recommended,
                                                      style:
                                                          textTheme.titleLarge!,
                                                    ),
                                                  ),
                                                  RecommendedVideos(
                                                    video: videoState.video!,
                                                    television: true,
                                                  ),
                                                ],
                                              ]),
                                        )
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            builder: (context, value, child) {
                              return BackdropFilter(
                                filter: ImageFilter.blur(
                                  sigmaX: value,
                                  sigmaY: value,
                                ),
                                child: child,
                              );
                            }),
                      ),
                    ],
                  ),
          ),
        );
        return WatchArtworkScope(video: videoState.video, child: content);
      })),
    );
  }
}
