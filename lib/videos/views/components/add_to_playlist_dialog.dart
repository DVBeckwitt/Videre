import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/route_visibility.dart';
import 'package:clipious/utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:logging/logging.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show db;
import '../../../player/states/player.dart';
import '../../../player/views/components/player_modal_back_handler.dart';
import '../../../playlists/models/playlist.dart';
import '../../../playlists/views/components/add_to_playlist_list.dart';
import '../../states/add_to_playlist.dart';

final log = Logger('AddToPlaylistView');

class AddToPlaylistDialog extends StatefulWidget {
  final String videoId;
  final List<Playlist> playlists;
  final Function(String selectedPlaylistId) onAdd;
  final bool inPlayer;
  final bool Function()? isCurrent;
  final Future<void> Function()? retry;

  const AddToPlaylistDialog(
      {super.key,
      required this.videoId,
      required this.playlists,
      required this.onAdd,
      this.inPlayer = false,
      this.retry,
      this.isCurrent});

  static bool Function() _requestCurrent(
      BuildContext context, AddToPlaylistCubit cubit, bool inPlayer) {
    final originalOwner = cubit.listOwnerCurrent;
    final database = db;
    final profile = database.profileId;
    final app = context.read<AppCubit?>();
    final session = app?.state;
    final player = inPlayer ? context.read<PlayerCubit>() : null;
    final occurrence = player?.playbackOccurrenceRevision;
    final queueId = player?.state.currentQueueId;

    return () =>
        context.mounted &&
        !cubit.isClosed &&
        identical(db, database) &&
        database.profileId == profile &&
        originalOwner?.call() != false &&
        (app == null ||
            (!app.isClosed &&
                !app.state.globalLoading &&
                !app.state.sessionRecoveryRequired &&
                app.state.profileId == session?.profileId &&
                app.state.sessionRevision == session?.sessionRevision &&
                app.state.server == session?.server)) &&
        (player == null ||
            (!player.isClosed &&
                player.playbackOccurrenceRevision == occurrence &&
                player.state.currentQueueId == queueId &&
                player.state.currentlyPlaying?.videoId == cubit.state.videoId));
  }

  static Future<void> toggleLike(BuildContext context, AddToPlaylistCubit cubit,
      {required bool inPlayer}) async {
    if (!context.mounted || cubit.isClosed) return;
    final current = _requestCurrent(context, cubit, inPlayer);
    if (!current()) return;
    final route = ModalRoute.of(context);
    try {
      await cubit.toggleLike();
    } catch (_) {
      if (!context.mounted ||
          !current() ||
          (route != null && !isRouteVisible(route))) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(AppLocalizations.of(context)!.playlistExportSaveFailed)));
    }
  }

  static Future<bool?> showForVideo(
      BuildContext context, AddToPlaylistCubit cubit,
      {required bool inPlayer, bool Function()? isCurrent}) {
    final current = _requestCurrent(context, cubit, inPlayer);
    if (!current()) return Future.value();
    return showAddToPlaylistDialog(context,
        videoId: cubit.state.videoId,
        playlists: cubit.state.playlists,
        onAdd: cubit.saveVideoToPlaylist,
        inPlayer: inPlayer,
        cubit: cubit,
        isCurrent: () => current() && isCurrent?.call() != false);
  }

  static Future<bool?> showAddToPlaylistDialog(BuildContext context,
      {required String videoId,
      required List<Playlist> playlists,
      required Function(String selectedPlaylistId) onAdd,
      bool inPlayer = false,
      AddToPlaylistCubit? cubit,
      bool Function()? isCurrent}) {
    return showSafeModalBottomSheet<bool>(
        showDragHandle: true,
        isScrollControlled: true,
        context: context,
        builder: (BuildContext context) {
          Widget sheet(List<Playlist> choices,
                  {Future<void> Function()? retry}) =>
              AddToPlaylistDialog(
                videoId: videoId,
                playlists: choices,
                retry: retry,
                onAdd: onAdd,
                inPlayer: inPlayer,
                isCurrent: isCurrent,
              );
          final content = cubit == null
              ? sheet(playlists)
              : BlocBuilder<AddToPlaylistCubit, AddToPlaylistController>(
                  bloc: cubit,
                  builder: (context, state) => sheet(state.playlists,
                      retry: cubit.accountListUnavailable && !state.loading
                          ? cubit.onReady
                          : null),
                );
          return inPlayer ? PlayerModalBackHandler(child: content) : content;
        });
  }

  @override
  State<AddToPlaylistDialog> createState() => _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends State<AddToPlaylistDialog> {
  bool saving = false;
  final _added = <String>{};

  bool _canSave(BuildContext context) {
    if (!context.mounted) return false;
    final route = ModalRoute.of(context);
    if (route == null || !isRouteVisible(route)) return false;
    if (widget.isCurrent?.call() != false) return true;
    Navigator.of(context).pop();
    return false;
  }

  Future<void> addToPlaylist(BuildContext context, String playlistId) async {
    if (saving || _added.contains(playlistId) || !_canSave(context)) return;
    setState(() => saving = true);
    var locals = AppLocalizations.of(context)!;
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final route = ModalRoute.of(context);
    try {
      await widget.onAdd(playlistId);
      if (!context.mounted) return;
      if (route == null || !route.isCurrent) {
        // Another route owns this navigator. Keep the picker in its stack
        // and remember the successful write if the user returns.
        _added.add(playlistId);
        return;
      }
      if (!isRouteVisible(route) || widget.isCurrent?.call() == false) {
        // Dismiss only the top sheet in this navigator, without a success
        // signal that could close a newer dialog in an enclosing navigator.
        Navigator.pop(context);
        return;
      }
      scaffoldMessenger.showSnackBar(SnackBar(
        content: Text(locals.videoAddedToPlaylist),
        duration: const Duration(seconds: 3),
      ));

      Navigator.pop(context, true);
    } catch (err) {
      if (!context.mounted || !_canSave(context)) return;
      scaffoldMessenger.showSnackBar(SnackBar(
        content: Text(locals.errorAddingVideoToPlaylist),
        duration: const Duration(seconds: 3),
      ));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void newPlaylistAndAdd(BuildContext context) {
    if (saving || !_canSave(context)) return;
    showDialog<String>(
        animationStyle: AppMotion.dialogStyle(context),
        context: context,
        useRootNavigator: false,
        builder: (BuildContext ctx) {
          final dialog = Dialog(
            child: AddPlayListForm(
                isCurrent: widget.isCurrent,
                afterAdd: (playlistId) => addToPlaylist(context, playlistId)),
          );
          return widget.inPlayer
              ? PlayerModalBackHandler(child: dialog)
              : dialog;
        });
  }

  @override
  Widget build(BuildContext context) {
    var locals = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.all(8.0),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(locals.selectPlaylist),
        if (widget.retry != null)
          TextButton.icon(
            onPressed: saving
                ? null
                : () {
                    if (_canSave(context)) widget.retry!();
                  },
            icon: const Icon(Icons.refresh),
            label: Text(locals.retry),
          ),
        Expanded(
          child: ListView(
            children: widget.playlists.map((p) {
              final inPlaylist = _added.contains(p.playlistId) ||
                  p.videos.any((element) => element.videoId == widget.videoId);
              return FilledButton.tonal(
                  onPressed: inPlaylist || saving || p.isEditLocked
                      ? null
                      : () => addToPlaylist(context, p.playlistId),
                  child: Row(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(8.0),
                        child: SizedBox(
                            width: 20,
                            child: inPlaylist
                                ? const Icon(
                                    Icons.check,
                                    size: 15,
                                  )
                                : const SizedBox.shrink()),
                      ),
                      Expanded(
                          child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.playlistId == localWatchLaterId
                              ? locals.watchLater
                              : p.title),
                          Text(
                              p.isEditLocked
                                  ? locals.musicPlaylistLocked
                                  : p.isLocal
                                      ? locals.onDevice
                                      : locals.onServer,
                              style: Theme.of(context).textTheme.labelSmall),
                        ],
                      )),
                    ],
                  ));
            }).toList(),
          ),
        ),
        FilledButton.tonal(
          onPressed: saving ? null : () => newPlaylistAndAdd(context),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [const Icon(Icons.add), Text(locals.createNewPlaylist)],
          ),
        )
      ]),
    );
  }
}
