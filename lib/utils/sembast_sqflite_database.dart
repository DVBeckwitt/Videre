import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:clipious/downloads/models/download_formats.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_listening_event.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/search/models/db/search_history_item.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/person_profile.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/subscription_management/models/subscription_group.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/videos/models/db/dearrow_cache.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:path/path.dart' as p;
import 'package:sembast/sembast_memory.dart';
import 'package:sembast_sqflite/sembast_sqflite.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;
import 'package:uuid/uuid.dart';

import '../playback_sync/playback_sync.dart';
import '../music/models/deleted_music_playlist.dart';
import '../music/models/music_layout.dart';
import '../music/services/music_playlist_covers.dart';
import '../network/media_companion.dart';
import '../player/models/playback_session.dart';
import '../player/models/playback_session_persistence.dart';
import '../playlists/services/playlist_progress.dart';
import '../playlists/services/playlist_library_service.dart';
import '../playlists/models/local_playlist_entries.dart';
import '../playlists/models/playlist.dart';
import '../playlists/models/playlist_reference.dart';
import '../playlists/models/saved_playlist.dart';
import '../recommendations/subscription_revision.dart';
import '../videos/models/sponsor_segment_types.dart';
import '../videos/models/watch_video_selection.dart';
import '../videos/services/watch_history.dart' show WatchStatus;
import 'app_storage.dart';
import 'backup.dart';
import 'full_backup.dart';
import 'journal_sqlite_factory.dart';

const maxLogs = 1000;
const singleId = 1;
const _musicHistoryRecordingPaused = 'music-history-recording-paused';
const _musicListeningEvents = 'musicListeningEvents';
const _subscriptionGroups = 'subscriptionGroups';
const _watchCommentPages = 'watchCommentPages';

class _AbandonedAccountSetup implements Exception {}

class SembastSqfDb extends IDbClient {
  static const _playlistOnlyField = 'playlistOnly';
  static const _authoredMusicLyrics = 'authoredMusicLyrics';

  final Database _database;
  sqflite.Database? _sqliteConnection;
  final String? _fixedProfileId;
  final Set<PlaybackHistoryWrite> _pendingHistory;
  final _profilesStore = stringMapStoreFactory.store('personProfiles');
  final _profileStateStore = stringMapStoreFactory.store('personProfileState');
  final _globalSettingsStore = stringMapStoreFactory.store('settings');
  static const _deviceSettings = {
    networkSocksProxySettingName,
    skipSslVerificationSettingName,
    'download-folder',
    forceTvUiSettingName,
    musicLibraryGridViewSettingName,
    musicPublicDiscoverCacheSettingName,
  };

  // Default keeps the original stores. Migrating never duplicates or removes
  // its library, downloads or accounts; new people receive empty stores.
  static String _profileStoreName(String name, String profileId) =>
      profileId == PersonProfile.defaultId ? name : 'profile:$profileId:$name';
  String _storeName(String name) => _profileStoreName(name, profileId);

  StoreRef<String, Map<String, Object?>> get downloadedVideosStore =>
      stringMapStoreFactory.store(_storeName('downloadedVideo'));
  StoreRef<int, Map<String, Object?>> get homeLayoutStore =>
      intMapStoreFactory.store(_storeName('homeLayout'));
  StoreRef<String, Map<String, Object?>> get searchHistoryStore =>
      stringMapStoreFactory.store(_storeName('searchHistory'));
  final appLogsStore = stringMapStoreFactory.store('appLogs');
  // All profile views of one database share its log store and cleanup.
  static final _logCleanup = Expando<Timer>();
  StoreRef<String, Map<String, Object?>> get serversStore =>
      stringMapStoreFactory.store(_storeName('serviers'));
  StoreRef<String, Map<String, Object?>> get _companionDecisions =>
      stringMapStoreFactory.store(_storeName('mediaCompanionDecisions'));
  StoreRef<String, Map<String, Object?>> get authoredMusicLyricsStore =>
      stringMapStoreFactory.store(_storeName(_authoredMusicLyrics));
  StoreRef<String, Map<String, Object?>> get videoFiltersStore =>
      stringMapStoreFactory.store(_storeName('videoFilters'));
  StoreRef<String, Map<String, Object?>> get settingsStore =>
      stringMapStoreFactory.store(_storeName('settings'));
  final deArrowCacheStore =
      stringMapStoreFactory.store('dearrow'); // use video id as key
  StoreRef<String, Map<String, Object?>> get historyVideoCacheStore =>
      stringMapStoreFactory.store(_storeName('historyVideoCache'));
  StoreRef<String, Map<String, Object?>> get watchCommentPagesStore =>
      stringMapStoreFactory.store(_storeName(_watchCommentPages));
  StoreRef<String, Map<String, Object?>> playbackHistoryStore(
          PlaybackHistoryOrigin origin) =>
      stringMapStoreFactory.store(_storeName('${origin.name}PlaybackHistory'));
  StoreRef<String, Map<String, Object?>> get _musicListeningStore =>
      stringMapStoreFactory.store(_storeName(_musicListeningEvents));
  StoreRef<String, Map<String, Object?>> get progressStore =>
      stringMapStoreFactory.store(_storeName('progress'));
  StoreRef<String, Map<String, Object?>> get offlineSubscriptions =>
      stringMapStoreFactory.store(_storeName('offline_subscriptions'));
  StoreRef<String, Map<String, Object?>> get _subscriptionGroupsStore =>
      stringMapStoreFactory.store(_storeName(_subscriptionGroups));

  SembastSqfDb(this._database)
      : _fixedProfileId = null,
        _pendingHistory = {};

  SembastSqfDb._forProfile(
      this._database, this._fixedProfileId, this._pendingHistory);

  Database get db {
    _checkFixedProfile();
    return _database;
  }

  /// Background work may check cancellation without reading a deleted library.
  bool get isProfileAvailable => profileExists(_fixedProfileId ?? profileId);

  @override
  PlaybackSessionPersistence get playbackSessionPersistence =>
      PlaybackSessionPersistence.forProfile(_database, profileId);

  bool profileExists(String id) =>
      _profilesStore.record(id).getSync(_database) != null;

  void _checkFixedProfile() {
    final id = _fixedProfileId;
    if (id != null && _profilesStore.record(id).getSync(_database) == null) {
      throw StateError('Profile no longer exists');
    }
  }

  /// Recheck inside a queued transaction: a captured view may have been
  /// deleted after the transaction was requested but before it acquired the DB.
  Future<void> ensureProfileExists(DatabaseClient transaction) async {
    final id = _fixedProfileId ?? profileId;
    if (!await _profilesStore.record(id).exists(transaction)) {
      throw StateError('Profile no longer exists');
    }
  }

  Future<T> _writeProfile<T>(
      Future<T> Function(SembastSqfDb owner, Transaction txn) write) {
    final owner = forProfile(profileId);
    return owner.db.transaction((txn) async {
      await owner.ensureProfileExists(txn);
      return write(owner, txn);
    });
  }

  @override
  String get profileId {
    _checkFixedProfile();
    return _fixedProfileId ??
        (_profileStateStore.record('active').getSync(_database)?['id']
            as String?) ??
        _profilesStore.findFirstSync(_database)?.key ??
        PersonProfile.defaultId;
  }

  @override
  SembastSqfDb forProfile(String id) {
    if (_profilesStore.record(id).getSync(db) == null) {
      throw StateError('Profile no longer exists');
    }
    return _fixedProfileId == id
        ? this
        : SembastSqfDb._forProfile(db, id, _pendingHistory);
  }

  Future<void> _initializeProfiles() => db.transaction((txn) async {
        if (_fixedProfileId != null) await ensureProfileExists(txn);
        var profiles = await _profilesStore.find(txn);
        if (profiles.isEmpty) {
          await _profilesStore
              .record(PersonProfile.defaultId)
              .put(txn, PersonProfile.defaultProfile.toJson());
          profiles = await _profilesStore.find(txn);
        }
        final active = _profileStateStore.record('active');
        final selected = (await active.get(txn))?['id'];
        if (!profiles.any((profile) => profile.key == selected)) {
          await active.put(txn, {'id': profiles.first.key});
        }
        for (final profile in profiles) {
          final store = stringMapStoreFactory
              .store(_profileStoreName('settings', profile.key));
          final record = store.record(localPlaylistsSetting);
          final stored = (await record.get(txn))?['value'];
          if (stored is! String) continue;
          final List<Playlist> raw;
          try {
            final rows =
                (jsonDecode(stored) as List).cast<Map<String, dynamic>>();
            if (rows.every(storedPlaylistEntriesHaveIds)) continue;
            raw = rows.map(decodeStoredLocalPlaylist).toList();
          } on FormatException {
            continue;
          } on TypeError {
            continue;
          }
          final normalized = raw.map(normalizeLocalPlaylistEntries).toList();
          if (Iterable<int>.generate(raw.length)
              .any((index) => !identical(raw[index], normalized[index]))) {
            await record.put(txn, _encodedLocalPlaylists(normalized).toJson());
          }
        }
      });

  static List<Playlist> _decodeLocalPlaylists(String? value) =>
      (jsonDecode(value ?? '[]') as List)
          .cast<Map<String, dynamic>>()
          .map(decodeStoredLocalPlaylist)
          .toList();

  static SettingsValue _encodedLocalPlaylists(Iterable<Playlist> playlists) =>
      SettingsValue(localPlaylistsSetting,
          jsonEncode(playlists.map(encodeStoredLocalPlaylist).toList()));

  Future<void> updateLocalPlaylistStorage(
          Map<String, String?> Function(String?, String?) update) =>
      _writeProfile((owner, txn) async {
        final settings = owner.settingsStore;
        final playlists = await settings.record(localPlaylistsSetting).get(txn);
        final deleted =
            await settings.record(deletedMusicPlaylistsSetting).get(txn);
        for (final entry in update(
                playlists?['value'] as String?, deleted?['value'] as String?)
            .entries) {
          final record = settings.record(entry.key);
          if (entry.value case final value?) {
            await record.put(txn, SettingsValue(entry.key, value).toJson());
          } else {
            await record.delete(txn);
          }
        }
      });

  @override
  Future<List<PersonProfile>> getProfiles() async {
    await _initializeProfiles();
    return readExistingProfiles();
  }

  Future<List<PersonProfile>> readExistingProfiles() async =>
      (await _profilesStore.find(db))
          .map((record) => PersonProfile.fromJson(record.value))
          .toList();

  String _profileName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 80) {
      throw const FormatException(
          'Use a profile name between 1 and 80 characters.');
    }
    return trimmed;
  }

  @override
  Future<PersonProfile> createProfile(String name) async {
    final profile =
        PersonProfile(id: const Uuid().v4(), name: _profileName(name));
    await _initializeProfiles();
    await db.transaction((txn) async {
      if (_fixedProfileId != null) await ensureProfileExists(txn);
      await _profilesStore.record(profile.id).put(txn, profile.toJson());
    });
    return profile;
  }

  @override
  Future<void> renameProfile(String id, String name) async {
    final profile = PersonProfile(id: id, name: _profileName(name));
    await _initializeProfiles();
    await db.transaction((txn) async {
      if (_fixedProfileId != null) await ensureProfileExists(txn);
      final record = _profilesStore.record(id);
      if (!await record.exists(txn)) {
        throw StateError('Profile no longer exists');
      }
      await record.put(txn, profile.toJson());
    });
  }

  @override
  Future<void> useProfile(String id) async {
    if (_fixedProfileId != null) {
      _checkFixedProfile();
      if (id == _fixedProfileId) return;
      throw StateError('A captured profile cannot change its owner');
    }
    await _initializeProfiles();
    await db.transaction((txn) async {
      if (!await _profilesStore.record(id).exists(txn)) {
        throw StateError('Profile no longer exists');
      }
      await _profileStateStore.record('active').put(txn, {'id': id});
    });
  }

  @override
  Future<void> deleteProfile(String id) => db.transaction((txn) async {
        if (_fixedProfileId != null) await ensureProfileExists(txn);
        final profiles = await _profilesStore.find(txn);
        if (!profiles.any((profile) => profile.key == id)) {
          throw StateError('Profile no longer exists');
        }
        if (profiles.length <= 1) {
          throw StateError('The last profile cannot be deleted');
        }
        if ((await _profileStateStore.record('active').get(txn))?['id'] == id) {
          throw StateError(
              'Switch to another profile before deleting this one');
        }
        final owner = forProfile(id);
        owner._cancelPendingHistory();
        final revocations = <Server, Set<String>>{};
        for (final row in await owner.serversStore.find(txn)) {
          final account = _mediaAccount(row.value);
          if (account != null &&
              account.profileId == id &&
              account.accountId == row.key &&
              trustedMediaCompanionOrigins(account).isNotEmpty) {
            revocations[account] = {};
          }
        }
        String storeName(String name) =>
            id == PersonProfile.defaultId ? name : 'profile:$id:$name';
        for (final name in [
          'downloadedVideo',
          'searchHistory',
          'serviers',
          'mediaCompanionDecisions',
          _authoredMusicLyrics,
          'videoFilters',
          'historyVideoCache',
          _watchCommentPages,
          for (final origin in PlaybackHistoryOrigin.values)
            '${origin.name}PlaybackHistory',
          _musicListeningEvents,
          'progress',
          'offline_subscriptions',
          _subscriptionGroups,
        ]) {
          await stringMapStoreFactory.store(storeName(name)).delete(txn);
        }
        await intMapStoreFactory.store(storeName('homeLayout')).delete(txn);
        final settings = stringMapStoreFactory.store(storeName('settings'));
        if (id == PersonProfile.defaultId) {
          for (final record in await settings.find(txn)) {
            if (!_deviceSettings.contains(record.key)) {
              await settings.record(record.key).delete(txn);
            }
          }
        } else {
          await settings.delete(txn);
        }
        for (final name in [
          'watchState',
          'watchMembership',
          'watchOutbox',
          'watchSync',
        ]) {
          await stringMapStoreFactory.store('$name:$id').delete(txn);
        }
        final playbackSync = PlaybackSync.storeFor(id);
        final removePlaybackSecrets =
            await playbackSync.record('profile').exists(txn);
        await playbackSync.delete(txn);
        await _profilesStore.record(id).delete(txn);
        // Native validates the whole profile edit before changing any reader.
        // Preserve pairing credentials if the native reader refuses the edit.
        await setNativeMediaCompanionAccounts(revocations);
        if (removePlaybackSecrets) {
          await PlaybackSync.removeSecrets(id);
        }
      });

  static Future<SembastSqfDb> _open({bool independent = false}) async {
    final folder = await appStorageDirectory();
    final path = p.join(folder.path, 'clipious.db');
    final linux = usesLinuxStorage;
    if (linux) ffi.sqfliteFfiInit();
    final sqlite = JournalSqliteFactory(
        linux ? ffi.databaseFactoryFfi : sqflite.databaseFactory,
        independent: independent);
    try {
      final factory = getDatabaseFactorySqflite(sqlite);
      final client = SembastSqfDb(await _openDatabase(factory, path));
      if (independent || linux) client._sqliteConnection = sqlite.connection;
      return client;
    } catch (_) {
      await sqlite.connection?.close();
      rethrow;
    }
  }

  static Future<Database> _openDatabase(DatabaseFactory factory, String path) =>
      factory.openDatabase(path, version: 2,
          onVersionChanged: (db, from, to) async {
        if (from != 1) return;
        final profiles =
            await stringMapStoreFactory.store('personProfiles').find(db);
        for (final profileId in profiles.isEmpty
            ? [PersonProfile.defaultId]
            : profiles.map((profile) => profile.key)) {
          final settings = stringMapStoreFactory
              .store(_profileStoreName('settings', profileId));
          final sponsor = settings.record(useSponsorBlockSettingName);
          if (!await sponsor.exists(db)) {
            var enabled = false;
            for (final type in SponsorSegmentType.values) {
              final saved = await settings.record(type.settingsName()).get(db);
              if (saved == null
                  ? type.isEnabled(null)
                  : saved['value'] == 'true') {
                enabled = true;
                break;
              }
            }
            await sponsor.put(db,
                SettingsValue(useSponsorBlockSettingName, '$enabled').toJson());
          }
          final dislikes = settings.record(useReturnYoutubeDislikeSettingName);
          if (!await dislikes.exists(db)) {
            await dislikes.put(
                db,
                SettingsValue(useReturnYoutubeDislikeSettingName, 'true')
                    .toJson());
          }
        }
      });

  static Future<SembastSqfDb> openForPodcastWorker() =>
      _open(independent: true);

  static Future<SembastSqfDb> create() async {
    final client = await _open();
    await client._initializeProfiles();
    return client;
  }

  static Future<SembastSqfDb> createInMemory(
      {DatabaseFactory? factory, String? path}) async {
    final client = SembastSqfDb(await _openDatabase(
        factory ?? newDatabaseFactoryMemory(),
        path ?? '${const Uuid().v4()}.db'));
    await client._initializeProfiles();
    return client;
  }

  @override
  Future<void> addToSearchHistory(SearchHistoryItem item) =>
      _updateSearchHistory(item);

  @override
  Future<void> deleteFromSearchHistory(String search) async {
    await _writeProfile(
        (owner, txn) => owner.searchHistoryStore.record(search).delete(txn));
  }

  @override
  Future<void> cleanOldLogs() => _database.transaction((txn) async {
        final excess = appLogsStore.countSync(txn) - maxLogs;
        if (excess > 0) {
          await appLogsStore.delete(txn,
              finder: Finder(sortOrders: [SortOrder('time')], limit: excess));
        }
      });

  @override
  Future<void> clearExcessSearchHistory() => _updateSearchHistory();

  // Measure and prune the same snapshot, even when submissions overlap.
  Future<void> _updateSearchHistory([SearchHistoryItem? item]) =>
      _writeProfile((owner, txn) async {
        final setting = await owner.settingsStore
            .record(searchHistoryLimitSettingName)
            .get(txn);
        final limit = parseSearchHistoryLimit(setting?['value'] as String?);
        // Leave existing searches intact and don't record new ones while
        // the retention preference is unreadable.
        if (limit == null) return;
        final history = owner.searchHistoryStore;
        if (limit <= 0) {
          await history.delete(txn);
          return;
        }
        final rows = owner._recentSearches(txn);
        if (item != null) {
          // Equal millisecond timestamps would otherwise sort by query text.
          item.time = max(DateTime.now().millisecondsSinceEpoch,
              (rows.firstOrNull?.time ?? 0) + 1);
          await history.record(item.search).put(txn, item.toJson());
        }
        final expired = rows
            .map((row) => row.search)
            .where((key) => key != item?.search)
            .skip(item == null ? limit : limit - 1)
            .toList();
        if (expired.isNotEmpty) await history.records(expired).delete(txn);
      });

  @override
  Future<void> clearSearchHistory() async {
    await _writeProfile((owner, txn) => owner.searchHistoryStore.delete(txn));
  }

  @override
  close() async {
    if (_fixedProfileId != null) return;
    _logCleanup[_database]?.cancel();
    _logCleanup[_database] = null;
    for (final pending in _pendingHistory.toList()) {
      pending.cancel();
    }
    try {
      await db.close();
    } finally {
      // The Sembast SQLite journal starts this close without awaiting it.
      // Sqflite serializes repeated closes on the handle, so this waits for
      // native completion before a desktop reopen or a worker exit.
      await _sqliteConnection?.close();
    }
  }

  @override
  Future<void> deleteDownload(DownloadedVideo vid) async {
    if (vid.profileId != profileId) {
      throw StateError('Download belongs to a different profile');
    }
    await _writeProfile((owner, txn) =>
        owner.downloadedVideosStore.record(vid.videoId).delete(txn));
  }

  @override
  Future<void> deleteFilter(VideoFilter filter) async {
    await _writeProfile((owner, txn) =>
        owner.videoFiltersStore.record(filter.uuid).delete(txn));
  }

  @override
  Future<void> deleteServerById(Server server) =>
      _deleteServer(server, keepSelectedAccount: false);

  @override
  Future<void> deleteServer(Server server) =>
      _deleteServer(server, keepSelectedAccount: true);

  Future<void> _deleteServer(Server server,
      {required bool keepSelectedAccount}) async {
    _checkServerOwner(server);
    await _writeProfile((owner, txn) async {
      final record = owner.serversStore.record(server.accountId);
      final row = await record.get(txn);
      if (keepSelectedAccount) {
        if (row == null) return;
        final survivors = owner
            ._savedServers(txn)
            .where((saved) => saved.accountId != server.accountId)
            .toList();
        if (survivors.isEmpty) return;
        if (!survivors.any((saved) => saved.inUse)) {
          await owner.serversStore
              .record(survivors.first.accountId)
              .update(txn, {'inUse': true});
        }
      }
      final account = _mediaAccount(row);
      if (account != null) await _revokeMediaCompanions(account);
      await record.delete(txn);
      await owner._clearWatchCommentPages(txn, accountId: server.accountId);
    });
  }

  @override
  deleteSetting(String name) async {
    await _writeProfile(
        (owner, txn) => owner._settingsFor(name).record(name).delete(txn));
  }

  @override
  List<DownloadedVideo> getAllDownloads() {
    return downloadedVideosStore
        .findSync(db)
        .map((row) => _readDownload(row.key, row.value))
        .toList();
  }

  DownloadedVideo _readDownload(String id, Map<String, Object?> value) {
    final download = DownloadedVideo.fromJson(value).copyWith(videoId: id);
    // Some older Music rows never reached the metadata request. Only the
    // Music-specific quality marker identifies those unlabelled rows.
    if (download.audioOnly &&
        download.quality == highestAudioDownloadQuality &&
        download.musicMetadata == null) {
      return download.copyWith(
          musicMetadata: MusicMetadata(
              title: download.title, artist: download.author ?? ''));
    }
    return download;
  }

  /// The provider renamed a shared document. Update existing references in one
  /// transaction so retries and profile switches cannot resurrect an old URI.
  Future<Set<String>> reconcileDownloadedDocumentRename(
      String oldUri, String newUri) async {
    final old = _contentDocumentUri(oldUri);
    final current = _contentDocumentUri(newUri);
    if (old == null || current == null || old == current) return {};

    final before = old.pathSegments;
    final after = current.pathSegments;
    final renamedSafDocument = old.authority == current.authority &&
        _isTreeDocument(before) &&
        _isTreeDocument(after) &&
        before[1] == after[1];
    final renamedMediaStoreItem = old.authority == 'media' &&
        current.authority == 'media' &&
        _isPrimaryMediaStoreAudio(before) &&
        _isPrimaryMediaStoreAudio(after);
    if (!renamedSafDocument && !renamedMediaStoreItem) return {};

    String? replacement(Object? value) {
      if (value is! String) return null;
      final uri = _contentDocumentUri(value);
      if (uri == null || uri.authority != old.authority) return null;
      if (renamedMediaStoreItem) return uri == old ? newUri : null;
      final stored = uri.pathSegments;
      if (!_isTreeDocument(stored) || stored[3] != before[3]) return null;
      // A download can have its own grant to another tree containing the same
      // document. The provider ID changes on rename, the tree grant does not.
      final treePrefix = value.substring(0, value.lastIndexOf('/') + 1);
      return '$treePrefix${Uri.encodeComponent(after[3])}';
    }

    return db.transaction((txn) async {
      final changedProfiles = <String>{};
      for (final profile in await _profilesStore.find(txn)) {
        final store = stringMapStoreFactory
            .store(_profileStoreName('downloadedVideo', profile.key));
        final records = await store.find(txn,
            finder: Finder(filter: Filter.equals('downloadComplete', true)));
        for (final record in records) {
          final row = record.value;
          if ((row['profileId'] ?? PersonProfile.defaultId) != profile.key) {
            continue;
          }
          final storageUri = replacement(row['storageUri']);
          final renamedExports = <String, Object?>{};
          for (final field in ['exportedMusic', 'editedMusicExport']) {
            final exported = row[field];
            if (exported is Map && exported['complete'] == true) {
              final uri = replacement(exported['uri']);
              if (uri != null) {
                renamedExports[field] = {...exported, 'uri': uri};
              }
            }
          }
          if (storageUri == null && renamedExports.isEmpty) continue;
          await record.ref.put(txn, {
            ...row,
            if (storageUri != null) 'storageUri': storageUri,
            ...renamedExports,
          });
          changedProfiles.add(profile.key);
        }
      }
      return changedProfiles;
    });
  }

  static Uri? _contentDocumentUri(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
            uri.scheme == 'content' &&
            uri.host.isNotEmpty &&
            uri.host == uri.authority &&
            !uri.hasQuery &&
            !uri.hasFragment
        ? uri
        : null;
  }

  static bool _isTreeDocument(List<String> path) =>
      path.length == 4 &&
      path[0] == 'tree' &&
      path[1].isNotEmpty &&
      path[2] == 'document' &&
      path[3].isNotEmpty;

  static bool _isPrimaryMediaStoreAudio(List<String> path) =>
      path.length == 4 &&
      path[0] == 'external_primary' &&
      path[1] == 'audio' &&
      path[2] == 'media' &&
      RegExp(r'^[1-9][0-9]*$').hasMatch(path[3]);

  @override
  List<VideoFilter> getAllFilters() {
    return videoFiltersStore
        .findSync(db)
        .map((e) => VideoFilter.fromJson(e.value)..uuid = e.key)
        .toList();
  }

  @override
  List<SettingsValue> getAllSettings() {
    final personal = <SettingsValue>[];
    final device = <SettingsValue>[];
    void collect(StoreRef<String, Map<String, Object?>> store,
        {required bool readPersonal, required bool readDevice}) {
      for (final row in store.findSync(db)) {
        // Legacy rows can have a key different from their stored setting name.
        final name = row.value['name'] as String;
        final value = row.value['value'] as String;
        if (_deviceSettings.contains(name)) {
          if (readDevice && name != musicPublicDiscoverCacheSettingName) {
            device.add(SettingsValue(name, value));
          }
        } else if (readPersonal &&
            name != musicDiscoverCacheSettingName &&
            name != videoForYouCacheSettingName &&
            !name.startsWith(watchNotesSettingPrefix)) {
          personal.add(SettingsValue(name, value));
        }
      }
    }

    final shared = profileId == PersonProfile.defaultId;
    collect(settingsStore, readPersonal: true, readDevice: shared);
    if (!shared) {
      collect(_globalSettingsStore, readPersonal: false, readDevice: true);
    }
    return personal..addAll(device);
  }

  StoreRef<String, Map<String, Object?>> _settingsFor(String name) =>
      _deviceSettings.contains(name) ? _globalSettingsStore : settingsStore;

  void _checkServerOwner(Server server) {
    if (server.profileId != profileId) {
      throw StateError('Account belongs to a different profile');
    }
  }

  List<Server> _savedServers([DatabaseClient? client]) {
    final reader = client ?? db;
    return serversStore
        .findSync(reader)
        .map((record) => Server.fromJson(record.value))
        .where((server) => server.profileId == profileId)
        .map((server) => _withInstanceDecision(server, reader))
        .toList();
  }

  @override
  List<AppLog> getAppLogs() {
    return appLogsStore
        .findSync(db)
        .map((e) => AppLog.fromJson(e.value)..uuid = e.key)
        .toList();
  }

  @override
  DeArrowCache? getDeArrowCache(String videoId) {
    var v = deArrowCacheStore.record(videoId).getSync(db);

    return v != null ? DeArrowCache.fromJson(v) : null;
  }

  @override
  DownloadedVideo? getDownloadByVideoId(String videoId) {
    final value = downloadedVideosStore.record(videoId).getSync(db);
    return value == null ? null : _readDownload(videoId, value);
  }

  @override
  Stream<void> downloadChanges(String videoId) =>
      downloadedVideosStore.record(videoId).onSnapshot(db).map((_) {});

  @override
  HistoryVideoCache? getHistoryVideoByVideoId(String videoId) {
    final entries = [
      if (historyVideoCacheStore.record(videoId).getSync(db) case final row?)
        HistoryVideoCache.fromJson(row),
      for (final origin in PlaybackHistoryOrigin.values)
        if (getPlaybackHistoryVideo(origin, videoId) case final entry?) entry,
    ]..sort((a, b) => b.created.compareTo(a.created));
    return entries.firstOrNull;
  }

  @override
  HomeLayout getHomeLayout() {
    var findFirstSync = homeLayoutStore.findFirstSync(db);
    if (findFirstSync != null) {
      return HomeLayout.fromJson(findFirstSync.value);
    } else {
      return HomeLayout();
    }
  }

  List<SearchHistoryItem> _recentSearches(DatabaseClient client) =>
      searchHistoryStore
          .findSync(client)
          .map((row) => SearchHistoryItem.fromJson(row.value))
          .toList()
        ..sort((a, b) => b.time.compareTo(a.time));

  @override
  List<String> getSearchHistory() =>
      _recentSearches(db).map((row) => row.search).toList();

  @override
  Server? getServer(String key) {
    final saved = serversStore.record(key).getSync(db);
    if (saved != null) {
      final server = Server.fromJson(saved);
      if (server.profileId == profileId) {
        return _withInstanceDecision(server, db);
      }
    }
    // Exact account keys (including legacy URL keys) win. A URL that is not
    // itself an account key resolves only within this person, preferring the
    // selected account when several new accounts share an endpoint.
    final matches = _savedServers().where((server) => server.url == key);
    return matches.where((server) => server.inUse).firstOrNull ??
        matches.firstOrNull;
  }

  @override
  Future<List<Server>> getServers() async {
    return _savedServers();
  }

  @override
  Future<Server> getCurrentlySelectedServer() => _fixedProfileId == null
      ? forProfile(profileId).getCurrentlySelectedServer()
      : super.getCurrentlySelectedServer();

  @override
  SettingsValue? getSettings(String name) {
    var v = _settingsFor(name).record(name).getSync(db);
    return v != null ? SettingsValue.fromJson(v) : null;
  }

  @override
  Future<void> reloadExternalChanges() => _database.checkForChanges();

  @override
  Future<T> updateSettingAtomically<T>(
      String name, (String?, T) Function(String? current) update) async {
    await reloadExternalChanges();
    return _writeProfile((owner, txn) async {
      final record = owner._settingsFor(name).record(name);
      final previous = (await record.get(txn))?['value'] as String?;
      final (value, result) = update(previous);
      if (value != previous) {
        if (value == null) {
          await record.delete(txn);
        } else {
          await record.put(txn, SettingsValue(name, value).toJson());
        }
      }
      return result;
    });
  }

  @override
  Stream<SettingsValue?> watchSetting(String name) {
    final owner = forProfile(profileId);
    return owner._settingsFor(name).record(name).onSnapshot(owner.db).map(
        (record) =>
            record == null ? null : SettingsValue.fromJson(record.value));
  }

  @override
  double getVideoProgress(String videoId) {
    return getVideoPlaybackProgress(videoId).progress;
  }

  @override
  Progress getVideoPlaybackProgress(String videoId) {
    final value = progressStore.record(videoId).getSync(db);
    return value == null ? Progress(0, videoId) : Progress.fromJson(value);
  }

  @override
  List<Progress> getAllProgress() => progressStore
      .findSync(db)
      .map((record) => Progress.fromJson(record.value))
      .toList();

  @override
  List<HistoryVideoCache> getLocalHistory() {
    final entries = _historyByDate([
      historyVideoCacheStore,
      playbackHistoryStore(PlaybackHistoryOrigin.video),
    ])
      ..addAll(getPlaybackHistory(PlaybackHistoryOrigin.music));
    entries.sort((a, b) => b.created.compareTo(a.created));
    final ids = <String>{};
    return entries.where((entry) => ids.add(entry.videoId)).toList();
  }

  @override
  List<HistoryVideoCache> getPlaybackHistory(PlaybackHistoryOrigin origin) {
    if (origin != PlaybackHistoryOrigin.music) {
      return _historyByDate([playbackHistoryStore(origin)]);
    }
    final recent = <String, HistoryVideoCache>{};
    for (final event in getMusicListeningEvents()) {
      if (event.source == MusicListeningSource.device) continue;
      final newest = recent.putIfAbsent(event.trackId, () => event.entry);
      if (musicUploaderChannelId(newest.authorId, null) == null) {
        final uploader = musicUploaderChannelId(event.entry.authorId, null);
        if (uploader != null) newest.authorId = uploader;
      }
    }
    return recent.values.toList();
  }

  List<HistoryVideoCache> _historyByDate(
          List<StoreRef<String, Map<String, Object?>>> stores) =>
      [
        for (final store in stores)
          for (final record in store.findSync(db))
            HistoryVideoCache.fromJson(record.value),
      ]..sort((a, b) => b.created.compareTo(a.created));

  @override
  HistoryVideoCache? getPlaybackHistoryVideo(
      PlaybackHistoryOrigin origin, String videoId) {
    if (origin == PlaybackHistoryOrigin.music) {
      final entry = getMusicListeningEvents(trackId: videoId)
          .where((event) => event.source != MusicListeningSource.device)
          .firstOrNull
          ?.entry;
      return entry?..origin = origin;
    }
    final row = playbackHistoryStore(origin).record(videoId).getSync(db);
    return row == null
        ? null
        : (HistoryVideoCache.fromJson(row)..origin = origin);
  }

  @override
  Future<void> recordPlaybackHistory(
          PlaybackHistoryOrigin origin, HistoryVideoCache entry) =>
      beginPlaybackHistory(origin, entry.videoId).record(entry);

  @override
  PlaybackHistoryWrite beginPlaybackHistory(
          PlaybackHistoryOrigin origin, String videoId) =>
      _newHistoryWrite(origin, videoId,
          (owner, txn, entry, _, __, current) async {
        if (origin == PlaybackHistoryOrigin.music &&
            await owner._musicRecordingPausedIn(txn)) {
          return false;
        }
        if (!current()) return false;
        await owner
            .playbackHistoryStore(origin)
            .record(videoId)
            .put(txn, entry.toJson());
        return true;
      });

  PlaybackHistoryWrite _newHistoryWrite(
      PlaybackHistoryOrigin origin,
      String videoId,
      Future<bool> Function(SembastSqfDb, Transaction, HistoryVideoCache,
              PlaylistReference?, bool, bool Function())
          write,
      {bool notify = false,
      Future<bool> Function(
              SembastSqfDb, Transaction, Duration, bool Function())?
          writeListeningTime}) {
    final owner = forProfile(profileId);
    final pending = PlaybackHistoryWrite(owner.profileId, origin, videoId,
        (entry, playlist, trackElapsed, current) async {
      final stored = await owner._writeProfile((owner, txn) =>
          write(owner, txn, entry, playlist, trackElapsed, current));
      if (notify && stored) playbackHistoryRevision.value++;
      return stored;
    },
        storeListeningTime: writeListeningTime == null
            ? null
            : (elapsed, current) async {
                final stored = await owner._writeProfile((owner, txn) =>
                    writeListeningTime(owner, txn, elapsed, current));
                if (stored) playbackHistoryRevision.listeningTimeChanged();
              },
        onFinish: _pendingHistory.remove);
    _pendingHistory.add(pending);
    return pending;
  }

  @override
  bool get musicHistoryRecordingPaused =>
      getSettings(_musicHistoryRecordingPaused)?.value == 'true';

  Future<bool> _musicRecordingPausedIn(Transaction txn) async =>
      (await settingsStore
          .record(_musicHistoryRecordingPaused)
          .get(txn))?['value'] ==
      'true';

  @override
  Future<void> setMusicHistoryRecordingPaused(bool paused) async {
    final profile = forProfile(profileId);
    if (paused) {
      profile._cancelPendingHistory(origin: PlaybackHistoryOrigin.music);
    }
    await profile._writeProfile((owner, txn) async {
      final setting = SettingsValue(_musicHistoryRecordingPaused, '$paused');
      await owner.settingsStore.record(setting.name).put(txn, setting.toJson());
    });
    if (paused) {
      profile._cancelPendingHistory(origin: PlaybackHistoryOrigin.music);
    }
    musicHistoryPrivacyRevision.value++;
    playbackHistoryRevision.value++;
  }

  @override
  PlaybackHistoryWrite? beginMusicListening(String trackId) {
    if (musicHistoryRecordingPaused) return null;
    final eventId = const Uuid().v4();
    return _newHistoryWrite(
        PlaybackHistoryOrigin.music,
        trackId,
        (owner, txn, entry, playlist, trackElapsed, current) async {
          if (await owner._musicRecordingPausedIn(txn) || !current()) {
            return false;
          }
          final event = MusicListeningEvent(
            id: eventId,
            entry: entry,
            source: trackId.startsWith('device:')
                ? MusicListeningSource.device
                : entry.playedFromDownload
                    ? MusicListeningSource.download
                    : MusicListeningSource.catalog,
            playlist: playlist?.profileId == owner.profileId ? playlist : null,
            elapsed: trackElapsed ? Duration.zero : null,
          );
          await owner._musicListeningStore
              .record(event.id)
              .put(txn, event.toJson());
          return true;
        },
        notify: true,
        writeListeningTime: (owner, txn, elapsed, current) async {
          if (!current() || await owner._musicRecordingPausedIn(txn)) {
            return false;
          }
          final record = owner._musicListeningStore.record(eventId);
          final entry = await record.get(txn);
          final previous = entry?['elapsedMicroseconds'] as int?;
          final microseconds = elapsed.inMicroseconds;
          if (previous == null || previous >= microseconds || !current()) {
            return false;
          }
          await record.update(txn, {'elapsedMicroseconds': microseconds});
          return true;
        });
  }

  @override
  List<MusicListeningEvent> recentCatalogListens(int limit) {
    if (limit <= 0) return const [];
    final finder = Finder(
        filter: Filter.and([
          Filter.equals('source', MusicListeningSource.catalog.name),
          Filter.notEquals('isLegacy', true),
        ]),
        sortOrders: [SortOrder('playedAt', false), SortOrder(Field.key, false)],
        limit: limit);
    return [
      for (final row in _musicListeningStore.findSync(db, finder: finder))
        MusicListeningEvent.fromJson(row.value)
    ];
  }

  @override
  List<MusicListeningEvent> getMusicListeningEvents({String? trackId}) {
    final legacy = playbackHistoryStore(PlaybackHistoryOrigin.music);
    final previous = trackId == null
        ? legacy.findSync(db).map((row) => row.value)
        : [if (legacy.record(trackId).getSync(db) case final row?) row];
    final events = [
      for (final row in _musicListeningStore.findSync(db,
          finder: trackId == null
              ? null
              : Finder(filter: Filter.equals('trackId', trackId))))
        MusicListeningEvent.fromJson(row.value),
      for (final row in previous)
        MusicListeningEvent.legacy(HistoryVideoCache.fromJson(row)),
    ]..sort((a, b) {
        final dateOrder = b.playedAt.compareTo(a.playedAt);
        return dateOrder != 0 ? dateOrder : b.id.compareTo(a.id);
      });
    final confirmed = {
      for (final event in events)
        if (!event.isLegacy) (event.trackId, event.playedAt),
    };
    final seen = <String>{};
    return [
      for (final event in events)
        if ((!event.isLegacy ||
                !confirmed.contains((event.trackId, event.playedAt))) &&
            seen.add(event.id))
          event,
    ];
  }

  @override
  Future<int> mergeMusicListeningEvents(
      Iterable<MusicListeningEvent> events) async {
    final input = events.toList();
    if (input.isEmpty) return 0;
    final added = await _writeProfile((owner, txn) async {
      final store = owner._musicListeningStore;
      var count = 0;
      // A legacy snapshot can refer to a confirmed event in the same import.
      for (final event in [
        ...input.where((event) => !event.isLegacy),
        ...input.where((event) => event.isLegacy),
      ]) {
        final record = store.record(event.id);
        if (await record.exists(txn) ||
            (event.isLegacy && await owner._hasListeningAt(txn, event))) {
          continue;
        }
        await record.put(txn, owner._ownListeningEvent(event.toJson()));
        count++;
      }
      return count;
    });
    if (added > 0) playbackHistoryRevision.value++;
    return added;
  }

  Future<bool> _hasListeningAt(
      Transaction txn, MusicListeningEvent event) async {
    final previous = await playbackHistoryStore(PlaybackHistoryOrigin.music)
        .record(event.trackId)
        .get(txn);
    if (previous != null &&
        HistoryVideoCache.fromJson(previous).created.toUtc() ==
            event.playedAt) {
      return true;
    }
    return await _musicListeningStore.findFirst(txn,
            finder: Finder(
              filter: Filter.and([
                Filter.equals('trackId', event.trackId),
                Filter.equals('playedAt', event.playedAt.toIso8601String()),
              ]),
            )) !=
        null;
  }

  Map<String, dynamic> _ownListeningEvent(Map<String, dynamic> row) {
    final playlist = PlaylistReference.tryParse(row['playlist']);
    if (playlist == null || playlist.profileId == profileId) return row;
    final owned = {...row}..remove('playlist');
    if (playlist.kind != PlaylistSourceKind.account) {
      owned['playlist'] = {...playlist.toJson(), 'profileId': profileId};
    }
    return owned;
  }

  @override
  Future<void> removeMusicListeningTracks(Set<String>? trackIds) async {
    final ids = trackIds == null ? null : Set<String>.of(trackIds);
    if (ids?.isEmpty == true) return;
    if (ids == null) {
      _cancelPendingHistory(origin: PlaybackHistoryOrigin.music);
    } else {
      for (final id in ids) {
        _cancelPendingHistory(origin: PlaybackHistoryOrigin.music, videoId: id);
      }
    }
    await _writeProfile((owner, txn) async {
      final legacy = owner.playbackHistoryStore(PlaybackHistoryOrigin.music);
      if (ids == null) {
        await legacy.delete(txn);
        await owner._musicListeningStore.delete(txn);
      } else {
        await legacy.records(ids.toList()).delete(txn);
        await owner._musicListeningStore.delete(txn,
            finder: Finder(filter: Filter.inList('trackId', ids.toList())));
      }
    });
    playbackHistoryRevision.value++;
  }

  @override
  Future<void> removeMusicListeningEvents(
      Iterable<MusicListeningEvent> events) async {
    final selected = events.toList();
    if (selected.isEmpty) return;
    final changed = await _writeProfile((owner, txn) async {
      final legacy = owner.playbackHistoryStore(PlaybackHistoryOrigin.music);
      var changed = false;
      for (final event in selected) {
        final record = owner._musicListeningStore.record(event.id);
        final stored = await record.get(txn);
        if (stored != null &&
            stored['trackId'] == event.trackId &&
            stored['playedAt'] == event.playedAt.toIso8601String()) {
          await record.delete(txn);
          changed = true;
        } else if (!event.isLegacy) {
          continue;
        }

        // A recency record masked by this occurrence would otherwise reappear.
        final previous = legacy.record(event.trackId);
        final data = await previous.get(txn);
        if (data != null &&
            HistoryVideoCache.fromJson(data).created.toUtc() ==
                event.playedAt) {
          await previous.delete(txn);
          changed = true;
        }
      }
      return changed;
    });
    if (changed) playbackHistoryRevision.value++;
  }

  void _cancelPendingHistory({PlaybackHistoryOrigin? origin, String? videoId}) {
    final profile = profileId;
    for (final pending in _pendingHistory.toList()) {
      if (pending.profileId == profile &&
          (origin == null || pending.origin == origin) &&
          (videoId == null || pending.videoId == videoId)) {
        pending.cancel();
      }
    }
  }

  Future<void> _clearWatchCommentPages(DatabaseClient txn,
      {String? videoId, String? accountId}) async {
    final store = watchCommentPagesStore;
    if (videoId != null || accountId != null) {
      final header = await store.record('active').get(txn);
      if (videoId != null && header?['videoId'] != videoId) return;
      if (accountId != null &&
          WatchVideoAccount.tryParse(header?['account'])?.accountId !=
              accountId) {
        return;
      }
    }
    await store.delete(txn);
  }

  @override
  Future<void> deletePlaybackHistory(
      PlaybackHistoryOrigin origin, String videoId) {
    if (origin == PlaybackHistoryOrigin.music) {
      return removeMusicListeningTracks({videoId});
    }
    _cancelPendingHistory(origin: origin, videoId: videoId);
    return _writeProfile((owner, txn) async {
      await owner.playbackHistoryStore(origin).record(videoId).delete(txn);
      await owner._clearWatchCommentPages(txn, videoId: videoId);
    });
  }

  @override
  Future<void> clearPlaybackHistory(PlaybackHistoryOrigin origin) {
    if (origin == PlaybackHistoryOrigin.music) {
      return removeMusicListeningTracks(null);
    }
    _cancelPendingHistory(origin: origin);
    return _writeProfile((owner, txn) async {
      await owner.playbackHistoryStore(origin).delete(txn);
      await owner.settingsStore.record(videoForYouCacheSettingName).delete(txn);
      await owner._clearWatchCommentPages(txn);
    });
  }

  @override
  Future<void> deleteLocalHistory(String videoId) {
    if (_fixedProfileId == null) {
      return forProfile(profileId).deleteLocalHistory(videoId);
    }
    _cancelPendingHistory(videoId: videoId);
    Future<void> remove(Transaction txn) async {
      await ensureProfileExists(txn);
      await historyVideoCacheStore.record(videoId).delete(txn);
      await _clearWatchCommentPages(txn, videoId: videoId);
      for (final origin in PlaybackHistoryOrigin.values) {
        await playbackHistoryStore(origin).record(videoId).delete(txn);
      }
      await _musicListeningStore.delete(txn,
          finder: Finder(filter: Filter.equals('trackId', videoId)));
      await progressStore.record(videoId).delete(txn);
      await PlaybackSync.forDatabase(this)?.resetWatch(txn, videoId: videoId);
      await stringMapStoreFactory
          .store('watchState:$profileId')
          .record(videoId)
          .delete(txn);
      for (final name in ['watchMembership', 'watchOutbox']) {
        await stringMapStoreFactory.store('$name:$profileId').delete(txn,
            finder: Finder(filter: Filter.equals('videoId', videoId)));
      }
      // Remove the deleted video from any saved playback session as well.
      await settingsStore.record(playbackSessionSetting).delete(txn);
      await settingsStore.record(suspendedMusicSessionSetting).delete(txn);
      await _resetPlaylistProgress(txn, videoId: videoId);
    }

    return playbackSessionPersistence.reset(() => db.transaction(remove));
  }

  @override
  Future<void> clearLocalHistory() {
    if (_fixedProfileId == null) {
      return forProfile(profileId).clearLocalHistory();
    }
    _cancelPendingHistory();
    Future<void> remove(Transaction txn) async {
      await ensureProfileExists(txn);
      await historyVideoCacheStore.delete(txn);
      await settingsStore.record(videoForYouCacheSettingName).delete(txn);
      await _clearWatchCommentPages(txn);
      for (final origin in PlaybackHistoryOrigin.values) {
        await playbackHistoryStore(origin).delete(txn);
      }
      await _musicListeningStore.delete(txn);
      await progressStore.delete(txn);
      await PlaybackSync.forDatabase(this)?.resetWatch(txn);
      for (final name in ['watchState', 'watchMembership', 'watchOutbox']) {
        await stringMapStoreFactory.store('$name:$profileId').delete(txn);
      }
      await settingsStore.record(playbackSessionSetting).delete(txn);
      await settingsStore.record(suspendedMusicSessionSetting).delete(txn);
      await _resetPlaylistProgress(txn);
    }

    return playbackSessionPersistence.reset(() => db.transaction(remove));
  }

  Future<void> _resetPlaylistProgress(DatabaseClient txn,
      {String? videoId}) async {
    final record = settingsStore.record(playlistProgressSettingName);
    final stored = await record.get(txn);
    await record.put(
        txn,
        SettingsValue(
                playlistProgressSettingName,
                resetPlaylistProgress(stored?['value'] as String?,
                    videoId: videoId))
            .toJson());
  }

  static const _fullBackupStores = [
    'settings',
    'serviers',
    'homeLayout',
    'searchHistory',
    'videoFilters',
    'historyVideoCache',
    'videoPlaybackHistory',
    'musicPlaybackHistory',
    _musicListeningEvents,
    'progress',
    'offline_subscriptions',
    _subscriptionGroups,
    _authoredMusicLyrics,
    'watchState',
  ];
  static const _fullBackupDeviceSettings = {musicLibraryGridViewSettingName};
  static const _nonportableProfileSettings = {
    appUpdateChecksSettingName,
    appUpdateStatusSettingName,
    musicDiscoverCacheSettingName,
    videoForYouCacheSettingName,
    preloadPausedMusicSettingName,
    preloadPausedVideoSettingName,
    playbackSessionSetting,
    suspendedMusicSessionSetting,
    'podcast-downloads-v1',
    'downloads-paused',
  };
  static final _backupProfileId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final _backupHeaderName = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
  static final _backupHeaderControl = RegExp(r'[\x00-\x1f\x7f]');
  static const _instanceChoicePrefix = '@profile:';

  static StoreRef<Object, Map<String, Object?>> _fullBackupStore(
      String profile, String name) {
    final store = name == 'watchState'
        ? 'watchState:$profile'
        : _profileStoreName(name, profile);
    return name == 'homeLayout'
        ? intMapStoreFactory.store(store)
        : stringMapStoreFactory.store(store);
  }

  bool _fullBackupProfileSetting(String name) =>
      !_deviceSettings.contains(name) &&
      !_nonportableProfileSettings.contains(name);

  Future<FullBackup> exportFullBackup() async {
    if (_fixedProfileId != null) {
      throw StateError('Open a full backup from the active profile selector.');
    }
    await _initializeProfiles();
    return db.transaction((txn) async {
      final profiles = await _profilesStore.find(txn);
      final active = await _profileStateStore.record('active').get(txn);
      final snapshots = <Map<String, Object?>>[];
      for (final profile in profiles) {
        final stores = <String, Object?>{};
        for (final name in _fullBackupStores) {
          final rows = await _fullBackupStore(profile.key, name).find(txn);
          stores[name] = [
            for (final row in rows)
              if (name != 'settings' ||
                  _fullBackupProfileSetting(row.key as String))
                {'key': row.key, 'value': row.value},
          ];
        }
        snapshots.add({...profile.value, 'stores': stores});
      }
      return FullBackup.fromPayload({
        'activeProfileId': active?['id'],
        'profiles': snapshots,
        'deviceSettings': [
          for (final row in await _globalSettingsStore.find(txn))
            if (_fullBackupDeviceSettings.contains(row.key))
              {'key': row.key, 'value': row.value},
        ],
      });
    });
  }

  Future<FullBackupRestoreResult> restoreFullBackup(FullBackup backup) async {
    if (_fixedProfileId != null) {
      throw StateError('Open a full backup from the active profile selector.');
    }
    final rawProfiles = backup.payload['profiles'];
    if (rawProfiles is! List ||
        rawProfiles.isEmpty ||
        rawProfiles.length > 1000) {
      throw const FormatException('Invalid full backup profiles.');
    }
    final profiles = <String, (String, Map<String, Object?>)>{};
    for (final profile in rawProfiles) {
      if (profile
          case {
            'id': final String id,
            'name': final String name,
            'stores': final Map<String, Object?> stores,
          }
          when _backupProfileId.hasMatch(id) &&
              !_unknownFullBackupStore(stores) &&
              !profiles.containsKey(id)) {
        profiles[id] = (_profileName(name), stores);
      } else {
        throw const FormatException('Invalid full backup profile.');
      }
    }
    if (!profiles.containsKey(backup.activeProfileId)) {
      throw const FormatException('Invalid full backup selection.');
    }
    await _initializeProfiles();
    final profileIds = await db.transaction((txn) async {
      final occupied = {
        for (final row in await _profilesStore.find(txn)) row.key,
        ...profiles.keys,
      };
      final ids = <String, String>{};
      for (final id in profiles.keys) {
        if (!await _profilesStore.record(id).exists(txn)) {
          ids[id] = id;
          continue;
        }
        String replacement;
        do {
          replacement = const Uuid().v4();
        } while (!occupied.add(replacement));
        ids[id] = replacement;
      }
      for (final entry in profiles.entries) {
        final (name, stores) = entry.value;
        final id = ids[entry.key]!;
        await _profilesStore
            .record(id)
            .put(txn, PersonProfile(id: id, name: name).toJson());
        final settings = _fullBackupStore(id, 'settings');
        for (final store in stores.entries) {
          final rows = _fullBackupRows(store.value,
              integerKey: store.key == 'homeLayout');
          final target = _fullBackupStore(id, store.key);
          var selected = false;
          var latestWatchRevision = 0;
          for (final (key, value) in rows) {
            if (store.key == 'settings') {
              final setting = _readFullBackupSetting(key, value);
              if (!_fullBackupProfileSetting(setting.name)) continue;
              final rebound = _rebindFullBackupReference(setting.name, ids);
              await settings.record(rebound).put(
                  txn,
                  SettingsValue(
                          rebound, _rebindFullBackupSetting(setting.value, ids))
                      .toJson());
            } else if (store.key == 'serviers') {
              final account = _readFullBackupAccount(key, value, entry.key);
              if (account.inUse && selected) {
                throw const FormatException(
                    'A backup profile has multiple selected instances.');
              }
              selected = selected || account.inUse;
              // An imported profile has no native media-companion grants.
              await target.record(key).put(
                  txn,
                  account.copyWith(
                      profileId: id, mediaCompanionOrigins: []).toJson());
            } else {
              final rebound =
                  _rebindFullBackupValue(value, ids) as Map<String, Object?>;
              _validateFullBackupRecord(store.key, key, rebound);
              await target.record(key).put(txn, rebound);
              if (rebound['revision'] case final int revision
                  when store.key == 'watchState') {
                latestWatchRevision = max(latestWatchRevision, revision);
              }
            }
          }
          if (latestWatchRevision > 0) {
            await stringMapStoreFactory
                .store('watchSync:$id')
                .record('playback-revision')
                .put(txn, {'value': latestWatchRevision});
          }
        }
        await settings.record(restoredLibrarySettingName).put(
            txn, SettingsValue(restoredLibrarySettingName, 'true').toJson());
      }
      for (final (key, value)
          in _fullBackupRows(backup.payload['deviceSettings'] ?? const [])) {
        final setting = _readFullBackupSetting(key, value);
        if (!_fullBackupDeviceSettings.contains(setting.name)) continue;
        if (setting.value != 'true' && setting.value != 'false') {
          throw const FormatException('Invalid full backup device preference.');
        }
        final record = _globalSettingsStore.record(setting.name);
        if (!await record.exists(txn)) {
          await record.put(txn, setting.toJson());
        }
      }
      return ids;
    });
    return (
      activeProfileId: profileIds[backup.activeProfileId]!,
      profileIds: Map<String, String>.unmodifiable(profileIds),
    );
  }

  static bool _unknownFullBackupStore(Map<String, Object?> stores) =>
      stores.keys.any((key) => !_fullBackupStores.contains(key));

  static List<(Object, Map<String, Object?>)> _fullBackupRows(Object? input,
      {bool integerKey = false}) {
    if (input is! List || input.length > 50000) {
      throw const FormatException('Invalid full backup entries.');
    }
    final entries = <(Object, Map<String, Object?>)>[];
    final seen = <Object>{};
    for (final row in input) {
      if (row
          case {
            'key': final Object key,
            'value': final Map<String, Object?> value
          }
          when (integerKey
                  ? key is int && key == singleId
                  : key is String && key.isNotEmpty && key.length <= 16384) &&
              seen.add(key)) {
        entries.add((key, value));
      } else {
        throw const FormatException('Invalid full backup entry.');
      }
    }
    return entries;
  }

  static SettingsValue _readFullBackupSetting(
      Object key, Map<String, Object?> value) {
    final name = value['name'];
    final stored = value['value'];
    if (name is! String || name != key || stored is! String) {
      throw const FormatException('Invalid full backup setting.');
    }
    final setting = SettingsValue(name, stored);
    // Keep full backup imports within the same numeric bounds as preferences.
    const numericPreferences = {
      playerRepeat,
      searchHistoryLimitSettingName,
      skipStepSettingName,
      subtitleSizeSettingName,
    };
    if (numericPreferences.contains(name) &&
            !UserBackup.validSetting(setting) ||
        name == backgroundCheckFrequency && ((int.tryParse(stored) ?? 0) < 1)) {
      throw const FormatException('Invalid full backup preference value.');
    }
    return setting;
  }

  static void _validateFullBackupRecord(
      String store, Object key, Map<String, Object?> value) {
    try {
      if (store == 'homeLayout') {
        HomeLayout.fromJson(value);
        return;
      }
      final storedKey = switch (store) {
        'videoFilters' => VideoFilter.fromJson(value).uuid,
        'historyVideoCache' ||
        'videoPlaybackHistory' ||
        'musicPlaybackHistory' =>
          HistoryVideoCache.fromJson(value).videoId,
        _musicListeningEvents => MusicListeningEvent.fromJson(value).id,
        'progress' => Progress.fromJson(value).videoId,
        'offline_subscriptions' =>
          OfflineSubscription.fromJson(value).channelId,
        _subscriptionGroups =>
          SubscriptionGroup.fromJson(key as String, value).id,
        'watchState' => WatchStatus.fromJson(value).revision >= 0 &&
                (value['revision'] == null ||
                    value['revision'] is int &&
                        (value['revision'] as int) <= 1000000000000000)
            ? key
            : null,
        'searchHistory' => SearchHistoryItem.fromJson(value).search,
        _ => key,
      };
      if (storedKey == key) return;
    } catch (_) {
      // Decoder errors can contain portions of the imported data.
    }
    throw const FormatException('Invalid full backup library record.');
  }

  static Server _readFullBackupAccount(
      Object key, Map<String, Object?> value, String originalOwner) {
    late final Server account;
    try {
      account = Server.fromJson(value);
    } catch (_) {
      throw const FormatException('Invalid full backup instance.');
    }
    final uri = Uri.tryParse(account.url);
    if (account.profileId != originalOwner ||
        account.accountId != key ||
        account.url.length > 4096 ||
        uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !_validBackupCookieOrToken(account.authToken) ||
        !_validBackupCookieOrToken(account.sidCookie) ||
        account.customHeaders.length > 64 ||
        account.customHeaders.entries.any((header) =>
            header.key.length > 128 ||
            !_backupHeaderName.hasMatch(header.key) ||
            !_validBackupCookieOrToken(header.value))) {
      throw const FormatException('Invalid full backup instance.');
    }
    return account;
  }

  static bool _validBackupCookieOrToken(String? value) =>
      value == null ||
      (value.length <= 16384 && !_backupHeaderControl.hasMatch(value));

  static String _rebindFullBackupSetting(
      String value, Map<String, String> profiles) {
    if (value.startsWith('{') || value.startsWith('[')) {
      try {
        final decoded = jsonDecode(value);
        return jsonEncode(_rebindFullBackupValue(decoded, profiles));
      } on FormatException {
        // Some settings are free-form text, including text that starts with
        // a bracket rather than a serialized value.
      }
    }
    return _rebindFullBackupReference(value, profiles);
  }

  static Object? _rebindFullBackupValue(
          Object? value, Map<String, String> profiles) =>
      switch (value) {
        Map<String, Object?> map => {
            for (final field in map.entries)
              _rebindFullBackupReference(field.key, profiles):
                  _rebindFullBackupField(field.key, field.value, profiles),
          },
        List items => [
            for (final item in items) _rebindFullBackupValue(item, profiles)
          ],
        String text => _rebindFullBackupReference(text, profiles),
        _ => value,
      };

  static Object? _rebindFullBackupField(
      String key, Object? value, Map<String, String> profiles) {
    if ((key == 'profileId' || key == 'ownerProfileId') && value is String) {
      return profiles[value] ?? 'unrestored:$value';
    }
    if (key == 'watchSource' || key == 'source' || key == 'account') {
      if (WatchVideoAccount.tryParse(value) case final source?) {
        final profile = source.profileId;
        return [
          profiles[profile] ?? 'unrestored:$profile',
          ...source.toJson().skip(1),
        ];
      }
    }
    return _rebindFullBackupValue(value, profiles);
  }

  static String _rebindFullBackupReference(
      String value, Map<String, String> profiles) {
    if (value.startsWith(_instanceChoicePrefix) && value.length <= 16384) {
      try {
        final pair = jsonDecode(utf8.decode(
            base64Url.decode(value.substring(_instanceChoicePrefix.length))));
        if (pair case [final String profile, final String account]) {
          final owner = profiles[profile];
          if (owner == null) return '';
          return '$_instanceChoicePrefix${base64Url.encode(utf8.encode(jsonEncode([
                owner,
                account
              ])))}';
        }
      } on FormatException {
        return value;
      }
    }
    const sortPrefix = 'music-collection-playlist-order:';
    final prefix = value.startsWith(sortPrefix) ? sortPrefix : '';
    final reference = value.substring(prefix.length);
    if (reference.startsWith('["') && reference.length <= 16384) {
      try {
        final decoded = jsonDecode(reference);
        if (decoded
            case [
              final String kind,
              final String profile,
              final String playlist,
              final String? account,
              final String? origin,
            ]
            when PlaylistSourceKind.values
                .any((source) => source.name == kind)) {
          return '$prefix${jsonEncode([
                kind,
                profiles[profile] ?? '',
                playlist,
                account,
                origin,
              ])}';
        }
      } on FormatException {
        return value;
      }
    }
    return value;
  }

  @override
  Future<UserBackup> exportBackup() async {
    if (_fixedProfileId == null) return forProfile(profileId).exportBackup();
    return UserBackup.parse(jsonEncode({
      'format': 'videre',
      'version': 1,
      'settings': getAllSettings()
          .where(UserBackup.validSetting)
          .map((setting) => setting.toJson())
          .toList(),
      'subscriptions':
          (await getOfflineSubscriptions()).map((sub) => sub.toJson()).toList(),
      'filters': getAllFilters()
          .map((filter) => {...filter.toJson(), 'uuid': filter.uuid})
          .toList(),
      'progress':
          getAllProgress().map((progress) => progress.toJson()).toList(),
      'history':
          historyVideoCacheStore.findSync(db).map((r) => r.value).toList(),
      for (final origin in PlaybackHistoryOrigin.values)
        '${origin.name}History': playbackHistoryStore(origin)
            .findSync(db)
            .map((r) => r.value)
            .toList(),
      _musicListeningEvents:
          _musicListeningStore.findSync(db).map((r) => r.value).toList(),
      'playlists':
          jsonDecode(getSettings(localPlaylistsSetting)?.value ?? '[]'),
      'savedPlaylists': [
        for (final saved in SavedPlaylist.decodeLibrary(
            getSettings(playlistLibrarySettingName)?.value, profileId))
          if (saved.reference.kind == PlaylistSourceKind.public)
            UserBackup.portablePlaylist(saved),
      ],
      'watchState': stringMapStoreFactory
          .store('watchState:$profileId')
          .findSync(db)
          .map((record) => {...record.value, 'videoId': record.key})
          .toList(),
    }));
  }

  @override
  Future<void> restoreBackup(UserBackup backup, {bool replace = false}) async {
    if (_fixedProfileId == null) {
      return forProfile(profileId).restoreBackup(backup, replace: replace);
    }
    if (replace && !backup.subscriptionsOnly) _cancelPendingHistory();
    final stores = {
      'settings': settingsStore,
      'subscriptions': offlineSubscriptions,
      'filters': videoFiltersStore,
      'progress': progressStore,
      'history': historyVideoCacheStore,
      for (final origin in PlaybackHistoryOrigin.values)
        '${origin.name}History': playbackHistoryStore(origin),
      _musicListeningEvents: _musicListeningStore,
    };
    const keys = {
      'settings': 'name',
      'subscriptions': 'channelId',
      'filters': 'uuid',
      'progress': 'videoId',
      'history': 'videoId',
      'videoHistory': 'videoId',
      'musicHistory': 'videoId',
      _musicListeningEvents: 'id',
    };
    // Commit the library together; a failed restore must leave the old data usable.
    Future<void> restore(Transaction txn) async {
      await ensureProfileExists(txn);
      final incomingSettingNames =
          backup.sections['settings']!.map((row) => row['name']).toSet();
      for (final entry in stores.entries) {
        if (backup.subscriptionsOnly && entry.key != 'subscriptions') continue;
        if (replace) {
          if (entry.key == 'settings') {
            for (final setting
                in getAllSettings().where(UserBackup.validSetting)) {
              if (_deviceSettings.contains(setting.name)) continue;
              if (!incomingSettingNames.contains(setting.name) &&
                  (setting.name == useSponsorBlockSettingName ||
                      setting.name == useReturnYoutubeDislikeSettingName ||
                      (!incomingSettingNames
                              .contains(useSponsorBlockSettingName) &&
                          setting.name.startsWith(sponsorBlockPrefix)))) {
                continue;
              }
              await settingsStore.record(setting.name).delete(txn);
            }
          } else {
            await entry.value.delete(txn);
          }
        }
        for (final row in backup.sections[entry.key]!) {
          final key = row[keys[entry.key]] as String;
          // Portable libraries never reconfigure another person's/device's
          // network security, storage grants or platform selection.
          if (entry.key == 'settings' && _deviceSettings.contains(key)) {
            continue;
          }
          if (!replace &&
              entry.key == 'settings' &&
              key == 'music-library-v1') {
            final existing = await settingsStore.record(key).get(txn);
            if (existing != null) {
              final merged = UserBackup.mergeMusicLibrary(
                  existing['value'] as String, row['value'] as String);
              await settingsStore
                  .record(key)
                  .put(txn, SettingsValue(key, merged).toJson());
              continue;
            }
          }
          if (!replace && await entry.value.record(key).exists(txn)) continue;
          if (entry.key == 'settings' && key == musicLayoutSettingName) {
            final layout = MusicLayout.decode(row['value'] as String)
                .forPortableProfile(profileId);
            await settingsStore
                .record(key)
                .put(txn, SettingsValue(key, layout.encode()).toJson());
            continue;
          }
          await entry.value.record(key).put(
              txn,
              entry.key == _musicListeningEvents
                  ? _ownListeningEvent(row)
                  : row);
        }
      }
      if (!backup.subscriptionsOnly) {
        final watchedStore =
            stringMapStoreFactory.store('watchState:$profileId');
        final outboxStore =
            stringMapStoreFactory.store('watchOutbox:$profileId');
        final oldWatched = {
          for (final row in await watchedStore.find(txn)) row.key: row.value
        };
        final playbackSequence = stringMapStoreFactory
            .store('watchSync:$profileId')
            .record('playback-revision');
        var playbackRevision =
            (await playbackSequence.get(txn))?['value'] as int? ?? 0;
        if (replace) {
          await watchedStore.delete(txn);
          await outboxStore.delete(txn);
        }
        for (final row
            in backup.sections['watchState'] ?? <Map<String, dynamic>>[]) {
          final videoId = row['videoId'] as String;
          final previous = oldWatched[videoId];
          if (!replace && previous != null) continue;
          // Clearing history removes the video's row but not the profile's
          // sequence. Imported state must not revive an old callback revision.
          playbackRevision =
              max(playbackRevision, previous?['revision'] as int? ?? 0) + 1;
          await watchedStore
              .record(videoId)
              .put(txn, {...row, 'revision': playbackRevision});
          // Imported library state is local. Cancel superseded intents rather
          // than uploading the imported data to any saved account.
          if (!replace) {
            await outboxStore.delete(txn,
                finder: Finder(filter: Filter.equals('videoId', videoId)));
          }
        }
        await playbackSequence.put(txn, {'value': playbackRevision});
        final playlistRecord = settingsStore.record(localPlaylistsSetting);
        final old = replace
            ? const <Playlist>[]
            : _decodeLocalPlaylists(
                (await playlistRecord.get(txn))?['value'] as String?);
        final lists = {
          for (final playlist in old)
            playlist.playlistId: normalizeLocalPlaylistEntries(playlist),
        };
        final incoming =
            _decodeLocalPlaylists(jsonEncode(backup.sections['playlists']));
        for (final playlist in incoming) {
          final existing = lists[playlist.playlistId];
          final merged = existing == null
              ? playlist
              : mergeLocalPlaylistEntries(existing, playlist,
                  backup.unidentifiedPlaylistEntries(playlist.playlistId));
          if (merged.videos.length > UserBackup.maxLocalPlaylistVideos) {
            throw const FormatException(
                'Merging would put more than 10,000 videos in a local playlist.');
          }
          lists[playlist.playlistId] = merged;
        }
        await playlistRecord.put(
            txn, _encodedLocalPlaylists(lists.values).toJson());
        if (replace) {
          final deleted = settingsStore.record(deletedMusicPlaylistsSetting);
          final stored = (await deleted.get(txn))?['value'] as String?;
          for (final entry in DeletedMusicPlaylist.decode(stored)) {
            final id = entry.playlist.playlistId;
            if (!lists.containsKey(id) && MusicPlaylistCovers.supports(id)) {
              await settingsStore
                  .record(MusicPlaylistCovers.settingName(id))
                  .delete(txn);
            }
          }
          await deleted.delete(txn);
        }
        final storedBookmarks =
            await settingsStore.record(playlistLibrarySettingName).get(txn);
        final bookmarks = <String, SavedPlaylist>{
          for (final saved in SavedPlaylist.decodeLibrary(
              storedBookmarks?['value'] as String?, profileId))
            if (!replace || saved.reference.kind == PlaylistSourceKind.account)
              saved.reference.key: saved,
        };
        for (final row in backup.sections['savedPlaylists'] ??
            const <Map<String, dynamic>>[]) {
          final saved = SavedPlaylist.tryParse({
            ...row,
            'reference': PlaylistReference(
              kind: PlaylistSourceKind.public,
              playlistId: row['playlistId'] as String,
              profileId: profileId,
            ).toJson(),
          });
          if (saved == null) {
            throw const FormatException('Invalid saved playlist.');
          }
          bookmarks.putIfAbsent(saved.reference.key, () => saved);
        }
        final bookmarkValue = jsonEncode({
          'version': 1,
          'entries': bookmarks.values.map((saved) => saved.toJson()).toList(),
        });
        if (bookmarks.length > playlistLibraryMaximumEntries ||
            utf8.encode(bookmarkValue).length > playlistLibraryMaximumBytes) {
          throw const FormatException('The saved playlist library is full.');
        }
        await settingsStore.record(playlistLibrarySettingName).put(txn,
            SettingsValue(playlistLibrarySettingName, bookmarkValue).toJson());
        await settingsStore.record(playbackSessionSetting).delete(txn);
        await settingsStore.record(suspendedMusicSessionSetting).delete(txn);
        if (replace) {
          await _clearWatchCommentPages(txn);
          await _resetPlaylistProgress(txn);
        }
      }
      await settingsStore
          .record(restoredLibrarySettingName)
          .put(txn, SettingsValue(restoredLibrarySettingName, 'true').toJson());
    }

    if (backup.subscriptionsOnly) {
      await db.transaction(restore);
    } else {
      await playbackSessionPersistence.reset(() => db.transaction(restore));
    }
    PlaylistLibraryService.notifyProfileChanged(this, profileId);
    playbackHistoryRevision.value++;
  }

  @override
  Future<void> insertLogs(AppLog log) async {
    log.uuid = await appLogsStore.add(db, log.toJson());
    if (_logCleanup[_database] == null &&
        appLogsStore.countSync(_database) > maxLogs) {
      _logCleanup[_database] = Timer(const Duration(seconds: 5), () {
        _logCleanup[_database] = null;
        unawaited(cleanOldLogs());
      });
    }
  }

  @override
  Future<void> saveFilter(VideoFilter filter) async {
    if (filter.uuid == VideoFilter(value: "").uuid) {
      // generate new id
      filter.uuid = const Uuid().v4();
    }
    await _writeProfile((owner, txn) =>
        owner.videoFiltersStore.record(filter.uuid).put(txn, filter.toJson()));
  }

  @override
  saveProgress(Progress progress) async {
    if (_fixedProfileId == null) {
      return forProfile(profileId).saveProgress(progress);
    }
    // Compare and write together so overlapping playback/seek updates cannot
    // lose a visible progress or watched-status transition.
    final displayChanged = await db.transaction((txn) async {
      await ensureProfileExists(txn);
      final record = progressStore.record(progress.videoId);
      final previous = await record.get(txn);
      await record.put(txn, progress.toJson());
      return progressDisplayChanged(
          previous == null ? null : Progress.fromJson(previous), progress);
    });
    if (displayChanged) {
      playbackHistoryRevision.value++;
    }
  }

  @override
  Future<void> saveSetting(SettingsValue setting) => saveSettings([setting]);

  @override
  Future<void> saveSettings(List<SettingsValue> settings) async {
    await _writeProfile((owner, txn) async {
      for (final setting in settings) {
        await owner
            ._settingsFor(setting.name)
            .record(setting.name)
            .put(txn, setting.toJson());
      }
    });
  }

  @override
  Future<void> upsertDeArrowCache(DeArrowCache cache) async {
    await deArrowCacheStore.record(cache.videoId).put(db, cache.toJson());
  }

  @override
  Future<DownloadedVideo?> bindQueuedDownloadAccount(
          DownloadedVideo job, String accountId) =>
      _writeProfile((owner, txn) async {
        final record = owner.downloadedVideosStore.record(job.videoId);
        final saved = await record.get(txn);
        if (saved == null || job.profileId != owner.profileId) return null;
        final current = owner._readDownload(job.videoId, saved);
        if (current.accountId != null ||
            current.notificationTicket != job.notificationTicket ||
            current.downloadComplete ||
            current.downloadFailed ||
            current.authenticationRequired) {
          return null;
        }
        await record.update(txn, {'accountId': accountId});
        return current.copyWith(accountId: accountId);
      });

  @override
  Future<void> markDownloadFileMissing(DownloadedVideo expected) =>
      _writeProfile((owner, txn) async {
        if (expected.profileId != owner.profileId) return;
        final record = owner.downloadedVideosStore.record(expected.videoId);
        final row = await record.get(txn);
        if (row == null ||
            expected.reconcileSavedChapters(
                    owner._readDownload(expected.videoId, row)) ==
                null) {
          return;
        }
        await record.update(txn, expected.missingFileUpdate);
      });

  @override
  Future<void> upsertDownload(DownloadedVideo vid) async {
    if (vid.profileId != profileId) {
      throw StateError('Download belongs to a different profile');
    }
    await _writeProfile((owner, txn) async {
      final record = owner.downloadedVideosStore.record(vid.videoId);
      final previous = await record.get(txn);
      final saved =
          previous == null ? null : owner._readDownload(vid.videoId, previous);
      final adoptedSnapshot = previous != null &&
          previous['notificationTicket'] is String &&
          vid.notificationTicket == null &&
          IDbClient.isSameAudioDownloadJob(saved!, vid);
      final previousChapters = previous?['chapters'];
      final preserveChapters = previousChapters is List &&
          vid.canBackfillChapters &&
          vid.hasSameChapterSource(saved!);
      if (!vid.downloadComplete) {
        // Retries can reuse the file location. Their successful publication dates the new copy.
        vid = vid.copyWith(
            completedAt: null, providerAddedAt: null, estimatedAddedAt: null);
      } else if (saved != null &&
          saved.downloadComplete &&
          IDbClient.isSameAudioDownloadJob(vid, saved) &&
          (vid.notificationTicket == null ||
              saved.notificationTicket == vid.notificationTicket)) {
        final completedAt = saved.completedAt ?? vid.completedAt;
        vid = vid.copyWith(
          completedAt: completedAt,
          providerAddedAt: completedAt == null
              ? saved.providerAddedAt ?? vid.providerAddedAt
              : null,
          estimatedAddedAt: completedAt == null
              ? saved.estimatedAddedAt ?? vid.estimatedAddedAt
              : null,
        );
      }
      // Transfers save job snapshots that may predate an ownership change.
      await record.put(txn, {
        ...vid.toJson(),
        if (preserveChapters) 'chapters': previousChapters,
        if (adoptedSnapshot) ...{
          'notificationTicket': previous['notificationTicket'],
          if (previous['musicMetadata'] != null)
            'musicMetadata': previous['musicMetadata'],
        },
        if (previous?[_playlistOnlyField] == true) _playlistOnlyField: true,
      });
    });
  }

  @override
  Future<DateTime?> backfillMusicDownloadDate(
          DownloadedVideo expected, DateTime date,
          {bool fromProvider = false}) =>
      _writeProfile((owner, txn) async {
        if (expected.profileId != owner.profileId ||
            date.millisecondsSinceEpoch <= 0) {
          return null;
        }
        final record = owner.downloadedVideosStore.record(expected.videoId);
        final previous = await record.get(txn);
        if (previous == null) return null;
        final current = owner._readDownload(expected.videoId, previous);
        if (!current.downloadComplete ||
            current.downloadFailed ||
            current.authenticationRequired ||
            current.storageFailed ||
            current.completedAt != null ||
            !current.hasSameMusicSource(expected)) {
          return null;
        }
        if (current.providerAddedAt != null) {
          return fromProvider ? current.providerAddedAt : null;
        }
        if (!fromProvider && current.estimatedAddedAt != null) {
          return current.estimatedAddedAt;
        }
        final utc = date.toUtc();
        await record.update(txn, {
          fromProvider ? 'providerAddedAt' : 'estimatedAddedAt':
              utc.toIso8601String()
        });
        return utc;
      });

  @override
  Future<void> backfillDownloadChapters(
          DownloadedVideo expected, List<VideoChapter> chapters) =>
      _writeProfile((owner, txn) async {
        if (chapters.isEmpty || expected.profileId != owner.profileId) return;
        final record = owner.downloadedVideosStore.record(expected.videoId);
        final previous = await record.get(txn);
        if (previous == null) return;
        final current = DownloadedVideo.fromJson(previous);
        if (!current.canBackfillChapters ||
            !current.hasSameChapterSource(expected)) {
          return;
        }
        await record
            .update(txn, {'chapters': VideoChapter.writeList(chapters)});
      });

  @override
  bool isPlaylistOwnedMusicDownload(String videoId) {
    final download = downloadedVideosStore.record(videoId).getSync(db);
    return download?[_playlistOnlyField] == true;
  }

  @override
  Set<String> getPlaylistOwnedMusicDownloadIds() => downloadedVideosStore
      .findKeysSync(db,
          finder: Finder(filter: Filter.equals(_playlistOnlyField, true)))
      .toSet();

  @override
  Future<bool> insertPlaylistOwnedMusicDownload(DownloadedVideo video) =>
      _writeProfile((owner, txn) async {
        if (video.profileId != owner.profileId || !video.audioOnly) {
          throw StateError('Invalid playlist music download');
        }
        final record = owner.downloadedVideosStore.record(video.videoId);
        if (await record.exists(txn)) return false;
        await record.put(txn, {...video.toJson(), _playlistOnlyField: true});
        return true;
      });

  @override
  Future<bool> makeMusicDownloadExplicit(String videoId) =>
      _writeProfile((owner, txn) async {
        final record = owner.downloadedVideosStore.record(videoId);
        final previous = await record.get(txn);
        if (previous == null || previous[_playlistOnlyField] != true) {
          return false;
        }
        await record.put(txn, {...previous, _playlistOnlyField: false});
        return true;
      });

  @override
  Future<bool> adoptMusicDownload(DownloadedVideo expected, MusicMetadata music,
          {String? notificationTicket}) =>
      _writeProfile((owner, txn) async {
        final record = owner.downloadedVideosStore.record(expected.videoId);
        final previous = await record.get(txn);
        if (previous == null || owner.profileId != expected.profileId) {
          return false;
        }
        final current = DownloadedVideo.fromJson(previous);
        if (!IDbClient.isSameAudioDownloadJob(expected, current)) return false;
        final needsLabels = current.musicMetadata == null;
        final promote = previous[_playlistOnlyField] == true;
        final needsTicket = !current.downloadComplete &&
            !current.downloadFailed &&
            !current.authenticationRequired &&
            current.notificationTicket == null &&
            notificationTicket != null;
        if (!needsLabels && !promote && !needsTicket) return false;
        await record.put(txn, {
          ...previous,
          if (needsLabels) 'musicMetadata': music.toJson(),
          if (promote) _playlistOnlyField: false,
          if (needsTicket) 'notificationTicket': notificationTicket,
        });
        return true;
      });

  @override
  Future<void> saveDownloadExport(String videoId, ExportedMusicCopy copy,
          {DownloadedVideo? expectedSource}) =>
      _writeProfile((owner, txn) async {
        final record = owner.downloadedVideosStore.record(videoId);
        final download = await record.get(txn);
        if (download == null) {
          throw StateError('The original download is unavailable');
        }
        DownloadedVideo.fromJson(download)
            .validateExportReceipt(copy, expectedSource: expectedSource);
        // A provider rename can update the source reference during an export.
        final field = switch ((copy.editSignature, copy.complete)) {
          (null, _) => 'exportedMusic',
          (_, true) => 'editedMusicExport',
          (_, false) => 'pendingEditedMusicExport',
        };
        final updated = {...download, field: copy.toJson()};
        if (field == 'editedMusicExport') {
          updated.remove('pendingEditedMusicExport');
        }
        if (field == 'pendingEditedMusicExport') {
          final previous = download['editedMusicExport'];
          if (previous is Map && previous['complete'] != true) {
            updated.remove('editedMusicExport');
          }
        }
        await record.put(txn, updated);
      });

  @override
  Future<void> upsertHistoryVideo(HistoryVideoCache vid) async {
    await _writeProfile((owner, txn) => owner.historyVideoCacheStore
        .record(vid.videoId)
        .put(txn, vid.toJson()));
  }

  @override
  Future<void> upsertHomeLayout(HomeLayout layout) async {
    await _writeProfile((owner, txn) =>
        owner.homeLayoutStore.record(singleId).put(txn, layout.toJson()));
  }

  @override
  upsertServer(Server server) async {
    if (_fixedProfileId == null) {
      return forProfile(profileId).upsertServer(server);
    }
    _checkServerOwner(server);
    await _writeProfile((owner, txn) async {
      final record = owner.serversStore.record(server.accountId);
      final previous = _mediaAccount(await record.get(txn));
      final address = mediaCompanionInstanceAddress(server);
      final same = previous != null &&
          previous.profileId == server.profileId &&
          previous.accountId == server.accountId &&
          mediaCompanionInstanceAddress(previous) == address;
      // Incoming account data cannot grant access. Before the first shared
      // decision, preserve any local legacy permission on its original account.
      final origins = owner._decision(server, txn) ??
          (same ? trustedMediaCompanionOrigins(previous) : <String>{});
      final saved =
          server.copyWith(mediaCompanionOrigins: origins.toList()..sort());
      final fences = <Server, Set<String>>{};
      if (!same) {
        if (previous != null &&
            trustedMediaCompanionOrigins(previous).isNotEmpty) {
          fences[previous] = {};
        }
        if (origins.isNotEmpty) fences[saved] = origins;
      }
      await record.put(txn, saved.toJson());
      await setNativeMediaCompanionAccounts(fences);
    });
    await super.upsertServer(server);
  }

  @override
  Future<Server> updateBackendPreferences(
      Server expected, Server Function(Server) update) {
    _checkServerOwner(expected);
    return _writeProfile((owner, txn) async {
      final record = owner.serversStore.record(expected.accountId);
      final row = await record.get(txn);
      if (row == null) throw StateError('Account no longer exists');
      final saved = Server.fromJson(row);
      if (saved.profileId != expected.profileId ||
          saved.accountId != expected.accountId ||
          saved.url != expected.url) {
        throw StateError('Instance changed');
      }
      final updated = update(saved);
      final preferences = {
        ...row,
        'backendSelector': updated.backendSelector?.toJson(),
        'customHeaders': updated.customHeaders,
      };
      await record.put(txn, preferences);
      return owner._withInstanceDecision(Server.fromJson(preferences), txn);
    });
  }

  // Legacy databases can contain incomplete rows. Resolving a playback scope
  // needs only the account identity, instance address and local permission.
  static Server? _mediaAccount(Map<String, Object?>? row) {
    final url = row?['url'];
    if (url is! String) return null;
    final profile = row!['profileId'] ?? PersonProfile.defaultId;
    final id = row['id'];
    if (profile is! String || (id != null && id is! String)) return null;
    final origins = row['mediaCompanionOrigins'];
    return Server(
        url: url,
        profileId: profile,
        id: id as String?,
        mediaCompanionOrigins:
            origins is List ? origins.whereType<String>().toList() : []);
  }

  static Future<void> _revokeMediaCompanions(Server account) async {
    if (trustedMediaCompanionOrigins(account).isNotEmpty) {
      await setNativeMediaCompanionOrigins(account, const {});
    }
  }

  Set<String>? _decision(Server server, DatabaseClient client) {
    final address = mediaCompanionInstanceAddress(server);
    if (address == null) return null;
    final row = _companionDecisions.record(address).getSync(client);
    if (row == null) return null;
    final origins = row['origins'];
    return origins is List
        ? trustedMediaCompanionOrigins(server.copyWith(
            mediaCompanionOrigins: origins.whereType<String>().toList()))
        : <String>{};
  }

  @override
  Set<String>? mediaCompanionDecision(Server server) {
    _checkServerOwner(server);
    return _decision(server, db);
  }

  Server _withInstanceDecision(Server account, DatabaseClient client) {
    final decision = _decision(account, client);
    return decision == null
        ? account
        : account.copyWith(mediaCompanionOrigins: decision.toList()..sort());
  }

  /// Update only the playback permission field on matching account rows.
  /// Their credentials, account keys and independent settings stay in place.
  Future<List<Server>> _storeDecision(
      Transaction txn, String address, Set<String> origins) async {
    final sorted = origins.toList()..sort();
    final accounts = <Server>[];
    for (final row in await serversStore.find(txn)) {
      final account = _mediaAccount(row.value);
      if (account == null ||
          row.key != account.accountId ||
          account.profileId != profileId ||
          mediaCompanionInstanceAddress(account) != address) {
        continue;
      }
      accounts.add(account);
      await serversStore
          .record(row.key)
          .update(txn, {'mediaCompanionOrigins': sorted});
    }
    await _companionDecisions.record(address).put(txn, {'origins': sorted});
    return accounts;
  }

  @override
  Future<Server?> addAccountWithMediaCompanions(Server server,
      {required bool Function() isCurrent, Set<String>? setupDecision}) async {
    _checkServerOwner(server);
    final address = mediaCompanionInstanceAddress(server);
    final proposed =
        setupDecision == null ? null : Set<String>.unmodifiable(setupDecision);
    if (proposed != null) {
      final valid = trustedMediaCompanionOrigins(
          server.copyWith(mediaCompanionOrigins: proposed.toList()));
      if (address == null ||
          proposed.length != valid.length ||
          !valid.containsAll(proposed)) {
        throw const FormatException(
            'Invalid setup account or media companions');
      }
    }
    try {
      return await _writeProfile((owner, txn) async {
        if (!isCurrent()) return null;
        final record = owner.serversStore.record(server.accountId);
        if (await record.exists(txn)) {
          throw StateError('Account already exists');
        }
        final existing = owner._decision(server, txn);
        final origins = existing ?? proposed ?? <String>{};
        final first = await owner.serversStore.count(txn) == 0;
        final saved = server.copyWith(
            inUse: first, mediaCompanionOrigins: origins.toList()..sort());
        final previous = <Server, Set<String>>{};
        if (existing == null && proposed != null) {
          // The transaction serializes competing first-time choices.
          for (final account
              in await owner._storeDecision(txn, address!, origins)) {
            previous[account] = trustedMediaCompanionOrigins(account);
          }
        }
        if (origins.isNotEmpty) previous[saved] = {};
        await record.put(txn, saved.toJson());
        if (!isCurrent()) throw _AbandonedAccountSetup();
        await setNativeMediaCompanionAccounts(
            {for (final account in previous.keys) account: origins});
        if (!isCurrent()) {
          await setNativeMediaCompanionAccounts(previous);
          throw _AbandonedAccountSetup();
        }
        return saved;
      });
    } on _AbandonedAccountSetup {
      return null;
    }
  }

  @override
  Future<Server> setMediaCompanionOrigins(Server expected, Set<String> changes,
      {required bool enabled}) async {
    _checkServerOwner(expected);
    final saved = await _writeProfile((owner, txn) async {
      final row = await owner.serversStore.record(expected.accountId).get(txn);
      if (row == null) throw StateError('Account no longer exists');
      final saved = Server.fromJson(row);
      if (saved.url != expected.url ||
          saved.accountId != expected.accountId ||
          saved.profileId != expected.profileId) {
        throw StateError('Instance changed');
      }
      final normalized =
          changes.map(parseMediaCompanionOrigin).nonNulls.toSet();
      final address = mediaCompanionInstanceAddress(saved);
      if (address == null ||
          changes.isEmpty ||
          normalized.length != changes.length ||
          normalized.contains(Uri.parse(saved.url).origin)) {
        throw const FormatException('Invalid media companion origin');
      }
      final origins = {
        ...(owner._decision(saved, txn) ?? trustedMediaCompanionOrigins(saved))
      };
      if (enabled) {
        origins.addAll(normalized);
        if (origins.length > maxMediaCompanionOrigins) {
          throw const FormatException('Too many media companion origins');
        }
      } else {
        origins.removeAll(normalized);
      }
      final accounts = await owner._storeDecision(txn, address, origins);
      await setNativeMediaCompanionAccounts(
          {for (final account in accounts) account: origins});
      return saved.copyWith(mediaCompanionOrigins: origins.toList()..sort());
    });
    mediaCompanionApprovalRevision.value++;
    return saved;
  }

  @override
  Future<void> useServer(Server server) {
    if (_fixedProfileId == null) return forProfile(profileId).useServer(server);
    _checkServerOwner(server);
    final record = serversStore.record(server.accountId);
    final existed = record.getSync(db) != null;
    return db.transaction((txn) async {
      await ensureProfileExists(txn);
      final stored = await record.get(txn);
      if (stored == null && existed) {
        throw StateError('Account no longer exists');
      }
      // Selection changes only selection. A queued token refresh must not be
      // overwritten by the account snapshot captured before this transaction.
      final latest = _withInstanceDecision(
          stored == null
              ? server.copyWith(mediaCompanionOrigins: [])
              : Server.fromJson(stored),
          txn);
      _checkServerOwner(latest);
      await serversStore.update(txn, {'inUse': false},
          finder: Finder(filter: Filter.equals('inUse', true)));
      await record.put(txn, latest.copyWith(inUse: true).toJson());
      if (stored == null && trustedMediaCompanionOrigins(latest).isNotEmpty) {
        await setNativeMediaCompanionOrigins(
            latest, trustedMediaCompanionOrigins(latest));
      }
    });
  }

  @override
  Future<void> addOfflineSubscription(OfflineSubscription sub) async {
    await _writeProfile((owner, txn) => owner.offlineSubscriptions
        .record(sub.channelId)
        .put(txn, sub.toJson()));
    recommendationSubscriptionRevision.value++;
  }

  @override
  Future<void> deleteOfflineSubscription(String channelId) async {
    await _writeProfile((owner, txn) =>
        owner.offlineSubscriptions.record(channelId).delete(txn));
    recommendationSubscriptionRevision.value++;
  }

  @override
  Future<List<OfflineSubscription>> getOfflineSubscriptions() {
    return offlineSubscriptions.find(db).then((values) =>
        values.map((e) => OfflineSubscription.fromJson(e.value)).toList());
  }

  @override
  Future<bool> isOfflineSubscribed(String channelId) {
    return offlineSubscriptions.record(channelId).exists(db);
  }

  @override
  Stream<List<SubscriptionGroup>> watchSubscriptionGroups() {
    final owner = forProfile(profileId);
    return owner._subscriptionGroupsStore
        .query(
            finder:
                Finder(sortOrders: [SortOrder('name'), SortOrder(Field.key)]))
        .onSnapshots(owner.db)
        .map((records) => records
            .map((record) =>
                SubscriptionGroup.fromJson(record.key, record.value))
            .toList());
  }

  @override
  Future<void> saveSubscriptionGroup(SubscriptionGroup group) =>
      _writeProfile((owner, txn) => owner._subscriptionGroupsStore
          .record(group.id)
          .put(txn, group.toJson()));

  @override
  Future<void> deleteSubscriptionGroup(String id) => _writeProfile(
      (owner, txn) => owner._subscriptionGroupsStore.record(id).delete(txn));
}
