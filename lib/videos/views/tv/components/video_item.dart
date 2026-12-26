import 'dart:async';
import 'dart:math';

import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/router.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/states/video_in_list.dart';
import 'package:duration/duration.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../../globals.dart';
import '../../components/community_browse.dart';
import '../../components/video_preview_duration.dart';
import '../../components/video_thumbnail.dart';

/// Keeps TV grid rows tall enough for the thumbnail and three text lines.
class TvVideoGridDelegate extends SliverGridDelegate {
  static const columns = 3;

  final double _metadataHeight;

  TvVideoGridDelegate(BuildContext context)
      : _metadataHeight = _measureMetadata(context);

  static double _measureMetadata(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(style: Theme.of(context).textTheme.bodyLarge),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    // Two title lines and one channel line, including the theme's line height.
    final height = painter.preferredLineHeight * 3;
    painter.dispose();
    return height;
  }

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent / columns;
    final thumbnailHeight = max(0.0, width - TvVideoItem._endPadding) * 9 / 16;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisExtent: max(width * 13 / 16, thumbnailHeight + _metadataHeight)
          .ceilToDouble(),
    ).getLayout(constraints);
  }

  @override
  bool shouldRelayout(covariant TvVideoGridDelegate oldDelegate) =>
      _metadataHeight != oldDelegate._metadataHeight;
}

class TvVideoItem extends StatefulWidget {
  static const _endPadding = 8.0;

  final Video video;
  final bool autoFocus;
  final bool showCommunityLabels;
  final bool publicRecordingSource;
  final bool musicArtwork;
  final void Function(bool focus)? onFocusChange;
  final Function(BuildContext context, Video video)? onSelect;
  final Video? Function(BuildContext context, Video video)?
      playbackInstanceVideo;
  final Future<void> Function(BuildContext context, Video video)?
      onChoosePlaybackInstance;

  const TvVideoItem(
      {super.key,
      required this.video,
      required this.autoFocus,
      this.showCommunityLabels = false,
      this.publicRecordingSource = false,
      this.musicArtwork = false,
      this.onSelect,
      this.playbackInstanceVideo,
      this.onChoosePlaybackInstance,
      this.onFocusChange});

  @override
  State<TvVideoItem> createState() => _TvVideoItemState();
}

class _TvVideoItemState extends State<TvVideoItem> {
  ({PhysicalKeyboardKey key, Duration started, bool held})? _selectPress;
  Timer? _selectHoldTimer;
  bool _choosingInstance = false;

  void _clearSelectPress() {
    _selectHoldTimer?.cancel();
    _selectHoldTimer = null;
    _selectPress = null;
  }

  @override
  void dispose() {
    _clearSelectPress();
    super.dispose();
  }

  Video _watchRecording(Video video) => widget.publicRecordingSource
      ? WatchVideoSelection.fromPublicListing(video)
      : video;

  // The cubit owns the local reveal, but the listing can refresh in place.
  // Always take the playback source and metadata from the displayed row.
  Video _displayedVideo(VideoInListState state) =>
      widget.video.filtered && state.video?.filtered == false
          ? widget.video.copyWith(filtered: false)
          : widget.video;

  Video? _instanceVideo(BuildContext context, Video video) {
    if (video.filtered || video.filterHide || video.isUpcoming == true) {
      return null;
    }
    final resolve = widget.playbackInstanceVideo;
    final entry = resolve != null
        ? resolve(context, video)
        : widget.onSelect == null
            ? _watchRecording(video)
            : null;
    return entry?.canRoutePublicly == true ? entry : null;
  }

  bool _canChooseInstance(BuildContext context, Video video) {
    if (widget.onChoosePlaybackInstance != null) {
      return !video.filtered && !video.filterHide && video.isUpcoming != true;
    }
    final entry = _instanceVideo(context, video);
    return entry != null &&
        context.read<PlayerCubit?>()?.canPlayVideoOnInstance(entry) == true;
  }

  (String, String, String)? _playbackAccount(Video video) {
    final account = (video.playbackConnection ?? video.backendPlayback)?.server;
    return account == null
        ? null
        : (account.profileId, account.accountId, account.url);
  }

  Future<void> _chooseInstance(BuildContext context, Video row) async {
    if (_choosingInstance) return;
    final choose = widget.onChoosePlaybackInstance;
    final action = choose == null
        ? _defaultInstanceAction(context, row)
        : () => choose(context, row);
    if (action == null) return;
    _choosingInstance = true;
    try {
      await action();
    } finally {
      _choosingInstance = false;
    }
  }

  Future<void> Function()? _defaultInstanceAction(
      BuildContext context, Video row) {
    final entry = _instanceVideo(context, row);
    if (entry == null) return null;
    final playbackAccount = _playbackAccount(entry);

    Video? liveEntry() {
      if (!context.mounted) return null;
      final displayed = _displayedVideo(context.read<VideoInListCubit>().state);
      final live = _instanceVideo(context, displayed);
      if (live == null ||
          live.videoId != entry.videoId ||
          live.queueEntryId != entry.queueEntryId ||
          (live.musicMetadata == null) != (entry.musicMetadata == null) ||
          _playbackAccount(live) != playbackAccount ||
          context.read<PlayerCubit?>()?.canPlayVideoOnInstance(live) != true) {
        return null;
      }
      return live;
    }

    return playbackInstanceAction(context, entry,
        isCurrent: () => liveEntry() != null,
        onSelect: (choice) async {
          final live = liveEntry();
          if (live == null) return;
          if (live.musicMetadata == null) {
            await TvPlayerScreen.playOnInstance(context, live, choice);
          } else {
            await MusicScreen.playSongOnTvInstance(context, live, choice,
                isCurrent: () => liveEntry() != null);
          }
        });
  }

  KeyEventResult _handleKey(BuildContext context, Video video, KeyEvent event) {
    final menu = event.logicalKey == LogicalKeyboardKey.contextMenu;
    final select =
        isOk(event.logicalKey, physicalKeyboardKey: event.physicalKey);
    if (event is KeyDownEvent && select && !event.synthesized) {
      _clearSelectPress();
      final key = event.physicalKey;
      final started = event.timeStamp;
      _selectPress = (key: key, started: started, held: false);
      _selectHoldTimer = Timer(kLongPressTimeout, () {
        _selectPress = (key: key, started: started, held: true);
      });
      return KeyEventResult.handled;
    }
    final press = _selectPress;
    final matchingPress = select && press?.key == event.physicalKey;
    if (event is KeyRepeatEvent && matchingPress && !event.synthesized) {
      if (_canChooseInstance(context, video)) {
        _selectPress =
            (key: event.physicalKey, started: press!.started, held: true);
      }
      return KeyEventResult.handled;
    }
    if (event is! KeyUpEvent) return KeyEventResult.ignored;
    if (menu && _canChooseInstance(context, video)) {
      unawaited(_chooseInstance(context, video));
      return KeyEventResult.handled;
    }
    if (!matchingPress) return KeyEventResult.ignored;
    _clearSelectPress();
    if (event.synthesized) return KeyEventResult.handled;
    final held =
        press!.held || event.timeStamp - press.started >= kLongPressTimeout;
    if (held && _canChooseInstance(context, video)) {
      unawaited(_chooseInstance(context, video));
    } else if (video.filtered) {
      context.read<VideoInListCubit>().showVideoDetails();
    } else if (widget.onSelect case final onSelect?) {
      onSelect(context, video);
    } else if (widget.video.isUpcoming != true) {
      AutoRouter.of(context).push(TvVideoRoute(
          videoId: video.videoId,
          playNow: true,
          selection: WatchVideoSelection.fromVideo(_watchRecording(video),
              originatingAccount: context.read<AppCubit?>()?.state.server)));
    }
    return KeyEventResult.handled;
  }

  Widget _durationBadge(int? seconds, TextTheme textTheme) {
    if (seconds == null) return const SizedBox.shrink();
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(5),
      ),
      padding: const EdgeInsets.all(3),
      child: Text(
        prettyDurationCustom(Duration(seconds: seconds)),
        style: textTheme.bodySmall?.copyWith(color: Colors.white),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    ColorScheme colors = Theme.of(context).colorScheme;
    TextTheme textTheme = Theme.of(context).textTheme;
    var locals = AppLocalizations.of(context)!;
    TextStyle filterStyle = (textTheme.bodySmall ?? const TextStyle())
        .copyWith(color: colors.secondary.withValues(alpha: 0.7));
    final premiereTimestamp = video.premiereTimestamp;
    final untilPremiere = video.isUpcoming == true && premiereTimestamp != null
        ? DateTime.fromMillisecondsSinceEpoch(premiereTimestamp * 1000)
            .difference(DateTime.now())
        : Duration.zero;
    Widget labeledThumbnail(Widget child, {required bool showInstanceHint}) {
      final image = widget.showCommunityLabels
          ? labelVideoThumbnail(video, child, focusable: false)
          : child;
      return Stack(children: [
        image,
        if (showInstanceHint)
          PositionedDirectional(
            start: 8,
            end: 8,
            bottom: 28,
            child: Align(
              alignment: AlignmentDirectional.bottomStart,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Text(
                    locals.tvPlaybackInstanceHint,
                    style:
                        textTheme.bodySmall?.copyWith(color: colors.onSurface),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          ),
      ]);
    }

    return BlocProvider(
      key: ValueKey((video.videoId, video.queueEntryId, video.filtered)),
      create: (context) =>
          VideoInListCubit(VideoInListState(video: video, offlineVideo: null)),
      child: BlocBuilder<VideoInListCubit, VideoInListState>(
        builder: (context, state) => DefaultTextStyle(
          style: textTheme.bodyLarge!,
          child: Padding(
            padding: const EdgeInsets.only(right: TvVideoItem._endPadding),
            child: Focus(
                onFocusChange: (focused) {
                  if (!focused) _clearSelectPress();
                  widget.onFocusChange?.call(focused);
                },
                onKeyEvent: (_, event) =>
                    _handleKey(context, _displayedVideo(state), event),
                autofocus: widget.autoFocus,
                child: Builder(builder: (ctx) {
                  final FocusNode focusNode = Focus.of(ctx);
                  final bool hasFocus = focusNode.hasFocus;
                  final displayed = _displayedVideo(state);
                  final canChooseInstance =
                      _canChooseInstance(context, displayed);
                  Widget thumbnail(Widget child) => labeledThumbnail(child,
                      showInstanceHint: hasFocus && canChooseInstance);
                  return GestureDetector(
                    onLongPress: canChooseInstance
                        ? () => unawaited(_chooseInstance(context, displayed))
                        : null,
                    child: AnimatedScale(
                      curve: Curves.easeInOutQuad,
                      duration:
                          AppMotion.duration(context, animationDuration ~/ 2),
                      scale: hasFocus ? 1 : 0.9,
                      child: AnimatedContainer(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(15),
                            color: colors.primaryContainer
                                .withValues(alpha: hasFocus ? 1 : 0),
                          ),
                          duration: AppMotion.duration(context),
                          child: AspectRatio(
                            aspectRatio: 16 / 13,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.start,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                (state.video?.filtered ?? false)
                                    ? AspectRatio(
                                        aspectRatio: 16 / 9,
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color: colors.secondaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          padding: const EdgeInsets.all(5),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceAround,
                                            children: [
                                              Text(
                                                locals.videoFiltered,
                                                style: filterStyle,
                                              ),
                                              ...video.matchedFilters
                                                  .map((e) => Text(
                                                        e.localizedLabel(
                                                            locals, context),
                                                        style: filterStyle,
                                                      )),
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 16.0),
                                                child: Text(
                                                  locals.videoFilterTapToReveal,
                                                  style: filterStyle,
                                                ),
                                              )
                                            ],
                                          ),
                                        ),
                                      )
                                    : Flexible(
                                        // Give the text its actual line height,
                                        // including fallback font metrics.
                                        child: thumbnail(VideoThumbnailView(
                                            musicArtwork: widget.musicArtwork,
                                            musicThumbnails:
                                                video.musicMetadata?.thumbnails,
                                            videoId: video.videoId,
                                            images: video.videoThumbnails,
                                            deArrowThumbnail:
                                                video.deArrowThumbnailUrl,
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.all(8.0),
                                              child: Container(
                                                alignment:
                                                    Alignment.bottomRight,
                                                child: Row(
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.end,
                                                  children:
                                                      untilPremiere >
                                                              Duration.zero
                                                          ? [
                                                              Text(locals.premieresIn(
                                                                  prettyDuration(
                                                                      untilPremiere,
                                                                      maxUnits:
                                                                          1))),
                                                            ]
                                                          : [
                                                              if (state.progress >
                                                                      0.05 &&
                                                                  !state
                                                                      .watched)
                                                                Expanded(
                                                                  child:
                                                                      Container(
                                                                    margin: const EdgeInsets
                                                                        .only(
                                                                        right:
                                                                            8),
                                                                    alignment:
                                                                        Alignment
                                                                            .centerLeft,
                                                                    height: 5,
                                                                    width: double
                                                                        .infinity,
                                                                    decoration:
                                                                        BoxDecoration(
                                                                      color: colors
                                                                          .secondaryContainer,
                                                                      borderRadius:
                                                                          BorderRadius.circular(
                                                                              20),
                                                                    ),
                                                                    child:
                                                                        FractionallySizedBox(
                                                                      widthFactor:
                                                                          state
                                                                              .progress,
                                                                      heightFactor:
                                                                          1,
                                                                      child:
                                                                          Container(
                                                                        decoration:
                                                                            BoxDecoration(
                                                                          color: state.watched
                                                                              ? colors.primaryContainer
                                                                              : colors.primary,
                                                                          borderRadius:
                                                                              BorderRadius.circular(20),
                                                                        ),
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                              if (state.watched)
                                                                Container(
                                                                  margin:
                                                                      const EdgeInsets
                                                                          .only(
                                                                          right:
                                                                              8),
                                                                  padding:
                                                                      const EdgeInsets
                                                                          .all(
                                                                          5),
                                                                  decoration: BoxDecoration(
                                                                      color: colors
                                                                          .primaryContainer,
                                                                      shape: BoxShape
                                                                          .circle),
                                                                  child: Icon(
                                                                    Icons.check,
                                                                    size: 15,
                                                                    color: colors
                                                                        .primary,
                                                                  ),
                                                                ),
                                                              VideoPreviewDuration(
                                                                video: video,
                                                                builder: (_,
                                                                        seconds) =>
                                                                    _durationBadge(
                                                                        seconds,
                                                                        textTheme),
                                                              ),
                                                            ],
                                                ),
                                              ),
                                            )))),
                                Padding(
                                  padding: const EdgeInsets.only(left: 8.0),
                                  child: Text(
                                    (state.video?.filtered ?? false)
                                        ? '**********'
                                        : video.title ?? '',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: colors.primary),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(left: 8.0),
                                  child: Text(
                                    video.author ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(color: colors.secondary),
                                  ),
                                ),
                              ],
                            ),
                          )),
                    ),
                  );
                })),
          ),
        ),
      ),
    );
  }
}
