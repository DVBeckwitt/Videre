import 'dart:async';
import 'dart:convert';

import 'package:dbus/dbus.dart';
import 'package:logging/logging.dart';

typedef _Posted = ({
  int remoteId,
  String? action,
  Future<void> Function()? activate,
  void Function()? dismiss,
});

const _interface = 'org.freedesktop.Notifications';

class LinuxNotificationServer extends DBusRemoteObject {
  LinuxNotificationServer()
      : super(DBusClient.session(),
            name: _interface,
            path: DBusObjectPath('/org/freedesktop/Notifications'));

  Stream<DBusSignal> signals(String name, String signature) =>
      DBusRemoteObjectSignalStream(
          object: this,
          interface: _interface,
          name: name,
          signature: DBusSignature(signature));

  Stream<DBusNameOwnerChangedEvent> get owners => client.nameOwnerChanged;
}

/// Only the text and action label leave the app. Account IDs, playback
/// tickets and retry targets stay in the callbacks for this session.
class LinuxNotifications {
  LinuxNotifications(
      {LinuxNotificationServer Function()? connect, this.present})
      : _connect = connect ?? LinuxNotificationServer.new;

  static const _desktopId = 'com.github.dvbeckwitt.videre';
  static const _replyTimeout = Duration(seconds: 5);
  final _log = Logger('LinuxNotifications');
  final LinuxNotificationServer Function() _connect;
  final Future<void> Function()? present;
  final _posted = <int, _Posted>{};
  DBusRemoteObject? _server;
  Future<bool>? _initializing;
  bool _markup = false;
  int _session = 0;

  Future<bool> initialize() {
    if (_server != null) return Future.value(true);
    return _initializing ??=
        _initialize().whenComplete(() => _initializing = null);
  }

  Future<bool> _initialize() async {
    LinuxNotificationServer? server;
    try {
      server = _connect();
      final reply = await server
          .callMethod(_interface, 'GetCapabilities', [],
              replySignature: DBusSignature('as'))
          .timeout(_replyTimeout);
      _markup =
          reply.returnValues.single.asStringArray().contains('body-markup');
      server.owners.listen((change) {
        if (change.name == _interface) _posted.clear();
      }, onError: _error);
      server.signals('ActionInvoked', 'us').listen(_activate, onError: _error);
      server
          .signals('NotificationClosed', 'uu')
          .listen(_closed, onError: _error);
      _server = server;
      return true;
    } catch (error) {
      _error(error);
      await server?.client.close();
      return false;
    }
  }

  void _error(Object error) {
    _log.warning('Desktop notification unavailable (${error.runtimeType}).');
  }

  MapEntry<int, _Posted>? _lookup(DBusSignal signal) {
    final id = signal.values.first.asUint32();
    return _posted.entries.where((e) => e.value.remoteId == id).firstOrNull;
  }

  Future<void> _activate(DBusSignal signal) async {
    final entry = _lookup(signal);
    if (entry == null || signal.values.last.asString() != entry.value.action) {
      return;
    }
    _posted.remove(entry.key);
    try {
      await present?.call();
    } catch (error) {
      _error(error);
    }
    try {
      await entry.value.activate?.call();
    } catch (error) {
      _error(error);
    }
  }

  void _closed(DBusSignal signal) {
    final entry = _lookup(signal);
    if (entry == null) return;
    _posted.remove(entry.key);
    entry.value.dismiss?.call();
  }

  Future<bool> show({
    required int id,
    required String title,
    required String body,
    bool silent = false,
    int? progress,
    String action = 'default',
    String label = '',
    Future<void> Function()? activate,
    void Function()? dismiss,
  }) async {
    final session = _session;
    if (!await initialize() || session != _session) return false;
    final server = _server!;
    final previous = _posted[id];
    try {
      final reply = await server
          .callMethod(
              _interface,
              'Notify',
              [
                const DBusString('Videre'),
                DBusUint32(previous?.remoteId ?? 0),
                const DBusString(_desktopId),
                DBusString(title.replaceAll('\u0000', '')),
                DBusString((_markup ? const HtmlEscape().convert(body) : body)
                    .replaceAll('\u0000', '')),
                DBusArray.string([
                  if (activate != null) ...[action, label]
                ]),
                DBusDict.stringVariant({
                  'desktop-entry': const DBusString(_desktopId),
                  if (silent) 'suppress-sound': const DBusBoolean(true),
                  if (progress != null)
                    'value': DBusInt32(progress.clamp(0, 100)),
                }),
                const DBusInt32(-1),
              ],
              replySignature: DBusSignature('u'))
          .timeout(_replyTimeout);
      final remoteId = reply.returnValues.single.asUint32();
      if (session != _session) {
        await _close(remoteId);
        return false;
      }
      _posted[id] = (
        remoteId: remoteId,
        action: activate == null ? null : action,
        activate: activate,
        dismiss: dismiss,
      );
      return true;
    } catch (error) {
      _error(error);
      return false;
    }
  }

  Future<void> cancel(int id) async {
    final posted = _posted.remove(id);
    if (posted != null) await _close(posted.remoteId);
  }

  Future<void> clear({int? fromId}) async {
    if (fromId == null) _session++;
    final ids = _posted.keys.where((id) => fromId == null || id >= fromId);
    await Future.wait(ids.toList().map(cancel));
  }

  Future<void> _close(int remoteId) async {
    try {
      await _server?.callMethod(
          _interface, 'CloseNotification', [DBusUint32(remoteId)],
          noReplyExpected: true);
    } catch (error) {
      _error(error);
    }
  }
}
