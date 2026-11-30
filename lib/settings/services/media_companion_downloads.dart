import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../network/media_companion.dart';
import '../../utils/interfaces/db.dart';
import '../models/db/server.dart';
import '../models/db/settings.dart';

String _settingName(String instance) =>
    'media-companion-downloads-${sha256.convert(utf8.encode(instance))}';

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

/// Re-read the saved host list and the separate download permission for each request.
bool allowsMediaCompanionDownloadUrl(
    IDbClient owner, Server server, Uri target) {
  final current = _currentAccount(owner, server);
  return current != null &&
      !target.hasFragment &&
      !isMediaCompanionAccountRoute(target) &&
      allowsMediaCompanion(current, target) &&
      _enabled(owner, current);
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
