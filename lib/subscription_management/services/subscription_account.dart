import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../globals.dart' show db, fileDb, service;
import '../../recommendations/subscription_revision.dart';
import '../../settings/models/db/server.dart';
import '../../settings/models/db/settings.dart';
import '../../settings/models/errors/no_server_selected.dart';
import '../../utils/interfaces/db.dart';
import '../../videos/services/watch_history.dart';

/// The account used for subscriptions, scoped to one Videre profile.
abstract final class SubscriptionAccount {
  static final revision = ValueNotifier<int>(0);

  /// Identifies a channel whose selected account accepted a membership write.
  static final membershipChanged = ValueNotifier<
      ({
        String profile,
        int session,
        int revision,
        String? preference,
        String accountId,
        String channelId,
        int change,
      })?>(null);

  /// Identifies the subscription source presented by an open confirmation.
  static ({String profile, int session, int revision, String? preference})
      get currentSelection => (
            profile: db.profileId,
            session: service.sessionRevision,
            revision: revision.value,
            preference: db.getSettings(subscriptionAccountSetting)?.value,
          );

  /// Null follows the playback account. A saved ID remains explicit even if
  /// the account was removed or signed out.
  static Future<String?> preference(IDbClient owner) async =>
      owner.getSettings(subscriptionAccountSetting)?.value;

  /// A login or logout can replace the identity behind the same saved account.
  /// Reload mounted subscription views only for the profile's selected source.
  static void credentialsChanged(
      IDbClient database, Server before, Server after) {
    if (database.profileId != after.profileId ||
        (before.authToken == after.authToken &&
            before.sidCookie == after.sidCookie)) {
      return;
    }
    final source = database.getSettings(subscriptionAccountSetting)?.value;
    if (source == null ? after.inUse : source == after.accountId) {
      revision.value++;
    }
  }

  static Future<List<Server>> choices(IDbClient owner) async => (await owner
          .getServers())
      .where((account) =>
          account.profileId == owner.profileId && hasHistoryAccount(account))
      .toList();

  static Future<Server?> resolve(IDbClient owner) async {
    final id = await preference(owner);
    final Server? account;
    try {
      account = id == null
          ? await owner.getCurrentlySelectedServer()
          : owner.getAccount(id);
    } on NoServerSelected {
      return null;
    }
    return account != null &&
            account.profileId == owner.profileId &&
            hasHistoryAccount(account)
        ? account
        : null;
  }

  static Future<void> save(IDbClient owner, String? accountId) async {
    final database = owner.forProfile(owner.profileId);
    if (accountId != null) {
      final account = database.getAccount(accountId);
      if (account == null || !hasHistoryAccount(account)) {
        throw StateError('The subscription account is no longer signed in.');
      }
    }
    if (accountId == await preference(database)) return;
    Future<void> persist() => accountId == null
        ? database.deleteSetting(subscriptionAccountSetting)
        : database
            .saveSetting(SettingsValue(subscriptionAccountSetting, accountId));
    // The background worker only has a playback-account mirror. Keep its
    // conservative source check synchronized with the foreground setting.
    if (Platform.isAndroid) {
      await fileDb
          .forProfile(database.profileId)
          .setSubscriptionNotificationAccountId(accountId, commit: persist);
    } else {
      await persist();
    }
    revision.value++;
    await invalidateStoredSubscriptionRecommendations(database);
  }
}
