import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:workmanager/workmanager.dart';

import '../../desktop/desktop_periodic_task.dart';
import '../../globals.dart';
import '../../network/native_proxy_http_client.dart';
import '../../utils/sembast_sqflite_database.dart';
import '../../workmanager.dart' show callbackDispatcher;
import 'podcast_feed_service.dart';
import 'podcast_library_service.dart';

const podcastRefreshTaskName = 'Videre RSS feed refresh';
const _refreshPortName = 'videre.podcast-library-changed';
const _pollInterval = Duration(minutes: 15);
final _log = Logger('PodcastBackgroundRefresh');
final _desktopRefresh = DesktopPeriodicTask(podcastRefreshTaskName);
ReceivePort? _refreshPort;
Future<void> _scheduleWrites = Future.value();

/// The foreground engine installs the library hook even if no feeds exist
/// yet. KEEP leaves an existing worker's timer untouched on each app launch.
Future<void> startPodcastBackgroundRefresh() async {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.linux)) {
    return;
  }
  if (defaultTargetPlatform == TargetPlatform.android && _refreshPort == null) {
    final port = ReceivePort();
    // A restarted foreground engine can leave its port name in the VM.
    IsolateNameServer.removePortNameMapping(_refreshPortName);
    if (IsolateNameServer.registerPortWithName(
        port.sendPort, _refreshPortName)) {
      _refreshPort = port;
      port.listen((_) => unawaited(reloadPodcastSubscriptions()));
    } else {
      port.close();
    }
  }
  PodcastLibraryService.scheduleChanged = _reconcileSchedule;
  await _reconcileSchedule();
}

Future<void> _reconcileSchedule() {
  // Read the latest committed state after earlier register/cancel operations.
  // A slow registration must not win over a later change to Manual.
  return _scheduleWrites = _scheduleWrites.then((_) async {
    final database = db;
    if (database is SembastSqfDb) await syncPodcastRefreshSchedule(database);
  }).catchError((Object error) {
    _log.warning(
        'Could not update RSS background work (${error.runtimeType}).');
  });
}

@visibleForTesting
Future<void> syncPodcastRefreshSchedule(SembastSqfDb database) async {
  final profiles = await database.readExistingProfiles();
  var enabled = false;
  for (final profile in profiles) {
    final library = PodcastLibraryService.forProfile(database, profile.id);
    if (await library.hasAutomaticRefresh() &&
        database.profileExists(profile.id)) {
      enabled = true;
      break;
    }
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
    if (!enabled) {
      _desktopRefresh.stop();
    } else {
      _desktopRefresh.start(
          owner: database,
          interval: _pollInterval,
          run: (current) => refreshDuePodcasts(database,
              feedService: PodcastFeedService(), isCurrent: current));
    }
    return;
  }
  final scheduler = Workmanager();
  if (!enabled) {
    await scheduler.cancelByUniqueName(podcastRefreshTaskName);
    return;
  }
  await scheduler.initialize(callbackDispatcher);
  await scheduler.registerPeriodicTask(
      podcastRefreshTaskName, podcastRefreshTaskName,
      frequency: _pollInterval,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep);
}

/// The OS worker may commit in another engine or while the UI is suspended.
/// Re-read the active profile's cache; this never contacts its publisher.
Future<void> reloadPodcastSubscriptions() async {
  try {
    final database = db;
    if (database is! SembastSqfDb) return;
    await PodcastLibraryService.forProfile(database, database.profileId)
        .reload();
  } catch (error) {
    _log.warning('Could not reload the RSS library (${error.runtimeType}).');
  }
}

Future<bool> runPodcastBackgroundTask() async {
  try {
    final database = await SembastSqfDb.openForPodcastWorker();
    try {
      await refreshDuePodcasts(database,
          feedService: PodcastFeedService(
              createClient: () => NativeProxyHttpClient.podcast()));
    } finally {
      await database.close();
      IsolateNameServer.lookupPortByName(_refreshPortName)?.send(true);
    }
    return true;
  } catch (error) {
    _log.warning(
        'RSS background work could not finish (${error.runtimeType}).');
    return false;
  }
}

@visibleForTesting
Future<void> refreshDuePodcasts(SembastSqfDb database,
    {required PodcastFeedService feedService,
    bool Function()? isCurrent}) async {
  final now = DateTime.now().toUtc();
  final due = <({PodcastLibraryService library, String id, DateTime dueAt})>[];
  for (final profile in await database.readExistingProfiles()) {
    final library = PodcastLibraryService.forProfile(database, profile.id,
        feedService: feedService);
    for (final feed in library.feeds) {
      final deadline = feed.nextRefreshAt;
      if (deadline != null && !deadline.isAfter(now)) {
        due.add((library: library, id: feed.id, dueAt: deadline));
      }
    }
  }
  due.sort((a, b) => a.dueAt.compareTo(b.dueAt));
  final elapsed = Stopwatch()..start();
  var next = 0;
  // Leave time for the current bounded publisher requests to finish before
  // Android's worker deadline. Oldest due feeds get the next turn.
  Future<void> drain() async {
    while (next < due.length && elapsed.elapsed < const Duration(minutes: 7)) {
      if (isCurrent != null && !isCurrent()) return;
      final entry = due[next++];
      try {
        await entry.library.refreshIfDue(entry.id, isCurrent: isCurrent);
      } catch (error) {
        // The library retains its cached episodes and records a retry deadline.
        // One unavailable publisher never stops another profile's subscriptions.
        _log.fine(
            'An RSS subscription could not refresh (${error.runtimeType}).');
      }
    }
  }

  await Future.wait([drain(), drain()]);
}
