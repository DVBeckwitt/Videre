import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../settings/views/components/profile_picker.dart';

class MusicPlaybackBackupButton extends StatelessWidget {
  const MusicPlaybackBackupButton({super.key});

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: () => showPlaybackBackupSetting(context),
        icon: const Icon(Icons.swap_horiz),
        label: Text(AppLocalizations.of(context)!.playbackBackupInstance),
      );
}
