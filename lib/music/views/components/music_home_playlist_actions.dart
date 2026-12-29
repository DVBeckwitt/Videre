import 'package:clipious/search/views/components/voice_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../settings/states/settings.dart';
import '../../models/music_layout.dart';
import 'music_home_playlists.dart';

/// Selects from the active profile's locally known playlists, including when offline.
Future<PlaylistReference?> pickMusicHomePlaylist(BuildContext context,
    {required bool asSection}) {
  final app = context.read<AppCubit>();
  final session = app.state;
  final settings = context.read<SettingsCubit>();
  final database = db;
  final profileId = database.profileId;
  final choices = musicHomePlaylistChoices(database);
  var query = '';
  return showDialog<PlaylistReference>(
      context: context,
      builder: (dialogContext) => BlocBuilder<AppCubit, AppState>(
            bloc: app,
            builder: (_, current) {
              final locals = AppLocalizations.of(dialogContext)!;
              final available = identical(database, db) &&
                      db.profileId == profileId &&
                      current.sessionRevision == session.sessionRevision &&
                      !current.globalLoading &&
                      !current.sessionRecoveryRequired
                  ? choices.where((item) => asSection
                      ? !settings.state.musicLayout.homeSections
                          .contains(MusicHomeSection.playlist(item))
                      : !settings.state.musicLayout.homePins.contains(item))
                  : const <PlaylistReference>[];
              return StatefulBuilder(builder: (_, setState) {
                String title(PlaylistReference ref) =>
                    ref.displayTitle ?? ref.playlistId;
                final matches = available
                    .where((item) => title(item).toLowerCase().contains(query))
                    .toList();
                return AlertDialog(
                  title: Text(locals.musicPlaylists),
                  content: SizedBox(
                    width: 420,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (available.length > 6)
                        VoiceSearchField(
                          decoration: InputDecoration(
                              labelText: locals.search,
                              prefixIcon: const Icon(Icons.search)),
                          onChanged: (text) =>
                              setState(() => query = text.trim().toLowerCase()),
                        ),
                      Flexible(
                          child: matches.isEmpty
                              ? Text(available.isEmpty
                                  ? locals.musicHomeNoPlaylistsToAdd
                                  : locals.musicNoResults)
                              : ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: matches.length,
                                  itemBuilder: (_, index) {
                                    final item = matches[index];
                                    return ListTile(
                                      key: ValueKey(
                                          'music-home-choice-${item.key}'),
                                      title: Text(title(item)),
                                      onTap: () =>
                                          Navigator.of(dialogContext).pop(item),
                                    );
                                  },
                                )),
                    ]),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: Text(locals.cancel),
                    ),
                  ],
                );
              });
            },
          ));
}
