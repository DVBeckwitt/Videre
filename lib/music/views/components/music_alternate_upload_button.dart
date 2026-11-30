import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../videos/models/video.dart';
import 'music_duration_label.dart';

class MusicAlternateUploadButton extends StatelessWidget {
  final PlayerCubit player;

  const MusicAlternateUploadButton({super.key, required this.player});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<Video>>(
        valueListenable: player.alternateMusicUploadChoices,
        builder: (context, choices, _) => choices.isEmpty
            ? const SizedBox.shrink()
            : TextButton.icon(
                onPressed: () =>
                    showMusicAlternateUploads(context, player, choices),
                icon: const Icon(Icons.library_music_outlined),
                label: Text(
                    AppLocalizations.of(context)!.musicChooseAnotherVersion),
              ),
      );
}

Future<void> showMusicAlternateUploads(
    BuildContext context, PlayerCubit player, List<Video> choices) async {
  final offered = player.alternateMusicUploadChoices;
  if (player.isClosed || !identical(offered.value, choices)) return;
  final choice = await showDialog<Video>(
    context: context,
    builder: (context) {
      final locals = AppLocalizations.of(context)!;
      return PlayerModalBackHandler(
        child: ValueListenableBuilder<List<Video>>(
          valueListenable: offered,
          builder: (context, current, _) => SimpleDialog(
            title: Text(locals.musicChooseAnotherVersion),
            children: [
              if (identical(current, choices))
                for (final video in choices)
                  ListTile(
                    autofocus: identical(video, choices.first),
                    title: Text(video.title ?? video.videoId),
                    subtitle: Text([
                      if (video.author case final author?) author,
                      if (video.lengthSeconds case final seconds?)
                        formatMusicDuration(seconds),
                    ].join(' · ')),
                    onTap: () => Navigator.pop(context, video),
                  )
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(locals.musicSourceUnavailable),
                ),
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context),
                child: Text(locals.cancel),
              ),
            ],
          ),
        ),
      );
    },
  );
  if (player.isClosed || !identical(offered.value, choices)) return;
  if (choice == null) {
    player.dismissAlternateMusicUploadChoice();
  } else {
    await player.playAlternateMusicUpload(choice);
  }
}
