import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../content_filter/community_filter.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/states/player.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../router.dart';
import '../../models/community_video_filter.dart';
import '../../models/video.dart';
import '../../models/watch_video_selection.dart';
import '../tv/components/video_item.dart';
import 'community_browse.dart';
import 'compact_video.dart';
import 'feed_video_branding.dart';
import 'recommendation_actions.dart';
import 'video_in_list.dart';
import 'video_modal_sheet.dart';

/// Re-ranks the selected instance's already-loaded related results locally.
/// This view never discovers content through an additional network provider.
class RecommendedVideos extends StatefulWidget {
  final Video video;
  final bool watchStyle;
  final bool activeWatch;
  final bool watchGrid;
  final bool television;

  const RecommendedVideos({
    super.key,
    required this.video,
    this.watchStyle = false,
    this.activeWatch = false,
    this.watchGrid = false,
    this.television = false,
  });

  @override
  State<RecommendedVideos> createState() => _RecommendedVideosState();
}

class _RecommendedVideosState extends State<RecommendedVideos> {
  late final String _profile = db.profileId;
  late final RecommendationService _engine =
      RecommendationService.forProfile(db, _profile);
  late final AppCubit _app = context.read<AppCubit>();
  late final int _session = _app.state.sessionRevision;
  List<Video>? _ranked;
  Map<String, String> _reasons = {};
  bool _available = false;
  int _revision = 0;
  final _pendingDismissals = <String>{};

  bool get _current =>
      mounted &&
      _engine.isCurrent &&
      _app.state.profileId == _profile &&
      _app.state.sessionRevision == _session;

  @override
  void initState() {
    super.initState();
    _engine.changes.addListener(_changed);
    unawaited(_rank());
  }

  void _changed() {
    if (!_current) return;
    // Apply newly blocked content immediately, before asynchronous re-ranking.
    setState(() {});
    unawaited(_rank());
  }

  Future<void> _rank() async {
    if (!_current) return;
    final revision = ++_revision;
    try {
      final result = await _engine.rankVideos(
          widget.video.recommendedVideos
              .where((item) => !item.filterHide)
              .toList(),
          surface: 'related');
      if (!_current || revision != _revision || result.cancelled) return;
      setState(() {
        _available = result.available;
        _ranked = result.available
            ? result.items.map((entry) => entry.item).toList()
            : null;
        _reasons = {
          for (final entry in result.items) entry.item.videoId: entry.reason,
        };
      });
    } catch (_) {
      // Optional local ranking must not remove the instance's related results.
      if (_current && revision == _revision) {
        setState(() {
          _ranked = null;
          _available = false;
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant RecommendedVideos oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video.videoId != widget.video.videoId ||
        oldWidget.video.recommendedVideos != widget.video.recommendedVideos) {
      _ranked = null;
      _reasons = {};
      _available = false;
      unawaited(_rank());
    }
  }

  @override
  void dispose() {
    _revision++;
    _engine.changes.removeListener(_changed);
    super.dispose();
  }

  Widget _actions(Video item,
      {bool inPlayer = false, VoidCallback? closeMenu}) {
    final relatedVideoId = widget.video.videoId;
    final generation = _engine.generation(RecommendationDomain.video);
    final reason = _reasons[item.videoId];
    return VideoRecommendationActions(
      video: item,
      reason: reason ?? '',
      ranked: _available && reason != null,
      inPlayer: inPlayer,
      onFeedback: (feedback) async {
        if (!_current ||
            widget.video.videoId != relatedVideoId ||
            generation != _engine.generation(RecommendationDomain.video)) {
          return;
        }
        final dismissing = feedback == RecommendationFeedback.notInterested;
        if (dismissing) {
          if (!_pendingDismissals.add(item.videoId)) return;
          setState(() {});
        }
        if (dismissing || feedback == RecommendationFeedback.block) {
          closeMenu?.call();
        }
        try {
          await _engine.feedback(item, RecommendationDomain.video, feedback,
              expectedGeneration: generation);
        } catch (_) {
          if (mounted && _current) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content:
                    Text(AppLocalizations.of(context)!.recommendationError)));
          }
        } finally {
          if (dismissing &&
              _pendingDismissals.remove(item.videoId) &&
              mounted) {
            setState(() {});
          }
        }
      },
    );
  }

  void _openWatchMenu(BuildContext context, Video item) {
    if (!_current) return;
    final player = context.read<PlayerCubit>().state;
    final inPlayer = player.hasVideo && !player.isMini;
    final revision = _revision;
    VideoModalSheet.showVideoModalSheet(
      context,
      item,
      inPlayer: inPlayer,
      originatingAccount: widget.video.playbackConnection?.server,
      isCurrent: () =>
          _current &&
          revision == _revision &&
          !_pendingDismissals.contains(item.videoId),
      recommendationActions: (context) => _actions(item,
          inPlayer: inPlayer, closeMenu: () => Navigator.pop(context)),
    );
  }

  void _openWatchRelated(BuildContext context, Video item) {
    if (!_current || item.isUpcoming == true) return;
    final player = context.read<PlayerCubit>();
    if (widget.activeWatch) {
      if (!player.state.isMini &&
          !player.state.isAudio &&
          !player.state.isClosing &&
          player.state.currentlyPlaying?.videoId == widget.video.videoId) {
        // Flow's PlayerBodySlot opens a related video in the active player.
        player.noteWatchSelection(item.videoId);
        unawaited(player.playVideo([item], audio: false));
      }
      return;
    }
    if (player.state.hasVideo && !player.state.isMini) player.showMiniPlayer();
    AutoRouter.of(context).push(VideoRoute(
        videoId: item.videoId,
        selection: WatchVideoSelection.fromVideo(item,
            originatingAccount: widget.video.playbackConnection?.server)));
  }

  Widget _watchRelatedList(List<Video> items) => LayoutBuilder(
        builder: (context, constraints) {
          if (widget.watchGrid && constraints.maxWidth >= 500) {
            const gap = 12.0;
            final cardWidth = (constraints.maxWidth - gap) / 2;
            return Wrap(
              spacing: gap,
              runSpacing: 16,
              children: [
                for (final item in items)
                  SizedBox(
                    width: cardWidth,
                    child: FeedVideoBranding(
                      key: ValueKey(item.videoId),
                      watchRecommendation: true,
                      video: item,
                      builder: (display) => VideoListItem(
                        video: display,
                        layout: VideoCardLayout.flowFeed,
                        showCommunityLabels: true,
                        openVideoOverride: _openWatchRelated,
                        showVideoModalSheet: _openWatchMenu,
                      ),
                    ),
                  ),
              ],
            );
          }
          return Column(children: [
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: FeedVideoBranding(
                  key: ValueKey(item.videoId),
                  watchRecommendation: true,
                  video: item,
                  builder: (display) => CompactVideo(
                    video: display,
                    onSecondaryTap: () => _openWatchMenu(context, display),
                    onTap: item.isUpcoming == true
                        ? null
                        : () => _openWatchRelated(context, display),
                    trailing: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip:
                            MaterialLocalizations.of(context).moreButtonTooltip,
                        onPressed: () => _openWatchMenu(context, display),
                        icon: const Icon(Icons.more_vert_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
              ),
          ]);
        },
      );

  Widget _tvRelatedList(List<Video> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: SizedBox(
        height: 278 + MediaQuery.textScalerOf(context).scale(20),
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          findChildIndexCallback: (key) {
            final index =
                items.indexWhere((item) => ValueKey(item.videoId) == key);
            return index < 0 ? null : index;
          },
          itemBuilder: (context, index) {
            final item = items[index];
            return SizedBox(
              key: ValueKey(item.videoId),
              width: 300,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                      child: FeedVideoBranding(
                          watchRecommendation: true,
                          video: item,
                          builder: (display) => TvVideoItem(
                                key: ValueKey('video-item-${item.videoId}'),
                                video: display,
                                autoFocus: false,
                                showCommunityLabels: true,
                                playbackInstanceVideo: (_, video) =>
                                    _current ? video : null,
                                onSelect: (context, video) {
                                  if (video.isUpcoming == true) return;
                                  AutoRouter.of(context).push(TvVideoRoute(
                                    videoId: video.videoId,
                                    playNow: true,
                                    selection: WatchVideoSelection.fromVideo(
                                        video,
                                        originatingAccount: widget
                                            .video.playbackConnection?.server),
                                  ));
                                },
                              ))),
                  if (!item.filtered) _actions(item),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_current) return const SizedBox.shrink();
    final locals = AppLocalizations.of(context)!;
    final visible =
        _engine.eligibleVideos(_ranked ?? widget.video.recommendedVideos);
    // TV masked cards and community-hidden rows retain their reveal controls.
    // They come from the loaded response and never enter the ranker.
    final revealable = _engine
        .eligibleVideos(widget.video.recommendedVideos,
            includeCommunityHidden: true, includeMasked: widget.television)
        .where((item) =>
            item.filtered ||
            videoCommunityMatches(item)
                .any((match) => match.action == CommunityAction.hide));
    final excludedIds = {..._pendingDismissals};
    return CommunityBrowse<Video>(
      items: [...visible, ...revealable]
          .where((item) => excludedIds.add(item.videoId))
          .toList(),
      match: videoCommunityMatches,
      builder: (context, items, hiddenNotice) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!widget.watchStyle && !widget.television)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(locals.recommended,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
            ),
          if (hiddenNotice != null) hiddenNotice,
          if (widget.television)
            _tvRelatedList(items)
          else if (widget.watchStyle)
            _watchRelatedList(items)
          else
            for (final item in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(children: [
                  FeedVideoBranding(
                    key: ValueKey(item.videoId),
                    watchRecommendation: true,
                    video: item,
                    builder: (display) => VideoListItem(
                      video: display,
                      showCommunityLabels: true,
                    ),
                  ),
                  _actions(item),
                ]),
              ),
        ],
      ),
    );
  }
}
