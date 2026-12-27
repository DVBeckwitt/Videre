import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../downloads/models/downloaded_video.dart';
import '../../../downloads/states/download_manager.dart';
import '../../../globals.dart' show db;
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/activity_instance_route.dart';
import '../../../player/models/playback_queue.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../playlists/models/playlist_reference.dart';
import '../../../settings/models/db/server.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../videos/models/ided_video.dart';
import '../../../videos/models/video.dart';
import '../../services/cached_music.dart';
import '../../services/music_offline_collection.dart';
import '../../services/music_queue_preparation.dart';
import 'music_library_actions.dart';
import 'music_saved_queues.dart';
import 'shared_music_queue_dialog.dart';

List<IdedVideo> _upcoming(PlayerCubit player) {
  final state = player.state;
  final source = state.videos.isNotEmpty ? state.videos : state.offlineVideos;
  final byId = {for (final entry in source) playbackQueueId(entry): entry};
  final opening = player.openingMusicEntry;
  if (opening != null) byId.remove(playbackQueueId(opening));
  byId.remove(state.currentQueueId);
  return [
    for (final id in state.playQueue)
      if (byId.remove(id) case final row?) row,
  ];
}

bool _canDownload(Video row, Server server) {
  if (row.filtered ||
      row.filterHide ||
      row.liveNow == true ||
      row.isUpcoming == true ||
      row.explicitMusicDownload != null ||
      row.downloadPlaybackOnly ||
      CachedMusicPlayback.of(row) != null ||
      !DownloadedVideo.isSafeFileId(row.videoId)) {
    return false;
  }
  final bound = row.watchSource;
  if (bound != null && bound.resolve(db)?.accountId != server.accountId) {
    return false;
  }
  final connection = row.playbackConnection ?? row.backendPlayback;
  return (connection == null ||
          cachedMusicOwner(connection.preferredServer) ==
              cachedMusicOwner(server)) &&
      db.getDownloadByVideoId(row.videoId) == null;
}

Server? _savedQueueAccount(Server account) {
  final key = cachedMusicOwner(account);
  if (key == null) return null;
  final saved = db.getAccount(account.accountId);
  return saved != null && key == cachedMusicOwner(saved) ? saved : null;
}

Future<Server?> _queueAccount(PlayerCubit player, List<IdedVideo> entries,
    AppState session, Server? musicPrimary) async {
  final reference = player.playlistReference;
  try {
    final owner = db.forProfile(session.profileId);
    if (reference?.kind == PlaylistSourceKind.account) {
      return reference!.resolveServer(owner);
    }
    final playing = player.state.currentlyPlaying;
    for (final row in [
      if (playing != null) playing,
      ...entries.whereType<Video>()
    ]) {
      if (row.watchSource case final bound?) return bound.resolve(owner);
      final connection = row.playbackConnection ?? row.backendPlayback;
      if (connection != null) {
        return _savedQueueAccount(connection.preferredServer);
      }
      if (CachedMusicPlayback.of(row) case final cached?) {
        return (await owner.getServers())
            .where((account) => cachedMusicOwner(account) == cached.owner)
            .firstOrNull;
      }
    }
    return musicPrimary;
  } on StateError {
    return null;
  }
}

Future<void> showMusicQueueOptions(BuildContext context,
    {required bool Function() isCurrent,
    required bool television,
    required bool showPrepare}) async {
  final player = context.read<PlayerCubit>();
  final app = context.read<AppCubit>();
  final manager = context.read<DownloadManagerCubit?>();
  final command = await showDialog<Future<void> Function()>(
    context: context,
    useRootNavigator: false,
    builder: (_) => MultiBlocProvider(
      providers: [
        BlocProvider.value(value: player),
        BlocProvider.value(value: app),
        if (manager != null) BlocProvider.value(value: manager),
      ],
      child: _QueueOptions(
        television: television,
        showPrepare: showPrepare,
        isCurrent: isCurrent,
        savedQueues: () => showMusicSavedQueues(context),
        shareQueue: () => showSharedMusicQueue(context, player, app),
        download: (entries, songs, owner) async {
          bool current() =>
              isCurrent() &&
              listEquals(entries, _upcoming(player)) &&
              _savedQueueAccount(owner) != null;
          if (!current()) return;
          await MusicLibraryActions.download(context, songs,
              inPlayer: true, queueOwner: owner, canDownload: current);
        },
      ),
    ),
  );
  if (command != null && context.mounted && isCurrent()) await command();
}

class _QueueOptions extends StatefulWidget {
  const _QueueOptions({
    required this.television,
    required this.showPrepare,
    required this.isCurrent,
    required this.savedQueues,
    required this.shareQueue,
    required this.download,
  });

  final bool television;
  final bool showPrepare;
  final bool Function() isCurrent;
  final Future<void> Function() savedQueues;
  final Future<void> Function() shareQueue;
  final Future<void> Function(List<IdedVideo>, List<Video>, Server) download;

  @override
  State<_QueueOptions> createState() => _QueueOptionsState();
}

class _QueueOptionsState extends State<_QueueOptions>
    with WidgetsBindingObserver {
  List<IdedVideo>? _checked;
  List<DownloadedVideo>? _downloads;
  AppState? _session;
  Server? _musicPrimary;
  Future<({Server? owner, Set<String> offline})>? _probe;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(() => _checked = null);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: InstanceActivityPreferences.revision,
        builder: (context, _) => _buildOptions(context),
      );

  Widget _buildOptions(BuildContext context) {
    final labels = AppLocalizations.of(context)!;
    final app = context.watch<AppCubit>();
    final session = app.state;
    final database = db;
    final player = context.read<PlayerCubit>();
    final canShare = context.select(canShareMusicQueue);
    context.select((PlayerCubit p) => (
          p.playlistGeneration,
          p.musicQueueRevision,
          p.state.currentQueueId,
          p.openingMusicEntry,
        ));
    final entries = _upcoming(player);
    final manager = context.read<DownloadManagerCubit?>();
    final downloads = context.select(downloadRecords).videos;
    final current =
        widget.isCurrent() && database.profileId == session.profileId;
    Server? resolvePrimary() => ActivityInstanceRoute.primaryFor(
        database, InstanceActivity.music, session.server);
    final musicPrimary = current ? resolvePrimary() : null;
    bool optionsCurrent() =>
        mounted &&
        identical(db, database) &&
        app.state == session &&
        database.profileId == session.profileId &&
        widget.isCurrent() &&
        resolvePrimary() == musicPrimary;
    if (!current) {
      _checked = null;
      _probe = null;
    } else if (_session != session ||
        _musicPrimary != musicPrimary ||
        !listEquals(_checked, entries) ||
        !sameDownloadRecords(_downloads, downloads)) {
      _session = session;
      _musicPrimary = musicPrimary;
      _checked = entries;
      _downloads = downloads;
      _probe = Future.microtask(() async {
        bool stillCurrent() => identical(_checked, entries) && optionsCurrent();
        if (!stillCurrent()) return (owner: null, offline: <String>{});
        final owner =
            await _queueAccount(player, entries, session, musicPrimary);
        if (!stillCurrent()) return (owner: null, offline: <String>{});
        final offline = await verifiedOfflineMusicQueueIds(
          database: database,
          session: session,
          entries: entries,
          sourceAccount: owner,
          isCurrent: stillCurrent,
        );
        return (owner: owner, offline: offline);
      });
    }
    return PlayerModalBackHandler(
      priority: 5,
      child: SimpleDialog(
        title: Text(labels.musicQueueOptions),
        children: [
          if (widget.showPrepare && entries.isNotEmpty)
            ValueListenableBuilder(
              valueListenable: player.musicQueuePreparationStatuses,
              builder: (context, statuses, _) => ListTile(
                key: const ValueKey('music-queue-prepare'),
                leading: const Icon(Icons.cloud_sync_outlined),
                title: Text(labels.musicQueuePrepare),
                enabled: current &&
                    player.settings.state.musicQueuePrefetchCount > 0 &&
                    !statuses.containsValue(MusicPreparationStatus.preparing),
                onTap: () {
                  if (widget.isCurrent()) player.prepareUpcomingMusic();
                  Navigator.pop(context);
                },
              ),
            ),
          FutureBuilder<({Server? owner, Set<String> offline})>(
            future: _probe,
            builder: (context, snapshot) {
              final result = snapshot.connectionState == ConnectionState.done
                  ? snapshot.data
                  : null;
              final ready = result?.offline;
              final source = result?.owner;
              final songs = <Video>[
                if (current &&
                    !widget.television &&
                    manager != null &&
                    source != null &&
                    cachedMusicOwner(source) != null &&
                    ready != null)
                  for (final row in entries.whereType<Video>())
                    if (!ready.contains(playbackQueueId(row)) &&
                        _canDownload(row, source))
                      row,
              ];
              return ListTile(
                key: const ValueKey('music-queue-download-upcoming'),
                leading: const Icon(Icons.download_outlined),
                title: Text(labels.musicQueueDownloadUpcoming),
                subtitle: !current
                    ? null
                    : Text(snapshot.hasError
                        ? labels.musicDownloadError
                        : ready == null
                            ? labels.musicDiscoveryOfflineChecking
                            : labels.musicQueueUpcomingOffline(
                                ready.length, entries.length)),
                enabled: songs.isNotEmpty,
                onTap: songs.isEmpty
                    ? null
                    : () {
                        if (optionsCurrent() &&
                            listEquals(entries, _upcoming(player))) {
                          final download = widget.download;
                          Navigator.pop(
                              context, () => download(entries, songs, source!));
                        }
                      },
              );
            },
          ),
          ListTile(
            key: const ValueKey('music-queue-saved-queues'),
            leading: const Icon(Icons.bookmarks_outlined),
            title: Text(labels.musicSavedQueues),
            enabled: current,
            onTap: current
                ? () => Navigator.pop(context, widget.savedQueues)
                : null,
          ),
          ListTile(
            key: const ValueKey('music-queue-share'),
            leading: const Icon(Icons.group_add_outlined),
            title: Text(labels.musicQueueShare),
            enabled: current && canShare,
            onTap: current && canShare
                ? () => Navigator.pop(context, widget.shareQueue)
                : null,
          ),
        ],
      ),
    );
  }
}
