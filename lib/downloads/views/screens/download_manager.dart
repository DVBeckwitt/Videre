import 'package:auto_route/annotations.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/views/components/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_song_selection.dart';
import 'package:clipious/music/views/components/music_download_removal.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_song_selection_bar.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../components/playable_downloads.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../models/downloaded_video.dart';
import '../../services/download_stop_pending.dart';
import '../../services/explicit_music_download.dart';
import '../../states/download_manager.dart';
import '../components/download_folder.dart';

@RoutePage()
class DownloadManagerScreen extends StatelessWidget {
  const DownloadManagerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final owner = context.select((AppCubit app) {
      final state = app.state;
      return (state.profileId, state.sessionRevision, state.server);
    });
    // Rows follow their own transfers. Progress alone must not fingerprint
    // every completed song or rebuild the selection controls.
    final (manager, _, _, _) = context.select((DownloadManagerCubit manager) {
      final state = manager.state;
      return (manager, state.videos, state.wifiOnly, state.waitingForWifi);
    });
    return _DownloadManagerView(
      key: ValueKey((db, owner, manager)),
      profileId: owner.$1,
      manager: manager,
      state: manager.state,
    );
  }
}

class _DownloadManagerView extends StatefulWidget {
  const _DownloadManagerView({
    super.key,
    required this.profileId,
    required this.manager,
    required this.state,
  });

  final String profileId;
  final DownloadManagerCubit manager;
  final DownloadManagerState state;

  @override
  State<_DownloadManagerView> createState() => _DownloadManagerViewState();
}

class _DownloadManagerViewState extends State<_DownloadManagerView> {
  final _selection = MusicSongSelection<String>();
  int _selectionRevision = 0;
  final _selectFocus = FocusNode();
  final _closeFocus = FocusNode();
  bool _clearing = false;

  @override
  void didUpdateWidget(_DownloadManagerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selection.active &&
        !listEquals(oldWidget.state.videos, widget.state.videos)) {
      _selection.retain(
        _songDownloads(widget.state).map(musicDownloadFingerprint),
      );
    }
  }

  @override
  void dispose() {
    _selectFocus.dispose();
    _closeFocus.dispose();
    super.dispose();
  }

  Iterable<DownloadedVideo> _songDownloads(DownloadManagerState state) =>
      state.videos.where(
        (file) =>
            file.profileId == widget.profileId &&
            file.audioOnly &&
            file.musicMetadata?.title.trim().isNotEmpty == true &&
            file.downloadComplete &&
            !file.downloadFailed &&
            !file.storageFailed &&
            !file.authenticationRequired,
      );

  void _focus(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && node.context != null) node.requestFocus();
    });
  }

  void _editSelection(VoidCallback edit) {
    setState(() {
      _selectionRevision++;
      edit();
    });
  }

  void _start([String? fileId]) {
    if (_clearing) return;
    _editSelection(() {
      if (fileId == null) {
        _selection.begin();
      } else {
        _selection.start(fileId);
      }
    });
    _focus(_closeFocus);
  }

  void _close() {
    _editSelection(_selection.clear);
    _focus(_selectFocus);
  }

  Future<void> _clearDownloads() async {
    if (_clearing) return;
    final manager = widget.manager;
    final database = db;
    final profileId = widget.profileId;
    final session = MusicLibrarySession(context.read<AppCubit>());
    final route = ModalRoute.of(context);
    final locals = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);

    bool isSessionCurrent() =>
        session.isCurrent &&
        identical(db, database) &&
        database.profileId == profileId &&
        !manager.isClosed;

    bool isCurrentView() =>
        mounted &&
        isSessionCurrent() &&
        identical(context.read<DownloadManagerCubit?>(), manager) &&
        route?.isCurrent != false;

    void showResult(String text) {
      if (messenger.mounted && isCurrentView()) {
        messenger.showSnackBar(SnackBar(content: Text(text)));
      }
    }

    if (!isCurrentView()) return;
    var started = false;
    try {
      final approval = manager.captureDownloadDeletion(manager.state.videos);
      if (approval.count == 0) {
        showResult(locals.downloadsClearNone);
        return;
      }

      final confirmed = await session.showDialog<bool>(context, (dialog) {
        return AlertDialog(
          key: const ValueKey('downloads-clear-dialog'),
          scrollable: true,
          title: Text(locals.downloadsClear),
          content: Text(locals.downloadsClearConfirm(approval.count)),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(dialog).pop(false),
              child: Text(locals.cancel),
            ),
            TextButton(
              key: const ValueKey('downloads-clear-confirm'),
              style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialog).colorScheme.error),
              onPressed: () => Navigator.of(dialog).pop(true),
              child: Text(locals.delete),
            ),
          ],
        );
      });
      if (_clearing || confirmed != true || !isCurrentView()) return;

      started = true;
      setState(() => _clearing = true);
      final removed = await manager.deleteDownloadSelection(approval,
          isCurrent: isSessionCurrent);
      showResult(removed == approval.count
          ? locals.downloadsCleared(removed)
          : locals.downloadsClearPartial(removed, approval.count));
    } on DownloadStopPending {
      showResult(locals.downloadStopPending);
    } catch (_) {
      showResult(locals.downloadsClearFailed);
    } finally {
      if (mounted && started) setState(() => _clearing = false);
    }
  }

  Widget _selectionBar(Map<DownloadedVideo, String> songIds) {
    final revision = _selectionRevision;
    final selected = _selection.selectedRows(
      songIds.keys,
      (file) => songIds[file]!,
    );
    final selectedIds = selected.map((file) => songIds[file]!).toList();
    final manager = widget.manager;
    final database = db;
    final session = MusicLibrarySession(context.read<AppCubit>());
    final route = ModalRoute.of(context);

    bool ownerCurrent() =>
        mounted &&
        session.isCurrent &&
        identical(db, database) &&
        database.profileId == widget.profileId &&
        identical(context.read<DownloadManagerCubit?>(), manager) &&
        !manager.isClosed;
    List<DownloadedVideo> liveSelection() => _selection.selectedRows(
          _songDownloads(manager.state),
          musicDownloadFingerprint,
        );
    var checkingPlayback = false;
    bool isCurrent() {
      if (!ownerCurrent() ||
          !_selection.active ||
          revision != _selectionRevision) {
        return false;
      }
      final liveIds = liveSelection().map(musicDownloadFingerprint).toList();
      if (!checkingPlayback || liveIds.length >= selectedIds.length) {
        return listEquals(selectedIds, liveIds);
      }
      // File checks can retire a missing file's URI, proof and dates, and
      // recover its legacy folder. Keep every other saved field pinned.
      final failed = {
        for (final file in manager.state.videos)
          if (file.downloadFailed) file.videoId: file,
      };
      bool missing(DownloadedVideo file) {
        final saved = failed[file.videoId];
        return saved != null &&
            file
                .copyWith(
                  downloadFailed: true,
                  downloadComplete: false,
                  folderUri: file.folderUri ?? saved.folderUri,
                  storageUri: saved.storageUri == null ? null : file.storageUri,
                  playbackProvenance: null,
                  completedAt: null,
                )
                .hasSameSavedData(saved);
      }

      return listEquals([
        for (final file in selected)
          if (!missing(file)) songIds[file]!,
      ], liveIds);
    }

    List<DownloadedVideo>? resolveDownloads(List<Video> tracks) {
      if (!isCurrent()) return null;
      final files = [
        for (final track in tracks)
          if (readyMusicDownload(
            database,
            track.videoId,
            fingerprint: track.explicitMusicDownload,
          )
              case final file?)
            file.copyWith(explicitMusicDownload: track.explicitMusicDownload),
      ];
      return files.length == tracks.length ? files : null;
    }

    Future<void> remove() async {
      if (!isCurrent()) return;
      final removed = await confirmMusicDownloadRemoval(
        context,
        manager,
        selected,
        isCurrent: () => ownerCurrent() && route?.isCurrent != false,
      );
      if (removed != null &&
          removed > 0 &&
          ownerCurrent() &&
          _selection.active &&
          liveSelection().isEmpty) {
        _close();
      }
    }

    return MusicSongSelectionBar(
      selected: selected.map(musicDownloadSelectionEntry).toList(),
      allSelected: _selection.allSelected(songIds.values),
      onToggleAll: songIds.isEmpty
          ? null
          : () => _editSelection(() => _selection.toggleAll(songIds.values)),
      onClose: _close,
      closeFocus: _closeFocus,
      isCurrent: isCurrent,
      resolveDownloads: resolveDownloads,
      onRemoveDownloads: selected.isEmpty ? null : remove,
      onPlay: (tracks) async {
        final files = resolveDownloads(tracks);
        final player = context.read<PlayerCubit?>();
        if (files == null || files.isEmpty || player == null) return;
        final request = player.musicSelectionRequestRevision;
        bool current() =>
            isCurrent() &&
            route?.isCurrent != false &&
            identical(context.read<PlayerCubit?>(), player) &&
            !player.isClosed &&
            player.musicSelectionRequestRevision == request;
        checkingPlayback = true;
        final ready =
            await playableDownloads(context, files, isCurrent: current);
        if (ready.isNotEmpty && current()) {
          await player.playOfflineVideos(ready, fromMusic: true);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final state = widget.state;
    final manager = widget.manager;
    final songIds = {
      for (final file in _songDownloads(state))
        file: musicDownloadFingerprint(file),
    };
    final selecting = _selection.active;
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selection.active) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(locals.downloads),
          actions: [
            if (!selecting) ...[
              if (songIds.isNotEmpty)
                IconButton(
                  focusNode: _selectFocus,
                  tooltip: locals.musicQueueSelect,
                  icon: const Icon(Icons.checklist_rounded),
                  onPressed: _clearing ? null : _start,
                ),
              IconButton(
                tooltip: locals.downloadFolder,
                icon: const Icon(Icons.folder_open),
                onPressed: () => showDownloadFolder(context),
              ),
              IconButton(
                tooltip: locals.downloadsWifiOnly,
                isSelected: state.wifiOnly,
                icon: const Icon(Icons.wifi),
                selectedIcon: const Icon(Icons.wifi_lock),
                onPressed: () => manager.setWifiOnly(!state.wifiOnly),
              ),
            ],
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: innerHorizontalPadding),
            child: Column(
              children: [
                if (selecting)
                  _selectionBar(songIds)
                else if (state.videos.isNotEmpty || _clearing) ...[
                  if (state.wifiOnly)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(state.waitingForWifi
                          ? locals.downloadsWaitingForWifi
                          : locals.downloadsWifiOnly),
                    ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: !_clearing && manager.canPlayAll()
                            ? () async {
                                try {
                                  await manager.playAll();
                                } on PlatformException {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                            content: Text(
                                                locals.downloadFolderError)));
                                  }
                                }
                              }
                            : null,
                        icon: const Icon(Icons.playlist_play),
                        label: Text(locals.downloadsPlayAll),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('downloads-clear'),
                        style: OutlinedButton.styleFrom(
                            foregroundColor:
                                Theme.of(context).colorScheme.error),
                        onPressed: _clearing ? null : _clearDownloads,
                        icon: _clearing
                            ? const SizedBox.square(
                                dimension: 18,
                                child: MotionLoadingIndicator(
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                ),
                              )
                            : const Icon(Icons.delete_sweep_outlined),
                        label: Text(_clearing
                            ? locals.downloadsClearing
                            : locals.downloadsClear),
                      ),
                    ],
                  ),
                ],
                Expanded(
                  child: state.videos.isEmpty
                      ? Center(child: Text(locals.noDownloadedVideos))
                      : ListView.builder(
                          itemCount: state.videos.length,
                          itemBuilder: (context, index) {
                            final file = state.videos[index];
                            final id = songIds[file];
                            return DownloadedVideoView(
                              key: ValueKey((file.profileId, file.videoId)),
                              video: file,
                              selectionMode: selecting,
                              selected: id != null && _selection.contains(id),
                              onSelect: id == null
                                  ? null
                                  : selecting
                                      ? () => _editSelection(
                                          () => _selection.toggle(id))
                                      : () => _start(id),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
