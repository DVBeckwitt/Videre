import 'dart:async';
import 'dart:ui' show Locale;

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_notifications.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/linux_notifications.dart';
import 'package:clipious/notifications/notifications.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';

const _service = 'org.freedesktop.Notifications';

class _NotificationDaemon extends Fake implements LinuxNotificationServer {
  final events = StreamController<DBusSignal>.broadcast();
  final messages = <List<DBusValue>>[];
  final closed = Completer<int>();
  final received = Completer<void>();
  Completer<void>? hold;
  int capabilities = 0;

  @override
  Stream<DBusNameOwnerChangedEvent> get owners => const Stream.empty();

  @override
  Stream<DBusSignal> signals(String name, String signature) =>
      events.stream.where((signal) =>
          signal.name == name && signal.signature == DBusSignature(signature));

  Future<void> emitSignal(
      String interface, String name, List<DBusValue> values) async {
    events.add(DBusSignal(
        sender: 'test',
        interface: interface,
        path: DBusObjectPath('/org/freedesktop/Notifications'),
        name: name,
        values: values));
  }

  @override
  Future<DBusMethodSuccessResponse> callMethod(
      String? interface, String name, Iterable<DBusValue> values,
      {DBusSignature? replySignature,
      bool noReplyExpected = false,
      bool noAutoStart = false,
      bool allowInteractiveAuthorization = false}) async {
    expect(interface, _service);
    switch (name) {
      case 'GetCapabilities':
        capabilities++;
        return DBusMethodSuccessResponse([
          DBusArray.string(['body-markup', 'actions'])
        ]);
      case 'Notify':
        messages.add(values.toList());
        if (!received.isCompleted) received.complete();
        await hold?.future;
        final replace = values.elementAt(1).asUint32();
        return DBusMethodSuccessResponse(
            [DBusUint32(replace == 0 ? 40 + messages.length : replace)]);
      case 'CloseNotification':
        closed.complete(values.single.asUint32());
        return DBusMethodSuccessResponse();
      default:
        throw StateError('Unexpected command $name');
    }
  }
}

void main() {
  late _NotificationDaemon daemon;
  late LinuxNotifications notifications;
  setUp(() {
    daemon = _NotificationDaemon();
    addTearDown(daemon.events.close);
    notifications = LinuxNotifications(connect: () => daemon);
  });

  test('a missing session bus is retryable', () async {
    var attempts = 0;
    final unavailable = LinuxNotifications(connect: () {
      attempts++;
      throw StateError('No desktop');
    });
    expect(await unavailable.initialize(), isFalse);
    expect(await unavailable.initialize(), isFalse);
    expect(attempts, 2);
  });

  test('download progress replaces the daemon ID and actions stay local',
      () async {
    expect(
        await Future.wait(
            [notifications.initialize(), notifications.initialize()]),
        [true, true]);
    expect(daemon.capabilities, 1);
    expect(
        await notifications.show(
            id: 1234,
            title: 'Sample',
            body: 'A & <b>',
            progress: 12,
            silent: true),
        isTrue);
    final first = daemon.messages.single;
    expect(first[1].asUint32(), 0);
    expect(first[4].asString(), 'A &amp; &lt;b&gt;');
    expect(first[6].asStringVariantDict()['value']!.asInt32(), 12);
    expect(
        first[6].asStringVariantDict()['suppress-sound']!.asBoolean(), isTrue);
    final selected = Completer<String>();
    expect(
        await notifications.show(
            id: 1234,
            title: 'Sample',
            body: 'Failed',
            action: 'retry',
            label: 'Retry',
            activate: () async => selected.complete('private target')),
        isTrue);
    final second = daemon.messages.last;
    expect(second[1].asUint32(), 41);
    expect(second[5].asStringArray(), ['retry', 'Retry']);
    expect(second.toString(), isNot(contains('private target')));
    await daemon.emitSignal(_service, 'ActionInvoked',
        [const DBusUint32(41), const DBusString('retry')]);
    expect(await selected.future, 'private target');
  });

  test('a profile change withdraws even an in-flight notification', () async {
    daemon.hold = Completer<void>();
    final pending = notifications.show(id: 1, title: 'Sample', body: 'Update');
    await daemon.received.future;
    await notifications.clear();
    daemon.hold!.complete();
    expect(await pending, isFalse);
    expect(await daemon.closed.future, 41);
  });

  test('a desktop retry opens the app and dispatches the original job once',
      () async {
    const job = DownloadedVideo(
        videoId: 'local-test',
        notificationTicket: '12345678-1234-4abc-8def-123456789abc',
        title: 'A song',
        audioOnly: true,
        lengthSeconds: 120,
        quality: 'BEST');
    final events = <String>[];
    final previous = NotificationController.onDownloadRetry;
    addTearDown(() => NotificationController.onDownloadRetry = previous);
    NotificationController.onDownloadRetry =
        (person, video, ticket) async => events.add('$person/$video/$ticket');
    final downloads = createLinuxDownloadNotifications(
        () => lookupAppLocalizations(const Locale('en')),
        notifications: LinuxNotifications(
            connect: () => daemon, present: () async => events.add('present')));
    downloads.observe(const DownloadManagerState(videos: [job]), 'default');
    downloads.observe(
        DownloadManagerState(videos: [job.copyWith(downloadFailed: true)]),
        'default');
    await downloads.idle;
    final message = daemon.messages.single;
    expect(message[5].asStringArray(), [downloadNotificationRetryKey, 'Retry']);
    expect(message.toString(), isNot(contains(job.notificationTicket!)));
    for (final action in [
      'default',
      downloadNotificationRetryKey,
      downloadNotificationRetryKey
    ]) {
      await daemon.emitSignal(_service, 'ActionInvoked',
          [const DBusUint32(41), DBusString(action)]);
    }
    await Future<void>.delayed(Duration.zero);
    expect(events,
        ['present', 'default/${job.videoId}/${job.notificationTicket}']);
  });

  test('dismissal retires the old action and replacement ID', () async {
    final dismissed = Completer<void>();
    await notifications.show(
        id: 1, title: 'Save', body: '', dismiss: dismissed.complete);
    await daemon.emitSignal(_service, 'NotificationClosed',
        [const DBusUint32(41), const DBusUint32(2)]);
    await dismissed.future;
    await notifications.show(id: 1, title: 'Save', body: '');
    expect(daemon.messages.last[1].asUint32(), 0);
    await notifications.cancel(1);
    expect(await daemon.closed.future, 42);
  });
}
