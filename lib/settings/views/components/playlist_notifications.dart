import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/states/channel_notifications.dart';
import 'package:clipious/utils.dart';

import 'channel_notifications.dart' show notificationListRows;

class PlaylistNotificationList extends StatefulWidget {
  const PlaylistNotificationList({super.key});

  @override
  State<PlaylistNotificationList> createState() =>
      _PlaylistNotificationListState();
}

class _PlaylistNotificationListState extends State<PlaylistNotificationList> {
  (String, int)? _opening;
  int _generation = 0;

  void deleteNotification(BuildContext context, PlaylistNotification notif) {
    _generation++;
    _opening = null;
    var cubit = context.read<PlaylistNotificationListCubit>();
    var locals = AppLocalizations.of(context)!;
    okCancelDialog(
        context,
        locals.deletePlaylistNotificationTitle,
        locals.deletePlaylistNotificationContent,
        () => cubit.deleteNotification(notif));
  }

  Future<void> openPlaylist(
      BuildContext context, PlaylistNotification item) async {
    final app = context.read<AppCubit>();
    final selected = app.state.server;
    if (selected == null ||
        !app.isCurrentSelection(selected.profileId,
            accountId: selected.accountId)) {
      return;
    }
    final database = db;
    final account = database.getAccount(selected.accountId);
    if (account == null || account.url != selected.url) return;
    final key = (item.playlistId, app.state.sessionRevision);
    if (_opening == key) return;
    _opening = key;
    final generation = ++_generation;
    final route = ModalRoute.of(context);
    final tabs = DefaultTabController.maybeOf(context);
    final tab = tabs?.index;
    final router = AutoRouter.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final locals = AppLocalizations.of(context)!;
    bool current() =>
        context.mounted &&
        generation == _generation &&
        route?.isCurrent != false &&
        tabs?.index == tab &&
        app.state.sessionRevision == key.$2 &&
        identical(database, db) &&
        app.isCurrentSelection(account.profileId,
            accountId: account.accountId) &&
        database.getAccount(account.accountId) == account;
    try {
      final playlist = await service.getPublicPlaylists(item.playlistId,
          serverOverride: account);
      if (current()) {
        await router.push(
            PlaylistViewRoute(playlist: playlist, canDeleteVideos: false));
      }
    } catch (_) {
      if (!current()) return;
      messenger.showSnackBar(SnackBar(
        content: Text(locals.publicFeedUnavailable(item.playlistName),
            maxLines: 3, overflow: TextOverflow.ellipsis),
      ));
    } finally {
      if (generation == _generation) _opening = null;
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
            open: (item) => openPlaylist(context, item),
            remove: (item) => deleteNotification(context, item),
          ),
        ),
      );
}
