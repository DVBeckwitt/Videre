import 'dart:async';

import 'package:clipious/network/connectivity.dart';
import 'package:clipious/network/linux_wifi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeLinuxNetworkManager implements LinuxNetworkManager {
  FakeLinuxNetworkManager() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    debugLinuxWifi = LinuxWifi(connect: () => this);
    addTearDown(() async {
      debugLinuxWifi = null;
      debugDefaultTargetPlatformOverride = null;
      await _owners.close();
      await _changes.close();
    });
  }

  final _owners = StreamController<bool>.broadcast();
  final _changes = StreamController<void>.broadcast();
  var _running = true;
  var type = '802-3-ethernet';
  Future<String> Function()? readType;

  void setType(String next) {
    type = next;
    _changes.add(null);
  }

  void setRunning(bool running) {
    _running = running;
    _owners.add(running);
  }

  bool get monitoring => _changes.hasListener && _owners.hasListener;

  @override
  Future<bool> available() async => _running;

  @override
  Future<String> primaryType() async => await readType?.call() ?? type;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Stream<bool> get owners => _owners.stream;

  @override
  Future<void> close() async {}
}
