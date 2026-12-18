import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/music_startup_priority.dart';
import '../../../player/states/player.dart';
import '../../states/settings.dart';

/// The Settings button retains its normal tap target, action and tooltip.
class SettingsUpdateIcon extends StatelessWidget {
  const SettingsUpdateIcon({super.key});

  @override
  Widget build(BuildContext context) {
    final version = context.select((SettingsCubit? settings) =>
        settings?.state.appUpdateStatus?.available);
    if (version == null) return const Icon(Icons.settings);
    return Badge(
      smallSize: 7,
      backgroundColor: Theme.of(context).colorScheme.primary,
      child: Icon(Icons.settings,
          semanticLabel:
              AppLocalizations.of(context)!.appUpdatesAvailable(version)),
    );
  }
}

/// Mounted only for an opted-in, active profile. A check never blocks startup.
class IdleAppUpdateCheck extends StatefulWidget {
  const IdleAppUpdateCheck({super.key});

  @override
  State<IdleAppUpdateCheck> createState() => _IdleAppUpdateCheckState();
}

class _IdleAppUpdateCheckState extends State<IdleAppUpdateCheck> {
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _schedule());
    MusicStartupPriority.active.addListener(_schedule);
    _schedule();
  }

  bool get _idle {
    final player = context.read<PlayerCubit>();
    return WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed &&
        !MusicStartupPriority.active.value &&
        !player.state.hasVideo &&
        player.activePodcast == null;
  }

  void _schedule() {
    _timer?.cancel();
    if (!_idle) return;
    final settings = context.read<SettingsCubit>();
    final last = settings.state.appUpdateStatus;
    final now = DateTime.now();
    const delay = Duration(seconds: 15);
    final wait = last != null && !last.due(now)
        ? last.checkedAt.add(const Duration(days: 1)).difference(now)
        : delay;
    _timer = Timer(wait < delay ? delay : wait, () async {
      if (!_idle) return;
      await settings.checkForAppUpdate(automatic: true);
      // A storage failure must not turn the idle delay into a retry loop.
      if (mounted &&
          settings.state.appUpdateStatus?.due(DateTime.now()) == false) {
        _schedule();
      }
    });
  }

  @override
  void dispose() {
    MusicStartupPriority.active.removeListener(_schedule);
    _lifecycle.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocListener<PlayerCubit, PlayerState>(
        listenWhen: (old, next) => old.hasVideo != next.hasVideo,
        listener: (_, __) => _schedule(),
        child: const SizedBox.shrink(),
      );
}
