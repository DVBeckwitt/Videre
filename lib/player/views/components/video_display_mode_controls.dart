import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/video_display_mode.dart';

String videoDisplayModeLabel(VideoDisplayMode mode, AppLocalizations locals) =>
    switch (mode) {
      VideoDisplayMode.fit => locals.videoDisplayFit,
      VideoDisplayMode.crop => locals.videoDisplayCrop,
      VideoDisplayMode.stretch => locals.videoDisplayStretch,
      VideoDisplayMode.ratio4x3 => '4:3',
      VideoDisplayMode.ratio3x2 => '3:2',
      VideoDisplayMode.ratio16x9 => '16:9',
      VideoDisplayMode.ratio21x9 => '21:9',
    };

Future<void> savePlayerVideoDisplayMode(
    BuildContext context, SettingsCubit settings, VideoDisplayMode mode) async {
  final profile = db.profileId;
  final session = settings.appCubit.state.sessionRevision;
  try {
    await settings.setVideoDisplayMode(mode);
  } catch (_) {
    if (!context.mounted ||
        settings.isClosed ||
        db.profileId != profile ||
        settings.appCubit.state.sessionRevision != session) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(AppLocalizations.of(context)!.videoDisplaySaveFailed),
    ));
  }
}

class VideoDisplayModeCycleButton extends StatelessWidget {
  final SettingsCubit settings;
  final bool tv;
  final bool compact;
  final VoidCallback onInteract;

  const VideoDisplayModeCycleButton({
    super.key,
    required this.settings,
    this.tv = false,
    this.compact = false,
    required this.onInteract,
  });

  @override
  Widget build(BuildContext context) =>
      BlocSelector<SettingsCubit, SettingsState, VideoDisplayMode>(
        bloc: settings,
        selector: (state) => state.videoDisplayMode,
        builder: _buildButton,
      );

  Widget _buildButton(BuildContext context, VideoDisplayMode mode) {
    final locals = AppLocalizations.of(context)!;
    final label = videoDisplayModeLabel(mode, locals);

    void cycle() {
      onInteract();
      // The next press may arrive before a rebuild shows the latest mode.
      savePlayerVideoDisplayMode(
          context, settings, settings.state.videoDisplayMode.next);
    }

    const icon = Icon(Icons.aspect_ratio, size: 20);
    return MergeSemantics(
      child: Semantics(
        label: locals.cycleVideoDisplayMode,
        value: label,
        liveRegion: true,
        button: tv ? true : null,
        onTap: tv ? cycle : null,
        child: Tooltip(
          message: locals.cycleVideoDisplayMode,
          excludeFromSemantics: true,
          child: tv
              ? IntrinsicWidth(
                  child: TvButton(
                    onPressed: (_) => cycle(),
                    unfocusedColor: Colors.transparent,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: ExcludeSemantics(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            icon,
                            const SizedBox(width: 8),
                            Flexible(child: Text(label)),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : TextButton(
                  onPressed: cycle,
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    minimumSize: Size(56, compact ? 40 : 48),
                    fixedSize: Size(56, compact ? 40 : 48),
                    tapTargetSize:
                        compact ? MaterialTapTargetSize.shrinkWrap : null,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  child: ExcludeSemantics(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        icon,
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(label,
                                style: Theme.of(context).textTheme.labelSmall),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
