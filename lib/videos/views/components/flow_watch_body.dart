import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../comments/views/components/comments_container.dart';
import '../../../comments/states/comments.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/media_event.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/playback_instance_control.dart';
import '../../../player/views/components/remote_control.dart';
import '../../../player/views/components/watch_playback_actions.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../player/views/components/video_queue.dart';
import '../../../router.dart';
import '../../../settings/states/settings.dart';
import '../../../subscription_management/view/components/subscribe_button.dart';
import '../../../utils.dart';
import '../../../utils/views/components/channel_avatar.dart';
import '../../../utils/views/components/conditional_wrap.dart';
import '../../models/video.dart';
import '../../models/video_chapter.dart';
import 'community_browse.dart';
import 'info.dart';
import 'recommended_videos.dart';
import 'video_dislike_metrics.dart';
import 'video_thumbnail.dart';
import 'watch_chapters_section.dart';
import 'watch_video_actions.dart';

typedef FlowWatchPanelPresenter = void Function(
    String title, Widget child, bool scrollable);

String _watchCount(BuildContext context, int count) => count < 1000
    ? MaterialLocalizations.of(context).formatDecimal(count)
    : compactCurrency.format(count);

/// Flow's continuous watch information, backed by Videre's existing actions.
class FlowWatchBody extends StatelessWidget {
  final Video video;
  final bool inPlayer;
  final bool queueDockVisible;
  final int? dislikes;
  final int? estimatedLikes;
  final VoidCallback? onDownload;
  final IconData downloadIcon;
  final Widget? extraAction;
  final Future<void> Function(Duration)? onStartAt;
  final bool showRelated;
  final bool relatedGrid;
  final FlowWatchPanelPresenter? onOpenPanel;
  final FlowWatchPanelPresenter? onOpenNotes;
  final VoidCallback? onCloseNotes;

  const FlowWatchBody({
    super.key,
    required this.video,
    this.inPlayer = false,
    this.queueDockVisible = false,
    this.dislikes,
    this.estimatedLikes,
    this.onDownload,
    this.downloadIcon = Icons.download_rounded,
    this.extraAction,
    this.onStartAt,
    this.showRelated = true,
    this.relatedGrid = false,
    this.onOpenPanel,
    this.onOpenNotes,
    this.onCloseNotes,
  });

  static void _showPanel(BuildContext context, Widget child,
      {bool tall = false}) {
    showSafeModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => PlayerModalBackHandler(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .72,
          ),
          child: tall
              ? SizedBox(
                  height: MediaQuery.sizeOf(context).height * .72, child: child)
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                  child: child,
                ),
        ),
      ),
    );
  }

  static void showQueue(BuildContext context) {
    _showPanel(
      context,
      Builder(builder: (context) {
        final route = ModalRoute.of(context);
        return VideoQueue(onDismiss: () {
          if (route != null && route.isCurrent) route.navigator?.pop();
        });
      }),
      tall: true,
    );
  }

  void _openQueue(BuildContext context, String title) {
    if (onOpenPanel case final present?) {
      present(title, const VideoQueue(), false);
    } else {
      showQueue(context);
    }
  }

  void _openPanel(BuildContext context, String title, Widget child,
      {bool scrollable = true}) {
    if (onOpenPanel case final present?) {
      present(title, child, scrollable);
    } else {
      _showPanel(context, child, tall: !scrollable);
    }
  }

  void _openComments(BuildContext context) {
    final player = context.read<PlayerCubit>();
    final playing = player.state.currentlyPlaying;
    if (inPlayer && playing?.videoId != video.videoId) {
      return;
    }

    final owner = context.read<_WatchCommentPreview>();
    CommentsContainer comments() {
      final current = player.state.currentlyPlaying;
      final preview = !inPlayer ||
              current != null &&
                  CommentsCubit.sourceKey(current) ==
                      CommentsCubit.sourceKey(video)
          ? owner.cubit
          : null;
      return CommentsContainer(
        video: video,
        topPreview: preview,
        onTopPageLoaded: preview?.retainTopPage,
        watchStyle: true,
        followPlayingSource: inPlayer,
      );
    }

    _openPanel(
      context,
      AppLocalizations.of(context)!.comments,
      onOpenPanel != null
          ? comments()
          : Builder(
              builder: (context) {
                final route = ModalRoute.of(context);
                void dismiss() {
                  if (route == null || !route.isActive) return;
                  if (route.isCurrent) {
                    route.navigator?.pop();
                  } else {
                    route.navigator?.removeRoute(route);
                  }
                }

                if (inPlayer &&
                    player.state.currentlyPlaying?.videoId != video.videoId) {
                  WidgetsBinding.instance
                      .addPostFrameCallback((_) => dismiss());
                  return const SizedBox.shrink();
                }
                final panel = comments();
                return CommentsPanelDismissal(
                  onDismiss: () {
                    if (route != null && route.isCurrent) {
                      route.navigator?.pop();
                    }
                  },
                  child: inPlayer
                      ? BlocListener<PlayerCubit, PlayerState>(
                          bloc: player,
                          listenWhen: (_, state) =>
                              state.currentlyPlaying?.videoId != video.videoId,
                          listener: (_, __) => dismiss(),
                          child: panel,
                        )
                      : panel,
                );
              },
            ),
      scrollable: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locals = AppLocalizations.of(context)!;
    final (distractionFree, showSuggestions) =
        context.select((SettingsCubit cubit) => (
              cubit.state.distractionFreeMode,
              showRelated && cubit.state.showSuggestedVideos,
            ));
    final showDislikes = context
        .select((SettingsCubit cubit) => cubit.state.useReturnYoutubeDislike);
    final channelId = video.authorId;
    final hasChannel = channelId != null && channelId.isNotEmpty;
    final channel = video.author ?? '';
    final title = video.title ?? '';
    final viewCount = video.viewCount;
    final player = inPlayer ? context.read<PlayerCubit>() : null;
    final metadata = [
      if (viewCount != null && viewCount > 0)
        video.viewCountText ?? _watchCount(context, viewCount),
      if (video.publishedText?.isNotEmpty == true) video.publishedText!,
      if (video.liveNow == true) locals.streamIsLive,
      '…${MaterialLocalizations.of(context).moreButtonTooltip.toLowerCase()}',
    ].join(' · ');

    void openDescription() => _openPanel(
          context,
          locals.info,
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            VideoInfo(video: video, titleAndChannelInfo: false),
          ]),
        );

    final subscribe = !hasChannel
        ? null
        : SubscribeButton(
            key: ValueKey(channelId),
            channelId: channelId,
            channelName: video.author,
            subCount: '',
            watchStyle: true,
          );

    final titleLink = InkWell(
      key: const ValueKey('watch-open-description'),
      onTap: openDescription,
      onLongPress: title.isEmpty
          ? null
          : () async {
              await Clipboard.setData(ClipboardData(text: title));
              await HapticFeedback.selectionClick();
            },
      child: Text(title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleLarge?.copyWith(
              fontSize: 20, fontWeight: FontWeight.w600, height: 1.25)),
    );

    final metadataLink = InkWell(
      onTap: openDescription,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(metadata,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ),
    );

    final channelLink = InkWell(
      borderRadius: BorderRadius.circular(24),
      onTap: hasChannel
          ? () {
              if (inPlayer) context.read<PlayerCubit>().showMiniPlayer();
              AutoRouter.of(context).push(ChannelRoute(channelId: channelId));
            }
          : null,
      child: LayoutBuilder(builder: (_, constraints) {
        return Row(children: [
          if (constraints.maxWidth >= 72) ...[
            WatchArtworkScope(
              video: video,
              child: ChannelAvatar(
                name: channel,
                images: video.authorThumbnails,
                size: 40,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(channel,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(fontSize: 16)),
                if (video.subCountText?.isNotEmpty == true)
                  Text(video.subCountText!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
        ]);
      }),
    );

    final queueAction = inPlayer && !queueDockVisible
        ? IconButton(
            key: const ValueKey('watch-open-queue'),
            tooltip: locals.videoQueue,
            icon: const Icon(Icons.playlist_play_rounded),
            onPressed: () => _openQueue(context, locals.videoQueue),
          )
        : null;

    Widget videoDetails(int? dislikes, int? likes) => WatchVideoActions(
          key: ValueKey(('watch-header-actions', video.videoId)),
          video: video,
          inPlayer: inPlayer,
          likes: likes,
          dislikes: dislikes,
          downloadIcon: downloadIcon,
          onDownload: onDownload,
          onStartAt: onStartAt,
          onOpenNotes: onOpenNotes,
          onCloseNotes: onCloseNotes,
          layout: (actions) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (inPlayer) ...[
                WatchPlaybackActions(
                    video: video,
                    trailingActions: [actions.notes, actions.download]),
                const SizedBox(height: 12),
              ],
              Column(
                key: const ValueKey('watch-details-header'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  VideoChannelCommunityLabels(
                      authorId: channelId, authorUrl: video.authorUrl),
                  titleLink,
                  if (inPlayer)
                    Row(children: [
                      const Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: PlaybackInstanceButton(
                            key: ValueKey('watch-instance-quick'),
                          ),
                        ),
                      ),
                      BlocSelector<PlayerCubit, PlayerState, bool>(
                        selector: (state) =>
                            !state.isAudio &&
                            !state.isClosing &&
                            !state.isHidden &&
                            state.currentlyPlaying?.videoId == video.videoId,
                        builder: (context, available) => available
                            ? RemoteControlButton(
                                key: const ValueKey('watch-output-picker'),
                                player: context.read<PlayerCubit>(),
                                watchOutput: true,
                              )
                            : const SizedBox.shrink(),
                      ),
                    ])
                  else
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: WatchDetailsInstanceButton(video: video),
                    ),
                  LayoutBuilder(builder: (_, constraints) {
                    final trailing = [
                      if (constraints.maxWidth < WatchVideoActions.ratingsWidth)
                        FittedBox(fit: BoxFit.scaleDown, child: actions.ratings)
                      else
                        actions.ratings,
                      if (!inPlayer) ...[actions.notes, actions.download],
                      if (queueAction != null) queueAction,
                    ];
                    final iconsWidth =
                        (trailing.length - 1) * kMinInteractiveDimension;
                    const key = ValueKey('watch-metadata-line');
                    if (constraints.maxWidth <
                        WatchVideoActions.ratingsWidth + iconsWidth + 64) {
                      return Column(
                        key: key,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          metadataLink,
                          Wrap(
                            alignment: WrapAlignment.end,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: trailing,
                          ),
                        ],
                      );
                    }
                    return Row(key: key, children: [
                      Expanded(child: metadataLink),
                      const SizedBox(width: 8),
                      ...trailing,
                    ]);
                  }),
                  LayoutBuilder(builder: (_, constraints) {
                    const minimumChannelWidth = 140.0;
                    const subscriptionWidth = 256.0;
                    const subscriptionGap = 8.0;
                    final trailing = [actions.save, actions.share];
                    final inlineWidth = minimumChannelWidth +
                        subscriptionWidth +
                        2 * subscriptionGap +
                        trailing.length * kMinInteractiveDimension;
                    final subscribeInline = subscribe != null &&
                        constraints.maxWidth >= inlineWidth &&
                        MediaQuery.textScalerOf(context).scale(14) <= 17;
                    final actionsFit = constraints.maxWidth >= 160;
                    return Column(
                      key: const ValueKey('watch-channel-line'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(children: [
                          Expanded(child: channelLink),
                          if (subscribeInline)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: subscriptionGap),
                              child: SizedBox(
                                  width: subscriptionWidth, child: subscribe),
                            ),
                          if (actionsFit) ...trailing,
                        ]),
                        if (!actionsFit)
                          Wrap(
                            alignment: WrapAlignment.end,
                            children: trailing,
                          ),
                        if (subscribe != null && !subscribeInline)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: subscribe,
                          ),
                      ],
                    );
                  }),
                ],
              ),
            ],
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (inPlayer)
            VideoDislikeMetrics(
              key: ValueKey(('watch-header-metrics', video.videoId)),
              video: video,
              builder: (context, votes) =>
                  videoDetails(votes?.dislikes, votes?.likes),
            )
          else
            videoDetails(showDislikes ? dislikes : null,
                showDislikes ? estimatedLikes : null),
          if (extraAction case final action?)
            Align(alignment: AlignmentDirectional.centerStart, child: action),
          if (player != null)
            BlocSelector<PlayerCubit, PlayerState, List<VideoChapter>>(
              bloc: player,
              selector: (_) => player.watchChapters,
              builder: (_, chapters) => WatchChaptersSection(
                  videoId: video.videoId, chapters: chapters),
            )
          else
            WatchChaptersSection.preview(video, onStartAt),
          if (!distractionFree)
            WatchPlaybackExtras(
              key: ValueKey(video.videoId),
              videoId: inPlayer ? video.videoId : null,
              wrapChild: (child) => RepositoryProvider(
                key: ValueKey(CommentsCubit.sourceKey(video)),
                create: (_) => _WatchCommentPreview(video),
                dispose: (preview) => preview.dispose(),
                child: child,
              ),
              waiting: Builder(
                builder: (context) => TextButton.icon(
                  icon: const Icon(Icons.chat_bubble_outline_rounded),
                  label: Text(locals.comments),
                  onPressed: () => _openComments(context),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 16),
                  _FlowCommentsPreview(video: video, onOpen: _openComments),
                  if (showSuggestions) ...[
                    const SizedBox(height: 14),
                    RecommendedVideos(
                      video: video,
                      watchStyle: true,
                      activeWatch: inPlayer,
                      watchGrid: relatedGrid,
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Keep initial comments, recommendations and their thumbnail requests off
/// the decoder's startup path. Once mounted, keep them through rebuffering.
class WatchPlaybackExtras extends StatefulWidget {
  final String? videoId;
  final Widget waiting;
  final Widget Function(Widget)? wrapChild;
  final Widget child;

  const WatchPlaybackExtras(
      {super.key,
      required this.videoId,
      this.waiting = const SizedBox.shrink(),
      this.wrapChild,
      required this.child});

  @override
  State<WatchPlaybackExtras> createState() => _WatchPlaybackExtrasState();
}

class _WatchPlaybackExtrasState extends State<WatchPlaybackExtras> {
  Timer? _deadline;

  bool _showForEvent(PlayerState state) {
    final event = state.mediaEvent;
    return event.type == MediaEventType.play ||
        event.type == MediaEventType.pause ||
        event.state == MediaState.pause ||
        event.state == MediaState.error ||
        event.state == MediaState.completed ||
        (event.state == MediaState.playing &&
            state.isPlaying &&
            (event.reportsPlaybackStatus ||
                event.type == MediaEventType.progress));
  }

  @override
  void initState() {
    super.initState();
    if (widget.videoId == null) return;
    final player = context.read<PlayerCubit>();
    final state = player.state;
    if (state.currentlyPlaying?.videoId == widget.videoId &&
        !state.isAudio &&
        player.playbackStatus.isWaiting &&
        !_showForEvent(state)) {
      // A stalled decoder must not indefinitely hide the rest of Watch.
      _deadline = Timer(const Duration(seconds: 8), _show);
    }
  }

  void _show() {
    _deadline?.cancel();
    if (_deadline != null) setState(() => _deadline = null);
  }

  @override
  void dispose() {
    _deadline?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _deadline == null
        ? widget.child
        : BlocListener<PlayerCubit, PlayerState>(
            listenWhen: (_, state) =>
                state.currentlyPlaying?.videoId == widget.videoId &&
                _showForEvent(state),
            listener: (_, __) => _show(),
            child: widget.waiting,
          );
    return widget.wrapChild?.call(child) ?? child;
  }
}

class _WatchCommentPreview {
  final Video video;
  CommentsCubit? _cubit;
  bool _disposed = false;

  _WatchCommentPreview(this.video);

  CommentsCubit? get cubit => _disposed
      ? null
      : (_cubit ??=
          CommentsCubit.forVideo(video, source: 'youtube', sortBy: 'top'));

  void dispose() {
    _disposed = true;
    _cubit?.close();
  }
}

/// Translates Flow's CommentsPreview.kt with the selected instance's first page.
/// Reuse a completed top page when opening or switching back to that sort.
class _FlowCommentsPreview extends StatelessWidget {
  final Video video;
  final ValueChanged<BuildContext> onOpen;

  const _FlowCommentsPreview({required this.video, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locals = AppLocalizations.of(context)!;
    final blurPreview = context
        .select((SettingsCubit cubit) => cubit.state.hideCommentsByDefault);
    return BlocBuilder<CommentsCubit, CommentsState>(
      bloc: context.read<_WatchCommentPreview>().cubit!,
      builder: (context, state) {
        final page = !state.loadingComments && state.error.isEmpty
            ? state.comments
            : null;
        final count = page?.commentCount;
        final first = page?.comments.firstOrNull;
        final snippet = first?.content.trim() ?? '';
        return Material(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            key: const ValueKey('watch-open-comments'),
            borderRadius: BorderRadius.circular(12),
            onTap: () => onOpen(context),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(
                        count != null && count > 0
                            ? '${locals.comments} · ${_watchCount(context, count)}'
                            : locals.comments,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, size: 20),
                  ]),
                  if (first != null && snippet.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    ConditionalWrap(
                      wrapIf: blurPreview,
                      wrapper: (child) => ExcludeSemantics(
                        child: ClipRect(
                          child: ImageFiltered(
                            imageFilter:
                                ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                            child: child,
                          ),
                        ),
                      ),
                      child: Row(children: [
                        WatchArtworkScope(
                          video: video,
                          child: ChannelAvatar(
                            name: first.author,
                            images: first.authorThumbnails,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(snippet,
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                        ),
                      ]),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
