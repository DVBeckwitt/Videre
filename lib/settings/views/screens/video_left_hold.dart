import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../models/video_left_hold.dart';
import '../../states/settings.dart';

String videoLeftHoldLabel(AppLocalizations locals, VideoLeftHold action) =>
    switch (action) {
      VideoLeftHold.off => locals.videoLeftHoldOff,
      VideoLeftHold.fastForward => locals.videoLeftHoldFastForward,
      _ =>
        locals.videoRewindHoldIndicator(action.rewindRate!.toStringAsFixed(0)),
    };

class VideoLeftHoldSettingsScreen extends StatelessWidget {
  const VideoLeftHoldSettingsScreen(
      {super.key, this.focusNode, this.rewindAudioFocusNode});

  final FocusNode? focusNode;
  final FocusNode? rewindAudioFocusNode;

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => const VideoLeftHoldSettingsScreen(),
      ));

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final selected =
        context.select((SettingsCubit cubit) => cubit.state.videoLeftHold);
    final rewindAudio =
        context.select((SettingsCubit cubit) => cubit.state.videoRewindAudio);
    final cubit = context.read<SettingsCubit>();
    return Scaffold(
      appBar: AppBar(title: Text(locals.videoLeftHold)),
      body: SafeArea(
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(locals.videoLeftHoldDescription),
            ),
            for (final action in VideoLeftHold.values)
              ListTile(
                key: ValueKey('video-left-hold-${action.name}'),
                focusNode: action == selected ? focusNode : null,
                selected: action == selected,
                title: Text(videoLeftHoldLabel(locals, action)),
                trailing: action == selected ? const Icon(Icons.check) : null,
                onTap: () async {
                  if (action == selected) return;
                  try {
                    await cubit.setVideoLeftHold(action);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                          .showSnackBar(SnackBar(content: Text(locals.error)));
                    }
                  }
                },
              ),
            const Divider(),
            SwitchListTile.adaptive(
              key: const ValueKey('video-rewind-audio'),
              focusNode: rewindAudioFocusNode,
              title: Text(locals.videoRewindAudio),
              value: rewindAudio,
              onChanged: cubit.setVideoRewindAudio,
            ),
          ],
        ),
      ),
    );
  }
}
