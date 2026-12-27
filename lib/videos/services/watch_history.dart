import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:sembast/sembast.dart';

import '../../playback_sync/checkpoint.dart';
import '../../playback_sync/playback_sync.dart';
import '../../player/models/playback_session.dart';
import '../../player/models/playback_session_persistence.dart';
import '../../player/models/playback_queue.dart';
import '../../playlists/services/playlist_progress.dart';
import '../../network/gateway_session_bridge.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/errors/invidious_service_error.dart';
import '../../utils/interfaces/db.dart';
import '../../utils/sembast_sqflite_database.dart';
import '../models/db/progress.dart';

/// A local decision is separate from a position and from server history.
class WatchStatus {
  final bool? manualWatched;
  final bool localPlayback;
  final bool completed;
  final int revision;

  const WatchStatus(
      {this.manualWatched,
      this.localPlayback = false,
      this.completed = false,
      this.revision = 0});

  factory WatchStatus.fromJson(Map<String, dynamic>? json) => json == null
      ? const WatchStatus()
      : WatchStatus(
          manualWatched: json['manualWatched'] as bool?,
          localPlayback: json['localPlayback'] == true,
          completed: json['completed'] == true,
          revision: (json['revision'] as num?)?.toInt() ?? 0);

  /// Only a video without a local decision needs server history.
  bool? watchedLocally(double progress) =>
      manualWatched ??
      (localPlayback || progress > 0
          ? completed || progress >= watchedProgressThreshold
          : null);

  Map<String, dynamic> toJson() => {
        'manualWatched': manualWatched,
        'localPlayback': localPlayback,
        'completed': completed,
        'revision': revision,
      };
}

class PendingWatchChange {
  final String accountId;
  final String videoId;
  final bool present;
  final int revision;
  const PendingWatchChange(
      this.accountId, this.videoId, this.present, this.revision);
  factory PendingWatchChange.fromJson(Map<String, dynamic> value) =>
      PendingWatchChange(
          value['accountId'] as String,
          value['videoId'] as String,
          value['present'] as bool,
          value['revision'] as int);
  Map<String, dynamic> toJson() => {
        'accountId': accountId,
        'videoId': videoId,
        'present': present,
        'revision': revision
      };
}

/// Every instance retains a fixed person, even when the app changes profiles.
class WatchRepository {
  final SembastSqfDb database;
  late final states =
      stringMapStoreFactory.store('watchState:${database.profileId}');
  late final memberships =
      stringMapStoreFactory.store('watchMembership:${database.profileId}');
  late final outbox =
      stringMapStoreFactory.store('watchOutbox:${database.profileId}');
  late final syncState =
      stringMapStoreFactory.store('watchSync:${database.profileId}');

  WatchRepository(SembastSqfDb database)
      : database = database.forProfile(database.profileId);

  static WatchRepository? forDatabase(IDbClient database) =>
      database is SembastSqfDb ? WatchRepository(database) : null;

  String _key(String accountId, String videoId) =>
      jsonEncode([accountId, videoId]);
  WatchStatus status(String videoId) =>
      WatchStatus.fromJson(states.record(videoId).getSync(database.db));

  // Local position changes update cards without changing server membership.
  static final _remote = Expando<({(Object, int) scope, Set<String> ids})>();

  Set<String> get _serverWatchedIds {
    final db = database.db;
    final owner = PlaybackSessionPersistence.forProfile(db, database.profileId);
    final scope = (owner, owner.resetRevision);
    final cached = _remote[db];
    if (cached != null && cached.scope == scope) return cached.ids;
    final ids = {
      for (final row in memberships.findSync(db))
        if (row.value['videoId'] case final String id) id,
    };
    _remote[db] = (scope: scope, ids: ids);
    return ids;
  }

  void _membershipsChanged() {
    _remote[database.db] = null;
    playbackHistoryRevision.value++;
  }

  bool isWatched(String videoId, {double? progress}) =>
      status(videoId)
          .watchedLocally(progress ?? database.getVideoProgress(videoId)) ??
      _serverWatchedIds.contains(videoId);

  bool acceptsPlayback(String videoId, int revision) =>
      status(videoId).revision == revision;

  Future<bool> saveSessionIfCurrent(
          String videoId, int revision, SettingsValue session,
          {SettingsValue? alsoSave}) =>
      database.db.transaction((txn) async {
        await database.ensureProfileExists(txn);
        final current =
            WatchStatus.fromJson(await states.record(videoId).get(txn));
        if (current.revision != revision) return false;
        await database.settingsStore
            .record(session.name)
            .put(txn, session.toJson());
        if (alsoSave != null) {
          await database.settingsStore
              .record(alsoSave.name)
              .put(txn, alsoSave.toJson());
        }
        return true;
      });

  Future<int> beginPlayback(String videoId) async {
    final revision = await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final record = states.record(videoId);
      final old = WatchStatus.fromJson(await record.get(txn));
      // History deletion removes per-video state. A profile-wide sequence
      // prevents a new session from reusing an old session's revision afterward.
      final sequence = syncState.record('playback-revision');
      final previous = (await sequence.get(txn))?['value'] as int? ?? 0;
      final revision = max(previous, old.revision) + 1;
      await sequence.put(txn, {'value': revision});
      final next = WatchStatus(
          manualWatched: old.manualWatched == false ? null : old.manualWatched,
          localPlayback: true,
          completed: old.completed ||
              database.getVideoProgress(videoId) >= watchedProgressThreshold,
          revision: revision);
      await record.put(txn, next.toJson());
      return next.revision;
    });
    playbackHistoryRevision.value++;
    return revision;
  }

  Future<void> _enqueue(DatabaseClient txn, String accountId, String videoId,
      bool present) async {
    final record = outbox.record(_key(accountId, videoId));
    final sequence = syncState.record('sequence');
    final next = ((await sequence.get(txn))?['value'] as int? ?? 0) + 1;
    await sequence.put(txn, {'value': next});
    await record.put(
        txn, PendingWatchChange(accountId, videoId, present, next).toJson());
  }

  Future<void> mark(String videoId, bool watched, {Server? account}) async {
    if (account != null && account.profileId != database.profileId) {
      throw StateError('Watch account belongs to another profile');
    }
    await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final record = states.record(videoId);
      final old = WatchStatus.fromJson(await record.get(txn));
      await record.put(
          txn,
          WatchStatus(
                  manualWatched: watched,
                  localPlayback: old.localPlayback,
                  completed: watched ? old.completed : false,
                  revision: old.revision + (watched ? 0 : 1))
              .toJson());
      if (!watched) {
        await PlaybackSync.forDatabase(database)
            ?.resetWatch(txn, videoId: videoId);
        await database.progressStore
            .record(videoId)
            .put(txn, Progress.named(progress: 0, videoId: videoId).toJson());
        final sessionRecord =
            database.settingsStore.record(playbackSessionSetting);
        final saved = await sessionRecord.get(txn);
        final session = PlaybackSession.decode(saved?['value'] as String?);
        if (session != null &&
            ((session.currentSavedDownloadId ?? session.currentId) == videoId ||
                session.videos.any((video) =>
                    video.videoId == videoId &&
                    playbackQueueId(video) == session.currentId))) {
          final value = jsonDecode(session.encode()) as Map<String, dynamic>;
          value['seconds'] = 0;
          await sessionRecord.put(
              txn,
              SettingsValue(playbackSessionSetting, jsonEncode(value))
                  .toJson());
        }
        final checkpointRecord =
            database.settingsStore.record(playlistProgressSettingName);
        final checkpoints = await checkpointRecord.get(txn);
        await checkpointRecord.put(
            txn,
            SettingsValue(
                    playlistProgressSettingName,
                    resetPlaylistProgress(checkpoints?['value'] as String?,
                        videoId: videoId))
                .toJson());
      }
      if (account != null && hasHistoryAccount(account)) {
        await _enqueue(txn, account.accountId, videoId, watched);
      }
    });
    playbackHistoryRevision.value++;
  }

  Future<void> syncCheckpoint(
      String videoId, int revision, int positionMs, int durationMs,
      {bool completed = false}) async {
    final sync = PlaybackSync.forDatabase(database);
    if (sync == null || !sync.enabled) return;
    final saved = await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final current =
          WatchStatus.fromJson(await states.record(videoId).get(txn));
      if (current.revision != revision) return false;
      return sync.recordInTransaction(txn, 'watch:$videoId',
          positionMs: positionMs,
          durationMs: durationMs,
          intent:
              completed ? PlaybackIntent.completed : PlaybackIntent.position);
    });
    if (saved) sync.schedule();
  }

  /// The revision rejects late events after a manual change or another session.
  Future<bool> recordPlayback(String videoId, double progress, int revision,
      {Server? account, int? positionSeconds, int? durationSeconds}) async {
    final result = await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final record = states.record(videoId);
      final old = WatchStatus.fromJson(await record.get(txn));
      if (old.revision != revision) {
        return (accepted: false, changed: false, positionOnly: false);
      }
      final completed = old.completed || progress >= watchedProgressThreshold;
      final progressRecord = database.progressStore.record(videoId);
      final previous = await progressRecord.get(txn);
      final current = Progress.named(
          progress: progress,
          videoId: videoId,
          positionSeconds: positionSeconds,
          durationSeconds: durationSeconds);
      await progressRecord.put(txn, current.toJson());
      if (!old.localPlayback || old.completed != completed) {
        await record.put(
            txn,
            WatchStatus(
              manualWatched: old.manualWatched,
              localPlayback: true,
              completed: completed,
              revision: old.revision,
            ).toJson());
      }
      if (progress > 0.1 &&
          account != null &&
          account.profileId == database.profileId &&
          hasHistoryAccount(account)) {
        final key = _key(account.accountId, videoId);
        final pending = await outbox.record(key).get(txn);
        if (await memberships.record(key).get(txn) == null && pending == null) {
          await _enqueue(txn, account.accountId, videoId, true);
        }
      }
      final prior = previous == null ? null : Progress.fromJson(previous);
      return (
        accepted: true,
        changed: old.completed != completed ||
            progressDisplayChanged(prior, current),
        positionOnly: old.localPlayback &&
            old.completed == completed &&
            prior != null &&
            prior.progress > 0 &&
            progress > 0 &&
            prior.isPartial == current.isPartial,
      );
    });
    if (result.changed) {
      if (result.positionOnly) {
        playbackHistoryRevision.positionChanged(videoId);
      } else {
        playbackHistoryRevision.value++;
      }
    }
    return result.accepted;
  }

  bool hasPending(String accountId) =>
      outbox.findFirstSync(database.db,
          finder: Finder(filter: Filter.equals('accountId', accountId))) !=
      null;

  List<PendingWatchChange> pending(String accountId) => outbox
      .findSync(database.db,
          finder: Finder(
              filter: Filter.equals('accountId', accountId),
              sortOrders: [SortOrder('revision')]))
      .map((row) => PendingWatchChange.fromJson(row.value))
      .toList();

  Future<void> acknowledge(PendingWatchChange change) async {
    await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final key = _key(change.accountId, change.videoId);
      final record = outbox.record(key);
      final current = await record.get(txn);
      // An old response cannot discard a newer opposite user action.
      if (current?['revision'] != change.revision) return;
      if (change.present) {
        await memberships.record(key).put(
            txn, {'accountId': change.accountId, 'videoId': change.videoId});
      } else {
        await memberships.record(key).delete(txn);
      }
      await record.delete(txn);
    });
    _membershipsChanged();
  }

  Future<void> mergeRemote(String accountId, Set<String> ids,
      {required bool complete}) async {
    await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final changes = await outbox.find(txn,
          finder: Finder(filter: Filter.equals('accountId', accountId)));
      final pendingIds =
          changes.map((row) => row.value['videoId'] as String).toSet();
      if (complete) {
        final previous = await memberships.find(txn,
            finder: Finder(filter: Filter.equals('accountId', accountId)));
        for (final row in previous) {
          final id = row.value['videoId'] as String;
          if (!ids.contains(id) && !pendingIds.contains(id)) {
            await memberships.record(row.key).delete(txn);
          }
        }
      }
      for (final id in ids.difference(pendingIds)) {
        await memberships
            .record(_key(accountId, id))
            .put(txn, {'accountId': accountId, 'videoId': id});
      }
    });
    _membershipsChanged();
  }

  Future<int> historyEditRevision() => database.db.transaction((txn) async {
        await database.ensureProfileExists(txn);
        return (await syncState.record('sequence').get(txn))?['value']
                as int? ??
            0;
      });

  /// Server-only deletion preserves local watched choices and newer intent.
  Future<void> acknowledgeHistoryDeletion(String accountId, int revision,
      {String? videoId}) async {
    await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      final filter = Filter.and([
        Filter.equals('accountId', accountId),
        if (videoId != null) Filter.equals('videoId', videoId),
      ]);
      final pending = await outbox.find(txn, finder: Finder(filter: filter));
      for (final row in pending) {
        if ((row.value['revision'] as int) <= revision) {
          await outbox.record(row.key).delete(txn);
        }
      }
      await memberships.delete(txn, finder: Finder(filter: filter));
      if (await outbox.findFirst(txn,
              finder: Finder(filter: Filter.equals('accountId', accountId))) ==
          null) {
        final record = syncState.record('account:$accountId');
        // A single DELETE says nothing about a previously interrupted pull.
        // Retain its retry deadline until a later pull reconciles the account.
        if (videoId == null || (await record.get(txn))?['needsPull'] != true) {
          await record.put(txn, {'state': 'synced', 'attempts': 0});
        }
      }
    });
    _membershipsChanged();
  }

  Map<String, dynamic>? syncStatus(String accountId) =>
      syncState.record('account:$accountId').getSync(database.db);

  Future<void> setSyncStatus(String accountId, String state,
      {DateTime? retryAt, int attempts = 0, bool needsPull = false}) async {
    await database.db.transaction((txn) async {
      await database.ensureProfileExists(txn);
      await syncState.record('account:$accountId').put(txn, {
        'state': state,
        'attempts': attempts,
        if (needsPull) 'needsPull': true,
        if (retryAt != null) 'retryAt': retryAt.millisecondsSinceEpoch,
      });
    });
    playbackHistoryRevision.value++;
  }
}

bool hasHistoryAccount(Server server) =>
    (server.authToken?.isNotEmpty ?? false) ||
    (server.sidCookie?.isNotEmpty ?? false);

typedef ReadHistoryPage = Future<List<String>> Function(
    Server account, int page, int size);
typedef ChangeHistory = Future<void> Function(
    Server account, String videoId, bool present);

/// Work runs only while the app is open; pending intent survives process death.
class WatchHistorySync {
  final WatchRepository repository;
  final ReadHistoryPage readPage;
  final ChangeHistory changeHistory;
  final Future<bool> Function(Server account) accountIsCurrent;
  final DateTime Function() now;
  final Duration requestTimeout;
  final Map<String, ({Future<void> future, bool pulls})> _running = {};
  final Map<String, Server> _queuedFlushes = {};
  final Map<String, Future<void>> _historyEdits = {};
  final Map<String, Set<Future<void>>> _pendingWrites = {};

  WatchHistorySync(
      {required this.repository,
      required this.readPage,
      required this.changeHistory,
      required this.accountIsCurrent,
      this.requestTimeout = const Duration(seconds: 15),
      DateTime Function()? now})
      : now = now ?? DateTime.now;

  Future<void> run(Server account, {bool force = false, bool pull = true}) {
    if (!repository.database.isProfileAvailable ||
        account.profileId != repository.database.profileId ||
        !hasHistoryAccount(account)) {
      return Future.value();
    }
    final editing = _historyEdits[account.accountId];
    if (editing != null) {
      return _settled(editing)
          .then((_) => run(account, force: force, pull: pull));
    }
    final running = _running[account.accountId];
    if (running != null && (force || (pull && !running.pulls))) {
      // A pull cannot share a write-only run. Several waiting pulls can share
      // the same subsequent request after the current write completes.
      return running.future.then((_) => run(account, force: force, pull: pull));
    }
    if (running != null) {
      if (repository.hasPending(account.accountId)) {
        _queuedFlushes[account.accountId] = account;
      }
      return running.future;
    }
    final future = _runWithQueuedFlushes(account, force: force, pull: pull);
    _running[account.accountId] = (future: future, pulls: pull);
    return future;
  }

  Future<bool> _accountIsCurrent(Server account) async {
    if (!repository.database.isProfileAvailable) return false;
    try {
      final current = await accountIsCurrent(account);
      return current && repository.database.isProfileAvailable;
    } on StateError {
      if (!repository.database.isProfileAvailable) return false;
      rethrow;
    }
  }

  static Future<void> _settled(Future<void>? future) async {
    try {
      await future;
    } catch (_) {
      // A previous request's failure must not poison a later explicit action.
    }
  }

  /// Fence sync before taking the revision snapshot, then serialize the remote
  /// edit after existing writes. An older offline mark cannot undo deletion.
  Future<void> deleteHistory(Server account,
      {String? videoId, required Future<void> Function() deleteRemote}) {
    final id = account.accountId;
    final precedingEdit = _historyEdits[id];
    final running = _running[id]?.future;
    final revision = repository.historyEditRevision();
    var succeeded = false;
    late final Future<void> operation;
    operation = (() async {
      final cutoff = await revision;
      await _settled(precedingEdit);
      await _settled(running);
      // A sync timeout does not cancel its underlying HTTP request. Fail the
      // edit rather than issue DELETE while an earlier POST can still finish.
      await _waitForPendingWrites(id);
      if (!await _accountIsCurrent(account)) {
        throw StateError('Account changed before history deletion');
      }
      await deleteRemote();
      await repository.acknowledgeHistoryDeletion(id, cutoff, videoId: videoId);
      succeeded = true;
    })()
        .whenComplete(() {
      if (identical(_historyEdits[id], operation)) {
        _historyEdits.remove(id);
        if (succeeded &&
            repository.database.isProfileAvailable &&
            repository.hasPending(id)) {
          unawaited(_settled(run(account, pull: false)));
        }
      }
    });
    _historyEdits[id] = operation;
    return operation;
  }

  Future<void> _write(Server account, PendingWatchChange change) {
    final id = account.accountId;
    final request = Future<void>.sync(
        () => changeHistory(account, change.videoId, change.present));
    final writes = _pendingWrites.putIfAbsent(id, () => {});
    writes.add(request);
    void finished() {
      writes.remove(request);
      if (writes.isEmpty && identical(_pendingWrites[id], writes)) {
        _pendingWrites.remove(id);
      }
    }

    unawaited(request.then<void>((_) => finished(),
        onError: (Object _, StackTrace __) => finished()));
    return request.timeout(requestTimeout);
  }

  Future<void> _waitForPendingWrites(String accountId) async {
    final writes = List<Future<void>>.of(_pendingWrites[accountId] ?? {});
    if (writes.isNotEmpty) {
      await Future.wait(writes.map(_settled)).timeout(requestTimeout);
    }
  }

  Future<void> _runWithQueuedFlushes(Server account,
      {required bool force, required bool pull}) async {
    var remaining = 50;
    try {
      while (true) {
        remaining -= await _run(account,
            force: force, pull: pull, mutationLimit: remaining);
        final queued = _queuedFlushes.remove(account.accountId);
        if (queued == null || remaining == 0) return;
        // A mark can arrive during the pull or its final status write. Coalesce
        // those requests, sharing the original budget and honoring retry pauses.
        account = queued;
        force = false;
        pull = false;
      }
    } on StateError {
      if (repository.database.isProfileAvailable) rethrow;
    } finally {
      _running.remove(account.accountId);
      _queuedFlushes.remove(account.accountId);
    }
  }

  Future<int> _run(Server account,
      {required bool force,
      required bool pull,
      required int mutationLimit}) async {
    final status = repository.syncStatus(account.accountId);
    final retryAt = status?['retryAt'] as int?;
    if (!force &&
        (status?['state'] == 'signInRequired' ||
            status?['state'] == 'failed' ||
            (retryAt != null && retryAt > now().millisecondsSinceEpoch))) {
      return 0;
    }
    if (_historyEdits.containsKey(account.accountId) ||
        !await _accountIsCurrent(account)) {
      return 0;
    }
    var sent = 0;
    var needsPull = pull || status?['needsPull'] == true;
    try {
      // A previous timeout can leave HTTP work running. A newer outbox choice
      // must wait until that request settles, even during a forced retry.
      await _waitForPendingWrites(account.accountId);
      // Bound a run, including a queue accumulated during a long offline period.
      while (sent < mutationLimit) {
        if (_historyEdits.containsKey(account.accountId)) return sent;
        final pending = repository.pending(account.accountId).firstOrNull;
        if (pending == null) break;
        if (!await _accountIsCurrent(account)) return sent;
        sent++;
        await _write(account, pending);
        if (!await _accountIsCurrent(account)) return sent;
        await repository.acknowledge(pending);
      }
      if (pull) {
        const size = 200;
        final ids = <String>{};
        var complete = false;
        var overlap = false;
        try {
          for (var page = 1; page <= 10; page++) {
            if (_historyEdits.containsKey(account.accountId)) return sent;
            if (!await _accountIsCurrent(account)) return sent;
            final values =
                await readPage(account, page, size).timeout(requestTimeout);
            final count = ids.length;
            // New watches can shift offset-based pages during the pull. An
            // overlap means absence in this scan cannot establish deletion.
            overlap |= values.any(ids.contains);
            ids.addAll(values);
            if (values.length < size) {
              complete = !overlap;
              break;
            }
            if (ids.length == count) break;
          }
        } catch (_) {
          if (ids.isNotEmpty &&
              !_historyEdits.containsKey(account.accountId) &&
              await _accountIsCurrent(account)) {
            await repository.mergeRemote(account.accountId, ids,
                complete: false);
          }
          rethrow;
        }
        if (_historyEdits.containsKey(account.accountId) ||
            !await _accountIsCurrent(account)) {
          return sent;
        }
        await repository.mergeRemote(account.accountId, ids,
            complete: complete);
        needsPull = overlap;
      }
      final pending = needsPull || repository.hasPending(account.accountId);
      await repository.setSyncStatus(
          account.accountId, pending ? 'pending' : 'synced',
          needsPull: needsPull);
    } catch (error) {
      if (!await _accountIsCurrent(account)) return sent;
      final auth = error is GatewayAuthenticationRequired ||
          error is InvidiousServiceError &&
              (error.statusCode == 401 ||
                  error.statusCode == 403 ||
                  (error.responseWasHtml &&
                      !error.isRateLimited &&
                      (error.statusCode ?? 200) < 500));
      final permanent = error is InvidiousServiceError &&
          !auth &&
          error.statusCode != null &&
          error.statusCode! >= 400 &&
          error.statusCode! < 500 &&
          error.statusCode != 408 &&
          error.statusCode != 429;
      final attempts = ((status?['attempts'] as int?) ?? 0) + 1;
      final delay = error is InvidiousServiceError && error.retryAfter != null
          ? error.retryAfter!
          : Duration(seconds: (5 * (1 << attempts.clamp(0, 8))).clamp(10, 900));
      await repository.setSyncStatus(
          account.accountId,
          auth
              ? 'signInRequired'
              : permanent
                  ? 'failed'
                  : 'pending',
          attempts: attempts,
          needsPull: needsPull,
          retryAt: auth || permanent ? null : now().add(delay));
    }
    return sent;
  }
}
