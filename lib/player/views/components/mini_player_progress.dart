import 'package:clipious/utils/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../states/player.dart';

class MiniPlayerProgress extends StatelessWidget {
  const MiniPlayerProgress({super.key});

  @override
  Widget build(BuildContext context) {
    final progress = context.select((PlayerCubit player) =>
        player.state.currentlyPlaying?.liveNow == true ||
                player.duration <= Duration.zero
            ? null
            : player.progress);
    if (progress == null) return const SizedBox.shrink();

    final color = Theme.of(context).colorScheme.primary;
    final bar =
        BoxDecoration(color: color, borderRadius: BorderRadius.circular(20));
    return Container(
      alignment: Alignment.centerLeft,
      constraints: const BoxConstraints(maxWidth: 300),
      height: 2,
      decoration: bar.copyWith(color: color.withValues(alpha: 0.2)),
      child: AnimatedFractionallySizedBox(
        widthFactor: progress,
        heightFactor: 1,
        duration:
            AppMotion.duration(context, const Duration(milliseconds: 750)),
        curve: Curves.easeInOutQuad,
        child: DecoratedBox(decoration: bar),
      ),
    );
  }
}
