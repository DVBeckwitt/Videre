import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/music/views/components/music_player.dart';
import '../../../downloads/models/downloaded_video.dart';
import '../../../videos/models/video.dart';
import '../../../videos/views/components/info.dart';
import '../components/expanded_player_details.dart';
import '../components/playback_instance_control.dart';

class TabletExpandedPlayer extends StatelessWidget {
  const TabletExpandedPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    var player = context.read<PlayerCubit>();
    var controller = player.state;

    Video? video = controller.currentlyPlaying;
    DownloadedVideo? offlineVid = controller.offlineCurrentlyPlaying;

    bool isFullScreen =
        controller.fullScreenState == FullScreenState.fullScreen;
    if (!isFullScreen &&
        !controller.isMini &&
        controller.isAudio &&
        (video?.musicMetadata ?? offlineVid?.musicMetadata) != null) {
      return const MusicPlayer();
    }

    return !isFullScreen &&
            !controller.isMini &&
            (video != null || offlineVid != null)
        ? ExpandedPlayerDetails(
            hasOnlineVideo: video != null,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: innerHorizontalPadding),
              child: Builder(builder: (context) {
                return video != null
                    ? SingleChildScrollView(
                        child: VideoInfo(
                          video: video,
                          loadDislikes: true,
                          activePlayback: true,
                          descriptionAndTags: false,
                        ),
                      )
                    : LayoutBuilder(builder: (context, constraints) {
                        return constraints.maxHeight < kMinInteractiveDimension
                            ? const SizedBox.shrink()
                            : const Align(
                                alignment: AlignmentDirectional.topStart,
                                child: PlaybackInstanceButton(
                                  key: ValueKey('watch-instance-quick'),
                                ),
                              );
                      });
              }),
            ),
          )
        : const SizedBox.shrink();
  }
}
