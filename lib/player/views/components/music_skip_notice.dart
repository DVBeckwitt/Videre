import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// One notice above both the mini player and expanded Music surface.
class MusicSkipNotice extends StatelessWidget {
  const MusicSkipNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final notice =
        context.select((PlayerCubit player) => player.musicSkipNotice);
    return ValueListenableBuilder<MusicSkipReason?>(
      valueListenable: notice,
      builder: (context, reason, _) {
        if (reason == null) return const SizedBox.shrink();
        final locals = AppLocalizations.of(context)!;
        final theme = Theme.of(context);
        final message = switch (reason) {
          MusicSkipReason.stalled => locals.musicSkippedStalled,
          MusicSkipReason.unplayable => locals.musicSkippedUnplayable,
        };
        return Positioned.fill(
          child: IgnorePointer(
            child: SafeArea(
              minimum: const EdgeInsets.all(16),
              child: Align(
                alignment: const Alignment(0, 0.55),
                child: Semantics(
                  liveRegion: true,
                  child: Material(
                    color: theme.colorScheme.inverseSurface,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Text(message,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onInverseSurface)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
