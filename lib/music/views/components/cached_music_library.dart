import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:videre_proxy/videre_proxy.dart';

import '../../../app/states/app.dart';
import '../../../downloads/states/download_manager.dart';
import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/activity_instance_route.dart';
import '../../../player/states/player.dart';
import '../../../settings/models/db/server.dart';
import '../../../utils.dart' show prettyDurationCustom;
import '../../../utils/motion.dart';
import '../../models/music_song_selection.dart';
import '../../services/cached_music.dart';
import 'music_selection_row.dart';
import 'music_song_hold.dart';
import 'music_song_selection_bar.dart';

class CachedMusicLibrary extends StatefulWidget {
  const CachedMusicLibrary({
    super.key,
    required this.active,
    required this.server,
    this.onPlay,
  });

  final bool active;
  final Server? server;
  final Future<void> Function(
    List<CachedMusicSong> songs, {
    required int startIndex,
    required Server server,
    required String queueTitle,
  })? onPlay;

  @override
  State<CachedMusicLibrary> createState() => _CachedMusicLibraryState();
}

class _CachedMusicLibraryState extends State<CachedMusicLibrary>
    with WidgetsBindingObserver {
  final _selection = MusicSongSelection<(String, String)>();
  ({
    List<CachedMusicSong> songs,
    Map<(String, String), int> positions
  })? _listing;
  int _request = 0;
  bool _checking = false;
  bool _keeping = false;
  bool _failed = false;
  bool _songEvicted = false;
  bool _visible = false;
  late bool _foreground;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateVisibility();
  }

  @override
  void didUpdateWidget(CachedMusicLibrary oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateVisibility(ownerChanged: oldWidget.server != widget.server);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateVisibility();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _updateVisibility({bool ownerChanged = false}) {
    final visible = widget.active && _foreground;
    if (!ownerChanged && visible == _visible) return;
    _visible = visible;
    final request = ++_request;
    _selection.clear();
    _listing = null;
    _checking = false;
    _failed = false;
    _songEvicted = false;
    if (!visible) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visible && request == _request) {
        unawaited(_refresh());
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool Function() _captureCurrentView(Server server,
      {bool Function()? allowHidden}) {
    final app = context.read<AppCubit>();
    final session = app.state;
    final database = db;
    return () {
      if (app.isClosed ||
          !identical(db, database) ||
          (allowHidden?.call() != true && (!mounted || !_visible))) {
        return false;
      }
      final state = app.state;
      return !state.globalLoading &&
          !state.sessionRecoveryRequired &&
          state.profileId == database.profileId &&
          state.profileId == server.profileId &&
          state.sessionRevision == session.sessionRevision &&
          ActivityInstanceRoute.primaryFor(
                  db, InstanceActivity.music, state.server) ==
              server;
    };
  }

  Future<void> _keepSong(CachedMusicSong song, Server server,
      DownloadManagerCubit manager, bool Function() viewIsCurrent) async {
    bool current() =>
        viewIsCurrent() &&
        !manager.isClosed &&
        identical(context.read<DownloadManagerCubit?>(), manager);

    if (_checking || _keeping || !current()) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final locals = AppLocalizations.of(context)!;
    setState(() => _keeping = true);
    KeepCachedMusicResult result;
    try {
      result = await manager.keepCachedMusicSong(server, song);
    } catch (_) {
      result = KeepCachedMusicResult.failed;
    } finally {
      if (mounted) setState(() => _keeping = false);
    }
    if (!current()) return;
    if (messenger?.mounted == true) {
      final message = switch (result) {
        KeepCachedMusicResult.saved => locals.musicCachedSongKept,
        KeepCachedMusicResult.alreadySaved => locals.musicCachedSongAlreadyKept,
        KeepCachedMusicResult.unavailable => locals.musicCachedSongEvicted,
        KeepCachedMusicResult.conflictingDownload =>
          locals.musicCachedSongDownloadConflict,
        KeepCachedMusicResult.failed => locals.musicCachedSongKeepFailed,
      };
      messenger!.showSnackBar(SnackBar(content: Text(message)));
    }
    if (result == KeepCachedMusicResult.unavailable && !_checking) {
      await _refresh();
    }
  }

  (String, String) _songId(CachedMusicSong song) =>
      (song.videoId, song.rendition);

  Future<void> _selectSong(CachedMusicSong song, Server server,
      MusicSelectionOccurrence occurrence) {
    var presenting = false;
    final route = ModalRoute.of(context);
    final current = _captureCurrentView(server,
        allowHidden: () => presenting && mounted && route?.isCurrent == false);
    return selectMusicRow(
        context,
        occurrence,
        (ownsRequest) => _refresh(
            selected: song,
            selectionCurrent: ownsRequest,
            onPresent: () => presenting = true),
        isCurrent: current);
  }

  Future<void> _refresh({
    CachedMusicSong? selected,
    List<CachedMusicSong>? playInOrder,
    List<CachedMusicSong> remove = const [],
    bool Function()? selectionCurrent,
    VoidCallback? onPresent,
  }) async {
    final server = widget.server;
    if (!_visible || server == null) return;
    final onPlay = widget.onPlay;
    final player = remove.isNotEmpty || selected != null
        ? context.read<PlayerCubit?>()
        : null;
    final route = ModalRoute.of(context);
    bool submittedAfterPop() =>
        selectionCurrent != null &&
        route?.isActive == false &&
        player != null &&
        !player.isClosed &&
        player.ownsAudioDecoder;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final locals = AppLocalizations.of(context)!;
    final viewIsCurrent =
        _captureCurrentView(server, allowHidden: submittedAfterPop);
    final request = ++_request;
    bool current() =>
        (request == _request || submittedAfterPop()) &&
        viewIsCurrent() &&
        (selectionCurrent?.call() ?? true);

    if (!current()) return;
    setState(() {
      _checking = selectionCurrent == null;
      _failed = false;
      _songEvicted = false;
    });
    final messages = <String>{};
    for (final song in remove) {
      if (!current()) return;
      final playing = player?.state.currentlyPlaying;
      final cached = CachedMusicPlayback.of(playing);
      String message;
      try {
        final result = cached != null &&
                playing?.videoId == song.videoId &&
                cached.rendition == song.rendition &&
                cached.owner == cachedMusicOwner(server)
            ? CachedMusicRemoval.inUse
            : await removeCachedMusicSong(server, song);
        message = switch (result) {
          CachedMusicRemoval.removed => locals.musicCachedSongRemoved,
          CachedMusicRemoval.missing => locals.musicCachedSongEvicted,
          CachedMusicRemoval.inUse => locals.musicCachedSongInUse,
        };
      } catch (_) {
        message = locals.musicRemoveCachedSongError;
      }
      messages.add(message);
    }
    if (!current()) return;
    for (final message in messages) {
      if (messenger?.mounted == true) {
        messenger!.showSnackBar(SnackBar(content: Text(message)));
      }
    }

    final List<CachedMusicSong> songs;
    try {
      songs = await listCachedMusicSongs(server);
    } catch (_) {
      if (selectionCurrent != null) rethrow;
      if (current()) {
        setState(() {
          _listing = null;
          _selection.clear();
          _checking = false;
          _failed = true;
        });
      }
      return;
    }
    if (!current()) return;
    final positions = {
      for (final (index, song) in songs.indexed) _songId(song): index,
    };
    final queue = playInOrder == null
        ? songs
        : [
            for (final song in playInOrder)
              if (positions[_songId(song)] case final index?) songs[index],
          ];
    final index = selected == null ||
            (playInOrder != null && queue.length != playInOrder.length)
        ? -1
        : queue.indexWhere((song) => _songId(song) == _songId(selected));
    if (!submittedAfterPop()) {
      setState(() {
        _listing = (songs: songs, positions: positions);
        _selection.retain(positions.keys);
        if (remove.isNotEmpty && !positions.keys.any(_selection.contains)) {
          _selection.clear();
        }
        _checking = index >= 0 && selectionCurrent == null;
        _songEvicted = selected != null && index < 0;
      });
    }
    if (index < 0) {
      if (selectionCurrent != null) {
        throw StateError('Selected cache entry is unavailable');
      }
      return;
    }
    try {
      if (onPlay != null && !submittedAfterPop()) {
        onPresent?.call();
        await onPlay(
          queue,
          startIndex: index,
          server: server,
          queueTitle: locals.musicCachedSongs,
        );
      } else {
        await player!.playCachedMusicSongs(
          queue,
          startIndex: index,
          server: server,
          queueTitle: locals.musicCachedSongs,
          isCurrent: current,
        );
      }
    } catch (_) {
      if (selectionCurrent != null) rethrow;
      if (current() && messenger?.mounted == true) {
        messenger!.showSnackBar(
          SnackBar(content: Text(locals.musicPlaybackError)),
        );
      }
    }
    if (current() && !submittedAfterPop()) await _refresh();
  }

  Widget _songActions(
    CachedMusicSong song,
    AppLocalizations locals,
    Server server,
    DownloadManagerCubit? manager,
    bool Function() viewIsCurrent,
    MenuController controller,
  ) {
    final busy = _checking || _keeping;
    return _CachedMusicSongMenu(
      controller: controller,
      enabled: !_checking,
      items: [
        MenuItemButton(
          onPressed: busy ? null : () => _startSelection(song),
          leadingIcon: const Icon(Icons.check_box_outline_blank),
          child: Text(locals.musicSelectSong),
        ),
        if (manager != null)
          MenuItemButton(
            onPressed: busy
                ? null
                : () =>
                    unawaited(_keepSong(song, server, manager, viewIsCurrent)),
            leadingIcon: const Icon(Icons.download),
            child: Text(locals.musicCachedSongKeep),
          ),
        MenuItemButton(
          onPressed: busy ? null : () => unawaited(_refresh(remove: [song])),
          leadingIcon: const Icon(Icons.delete_outline),
          child: Text(locals.musicRemoveCachedSong),
        ),
      ],
    );
  }

  void _startSelection(CachedMusicSong song) =>
      setState(() => _selection.start(_songId(song)));

  Future<void> _confirmCacheRemoval(
    List<CachedMusicSong> songs,
    bool Function() isCurrent,
    AppLocalizations locals,
  ) async {
    if (_checking || _keeping || !isCurrent()) return;
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: false,
      animationStyle: AppMotion.dialogStyle(context),
      builder: (context) => AlertDialog(
        title: Text(locals.musicRemoveCachedSong),
        content: Text(locals.musicRemoveCachedSongsConfirm(songs.length)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(locals.cancel)),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(locals.musicRemoveCachedSong)),
        ],
      ),
    );
    if (confirmed == true && isCurrent()) await _refresh(remove: songs);
  }

  Widget _selectionBar(List<CachedMusicSong> songs, Server server,
      AppLocalizations locals, bool Function() viewIsCurrent) {
    final owner = cachedMusicOwner(server)!;
    final selected = _selection.selectedRows(songs, _songId);
    final ids = songs.map(_songId);
    final byId = {for (final song in selected) _songId(song): song};
    bool current() =>
        viewIsCurrent() &&
        _selection.active &&
        selected.every((song) => _selection.contains(_songId(song)));

    return MusicSongSelectionBar(
      selected: [
        for (final song in selected) song.playbackEntry(owner, server: server)
      ],
      allSelected: _selection.allSelected(ids),
      onToggleAll: _checking || songs.isEmpty
          ? null
          : () => setState(() => _selection.toggleAll(ids)),
      onClose: () => setState(_selection.clear),
      isCurrent: current,
      onPlay: (tracks) async {
        if (_checking || _keeping) return;
        final queue = [
          for (final track in tracks)
            byId[(track.videoId, CachedMusicPlayback.of(track)!.rendition)]!,
        ];
        await _refresh(selected: queue.first, playInOrder: queue);
      },
      removal: selected.isEmpty || _checking || _keeping
          ? null
          : (
              label: locals.musicRemoveCachedSong,
              run: () => _confirmCacheRemoval(selected, current, locals),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final server = widget.server;
    if (server == null || server.profileId != db.profileId) {
      return Center(child: Text(locals.playbackCacheUnavailable));
    }
    final manager = context.read<DownloadManagerCubit?>();
    final viewIsCurrent = _captureCurrentView(server);
    final listing = _listing;
    final selecting = _selection.active;
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting) setState(_selection.clear);
      },
      child: Column(
        children: [
          if (selecting)
            _selectionBar(
                listing?.songs ?? const [], server, locals, viewIsCurrent)
          else
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 16, end: 6),
              child: Row(
                children: [
                  Expanded(child: Text(locals.musicCachedSongsHint)),
                  IconButton(
                    key: const ValueKey('music-cached-songs-refresh'),
                    tooltip: locals.refresh,
                    onPressed: _checking ? null : _refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
            ),
          if (_songEvicted)
            Semantics(
              liveRegion: true,
              child: Text(locals.musicCachedSongEvicted),
            ),
          Expanded(
            child: switch (listing) {
              null when _failed =>
                Center(child: Text(locals.musicCachedSongsError)),
              null => const Center(child: CircularProgressIndicator()),
              (songs: [], positions: _) =>
                Center(child: Text(locals.musicCachedSongsEmpty)),
              (:final songs, :final positions) => ListView.builder(
                  itemCount: songs.length,
                  findChildIndexCallback: (key) =>
                      key is ValueKey<(String, String)>
                          ? positions[key.value]
                          : null,
                  itemBuilder: (context, index) {
                    final song = songs[index];
                    final id = _songId(song);
                    final occurrence = MusicSelectionOccurrence(
                        source: ('cached', server.accountId),
                        id: id,
                        title: song.title);
                    final selected = _selection.contains(id);
                    final actions = MenuController();
                    void toggle() => setState(() => _selection.toggle(id));
                    final hold = selecting || _checking || _keeping
                        ? null
                        : () {
                            if (viewIsCurrent()) actions.open();
                          };
                    final tile = ListTile(
                      selected: selected,
                      leading: selecting
                          ? MusicSongSelectButton(
                              selected: selected, onPressed: toggle)
                          : MusicSelectionRowIndicator(
                              occurrence: occurrence,
                              child: const Icon(Icons.music_note)),
                      title: Text(song.title),
                      subtitle: song.artist.isEmpty ? null : Text(song.artist),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (song.lengthSeconds > 0)
                            Text(prettyDurationCustom(
                                Duration(seconds: song.lengthSeconds))),
                          if (!selecting)
                            _songActions(song, locals, server, manager,
                                viewIsCurrent, actions),
                        ],
                      ),
                      onTap: _checking
                          ? null
                          : selecting
                              ? toggle
                              : () => _selectSong(song, server, occurrence),
                      onLongPress: hold,
                    );
                    return MusicSongHold(
                        key: ValueKey(id), onHold: hold, child: tile);
                  },
                ),
            },
          ),
        ],
      ),
    );
  }
}

class _CachedMusicSongMenu extends StatefulWidget {
  const _CachedMusicSongMenu({
    required this.controller,
    required this.enabled,
    required this.items,
  });

  final MenuController controller;
  final bool enabled;
  final List<Widget> items;

  @override
  State<_CachedMusicSongMenu> createState() => _CachedMusicSongMenuState();
}

class _CachedMusicSongMenuState extends State<_CachedMusicSongMenu> {
  final _focus = FocusNode(debugLabel: 'Cached song actions');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MenuAnchor(
        controller: widget.controller,
        childFocusNode: _focus,
        consumeOutsideTap: true,
        crossAxisUnconstrained: false,
        menuChildren: widget.items,
        builder: (context, controller, _) => IconButton(
          tooltip: MaterialLocalizations.of(context).showMenuTooltip,
          focusNode: _focus,
          onPressed: widget.enabled
              ? (controller.isOpen ? controller.close : controller.open)
              : null,
          icon: const Icon(Icons.more_vert),
        ),
      );
}
