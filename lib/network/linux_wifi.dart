import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:logging/logging.dart';

const _interface = 'org.freedesktop.NetworkManager';
const _primaryType = 'PrimaryConnectionType';
const _timeout = Duration(seconds: 3);

class LinuxNetworkManager {
  final _manager = DBusRemoteObject(DBusClient.system(),
      name: _interface,
      path: DBusObjectPath('/org/freedesktop/NetworkManager'));

  Future<bool> available() => _manager.client.nameHasOwner(_interface);

  Future<String> primaryType() async => (await _manager
          .getProperty(_interface, _primaryType, signature: DBusSignature('s')))
      .asString();

  Stream<void> get changes => _manager.propertiesChanged.where((event) =>
      event.propertiesInterface == _interface &&
      (event.changedProperties.containsKey(_primaryType) ||
          event.invalidatedProperties.contains(_primaryType)));

  Stream<bool> get owners => _manager.client.nameOwnerChanged
      .where((event) => event.name == _interface)
      .map((event) => event.newOwner != null);

  Future<void> close() => _manager.client.close();
}

/// Wi-Fi-only work requires positive evidence about the primary connection.
/// An absent NetworkManager service says nothing about general reachability.
class LinuxWifi {
  LinuxWifi({this.connect = LinuxNetworkManager.new});

  final LinuxNetworkManager Function() connect;
  final _log = Logger('LinuxWifi');
  late final _events =
      StreamController<bool>.broadcast(onListen: _start, onCancel: _stop);
  LinuxNetworkManager? _manager;
  StreamSubscription<void>? _changes;
  StreamSubscription<bool>? _owners;
  int _revision = 0;

  Stream<bool> get changes => _events.stream;

  Future<bool> read() async {
    final shared = _manager;
    LinuxNetworkManager? temporary;
    try {
      final manager = shared ?? (temporary = connect());
      if (!await manager.available().timeout(_timeout)) return false;
      return await _wifi(manager);
    } catch (error) {
      _unavailable(error);
      return false;
    } finally {
      if (temporary != null) await _close(temporary);
    }
  }

  Future<bool> _wifi(LinuxNetworkManager manager) async =>
      await manager.primaryType().timeout(_timeout) == '802-11-wireless';

  Future<void> _start() async {
    final revision = ++_revision;
    LinuxNetworkManager? manager;
    try {
      manager = connect();
      // Establish the bus first. Signal subscriptions start asynchronous
      // D-Bus match requests that require a working system bus.
      await manager.available().timeout(_timeout);
      if (revision != _revision) {
        await _close(manager);
        return;
      }
      _manager = manager;
      _owners = manager.owners.listen((owned) {
        if (owned) {
          _refresh();
        } else {
          _lost();
        }
      }, onError: _lost);
      _changes = manager.changes.listen((_) => _refresh(), onError: _lost);
      unawaited(_refresh());
    } catch (error) {
      if (revision == _revision) _lost(error);
      if (manager != null && _manager != manager) await _close(manager);
    }
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    final wifi = await read();
    if (revision == _revision) _events.add(wifi);
  }

  void _lost([Object? error]) {
    if (error != null) _unavailable(error);
    ++_revision;
    _events.add(false);
  }

  void _unavailable(Object error) {
    _log.fine('NetworkManager unavailable (${error.runtimeType}).');
  }

  Future<void> _close(LinuxNetworkManager manager) async {
    try {
      await manager.close().timeout(_timeout);
    } catch (error) {
      _unavailable(error);
    }
  }

  Future<void> _stop() async {
    ++_revision;
    final manager = _manager;
    final changes = _changes;
    final owners = _owners;
    _manager = null;
    _changes = null;
    _owners = null;
    await changes?.cancel();
    await owners?.cancel();
    if (manager != null) await _close(manager);
  }
}
