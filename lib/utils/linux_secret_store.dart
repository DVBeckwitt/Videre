import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';

import 'app_storage.dart';

enum LinuxSecretStore {
  playbackSync('playback-sync'),
  gateway('gateway');

  const LinuxSecretStore(this._purpose);

  final String _purpose;
  static final _profileId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

  PlatformException get _unavailable => PlatformException(
      code: 'KEYRING_UNAVAILABLE', message: 'Secure storage is unavailable.');

  Future<T> _withKey<T>(
      String profile,
      String scope,
      Future<T> Function(FlutterSecureStoragePlatform, String)
          operation) async {
    if (!usesLinuxStorage ||
        _profileId.stringMatch(profile) != profile ||
        scope.isEmpty) {
      throw _unavailable;
    }
    final identity = jsonEncode(['videre-v1', _purpose, profile, scope]);
    final key = sha256.convert(utf8.encode(identity)).toString();
    try {
      return await operation(FlutterSecureStoragePlatform.instance, key);
    } on Exception {
      // Only a successful lookup may report a missing pairing.
      throw _unavailable;
    }
  }

  Future<String?> read(String profile, String scope) => _withKey(
      profile, scope, (store, key) => store.read(key: key, options: const {}));

  Future<void> write(String profile, String scope, String value) async {
    if (value.isEmpty ||
        value.contains('\u0000') ||
        this == playbackSync && value.length > 16000) {
      throw _unavailable;
    }
    await _withKey(profile, scope,
        (store, key) => store.write(key: key, value: value, options: const {}));
  }

  Future<void> remove(String profile, String scope) => _withKey(profile, scope,
      (store, key) => store.delete(key: key, options: const {}));
}
