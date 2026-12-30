import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/music/views/components/music_selection_row.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:clipious/videos/views/components/video_thumbnail.dart';

import '../../../utils/views/components/placeholders.dart';
import '../../states/history.dart';
import '../../models/watch_video_selection.dart';

Video? historyPlaybackInstanceVideo(HistorySource source, Video video) {
  if (source == HistorySource.server || !video.canRoutePublicly) return null;
  final cached = source.cached(video.videoId);
  if (cached == null || !cached.publicRecording || cached.playedFromDownload) {
    return null;
  }
  if (source.opensMusic(video, cached)) {
    return cached.musicMetadata == null || video.musicMetadata == null
        ? null
        : video;
  }
  // A music video watched as Watch history still uses the video route.
  return video.musicMetadata == null
      ? video
      : video.copyWith(musicMetadata: null);
}

Future<void> openHistoryEntry(
    BuildContext context, HistorySource source, Video video,
    {required bool television}) async {
  final cached = source.cached(video.videoId);
  final music = source.opensMusic(video, cached);
  final download =
      source == HistorySource.server ? null : cached?.replayDownload(db);
  if (download != null && !music) {
    if (television) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) =>
              TvPlayerScreen.download(download: download, fromMusic: music)));
    } else {
      await context
          .read<PlayerCubit>()
          .playOfflineVideos([download], fromMusic: music);
    }
    return;
  }
  if (!music) {
    final router = AutoRouter.of(context);
    final selection = WatchVideoSelection.fromVideo(video,
        fromServerHistory: source == HistorySource.server);
    if (television) {
      await router.push(TvVideoRoute(
          videoId: video.videoId, selection: selection, playNow: true));
    } else {
      await router
          .push(VideoRoute(videoId: video.videoId, selection: selection));
    }
    return;
  }
  final locals = AppLocalizations.of(context)!;
  await selectMusicRow(
      context,
      MusicSelectionOccurrence(
          source: (ModalRoute.of(context), source),
          id: video.videoId,
          title: video.musicMetadata?.title ?? video.title ?? video.videoId,
          entry: download ?? video), (current) async {
    try {
      if (download != null) {
        await MusicScreen.playLegacyMusicDownload(context, download);
      } else {
        await MusicScreen.playResultSong(context, video,
            queueTitle: locals.history, isCurrent: current);
      }
    } catch (_) {
      if (current() && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(locals.musicPlaybackError)));
      }
      rethrow;
    }
  });
}

class HistoryVideoView extends StatelessWidget {
  final String videoId;
  final ValueChanged<String?>? onLongPress;
  final HistorySource source;
  final Server? historyAccount;

  const HistoryVideoView(
      {super.key,
      required this.videoId,
      this.onLongPress,
      this.source = HistorySource.device,
      this.historyAccount});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => HistoryItemCubit(HistoryItemState(videoId: videoId),
          source: source, historyAccount: historyAccount),
      child: BlocBuilder<HistoryItemCubit, HistoryItemState>(
          builder: (context, state) {
        final locals = AppLocalizations.of(context)!;
        final cached = state.cachedVid?.toVideo();
        final video = cached == null || source != HistorySource.server
            ? cached
            : WatchVideoSelection.bind(cached, historyAccount);
        final instanceVideo =
            video == null ? null : historyPlaybackInstanceVideo(source, video);
        final showInstanceAction = instanceVideo != null &&
            context.select((PlayerCubit? player) =>
                player?.canPlayVideoOnInstance(instanceVideo) == true);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress:
              onLongPress == null ? null : () => onLongPress!(video?.title),
          child: AnimatedCrossFade(
            firstChild: const CompactVideoPlaceHolder(),
            secondChild: video != null
                ? WatchArtworkScope(
                    video: video,
                    child: CompactVideo(
                      musicArtwork: source == HistorySource.music,
                      onTap: () {
                        if (source == HistorySource.server &&
                            !service.isCurrentServerHistoryAccount(
                                historyAccount)) {
                          return;
                        }
                        openHistoryEntry(context, source, video,
                            television: false);
                      },
                      trailing: showInstanceAction
                          ? [
                              IconButton(
                                tooltip: locals.playOnAnotherInstance,
                                icon: const Icon(Icons.language),
                                onPressed: () {
                                  playbackInstanceAction(context, instanceVideo,
                                      audio:
                                          instanceVideo.musicMetadata != null,
                                      isCurrent: () =>
                                          historyPlaybackInstanceVideo(
                                              source, video) ==
                                          instanceVideo)?.call();
                                },
                              ),
                            ]
                          : null,
                      video: video,
                    ),
                  )
                : state.loading
                    ? const CompactVideoPlaceHolder()
                    : ListTile(
                        title: Text(locals.couldntLoadVideo),
                        subtitle: Text(state.videoId),
                        trailing: TextButton(
                          onPressed: context.read<HistoryItemCubit>().getVideo,
                          child: Text(locals.retry),
                        ),
                      ),
            crossFadeState: state.loading
                ? CrossFadeState.showFirst
                : CrossFadeState.showSecond,
            duration: AppMotion.duration(context),
          ),
        );
      }),
    );
  }
}
