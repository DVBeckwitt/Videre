import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/video_chapter.dart';

class WatchChapterList extends StatelessWidget {
  final PlayerCubit player;
  final List<VideoChapter> chapters;
  final bool Function() isCurrent;
  final bool showHeading;
  final bool tv;
  final bool inline;

  const WatchChapterList({
    super.key,
    required this.player,
    required this.chapters,
    required this.isCurrent,
    required this.showHeading,
    this.tv = false,
    this.inline = false,
  });

  static Future<void> showOffline(BuildContext context,
      {bool tv = false}) async {
    final player = context.read<PlayerCubit>();
    if (!player.canOpenOfflineChapters) return;
    final profile = db.profileId;
    final occurrence = player.playbackOccurrenceRevision;
    final queueId = player.state.currentQueueId;
    final download = player.state.offlineCurrentlyPlaying;

    final panel = WatchChapterList(
      player: player,
      chapters: player.watchChapters,
      isCurrent: () =>
          !player.isClosed &&
          db.profileId == profile &&
          player.playbackOccurrenceRevision == occurrence &&
          player.state.currentQueueId == queueId &&
          player.state.offlineCurrentlyPlaying == download &&
          player.canOpenOfflineChapters,
      showHeading: true,
      tv: tv,
    );

    if (tv) {
      await showDialog<void>(
        context: context,
        useRootNavigator: false,
        animationStyle: AppMotion.dialogStyle(context),
        builder: (context) => PlayerModalBackHandler(
          child: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (!isOk(event.logicalKey,
                  physicalKeyboardKey: event.physicalKey)) {
                return KeyEventResult.ignored;
              }
              // Activate on release so the transport cannot receive the
              // closing dialog's Select and immediately reopen it.
              if (event is KeyUpEvent) {
                final focused = FocusManager.instance.primaryFocus?.context;
                if (focused != null) {
                  Actions.maybeInvoke(focused, const ActivateIntent());
                }
              }
              return KeyEventResult.handled;
            },
            child: Dialog(
              child: SizedBox(
                width: 440,
                height: MediaQuery.sizeOf(context).height * .65,
                child: panel,
              ),
            ),
          ),
        ),
      );
    } else {
      await showSafeModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (context) => PlayerModalBackHandler(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .72,
            child: panel,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final locals = AppLocalizations.of(context)!;
    return BlocSelector<PlayerCubit, PlayerState, ({bool enabled, int active})>(
      bloc: player,
      selector: (state) {
        final enabled = isCurrent();
        return (
          enabled: enabled,
          active: enabled
              ? chapters
                  .lastIndexWhere((chapter) => chapter.start <= state.position)
              : -1,
        );
      },
      builder: (context, selection) {
        final rows = ListView.builder(
          key: const ValueKey('watch-chapter-list'),
          shrinkWrap: inline,
          primary: inline ? false : null,
          physics: inline ? const NeverScrollableScrollPhysics() : null,
          padding: inline ? EdgeInsets.zero : null,
          itemCount: chapters.length,
          itemBuilder: (context, index) {
            final chapter = chapters[index];
            return ListTile(
              autofocus: tv && index == 0,
              title: Text(chapter.title),
              trailing: Text(prettyDurationCustom(chapter.start)),
              selected: index == selection.active,
              selectedColor: colors.onSecondaryContainer,
              selectedTileColor: colors.secondaryContainer,
              enabled: selection.enabled,
              onTap: selection.enabled
                  ? () {
                      if (!isCurrent()) return;
                      if (inline) {
                        player.seekWatchChapter(chapter.start,
                            isCurrent: isCurrent);
                      } else {
                        player.seek(chapter.start);
                      }
                      if (tv) Navigator.of(context).pop();
                    }
                  : null,
            );
          },
        );
        if (inline) return rows;

        final current = selection.active < 0
            ? null
            : Text(
                key: const ValueKey('watch-current-chapter'),
                chapters[selection.active].title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              );
        return Column(
          children: [
            if (showHeading || current != null)
              ListTile(
                title: showHeading ? Text(locals.videoChapters) : current,
                subtitle: showHeading ? current : null,
                trailing: showHeading
                    ? IconButton(
                        tooltip:
                            MaterialLocalizations.of(context).closeButtonLabel,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(context).pop(),
                      )
                    : null,
              ),
            Expanded(child: rows),
          ],
        );
      },
    );
  }
}
