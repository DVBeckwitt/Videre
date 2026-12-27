import 'package:clipious/music/views/components/music_playback_artwork.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/views/components/offline_video_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../downloads/models/downloaded_video.dart';
import '../../../videos/models/video.dart';
import '../../../videos/views/components/video_thumbnail.dart';
import '../../states/audio_player.dart';
import '../../states/player.dart';

class AudioPlayer extends StatelessWidget {
  final Video? video;
  final DownloadedVideo? offlineVideo;
  final bool miniPlayer;
  final bool decoderOnly;

  const AudioPlayer(
      {super.key,
      this.video,
      required this.miniPlayer,
      this.offlineVideo,
      this.decoderOnly = false})
      : assert(video == null || offlineVideo == null,
            'cannot provide both video and offline video\n');

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerCubit>();
    if (decoderOnly && player.ownsAudioDecoder) return const SizedBox.shrink();
    final controls = BlocBuilder<AudioPlayerCubit, AudioPlayerState>(
      buildWhen: (before, after) =>
          before.video != after.video ||
          before.offlineVideo != after.offlineVideo ||
          before.audioLength != after.audioLength,
      builder: (context, _) {
        if (decoderOnly) return const SizedBox.shrink();
        return Padding(
          padding: EdgeInsets.all(miniPlayer ? 8 : 0.0),
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              if ((video?.musicMetadata ?? offlineVideo?.musicMetadata)
                  case final music?)
                if (context.select((PlayerCubit cubit) =>
                    cubit.state.isPip ||
                    cubit.state.fullScreenState == FullScreenState.fullScreen))
                  AspectRatio(
                      aspectRatio: 16 / 9,
                      child: MusicPlaybackArtwork(
                          music: music, video: video, offline: offlineVideo))
                else
                  // Music has its own visible artwork outside fullscreen or
                  // picture-in-picture.
                  const SizedBox.shrink()
              else if (video case final source?)
                VideoThumbnailView(
                  playbackSource: source.playbackConnection,
                  images: source.videoThumbnails,
                  deArrowThumbnail: source.deArrowThumbnailUrl,
                  decoration: const BoxDecoration(),
                  videoId: source.videoId,
                )
              else if (offlineVideo case final source?)
                OfflineVideoThumbnail(
                    borderRadius: 0,
                    key: ValueKey(source.videoId),
                    video: source),
              PlayerControls(mediaPlayerCubit: context.read<AudioPlayerCubit>())
            ],
          ),
        );
      },
    );
    if (player.ownsAudioDecoder) {
      final decoder = context.select((PlayerCubit p) => p.runtimeAudioDecoder);
      if (decoder == null) return const SizedBox.shrink();
      return BlocProvider.value(value: decoder, child: controls);
    }

    return BlocProvider(
      create: (context) => AudioPlayerCubit(
          AudioPlayerState(offlineVideo: offlineVideo, video: video),
          player,
          context.read<SettingsCubit>()),
      child: BlocListener<PlayerCubit, PlayerState>(
        listenWhen: (previous, current) =>
            previous.mediaCommand != current.mediaCommand &&
            current.mediaCommand != null,
        listener: (context, state) =>
            context.read<AudioPlayerCubit>().handleCommand(state.mediaCommand!),
        child: controls,
      ),
    );
  }
}
