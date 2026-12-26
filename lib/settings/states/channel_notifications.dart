import 'package:bloc/bloc.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';

abstract class NotificationListCubit<T> extends Cubit<List<T>> {
  final Future<List<T>> Function() _read;
  final Future<void> Function(T) _delete;
  int _revision = 0;

  NotificationListCubit(super.initialState, this._read, this._delete) {
    getNotifications();
  }

  Future<void> getNotifications() async {
    if (isClosed) return;
    final revision = ++_revision;
    final items = await _read();
    if (!isClosed && revision == _revision) emit(items);
  }

  Future<void> deleteNotification(T item) async {
    if (isClosed) return;
    await _delete(item);
    await getNotifications();
  }
}

class ChannelNotificationListCubit
    extends NotificationListCubit<ChannelNotification> {
  ChannelNotificationListCubit(List<ChannelNotification> initialState)
      : super(initialState, fileDb.getAllChannelNotifications,
            fileDb.deleteChannelNotification);
}

class PlaylistNotificationListCubit
    extends NotificationListCubit<PlaylistNotification> {
  PlaylistNotificationListCubit(List<PlaylistNotification> initialState)
      : super(initialState, fileDb.getAllPlaylistNotifications,
            fileDb.deletePlaylistNotification);
}
