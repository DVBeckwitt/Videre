import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../settings/states/settings.dart';
import '../../models/music_collection_order.dart';
import '../../services/music_listening_history.dart';
import 'music_library_actions.dart';
import 'music_sort_popup.dart';

class MusicPlaylistOrderBuilder extends StatelessWidget {
  const MusicPlaylistOrderBuilder({
    super.key,
    required this.reference,
    required this.builder,
  });

  final PlaylistReference reference;
  final Widget Function(BuildContext context, MusicCollectionOrder order,
      MusicPlaylistSortValue sortValue) builder;

  static final _noChanges = Listenable.merge(const []);

  @override
  Widget build(BuildContext context) {
    final order = MusicCollectionSortMenu.playlistOrder(context, reference);
    final history = order.field == MusicCollectionSortField.listeningTime &&
            db.profileId == reference.profileId
        ? MusicListeningHistory.forProfile(db, reference.profileId)
        : null;
    return ListenableBuilder(
      listenable: history?.changes ?? _noChanges,
      builder: (context, _) {
        final totals = history != null && db.profileId == reference.profileId
            ? history.listenedTimeByTrack()
            : const <String, Duration>{};
        return builder(
            context,
            order,
            (song, field) => field == MusicCollectionSortField.listeningTime
                ? totals[musicListeningTrackId(song.videoId)]
                : musicPlaylistTrackSortValue(song, field));
      },
    );
  }
}

class MusicCollectionSortMenu extends StatelessWidget {
  const MusicCollectionSortMenu({
    super.key,
    required this.settingName,
    required this.order,
    required this.compact,
    required this.isCurrent,
    this.fields = standardFields,
    this.savedOrder = false,
    this.onChanged,
  });

  MusicCollectionSortMenu.playlist({
    required PlaylistReference reference,
    required MusicCollectionOrder order,
    required bool compact,
    required bool Function() isCurrent,
    VoidCallback? onChanged,
  }) : this(
          key: const ValueKey('music-playlist-sort'),
          settingName: playlistSettingName(reference),
          order: order,
          compact: compact,
          isCurrent: isCurrent,
          fields: MusicCollectionSortField.values,
          onChanged: onChanged,
        );

  final String settingName;
  final MusicCollectionOrder order;
  final bool compact;
  final bool Function() isCurrent;
  final List<MusicCollectionSortField> fields;
  final bool savedOrder;
  final VoidCallback? onChanged;

  static const standardFields = [
    MusicCollectionSortField.source,
    MusicCollectionSortField.title,
    MusicCollectionSortField.artist,
    MusicCollectionSortField.album,
    MusicCollectionSortField.duration,
  ];

  static String playlistSettingName(PlaylistReference reference) =>
      'music-collection-playlist-order:${reference.key}';

  static MusicCollectionOrder playlistOrder(
          BuildContext context, PlaylistReference reference) =>
      readOrder(context, playlistSettingName(reference));

  static MusicCollectionOrder readOrder(
      BuildContext context, String settingName) {
    final value = context.select((SettingsCubit? settings) =>
        settings?.state.settings[settingName]?.value);
    return MusicCollectionOrder.decode(value);
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final settings = context.read<SettingsCubit?>();
    String label(MusicCollectionSortField field) => switch (field) {
          MusicCollectionSortField.source => savedOrder
              ? locals.musicLibrarySavedOrder
              : locals.musicDownloadsDefaultOrder,
          MusicCollectionSortField.title => locals.musicLibraryTitleOrder,
          MusicCollectionSortField.artist => locals.localMusicSortArtist,
          MusicCollectionSortField.album => locals.localMusicSortAlbum,
          MusicCollectionSortField.duration => locals.searchDuration,
          MusicCollectionSortField.listeningTime =>
            locals.musicListeningTimeOrder,
        };
    return musicSortPopup<MusicCollectionSortField>(
      context,
      enabled: settings != null,
      compact: compact,
      fields: fields,
      field: order.field,
      descending: order.descending,
      label: label,
      onOpen: () {
        final session = MusicLibrarySession(context.read<AppCubit>());
        bool canApply() =>
            context.mounted &&
            session.isCurrent &&
            isCurrent() &&
            identical(context.read<SettingsCubit?>(), settings) &&
            settings?.isClosed == false;

        return ({field, descending}) async {
          if (!canApply()) return;
          try {
            await settings!.updateMusicCollectionOrder(settingName,
                field: field,
                descending: field == MusicCollectionSortField.listeningTime &&
                        field != order.field
                    ? true
                    : descending);
            if (canApply()) onChanged?.call();
          } catch (_) {
            if (context.mounted && canApply()) {
              ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(locals.musicLibraryActionError)));
            }
          }
        };
      },
    );
  }
}
