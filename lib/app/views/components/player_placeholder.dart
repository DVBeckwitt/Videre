import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/flow_floating_mini.dart';
import 'package:clipious/player/views/components/mini_player_aware.dart';

class PlayerPlaceHolder extends StatelessWidget {
  const PlayerPlaceHolder({super.key});

  @override
  Widget build(BuildContext context) {
    var colors = Theme.of(context).colorScheme;
    return Material(child: Builder(
      builder: (context) {
        var showPlaceHolder = context.select((PlayerCubit value) =>
            value.state.showMiniPlaceholder &&
            value.state.isMini &&
            !usesFlowFloatingVideo(value.state));
        return AnimatedOpacity(
          opacity: showPlaceHolder ? 1 : 0,
          duration: AppMotion.fadeDuration(context),
          child: AnimatedContainer(
              duration: AppMotion.fadeDuration(context),
              curve: Curves.easeInOut,
              height: showPlaceHolder
                  ? MiniPlayerDock.maybeOf(context)?.miniHeight ?? targetHeight
                  : 0,
              color: colors.surface,
              padding: const EdgeInsets.symmetric(horizontal: 7),
              child: Container(
                decoration: BoxDecoration(
                  color: colors.secondaryContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Center(
                  child: AnimatedOpacity(
                      duration: AppMotion.fadeDuration(
                          context, animationDuration * 4),
                      opacity: showPlaceHolder ? 1 : 0,
                      child: Icon(
                        Icons.play_arrow_outlined,
                        color:
                            colors.onSecondaryContainer.withValues(alpha: 0.3),
                      )),
                ),
              )),
        );
      },
    ));
  }
}
