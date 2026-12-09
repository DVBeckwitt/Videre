import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/video_chapter.dart';
import 'watch_chapter_list.dart';

typedef _ChapterSession = ({String profile, int revision, bool ready});

/// The active video's chapters in the Watch page's scroll.
class WatchChaptersSection extends StatelessWidget {
  const WatchChaptersSection({
    super.key,
    required this.videoId,
    required this.chapters,
  });

  final String videoId;
  final List<VideoChapter> chapters;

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
    final theme = Theme.of(context);
    final locals = AppLocalizations.of(context)!;
    return BlocSelector<PlayerCubit, PlayerState,
        ({bool visible, int occurrence, String? queueId, int active})>(
      bloc: player,
      selector: (state) {
        final visible = _activeWatch(state);
        return (
          visible: visible,
          occurrence: player.playbackOccurrenceRevision,
          queueId: state.currentQueueId,
          active: visible
              ? chapters
                  .lastIndexWhere((chapter) => chapter.start <= state.position)
              : -1,
        );
      },
      builder: (context, selection) {
        if (!selection.visible) return const SizedBox.shrink();

        bool isCurrent() {
          final state = player.state;
          return context.mounted &&
              !player.isClosed &&
              identical(db, database) &&
              database.profileId == session.profile &&
              _session(app.state) == session &&
              player.playbackOccurrenceRevision == selection.occurrence &&
              state.currentQueueId == selection.queueId &&
              _activeWatch(state) &&
              state.backendRecovery == null &&
              state.mediaEvent.state != MediaState.error &&
              player.canSeekCurrentMedia;
        }

        final current =
            selection.active < 0 ? null : chapters[selection.active];
        return KeyedSubtree(
          key: ValueKey((
            session.profile,
            session.revision,
            selection.occurrence,
            selection.queueId
          )),
          child: Material(
            key: const ValueKey('watch-chapters-section'),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            color: theme.colorScheme.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: const ValueKey('watch-open-chapters'),
              tilePadding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 0),
              shape: const Border(),
              collapsedShape: const Border(),
              title:
                  Text(locals.videoChapters, style: theme.textTheme.titleSmall),
              subtitle: current == null
                  ? null
                  : Text(
                      '${prettyDurationCustom(current.start)} · ${current.title}',
                      key: const ValueKey('watch-current-chapter'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              children: [
                WatchChapterList(
                  player: player,
                  chapters: chapters,
                  isCurrent: isCurrent,
                  showHeading: false,
                  inline: true,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
