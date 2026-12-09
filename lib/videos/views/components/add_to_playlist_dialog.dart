import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils.dart';
import 'package:flutter/material.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:logging/logging.dart';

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

  const AddToPlaylistDialog(
      {super.key,
      required this.videoId,
      required this.playlists,
      required this.onAdd,
      this.inPlayer = false,
      this.isCurrent});

  static Future<bool?> showForVideo(
      BuildContext context, AddToPlaylistCubit cubit,
      {required bool inPlayer, bool Function()? isCurrent}) {
    return showAddToPlaylistDialog(context,
        videoId: cubit.state.videoId,
        playlists: cubit.state.playlists,
        onAdd: cubit.saveVideoToPlaylist,
        inPlayer: inPlayer,
        isCurrent: isCurrent);
  }

  static Future<bool?> showAddToPlaylistDialog(BuildContext context,
      {required String videoId,
      required List<Playlist> playlists,
      required Function(String selectedPlaylistId) onAdd,
      bool inPlayer = false,
      bool Function()? isCurrent}) {
    return showSafeModalBottomSheet<bool>(
        showDragHandle: true,
        isScrollControlled: true,
        context: context,
        builder: (BuildContext context) {
          final sheet = AddToPlaylistDialog(
            videoId: videoId,
            playlists: playlists,
            onAdd: onAdd,
            inPlayer: inPlayer,
            isCurrent: isCurrent,
          );
          return inPlayer ? PlayerModalBackHandler(child: sheet) : sheet;
        });
  }

  @override
  State<AddToPlaylistDialog> createState() => _AddToPlaylistDialogState();
}

class _AddToPlaylistDialogState extends State<AddToPlaylistDialog> {
  bool saving = false;

  bool _canSave(BuildContext context) {
    if (!context.mounted) return false;
    if (widget.isCurrent?.call() != false) return true;
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
    return false;
  }

  Future<void> addToPlaylist(BuildContext context, String playlistId) async {
    if (saving || !_canSave(context)) return;
    setState(() => saving = true);
    var locals = AppLocalizations.of(context)!;
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    final route = ModalRoute.of(context);
    try {
      await widget.onAdd(playlistId);
      if (!context.mounted || !_canSave(context)) return;
      scaffoldMessenger.showSnackBar(SnackBar(
        content: Text(locals.videoAddedToPlaylist),
        duration: const Duration(seconds: 3),
      ));

      if (route?.isCurrent == true) {
        Navigator.pop(context, true);
      }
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
        Expanded(
          child: ListView(
            children: widget.playlists.map((p) {
              bool inPlaylist =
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
