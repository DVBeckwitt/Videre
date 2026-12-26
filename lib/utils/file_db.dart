import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/search/models/db/search_history_item.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/videos/models/db/dearrow_cache.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:json_annotation/json_annotation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../notifications/models/db/channel_notifications.dart';
import '../notifications/models/db/playlist_notifications.dart';
import '../notifications/models/db/subscription_notifications.dart';
import '../settings/models/db/server.dart';
import '../settings/models/errors/no_server_selected.dart';
import 'file_db_lock.dart';
import 'interfaces/db.dart';

part 'file_db.g.dart';

const _subNotifsFile = 'subscription_notifications.json',
    _channelNotifFile = 'channel_notifications.json',
    _playlistNotifsFile = "playlist_notifications.json",
    _genericSettings = "generic_settings.json",
    _profileSettings = 'profile_settings.json',
    _notificationCursors = 'notification_cursors.json',
    _fileDbFolder = 'fileDb';
const _fileNotFoundErrorCode = 2;
const _profileFiles = [
  _channelNotifFile,
  _playlistNotifsFile,
  _subNotifsFile,
  _profileSettings,
  _notificationCursors,
];
const _profileDeleted = 'profile_deleted.marker';

final _log = Logger('FileDb');

/// File mirror shared by the app and its background notification worker.
class FileDB extends IDbClient {
  // Keep foreground ordering in addition to the OS locks shared by engines.
  static final _pendingUpdates = <String, Future<void>>{};
  static final _heldLocks = Object();
  static final _startupTimer = Object();

  final String? _fixedProfileId;
  final Server? _fixedAccount;
  String _lastProfileId = 'default';

  FileDB()
      : _fixedProfileId = null,
        _fixedAccount = null;

  FileDB._forProfile(String id, {Server? account})
      : _fixedProfileId = id,
        _fixedAccount = account {
    if (id.isEmpty || id.length > 128) {
      throw ArgumentError.value(id, 'id', 'Invalid profile ID');
    }
  }

  @override
  String get profileId => _fixedProfileId ?? _lastProfileId;

  @override
  FileDB forProfile(String id) => FileDB._forProfile(id);

  /// Freeze both ownership and credentials for a background operation.
  FileDB forAccount(Server server) => FileDB._forProfile(server.profileId,
      account: server.copyWith(mediaCompanionOrigins: const []));

  String _profilePath(String name, String id) => id == 'default'
      ? name
      : '${base64Url.encode(utf8.encode(id)).replaceAll('=', '')}.$name';

  Future<String> _selectedProfileId() async {
    if (_fixedProfileId != null) {
      await _ensureProfileAvailable(_fixedProfileId);
      return _fixedProfileId;
    }
    final settings =
        await _readGenericSettings(await _openAppFile(_genericSettings));
    await _ensureProfileAvailable(settings.profileId);
    _lastProfileId = settings.profileId;
    return settings.profileId;
  }

  Future<bool> _profileRetired(String id, [Directory? folder]) async {
    final marker =
        await _openAppFile(_profilePath(_profileDeleted, id), folder);
    return await FileSystemEntity.type(marker.path, followLinks: false) !=
        FileSystemEntityType.notFound;
  }

  Future<void> _ensureProfileAvailable(String id, [Directory? folder]) async {
    if (await _profileRetired(id, folder)) {
      throw StateError('This profile has been deleted');
    }
  }

  Future<T> _withStorageLock<T>(File file, Future<T> Function() action) async {
    final held = Zone.current[_heldLocks] as Set<String>? ?? const <String>{};
    final key = file.absolute.path;
    if (held.contains(key)) return action();
    final startup = Zone.current[_startupTimer] as Stopwatch?;
    return withFileDbLock(
        file,
        () => runZoned(action, zoneValues: {
              _heldLocks: {...held, key}
            }),
        wait: startup == null
            ? null
            : const Duration(seconds: 3) - startup.elapsed);
  }

  Future<T> _withProfileLock<T>(String id, Future<T> Function() action,
      {bool allowDeleted = false}) async {
    final lock = await _openAppFile(_profilePath('profile.lock', id));
    return _withStorageLock(lock, () async {
      if (!allowDeleted) await _ensureProfileAvailable(id, lock.parent);
      return action();
    });
  }

  String? _fileProfile(File file) {
    final name = p.basename(file.path);
    for (final owned in _profileFiles) {
      if (name == owned) return 'default';
      if (name.endsWith('.$owned')) {
        final encoded = name.substring(0, name.length - owned.length - 1);
        return utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
      }
    }
    return null;
  }

  /// Retire an inactive mirror before removing its exact owned files. The
  /// marker is permanent, including after a partial cleanup failure, so an
  /// already running background isolate cannot recreate this person's data.
  @override
  Future<void> deleteProfile(String id) async {
    if (_fixedProfileId != null) {
      throw StateError('Only the root file database can delete profiles');
    }
    if (id.isEmpty || id.length > 128) {
      throw ArgumentError.value(id, 'id', 'Invalid profile ID');
    }
    // Selection always acquires the generic lock before any profile lock.
    await _updateFile(_genericSettings, (file) async {
      if ((await _readGenericSettings(file)).profileId == id) {
        throw StateError('Switch profiles before deleting the active profile');
      }
      await _withProfileLock(id, () async {
        final marker = await _openAppFile(_profilePath(_profileDeleted, id));
        await marker.writeAsString('', flush: true);
        for (final name in _profileFiles) {
          final owned = await _openAppFile(_profilePath(name, id));
          try {
            await owned.delete();
          } on FileSystemException catch (error) {
            if (error.osError?.errorCode != _fileNotFoundErrorCode) rethrow;
          }
        }
      }, allowDeleted: true);
    });
  }

  Future<void> _updateProfileFile(
      String path, Future<void> Function(File) update) async {
    final id = await _selectedProfileId();
    await _updateFile(_profilePath(path, id), update);
  }

  @override
  Future<void> useProfile(String id) {
    if (id.isEmpty || id.length > 128) {
      throw ArgumentError.value(id, 'id', 'Invalid profile ID');
    }
    if (_fixedProfileId != null) {
      if (_fixedProfileId != id) {
        throw StateError('A fixed profile view cannot switch profiles');
      }
      return _ensureProfileAvailable(id);
    }
    return _updateFile(_genericSettings, (file) async {
      final current = await _readGenericSettings(file);
      await _writeMapToFile(
          await _openAppFile(_profilePath(_profileSettings, current.profileId)),
          current.toJson());
      final selected =
          current.profileId == id ? current : await _readProfileSettings(id);
      await _writeMapToFile(file, selected.toJson());
      _lastProfileId = id;
    });
  }

  Future<FileDbGenericSettings> _readProfileSettings(String id,
      [Directory? folder]) async {
    final file = await _openAppFile(_profilePath(_profileSettings, id), folder);
    final settings = _decodeOwnedSettings(await _readFileAsMap(file));
    if (settings == null || settings.profileId != id) {
      return FileDbGenericSettings()..profileId = id;
    }
    return settings;
  }

  Future<void> setSubscriptionNotifications(bool b) => _updateGenericSettings(
      (settings) => settings.subscriptionNotifications = b);

  Future<bool> getSubscriptionNotifications() async {
    return (await getGenericSettings()).subscriptionNotifications;
  }

  /// Mirror the opt-in route without adding a second account's credentials.
  /// Keep the preference commit under the same lock as session mirror updates.
  Future<void> setSubscriptionNotificationAccountId(String? accountId,
      {Future<void> Function()? commit}) {
    if (_fixedProfileId == null) {
      throw StateError('Bind subscription notification settings to a profile');
    }
    // Publish an explicit pin before persisting it. When unpinning, wait
    // until the default has committed before allowing the worker to use it.
    return _updateGenericSettings((settings) async {
      if (accountId == null) await commit?.call();
      settings.subscriptionNotificationAccountId = accountId;
    }, afterWrite: accountId == null ? null : commit);
  }

  Future<void> setLocale(String? l) =>
      _updateGenericSettings((settings) => settings.locale = l);

  Future<String?> getLocale() async {
    return (await getGenericSettings()).locale;
  }

  Future<void> updateGenericSettings(FileDbGenericSettings settings) =>
      forProfile(settings.profileId)._updateGenericSettings((current) {
        current.server = settings.server;
        current.subscriptionNotifications = settings.subscriptionNotifications;
        current.locale = settings.locale;
      });

  Future<void> _updateGenericSettings(
          FutureOr<void> Function(FileDbGenericSettings) update,
          {Future<void> Function()? afterWrite}) =>
      _updateFile(_genericSettings, (file) async {
        final active = await _readGenericSettings(file);
        final id = _fixedProfileId ?? active.profileId;
        final settings =
            id == active.profileId ? active : await _readProfileSettings(id);
        await update(settings);
        settings.profileId = id;
        if (settings.server?.profileId != id) settings.server = null;
        await _writeMapToFile(
            await _openAppFile(_profilePath(_profileSettings, id)),
            settings.toJson());
        if (id == active.profileId) {
          await _writeMapToFile(file, settings.toJson());
          _lastProfileId = id;
        }
        await afterWrite?.call();
      });

  Future<FileDbGenericSettings> getGenericSettings() async =>
      _settingsFrom(await _openAppFile(_genericSettings));

  Future<FileDbGenericSettings> _settingsFrom(File file) async {
    final active = await _readGenericSettings(file);
    _lastProfileId = active.profileId;
    if (_fixedProfileId != null && _fixedProfileId != active.profileId) {
      final settings = await _readProfileSettings(_fixedProfileId, file.parent);
      await _ensureProfileAvailable(_fixedProfileId, file.parent);
      if (_fixedAccount != null) settings.server = _fixedAccount;
      return settings;
    }
    await _ensureProfileAvailable(active.profileId, file.parent);
    if (_fixedAccount != null) active.server = _fixedAccount;
    return active;
  }

  Future<FileDbGenericSettings> _readGenericSettings(File file) async {
    final content = await _readFileAsMap(file);
    if (content.isEmpty) return FileDbGenericSettings();
    return _decodeOwnedSettings(content) ??
        (throw const FormatException('Invalid notification mirror profile'));
  }

  FileDbGenericSettings? _decodeOwnedSettings(Map<String, dynamic> content) {
    if (content.isEmpty) return null;
    // A missing owner is the legacy default profile. An explicitly corrupt
    // owner cannot establish whose preferences or credentials these are.
    final owner = content['profileId'];
    if (content.containsKey('profileId') &&
        (owner is! String || owner.isEmpty || owner.length > 128)) {
      return null;
    }
    final settings = FileDbGenericSettings.fromJson(content);
    if (settings.server?.profileId != settings.profileId) {
      settings.server = null;
    }
    // Existing notification files belong to the legacy selected account,
    // not to every account subsequently added to the Default person.
    if (!content.containsKey('legacyNotificationAccountId') &&
        settings.profileId == 'default' &&
        settings.server != null &&
        settings.server!.id == null) {
      settings.legacyNotificationAccountId = settings.server!.accountId;
    }
    return settings;
  }

  Future<_NotificationContext> _notificationContext() async {
    final file = await _openAppFile(_genericSettings);
    final settings = await _settingsFrom(file);
    return _NotificationContext(file.parent, settings.profileId,
        settings.server?.accountId, settings.legacyNotificationAccountId);
  }

  Future<Map<String, dynamic>> _readNotificationFile(
          _NotificationContext context, String name) =>
      _readFileAsMap(File(
          p.join(context.folder.path, _profilePath(name, context.profileId))));

  Future<Map<String, dynamic>> _accountCursors(
      _NotificationContext context) async {
    final contents = await _readNotificationFile(context, _notificationCursors);
    final account = contents[context.accountKey];
    return account is Map ? Map<String, dynamic>.from(account) : {};
  }

  Future<void> _updateCursors(_NotificationContext context,
          bool Function(Map<String, dynamic>) update) =>
      _updateFile(_profilePath(_notificationCursors, context.profileId),
          (file) async {
        final contents = await _readFileAsMap(file);
        final existing = contents[context.accountKey];
        final account = existing is Map
            ? Map<String, dynamic>.from(existing)
            : <String, dynamic>{};
        if (!update(account)) return;
        contents[context.accountKey] = account;
        await _writeMapToFile(file, contents);
      });

  Map<String, dynamic> _cursorSection(
          Map<String, dynamic> account, String section) =>
      account[section] is Map
          ? Map<String, dynamic>.from(account[section] as Map)
          : {};

  Future<SubscriptionNotification?> getLastSubscriptionNotification() async {
    final context = await _notificationContext();
    final account = await _accountCursors(context);
    final cursor = account['subscription'];
    if (cursor is Map) {
      return SubscriptionNotification.fromJson(
          Map<String, dynamic>.from(cursor));
    }
    if (!context.useLegacyCursors) return null;
    final content = await _readNotificationFile(context, _subNotifsFile);
    return content.isEmpty ? null : SubscriptionNotification.fromJson(content);
  }

  Future<void> setLastSubscriptionNotification(SubscriptionNotification sub,
      {int? ifNotNewerThan}) async {
    final context = await _notificationContext();
    await _updateCursors(context, (account) {
      if (_newerCursor(account['subscription'], ifNotNewerThan)) return false;
      account['subscription'] = sub.toJson();
      return true;
    });
  }

  bool _newerCursor(Object? previous, int? readStartedAt) =>
      readStartedAt != null &&
      previous is Map &&
      previous['timestamp'] is int &&
      (previous['timestamp'] as int) > readStartedAt;

  Future<List<T>> _notifications<T>(
      String fileName,
      String section,
      String idField,
      String? id,
      T Function(Map<String, dynamic>, dynamic, _NotificationContext)
          decode) async {
    final context = await _notificationContext();
    final contents = await _readNotificationFile(context, fileName);
    if (contents.isEmpty || (id != null && !contents.containsKey(id))) {
      return [];
    }
    final cursors = _cursorSection(await _accountCursors(context), section);
    final result = <T>[];
    for (final row in id == null ? contents.values : [contents[id]]) {
      if (row is! Map<String, dynamic> || (id != null && row[idField] != id)) {
        continue;
      }
      try {
        result.add(decode(row, cursors[row[idField]], context));
      } on TypeError {
        // One incomplete row must not block unrelated bells or a background
        // check. Leave the source untouched so it can still be repaired.
        _log.warning('Unreadable notification in $section');
      }
    }
    return result;
  }

  Future<ChannelNotification?> getChannelNotification(String channelId) async =>
      (await _channelNotifications(channelId)).firstOrNull;

  Future<List<ChannelNotification>> getAllChannelNotifications() =>
      _channelNotifications(null);

  Future<List<ChannelNotification>> _channelNotifications(String? id) =>
      _notifications(_channelNotifFile, 'channels', 'channelId', id,
          (value, cursor, context) {
        final notification = ChannelNotification.fromJson(value);
        if (cursor is Map) {
          notification.lastSeenVideoId = cursor['lastSeenVideoId'] as String;
          notification.timestamp = cursor['timestamp'] as int;
        } else if (!context.useLegacyCursors ||
            value.containsKey('cursorAccountId')) {
          notification.lastSeenVideoId = '';
          notification.timestamp = 0;
        }
        return notification;
      });

  Future<void> deleteChannelNotification(ChannelNotification notif) =>
      _updateFileMap(_channelNotifFile,
          (contents) => contents.remove(notif.channelId) != null);

  Future<void> upsertChannelNotification(ChannelNotification notif) async {
    final context = await _notificationContext();
    await _updateFile(_profilePath(_channelNotifFile, context.profileId),
        (file) async {
      final contents = await _readFileAsMap(file);
      final previous = contents[notif.channelId];
      contents[notif.channelId] = previous is Map
          ? {...previous, 'channelName': notif.channelName}
          : {...notif.toJson(), 'cursorAccountId': context.accountKey};
      await _writeMapToFile(file, contents);
    });
    await _updateCursors(context, (account) {
      final channels = _cursorSection(account, 'channels');
      channels[notif.channelId] = {
        'lastSeenVideoId': notif.lastSeenVideoId,
        'timestamp': notif.timestamp
      };
      account['channels'] = channels;
      return true;
    });
  }

  Future<void> setChannelNotificationLastViewedVideo(
      String channelId, String videoId,
      {bool onlyIfUninitialized = false, int? ifNotNewerThan}) async {
    final context = await _notificationContext();
    final contents = await _readNotificationFile(context, _channelNotifFile);
    // Existing bells can use the bare ID or its channel path. Derive the
    // latter locally, never from a different author URL in a response.
    final keys = [
      if (contents.containsKey(channelId)) channelId,
      if (!onlyIfUninitialized && contents.containsKey('/channel/$channelId'))
        '/channel/$channelId',
    ];
    if (keys.isEmpty) return;
    await _updateCursors(context, (account) {
      final channels = _cursorSection(account, 'channels');
      final now = DateTime.now().millisecondsSinceEpoch;
      var changed = false;
      for (final key in keys) {
        final previous = channels[key];
        if (_newerCursor(previous, ifNotNewerThan)) continue;
        if (onlyIfUninitialized &&
            previous is Map &&
            previous['timestamp'] != 0) {
          continue;
        }
        channels[key] = {'lastSeenVideoId': videoId, 'timestamp': now};
        changed = true;
      }
      if (!changed) return false;
      account['channels'] = channels;
      return true;
    });
  }

  Future<PlaylistNotification?> getPlaylistNotification(
          String playlistId) async =>
      (await _playlistNotifications(playlistId)).firstOrNull;

  Future<List<PlaylistNotification>> getAllPlaylistNotifications() =>
      _playlistNotifications(null);

  Future<List<PlaylistNotification>> _playlistNotifications(String? id) =>
      _notifications(_playlistNotifsFile, 'playlists', 'playlistId', id,
          _playlistNotification);

  PlaylistNotification _playlistNotification(Map<String, dynamic> value,
      dynamic cursor, _NotificationContext context) {
    final notification = PlaylistNotification.fromJson(value);
    if (cursor is Map) {
      notification.lastVideoCount = cursor['lastVideoCount'] as int;
      notification.timestamp = cursor['timestamp'] as int;
    } else if (!context.useLegacyCursors ||
        value.containsKey('cursorAccountId')) {
      notification.lastVideoCount = 0;
      notification.timestamp = 0;
    }
    return notification;
  }

  Future<void> deletePlaylistNotification(PlaylistNotification notif) =>
      _updateFileMap(_playlistNotifsFile,
          (contents) => contents.remove(notif.playlistId) != null);

  Future<void> upsertPlaylistNotification(PlaylistNotification notif) async {
    final context = await _notificationContext();
    await _updateFile(_profilePath(_playlistNotifsFile, context.profileId),
        (file) async {
      final contents = await _readFileAsMap(file);
      final previous = contents[notif.playlistId];
      contents[notif.playlistId] = previous is Map
          ? {...previous, 'playlistName': notif.playlistName}
          : {...notif.toJson(), 'cursorAccountId': context.accountKey};
      await _writeMapToFile(file, contents);
    });
    await _updateCursors(context, (account) {
      final playlists = _cursorSection(account, 'playlists');
      playlists[notif.playlistId] = {
        'lastVideoCount': notif.lastVideoCount,
        'timestamp': notif.timestamp
      };
      account['playlists'] = playlists;
      return true;
    });
  }

  Future<void> setPlaylistNotificationLastViewedVideo(
      String playlistId, int videoCount,
      {PlaylistNotification? ifUnchanged, int? ifNotNewerThan}) async {
    final context = await _notificationContext();
    final contents = await _readNotificationFile(context, _playlistNotifsFile);
    final value = contents[playlistId];
    if (value == null) return;
    await _updateCursors(context, (account) {
      final playlists = _cursorSection(account, 'playlists');
      if (_newerCursor(playlists[playlistId], ifNotNewerThan)) return false;
      if (ifUnchanged != null) {
        final current =
            _playlistNotification(value, playlists[playlistId], context);
        if (current.timestamp != ifUnchanged.timestamp ||
            current.lastVideoCount != ifUnchanged.lastVideoCount) {
          return false;
        }
      }
      playlists[playlistId] = {
        'lastVideoCount': videoCount,
        'timestamp': DateTime.now().millisecondsSinceEpoch
      };
      account['playlists'] = playlists;
      return true;
    });
  }

  Future<void> _updateFileMap(
          String path, bool Function(Map<String, dynamic>) update) =>
      _updateProfileFile(path, (file) async {
        final contents = await _readFileAsMap(file);
        if (update(contents)) await _writeMapToFile(file, contents);
      });

  Future<void> _updateFile(String path, Future<void> Function(File) update) {
    final previous = _pendingUpdates[path] ?? Future<void>.value();
    final result = previous.then((_) async {
      final file = await _openAppFile(path);
      if (path == _genericSettings) {
        return _withStorageLock(
            await _openAppFile('generic_settings.lock'), () => update(file));
      }
      final id = _fileProfile(file);
      if (id == null) throw StateError('FileDB write has no profile owner');
      return _withProfileLock(id, () => update(file));
    });
    // A failed update still reaches its caller without blocking later changes.
    _pendingUpdates[path] = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  // Resolve once per operation. Only the directory is shared, so retirement
  // markers still get checked on disk both before and after each profile read.
  Future<File> _openAppFile(String path, [Directory? folder]) async {
    if (folder == null) {
      final docs = await getApplicationDocumentsDirectory();
      folder = Directory(p.join(docs.path, _fileDbFolder));
      if (!await folder.exists()) await folder.create(recursive: true);
    }
    return File(p.join(folder.path, path));
  }

  Future<void> _writeMapToFile(File f, Map<String, dynamic> map,
      {FutureOr<bool> Function()? stillCurrent}) async {
    final id = _fileProfile(f) ?? map['profileId'] as String?;
    if (id == null) throw StateError('FileDB write has no profile owner');
    await _withProfileLock(id, () async {
      final string = jsonEncode(map);
      if (Zone.current[_startupTimer] != null) {
        // Compare the actual bytes under the publication locks. A missing or
        // corrupt snapshot must still go through the atomic replacement below.
        try {
          if (listEquals(await f.readAsBytes(), utf8.encode(string))) return;
        } on FileSystemException catch (error) {
          if (error.osError?.errorCode != _fileNotFoundErrorCode) rethrow;
        }
      }
      _log.fine("Writing json to ${f.path}");
      final temporary = File('${f.path}.${const Uuid().v4()}.tmp');
      try {
        await temporary.writeAsString(string, flush: true);
        if (stillCurrent != null) {
          final current = stillCurrent();
          if (!(current is Future<bool> ? await current : current)) return;
        }
        await temporary.rename(f.path);
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
  }

  Future<Map<String, dynamic>> _readFileAsMap(File f) async {
    final id = _fileProfile(f);
    if (id != null) await _ensureProfileAvailable(id, f.parent);
    Map<String, dynamic> content;
    try {
      final contents = await f.readAsString();
      content = jsonDecode(contents);
    } catch (e) {
      content = {};
    }
    if (id != null) await _ensureProfileAvailable(id, f.parent);
    return content;
  }

  Future<void> clearDb() async {
    final id = await _selectedProfileId();
    for (final path in _profileFiles) {
      await _updateFile(_profilePath(path, id), (file) async {
        try {
          await file.delete();
        } on FileSystemException catch (error) {
          if (error.osError?.errorCode != _fileNotFoundErrorCode) rethrow;
          log.fine('file doesn\'t exist');
        }
      });
    }
    await _updateFile(_genericSettings, (file) async {
      final active = await _readGenericSettings(file);
      if (active.profileId == id) {
        await _writeMapToFile(
            file, (FileDbGenericSettings()..profileId = id).toJson());
      }
    });
  }

  /*
  * This is getting worst and worst. we will only implement the required things for the work manager.
   */
  @override
  Future<void> useServer(Server server) {
    if (_fixedProfileId != null && _fixedProfileId != server.profileId) {
      throw StateError('The account belongs to another profile');
    }
    return forProfile(server.profileId)
        ._updateGenericSettings((settings) => settings.server = server);
  }

  /// Refresh credentials only for an account that is still selected and
  /// already mirrored. Selection belongs to useProfile/useServer/syncWithDb.
  /// An authentication result may have waited behind a newer account switch.
  Future<void> refreshAccount(Server expected) {
    if (_fixedProfileId != null && _fixedProfileId != expected.profileId) {
      throw StateError('The account belongs to another profile');
    }
    return _updateFile(_genericSettings, (file) async {
      final active = await _readGenericSettings(file);
      if (active.profileId != expected.profileId ||
          active.server?.accountId != expected.accountId) {
        return;
      }
      var latest = _savedSelectedAccount(expected);
      if (latest == null) return;
      active.server = latest;
      await _writeMapToFile(
          await _openAppFile(_profilePath(_profileSettings, active.profileId)),
          active.toJson(),
          stillCurrent: () => _savedSelectedAccount(expected) == latest);
      // A second credential update can finish while the archive is written.
      // Read it again rather than publishing the queued caller's old tokens.
      latest = _savedSelectedAccount(expected);
      if (latest == null) return;
      active.server = latest;
      final publishing = latest;
      await _writeMapToFile(file, active.toJson(),
          stillCurrent: () => _savedSelectedAccount(expected) == publishing);
    });
  }

  Server? _savedSelectedAccount(Server expected) {
    if (db.profileId != expected.profileId) return null;
    final saved =
        db.forProfile(expected.profileId).getAccount(expected.accountId);
    return saved?.inUse == true ? saved : null;
  }

  @override
  Future<Server> getCurrentlySelectedServer() async {
    final server = (await getGenericSettings()).server;
    if (server == null) throw NoServerSelected();
    return server;
  }

  @override
  Future<List<Server>> getServers() async {
    final server = (await getGenericSettings()).server;
    return server == null ? [] : [server];
  }

  // Share one lock acquisition budget between the mirror and its profile.
  // An in-progress write must finish before startup can offer a retry.
  Future<void> syncOnStartup() =>
      runZoned(syncWithDb, zoneValues: {_startupTimer: Stopwatch()..start()});

  Future<void> syncWithDb() async {
    _log.fine('Syncing file settings with DB');
    final id = _fixedProfileId ?? db.profileId;
    await _updateFile(_genericSettings, (file) async {
      // A delayed read from the previous person must not undo a later switch.
      if (db.profileId != id) return;
      final active = _decodeOwnedSettings(await _readFileAsMap(file));
      if (db.profileId != id) return;
      final database = db.forProfile(id);
      // An old mirror can survive retirement. Never recreate a removed
      // archive or let its permanent deletion marker block a different user.
      if (active != null &&
          (active.profileId == id ||
              ((await db.getProfiles()).any((p) => p.id == active.profileId) &&
                  !await _profileRetired(active.profileId)))) {
        await _writeMapToFile(
            await _openAppFile(
                _profilePath(_profileSettings, active.profileId)),
            active.toJson());
      }
      final settings = active != null && active.profileId == id
          ? active
          : await _readProfileSettings(id);
      // Resolve selection inside the file queue. It may have changed while an
      // earlier update or the documents-directory lookup was still pending.
      Server? selected;
      try {
        selected = await database.getCurrentlySelectedServer();
        selected = _savedSelectedAccount(selected);
        if (selected == null) return;
      } on NoServerSelected {
        _log.fine('No server selected in this profile');
      }
      settings.locale = database.getSettings(localeSettingName)?.value;
      final subscriptionAccountId =
          database.getSettings(subscriptionAccountSetting)?.value;
      settings.subscriptionNotificationAccountId = subscriptionAccountId;
      settings.server = selected;
      // Check again after filesystem work before publishing the new snapshot.
      if (db.profileId != id) return;
      final publishing = selected;
      await _writeMapToFile(file, settings.toJson(), stillCurrent: () {
        if (db.profileId != id ||
            database.getSettings(subscriptionAccountSetting)?.value !=
                subscriptionAccountId) {
          return false;
        }
        if (publishing == null) {
          return database
              .getServers()
              .then((servers) => servers.isEmpty && db.profileId == id);
        }
        return _savedSelectedAccount(publishing) == publishing;
      });
      if (db.profileId == id) _lastProfileId = id;
    });
  }

  @override
  SettingsValue? getSettings(String name) {
    _log.fine("trying to get setting $name");
    return switch (name) {
      (useProxySettingName) => SettingsValue(useProxySettingName, "true"),
      _ => _appOnly()
    };
  }

  @override
  Future<void> insertLogs(AppLog log) async {
    await super.insertLogs(log);
  }

  @override
  upsertServer(Server server) async {
    await super.upsertServer(server);
  }

  // The notification worker only has a file mirror. Keep explicit overrides
  // so additions to IDbClient still require a decision about worker support.
  Never _appOnly() => throw UnimplementedError();

  @override
  Future<void> addToSearchHistory(SearchHistoryItem searchHistoryItem) =>
      _appOnly();

  @override
  Future<void> cleanOldLogs() => _appOnly();

  @override
  Future<void> clearExcessSearchHistory() => _appOnly();

  @override
  Future<void> clearSearchHistory() => _appOnly();

  @override
  close() => _appOnly();

  @override
  Future<void> deleteDownload(DownloadedVideo vid) => _appOnly();

  @override
  Future<void> deleteFilter(VideoFilter filter) => _appOnly();

  @override
  deleteServerById(Server server) => _appOnly();

  @override
  deleteSetting(String name) => _appOnly();

  @override
  List<DownloadedVideo> getAllDownloads() => _appOnly();

  @override
  List<VideoFilter> getAllFilters() => _appOnly();

  @override
  List<SettingsValue> getAllSettings() => _appOnly();

  @override
  List<AppLog> getAppLogs() => _appOnly();

  @override
  DeArrowCache? getDeArrowCache(String videoId) => _appOnly();

  @override
  DownloadedVideo? getDownloadByVideoId(String videoId) => _appOnly();

  @override
  HistoryVideoCache? getHistoryVideoByVideoId(String videoId) => _appOnly();

  @override
  HomeLayout getHomeLayout() => _appOnly();

  @override
  List<String> getSearchHistory() => _appOnly();

  @override
  Server? getServer(String url) => _appOnly();

  @override
  double getVideoProgress(String videoId) => _appOnly();

  @override
  Future<void> saveFilter(VideoFilter filter) => _appOnly();

  @override
  saveProgress(Progress progress) => _appOnly();

  @override
  saveSetting(SettingsValue setting) => _appOnly();

  @override
  Future<void> upsertDeArrowCache(DeArrowCache cache) => _appOnly();

  @override
  Future<void> upsertDownload(DownloadedVideo vid) => _appOnly();

  @override
  Future<void> upsertHistoryVideo(HistoryVideoCache vid) => _appOnly();

  @override
  Future<void> upsertHomeLayout(HomeLayout layout) => _appOnly();

  @override
  Future<void> deleteFromSearchHistory(String search) => _appOnly();

  @override
  Future<void> addOfflineSubscription(OfflineSubscription sub) => _appOnly();

  @override
  Future<void> deleteOfflineSubscription(String channelId) => _appOnly();

  @override
  Future<List<OfflineSubscription>> getOfflineSubscriptions() => _appOnly();

  @override
  Future<bool> isOfflineSubscribed(String channelId) => _appOnly();
}

@JsonSerializable()
class FileDbGenericSettings {
  @JsonKey(defaultValue: 'default')
  String profileId = 'default';
  String? legacyNotificationAccountId;
  // The notification worker needs account credentials for its instance API.
  // Playback permissions are read from the profile database by the player.
  @JsonKey(
      fromJson: _notificationServerFromJson, toJson: _notificationServerToJson)
  Server? server;
  bool subscriptionNotifications = false;
  @JsonKey(includeFromJson: false, includeToJson: false)
  String? subscriptionNotificationAccountId;
  String? locale;

  FileDbGenericSettings();

  factory FileDbGenericSettings.fromJson(Map<String, dynamic> json) =>
      _$FileDbGenericSettingsFromJson({
        ...json,
        'subscriptionNotifications': json['subscriptionNotifications'] == true,
        'locale': json['locale'] is String ? json['locale'] : null,
        'legacyNotificationAccountId':
            json['legacyNotificationAccountId'] is String
                ? json['legacyNotificationAccountId']
                : null,
        'server':
            json['server'] is Map<String, dynamic> ? json['server'] : null,
      })
        ..subscriptionNotificationAccountId =
            switch (json['subscriptionNotificationAccountId']) {
          final String id => id,
          null => null,
          _ => '',
        };

  Map<String, dynamic> toJson() => {
        ..._$FileDbGenericSettingsToJson(this),
        if (subscriptionNotificationAccountId != null)
          'subscriptionNotificationAccountId':
              subscriptionNotificationAccountId,
      };
}

Server? _notificationServerFromJson(Map<String, dynamic>? value) {
  if (value == null) return null;
  try {
    return Server.fromJson(Map.of(value)..remove('mediaCompanionOrigins'));
  } on TypeError {
    // Startup repopulates the account from the profile database. Workers
    // must never use a partially decoded set of credentials.
    return null;
  }
}

Map<String, dynamic>? _notificationServerToJson(Server? value) =>
    value?.toJson()?..remove('mediaCompanionOrigins');

class _NotificationContext {
  final Directory folder;
  final String profileId;
  final String? accountId;
  final String? legacyAccountId;

  const _NotificationContext(
      this.folder, this.profileId, this.accountId, this.legacyAccountId);

  String get accountKey => accountId ?? '';

  bool get useLegacyCursors =>
      accountId == null || accountId == legacyAccountId;
}
