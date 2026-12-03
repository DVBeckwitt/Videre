import 'dart:async';
import 'dart:io';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/notifications/state/bell_icon.dart';
import 'package:clipious/notifications/views/components/bell_icon.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _ChannelService extends Service {
  final started = Completer<void>();
  final channel = Completer<Channel>();
  Server? requestedServer;

  @override
  Future<Channel> getChannel(String channelId,
      {bool saveLastSeen = true, Server? serverOverride}) {
    requestedServer = serverOverride;
    started.complete();
    return channel.future;
  }
}

Channel _trackedChannel() => Channel('Tracked channel', 'tracked-channel', '',
    null, [], 0, null, null, false, null, '', null, []);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late AppCubit app;
  late SettingsCubit settings;
  late BellIconCubit bell;
  late _ChannelService channelService;
  late Server original;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('videre-bell-test-');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => directory.path);
    db = await SembastSqfDb.createInMemory();
    await db
        .upsertServer(const Server(url: 'https://first.example', inUse: true));
    original = await db.getCurrentlySelectedServer();
    await fileDb.useServer(original);
    await db
        .saveSetting(SettingsValue(backgroundNotificationsSettingName, 'true'));
    channelService = _ChannelService();
    service = channelService;
    app = TestAppCubit(AppState(0, original, HomeLayout()));
    app.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    await app.initState();
    settings = TestSettingsCubit(SettingsState.init(), app);
    bell =
        BellIconCubit(false, settings, 'tracked-channel', BellIconType.channel);
  });

  tearDown(() async {
    await bell.close();
    await settings.close();
    await app.close();
    await db.close();
    messenger.setMockMethodCallHandler(pathProvider, null);
    await directory.delete(recursive: true);
  });

  test('late channel metadata cannot turn on a bell in another profile',
      () async {
    final toggling = bell.toggle();
    await channelService.started.future;
    final person = await db.createProfile('Another person');
    await db.useProfile(person.id);
    final changed = original.copyWith(profileId: person.id, id: 'next');
    await db.upsertServer(changed);
    await db.useServer(changed);
    await fileDb.useProfile(person.id);
    await fileDb.useServer(changed);
    app.setServer(changed);

    channelService.channel.complete(_trackedChannel());
    await toggling;

    expect(await fileDb.getChannelNotification('tracked-channel'), isNull);
    expect(
        await fileDb
            .forAccount(original)
            .getChannelNotification('tracked-channel'),
        isNull);
    expect(channelService.requestedServer, original);
    expect(bell.state, isFalse);
  });

  test('the bell changes only when the original profile saves the follow',
      () async {
    final toggling = bell.toggle();
    await channelService.started.future;
    expect(bell.state, isFalse);
    final duplicate = bell.toggle();
    channelService.channel.complete(_trackedChannel());

    expect(await toggling, TurnOnStatus.ok);
    expect(await duplicate, TurnOnStatus.ok);
    expect(bell.state, isTrue);
    expect(await fileDb.getChannelNotification('tracked-channel'), isNotNull);
    expect(await bell.toggle(), TurnOnStatus.ok);
    expect(bell.state, isFalse);
    expect(await fileDb.getChannelNotification('tracked-channel'), isNull);
  });

  test('a failed channel request leaves the bell off', () async {
    final toggling = bell.toggle();
    await channelService.started.future;
    channelService.channel.completeError(StateError('Channel unavailable'));

    expect(await toggling, TurnOnStatus.failed);
    expect(bell.state, isFalse);
    expect(await fileDb.getChannelNotification('tracked-channel'), isNull);
  });
}
