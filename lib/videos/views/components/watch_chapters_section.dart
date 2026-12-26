import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/video.dart';
import '../../models/video_chapter.dart';
import 'watch_chapter_list.dart';

typedef _ChapterSession = ({String profile, int revision, bool ready});

/// The active video's chapters in the Watch page's scroll.
class WatchChaptersSection extends StatelessWidget {
  const WatchChaptersSection({
    super.key,
    required this.videoId,
    required this.chapters,
    this.onStartAt,
  });

  final String videoId;
  final List<VideoChapter> chapters;
  final Future<void> Function(Duration)? onStartAt;

  static Widget preview(Video video, Future<void> Function(Duration)? start) {
    if (start == null || video.liveNow == true || video.isUpcoming == true) {
      return const SizedBox.shrink();
    }
    return WatchChaptersSection(
      videoId: video.videoId,
      chapters: video.chaptersFor(Duration(seconds: video.lengthSeconds ?? 0)),
      onStartAt: start,
    );
  }

  bool _activeWatch(PlayerState state) =>
      state.currentlyPlaying?.videoId == videoId &&
      state.offlineCurrentlyPlaying == null &&
      !state.isAudio &&
      !state.isHidden &&
      !state.isMini &&
      !state.isPip &&
      !state.isClosing &&
      state.fullScreenState != FullScreenState.fullScreen;

  static _ChapterSession _session(AppState state) => (
        profile: state.profileId,
        revision: state.sessionRevision,
        ready: !state.globalLoading && !state.sessionRecoveryRequired,
      );

  @override
  Widget build(BuildContext context) {
    if (chapters.isEmpty) return const SizedBox.shrink();

    final player = context.read<PlayerCubit>();
    final app = player.settings.appCubit;
    return BlocSelector<AppCubit, AppState, _ChapterSession>(
      bloc: app,
      selector: _session,
      builder: (context, session) => session.ready
          ? _watchChapters(context, player, session)
          : const SizedBox.shrink(),
    );
  }

  Widget _watchChapters(
      BuildContext context, PlayerCubit player, _ChapterSession session) {
    final database = db;
    if (database.profileId != session.profile) return const SizedBox.shrink();

    final app = player.settings.appCubit;
    bool sameSession() =>
        context.mounted &&
        !player.isClosed &&
        !app.isClosed &&
        identical(db, database) &&
        database.profileId == session.profile &&
        _session(app.state) == session;

    if (onStartAt case final start?) {
      final route = ModalRoute.of(context);
      return _ChapterRail(
        key: ValueKey((videoId, session)),
        chapters: chapters,
        active: -1,
        onJump: (position) {
          if (sameSession() && route?.isCurrent != false) start(position);
        },
      );
    }

    return BlocSelector<
        PlayerCubit,
        PlayerState,
        ({
          bool visible,
          bool enabled,
          int occurrence,
          String? queueId,
          int active
        })>(
      bloc: player,
      selector: (state) {
        final visible = _activeWatch(state);
        return (
          visible: visible,
          enabled: visible && player.canOpenWatchChapters,
          occurrence: player.playbackOccurrenceRevision,
          queueId: state.currentQueueId,
          active: visible
              ? VideoChapter.activeIndexAt(chapters, state.position)
              : -1,
        );
      },
      builder: (context, selection) {
        if (!selection.visible) return const SizedBox.shrink();

        bool isCurrent() =>
            context.mounted &&
            sameSession() &&
            player.playbackOccurrenceRevision == selection.occurrence &&
            player.state.currentQueueId == selection.queueId &&
            _activeWatch(player.state) &&
            player.canOpenWatchChapters &&
            listEquals(chapters, player.watchChapters);

        return _ChapterRail(
          key: ValueKey((session, selection.occurrence, selection.queueId)),
          chapters: chapters,
          active: selection.active,
          onJump: selection.enabled
              ? (position) =>
                  player.seekWatchChapter(position, isCurrent: isCurrent)
              : null,
        );
      },
    );
  }
}

class _ChapterRail extends StatefulWidget {
  const _ChapterRail(
      {super.key,
      required this.chapters,
      required this.active,
      required this.onJump});

  final List<VideoChapter> chapters;
  final int active;
  final ValueChanged<Duration>? onJump;

  @override
  State<_ChapterRail> createState() => _ChapterRailState();
}

class _ChapterRailState extends State<_ChapterRail> {
  bool _expanded = false;
  final _scroll = ScrollController(keepScrollOffset: false);
  double _extent = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_ChapterRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.chapters, widget.chapters)) {
      _expanded = false;
      _revealActive(animate: false);
    } else if (widget.active != oldWidget.active) {
      _revealActive();
    }
  }

  void _revealActive({bool animate = true}) {
    if (widget.active < 0 || _expanded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || widget.active < 0) return;
      final position = _scroll.position;
      final start = widget.active * _extent;
      if (position.pixels <= start &&
          start + _extent <= position.pixels + position.viewportDimension) {
        return;
      }
      final target = start.clamp(0.0, position.maxScrollExtent).toDouble();
      if (animate) {
        AppMotion.scrollTo(context, _scroll, target);
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final chapters = widget.chapters;
    final current = widget.active < 0 ? null : chapters[widget.active];
    final scale = MediaQuery.textScalerOf(context);
    final extent = 36 + scale.scale(14) * 8.5;
    if (_extent != extent) {
      _extent = extent;
      _revealActive(animate: false);
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        key: const ValueKey('watch-chapters-section'),
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          Semantics(
            expanded: _expanded,
            child: ListTile(
              key: const ValueKey('watch-open-chapters'),
              dense: true,
              minTileHeight: kMinInteractiveDimension,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              leading: const Icon(Icons.view_timeline_outlined),
              horizontalTitleGap: 8,
              title: Row(children: [
                Flexible(
                    child: Text(AppLocalizations.of(context)!.videoChapters,
                        style: theme.textTheme.titleSmall)),
                const SizedBox(width: 8),
                Text('${chapters.length}',
                    style: theme.textTheme.labelMedium
                        ?.copyWith(color: colors.onSurfaceVariant)),
              ]),
              subtitle: current == null
                  ? null
                  : Text(
                      '${prettyDurationCustom(current.start)} · ${current.title}',
                      key: const ValueKey('watch-current-chapter'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: Icon(_expanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded),
              onTap: () {
                setState(() => _expanded = !_expanded);
                if (!_expanded) _revealActive(animate: false);
              },
            ),
          ),
          if (_expanded)
            WatchChapterRows(
                chapters: chapters,
                active: widget.active,
                inline: true,
                onJump: widget.onJump)
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SizedBox(
                height: 22 + scale.scale(12) * 1.5 + scale.scale(14) * 2.6,
                child: ListView.builder(
                  key: const ValueKey('watch-chapter-rail'),
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                  itemExtent: extent,
                  itemCount: chapters.length,
                  itemBuilder: (context, index) => _tile(context, index),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _tile(BuildContext context, int index) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final selected = index == widget.active;
    final chapter = widget.chapters[index];
    final jump = widget.onJump;
    final foreground = selected ? colors.onPrimaryContainer : colors.onSurface;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: Semantics(
        selected: selected,
        button: true,
        enabled: jump != null,
        child: Material(
          color: selected
              ? colors.primaryContainer
              : colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey(('watch-chapter-jump', index)),
            onTap: jump == null ? null : () => jump(chapter.start),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Icon(
                          selected
                              ? Icons.graphic_eq_rounded
                              : Icons.play_arrow_rounded,
                          size: 16,
                          color: foreground),
                      const SizedBox(width: 4),
                      Flexible(
                          child: Text(prettyDurationCustom(chapter.start),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelMedium
                                  ?.copyWith(color: foreground, height: 1.25))),
                    ]),
                    const SizedBox(height: 4),
                    Expanded(
                        child: Text(chapter.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                                color: foreground,
                                height: 1.25,
                                fontWeight: FontWeight.w600))),
                  ]),
            ),
          ),
        ),
      ),
    );
  }
}
