import 'package:river_player/src/controls/better_player_video_progress_bar.dart';

class BetterPlayerMaterialVideoProgressBar
    extends BetterPlayerVideoProgressBar {
  BetterPlayerMaterialVideoProgressBar(
    super.controller,
    super.betterPlayerController, {
    super.colors,
    super.onDragEnd,
    super.onDragStart,
    super.onDragUpdate,
    super.onTapDown,
    super.key,
  }) : super(cupertino: false);
}
