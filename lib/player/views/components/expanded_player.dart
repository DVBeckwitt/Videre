import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/video_queue.dart';
import 'package:clipious/music/views/components/music_player.dart';

import '../../../comments/views/components/comments_container.dart';
import '../../../downloads/models/downloaded_video.dart';
import '../../../settings/states/settings.dart';
import '../../../utils.dart';
import '../../../videos/models/video.dart';
import '../../../videos/views/components/info.dart';
import '../../../videos/views/components/flow_watch_body.dart';
import '../../../videos/views/components/recommended_videos.dart';
import '../../models/flow_watch_layout.dart';
import 'flow_watch_queue_dock.dart';
import 'expanded_player_details.dart';
import 'minimize_on_swipe_down.dart';
import 'playback_instance_control.dart';

class ExpandedPlayer extends StatefulWidget {
  static const minimumDetailsHeight = 2 * kMinInteractiveDimension;

  final FlowWatchLayout watchLayout;
  final FlowWatchPanelPresenter? onOpenPanel;
  final FlowWatchPanelPresenter? onOpenNotes;
  final VoidCallback? onCloseNotes;

  const ExpandedPlayer({
    super.key,
    this.watchLayout = FlowWatchLayout.compact,
    this.onOpenPanel,
    this.onOpenNotes,
    this.onCloseNotes,
  });

  @override
  State<ExpandedPlayer> createState() => _ExpandedPlayerState();
}

List<int> expandedPlayerTabs(SettingsState settings) {
  if (settings.distractionFreeMode) return const [0, 3];
  return settings.showSuggestedVideos ? const [0, 1, 2, 3] : const [0, 1, 3];
}

class _ExpandedPlayerState extends State<ExpandedPlayer> {
  late final PageController _tabController;

  int _visibleIndex(List<int> tabs, int selectedIndex) {
    final index = tabs.indexOf(selectedIndex);
    return index < 0 ? 0 : index;
  }

  double _barHeight(BuildContext context, double width,
      List<NavigationDestination> destinations) {
    if (NavigationBarTheme.of(context).labelBehavior ==
        NavigationDestinationLabelBehavior.alwaysHide) {
      return kMinInteractiveDimension;
    }
    final style = Theme.of(context).textTheme.labelMedium;
    final label = TextPainter(
      textDirection: Directionality.of(context),
      // Material NavigationBar caps destination label scaling at 1.3.
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
    );
    var height = 0.0;
    for (final destination in destinations) {
      label.text = TextSpan(text: destination.label, style: style);
      label.layout(maxWidth: width / destinations.length);
      if (label.height > height) height = label.height;
    }
    label.dispose();
    return kMinInteractiveDimension + height;
  }

  Widget _layout({
    required Expanded details,
    required List<NavigationDestination> destinations,
    required int selectedIndex,
    required ValueChanged<int> onDestinationSelected,
  }) {
    return LayoutBuilder(builder: (context, constraints) {
      final padding = MediaQuery.paddingOf(context);
      final height = _barHeight(
          context, constraints.maxWidth - padding.horizontal, destinations);
      final compact = constraints.maxHeight - padding.bottom <
          height + ExpandedPlayer.minimumDetailsHeight;
      return Column(children: [
        details,
        MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: NavigationBar(
            height: compact ? kMinInteractiveDimension : height,
            labelBehavior:
                compact ? NavigationDestinationLabelBehavior.alwaysHide : null,
            animationDuration:
                AppMotion.duration(context, const Duration(milliseconds: 500)),
            selectedIndex: selectedIndex,
            onDestinationSelected: onDestinationSelected,
            destinations: destinations,
          ),
        ),
      ]);
    });
  }

  @override
  void initState() {
    super.initState();
    final settings = context.read<SettingsCubit>().state;
    final selectedIndex =
        context.read<PlayerCubit>().state.selectedFullScreenIndex;
    _tabController = PageController(
      initialPage: _visibleIndex(expandedPlayerTabs(settings), selectedIndex),
    );
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _syncPage(int index) {
    if (_tabController.hasClients && _tabController.page?.round() == index) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _tabController.hasClients &&
          _tabController.page?.round() != index) {
        _tabController.jumpToPage(index);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    AppLocalizations locals = AppLocalizations.of(context)!;

    var player = context.read<PlayerCubit>();
    var controller = player.state;

    Video? video = controller.currentlyPlaying;
    DownloadedVideo? offlineVid = controller.offlineCurrentlyPlaying;
    var settings = context.watch<SettingsCubit>().state;

    bool isFullScreen =
        controller.fullScreenState == FullScreenState.fullScreen;
    if (!isFullScreen &&
        !controller.isMini &&
        controller.isAudio &&
        (video?.musicMetadata ?? offlineVid?.musicMetadata) != null) {
      return const MusicPlayer();
    }
    if (!isFullScreen &&
        !controller.isMini &&
        !controller.isAudio &&
        video != null &&
        !controller.isPip) {
      final wide = widget.watchLayout == FlowWatchLayout.wide;
      return FlowWatchQueue(
        builder: (context, visible, next) => Stack(
          fit: StackFit.expand,
          children: [
            MinimizeOnSwipeDown(
              key: ValueKey('flow-watch-${video.videoId}'),
              enabled: widget.watchLayout == FlowWatchLayout.compact,
              scrollable: true,
              onSwipeDown: player.showMiniPlayer,
              child: Padding(
                padding: EdgeInsets.only(bottom: visible && !wide ? 96 : 0),
                child: FlowWatchBody(
                  video: video,
                  inPlayer: true,
                  queueDockVisible: visible,
                  showRelated: !wide,
                  relatedGrid: widget.watchLayout == FlowWatchLayout.medium,
                  onOpenPanel: widget.onOpenPanel,
                  onOpenNotes: widget.onOpenNotes,
                  onCloseNotes: widget.onCloseNotes,
                ),
              ),
            ),
            if (visible && !wide)
              Positioned(
                left: 12,
                right: 12,
                bottom: 16,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 600),
                    child: FlowWatchQueueDock(
                      key: const ValueKey('watch-open-queue'),
                      next: next,
                      onOpen: () => FlowWatchBody.showQueue(context),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    bool distractionFree = settings.distractionFreeMode;
    final tabs = expandedPlayerTabs(settings);
    final selectedIndex = context
        .select((PlayerCubit value) => value.state.selectedFullScreenIndex);
    final selectedVisibleIndex = _visibleIndex(tabs, selectedIndex);

    if (video != null) {
      _syncPage(selectedVisibleIndex);
    }

    return !isFullScreen &&
            !controller.isMini &&
            (video != null || offlineVid != null)
        ? _layout(
            details: Expanded(
              child: ExpandedPlayerDetails(
                hasOnlineVideo: video != null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: innerHorizontalPadding),
                  child: video != null
                      ? PageView(
                          controller: _tabController,
                          physics: getDeviceType() == DeviceType.phone &&
                                  (distractionFree ||
                                      !settings.hideCommentsByDefault)
                              ? const BouncingScrollPhysics(
                                  parent: AlwaysScrollableScrollPhysics(),
                                )
                              : const NeverScrollableScrollPhysics(),
                          onPageChanged: (index) {
                            final tab = tabs[index];
                            if (player.state.selectedFullScreenIndex != tab) {
                              player.selectTab(tab);
                            }
                          },
                          children: <Widget>[
                            MinimizeOnSwipeDown(
                              enabled: getDeviceType() == DeviceType.phone &&
                                  !controller.isPip,
                              scrollable: true,
                              onSwipeDown: player.showMiniPlayer,
                              child: VideoInfo(
                                video: video,
                                loadDislikes: true,
                                activePlayback: true,
                              ),
                            ),
                            if (!distractionFree)
                              if (!settings.hideCommentsByDefault ||
                                  selectedIndex == 1)
                                MinimizeOnSwipeDown(
                                  enabled:
                                      getDeviceType() == DeviceType.phone &&
                                          !controller.isPip,
                                  scrollable: true,
                                  onSwipeDown: player.showMiniPlayer,
                                  child: CommentsContainer(
                                    video: video,
                                    key: ValueKey('comms-${video.videoId}'),
                                  ),
                                )
                              else
                                const SizedBox.shrink(),
                            if (settings.showSuggestedVideos)
                              SingleChildScrollView(
                                  child: RecommendedVideos(video: video)),
                            VideoQueue(
                              onDismiss: controller.isPip
                                  ? null
                                  : () => player.selectTab(0),
                            ),
                          ],
                        )
                      : LayoutBuilder(builder: (context, constraints) {
                          final queue = VideoQueue(
                            onDismiss:
                                controller.isPip ? null : player.showMiniPlayer,
                          );
                          if (constraints.maxHeight <
                              kMinInteractiveDimension) {
                            return queue;
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const PlaybackInstanceButton(
                                key: ValueKey('watch-instance-quick'),
                              ),
                              Expanded(child: queue),
                            ],
                          );
                        }),
                ),
              ),
            ),
            destinations: [
              NavigationDestination(
                  icon: const Icon(Icons.info), label: locals.info),
              if (!distractionFree)
                NavigationDestination(
                    icon: const Icon(Icons.chat_bubble),
                    label: locals.comments),
              if (settings.showSuggestedVideos)
                NavigationDestination(
                    icon: const Icon(Icons.schema), label: locals.recommended),
              NavigationDestination(
                  icon: const Icon(Icons.playlist_play),
                  label: locals.videoQueue),
            ],
            selectedIndex: selectedVisibleIndex,
            onDestinationSelected: (index) {
              if (video != null) _tabController.jumpToPage(index);
              player.selectTab(tabs[index]);
            },
          )
        : const SizedBox.shrink();
  }
}
