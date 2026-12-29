import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../playlists/models/playlist.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../playlists/services/playlist_library_service.dart';
import '../../../router.dart';
import '../../../settings/states/settings.dart';
import '../../../utils/interfaces/db.dart';
import '../../../videos/models/music_metadata.dart';
import '../../../videos/models/video.dart';
import '../../../videos/models/watch_video_selection.dart';
import '../../models/music_collection.dart';
import '../../models/music_layout.dart';
import '../../models/music_library_entry.dart';
import '../../services/local_music_library.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_library_service.dart';
import '../../services/music_visibility.dart';
import '../../../player/models/local_music_playback.dart';
import '../screens/music.dart';
import '../screens/music_library.dart';
import 'music_library_actions.dart';
import 'local_music_folder.dart' show supportsLocalMusicFolders;

PlaylistReference? _musicBookmarkReference(
    MusicLibraryEntry entry, IDbClient database) {
  if (entry.kind != MusicLibraryKind.playlist) return null;
  final owner = entry.watchSource;
  final account = owner?.resolve(database);
  if (owner != null && account == null) return null;
  return PlaylistReference.tryParse({
    'kind': owner == null ? 'public' : 'account',
    'playlistId': entry.id,
    'profileId': database.profileId,
    'displayTitle': entry.displayTitle,
    if (account != null) ...{
      'accountId': account.accountId,
      'origin': Uri.parse(account.url).origin,
    },
  });
}

/// Bind a restricted catalog shortcut to its saved source, just as Library does.
PlaylistReference? musicHomeCatalogReference(
    MusicCollection collection, IDbClient database) {
  if (validMusicAlbumPlaylistId(collection.id) != null) return null;
  if (collection.isListed != true) {
    final account = collection.catalogAccount;
    if (account != null) {
      final bookmark =
          MusicLibraryService.forProfile(database, database.profileId)
              .entries
              .where((item) =>
                  item.kind == MusicLibraryKind.playlist &&
                  item.id == collection.id &&
                  item.watchSource == account)
              .firstOrNull;
      return bookmark == null
          ? null
          : _musicBookmarkReference(bookmark, database);
    }
    if (collection.isListed == false) return null;
  }
  return PlaylistReference.tryParse({
    'kind': 'public',
    'playlistId': collection.id,
    'profileId': database.profileId,
    'displayTitle': collection.title
  });
}

/// Sources available to the editor in the active profile. Identity includes the
/// account, so equal playlist IDs on different instances remain independent.
List<PlaylistReference> musicHomePlaylistChoices(IDbClient database) {
  final library = MusicLibraryService.forProfile(database, database.profileId);
  final choices = <PlaylistReference, PlaylistReference>{};
  for (final playlist in service
      .getLocalPlaylists(database: database)
      .where(library.isMusicPlaylist)) {
    final ref = PlaylistReference.forPlaylist(playlist, database);
    choices[ref] = ref;
  }
  for (final entry in library.entries) {
    final ref = _musicBookmarkReference(entry, database);
    if (ref != null) choices[ref] = ref;
  }
  for (final saved
      in PlaylistLibraryService.forProfile(database, database.profileId)
          .entries) {
    final ref = saved.reference;
    if (!_hasOwner(ref, database)) continue;
    choices.putIfAbsent(
        ref,
        () => PlaylistReference.fromJson({
              ...ref.toJson(),
              'displayTitle': saved.title,
            }));
  }
  return choices.values.toList();
}

bool _hasOwner(PlaylistReference ref, IDbClient database) {
  if (!ref.matchesOwner(database)) return false;
  try {
    ref.resolveServer(database);
    return true;
  } on StateError {
    return false;
  }
}

MusicLayout addMusicHomePin(MusicLayout layout, PlaylistReference reference) {
  const listenNow = MusicHomeSection.listenNow();
  return layout.copyWith(
    homePins: layout.homePins.contains(reference)
        ? layout.homePins
        : [...layout.homePins, reference],
    homeSections: layout.homeSections.contains(listenNow)
        ? layout.homeSections
        : [...layout.homeSections, listenNow],
  );
}

class MusicHomePlaylistMenu extends StatelessWidget {
  const MusicHomePlaylistMenu({super.key, required this.reference});
  final PlaylistReference reference;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsCubit?>();
    if (settings == null || !_hasOwner(reference, db)) {
      return const SizedBox.shrink();
    }
    final app = context.watch<AppCubit>();
    final session = app.state;
    final layout = settings.state.musicLayout;
    final pinned = layout.homePins.contains(reference);
    final section = MusicHomeSection.playlist(reference);
    final added = layout.homeSections.contains(section);
    final locals = AppLocalizations.of(context)!;
    return PopupMenuButton<bool>(
      useRootNavigator: true,
      key: ValueKey(('music-home-playlist-menu', reference.key)),
      tooltip: locals.musicHomeEdit,
      icon: const Icon(Icons.add_to_home_screen),
      enabled: !session.globalLoading && !session.sessionRecoveryRequired,
      itemBuilder: (_) => [
        PopupMenuItem(
            value: true,
            child: Text(pinned
                ? locals.musicHomeUnpinPlaylist
                : locals.musicHomePinPlaylist)),
        PopupMenuItem(
            value: false,
            child: Text(added
                ? locals.musicHomeRemoveSection
                : locals.musicHomeAddSection)),
      ],
      onSelected: (pin) async {
        if (!context.mounted ||
            settings.isClosed ||
            session.sessionRevision != app.state.sessionRevision ||
            app.state.profileId != reference.profileId ||
            !_hasOwner(reference, db)) {
          return;
        }
        try {
          await settings.updateMusicLayout((value) {
            if (pin) {
              return pinned
                  ? value.copyWith(
                      homePins: value.homePins
                          .where((item) => item != reference)
                          .toList())
                  : addMusicHomePin(value, reference);
            }
            return value.copyWith(homeSections: [
              for (final item in value.homeSections)
                if (item != section) item,
              if (!added) section,
            ]);
          });
        } catch (_) {
          if (context.mounted &&
              app.state.sessionRevision == session.sessionRevision) {
            ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(locals.phoneNavigationSaveError)));
          }
        }
      },
    );
  }
}

typedef _HomePlaylist = ({
  Playlist? local,
  MusicLibraryEntry? music,
  PlaylistReference ref,
  String title
});

Playlist? _findLocalPlaylist(String id) => service
    .getLocalPlaylists(database: db)
    .where((playlist) => playlist.playlistId == id)
    .firstOrNull;

Map<String, Playlist> _indexLocalPlaylists() {
  final byId = <String, Playlist>{};
  for (final playlist in service.getLocalPlaylists(database: db)) {
    byId.putIfAbsent(playlist.playlistId, () => playlist);
  }
  return byId;
}

_HomePlaylist? _lookup(PlaylistReference reference,
    {Playlist? Function(String) findLocal = _findLocalPlaylist}) {
  if (!_hasOwner(reference, db)) return null;
  if (reference.kind == PlaylistSourceKind.local) {
    final local = findLocal(reference.playlistId);
    return local == null
        ? null
        : (local: local, music: null, ref: reference, title: local.title);
  }
  final library = MusicLibraryService.forProfile(db, db.profileId);
  final music = library.entries
      .where((entry) =>
          entry.id == reference.playlistId &&
          _musicBookmarkReference(entry, db) == reference)
      .firstOrNull;
  final saved = PlaylistLibraryService.forProfile(db, db.profileId)
      .entries
      .where((entry) => entry.reference == reference)
      .firstOrNull;
  return (
    local: null,
    music: music,
    ref: reference,
    title: music?.displayTitle ??
        saved?.title ??
        reference.displayTitle ??
        reference.playlistId
  );
}

void _open(BuildContext context, _HomePlaylist info) {
  final source = info.ref;
  if (!_hasOwner(source, db)) return;
  if (source.kind == PlaylistSourceKind.local) {
    Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => MusicLibraryPage(source: source)));
  } else if (source.kind == PlaylistSourceKind.public || info.music != null) {
    context.router.push(MusicRoute(
        playlistId: source.playlistId, publicPlaylist: info.music == null));
  } else {
    final playlist = Playlist(
        playlistId: source.playlistId,
        title: info.title,
        type: invidiousPlaylist,
        author: '',
        videoCount: 0);
    if (isTv) {
      context.router.push(TvPlaylistRoute(
          playlist: playlist, canDeleteVideos: false, reference: source));
    } else {
      context.router.push(PlaylistViewRoute(
          playlist: playlist, canDeleteVideos: false, reference: source));
    }
  }
}

Listenable _libraryChanges(String profile) => Listenable.merge([
      MusicLibraryService.forProfile(db, profile).changes,
      PlaylistLibraryService.forProfile(db, profile).changes,
    ]);

class MusicHomePinnedPlaylists extends StatelessWidget {
  const MusicHomePinnedPlaylists({super.key});

  @override
  Widget build(BuildContext context) {
    final refs = context.select((SettingsCubit? cubit) =>
        cubit?.state.musicLayout.homePins ?? const <PlaylistReference>[]);
    final app = context.watch<AppCubit>().state;
    if (refs.isEmpty ||
        app.profileId != db.profileId ||
        app.globalLoading ||
        app.sessionRecoveryRequired) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
        listenable: _libraryChanges(app.profileId),
        builder: (_, __) {
          late final localById = _indexLocalPlaylists();
          return Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final ref in refs)
                if (_lookup(ref, findLocal: (id) => localById[id])
                    case final info?)
                  ActionChip(
                      key: ValueKey(('music-home-pin', ref.key)),
                      avatar: const Icon(Icons.queue_music),
                      label: Text(info.title),
                      onPressed: () => _open(context, info)),
            ],
          );
        });
  }
}

class MusicHomePlaylistSection extends StatelessWidget {
  const MusicHomePlaylistSection({super.key, required this.reference});
  final PlaylistReference reference;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppCubit>().state;
    if (state.globalLoading ||
        state.sessionRecoveryRequired ||
        state.profileId != db.profileId ||
        !_hasOwner(reference, db)) {
      return const SizedBox.shrink();
    }
    final visibility = MusicVisibility.forProfile(db, db.profileId);
    return ListenableBuilder(
        listenable: Listenable.merge([
          _libraryChanges(state.profileId),
          visibility,
          LocalMusicLibrary.instance
        ]),
        builder: (_, __) {
          final info = _lookup(reference);
          if (info == null) return const SizedBox.shrink();
          return _HomePlaylistContents(
            key: ValueKey((
              db,
              reference.key,
              state.sessionRevision,
              state.server,
              info.music?.watchSource
            )),
            info: info,
            visibility: visibility,
          );
        });
  }
}

class _HomePlaylistContents extends StatefulWidget {
  const _HomePlaylistContents(
      {super.key, required this.info, required this.visibility});
  final _HomePlaylist info;
  final MusicVisibility visibility;

  @override
  State<_HomePlaylistContents> createState() => _HomePlaylistContentsState();
}

class _HomePlaylistContentsState extends State<_HomePlaylistContents> {
  late final MusicLibrarySession _session;
  List<Video> _remote = const [];
  String? _remoteTitle;
  MusicMixContinuation? _continueMix;
  bool _loadedPreview = false;

  bool get _current =>
      mounted && _session.isCurrent && _hasOwner(widget.info.ref, db);

  @override
  void initState() {
    super.initState();
    _session = MusicLibrarySession(context.read<AppCubit>());
    if (widget.info.local == null) {
      unawaited(_loadPreview());
    } else if (supportsLocalMusicFolders &&
        widget.info.local!.videos
            .any((song) => isLocalMusicPlaybackId(song.videoId))) {
      final devices = LocalMusicLibrary.instance;
      if (!devices.loaded && !devices.unavailable) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_current) unawaited(devices.refresh());
        });
      }
    }
  }

  Future<void> _loadPreview() async {
    final info = widget.info;
    final ref = info.ref;
    try {
      if (ref.kind == PlaylistSourceKind.account && info.music == null) {
        final account = ref.resolveServer(db);
        if (account == null) return;
        final page = await service.getUserPlaylist(ref.playlistId,
            page: 1, serverOverride: account);
        if (_current) {
          setState(() {
            _remoteTitle = page.title;
            _remote = page.videos
                .map((v) => WatchVideoSelection.bind(v, account))
                .toList();
          });
        }
      } else {
        bool current() => _current && !_loadedPreview;
        void accept(MusicCollection page) {
          if (!current() ||
              page.id != ref.playlistId ||
              (page.tracks.isEmpty && !page.loadingComplete)) {
            return;
          }
          setState(() {
            _loadedPreview = page.loadingComplete || page.tracks.length >= 6;
            _remoteTitle = page.title;
            _remote = page.tracks.map((t) => t.toVideo()).toList();
            _continueMix = info.music != null ? page.continueMix : null;
          });
        }

        final catalog = musicCatalogService;
        final page = await (info.music != null
            ? catalog.getSavedPlaylistProgressively(ref.playlistId,
                isCurrent: current, onProgress: accept)
            : catalog.getPublicPlaylistProgressively(ref.playlistId,
                isCurrent: current, onProgress: accept));
        accept(page);
      }
    } catch (_) {
      // The title still opens the detail screen, including its retry/offline actions.
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final title = _remoteTitle ?? info.title;
    final devices = LocalMusicLibrary.instance;
    final songs = assignPlaylistEntryIds((info.local?.videos ?? _remote).where(
        (v) =>
            !v.filtered &&
            !v.filterHide &&
            v.isUpcoming != true &&
            (info.local == null || v.musicMetadata != null) &&
            !widget.visibility.isHiddenInPlaylist(info.ref, v.videoId) &&
            !devices.isPlaylistTrackHiddenByAdvisory(v.videoId) &&
            (!isLocalMusicPlaybackId(v.videoId) ||
                devices.playlistTrackById(v.videoId) != null)));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextButton(
        key: ValueKey(('music-home-open-playlist', info.ref.key)),
        onPressed: () => _open(context, info),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
              child: Semantics(
                  header: true,
                  child: Text(title,
                      style: Theme.of(context).textTheme.titleLarge))),
          const Icon(Icons.chevron_right),
        ]),
      ),
      if (songs.isNotEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final (index, song) in songs.take(6).indexed)
              SizedBox(
                  width: 185,
                  child: ListTile(
                    key: ValueKey((
                      'music-home-playlist-song',
                      info.ref.key,
                      song.queueEntryId
                    )),
                    title: Text(
                        song.musicMetadata?.title ?? song.title ?? song.videoId,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        song.musicMetadata?.artist ?? song.author ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    onTap: () {
                      if (_current) {
                        MusicScreen.playTracks(context, songs,
                            reference:
                                info.local != null || _continueMix != null
                                    ? info.ref
                                    : null,
                            continueMix: _continueMix,
                            recommendationSource: info.ref,
                            queueTitle: title,
                            startIndex: index,
                            songTap: true);
                      }
                    },
                  )),
          ]),
        ),
    ]);
  }
}
