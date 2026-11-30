import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../network/media_companion.dart';
import '../../utils/interfaces/db.dart';
import '../models/db/server.dart';
import '../models/db/settings.dart';

String _settingName(String instance) =>
    'media-companion-downloads-${sha256.convert(utf8.encode(instance))}';

String _hostPrefix(Server current) =>
    '${_settingName(mediaCompanionInstanceAddress(current)!)}:origin:';

final _originChanges = ValueNotifier<int>(0);
Listenable get mediaCompanionDownloadOriginChanges => _originChanges;

Server? _currentAccount(IDbClient owner, Server server) {
  if (owner.profileId != server.profileId) return null;
  final instance = mediaCompanionInstanceAddress(server);
  final current = owner.getAccount(server.accountId);
  if (current == null ||
      instance == null ||
      current.profileId != owner.profileId ||
      mediaCompanionInstanceAddress(current) != instance) {
    return null;
  }
  return current;
}

bool _enabled(IDbClient owner, Server current) =>
    owner
        .getSettings(_settingName(mediaCompanionInstanceAddress(current)!))
        ?.value ==
    'true';

/// The saved switch can still be turned off after the last approved host is removed.
bool mediaCompanionDownloadsEnabled(IDbClient owner, Server server) {
  final current = _currentAccount(owner, server);
  return current != null && _enabled(owner, current);
}

bool allowsMediaCompanionDownloads(IDbClient owner, Server server) {
  final current = _currentAccount(owner, server);
  return current != null &&
      trustedMediaCompanionOrigins(current).isNotEmpty &&
      _enabled(owner, current);
}

String? _eligibleOrigin(Server current, Uri target) {
  if (target.scheme != 'https' ||
      target.host.isEmpty ||
      target.userInfo.isNotEmpty ||
      target.hasFragment ||
      target.origin == Uri.parse(current.url).origin ||
      isMediaCompanionAccountRoute(target)) {
    return null;
  }
  return parseMediaCompanionOrigin(target.origin);
}

/// Only the canonical origin is retained or displayed, even for signed URLs.
String? mediaCompanionDownloadConsentOrigin(
    IDbClient owner, Server server, Uri target) {
  final current = _currentAccount(owner, server);
  return current == null ? null : _eligibleOrigin(current, target);
}

/// Each exact host has its own local row so concurrent grants cannot overwrite
/// each other. These permissions do not enter backups or the playback grant list.
Future<void> rememberMediaCompanionDownloadOrigin(
    IDbClient owner, Server server, Uri target) async {
  final current = _currentAccount(owner, server);
  final origin = current == null ? null : _eligibleOrigin(current, target);
  if (current == null || origin == null) {
    throw StateError('The download host or instance changed.');
  }
  await owner
      .saveSetting(SettingsValue('${_hostPrefix(current)}$origin', 'true'));
  _originChanges.value++;
}

List<String> rememberedMediaCompanionDownloadOrigins(
    IDbClient owner, Server server) {
  final current = _currentAccount(owner, server);
  if (current == null) return [];
  final prefix = _hostPrefix(current);
  final origins = <String>[];
  for (final setting in owner.getAllSettings()) {
    if (!setting.name.startsWith(prefix) || setting.value != 'true') continue;
    final origin = setting.name.substring(prefix.length);
    if (parseMediaCompanionOrigin(origin) == origin) origins.add(origin);
  }
  return origins..sort();
}

Future<void> forgetMediaCompanionDownloadOrigin(
    IDbClient owner, Server server, String origin) async {
  final current = _currentAccount(owner, server);
  if (current == null || parseMediaCompanionOrigin(origin) != origin) {
    throw StateError('The download host or instance changed.');
  }
  await owner.deleteSetting('${_hostPrefix(current)}$origin');
  _originChanges.value++;
}

bool allowsMediaCompanionDownloadUrl(
    IDbClient owner, Server server, Uri target) {
  final current = _currentAccount(owner, server);
  if (current == null) return false;
  final origin = _eligibleOrigin(current, target);
  if (origin == null) return false;
  return owner.getSettings('${_hostPrefix(current)}$origin')?.value == 'true' ||
      (allowsMediaCompanion(current, target) && _enabled(owner, current));
}

Stream<bool> watchMediaCompanionDownloads(IDbClient owner, Server server) {
  final instance = mediaCompanionInstanceAddress(server);
  if (instance == null || owner.profileId != server.profileId) {
    return Stream.value(false);
  }
  return owner
      .watchSetting(_settingName(instance))
      .map((value) => value?.value == 'true');
}

Future<void> setMediaCompanionDownloads(IDbClient owner, Server server,
    {required bool enabled}) async {
  final current = _currentAccount(owner, server);
  if (current == null ||
      (enabled && trustedMediaCompanionOrigins(current).isEmpty)) {
    throw StateError('The approved media hosts changed.');
  }
  final key = _settingName(mediaCompanionInstanceAddress(current)!);
  if (enabled) {
    await owner.saveSetting(SettingsValue(key, 'true'));
  } else {
    await owner.deleteSetting(key);
  }
}
