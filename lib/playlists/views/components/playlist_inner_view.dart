import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/videos/views/components/compact_video.dart';

import '../../../globals.dart';
import '../../../music/views/components/music_alternate_upload_button.dart';
import '../../states/playlist.dart';
import 'flow_playlist_header.dart';
import 'playlist_entry_branding.dart';
import 'playlist_playback_actions.dart';

class PlaylistInnerView extends StatelessWidget {
  final bool canDeleteVideos;
  final Function(BuildContext context, Video video) removeVideoFromPlaylist;
  final Function(BuildContext context, Video video) openVideo;
  final List<Widget> headerActions;
  const PlaylistInnerView(
      {super.key,
      required this.canDeleteVideos,
      required this.removeVideoFromPlaylist,
      required this.openVideo,
      this.headerActions = const []});

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<PlaylistCubit>();
    final state = cubit.state;
    final videos = state.playlist.videos.where((v) => !v.filterHide).toList();
    final current = context.select((PlayerCubit player) =>
        (player.playlistReference, player.state.currentQueueId));
    final locals = AppLocalizations.of(context)!;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: tabletMaxVideoWidth),
        // Let the header scroll with the entries on short or landscape screens.
        child: ListView.builder(
          controller: cubit.scrollController,
          padding:
              const EdgeInsets.symmetric(horizontal: innerHorizontalPadding),
          itemCount: videos.length + 1 + (state.loading ? 3 : 0),
          itemBuilder: (context, index) {
            if (index == 0) {
              return FlowPlaylistHeader(secondaryActions: headerActions);
            }
            if (index > videos.length) return const CompactVideoPlaceHolder();
            final video = videos[index - 1];
            final entryId = playbackQueueId(video);
            final playing =
                current.$1 == cubit.reference && current.$2 == entryId;
            return Semantics(
              key: ValueKey('playlist-entry-$entryId'),
              selected: playing,
              label: playing ? locals.musicNowPlaying : null,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    playlistEntryBranding(
                        context,
                        video,
                        (display) => CompactVideo(
                              key: ValueKey(entryId),
                              video: display,
                              highlighted: playing,
                              onTap: !cubit.canPlayEntries ||
                                      video.filtered ||
                                      video.isUpcoming == true
                                  ? null
                                  : () => openVideo(context, video),
                              onLongPress: () => showPlaylistEntryActions(
                                  context, video,
                                  onRemove: canDeleteVideos
                                      ? () async => removeVideoFromPlaylist(
                                          context, video)
                                      : null),
                              trailing: [
                                PlaylistEntryMenu(
                                  video: video,
                                  onRemove: canDeleteVideos
                                      ? () async => removeVideoFromPlaylist(
                                          context, video)
                                      : null,
                                ),
                              ],
                            )),
                    if (cubit.reference case final source?
                        when cubit.canPlayEntries &&
                            !video.filtered &&
                            video.isUpcoming != true)
                      SkippedMusicVersionButton(
                          occurrenceId: entryId,
                          videoId: video.videoId,
                          playlist: source)
                  ]),
            );
          },
        ),
      ),
    );
  }
}
