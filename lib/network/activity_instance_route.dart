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
  List<Server> _configuredBackups;
  final bool requiresScopedPlayback;
  final bool isPlaybackChoice;
  final InstanceActivityPreference _preference;
  final bool _allowSharedBackups;
  final bool _allowRankedBackup;
  int _usedAttempts = 0;
  int _backupIndex = 0;
  final _namedBackupIndexes = <int>{};
  bool _recoveringInstances = false;
  bool _awaitingPublicMetadata;
  bool _publicContent;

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
    required bool allowRankedBackup,
    required this.requiresScopedPlayback,
    required bool awaitingPublicMetadata,
    required bool publicContent,
    this.isPlaybackChoice = false,
  })  : _configuredBackups = List.unmodifiable(backups),
        _allowRankedBackup = allowRankedBackup,
        _awaitingPublicMetadata = awaitingPublicMetadata,
        _publicContent = publicContent;

  bool get hasExplicitPrimary => _preference.primaryChoice != null;

  /// Public provenance captured by the caller or confirmed for a Watch link.
  bool get publicContent => _publicContent;

  /// Automatic choices use local reliability. Named backups retain their
  /// explicit order even when a recent attempt failed.
  bool get usesRankedBackup => _allowRankedBackup;

  bool get _multipleRanked =>
      _allowRankedBackup &&
      _preference.backups.single == InstanceActivityPreferences.rankedSaved;

  List<Server> get backups =>
      _awaitingPublicMetadata ? const [] : _configuredBackups;

  /// Unlock a direct Watch link's captured backups after listed metadata.
  void confirmPublicWatch() {
    if (_awaitingPublicMetadata && hasCurrentPreference && isCurrentPrimary()) {
      _awaitingPublicMetadata = false;
      _publicContent = true;
    }
  }

  static Server? primaryFor(
          IDbClient owner, InstanceActivity activity, Server? current) =>
      InstanceActivityPreferences.resolvePrimary(owner, activity, current);

  /// Limit an explicit player choice to one saved account for this recording.
  static ActivityInstanceRoute forPlaybackChoice(
      IDbClient source, InstanceActivity activity, Server choice) {
    final owner = source.forProfile(source.profileId);
    final live = owner.getAccount(choice.accountId);
    if (activity == InstanceActivity.downloads ||
        live == null ||
        live.profileId != owner.profileId ||
        live.copyWith(inUse: choice.inUse, name: choice.name) != choice) {
      throw StateError('The chosen playback connection changed.');
    }
    return ActivityInstanceRoute._(source, owner, activity, live, const [],
        InstanceActivityPreferences.preference(owner, activity), false,
        allowRankedBackup: false,
        awaitingPublicMetadata: false,
        publicContent: false,
        requiresScopedPlayback: true,
        isPlaybackChoice: true);
  }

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
    final allowBackups = publicContent || awaitingPublicMetadata;
    final allowRankedBackup = allowBackups &&
        activity != InstanceActivity.downloads &&
        preference.backups.length == 1 &&
        InstanceActivityPreferences.isAutomatic(preference.backups.single);
    final shared = allowSharedBackups && activity != InstanceActivity.downloads;
    final backups = allowBackups && preference.backups.isNotEmpty
        ? InstanceActivityPreferences.resolveBackups(owner, activity, primary,
            allowRankedBackup ? await owner.getServers() : const <Server>[],
            preference: preference,
            allowSharedPlayback: shared,
            recentlyFailed: allowRankedBackup ? recentlyFailed : null)
        : const <Server>[];
    if (source.profileId != profile) {
      throw StateError('The active profile changed.');
    }
    return ActivityInstanceRoute._(
        source, owner, activity, primary, backups, preference, shared,
        allowRankedBackup: allowRankedBackup,
        awaitingPublicMetadata: awaitingPublicMetadata,
        publicContent: publicContent,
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
        ((_multipleRanked || _namedBackupIndexes.contains(index)) &&
            !hasCurrentPreference)) {
      return null;
    }
    return InstanceActivityPreferences.revalidateBackup(
        owner, activity, primary, admitted,
        preference: _preference, allowSharedPlayback: _allowSharedBackups);
  }

  bool isCurrentPrimary() => accountIsCurrent(primary);

  bool sameDestinations(ActivityInstanceRoute other) =>
      activity == other.activity &&
      isPlaybackChoice == other.isPlaybackChoice &&
      _sameAccount(primary, other.primary) &&
      backups.length == other.backups.length &&
      backups.indexed
          .every((entry) => _sameAccount(entry.$2, other.backups[entry.$1]));

  bool accountIsCurrent(Server account) {
    final live = liveAccount(account);
    return live?.copyWith(inUse: account.inUse, name: account.name) == account;
  }

  bool get hasAttempt => _usedAttempts < _maximumAttempts;

  bool get _canSelectRankedBackup =>
      _allowRankedBackup &&
      !_awaitingPublicMetadata &&
      _backupIndex == 0 &&
      _source.profileId == owner.profileId;

  bool get canRetrySameInstance {
    final remainingBackups = _canSelectRankedBackup && backups.isEmpty
        ? 1
        : backups.length - _backupIndex;
    final reserved = remainingBackups.clamp(0, 2);
    return _maximumAttempts - _usedAttempts > reserved;
  }

  bool reserveSameInstanceRetry() => canRetrySameInstance && reserveAttempt();

  ActivityInstanceRoute restart() => ActivityInstanceRoute._(_source, owner,
      activity, primary, _configuredBackups, _preference, _allowSharedBackups,
      allowRankedBackup: _allowRankedBackup,
      awaitingPublicMetadata: _awaitingPublicMetadata,
      publicContent: _publicContent,
      requiresScopedPlayback: requiresScopedPlayback,
      isPlaybackChoice: isPlaybackChoice);

  bool reserveAttempt() {
    if (!hasAttempt) return false;
    _usedAttempts++;
    return true;
  }

  bool get hasBackups =>
      hasAttempt && (_canSelectRankedBackup || _backupIndex < backups.length);

  /// Promote only an already admitted, untried backup. A search observation
  /// changes the order for this recording and never adds a destination.
  bool preferUntriedMusicBackup(bool Function(Server) matchesHint) {
    if (activity != InstanceActivity.music ||
        !hasBackups ||
        !hasCurrentPreference) {
      return false;
    }
    for (var index = _backupIndex; index < backups.length; index++) {
      final live = liveAccount(backups[index]);
      if (live == null || !matchesHint(live)) continue;
      if (index != _backupIndex) {
        final ordered = backups.toList();
        ordered.insert(_backupIndex, ordered.removeAt(index));
        _configuredBackups = List.unmodifiable(ordered);
      }
      return true;
    }
    return false;
  }

  /// Reselect an unavailable first choice before dispatch. Once a ranked
  /// list is in use, skip newly unavailable entries without revisiting any
  /// earlier origin or losing the route for an open decoder.
  Future<void> refreshUnavailableRankedBackup(
      bool Function(Server) eligible) async {
    if (_multipleRanked && _backupIndex > 0) {
      while (hasAttempt && _backupIndex < backups.length) {
        final live = liveAccount(backups[_backupIndex]);
        if (live != null && eligible(live)) break;
        _backupIndex++;
      }
      return;
    }

    bool needsSelection() {
      if (!_canSelectRankedBackup || !hasAttempt) return false;
      final backup = _configuredBackups.firstOrNull;
      final live = backup == null ? null : liveAccount(backup);
      return live == null || !eligible(live);
    }

    if (!needsSelection()) return;
    final accounts = await owner.getServers();
    if (!needsSelection()) return;
    _configuredBackups = List.unmodifiable(
        InstanceActivityPreferences.resolveBackups(
            owner, activity, primary, accounts,
            preference: _preference,
            recentlyFailed: (account) => !eligible(account)));
  }

  bool acquireInstanceRecovery() {
    if (_recoveringInstances || !hasBackups) return false;
    _recoveringInstances = true;
    return true;
  }

  void releaseInstanceRecovery() => _recoveringInstances = false;

  /// A prepared route can start a new operation only with its saved order.
  bool get hasCurrentPreference {
    final current = InstanceActivityPreferences.preference(owner, activity);
    return current.primaryChoice == _preference.primaryChoice &&
        listEquals(current.backups, _preference.backups);
  }

  ({int index, Server account})? _nextEligibleBackup(
      bool Function(Server)? eligible) {
    if (!hasAttempt || _source.profileId != owner.profileId) return null;
    if (!hasCurrentPreference) return null;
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

  Server? takeNextBackup({bool Function(Server)? eligible}) {
    while (hasAttempt && _backupIndex < backups.length) {
      final candidate = liveAccount(backups[_backupIndex++]);
      if (candidate != null &&
          eligible?.call(candidate) != false &&
          reserveAttempt()) {
        return candidate;
      }
    }
    return null;
  }

  /// An automatic backup rejected before its request leaves the attempt
  /// available. Best saved can select a different account in that same slot.
  void releaseUndispatchedBackup() {
    assert(_recoveringInstances && _backupIndex > 0 && _usedAttempts > 0);
    _usedAttempts--;
    if (_allowRankedBackup && !_multipleRanked) _backupIndex = 0;
  }

  void stopWatchBackups() {
    assert(activity == InstanceActivity.video &&
        _recoveringInstances &&
        _backupIndex > 0);
    _backupIndex = backups.length;
  }

  /// A canceled speculative Watch read did not establish whether the backup
  /// can play the recording. Keep it eligible, but charge the spent attempt.
  void restoreCancelledBackup() {
    assert(_recoveringInstances && _backupIndex > 0 && _usedAttempts > 0);
    _backupIndex--;
  }

  /// A usable speculative reply can lose while the primary finishes checking
  /// a refusal or succeeds. Keep its explicit/manual destination available,
  /// but retain the spent attempt in the operation budget.
  void restoreLoadedWatchBackup(Server target) {
    if (activity == InstanceActivity.video &&
        !_recoveringInstances &&
        _backupIndex > 0 &&
        _sameAccount(backups[_backupIndex - 1], target)) {
      _backupIndex--;
    }
  }

  static bool _sameAccount(Server a, Server b) =>
      a.accountId == b.accountId &&
      a.profileId == b.profileId &&
      a.url == b.url;
}
