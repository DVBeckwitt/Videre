import 'package:bloc/bloc.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:logging/logging.dart';

import '../../settings/models/db/server.dart';
import '../../settings/states/settings.dart';
import '../views/components/bell_icon.dart';

enum TurnOnStatus {
  ok,
  needToEnableBackGroundServices,
  failed,
}

class BellIconCubit extends Cubit<bool> {
  static final _log = Logger('NotificationBell');
  final SettingsCubit settings;
  final String itemId;
  final BellIconType type;
  late final Future<void> _initialization;
  bool _toggling = false;

  BellIconCubit(super.initialState, this.settings, this.itemId, this.type) {
    _initialization = _load();
  }

  ({Server server, bool Function() isCurrent})? _captureSession() {
    final app = settings.appCubit;
    final server = app.state.server;
    if (server == null) return null;
    final source = db;
    final revision = app.state.sessionRevision;
    bool isCurrent() =>
        !isClosed &&
        !settings.isClosed &&
        !app.isClosed &&
        identical(source, db) &&
        source.profileId == server.profileId &&
        app.state.sessionRevision == revision &&
        identical(app.state.server, server) &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired;
    return isCurrent() ? (server: server, isCurrent: isCurrent) : null;
  }

  Future<void> _load() async {
    final scope = _captureSession();
    if (scope == null || !settings.state.backgroundNotifications) return;
    final files = fileDb.forAccount(scope.server);
    try {
      final enabled = switch (type) {
        BellIconType.channel =>
          await files.getChannelNotification(itemId) != null,
        BellIconType.playlist =>
          await files.getPlaylistNotification(itemId) != null,
      };
      if (scope.isCurrent()) emit(enabled);
    } catch (error) {
      _log.warning('Could not load notification bell (${error.runtimeType})');
    }
  }

  Future<TurnOnStatus> toggle() async {
    final scope = _captureSession();
    if (scope == null || _toggling) return TurnOnStatus.ok;
    if (!settings.state.backgroundNotifications) {
      return TurnOnStatus.needToEnableBackGroundServices;
    }
    _toggling = true;
    final files = fileDb.forAccount(scope.server);
    bool isCurrent() =>
        scope.isCurrent() && settings.state.backgroundNotifications;
    try {
      await _initialization;
      if (!isCurrent()) return TurnOnStatus.ok;
      final enable = !state;
      switch (type) {
        case BellIconType.channel:
          if (enable) {
            final channel = await service.getChannel(itemId,
                saveLastSeen: false, serverOverride: scope.server);
            if (!isCurrent()) return TurnOnStatus.ok;
            await files.upsertChannelNotification(ChannelNotification(
                itemId,
                channel.author,
                channel.latestVideos?.firstOrNull?.videoId ?? '',
                DateTime.now().millisecondsSinceEpoch));
          } else {
            final notification = await files.getChannelNotification(itemId);
            if (notification != null && isCurrent()) {
              await files.deleteChannelNotification(notification);
            }
          }
        case BellIconType.playlist:
          if (enable) {
            final playlist = await service.getPublicPlaylists(itemId,
                saveLastSeen: false, serverOverride: scope.server);
            if (!isCurrent()) return TurnOnStatus.ok;
            await files.upsertPlaylistNotification(PlaylistNotification(
                itemId,
                playlist.videoCount,
                DateTime.now().millisecondsSinceEpoch,
                playlist.title));
          } else {
            final notification = await files.getPlaylistNotification(itemId);
            if (notification != null && isCurrent()) {
              await files.deletePlaylistNotification(notification);
            }
          }
      }
      if (isCurrent()) emit(enable);
      return TurnOnStatus.ok;
    } catch (error) {
      _log.warning('Could not update notification bell (${error.runtimeType})');
      return isCurrent() ? TurnOnStatus.failed : TurnOnStatus.ok;
    } finally {
      _toggling = false;
    }
  }
}
