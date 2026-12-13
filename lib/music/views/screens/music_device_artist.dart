import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/local_music_album.dart';
import 'package:clipious/music/models/local_music_album_editions.dart';
import 'package:clipious/music/models/local_music_artist.dart';
import 'package:clipious/music/models/local_music_browse.dart';
import 'package:clipious/music/models/music_artist_identity.dart';
import 'package:clipious/music/models/local_music_track.dart';
import 'package:clipious/music/models/music_search_text.dart';
import 'package:clipious/music/models/on_device_music_entry.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/utils.dart' show selectKeys;
import 'package:clipious/utils/views/tv/components/tv_overscan.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../components/device_music_collection_queue_menu.dart';
import '../components/music_artist_alias_dialog.dart';
import '../components/local_music_category_sort_menu.dart';
import '../components/local_music_detail_song_sort_menu.dart';
import '../components/device_music_artwork.dart';
import '../components/device_music_song_selection.dart';
import '../components/music_collection_panes.dart';
import '../components/music_fast_scroll.dart';
import '../components/music_selection_row.dart';
import '../components/music_song_hold.dart';
import '../components/device_music_song_actions.dart';
import 'music.dart';
import 'music_artist_search.dart';
import 'music_device_album.dart';

class MusicDeviceArtistIndexPage extends StatelessWidget {
  const MusicDeviceArtistIndexPage({super.key, this.selectionId, this.library});

  final String? selectionId;
  final LocalMusicLibrary? library;

  @override
  Widget build(BuildContext context) =>
      MusicDeviceArtistPage._(selectionId: selectionId, library: library);
}

/// Browses an artist's contributions within the active device music source.
class MusicDeviceArtistPage extends StatefulWidget {
  const MusicDeviceArtistPage({
    super.key,
    required this.selectionId,
    required String this.artistKey,
    this.anchorId,
    this.library,
  });

  const MusicDeviceArtistPage._({this.selectionId, this.library})
      : artistKey = null,
        anchorId = null;

  final String? selectionId;
  final String? artistKey;
  final String? anchorId;
  final LocalMusicLibrary? library;

  @override
  State<MusicDeviceArtistPage> createState() => _MusicDeviceArtistPageState();
}

class _MusicDeviceArtistPageState extends State<MusicDeviceArtistPage> {
  static const _albumArtistsOnlySetting =
      'music-device-artist-index-album-artists-only';

  static const _orderSetting = 'music-device-artist-index-order';

  late final AppCubit _app;
  late final AppState _session;
  bool _checking = true;
  int _request = 0;
  var _songOrder = const LocalMusicDetailSongOrder();

  LocalMusicLibrary get _library =>
      widget.library ?? LocalMusicLibrary.instance;

  MusicLibraryService get _aliases =>
      MusicLibraryService.forProfile(db, db.profileId);

  bool get _isCurrent =>
      mounted && identical(_app, context.read<AppCubit>()) && _sessionCurrent;

  bool get _sessionCurrent {
    final current = _app.state;
    return !_app.isClosed &&
        !current.globalLoading &&
        !current.sessionRecoveryRequired &&
        current.profileId == _session.profileId &&
        db.profileId == _session.profileId &&
        current.sessionRevision == _session.sessionRevision &&
        current.server == _session.server;
  }

  bool get _sourceCurrent =>
      _isCurrent && _library.acceptsSessionSelection(widget.selectionId);

  LocalMusicArtist? get _currentArtist {
    final key = widget.artistKey;
    if (!_sourceCurrent || key == null) return null;
    if (widget.anchorId case final anchorId?) {
      final anchor = _library.trackById(anchorId);
      if (anchor == null || localMusicArtistCredit(anchor, key) == null) {
        return null;
      }
    }
    return findLocalMusicArtist(_library.visibleTracks, key);
  }

  @override
  void initState() {
    super.initState();
    _app = context.read<AppCubit>();
    _session = _app.state;
    _load();
  }

  @override
  void didUpdateWidget(MusicDeviceArtistPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sourceChanged = oldWidget.library != widget.library ||
        oldWidget.selectionId != widget.selectionId;
    if (sourceChanged || oldWidget.artistKey != widget.artistKey) {
      _songOrder = const LocalMusicDetailSongOrder();
    }
    if (sourceChanged) _load();
  }

  Future<void> _load({bool refresh = false}) async {
    final request = ++_request;
    final library = _library;
    bool active() => request == _request && _isCurrent;
    if (!active()) return;
    if (!_checking) setState(() => _checking = true);
    try {
      await library.initialize();
      if (!active() || library.selectionId != widget.selectionId) return;
      await library.revalidate();
      if (!active() || !_sourceCurrent) return;
      if (refresh || !library.loaded) await library.refresh();
    } finally {
      if (mounted && request == _request) setState(() => _checking = false);
    }
  }

  Widget _unavailable(AppLocalizations locals) {
    final library = _library;
    final message = !_sourceCurrent
        ? (library.isSystem && library.selectionId == widget.selectionId
            ? locals.localMusicAndroidLibraryUnavailable
            : locals.localMusicFolderUnavailable)
        : (library.error == null
            ? locals.musicNoResults
            : library.isSystem
                ? locals.localMusicAndroidLibraryError
                : locals.localMusicFolderError);
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(message, textAlign: TextAlign.center),
        ),
        TextButton(
          autofocus: isTv,
          onPressed: () => _load(refresh: true),
          child: Text(locals.retry),
        ),
      ]),
    );
  }

  Future<void> _editAlias(LocalMusicArtist artist) async {
    final database = db;
    final library = _library;
    final selection = widget.selectionId;
    final anchor = widget.anchorId;
    bool current() =>
        mounted &&
        !_checking &&
        identical(database, db) &&
        identical(library, _library) &&
        selection == widget.selectionId &&
        anchor == widget.anchorId &&
        _currentArtist?.key == artist.key;
    if (!current()) return;
    await showMusicArtistAliasEditor(
      context,
      library: _aliases,
      identity: MusicArtistIdentity.device(artist.key),
      originalName: artist.name,
      isCurrent: current,
    );
  }

  List<LocalMusicTrack>? _currentArtistSongs() {
    final artist = _checking ? null : _currentArtist;
    return artist == null ? null : _songOrder.order(artist.tracks);
  }

  Future<void> _play(LocalMusicTrack? song,
      {BuildContext? searchContext, bool Function()? selectionCurrent}) async {
    final artist = _checking ? null : _currentArtist;
    if (artist == null) return;
    final tracks = searchContext != null && song != null
        ? [song]
        : _songOrder.order(artist.tracks);
    final playbackContext = searchContext ?? context;
    final library = _library;
    final selection = widget.selectionId;
    final route = ModalRoute.of(playbackContext);
    bool current() =>
        selectionCurrent?.call() != false &&
        _sessionCurrent &&
        library.acceptsSessionSelection(selection) &&
        (selectionCurrent != null && route?.isActive == false ||
            playbackContext.mounted &&
                _isCurrent &&
                identical(library, _library) &&
                selection == widget.selectionId &&
                artist.key == widget.artistKey) &&
        tracks.every((track) =>
            identical(library.visibleTrackById(track.playbackId), track));
    try {
      if (searchContext != null && song != null) {
        await MusicScreen.playOnDeviceResultSong(
          searchContext,
          OnDeviceMusicEntry.device(song),
          queueTitle: artist.name,
          isCurrent: current,
        );
        return;
      }
      final index = song == null
          ? 0
          : tracks.indexWhere((track) => track.playbackId == song.playbackId);
      if (index < 0) return;
      await MusicScreen.playOnDeviceTracks(
        playbackContext,
        tracks.map(OnDeviceMusicEntry.device).toList(),
        startIndex: index,
        queueTitle: artist.name,
        songTap: song != null,
        retainQueueOrder: _songOrder.isSorted,
        isCurrent: current,
      );
    } catch (_) {
      if (song != null) rethrow;
      if (playbackContext.mounted && current()) {
        ScaffoldMessenger.of(playbackContext).showSnackBar(SnackBar(
            content: Text(
                AppLocalizations.of(playbackContext)!.musicPlaybackError)));
      }
    }
  }

  Widget _filteredIndex(
      BuildContext context,
      AppLocalizations locals,
      List<LocalMusicArtist> artists,
      MusicLibraryService aliases,
      LocalMusicCategoryOrder order) {
    final settings = context.read<SettingsCubit?>();
    final albumArtistsOnly = context.select((SettingsCubit? settings) =>
        settings?.state.settings[_albumArtistsOnlySetting]?.value == 'true');
    final visibleArtists = albumArtistsOnly
        ? artists.where((artist) => artist.hasAlbumArtistCredit).toList()
        : artists;
    return Column(
      children: [
        if (settings != null)
          SwitchListTile(
            autofocus: isTv && visibleArtists.isEmpty,
            title: Text(locals.localMusicShowOnlyAlbumArtists),
            value: albumArtistsOnly,
            onChanged: (value) async {
              if (!_sourceCurrent || settings.isClosed) return;
              try {
                await settings.setMusicCollectionPreference(
                    _albumArtistsOnlySetting, value.toString());
              } catch (_) {
                if (!context.mounted || !_sourceCurrent) return;
                ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(locals.musicLibraryActionError)));
              }
            },
          ),
        Expanded(
          child: visibleArtists.isEmpty
              ? Center(child: Text(locals.musicNoResults))
              : MusicFastScroll(
                  scope: (
                    _library,
                    widget.selectionId,
                    order.value,
                    albumArtistsOnly,
                  ),
                  sections: musicDeviceCategoryFastScrollSections(
                    context,
                    visibleArtists,
                    sort: order.field,
                    name: (artist) => aliases.artistDisplayName(
                        MusicArtistIdentity.device(artist.key), artist.name),
                    tracks: (artist) => artist.tracks,
                  ),
                  child: _index(visibleArtists, aliases),
                ),
        ),
      ],
    );
  }

  ListView _index(List<LocalMusicArtist> artists, MusicLibraryService aliases) {
    final indexes = {
      for (final (index, artist) in artists.indexed)
        ValueKey(artist.key): index,
    };
    return ListView.builder(
      itemCount: artists.length,
      findChildIndexCallback: (key) => indexes[key],
      itemBuilder: (context, index) {
        final artist = artists[index];
        final displayName = aliases.artistDisplayName(
            MusicArtistIdentity.device(artist.key), artist.name);
        return ListTile(
          key: ValueKey(artist.key),
          autofocus: isTv && index == 0,
          leading: DeviceMusicCoverMosaic(
            tracks: artist.tracks,
            fallbackIcon: Icons.person_outline,
          ),
          title:
              Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: displayName == artist.name
              ? null
              : Text(artist.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            if (!_sourceCurrent) return;
            MusicScreen.openDeviceCollection(
              context,
              MusicDeviceArtistPage(
                artistKey: artist.key,
                selectionId: widget.selectionId,
                library: _library,
              ),
            );
          },
        );
      },
    );
  }

  List<LocalMusicAlbum> _artistAlbums(LocalMusicArtist artist) {
    final albumKeys =
        artist.tracks.map((track) => track.albumKey).nonNulls.toSet();
    // Read the release kind from the whole visible release, including tracks
    // on which this artist has no credit.
    return browseLocalMusicAlbumEditions(
      groupLocalMusicAlbums(_library.visibleTracks
          .where((track) => albumKeys.contains(track.albumKey))),
      _library.albumEditionGroups,
    );
  }

  Future<void> _openArtistSearch(LocalMusicArtist artist) async {
    final library = _library;
    final selection = widget.selectionId;
    bool current() =>
        _sourceCurrent &&
        identical(_library, library) &&
        widget.selectionId == selection &&
        widget.artistKey == artist.key;
    if (!current() || ModalRoute.of(context)?.isCurrent == false) return;
    await MusicScreen.openDeviceCollection(
      context,
      Builder(builder: (context) {
        context.watch<AppCubit>();
        final aliases = _aliases;
        return ListenableBuilder(
          listenable: Listenable.merge([library, aliases.changes]),
          builder: (context, _) {
            final scopedArtist = current() ? _currentArtist : null;
            final albums = scopedArtist == null
                ? const <LocalMusicAlbum>[]
                : _artistAlbums(scopedArtist);
            return MusicArtistSearchScaffold(
              artistName: aliases.artistDisplayName(
                  MusicArtistIdentity.device(artist.key), artist.name),
              isAvailable: scopedArtist != null,
              results: (context, query) {
                final terms = musicSearchTerms(query);
                if (terms.isEmpty || scopedArtist == null) {
                  return const SizedBox.shrink();
                }
                final locals = AppLocalizations.of(context)!;
                final songs = _songOrder
                    .order(scopedArtist.tracks)
                    .where((track) =>
                        artistSearchMatches(terms, [track.title, track.album]))
                    .toList();
                final releases = albums.where(
                    (album) => artistSearchMatches(terms, [album.title]));
                if (songs.isEmpty && releases.isEmpty) {
                  return Center(child: Text(locals.musicNoResults));
                }
                return ListView(
                  key: ValueKey(query),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  children: [
                    if (songs.isNotEmpty) ...[
                      ListTile(title: Text(locals.musicSongs)),
                      for (final song in songs)
                        _artistTrackTile(context, locals, scopedArtist, song,
                            searchQuery: query,
                            isCurrent: current,
                            play: (current) => _play(song,
                                searchContext: context,
                                selectionCurrent: current)),
                    ],
                    if (releases.isNotEmpty) ...[
                      ListTile(title: Text(locals.musicArtistReleases)),
                      for (final release in releases)
                        _releaseTile(release, aliases,
                            source: context, isCurrent: current),
                    ],
                  ],
                );
              },
            );
          },
        );
      }),
    );
  }

  Widget _artist(
      AppLocalizations locals,
      LocalMusicArtist artist,
      MusicLibraryService aliases,
      List<LocalMusicTrack> members,
      DeviceMusicSongSelectionState selection) {
    final indexes = {
      for (final (index, track) in members.indexed)
        ValueKey(('hold', artist.key, track.playbackId, track.uri)): index,
    };
    final releases = <LocalMusicReleaseKind?, List<LocalMusicAlbum>>{};
    for (final album in _artistAlbums(artist)) {
      (releases[album.releaseKind] ??= []).add(album);
    }
    final library = _library;
    final selectionId = widget.selectionId;
    final playAll = Padding(
      padding: const EdgeInsets.all(16),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          FilledButton.icon(
            onPressed: () => _play(null),
            icon: const Icon(Icons.play_arrow),
            label: Text(locals.musicPlayAll),
          ),
          DeviceMusicCollectionQueueMenu(
            currentTracks: () {
              if (_checking ||
                  !identical(library, _library) ||
                  selectionId != widget.selectionId ||
                  artist.key != widget.artistKey) {
                return const [];
              }
              return _currentArtistSongs() ?? const [];
            },
          ),
        ],
      ),
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        playAll,
        for (final kind in [...LocalMusicReleaseKind.values, null])
          if (releases[kind] case final section?)
            ExpansionTile(
              key: PageStorageKey((
                'music-device-artist-releases',
                widget.selectionId,
                artist.key,
                kind,
              )),
              title: Text(_releaseSectionLabel(locals, kind)),
              leading: const Icon(Icons.album_outlined),
              children:
                  section.map((album) => _releaseTile(album, aliases)).toList(),
            ),
      ],
    );
    return MusicCollectionPanes(
      details: details,
      buildTracks: (context, split) => ListView.builder(
        key: PageStorageKey((
          'music-device-artist-tracks',
          widget.selectionId,
          widget.artistKey,
        )),
        itemCount: members.length + (split ? 0 : 1),
        findChildIndexCallback: (key) {
          final index = indexes[key];
          return index == null ? null : index + (split ? 0 : 1);
        },
        itemBuilder: (context, index) {
          if (!split && index == 0) return details;
          final trackIndex = split ? index : index - 1;
          final track = members[trackIndex];
          return _artistTrackTile(
            context,
            locals,
            artist,
            track,
            autofocus: isTv && trackIndex == 0,
            checked: selection.active ? selection.contains(trackIndex) : null,
            play: (current) => _play(track, selectionCurrent: current),
            toggle:
                selection.active ? () => selection.toggle(trackIndex) : null,
            onHoldPlay: (play) =>
                selection.showActions(context, trackIndex, play),
          );
        },
      ),
    );
  }

  Widget _artistTrackTile(
    BuildContext context,
    AppLocalizations locals,
    LocalMusicArtist artist,
    LocalMusicTrack track, {
    bool autofocus = false,
    required Future<void> Function(bool Function() current) play,
    String? searchQuery,
    bool Function()? isCurrent,
    VoidCallback? toggle,
    bool? checked,
    void Function(Future<void> Function() play)? onHoldPlay,
  }) {
    final selected = checked ?? (track.playbackId == widget.anchorId);
    final occurrence = MusicSelectionOccurrence(
        source: ('device-artist', widget.selectionId, artist.key, searchQuery),
        id: track.playbackId,
        title: track.title);
    Future<void> playSelected() =>
        selectMusicRow(context, occurrence, play, isCurrent: isCurrent);
    final hold = checked != null
        ? null
        : onHoldPlay != null
            ? () => onHoldPlay(playSelected)
            : () => showOnDeviceSongMenu(
                context, OnDeviceMusicEntry.device(track),
                library: _library,
                isCurrent: () => _sourceCurrent && (isCurrent?.call() ?? true),
                onPlay: playSelected);
    return MusicSongHold(
        key: ValueKey(('hold', artist.key, track.playbackId, track.uri)),
        onHold: hold,
        child: ListTile(
          key: ValueKey(track.playbackId),
          autofocus: autofocus,
          selected: selected,
          leading: MusicSelectionRowIndicator(
              occurrence: occurrence,
              child: Icon(checked != null
                  ? (checked ? Icons.check_box : Icons.check_box_outline_blank)
                  : (selected ? Icons.music_note : Icons.audiotrack_outlined))),
          title:
              Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [
              ...localMusicArtistCredit(track, artist.key)!
                  .roles
                  .map((role) => localMusicArtistRoleLabel(locals, role)),
              if (track.album case final album?) album,
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: toggle ?? playSelected,
          onLongPress: hold,
        ));
  }

  String _releaseSectionLabel(
          AppLocalizations locals, LocalMusicReleaseKind? kind) =>
      switch (kind) {
        LocalMusicReleaseKind.album => locals.localMusicBrowseAlbums,
        LocalMusicReleaseKind.ep => locals.localMusicArtistEps,
        LocalMusicReleaseKind.single => locals.localMusicArtistSingles,
        LocalMusicReleaseKind.live => locals.localMusicArtistLiveReleases,
        LocalMusicReleaseKind.compilation =>
          locals.localMusicArtistCompilations,
        LocalMusicReleaseKind.remix => locals.localMusicArtistRemixes,
        LocalMusicReleaseKind.soundtrack => locals.localMusicArtistSoundtracks,
        LocalMusicReleaseKind.djMix => locals.localMusicArtistDjMixes,
        LocalMusicReleaseKind.mixtape => locals.localMusicArtistMixtapes,
        LocalMusicReleaseKind.demo => locals.localMusicArtistDemos,
        null => locals.localMusicArtistUnclassifiedReleases,
      };

  Widget _releaseTile(LocalMusicAlbum album, MusicLibraryService aliases,
          {BuildContext? source, bool Function()? isCurrent}) =>
      ListTile(
        key: ValueKey(album.key),
        title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: _releaseByline(album, aliases),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          if (!_sourceCurrent || isCurrent?.call() == false) return;
          MusicScreen.openDeviceCollection(
            source ?? context,
            MusicDeviceAlbumPage(
              selectionId: widget.selectionId,
              albumKey: album.key,
              library: _library,
            ),
          );
        },
      );

  Widget? _releaseByline(LocalMusicAlbum album, MusicLibraryService aliases) {
    final artist = album.albumArtist;
    final artistKey = localMusicArtistKey(artist);
    final displayName = artist == null || artistKey == null
        ? artist
        : aliases.artistDisplayName(
            MusicArtistIdentity.device(artistKey), artist);
    final labels = [displayName, album.releaseDate].nonNulls.join(' · ');
    return labels.isEmpty
        ? null
        : Text(labels, maxLines: 1, overflow: TextOverflow.ellipsis);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppCubit>();
    final locals = AppLocalizations.of(context)!;
    final aliases = _aliases;
    return ListenableBuilder(
      listenable: Listenable.merge([_library, aliases.changes]),
      builder: (context, _) {
        final index = widget.artistKey == null;
        final order = index
            ? LocalMusicCategorySortMenu.readOrder(context, _orderSetting)
            : null;
        final artist = _checking ? null : _currentArtist;
        final title = artist == null
            ? locals.localMusicBrowseArtists
            : aliases.artistDisplayName(
                MusicArtistIdentity.device(artist.key), artist.name);
        final members = artist == null
            ? const <LocalMusicTrack>[]
            : _songOrder.order(artist.tracks);
        return DeviceMusicSongSelection(
          library: _library,
          tracks: members,
          source: (_library, widget.selectionId, widget.artistKey, _request),
          currentTracks: _currentArtistSongs,
          builder: (context, selection) {
            final Widget body;
            if (!_isCurrent) {
              body = Center(child: Text(locals.musicSourceUnavailable));
            } else if (_checking) {
              body = const Center(child: CircularProgressIndicator());
            } else if (artist != null) {
              body = _artist(locals, artist, aliases, members, selection);
            } else if (order != null &&
                _sourceCurrent &&
                _library.error == null) {
              final artists = order.order(
                groupLocalMusicArtists(_library.visibleTracks),
                name: (artist) => aliases.artistDisplayName(
                    MusicArtistIdentity.device(artist.key), artist.name),
                key: (artist) => artist.key,
                tracks: (artist) => artist.tracks,
              );
              body = _filteredIndex(context, locals, artists, aliases, order);
            } else {
              body = _unavailable(locals);
            }
            final page = Scaffold(
              appBar: AppBar(
                title: Text(title),
                actions: [
                  if (selection.selectButton case final button?) button,
                  if (order != null)
                    LocalMusicCategorySortMenu(
                      settingName: _orderSetting,
                      order: order,
                      isCurrent: () =>
                          _sourceCurrent &&
                          !_checking &&
                          _library.error == null,
                    ),
                  if (artist != null)
                    LocalMusicDetailSongSortMenu(
                      order: _songOrder,
                      onChanged: (order) {
                        if (_checking || _currentArtist?.key != artist.key) {
                          return;
                        }
                        setState(() => _songOrder = order);
                      },
                    ),
                  if (artist != null && !selection.active)
                    IconButton(
                      key: const ValueKey('music-device-artist-search'),
                      tooltip: locals.musicSearchArtistCatalog,
                      onPressed: () => _openArtistSearch(artist),
                      icon: const Icon(Icons.search),
                    ),
                  if (artist != null &&
                      MusicArtistIdentity.device(artist.key).isValid)
                    IconButton(
                      key: const ValueKey('music-edit-device-artist-alias'),
                      tooltip: locals.musicEditArtistAlias,
                      onPressed: () => _editAlias(artist),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                ],
              ),
              body: SafeArea(
                child: Column(children: [
                  if (selection.toolbar case final toolbar?) toolbar,
                  Expanded(child: body),
                ]),
              ),
            );
            return Shortcuts(
              shortcuts: {
                for (final key in selectKeys)
                  SingleActivator(key): const ActivateIntent(),
              },
              child: isTv ? TvOverscan(child: page) : page,
            );
          },
        );
      },
    );
  }
}

String localMusicArtistRoleLabel(
        AppLocalizations locals, LocalMusicArtistRole role) =>
    switch (role) {
      LocalMusicArtistRole.trackArtist => locals.localMusicTrackArtistCredit,
      LocalMusicArtistRole.albumArtist => locals.localMusicAlbumArtistCredit,
    };
