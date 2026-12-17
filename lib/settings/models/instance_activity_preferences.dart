import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../player/models/playback_instance_fallback.dart';
import '../../utils/interfaces/db.dart';
import 'db/server.dart';
import 'db/settings.dart';

enum InstanceActivity { video, music, downloads }

/// A preference can also be captured at the start of an operation.
final class InstanceActivityPreference {
  /// Null follows the profile's current instance. An empty ID is unavailable.
  final String? primaryChoice;
  final List<String> backups;

  InstanceActivityPreference({
    this.primaryChoice,
    Iterable<String> backups = const [],
  }) : backups = List.unmodifiable(backups);
}

abstract final class InstanceActivityPreferences {
  static const bestSaved = PlaybackInstanceFallback.bestSaved;
  // This reserved prefix cannot be a raw account ID. The suffix is not an
  // encoded account, so older versions cannot mistake it for a named grant.
  static const rankedSaved = '@profile:ranked-saved';

  static bool isAutomatic(String id) => id == bestSaved || id == rankedSaved;

  static const _version = 1;
  static const _unavailable = '';

  static ValueListenable<int> get revision => PlaybackInstanceFallback.revision;

  static String _setting(InstanceActivity activity) =>
      'instanceActivityPreference.${activity.name}';

  static bool isConfigured(IDbClient owner, InstanceActivity activity) =>
      owner.getSettings(_setting(activity))?.value != null;

  /// Migrate on read until this activity is edited. An explicitly empty
  /// backup list is stored and takes precedence over the old playback setting.
  static InstanceActivityPreference preference(
      IDbClient owner, InstanceActivity activity) {
    final raw = owner.getSettings(_setting(activity))?.value;
    if (raw == null) {
      final legacy = activity == InstanceActivity.downloads
          ? null
          : PlaybackInstanceFallback.preference(owner);
      // Only an explicit per-activity save can authorize multiple automatic
      // destinations. An invalid legacy choice cannot opt a profile in.
      return InstanceActivityPreference(backups: [
        if (legacy != null) legacy == rankedSaved ? _unavailable : legacy,
      ]);
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded
          case {
            'version': final int version,
            'primary': final primary,
            'backups': final List backups,
          } when version == _version) {
        return InstanceActivityPreference(
          primaryChoice: switch (primary) {
            null => null,
            final String id => id,
            _ => _unavailable,
          },
          backups: backups.map((id) => id is String ? id : _unavailable),
        );
      }
    } on FormatException {
      // Keep a repairable choice visible and do not consult the legacy setting.
    }
    return InstanceActivityPreference(primaryChoice: _unavailable);
  }

  static String choiceId(Server account) =>
      PlaybackInstanceFallback.explicitChoiceId(account);

  /// Look up a choice for display without making a network request.
  static Server? resolveChoice(IDbClient owner, String id,
          {bool allowSharedPlayback = false}) =>
      PlaybackInstanceFallback.resolveChoice(owner, id,
          allowShared: allowSharedPlayback);

  static Future<List<Server>> primaryChoices(IDbClient source) async {
    final profile = source.profileId;
    final accounts = await source.forProfile(profile).getServers();
    return source.profileId == profile
        ? accounts
            .where((account) =>
                account.profileId == profile && _origin(account) != null)
            .toList()
        : const [];
  }

  static Future<List<Server>> backupChoices(
      IDbClient source, InstanceActivity activity, Server? primary) async {
    final profile = source.profileId;
    if (primary == null || primary.profileId != profile) return const [];
    final owner = source.forProfile(profile);
    final available = await PlaybackInstanceFallback.choicesFor(
        owner, primary, await owner.getServers(),
        allowShared: activity != InstanceActivity.downloads);
    return source.profileId == profile ? available : const [];
  }

  /// Resolve the local primary for a new operation. An unavailable explicit
  /// primary returns null so callers can ask for a replacement.
  static Server? resolvePrimary(
      IDbClient owner, InstanceActivity activity, Server? current,
      {InstanceActivityPreference? preference}) {
    final choice =
        (preference ?? InstanceActivityPreferences.preference(owner, activity))
            .primaryChoice;
    final id = choice ?? (current == null ? null : choiceId(current));
    final account = id == null ? null : resolveChoice(owner, id);
    return account != null && _origin(account) != null ? account : null;
  }

  /// Check a named backup against the effective primary and current access.
  /// Only public playback callers may opt into shared routes.
  static Server? resolveBackupChoice(
      IDbClient owner, InstanceActivity activity, Server primary, String id,
      {bool allowSharedPlayback = false}) {
    if (primary.profileId != owner.profileId) return null;
    final account = resolveChoice(owner, id,
        allowSharedPlayback:
            allowSharedPlayback && activity != InstanceActivity.downloads);
    return account != null &&
            PlaybackInstanceFallback.eligibleBackup(primary, account)
        ? account
        : null;
  }

  /// Resolve eligible backups in order with one attempt per origin. The local
  /// account list is only used for standalone automatic choices.
  static List<Server> resolveBackups(
    IDbClient owner,
    InstanceActivity activity,
    Server primary,
    Iterable<Server> localAccounts, {
    InstanceActivityPreference? preference,
    bool allowSharedPlayback = false,
    bool Function(Server)? recentlyFailed,
  }) {
    final order =
        (preference ?? InstanceActivityPreferences.preference(owner, activity))
            .backups;
    if (_isRanked(order)) {
      if (activity == InstanceActivity.downloads) return const [];
      final ranked = PlaybackInstanceFallback.rankedTargets(
          owner,
          primary,
          [
            for (final account in localAccounts)
              if (account.profileId == owner.profileId)
                if (resolveChoice(owner, choiceId(account)) case final live?)
                  live,
          ],
          recentlyFailed: recentlyFailed);
      return order.single == bestSaved ? ranked.take(1).toList() : ranked;
    }

    final origins = <String>{};
    return [
      for (final id in order)
        if (resolveBackupChoice(owner, activity, primary, id,
                allowSharedPlayback: allowSharedPlayback)
            case final account?)
          if (origins.add(_origin(account)!) &&
              recentlyFailed?.call(account) != true)
            account,
    ];
  }

  /// Recheck a backup selected for this operation. An operation can pass its
  /// captured preference so later edits only affect future operations, while
  /// sharing revocation and account removal still take effect immediately.
  static Server? revalidateBackup(
    IDbClient owner,
    InstanceActivity activity,
    Server primary,
    Server candidate, {
    InstanceActivityPreference? preference,
    bool allowSharedPlayback = false,
  }) {
    final order =
        (preference ?? InstanceActivityPreferences.preference(owner, activity))
            .backups;
    final live = resolveBackupChoice(
        owner, activity, primary, choiceId(candidate),
        allowSharedPlayback: allowSharedPlayback);
    if (live == null || live.url != candidate.url) return null;
    if (_isRanked(order)) {
      return activity != InstanceActivity.downloads &&
              live.profileId == owner.profileId
          ? live
          : null;
    }
    for (final id in order) {
      final allowed = resolveBackupChoice(owner, activity, primary, id,
          allowSharedPlayback: allowSharedPlayback);
      if (allowed?.profileId == live.profileId &&
          allowed?.accountId == live.accountId) {
        return live;
      }
    }
    return null;
  }

  static Future<void> save(IDbClient source, InstanceActivity activity,
      InstanceActivityPreference value) async {
    final profile = source.profileId;
    final owner = source.forProfile(profile);
    final accounts = await owner.getServers();
    final local = accounts.where((account) => account.profileId == profile);
    final current = local.where((account) => account.inUse).firstOrNull ??
        local.firstOrNull;
    final primary = resolvePrimary(owner, activity, current, preference: value);
    if (value.primaryChoice != null && primary == null) {
      throw StateError('The selected first instance is unavailable.');
    }

    final backups = <String>[];
    if (_isRanked(value.backups)) {
      if (primary == null ||
          activity == InstanceActivity.downloads ||
          !local.any((account) =>
              PlaybackInstanceFallback.eligibleBackup(primary, account))) {
        throw StateError('Best saved instance is unavailable.');
      }
      backups.add(value.backups.single);
    } else {
      final origins = <String>{};
      for (final id in value.backups) {
        final account = primary == null
            ? null
            : resolveBackupChoice(owner, activity, primary, id,
                allowSharedPlayback: true);
        if (account == null || !origins.add(_origin(account)!)) {
          throw StateError('A backup instance is unavailable or duplicated.');
        }
        backups.add(choiceId(account));
      }
    }

    if (source.profileId != profile) {
      throw StateError('The active profile changed.');
    }
    await owner.saveSetting(SettingsValue(
        _setting(activity),
        jsonEncode({
          'version': _version,
          'primary': value.primaryChoice == null ? null : choiceId(primary!),
          'backups': backups,
        })));
    PlaybackInstanceFallback.notifyChanged();
  }

  static bool sameOrigin(Server a, Server b) {
    final origin = _origin(a);
    return origin != null && origin == _origin(b);
  }

  static bool _isRanked(List<String> order) =>
      order.length == 1 && isAutomatic(order.single);

  static String? _origin(Server account) =>
      PlaybackInstanceFallback.eligibleOrigin(account);
}
