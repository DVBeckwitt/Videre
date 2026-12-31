import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:clipious/desktop/desktop_periodic_task.dart';
import 'package:clipious/l10n/app_languages.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:intl/intl.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/subscription_notifications.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/file_db.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:logging/logging.dart';
import 'package:workmanager/workmanager.dart';

import 'notifications/notifications.dart';
import 'podcasts/services/podcast_background_refresh.dart';
import 'videos/models/user_feed.dart';
import 'videos/models/video.dart';
import 'videos/services/watch_history.dart' show hasHistoryAccount;
import 'network/native_proxy_http_client.dart';
import 'service.dart';

var log = Logger('background-task');
const taskName = "Clipious background refresh task";
final _desktopRefresh = DesktopPeriodicTask(taskName);

Future<void> configureBackgroundService(SettingsCubit settings) async {
  if (useDesktopNotifications) {
    await setupTasks(settings);
    return;
  }
  if (settings.state.backgroundNotifications) {
    await Workmanager().initialize(callbackDispatcher);
  }
}

Future<void> setupTasks(SettingsCubit settings) async {
  if (useDesktopNotifications) {
    if (settings.isClosed || !settings.state.backgroundNotifications) {
      _desktopRefresh.stop();
      return;
    }
    final source = db;
    final profile = source.profileId;
    _desktopRefresh.start(
        owner: (settings, source, profile),
        interval: Duration(
            hours: settings.state.backgroundNotificationFrequency.clamp(1, 24)),
        run: (current) async {
          bool enabled() =>
              current() &&
              !settings.isClosed &&
              settings.state.backgroundNotifications &&
              identical(db, source) &&
              db.profileId == profile &&
              NotificationController.canHandleActions();
          if (enabled() && await desktopNotificationsAvailable() && enabled()) {
            await checkForNewVideos(isActive: enabled);
          }
        });
    return;
  }
  try {
    await Workmanager().cancelByUniqueName(taskName);
  } catch (e) {
    log.fine('task not registered');
    // fail silently in case no tasks have been already defined
  }
  // Disabling notifications can finish while cancellation is awaiting Android.
  if (settings.isClosed || !settings.state.backgroundNotifications) return;
  await Workmanager().registerPeriodicTask(taskName, taskName,
      frequency: kDebugMode
          ? const Duration(seconds: 15)
          : Duration(hours: settings.state.backgroundNotificationFrequency),
      constraints: Constraints(
          networkType: NetworkType.connected, requiresBatteryNotLow: true));
}

Future<void> stopTasks() async {
  if (useDesktopNotifications) {
    _desktopRefresh.stop();
    return;
  }
  await Workmanager().cancelByUniqueName(taskName);
}

@pragma(
    'vm:entry-point') // Mandatory if the App is obfuscated or using Flutter 3.1+
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    log.info(
        "Native called background task: $task"); //simpleTask will be emitted here.
    if (task == taskName) {
      await _backgroundCheck();
    } else if (task == podcastRefreshTaskName) {
      return runPodcastBackgroundTask();
    }
    return Future.value(true);
  });
}

Future<void> _backgroundCheck() async {
  try {
    Logger.root.level =
        kDebugMode ? Level.FINEST : Level.INFO; // defaults to Level.INFO
    Logger.root.onRecord.listen((record) async {
      debugPrint(
          '[${record.level.name}] [${record.loggerName}] ${record.message}');
    });
    db = FileDB();
    // The native transport reads the live, atomic proxy policy. A worker must
    // not retain a direct-connection snapshot while foreground settings change.
    service = Service(httpClient: NativeProxyHttpClient());
    await checkForNewVideos();
  } catch (e) {
    log.severe("Error while running workmanager", e);
    rethrow;
  }
}

@visibleForTesting
Future<void> checkForNewVideos({bool Function()? isActive}) async {
  final source = db;
  final client = service;
  Server server;
  try {
    server = await source.getCurrentlySelectedServer();
  } catch (_) {
    // New profiles may not have an account yet.
    return;
  }
  if (isActive != null && !isActive()) return;
  final check = _NotificationCheck(
      source, client, server, fileDb.forAccount(server),
      isActive: isActive);
  try {
    final account = await _subscriptionNotificationAccount(source);
    if (account != null && account.profileId == server.profileId) {
      await _handleSubscriptionsNotifications(_NotificationCheck(
          source, client, account, fileDb.forAccount(account),
          subscriptions: true, isActive: isActive));
    }
  } catch (error) {
    log.warning(
        'Subscription notifications could not be refreshed', error.runtimeType);
  }
  if (!await check.isCurrent()) return;
  await _handleChannelNotifications(check);
  if (!await check.isCurrent()) return;
  await _handlePlaylistNotifications(check);
  if (await check.isCurrent()) check.rethrowRequestFailure();
}

Future<Server?> _subscriptionNotificationAccount(IDbClient source) async {
  if (source is! FileDB) {
    return SubscriptionAccount.resolve(source.forProfile(source.profileId));
  }
  final settings = await source.getGenericSettings();
  final server = settings.server;
  final explicit = settings.subscriptionNotificationAccountId;
  // The background file mirror holds credentials for the playback account.
  // A different explicit source stops the worker from polling that account.
  if (server == null ||
      (explicit != null && explicit != server.accountId) ||
      !hasHistoryAccount(server)) {
    return null;
  }
  return server;
}

/// A worker owns the account it started with. Neither a late HTTP response nor
/// a changed global selection may send another person's notifications.
class _NotificationCheck {
  final IDbClient source;
  final Service client;
  final Server server;
  final FileDB files;
  final bool subscriptions;
  final bool Function()? isActive;

  _NotificationCheck(this.source, this.client, this.server, this.files,
      {this.subscriptions = false, this.isActive});

  (Object, StackTrace)? _requestFailure;

  Future<T?> fetch<T extends Object>(Future<T> Function() request) async {
    try {
      return await request();
    } catch (error, trace) {
      // Check the remaining sources before reporting the first failed request.
      _requestFailure ??= (error, trace);
      return null;
    }
  }

  void rethrowRequestFailure() {
    if (_requestFailure case (final error, final trace)) {
      Error.throwWithStackTrace(error, trace);
    }
  }

  Future<bool> isCurrent([Future<bool> Function()? stillUnread]) async {
    if (!identical(db, source) || isActive?.call() == false) return false;
    try {
      if (stillUnread != null && !await stillUnread()) return false;
      final selected = subscriptions
          ? await _subscriptionNotificationAccount(source)
          : await source.getCurrentlySelectedServer();
      return identical(db, source) &&
          isActive?.call() != false &&
          selected != null &&
          selected.profileId == server.profileId &&
          selected.accountId == server.accountId &&
          selected.url == server.url &&
          selected.gatewayEnabled == server.gatewayEnabled &&
          selected.authToken == server.authToken &&
          selected.sidCookie == server.sidCookie &&
          mapEquals(selected.customHeaders, server.customHeaders);
    } catch (_) {
      return false;
    }
  }

  Map<String, String> payload(Map<String, String> content) => {
        ...content,
        'profileId': server.profileId,
        'accountId': server.accountId,
      };

  // Stable across isolates and app restarts, unlike String.hashCode. Keep the
  // result inside the notification type's reserved ID range.
  int notificationId(String entity) {
    var hash = 0x811c9dc5;
    for (final unit
        in '${server.profileId}\u0000${server.accountId}\u0000$entity'
            .codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return (hash & 0x7fffffff) % 1000000;
  }

  Future<void> send(String title, String message,
      {required NotificationTypes type,
      required Map<String, String> content,
      required Future<bool> Function() stillUnread,
      required String entity}) async {
    if (!await isCurrent(stillUnread)) return;
    final id = notificationId(entity);
    await sendNotification(title, message,
        type: type, payload: payload(content), id: id);
    // A visit, a removed bell or a profile switch can race native publication.
    if (!await isCurrent(stillUnread)) {
      await cancelNotification(type.idSpace + id);
    }
  }
}

Future<AppLocalizations> getLocalization([FileDB? settings]) async {
  final locale = parseSavedLocale(await (settings ?? fileDb).getLocale()) ??
      parseSavedLocale(Intl.getCurrentLocale()) ??
      const Locale('en');
  return AppLocalizations.delegate.load(locale);
}

Future<void> _handlePlaylistNotifications(_NotificationCheck check) async {
  var notifs = await check.files.getAllPlaylistNotifications();
  for (var n in notifs) {
    if (!await check.isCurrent()) return;
    final videos = await check.fetch(() => check.client.getPublicPlaylists(
        n.playlistId,
        saveLastSeen: false,
        serverOverride: check.server));
    if (videos == null) continue;
    if (!await check.isCurrent()) return;
    if (videos.videoCount < 0) continue;
    if (n.timestamp == 0 || videos.videoCount < n.lastVideoCount) {
      // Removals lower the baseline so the next addition is visible.
      await check.files.setPlaylistNotificationLastViewedVideo(
          n.playlistId, videos.videoCount,
          ifUnchanged: n);
      continue;
    }
    final videosToNotifyAbout = videos.videoCount - n.lastVideoCount;
    if (videos.videos.isEmpty || videosToNotifyAbout <= 0) continue;

    var locals = await getLocalization(check.files);
    await check.send(locals.playlistNotificationTitle(n.playlistName),
        locals.playlistNotificationContent(n.playlistName, videosToNotifyAbout),
        type: NotificationTypes.playlist,
        stillUnread: () async => mapEquals(
            (await check.files.getPlaylistNotification(n.playlistId))?.toJson(),
            n.toJson()),
        content: {playlistId: n.playlistId},
        entity: n.playlistId);
  }
}

Future<void> _handleChannelNotifications(_NotificationCheck check) async {
  final notifs = await check.files.getAllChannelNotifications();
  for (final n in notifs) {
    if (!await check.isCurrent()) return;
    final videos = await check.fetch(() => check.client.getChannelVideos(
        n.channelId, null,
        saveLastSeen: false,
        enrichResults: false,
        serverOverride: check.server));
    if (videos == null) continue;
    if (!await check.isCurrent()) return;
    final latest = videos.videos.firstOrNull;
    // A newly selected account has no baseline. An explicitly followed empty
    // channel already has one and should report its first upload.
    if (n.timestamp == 0) {
      await check.files.setChannelNotificationLastViewedVideo(
          n.channelId, latest?.videoId ?? '',
          onlyIfUninitialized: true);
      continue;
    }
    if (latest == null) continue;
    final videosToNotifyAbout =
        _unseenUploads(videos.videos, n.lastSeenVideoId);
    if (videosToNotifyAbout == 0) continue;
    final locals = await getLocalization(check.files);
    await check.send(locals.channelNotificationTitle(n.channelName),
        locals.channelNotificationContent(n.channelName, videosToNotifyAbout),
        type: NotificationTypes.channel,
        stillUnread: () async => mapEquals(
            (await check.files.getChannelNotification(n.channelId))?.toJson(),
            n.toJson()),
        content: {channelId: n.channelId, lastSeenVideo: latest.videoId},
        entity: n.channelId);
  }
}

class _SubscriptionNotificationRouteChanged implements Exception {
  const _SubscriptionNotificationRouteChanged();
}

// A subscription upload can appear in both notifications and ordinary rows.
int _unseenUploads(Iterable<Video> videos, String lastSeen) => videos
    .map((video) => video.videoId)
    .takeWhile((id) => id != lastSeen)
    .toSet()
    .length;

Future<void> _handleSubscriptionsNotifications(_NotificationCheck check) async {
  final files = check.files;
  Future<bool> enabled() => check.isCurrent(files.getSubscriptionNotifications);
  if (!await enabled()) return;
  final previous = await files.getLastSubscriptionNotification();
  if (!await check.isCurrent()) return;
  final UserFeed feed;
  try {
    feed = await check.client.getUserFeed(
        maxResults: 100,
        saveLastSeen: false,
        enrichResults: false,
        serverOverride: check.server,
        beforeRequest: (_) async {
          if (!await enabled()) {
            throw const _SubscriptionNotificationRouteChanged();
          }
        });
  } on _SubscriptionNotificationRouteChanged {
    return;
  }
  final videos = [...?feed.notifications, ...?feed.videos];
  if (videos.isEmpty || !await enabled()) return;
  final newest = videos.first.videoId;
  if (previous == null) {
    // Seed once. A foreground visit may already have stored a newer upload.
    await files.setLastSubscriptionNotification(
        SubscriptionNotification(newest, DateTime.now().millisecondsSinceEpoch),
        ifNotNewerThan: 0);
    return;
  }
  final count = _unseenUploads(videos, previous.lastSeenVideoId);
  if (count == 0) return;
  final locals = await getLocalization(files);
  await check.send(locals.subscriptionNotificationTitle,
      locals.subscriptionNotificationContent(count),
      type: NotificationTypes.subscription,
      stillUnread: () async =>
          await files.getSubscriptionNotifications() &&
          mapEquals((await files.getLastSubscriptionNotification())?.toJson(),
              previous.toJson()),
      content: {lastSeenVideo: newest},
      entity: 'subscriptions');
}
