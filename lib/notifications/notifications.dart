import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:clipious/downloads/services/download_notifications.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:clipious/globals.dart';
import 'package:clipious/notifications/models/db/subscription_notifications.dart';
import 'package:clipious/router.dart';
import 'package:logging/logging.dart';
import '../l10n/app_languages.dart';
import '../main.dart' show isTv;
import '../settings/models/db/server.dart';
import '../settings/models/db/settings.dart';
import '../settings/models/errors/no_server_selected.dart';
import '../subscription_management/services/subscription_account.dart';
import '../utils/models/paginated_list.dart';
import 'linux_notifications.dart';

final log = Logger('notifications');

const String playlistId = "playlistId",
    lastSeenVideo = "lastSeenVideo",
    channelId = "channelId";

enum NotificationTypes {
  foregroundService(
      id: 'foreground-service',
      description: 'Checks for new videos from sources you selected',
      name: 'Foreground service',
      idSpace: 4000000,
      playSound: false,
      importance: NotificationImportance.Min),
  subscription(
      id: 'subscription-notifications',
      description: 'Get notifications about your subscriptions',
      name: 'New subscription videos',
      idSpace: 1000000),
  channel(
      id: 'channel-notifications',
      description: 'Get notifications from selected channels (bell icon)',
      name: 'Channel new videos',
      idSpace: 2000000),
  playlist(
      id: 'playlist-notifications',
      description: 'Get notification from selected playlists (bell icon)',
      name: 'Playlist new videos',
      idSpace: 3000000),
  musicPlaylistSave(
      id: 'music-playlist-save',
      description: 'Open the playlist picker from Music playback controls',
      name: 'Save to Music playlist',
      idSpace: 5000000,
      playSound: false,
      importance: NotificationImportance.Low),
  musicDownloads(
      id: downloadNotificationChannelKey,
      description: 'Progress and results for your Music downloads',
      name: 'Downloads',
      idSpace: downloadNotificationIdSpace,
      playSound: false,
      importance: NotificationImportance.Low);

  final NotificationImportance importance;
  final String id, name, description;
  final bool playSound;

  // to prevent notifications with the same id, when sending notifications this will do idSpace+id
  final int idSpace;

  const NotificationTypes(
      {required this.id,
      required this.name,
      required this.description,
      required this.idSpace,
      this.playSound = true,
      this.importance = NotificationImportance.Default});
}

final _notificationChannelsReady = ValueNotifier(false);
ValueListenable<bool> get notificationChannelsReady =>
    _notificationChannelsReady;
Future<void>? _notificationInitialization;
final _desktop = LinuxNotifications(present: () async {
  if (NotificationController.canHandleActions()) {
    await const MethodChannel('videre/desktop').invokeMethod<void>('present');
  }
});
bool get useDesktopNotifications =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

Future<bool> desktopNotificationsAvailable() async {
  final available = await _desktop.initialize();
  _notificationChannelsReady.value = available;
  return available;
}

Future<void> dismissSessionNotifications() => useDesktopNotifications
    ? _desktop.clear()
    : AwesomeNotifications().dismissAllNotifications();

Future<void> cancelNotification(int id) => useDesktopNotifications
    ? _desktop.cancel(id)
    : AwesomeNotifications().cancel(id);

DownloadNotifications createLinuxDownloadNotifications(
    AppLocalizations Function() locale,
    {LinuxNotifications? notifications}) {
  final desktop = notifications ?? _desktop;
  return DownloadNotifications(
    publish: (snapshot) {
      final locals = locale();
      final content = downloadNotificationContent(snapshot, locals);
      final retry = downloadNotificationActions(snapshot, locals).firstOrNull;
      return desktop.show(
          id: downloadNotificationId(snapshot.target),
          title: snapshot.title,
          body: content.body ?? '',
          progress: snapshot.percent,
          silent: true,
          action: downloadNotificationRetryKey,
          label: locals.retry,
          activate: retry == null
              ? null
              : () => NotificationController.onActionReceivedMethod(
                    ReceivedAction().fromMap({
                      'id': content.id,
                      'channelKey': downloadNotificationChannelKey,
                      'buttonKeyPressed': downloadNotificationRetryKey,
                      'payload': content.payload,
                    }),
                  ));
    },
    cancel: (target) => desktop.cancel(downloadNotificationId(target)),
    cancelAll: () => desktop.clear(fromId: downloadNotificationIdSpace),
  );
}

Future<void> initializeNotifications(AppLocalizations locals) async {
  if (_notificationChannelsReady.value) return;
  if (useDesktopNotifications) {
    await desktopNotificationsAvailable();
    return;
  }
  await (_notificationInitialization ??=
      _initializeNotificationChannels(locals).whenComplete(() {
    _notificationInitialization = null;
  }));
}

Future<void> _initializeNotificationChannels(AppLocalizations locals) async {
  const defaultIcon = 'resource://drawable/app_icon';
  try {
    final initialized = await AwesomeNotifications().initialize(
        defaultIcon,
        NotificationTypes.values
            .map((e) => NotificationChannel(
                icon: defaultIcon,
                channelKey: e.id,
                channelName: e == NotificationTypes.musicDownloads
                    ? locals.downloadNotificationChannel
                    : e.name,
                channelDescription: e == NotificationTypes.musicDownloads
                    ? locals.downloadNotificationChannelDescription
                    : e.description,
                playSound: e.playSound,
                enableVibration: e.playSound,
                onlyAlertOnce:
                    e == NotificationTypes.musicDownloads ? true : null,
                defaultPrivacy: e == NotificationTypes.musicDownloads
                    ? NotificationPrivacy.Private
                    : null,
                importance: e.importance))
            .toList(),
        debug: kDebugMode);
    if (initialized) {
      _notificationChannelsReady.value = true;
    } else {
      log.warning('Notification channels are unavailable');
    }
  } catch (error) {
    log.warning(
        'Could not initialize notification channels (${error.runtimeType})');
  }
}

class MusicPlaylistSaveNotification {
  static const _type = NotificationTypes.musicPlaylistSave;
  static const _ticketKey = 'ticket';

  static void Function(String)? onOpen;
  static void Function(String)? onDismiss;

  static Future<void> show(String title, String ticket) async {
    if (useDesktopNotifications) {
      await _desktop.show(
          id: _type.idSpace,
          title: title,
          body: '',
          silent: true,
          activate: () async => onOpen?.call(ticket),
          dismiss: () => onDismiss?.call(ticket));
      return;
    }
    final notifications = AwesomeNotifications();
    if (!await notifications.isNotificationAllowed()) return;
    await notifications.createNotification(
        content: NotificationContent(
            id: _type.idSpace,
            channelKey: _type.id,
            title: title,
            payload: {_ticketKey: ticket}));
  }

  static Future<void> dismiss() => useDesktopNotifications
      ? _desktop.cancel(_type.idSpace)
      : AwesomeNotifications().dismiss(_type.idSpace);
}

class NotificationController {
  static bool Function() canHandleActions = () => true;
  static Future<void> Function(String profileId, String videoId, String ticket)?
      onDownloadRetry;

  static Future<Server?> _selectedAccount(
      {bool subscriptions = false, bool hasScopedPayload = true}) async {
    if (!canHandleActions()) return null;
    final source = db;
    final profileId = source.profileId;
    try {
      final owner = source.forProfile(profileId);
      if (subscriptions &&
          !hasScopedPayload &&
          await SubscriptionAccount.preference(owner) != null) {
        return null;
      }
      final server = subscriptions
          ? await SubscriptionAccount.resolve(owner)
          : await owner.getCurrentlySelectedServer();
      return canHandleActions() &&
              identical(db, source) &&
              source.profileId == profileId
          ? server
          : null;
    } on NoServerSelected {
      return null;
    } on StateError {
      // A profile can be removed while the action is resolving.
      return null;
    }
  }

  /// Use this method to detect when a new notification or a schedule is created
  @pragma("vm:entry-point")
  static Future<void> onNotificationCreatedMethod(
      ReceivedNotification receivedNotification) async {
    // Your code goes here
  }

  /// Use this method to detect every time that a new notification is displayed
  @pragma("vm:entry-point")
  static Future<void> onNotificationDisplayedMethod(
      ReceivedNotification receivedNotification) async {
    // Your code goes here
  }

  /// Use this method to detect if the user dismissed a notification
  @pragma("vm:entry-point")
  static Future<void> onDismissActionReceivedMethod(
      ReceivedAction receivedAction) async {
    if (receivedAction.channelKey != NotificationTypes.musicPlaylistSave.id) {
      return;
    }
    final ticket =
        receivedAction.payload?[MusicPlaylistSaveNotification._ticketKey];
    if (ticket != null) MusicPlaylistSaveNotification.onDismiss?.call(ticket);
  }

  /// Use this method to detect when the user taps on a notification or action button
  @pragma("vm:entry-point")
  static Future<void> onActionReceivedMethod(
      ReceivedAction receivedAction) async {
    if (receivedAction.channelKey == downloadNotificationChannelKey) {
      final target = downloadNotificationRetryTarget(receivedAction);
      if (target != null && canHandleActions()) {
        try {
          await onDownloadRetry?.call(
              target.profileId, target.videoId, target.ticket);
        } catch (error) {
          log.fine('Download notification retry failed (${error.runtimeType})');
        }
      }
      return;
    }
    if (receivedAction.channelKey == NotificationTypes.musicPlaylistSave.id) {
      final ticket =
          receivedAction.payload?[MusicPlaylistSaveNotification._ticketKey];
      if (ticket != null) MusicPlaylistSaveNotification.onOpen?.call(ticket);
      return;
    }
    if (receivedAction.payload != null && receivedAction.payload!.isNotEmpty) {
      var payload = receivedAction.payload!;
      final account = await _selectedAccount(
          subscriptions:
              receivedAction.channelKey == NotificationTypes.subscription.id,
          hasScopedPayload: payload['profileId'] != null);
      if (account == null) return;
      // Old notifications must never open another person's private content.
      if (payload['profileId'] != null &&
          (payload['profileId'] != account.profileId ||
              payload['accountId'] != account.accountId)) {
        return;
      }
      if (payload['profileId'] == null && account.profileId != 'default') {
        return;
      }
      final notifications = fileDb.forAccount(account);
      if (receivedAction.channelKey == NotificationTypes.channel.id &&
          payload.containsKey(channelId) &&
          payload.containsKey(lastSeenVideo)) {
        log.fine('Launching channel screen');
        final id = payload[channelId]!;
        if (isTv) {
          appRouter.push(TvChannelRoute(channelId: id));
        } else {
          appRouter.push(ChannelRoute(channelId: id));
        }
        await notifications.setChannelNotificationLastViewedVideo(
            payload[channelId]!, payload[lastSeenVideo]!);
      } else if (receivedAction.channelKey == NotificationTypes.playlist.id &&
          payload.containsKey(playlistId)) {
        log.fine('Launching playlist screen');
        final value = await service.getPublicPlaylists(payload[playlistId]!,
            serverOverride: account, saveLastSeen: false);
        final current = await _selectedAccount();
        if (current == null ||
            current.profileId != account.profileId ||
            current.accountId != account.accountId) {
          return;
        }
        if (isTv) {
          appRouter
              .push(TvPlaylistRoute(playlist: value, canDeleteVideos: false));
        } else {
          appRouter
              .push(PlaylistViewRoute(playlist: value, canDeleteVideos: false));
        }
        await notifications.setPlaylistNotificationLastViewedVideo(
            value.playlistId, value.videoCount);
      } else if (receivedAction.channelKey ==
              NotificationTypes.subscription.id &&
          payload.containsKey(lastSeenVideo)) {
        log.fine('going to subscriptions');
        if (isTv) {
          final savedLocale = db.getSettings(localeSettingName)?.value;
          final locale = parseSavedLocale(savedLocale) ??
              resolveDeviceAppLocale(PlatformDispatcher.instance.locales);
          appRouter.push(TvGridRoute(
              paginatedVideoList: SubscriptionVideoList(),
              title: lookupAppLocalizations(locale).subscriptions));
        } else {
          appRouter.replaceAll([
            const MainRoute(children: [
              MainContentRoute(children: [SubscriptionRoute()])
            ]),
          ]);
        }
        await notifications.setLastSubscriptionNotification(
            SubscriptionNotification(payload[lastSeenVideo]!,
                DateTime.now().millisecondsSinceEpoch));
      }
    }
  }
// Your code goes here
}

Future<void> sendNotification(String title, String message,
    {required NotificationTypes type,
    Map<String, String>? payload,
    int id = 0}) async {
  if (useDesktopNotifications) {
    await _desktop.show(
        id: type.idSpace + id,
        title: title,
        body: message,
        silent: !type.playSound,
        activate: () => NotificationController.onActionReceivedMethod(
              ReceivedAction().fromMap({
                'id': type.idSpace + id,
                'channelKey': type.id,
                'payload': payload,
              }),
            ));
    return;
  }
  await AwesomeNotifications().createNotification(
      content: NotificationContent(
          id: type.idSpace + id,
          payload: payload,
          channelKey: type.id,
          title: title,
          body: message,
          actionType: ActionType.Default));
}
