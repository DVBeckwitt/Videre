import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/local_music_playback.dart';
import '../../../utils/media_duration.dart';
import '../../models/playlist.dart';
import '../../models/playlist_reference.dart';
import '../../states/playlist.dart';
import 'playlist_server_save_button.dart';

class PlaylistInformation extends StatelessWidget {
  final Playlist? playlist;
  final PlaylistReference? reference;
  final bool complete;
  final bool enabled;
  final bool compact;
  final bool showServerCopy;
  const PlaylistInformation(
      {super.key,
      this.playlist,
      this.reference,
      this.complete = true,
      this.enabled = true,
      this.compact = false,
      this.showServerCopy = true});

  @override
  Widget build(BuildContext context) {
    final cubit = this.playlist == null ? context.watch<PlaylistCubit>() : null;
    final playlist = this.playlist ?? cubit!.state.playlist;
    final reference = this.reference ?? cubit?.reference;
    final loaded = cubit?.loader.complete ?? complete;
    final locals = AppLocalizations.of(context)!;
    final duration = mediaDurationLabel(
      locals,
      playlist.videos.map((video) =>
          video.liveNow == true || video.isUpcoming == true
              ? null
              : video.lengthSeconds),
      complete: loaded && playlist.videos.length == playlist.videoCount,
    );
    final updated = playlist.updated;
    final date = updated != null && updated > 0 && updated < 8640000000000
        ? MaterialLocalizations.of(context).formatMediumDate(
            DateTime.fromMillisecondsSinceEpoch(updated * 1000))
        : null;
    final details = [
      if (compact && playlist.author.trim().isNotEmpty) playlist.author,
      locals.nVideos(playlist.videoCount),
      duration ??
          (playlist.videoCount > 0
              ? locals.playlistDurationUnknown
              : loaded
                  ? locals.playlistTotalDuration('00:00')
                  : locals.playlistKnownDuration('00:00')),
      if (date == null)
        locals.playlistUpdatedUnknown
      else
        locals.playlistUpdated(date),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (compact)
            Text(details.join(' · '),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant))
          else
            ...details.map(Text.new),
          if (showServerCopy &&
              reference != null &&
              !playlist.videos
                  .any((video) => isLocalMusicPlaybackId(video.videoId)) &&
              (playlist.isLocal || reference.kind == PlaylistSourceKind.public))
            PlaylistServerSaveButton(
                playlist: playlist,
                reference: reference,
                enabled: enabled && loaded && (cubit?.canPlayEntries ?? true)),
        ],
      ),
    );
  }
}
