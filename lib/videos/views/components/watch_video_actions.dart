import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/states/player.dart';
import '../../../utils.dart';
import '../../models/video.dart';
import '../../states/add_to_playlist.dart';
import 'add_to_playlist_dialog.dart';
import 'download_modal_sheet.dart';
import 'watch_notes_button.dart';

typedef WatchVideoActionSlots = ({
  Widget ratings,
  Widget save,
  Widget share,
  Widget notes,
  Widget download,
});

/// Supplies Watch actions from one playlist controller to the rows that use them.
class WatchVideoActions extends StatelessWidget {
  static const double _ratingWidth = 56;
  static const double ratingsWidth = 2 * _ratingWidth + 1;

  final Video video;
  final bool inPlayer;
  final Widget Function(WatchVideoActionSlots) layout;
  final int? likes;
  final int? dislikes;
  final IconData downloadIcon;
  final VoidCallback? onDownload;
  final Future<void> Function(Duration)? onStartAt;
  final void Function(String title, Widget child, bool scrollable)? onOpenNotes;
  final VoidCallback? onCloseNotes;

  const WatchVideoActions({
    super.key,
    required this.video,
    required this.inPlayer,
    required this.layout,
    this.likes,
    this.dislikes,
    this.downloadIcon = Icons.download_rounded,
    this.onDownload,
    this.onStartAt,
    this.onOpenNotes,
    this.onCloseNotes,
  });

  void _openSave(BuildContext context, AddToPlaylistCubit cubit) {
    final database = db;
    final profile = database.profileId;
    final app = context.read<AppCubit?>();
    final session = app?.state;
    final player = inPlayer ? context.read<PlayerCubit>() : null;
    final occurrence = player?.playbackOccurrenceRevision;
    final queueId = player?.state.currentQueueId;

    bool isCurrent() =>
        context.mounted &&
        !cubit.isClosed &&
        identical(db, database) &&
        database.profileId == profile &&
        (app == null ||
            (!app.isClosed &&
                !app.state.globalLoading &&
                !app.state.sessionRecoveryRequired &&
                app.state.profileId == session?.profileId &&
                app.state.sessionRevision == session?.sessionRevision &&
                app.state.server == session?.server)) &&
        (player == null ||
            (!player.isClosed &&
                player.playbackOccurrenceRevision == occurrence &&
                player.state.currentQueueId == queueId &&
                player.state.currentlyPlaying?.videoId == video.videoId));

    if (isCurrent()) {
      AddToPlaylistDialog.showForVideo(context, cubit,
          inPlayer: inPlayer, isCurrent: isCurrent);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session =
        context.select((AppCubit? app) => app?.state.sessionRevision);
    return BlocProvider(
      key: ValueKey((session, video.videoId)),
      create: (_) => AddToPlaylistCubit(AddToPlaylistController(video.videoId),
          video: video),
      child: BlocBuilder<AddToPlaylistCubit, AddToPlaylistController>(
        builder: (context, state) {
          final cubit = context.read<AddToPlaylistCubit>();
          final locals = AppLocalizations.of(context)!;
          final colors = Theme.of(context).colorScheme;
          final foreground = colors.onSurfaceVariant;
          final controlsStyle = IconButton.styleFrom(
            foregroundColor: foreground,
            iconSize: 20,
            minimumSize: const Size.square(kMinInteractiveDimension),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.standard,
          );
          final numberFormat = NumberFormat.compact(locale: locals.localeName);
          String? count(int? value) =>
              value == null || value < 0 ? null : numberFormat.format(value);
          final likeCount = count(video.likeCount ?? likes);
          final dislikeCount = count(dislikes);
          final likeLabel = state.isVideoLiked
              ? locals.watchUnlikeVideo
              : locals.watchLikeVideo;
          final likeMetric = likeCount != null && video.likeCount == null
              ? locals.watchEstimatedLikeCount(likeCount)
              : likeCount;
          final likeDescription =
              likeMetric == null ? likeLabel : '$likeLabel, $likeMetric';
          final toggleLike = state.loading ? null : cubit.toggleLike;
          final dislikeLabel = dislikeCount == null
              ? locals.watchDislikes
              : '${locals.watchDislikes}, $dislikeCount';
          final ratings = SizedBox(
            key: const ValueKey('watch-ratings'),
            width: ratingsWidth,
            height: kMinInteractiveDimension,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  top: 4,
                  bottom: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(24),
                    ),
                  ),
                ),
                Row(children: [
                  SizedBox(
                    width: _ratingWidth,
                    height: kMinInteractiveDimension,
                    child: Semantics(
                      label: likeDescription,
                      button: true,
                      enabled: toggleLike != null,
                      toggled: state.isVideoLiked,
                      onTap: toggleLike,
                      excludeSemantics: true,
                      child: IconButton(
                        key: const ValueKey('watch-like'),
                        tooltip: likeDescription,
                        style: controlsStyle,
                        isSelected: state.isVideoLiked,
                        onPressed: toggleLike,
                        icon: _Reaction(
                          icon: state.isVideoLiked
                              ? Icons.thumb_up
                              : Icons.thumb_up_outlined,
                          count: likeCount,
                        ),
                      ),
                    ),
                  ),
                  ColoredBox(
                    color: colors.outlineVariant,
                    child: const SizedBox(width: 1, height: 16),
                  ),
                  SizedBox(
                    width: _ratingWidth,
                    height: kMinInteractiveDimension,
                    child: Center(
                      key: const ValueKey('watch-dislike-count'),
                      child: Tooltip(
                        message: dislikeLabel,
                        child: IconTheme(
                          data: IconThemeData(
                            color: dislikeCount == null
                                ? foreground.withValues(alpha: 0.55)
                                : foreground,
                          ),
                          child: ExcludeSemantics(
                            child: _Reaction(
                              icon: Icons.thumb_down_outlined,
                              count: dislikeCount,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ]),
              ],
            ),
          );

          return KeyedSubtree(
            key: const ValueKey('watch-video-actions'),
            child: layout((
              ratings: ratings,
              save: IconButton(
                key: const ValueKey('watch-save'),
                tooltip: locals.musicSaveToPlaylist,
                style: controlsStyle,
                onPressed:
                    state.loading ? null : () => _openSave(context, cubit),
                icon: const Icon(Icons.bookmark_border_rounded),
              ),
              share: IconButton(
                key: const ValueKey('watch-share'),
                tooltip: locals.share,
                style: controlsStyle,
                icon: const Icon(Icons.share_outlined),
                onPressed: () => showSharingSheet(context, video,
                    showTimestampOption: inPlayer, inPlayer: inPlayer),
              ),
              notes: WatchNotesButton(
                videoId: video.videoId,
                onStartAt: onStartAt,
                onOpenPanel: onOpenNotes,
                onClosePanel: onCloseNotes,
              ),
              download: IconButton(
                key: const ValueKey('watch-download'),
                tooltip: locals.download,
                style: controlsStyle,
                icon: Icon(downloadIcon),
                onPressed: onDownload ??
                    () => DownloadModalSheet.showVideoModalSheet(context, video,
                        inPlayer: inPlayer),
              ),
            )),
          );
        },
      ),
    );
  }
}

class _Reaction extends StatelessWidget {
  final IconData icon;
  final String? count;

  const _Reaction({required this.icon, this.count});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16),
        if (count case final label?) ...[
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 29, maxHeight: 24),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: IconTheme.of(context).color, height: 1.1)),
            ),
          ),
        ],
      ],
    );
  }
}
