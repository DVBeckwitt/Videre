import 'dart:async';

import 'package:flutter/services.dart';
import 'package:sembast/sembast.dart';
import 'package:uuid/uuid.dart';

import '../network/connectivity.dart';
import '../utils/app_storage.dart';
import '../utils/interfaces/db.dart';
import '../utils/linux_secret_store.dart';
import '../utils/sembast_sqflite_database.dart';
import 'checkpoint.dart';
import 'webdav.dart';

class PlaybackSync {
  static const _secrets = MethodChannel('videre/playback_sync');
  static const _keyring = LinuxSecretStore.playbackSync;
  static const _scope = 'webdav';
  static final _running = <String, Future<void>>{};
  static final _scheduledAgain = <String>{};
  static final _transports = <String, PlaybackWebDav>{};
  static final _configuring = <String>{};

  final SembastSqfDb owner;
  final String profileId;
  final PlaybackWebDav Function(WebDavPlaybackConfig) _transport;
  final StoreRef<String, Map<String, Object?>> _store;

  PlaybackSync._(this.owner, this.profileId, this._transport)
      : _store = storeFor(profileId);

  static StoreRef<String, Map<String, Object?>> storeFor(String profileId) =>
      stringMapStoreFactory.store('playbackSync:$profileId');

  static PlaybackSync? forDatabase(IDbClient database,
          {PlaybackWebDav Function(WebDavPlaybackConfig) transport =
              PlaybackWebDav.new}) =>
      database is SembastSqfDb
          ? PlaybackSync._(database.forProfile(database.profileId),
              database.profileId, transport)
          : null;

  static void start(IDbClient database) {
    void poll() {
      final sync = forDatabase(database);
      if (sync != null && sync.enabled) sync.schedule();
    }

    poll();
    // Pulls also happen when users open an item, even between periodic checks.
    Timer.periodic(const Duration(minutes: 1), (_) => poll());
    networkConnectivityChanges.listen((online) {
      if (online) poll();
    }, onError: (Object _) {});
  }

  static Future<void> removeSecrets(String profileId) async {
    _transports[profileId]?.close();
    if (usesLinuxStorage) return _keyring.remove(profileId, _scope);
    await _secrets.invokeMethod<void>('remove', {'profileId': profileId});
  }

  RecordRef<String, Map<String, Object?>> get _activation =>
      _store.record('profile');

  bool get enabled =>
      owner.isProfileAvailable && _activation.getSync(owner.db) != null;

  Stream<bool> get enabledChanges =>
      _activation.onSnapshot(owner.db).map((row) => row != null).distinct();

  Future<WebDavPlaybackConfig?> configuration() async {
    if (!owner.isProfileAvailable || _configuring.contains(profileId)) {
      return null;
    }
    final current = _activation.getSync(owner.db);
    if (current == null) return null;
    final raw = usesLinuxStorage
        ? await _keyring.read(profileId, _scope)
        : await _secrets.invokeMethod<String>('read', {'profileId': profileId});
    if (!owner.isProfileAvailable || _configuring.contains(profileId)) {
      return null;
    }
    final activation = current['activation'];
    if (raw == null) {
      // Backups exclude the secure pairing. A restored database
      // can still carry the old marker and writer ID. Neither can be reused
      // when the secret store confirms the key is absent.
      await owner.db.transaction((txn) async {
        await owner.ensureProfileExists(txn);
        final stored = await _activation.get(txn);
        if (!_configuring.contains(profileId) &&
            stored != null &&
            stored['activation'] == activation) {
          await _store.delete(txn);
        }
      });
      return null;
    }
    final stored = _activation.getSync(owner.db);
    return stored == null || stored['activation'] != activation
        ? null
        : WebDavPlaybackConfig.decode(raw);
  }

  Future<void> test(WebDavPlaybackConfig config) async {
    final transport = _transport(config);
    try {
      await transport.test();
      final existing = await transport.read();
      if (existing != null) {
        _decodeRemote(await transport.decrypt(existing.bytes));
      }
    } finally {
      transport.close();
    }
  }

  Future<void> enable(WebDavPlaybackConfig config,
      {bool Function()? isCurrent}) async {
    if (!_configuring.add(profileId)) throw PlaybackSyncProblem.busy;
    try {
      await test(config);
      await owner.db.transaction((txn) async {
        await owner.ensureProfileExists(txn);
        if (isCurrent?.call() == false ||
            await _store.record('profile').exists(txn)) {
          throw PlaybackSyncProblem.busy;
        }
        final existing = await _store.record('identity').get(txn);
        final retained = existing?['group'] == config.pairing.collectionId;
        if (!retained) await _store.delete(txn);
        if (usesLinuxStorage) {
          await _keyring.write(profileId, _scope, config.encode());
        } else {
          await _secrets.invokeMethod<void>('write', {
            'profileId': profileId,
            'value': config.encode(),
          });
        }
        await _store.record('identity').put(txn, {
          'group': config.pairing.collectionId,
          'device': retained ? existing!['device'] : const Uuid().v4(),
          'revision': retained ? existing!['revision'] : 0,
        });
        await _activation.put(txn, {'activation': const Uuid().v4()});
      });
    } finally {
      _configuring.remove(profileId);
    }
    schedule();
  }

  Future<void> disable() async {
    if (!_configuring.add(profileId)) throw PlaybackSyncProblem.busy;
    try {
      await owner.db.transaction((txn) async {
        await owner.ensureProfileExists(txn);
        await removeSecrets(profileId);
        // A re-pair with this same key can continue using the same device clock.
        // Rows remain private to this profile and never leave while disabled.
        await _activation.delete(txn);
      });
    } finally {
      _configuring.remove(profileId);
    }
  }

  void schedule() {
    if (_running.containsKey(profileId)) {
      _scheduledAgain.add(profileId);
      return;
    }
    unawaited(syncNow().catchError((Object _) {}));
  }

  Future<void> syncNow() {
    if (!enabled || _configuring.contains(profileId)) return Future.value();
    return _running.putIfAbsent(
        profileId,
        () => _sync().whenComplete(() {
              _running.remove(profileId);
              if (_scheduledAgain.remove(profileId)) schedule();
            }));
  }

  Future<void> _sync() async {
    final activation = _activation.getSync(owner.db)?['activation'];
    bool current() =>
        enabled &&
        !_configuring.contains(profileId) &&
        _activation.getSync(owner.db)?['activation'] == activation;

    final config = await configuration();
    if (config == null || !current()) return;
    final transport = _transports[profileId] = _transport(config);
    try {
      for (var attempt = 0; attempt < 4; attempt++) {
        final file = await transport.read();
        final remote = file == null
            ? <String, List<PlaybackCheckpoint>>{}
            : _decodeRemote(await transport.decrypt(file.bytes));
        if (!current()) return;
        final clearing = _store.record('clear-watch');
        final clear = clearing.getSync(owner.db)?['operation'];
        if (clear != null) {
          await _includeRemoteWatchResets(remote, clear, activation);
        }
        final local = _readDocument(owner.db);
        final merged = mergePlaybackDocuments(local, remote);
        if (!_sameDocument(remote, merged)) {
          final bytes = await transport.encrypt(encodePlaybackDocument(merged));
          if (!current()) return;
          if (!await transport.put(bytes, etag: file?.etag)) continue;
        }
        if (!current()) return;
        await owner.db.transaction((txn) async {
          await owner.ensureProfileExists(txn);
          final group = (await _store.record('identity').get(txn))?['group'];
          final stored = await _activation.get(txn);
          if (group != config.pairing.collectionId ||
              stored == null ||
              stored['activation'] != activation) {
            return;
          }
          if (clear != null &&
              (await clearing.get(txn))?['operation'] == clear) {
            await clearing.delete(txn);
          }
          for (final entry in merged.entries) {
            final record = _store.record(entry.key);
            final row = await record.get(txn);
            final before = _points(row);
            final points = mergeCheckpoints(before, entry.value);
            if (!_sameCheckpoints(before, points)) {
              await record.put(txn, {
                ...?row,
                'checkpoints': points.map((point) => point.encode()).toList(),
              });
            }
          }
        });
        return;
      }
      throw PlaybackSyncProblem.busy;
    } finally {
      _transports.remove(profileId);
      transport.close();
    }
  }

  static PlaybackDocument _decodeRemote(List<int> bytes) {
    try {
      return decodePlaybackDocument(bytes);
    } on FormatException {
      throw PlaybackSyncProblem.unreadable;
    }
  }

  PlaybackDocument _readDocument(DatabaseClient database) => {
        for (final row in _store.findSync(database))
          if (validPlaybackSyncId(row.key) && _points(row.value).isNotEmpty)
            row.key: _points(row.value),
      };

  static List<PlaybackCheckpoint> _points(Map<String, Object?>? row) =>
      ((row?['checkpoints'] as List?) ?? const [])
          .map(PlaybackCheckpoint.decode)
          .toList();

  static bool _sameCheckpoints(
          List<PlaybackCheckpoint> a, List<PlaybackCheckpoint> b) =>
      a.length == b.length && a.every((point) => b.any(point.sameRevision));

  static bool _sameDocument(PlaybackDocument a, PlaybackDocument b) =>
      a.length == b.length &&
      a.entries
          .every((entry) => _sameCheckpoints(entry.value, b[entry.key] ?? []));

  Map<String, List<PlaybackCheckpoint>> conflicts() =>
      !enabled ? {} : _readDocument(owner.db)
        ..removeWhere((key, points) =>
            points.length < 2 ||
            points.every((point) => points.first.samePosition(point)));

  /// Select only the latest known alternatives; a remote write that arrived
  /// while the selector was open must remain an independent choice.
  Future<void> resolve(String id, PlaybackCheckpoint chosen,
      List<PlaybackCheckpoint> shown) async {
    final version = await owner.db.transaction((txn) async {
      await owner.ensureProfileExists(txn);
      return recordInTransaction(txn, id,
          positionMs: chosen.positionMs,
          durationMs: chosen.durationMs,
          intent: chosen.intent,
          supersedes: shown,
          updateBase: false);
    });
    if (version) await syncNow();
  }

  /// Applies a remote alternative only at a caller's playback-open boundary.
  /// The selected causal base is pinned for future checkpoints, so a pull that
  /// completes during playback cannot turn a concurrent write into an overwrite.
  Future<PlaybackCheckpoint?> open(String id, int durationMs) async {
    if (!enabled || !validPlaybackSyncId(id)) return null;
    try {
      await syncNow().timeout(const Duration(milliseconds: 900));
    } catch (_) {
      // Use the last known local and remote checkpoints when offline.
    }
    if (!enabled) return null;
    return owner.db.transaction((txn) async {
      await owner.ensureProfileExists(txn);
      if (!await _store.record('profile').exists(txn)) return null;
      final record = _store.record(id);
      final row = await record.get(txn);
      if (row == null) return null;
      final points = _points(row);
      final previous =
          row['base'] == null ? null : PlaybackCheckpoint.decode(row['base']);
      final matching =
          points.where((point) => point.matchesDuration(durationMs));
      final alternatives = matching.toList();
      PlaybackCheckpoint? selected;
      if (alternatives.isNotEmpty &&
          alternatives.every(alternatives.first.samePosition)) {
        selected = alternatives.length == 1
            ? alternatives.first
            : PlaybackCheckpoint(
                alternatives.first.positionMs,
                alternatives.first.durationMs,
                alternatives.first.intent,
                joinRevisions(alternatives));
      } else if (previous != null) {
        selected = alternatives.where(previous.sameRevision).firstOrNull;
      }
      await record.put(txn, {
        ...row,
        'base': (selected ?? previous)?.encode(),
      });
      return selected;
    });
  }

  Future<bool> recordInTransaction(DatabaseClient txn, String id,
      {required int positionMs,
      required int durationMs,
      required PlaybackIntent intent,
      Iterable<PlaybackCheckpoint>? supersedes,
      bool updateBase = true}) async {
    if (!validPlaybackSyncId(id) ||
        (durationMs <= 0 && intent != PlaybackIntent.reset) ||
        durationMs > maximumProgressTime ||
        !await _store.record('profile').exists(txn)) {
      return false;
    }
    final identity = _store.record('identity');
    final profile = (await identity.get(txn))!;
    final record = _store.record(id);
    final row = await record.get(txn);
    final points = _points(row);
    final base =
        row?['base'] == null ? null : PlaybackCheckpoint.decode(row!['base']);
    final position =
        intent == PlaybackIntent.position ? positionMs.clamp(0, durationMs) : 0;
    final draft = PlaybackCheckpoint(position, durationMs, intent, const {});
    if (supersedes == null && base?.samePosition(draft) == true) return false;
    final revision = (profile['revision'] as int) + 1;
    final device = profile['device'] as String;
    final next = PlaybackCheckpoint(position, durationMs, intent, {
      ...joinRevisions(supersedes ?? [if (base != null) base]),
      device: revision,
    });
    await identity.put(txn, {...profile, 'revision': revision});
    await record.put(txn, {
      ...?row,
      if (updateBase) 'base': next.encode(),
      'checkpoints': mergeCheckpoints(points, [next])
          .map((point) => point.encode())
          .toList(),
    });
    return true;
  }

  Future<void> resetWatch(DatabaseClient txn, {String? videoId}) async {
    if (!await _store.record('profile').exists(txn)) return;
    final document = _readDocument(txn);
    if (videoId == null) {
      await _store
          .record('clear-watch')
          .put(txn, {'operation': const Uuid().v4()});
    }
    for (final id in videoId == null
        ? document.keys.where((id) => id.startsWith('watch:'))
        : ['watch:$videoId']) {
      await recordInTransaction(txn, id,
          positionMs: 0,
          durationMs: 0,
          intent: PlaybackIntent.reset,
          supersedes: document[id] ?? []);
    }
  }

  Future<void> _includeRemoteWatchResets(
          PlaybackDocument remote, Object operation, Object? activation) =>
      owner.db.transaction((txn) async {
        await owner.ensureProfileExists(txn);
        final stored = await _activation.get(txn);
        if (stored == null ||
            stored['activation'] != activation ||
            (await _store.record('clear-watch').get(txn))?['operation'] !=
                operation) {
          return;
        }
        for (final entry in remote.entries) {
          // Clear positions this device had never seen. For known items, any
          // concurrent position remains available alongside the local reset.
          if (entry.key.startsWith('watch:') &&
              !await _store.record(entry.key).exists(txn)) {
            await recordInTransaction(txn, entry.key,
                positionMs: 0,
                durationMs: 0,
                intent: PlaybackIntent.reset,
                supersedes: entry.value);
          }
        }
      });

  Future<void> recordPodcast(
      String episodeId, int positionMs, int durationMs, bool completed) async {
    if (!enabled) return;
    final recorded = await owner.db.transaction((txn) async {
      await owner.ensureProfileExists(txn);
      return recordInTransaction(txn, 'podcast:$episodeId',
          positionMs: positionMs,
          durationMs: durationMs,
          intent:
              completed ? PlaybackIntent.completed : PlaybackIntent.position);
    });
    if (recorded) schedule();
  }
}
