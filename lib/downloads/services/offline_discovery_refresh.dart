import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

import '../../globals.dart';
import '../../music/models/music_track.dart';
import '../../music/services/music_catalog_service.dart';
import '../../music/services/music_recommendation_playability.dart';
import '../../music/services/music_visibility.dart';
import '../../network/connectivity.dart';
import '../../recommendations/recommendation_service.dart';
import '../states/download_manager.dart';

const _android = MethodChannel('videre/offline_discovery');
final _log = Logger('OfflineDiscoveryRefresh');

bool get offlineDiscoverySchedulingAvailable =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Android WorkManager starts the same retained Flutter engine as the phone,
/// the media session and Android Auto. A cold job never opens a second cache
/// or holds up a foreground app that is already starting.
Future<void> startOfflineDiscoveryRefresh(DownloadManagerCubit manager) async {
  if (!offlineDiscoverySchedulingAvailable) return;
  Future<void> writes = Future.value();
  Future<void> reconcile() {
    return writes = writes.then((_) async {
      final enabled = db
              .forProfile(db.profileId)
              .getSettings(offlineDiscoveryAutomaticSetting)
              ?.value ==
          'true';
      await _android.invokeMethod<void>('schedule', enabled);
    }).catchError((Object error) {
      _log.warning(
          'Could not update Discover background work', error.runtimeType);
    });
  }

  int? currentRun;
  _android.setMethodCallHandler((call) async {
    final run = call.arguments;
    if (run is! int) return false;
    switch (call.method) {
      case 'refresh':
        if (currentRun != null) return false;
        currentRun = run;
        try {
          await manager.allowScheduledOfflineRefresh();
          final finished =
              await _refresh(manager, canContinue: () => currentRun == run);
          if (!finished && currentRun == run) {
            manager.pauseScheduledOfflineRefresh();
          }
          return finished;
        } finally {
          if (currentRun == run) currentRun = null;
        }
      case 'stop':
        if (currentRun == run) {
          currentRun = null;
          manager.pauseScheduledOfflineRefresh();
        }
        return true;
    }
    return false;
  });
  manager.onDiscoveryScheduleChanged = reconcile;
  try {
    await _android.invokeMethod<void>('ready');
    await reconcile();
  } on PlatformException catch (error) {
    _log.warning('Could not start Discover background work', error.code);
  } on MissingPluginException {
    _log.warning('Discover background work is unavailable on this engine');
  }
}

Future<bool> _refresh(DownloadManagerCubit manager,
    {bool Function()? canContinue}) async {
  try {
    final database = db;
    final profileId = database.profileId;
    final revision = manager.offlineDiscoveryRevision;
    final owner = database.forProfile(profileId);
    final enabled =
        owner.getSettings(offlineDiscoveryAutomaticSetting)?.value == 'true';
    if (!enabled) return true;
    bool current() =>
        canContinue?.call() != false &&
        !manager.isClosed &&
        identical(db, database) &&
        database.profileId == profileId &&
        manager.offlineDiscoveryRevision == revision &&
        manager.offlineDiscoveryStatus(profileId).automatic;
    if (!current()) return false;
    final connection = await readDownloadConnectivity();
    if (!current() || !connection.wifi || !connection.online) return false;
    final status = manager.offlineDiscoveryStatus(profileId);
    if (status.refreshing) return manager.waitForOfflineDiscovery(profileId);
    final now = DateTime.now().toUtc();
    if (status.lastRefresh case final last?
        when now.difference(last) < const Duration(hours: 18)) {
      return true;
    }

    final recommendations =
        RecommendationService.forProfile(database, profileId);
    final visibility = MusicVisibility.forProfile(database, profileId);
    if (!current()) return false;
    final scope = (
      recommendations.generation(RecommendationDomain.music),
      recommendations.interestsRevision(RecommendationDomain.music)
    );
    bool currentTaste() =>
        current() &&
        scope ==
            (
              recommendations.generation(RecommendationDomain.music),
              recommendations.interestsRevision(RecommendationDomain.music)
            );
    final queries = [
      if (recommendations.canDiscoverInterests(RecommendationDomain.music)) ...{
        ...recommendations.explicitInterests(RecommendationDomain.music),
        ...recommendations.subscriptionInterests(RecommendationDomain.music)
      }
    ];
    final previous = manager.offlineDiscoveryIds(profileId).toSet();
    final alternatives = queries.isEmpty ? 1 : queries.length.clamp(1, 2);
    final day = now.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    final playability =
        MusicRecommendationPlayability.forProfile(database, profileId);
    for (var attempt = 0; attempt < alternatives; attempt++) {
      final wifi = await readDownloadConnectivity();
      if (!currentTaste() || !wifi.wifi || !wifi.online) return false;
      final List<MusicTrack> candidates = queries.isEmpty
          ? await musicCatalogService.getDiscoverySongs(
              excludeVideoIds: previous,
              includePlaybackWindow: true,
              isCurrent: currentTaste)
          : await musicCatalogService.getInterestSongs(
              queries[(day + attempt) % queries.length],
              excludeVideoIds: previous,
              includePlaybackWindow: true,
              isCurrent: currentTaste);
      if (!currentTaste()) return false;
      bool visible(MusicTrack track) => !visibility.isSnoozed(track.videoId);
      final admitted = recommendations.eligibleMusic(candidates.where(visible));
      final result =
          await recommendations.rankMusic(admitted, surface: 'discover');
      if (!currentTaste()) return false;
      final rankedIds = result.items.map((row) => row.item.videoId).toSet();
      final ranked = [
        for (final row in result.items) row.item,
        ...admitted.where((track) => !rankedIds.contains(track.videoId)),
      ].where(visible);
      final suitable = await playability.filter(ranked,
          toVideo: (track) => track.toVideo(), isCurrent: currentTaste);
      if (!currentTaste()) return false;
      final picks = recommendations
          .eligibleMusic(suitable.where(visible))
          .take(8)
          .map((track) => track.toVideo())
          .toList();
      if (picks.isEmpty) continue;
      final accepted =
          await manager.setOfflineDiscovery(profileId, picks, automatic: true);
      return accepted && await manager.waitForOfflineDiscovery(profileId);
    }
    return true;
  } catch (error) {
    _log.fine('Discover refresh did not finish', error.runtimeType);
    return false;
  }
}
