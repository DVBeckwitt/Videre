import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/player_instance_picker.dart';
import 'package:clipious/player/views/components/player_modal_back_handler.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/videos/views/components/add_to_playlist_button.dart';
import 'package:clipious/videos/views/components/download_modal_sheet.dart';

import '../../../main.dart';
import '../../models/watch_video_selection.dart';
import 'add_to_queue_button.dart';
import 'video_menu_transcript_action.dart';
import 'watch_status_button.dart';

class VideoModalSheet extends StatelessWidget {
  final Video video;
  final bool inPlayer;

  const VideoModalSheet(
      {super.key, required this.video, this.inPlayer = false});

  static void showVideoModalSheet(BuildContext context, Video video,
      {WidgetBuilder? recommendationActions,
      bool inPlayer = false,
      bool publicRecordingSource = false,
      Server? originatingAccount,
      bool Function()? isCurrent}) {
    final locals = AppLocalizations.of(context)!;
    final playbackAction = playbackInstanceAction(
        context,
        publicRecordingSource
            ? WatchVideoSelection.fromPublicListing(video)
            : video,
        isCurrent: isCurrent);
    final transcriptAction = VideoMenuTranscriptAction.supportsVideo(video)
        ? VideoMenuTranscriptAction.online(context, video,
            publicRecordingSource: publicRecordingSource,
            originatingAccount: originatingAccount)
        : null;
    showSafeModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (BuildContext context) {
          final sheet = SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (recommendationActions != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: recommendationActions(context),
                  ),
                VideoModalSheet(video: video, inPlayer: inPlayer),
                if (playbackAction != null)
                  ListTile(
                    key: const ValueKey('video-play-on-another-instance'),
                    leading: const Icon(Icons.language),
                    title: Text(locals.playOnAnotherInstance),
                    onTap: () async {
                      Navigator.of(context).pop();
                      await playbackAction();
                    },
                  ),
                if (transcriptAction != null) transcriptAction,
              ],
            ),
          );
          return inPlayer ? PlayerModalBackHandler(child: sheet) : sheet;
        });
  }

  void playNext(BuildContext context) {
    var player = context.read<PlayerCubit>();
    var locals = AppLocalizations.of(context)!;
    Navigator.of(context).pop();
    player.playVideoNext(video);

    final ScaffoldMessengerState? scaffold = scaffoldKey.currentState;
    scaffold?.showSnackBar(SnackBar(
      content: Text(locals.playNextAddedToQueue),
      duration: const Duration(seconds: 1),
    ));
  }

  void addToQueue(BuildContext context) {
    var player = context.read<PlayerCubit>();
    var locals = AppLocalizations.of(context)!;
    Navigator.of(context).pop();
    player.queueVideos([video]);

    final ScaffoldMessengerState? scaffold = scaffoldKey.currentState;
    scaffold?.showSnackBar(SnackBar(
      content: Text(locals.videoAddedToQueue),
      duration: const Duration(seconds: 1),
    ));
  }

  void downloadVideo(BuildContext context) {
    Navigator.of(context).pop();
    DownloadModalSheet.showVideoModalSheet(context, video);
  }

  void _showSharingSheet(BuildContext context) {
    Navigator.of(context).pop();
    showSharingSheet(context, video, inPlayer: inPlayer);
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    void share() => _showSharingSheet(context);
    return FractionallySizedBox(
      widthFactor: 1,
      child: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                WatchStatusButton(
                    video: video, afterChange: () => Navigator.pop(context)),
                AddToPlayListButton(
                  videoId: video.videoId,
                  video: video,
                  type: AddToPlayListButtonType.modalSheet,
                  afterAdd: () => Navigator.pop(context),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton.filledTonal(
                        onPressed:
                            AddToQueueButton.canAddToQueue(context, [video])
                                ? () => addToQueue(context)
                                : null,
                        icon: const Icon(Icons.playlist_play)),
                    Text(locals.addToQueueList)
                  ],
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton.filledTonal(
                        onPressed: () => playNext(context),
                        icon: const Icon(Icons.play_arrow)),
                    Text(locals.playNext)
                  ],
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton.filledTonal(
                        onPressed: () => downloadVideo(context),
                        icon: const Icon(Icons.download)),
                    Text(locals.download)
                  ],
                ),
                MergeSemantics(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton.filledTonal(
                          onPressed: share, icon: const Icon(Icons.share)),
                      GestureDetector(
                        excludeFromSemantics: true,
                        onTap: share,
                        child: Text(locals.share),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
