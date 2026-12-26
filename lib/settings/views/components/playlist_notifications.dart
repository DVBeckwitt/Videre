import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/channel_notifications.dart';
import 'package:clipious/utils.dart';

import 'channel_notifications.dart' show notificationListRows;

class PlaylistNotificationList extends StatelessWidget {
  const PlaylistNotificationList({super.key});

  void deleteNotification(BuildContext context, PlaylistNotification notif) {
    var cubit = context.read<PlaylistNotificationListCubit>();
    var locals = AppLocalizations.of(context)!;
    okCancelDialog(
        context,
        locals.deletePlaylistNotificationTitle,
        locals.deletePlaylistNotificationContent,
        () => cubit.deleteNotification(notif));
  }

  Future<void> openPlaylist(BuildContext context, String playlistId) async {
    final playlist = await service.getPublicPlaylists(playlistId);
    if (context.mounted) {
      AutoRouter.of(context)
          .push(PlaylistViewRoute(playlist: playlist, canDeleteVideos: false));
    }
  }

  @override
  Widget build(BuildContext context) => BlocProvider(
        create: (_) => PlaylistNotificationListCubit([]),
        child: BlocBuilder<PlaylistNotificationListCubit,
            List<PlaylistNotification>>(
          builder: (context, playlists) => notificationListRows(
            context,
            playlists,
            id: (item) => item.playlistId,
            title: (item) => item.playlistName,
            open: (item) => openPlaylist(context, item.playlistId),
            remove: (item) => deleteNotification(context, item),
          ),
        ),
      );
}
