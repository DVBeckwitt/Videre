import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:flutter/material.dart';

import 'music_label_editor.dart';

Future<void> showMusicArtistAliasEditor(
  BuildContext context, {
  required MusicLibraryService library,
  required MusicArtistIdentity identity,
  required String originalName,
  required bool Function() isCurrent,
}) {
  if (!identity.isValid || !isCurrent()) return Future.value();
  return showMusicLabelEditor(
    context,
    field: MusicLabelField.artistAlias,
    original: originalName,
    readOverride: () => library.artistAlias(identity),
    useRootNavigator: false,
    isCurrent: isCurrent,
    onSave: (value) => library.setArtistAlias(
      identity,
      value == originalName ? null : value,
      isCurrent: isCurrent,
    ),
  );
}
