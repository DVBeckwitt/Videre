import 'package:flutter/material.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../player/models/local_music_playback.dart';
import '../../../settings/views/components/profile_picker.dart';
import '../../../videos/models/ided_video.dart';
import '../../../videos/models/video.dart';
import '../../services/cached_music.dart';

bool isOnlineMusicPlaybackEntry(IdedVideo? entry) =>
    entry is Video &&
    !isLocalMusicPlaybackId(entry.videoId) &&
    !entry.downloadPlaybackOnly &&
    entry.explicitMusicDownload == null &&
    CachedMusicPlayback.of(entry) == null;

/// Opens Music routing preferences without retrying the selected recording.
class MusicInstanceSettingsButton extends StatelessWidget {
  const MusicInstanceSettingsButton({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final label = AppLocalizations.of(context)!.instances;
    void open() => showPlaybackBackupSetting(context);

    return compact
        ? IconButton(
            tooltip: label,
            onPressed: open,
            icon: const Icon(Icons.language),
          )
        : TextButton.icon(
            onPressed: open,
            icon: const Icon(Icons.language),
            label: Text(label),
          );
  }
}

class MusicPlaybackBackupButton extends StatelessWidget {
  const MusicPlaybackBackupButton({super.key});

  @override
  Widget build(BuildContext context) => TextButton.icon(
        onPressed: () => showPlaybackBackupSetting(context),
        icon: const Icon(Icons.swap_horiz),
        label: Text(AppLocalizations.of(context)!.playbackBackupInstance),
      );
}
