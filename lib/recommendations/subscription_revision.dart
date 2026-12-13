import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/models/db/settings.dart';
import '../utils/interfaces/db.dart';

/// Invalidates a recommendation shelf after a follow change is committed.
final recommendationSubscriptionRevision = ValueNotifier<int>(0);

const subscriptionRecommendationCacheSetting =
    'recommendation-subscription-cache-v1';

final _pendingWrites = <String, Set<Future<void>>>{};
final _credentialChanges = <String, int>{};

bool subscriptionCredentialsChanging(String profile) =>
    _credentialChanges.containsKey(profile);

Future<T> duringSubscriptionCredentialChange<T>(
    IDbClient database, Future<T> Function() change) async {
  final profile = database.profileId;
  _credentialChanges.update(profile, (count) => count + 1, ifAbsent: () => 1);
  try {
    await invalidateStoredSubscriptionRecommendations(database);
    return await change();
  } finally {
    final pending = _credentialChanges[profile]! - 1;
    if (pending == 0) {
      _credentialChanges.remove(profile);
    } else {
      _credentialChanges[profile] = pending;
    }
    recommendationSubscriptionRevision.value++;
  }
}

Future<void> writeSubscriptionRecommendationCache(
    IDbClient database, String? value) async {
  final profile = database.profileId;
  final writes = _pendingWrites.putIfAbsent(profile, () => {});
  final complete = Completer<void>();
  writes.add(complete.future);
  try {
    if (value == null) {
      await database.deleteSetting(subscriptionRecommendationCacheSetting);
    } else {
      await database.saveSetting(
          SettingsValue(subscriptionRecommendationCacheSetting, value));
    }
  } finally {
    writes.remove(complete.future);
    if (writes.isEmpty) _pendingWrites.remove(profile);
    complete.complete();
  }
}

Future<void> invalidateStoredSubscriptionRecommendations(
    IDbClient database) async {
  final profile = database.profileId;
  // Revoke older reads before yielding. Drain writes that were admitted before
  // revocation so a slow settings store cannot resurrect their snapshots.
  final pending = _pendingWrites[profile]?.toList() ?? const <Future<void>>[];
  recommendationSubscriptionRevision.value++;
  try {
    await Future.wait(pending);
    await database.deleteSetting(subscriptionRecommendationCacheSetting);
  } on Object {
    // A completed follow or account operation remains authoritative.
  }
}
