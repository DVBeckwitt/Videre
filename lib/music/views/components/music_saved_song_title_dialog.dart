import 'package:clipious/music/models/music_library_entry.dart';
import 'package:flutter/material.dart';

import 'music_label_editor.dart';

Future<void> showSavedSongTitleEditor(
  BuildContext context, {
  required MusicLibraryEntry entry,
  required bool Function() isCurrent,
  required Future<bool> Function(String? title) onSave,
  bool inPlayer = false,
}) {
  return showMusicLabelEditor(
    context,
    field: MusicLabelField.songTitle,
    original: entry.title,
    readOverride: () => entry.savedTitle,
    useRootNavigator: !inPlayer,
    isCurrent: isCurrent,
    onSave: onSave,
  );
}
