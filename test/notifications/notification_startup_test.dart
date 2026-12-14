import 'dart:async';

import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:awesome_notifications/awesome_notifications_method_channel.dart';
import 'package:awesome_notifications/awesome_notifications_platform_interface.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/notifications.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _HeldNotificationChannels extends MethodChannelAwesomeNotifications {
  final attempts = <Completer<bool>>[];

  @override
  Future<bool> initialize(
    String? defaultIcon,
    List<NotificationChannel> channels, {
    List<NotificationChannelGroup>? channelGroups,
    bool debug = false,
    String? languageCode,
  }) {
    final reply = Completer<bool>();
    attempts.add(reply);
    return reply.future;
  }
}

void main() {
  test('notification initialization can fail and retry without racing',
      () async {
    final previous = AwesomeNotificationsPlatform.instance;
    final channels = _HeldNotificationChannels();
    AwesomeNotificationsPlatform.instance = channels;
    addTearDown(() => AwesomeNotificationsPlatform.instance = previous);

    final locale = lookupAppLocalizations(const Locale('en'));
    final first = initializeNotifications(locale);
    final concurrentResume = initializeNotifications(locale);
    expect(channels.attempts, hasLength(1));
    expect(notificationChannelsReady.value, isFalse);
    channels.attempts.single.completeError(PlatformException(code: 'rejected'));
    await Future.wait([first, concurrentResume]);
    expect(notificationChannelsReady.value, isFalse);

    final retry = initializeNotifications(locale);
    expect(channels.attempts, hasLength(2));
    channels.attempts.last.complete(true);
    await retry;
    expect(notificationChannelsReady.value, isTrue);
    await initializeNotifications(locale);
    expect(channels.attempts, hasLength(2));
  });
}
