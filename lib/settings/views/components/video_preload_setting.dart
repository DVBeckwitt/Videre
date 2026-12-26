import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:settings_ui/settings_ui.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../utils.dart' show selectKeyShortcuts;
import '../../states/settings.dart';

class VideoPreloadSetting extends AbstractSettingsTile {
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

    const tileKey = ValueKey('video-paused-preload-setting');
    const icon = Icon(Icons.pause_circle_outline);
    final title = Text(locals.preloadPausedVideoSetting);
    final description = Text(
        '${locals.preloadPausedVideoHelp} ${locals.preloadPausedVideoPrerequisites}');
    Future<void> save(bool value) async {
      try {
        await context.read<SettingsCubit>().setPreloadPausedVideo(value);
      } catch (_) {
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(locals.error)));
      }
    }

    return Shortcuts(
      shortcuts: selectKeyShortcuts,
      child: focusNode == null
          ? MergeSemantics(
              child: SettingsTile.switchTile(
                key: tileKey,
                leading: icon,
                title: title,
                description: description,
                initialValue: enabled,
                onToggle: save,
              ),
            )
          : SwitchListTile(
              key: tileKey,
              focusNode: focusNode,
              secondary: icon,
              title: title,
              subtitle: description,
              value: enabled,
              onChanged: save,
            ),
    );
  }
}
