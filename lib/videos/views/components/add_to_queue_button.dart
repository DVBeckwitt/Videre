import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';

import '../../../player/states/player.dart';

class AddToQueueButton extends StatelessWidget {
  final List<Video> videos;
  final VoidCallback? onMenuAdded;

  const AddToQueueButton({super.key, required this.videos, this.onMenuAdded});

  @override
  Widget build(BuildContext context) {
    AppLocalizations locals = AppLocalizations.of(context)!;
    var textTheme = Theme.of(context).textTheme;
    return BlocBuilder<PlayerCubit, PlayerState>(
        buildWhen: (previous, current) => previous.videos != current.videos,
        builder: (context, state) {
          final player = context.read<PlayerCubit>();
          void add() {
            if (state.videos == player.state.videos &&
                player.queueVideos(videos)) {
              onMenuAdded?.call();
            }
          }

          final press = player.canAppendWatchVideos(videos) ? add : null;
          if (onMenuAdded != null) {
            return IconButton.filledTonal(
                onPressed: press, icon: const Icon(Icons.playlist_play));
          }
          return FilledButton.tonal(
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              onPressed: press,
              child: Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(right: 8.0),
                    child: Icon(
                      Icons.playlist_add,
                      size: 13,
                    ),
                  ),
                  Text(
                    locals.addToQueueList,
                    style: TextStyle(fontSize: textTheme.labelSmall?.fontSize),
                  ),
                ],
              ));
        });
  }
}
