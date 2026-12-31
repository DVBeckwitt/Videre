import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/video_queue.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class DesktopQueue extends StatelessWidget {
  const DesktopQueue({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (music, count) = context.select((PlayerCubit player) {
      final state = player.state;
      final entries =
          state.videos.isNotEmpty ? state.videos : state.offlineVideos;
      return (player.isMusicAudio, entries.length);
    });
    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 8, 12),
            child: Row(
              children: [
                Icon(
                    music
                        ? Icons.queue_music_rounded
                        : Icons.playlist_play_rounded,
                    color: colors.primary),
                const SizedBox(width: 10),
                Flexible(
                  child: Semantics(
                    header: true,
                    child: Text(locals.musicQueue,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 10),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      child: Text('$count', style: theme.textTheme.labelMedium),
                    ),
                  ),
                ],
                const Spacer(),
                IconButton(
                  tooltip:
                      '${MaterialLocalizations.of(context).closeButtonTooltip}  Ctrl+J',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.outlineVariant),
          Expanded(
            child: count == 0
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(locals.videoQueueEmpty,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: colors.onSurfaceVariant)),
                    ),
                  )
                : music
                    ? const MusicQueue()
                    : const VideoQueue(),
          ),
        ],
      ),
    );
  }
}
