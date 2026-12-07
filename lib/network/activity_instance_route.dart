import 'package:flutter/foundation.dart' show listEquals;

import '../settings/models/db/server.dart';
import '../settings/models/instance_activity_preferences.dart';
import '../utils/interfaces/db.dart';

export '../settings/models/instance_activity_preferences.dart'
    show InstanceActivity;

/// Resolves the activity's saved accounts when an operation starts. The
/// operation retains the order, while each dispatch checks the live account.
final class ActivityInstanceRoute {
  final IDbClient _source;
  final IDbClient owner;
  final InstanceActivity activity;
  final Server primary;
  final List<Server> _configuredBackups;
  final bool requiresScopedPlayback;
  final InstanceActivityPreference _preference;
  final bool _allowSharedBackups;
  int _usedAttempts = 0;
  int _backupIndex = 0;
  final _namedBackupIndexes = <int>{};
  bool _recoveringInstances = false;
  bool _awaitingPublicMetadata;

  // One budget across initial metadata, backend retries, and alternate
  // instances. Six permits the usual primary attempt, metadata retry, two
  // backend attempts, and two named backups.
  static const _maximumAttempts = 6;

  ActivityInstanceRoute._(
    this._source,
    this.owner,
    this.activity,
    this.primary,
    List<Server> backups,
    this._preference,
    this._allowSharedBackups, {
    required this.requiresScopedPlayback,
    required bool awaitingPublicMetadata,
  })  : _configuredBackups = List.unmodifiable(backups),
        _awaitingPublicMetadata = awaitingPublicMetadata;

  bool get hasExplicitPrimary => _preference.primaryChoice != null;

  List<Server> get backups =>
      _awaitingPublicMetadata ? const [] : _configuredBackups;

  /// Unlock a direct Watch link's captured backups after listed metadata.
  void confirmPublicWatch() {
    if (_awaitingPublicMetadata &&
        _hasCurrentPreference &&
        isCurrentPrimary()) {
      _awaitingPublicMetadata = false;
    }
  }

  static Server? primaryFor(
          IDbClient owner, InstanceActivity activity, Server? current) =>
      InstanceActivityPreferences.resolvePrimary(owner, activity, current);

  static Future<ActivityInstanceRoute> resolve(
    IDbClient source,
    InstanceActivity activity, {
    required bool publicContent,
    Server? originatingAccount,
    bool captureUnboundWatchRoute = false,
    bool allowSharedBackups = true,
    bool Function(Server)? recentlyFailed,
  }) async {
    final profile = source.profileId;
    final owner = source.forProfile(profile);
    final preference = InstanceActivityPreferences.preference(owner, activity);
    // A direct Watch link can use its configured first choice, or the current
    // account when no first choice is set. Its backups need listed metadata.
    final unboundWatch = captureUnboundWatchRoute &&
        activity == InstanceActivity.video &&
        originatingAccount == null;
    final useActivityPrimary =
        publicContent || (unboundWatch && preference.primaryChoice != null);
    final Server? primary;
    if (!useActivityPrimary) {
      final selected =
          originatingAccount ?? await owner.getCurrentlySelectedServer();
      final saved = owner.getAccount(selected.accountId);
      primary = selected.profileId == profile
          ? originatingAccount == null
              ? saved ?? selected
              : saved?.url == selected.url
                  ? saved
                  : null
          : null;
    } else {
      final current = preference.primaryChoice == null
          ? await owner.getCurrentlySelectedServer()
          : null;
      primary = InstanceActivityPreferences.resolvePrimary(
          owner, activity, current,
          preference: preference);
    }
    if (source.profileId != profile || primary == null) {
      throw StateError('The activity instance is unavailable.');
    }
    final awaitingPublicMetadata = !publicContent && unboundWatch;
    final shared = allowSharedBackups && activity != InstanceActivity.downloads;
    final backups = (publicContent || awaitingPublicMetadata) &&
            preference.backups.isNotEmpty
        ? InstanceActivityPreferences.resolveBackups(
            owner, activity, primary, await owner.getServers(),
            preference: preference,
            allowSharedPlayback: shared,
            recentlyFailed: preference.backups.length == 1 &&
                    preference.backups.single ==
                        InstanceActivityPreferences.bestSaved
                ? recentlyFailed
                : null)
        : const <Server>[];
    if (source.profileId != profile) {
      throw StateError('The active profile changed.');
    }
    return ActivityInstanceRoute._(
        source, owner, activity, primary, backups, preference, shared,
        awaitingPublicMetadata: awaitingPublicMetadata,
        requiresScopedPlayback: publicContent || unboundWatch
            ? preference.primaryChoice != null ||
                preference.backups.isNotEmpty ||
                InstanceActivityPreferences.isConfigured(owner, activity)
            : originatingAccount != null);
  }

  Server? liveAccount(Server admitted) {
    if (_source.profileId != owner.profileId) return null;
    if (_sameAccount(primary, admitted)) {
      final live = owner.getAccount(primary.accountId);
      if (live == null ||
          !_sameAccount(primary, live) ||
          (_awaitingPublicMetadata && !hasExplicitPrimary && !live.inUse)) {
        return null;
      }
      return live;
    }
    final index =
        backups.indexWhere((candidate) => _sameAccount(candidate, admitted));
    if (index < 0 ||
        (_namedBackupIndexes.contains(index) && !_hasCurrentPreference)) {
      return null;
    }
    return InstanceActivityPreferences.revalidateBackup(
        owner, activity, primary, admitted,
        preference: _preference, allowSharedPlayback: _allowSharedBackups);
  }

  bool isCurrentPrimary() => accountIsCurrent(primary);

  bool sameDestinations(ActivityInstanceRoute other) =>
      activity == other.activity &&
      _sameAccount(primary, other.primary) &&
      backups.length == other.backups.length &&
      backups.indexed
          .every((entry) => _sameAccount(entry.$2, other.backups[entry.$1]));

  bool accountIsCurrent(Server account) {
    final live = liveAccount(account);
    return live?.copyWith(inUse: account.inUse, name: account.name) == account;
  }

  bool get hasAttempt => _usedAttempts < _maximumAttempts;

  bool get canRetrySameInstance {
    final remainingBackups = backups.length - _backupIndex;
    final reserved = remainingBackups.clamp(0, 2);
    return _maximumAttempts - _usedAttempts > reserved;
  }

  bool reserveSameInstanceRetry() => canRetrySameInstance && reserveAttempt();

  ActivityInstanceRoute restart() => ActivityInstanceRoute._(_source, owner,
      activity, primary, _configuredBackups, _preference, _allowSharedBackups,
      awaitingPublicMetadata: _awaitingPublicMetadata,
      requiresScopedPlayback: requiresScopedPlayback);

  bool reserveAttempt() {
    if (!hasAttempt) return false;
    _usedAttempts++;
    return true;
  }

  bool get hasBackups => hasAttempt && _backupIndex < backups.length;

  bool acquireInstanceRecovery() {
    if (_recoveringInstances || !hasBackups) return false;
    _recoveringInstances = true;
    return true;
  }

  void releaseInstanceRecovery() => _recoveringInstances = false;

  bool get _hasCurrentPreference {
    final current = InstanceActivityPreferences.preference(owner, activity);
    return current.primaryChoice == _preference.primaryChoice &&
        listEquals(current.backups, _preference.backups);
  }

  ({int index, Server account})? _nextEligibleBackup(
      bool Function(Server)? eligible) {
    if (!hasAttempt || _source.profileId != owner.profileId) return null;
    if (!_hasCurrentPreference) return null;
    for (var index = _backupIndex; index < backups.length; index++) {
      final account = liveAccount(backups[index]);
      if (account != null && (eligible == null || eligible(account))) {
        return (index: index, account: account);
      }
    }
    return null;
  }

  /// Displaying a named retry must not spend the user's next attempt.
  Server? peekNextBackup({bool Function(Server)? eligible}) =>
      _nextEligibleBackup(eligible)?.account;

  /// A button naming a destination can authorize only that exact connection.
  /// A revoked grant, new cooldown, or changed login invalidates the offer.
  Server? takeNamedBackup(Server expected, {bool Function(Server)? eligible}) {
    final next = _nextEligibleBackup(eligible);
    if (next == null ||
        next.account.copyWith(inUse: expected.inUse, name: expected.name) !=
            expected ||
        !reserveAttempt()) {
      return null;
    }
    // A named action retains its live grant through metadata and player handoff.
    _namedBackupIndexes.add(next.index);
    _backupIndex = next.index + 1;
    return next.account;
  }

  Server? takeNextBackup() {
    while (hasBackups) {
      final candidate = liveAccount(backups[_backupIndex++]);
      if (candidate != null && reserveAttempt()) return candidate;
    }
    return null;
  }

  static bool _sameAccount(Server a, Server b) =>
      a.accountId == b.accountId &&
      a.profileId == b.profileId &&
      a.url == b.url;
}
