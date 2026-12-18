import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart' show selectKeys;
import '../../states/settings.dart';

class VideoPreloadSetting extends StatelessWidget {
  const VideoPreloadSetting({super.key, this.focusNode});

  final FocusNode? focusNode;

  static Widget searchPage(FocusNode focusNode) {
    return Builder(builder: (context) {
      final locals = AppLocalizations.of(context)!;
      return Scaffold(
        appBar: AppBar(title: Text(locals.videoPlayer)),
        body: SafeArea(
          child:
              ListView(children: [VideoPreloadSetting(focusNode: focusNode)]),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final enabled = context.select(
      (SettingsCubit cubit) => cubit.state.preloadPausedVideo,
    );

    return Shortcuts(
      shortcuts: {
        for (final key in selectKeys)
          SingleActivator(key): const ActivateIntent(),
      },
      child: SwitchListTile(
        key: const ValueKey('video-paused-preload-setting'),
        focusNode: focusNode,
        secondary: const Icon(Icons.pause_circle_outline),
        title: Text(locals.preloadPausedVideoSetting),
        subtitle: Text(
            '${locals.preloadPausedVideoHelp} ${locals.preloadPausedVideoPrerequisites}'),
        value: enabled,
        onChanged: (value) async {
          try {
            await context.read<SettingsCubit>().setPreloadPausedVideo(value);
          } catch (_) {
            if (!context.mounted) return;
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(locals.error)));
          }
        },
      ),
    );
  }
}
