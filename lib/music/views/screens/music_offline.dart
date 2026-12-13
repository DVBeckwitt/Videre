import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../../app/states/app.dart';
import '../../../downloads/models/downloaded_video.dart';
import '../../../downloads/services/download_storage.dart';
import '../../../downloads/services/explicit_music_download.dart';
import '../../../downloads/states/download_manager.dart';
import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../main.dart' show isTv;
import '../../../network/activity_instance_route.dart';
import '../../../player/states/player.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../utils.dart' show prettyDurationCustom;
import '../../../utils/views/tv/components/tv_overscan.dart';
import '../../../videos/models/video.dart';
import '../../models/music_song_selection.dart';
import '../../models/on_device_music_entry.dart';
import '../../services/cached_music.dart';
import '../../services/local_music_library.dart';
import '../components/cached_music_library.dart';
import '../components/device_music_song_actions.dart';
import '../components/music_download_removal.dart';
import '../components/music_selection_row.dart';
import '../components/music_song_hold.dart';
import '../components/music_song_selection_bar.dart';
import 'music.dart';

class OfflineMusicPage extends StatefulWidget {
  const OfflineMusicPage({super.key});

  @override
  State<OfflineMusicPage> createState() => _OfflineMusicPageState();
}

class _OfflineMusicPageState extends State<OfflineMusicPage> {
  bool _showCache = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: InstanceActivityPreferences.revision,
      builder: (context, _) => _buildPage(context));

  Widget _buildPage(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final state = context.watch<AppCubit>().state;
    final cacheSupported = PlaybackCache.supported;
    final showCache = cacheSupported && _showCache;
    final musicServer = ActivityInstanceRoute.primaryFor(
        db, InstanceActivity.music, state.server);
    final session = (state.profileId, state.sessionRevision);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cacheSupported)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: Text(locals.downloads),
                  autofocus: isTv,
                  selected: !showCache,
                  onSelected: (_) => setState(() => _showCache = false),
                ),
                ChoiceChip(
                  label: Text(locals.musicCachedSongs),
                  selected: showCache,
                  onSelected: (_) => setState(() => _showCache = true),
                ),
              ],
            ),
          ),
        Expanded(
          child: switch (state) {
            _
                when state.globalLoading ||
                    state.sessionRecoveryRequired ||
                    state.profileId != db.profileId =>
              const Center(child: CircularProgressIndicator()),
            _ when showCache => CachedMusicLibrary(
                key: ValueKey((db, session, musicServer?.accountId)),
                active: TickerMode.of(context),
                server: musicServer,
                onPlay: isTv
                    ? (songs,
                        {required startIndex,
                        required server,
                        required queueTitle}) async {
                        final owner = cachedMusicOwner(server);
                        if (owner == null) return;
                        await MusicScreen.playTracks(
                          context,
                          [
                            for (final song in songs)
                              song.playbackEntry(owner, server: server)
                          ],
                          startIndex: startIndex,
                          queueTitle: queueTitle,
                        );
                      }
                    : null,
              ),
            _ => _DownloadCollection(
                key: ValueKey((db, session)),
                profileId: state.profileId,
              ),
          },
        ),
      ],
    );
    final page = Scaffold(
      appBar: AppBar(title: Text(locals.musicOfflineTitle)),
      body: SafeArea(child: isTv ? TvOverscan(child: body) : body),
    );
    if (!isTv) return page;
    return Shortcuts(
      shortcuts: {
        const SingleActivator(LogicalKeyboardKey.select):
            const ActivateIntent(),
      },
      child: page,
    );
  }
}

class _DownloadCollection extends StatelessWidget {
  const _DownloadCollection({super.key, required this.profileId});

  final String profileId;

  @override
  Widget build(BuildContext context) {
    final manager = context.read<DownloadManagerCubit?>();
    if (manager == null) {
      return Center(
          child: Text(AppLocalizations.of(context)!.musicEmptyCollection));
    }
    return BlocSelector<DownloadManagerCubit, DownloadManagerState,
        List<DownloadedVideo>>(
      bloc: manager,
      selector: (state) => state.videos,
      builder: (context, downloads) => _VerifiedDownloads(
        key: ObjectKey(manager),
        manager: manager,
        profileId: profileId,
        downloads: downloads,
      ),
    );
  }
}

class _VerifiedDownloads extends StatefulWidget {
  const _VerifiedDownloads({
    super.key,
    required this.manager,
    required this.profileId,
    required this.downloads,
  });

  final DownloadManagerCubit manager;
  final String profileId;
  final List<DownloadedVideo> downloads;

  @override
  State<_VerifiedDownloads> createState() => _VerifiedDownloadsState();
}

class _VerifiedDownloadsState extends State<_VerifiedDownloads> {
  late Future<List<MusicFileProbe>> _files;
  final _selection = MusicSongSelection<String>();
  bool _openingSelection = false;

  @override
  void initState() {
    super.initState();
    _files = _probe(widget.downloads);
  }

  @override
  void didUpdateWidget(_VerifiedDownloads oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(widget.downloads, oldWidget.downloads)) {
      _files = _probe(widget.downloads);
    }
  }

  Future<List<MusicFileProbe>> _probe(List<DownloadedVideo> downloads) =>
      widget.manager.storage.probeMusicFiles(widget.profileId, downloads);

  String _fileId(MusicFileProbe file) =>
      musicDownloadFileFingerprint(file.download, file.identity)!;

  bool Function() _captureOwner({bool Function()? submittedAfterPop}) {
    final app = context.read<AppCubit>();
    final state = app.state;
    final manager = widget.manager;
    final database = db;
    final profileId = widget.profileId;
    return () {
      final current = app.state;
      return (submittedAfterPop?.call() == true ||
              mounted && identical(widget.manager, manager)) &&
          !app.isClosed &&
          !manager.isClosed &&
          identical(db, database) &&
          database.profileId == profileId &&
          current.profileId == profileId &&
          current.sessionRevision == state.sessionRevision &&
          current.server == state.server &&
          !current.globalLoading &&
          !current.sessionRecoveryRequired;
    };
  }

  Future<void> _open(MusicFileProbe selected,
      {List<MusicFileProbe>? selection,
      bool Function()? selectionCurrent}) async {
    if (_openingSelection) return;
    final player = context.read<PlayerCubit?>();
    final manager = widget.manager;
    final route = ModalRoute.of(context);
    bool submittedAfterPop() =>
        selection == null &&
        selectionCurrent != null &&
        route?.isActive == false &&
        player != null &&
        !player.isClosed &&
        player.ownsAudioDecoder;
    final ownerCurrent = _captureOwner(submittedAfterPop: submittedAfterPop);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final locals = AppLocalizations.of(context)!;
    var openingTvPlayer = false;
    bool current() =>
        ownerCurrent() &&
        (selectionCurrent?.call() ?? true) &&
        (submittedAfterPop() ||
            (openingTvPlayer
                ? route?.isActive != false
                : route?.isCurrent != false));

    if (player == null || player.isClosed || !current()) return;
    if (selection != null) setState(() => _openingSelection = true);
    try {
      final downloads = manager.state.videos;
      final checked = await _probe(downloads);
      if (!current() || player.isClosed) return;

      final present = manager.state.videos.toSet();
      final ready = [
        for (final file in checked)
          if (present.contains(file.download)) file,
      ];
      if (mounted && listEquals(downloads, manager.state.videos)) {
        setState(() {
          _files = Future.value(ready);
        });
      }
      final byId = {for (final file in ready) _fileId(file): file};
      final queue = selection == null
          ? ready
          : [
              for (final file in selection)
                if (byId[_fileId(file)] case final verified?) verified,
            ];
      if (selection != null && queue.length != selection.length) {
        throw StateError('A selected download has changed.');
      }
      final index =
          queue.indexWhere((file) => _fileId(file) == _fileId(selected));
      if (index < 0) throw StateError('Selected download is unavailable');
      final tracks = [
        for (final file in queue)
          OnDeviceMusicEntry.download(
            file.download,
            file.identity,
            sizeBytes: file.byteLength,
          ),
      ];
      bool available() =>
          current() &&
          (selection == null
              ? manager.state.videos.contains(selected.download)
              : queue.every(
                  (file) => manager.state.videos.contains(file.download)));
      if (submittedAfterPop()) {
        await player.playOnDeviceMusic(tracks,
            startIndex: index,
            queueTitle: locals.downloads,
            isCurrent: available);
      } else if (mounted) {
        openingTvPlayer = isTv;
        await MusicScreen.playOnDeviceTracks(context, tracks,
            startIndex: index,
            queueTitle: locals.downloads,
            isCurrent: available);
      }
    } catch (_) {
      if (selectionCurrent != null) rethrow;
      if (current() && messenger?.mounted == true) {
        messenger!
            .showSnackBar(SnackBar(content: Text(locals.musicPlaybackError)));
      }
    } finally {
      if (selection != null && mounted) {
        setState(() => _openingSelection = false);
      }
    }
  }

  Widget _selectionBar(List<MusicFileProbe> files, AppLocalizations locals) {
    final ownerCurrent = _captureOwner();
    final selected = _selection.selectedRows(files, _fileId);
    final byId = {for (final file in selected) _fileId(file): file};
    final manager = widget.manager;
    final ids = files.map(_fileId);
    bool current() =>
        ownerCurrent() &&
        _selection.active &&
        selected.every((file) =>
            _selection.contains(_fileId(file)) &&
            manager.state.videos.contains(file.download));
    void close() => setState(_selection.clear);

    List<OnDeviceMusicEntry>? resolveOnDevice() => current()
        ? [
            for (final file in selected)
              OnDeviceMusicEntry.download(
                file.download,
                file.identity,
                sizeBytes: file.byteLength,
              ),
          ]
        : null;

    Future<void> remove() async {
      final removed = await confirmMusicDownloadRemoval(
        context,
        manager,
        selected.map((file) => file.download).toList(),
        isCurrent: ownerCurrent,
        revalidate: (downloads) async {
          final checked = await _probe(downloads);
          return checked.length == downloads.length &&
              checked.every((file) => byId.containsKey(_fileId(file)));
        },
      );
      if (removed != null &&
          removed > 0 &&
          ownerCurrent() &&
          !selected
              .any((file) => manager.state.videos.contains(file.download))) {
        close();
      }
    }

    return MusicSongSelectionBar(
      selected: [
        for (final file in selected)
          musicDownloadSelectionEntry(file.download,
              fingerprint: _fileId(file)),
      ],
      allSelected: _selection.allSelected(ids),
      onToggleAll: files.isEmpty
          ? null
          : () => setState(() => _selection.toggleAll(ids)),
      onClose: close,
      isCurrent: current,
      resolveOnDevice: resolveOnDevice,
      onRemoveDownloads: selected.isEmpty ? null : remove,
      onPlay: (List<Video> tracks) {
        final entries = [
          for (final track in tracks) byId[track.explicitMusicDownload]!,
        ];
        return _open(entries.first, selection: entries);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    return PopScope(
      canPop: !_selection.active,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selection.active) setState(_selection.clear);
      },
      child: FutureBuilder(
        future: _files,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final files = snapshot.data ?? const <MusicFileProbe>[];
          _selection.retain(files.map(_fileId));
          return Column(
            children: [
              if (_selection.active) _selectionBar(files, locals),
              Expanded(
                child: files.isEmpty
                    ? Center(child: Text(locals.musicEmptyCollection))
                    : ListView.builder(
                        itemCount: files.length,
                        itemBuilder: (context, index) {
                          final file = files[index];
                          final id = _fileId(file);
                          final song = file.download.musicMetadata!;
                          final occurrence = MusicSelectionOccurrence(
                              source: 'offline-downloads',
                              id: id,
                              title: song.title,
                              entry: file.download);
                          final seconds = file.download.lengthSeconds;
                          final selecting = _selection.active;
                          final selected = _selection.contains(id);
                          void select() => setState(() => selecting
                              ? _selection.toggle(id)
                              : _selection.start(id));
                          Future<void> play() => selectMusicRow(
                              this.context,
                              occurrence,
                              (current) =>
                                  _open(file, selectionCurrent: current),
                              isCurrent: _captureOwner());
                          void openSongMenu() {
                            final ownerCurrent = _captureOwner();
                            showOnDeviceSongMenu(
                                context,
                                OnDeviceMusicEntry.download(
                                    file.download, file.identity,
                                    sizeBytes: file.byteLength),
                                library: LocalMusicLibrary.instance,
                                isCurrent: () =>
                                    ownerCurrent() &&
                                    widget.manager.state.videos
                                        .contains(file.download),
                                onPlay: play,
                                onSelectSong: select);
                          }

                          final hold = _openingSelection || selecting
                              ? null
                              : openSongMenu;
                          final tile = ListTile(
                            key: ValueKey(id),
                            selected: selected,
                            leading: MusicSelectionRowIndicator(
                                occurrence: occurrence,
                                child: const Icon(Icons.music_note)),
                            title: Text(song.title),
                            subtitle:
                                song.artist.isEmpty ? null : Text(song.artist),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (seconds > 0)
                                  Text(prettyDurationCustom(
                                      Duration(seconds: seconds))),
                                if (!_openingSelection)
                                  MusicSongSelectButton(
                                    selected: selecting ? selected : null,
                                    onPressed: select,
                                  ),
                              ],
                            ),
                            onTap: _openingSelection
                                ? null
                                : selecting
                                    ? select
                                    : play,
                            onLongPress: hold,
                          );
                          return MusicSongHold(
                              key: ValueKey(('hold', id)),
                              onHold: hold,
                              child: tile);
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
