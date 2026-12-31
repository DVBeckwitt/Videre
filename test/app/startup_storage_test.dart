import 'dart:async';

import 'package:clipious/app/views/components/startup_storage.dart';
import 'package:clipious/globals.dart' as globals;
import 'package:clipious/network/connectivity.dart';
import 'package:clipious/network/linux_wifi.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/no_server_selected.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';

const _savedServer = Server(url: 'https://example.com');

void main() {
  testWidgets('a quick headless open needs no frame or temporary app',
      (tester) async {
    final views = <Widget>[];
    final startup = await prepareStartupSession(
      prepareStorage: () async {},
      selectServer: () async => throw NoServerSelected(),
      detectTelevision: () async => false,
      show: views.add,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(startup, (server: null, television: false));
    expect(views, isEmpty);
  });

  test('Force TV needs no capability reply', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final database = await SembastSqfDb.createInMemory();
    globals.db = database;
    addTearDown(database.close);
    await database.saveSetting(SettingsValue(forceTvUiSettingName, 'true'));
    const channel = MethodChannel('dev.fluttercommunity.plus/device_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var deviceReads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      deviceReads++;
      throw PlatformException(code: 'no_device_information');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(await isDeviceTv(), isTrue);
    expect(deviceReads, 0);
  });

  test('a headless engine can open without the device info plugin', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final database = await SembastSqfDb.createInMemory();
    globals.db = database;
    addTearDown(database.close);
    const channel = MethodChannel('dev.fluttercommunity.plus/device_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        channel, (_) async => throw MissingPluginException());
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(await isDeviceTv(), isFalse);
    expect(
        await prepareStartupSession(
          prepareStorage: () async {},
          selectServer: () async => _savedServer,
          detectTelevision: isDeviceTv,
          show: (_) => fail('A headless engine cannot display Retry'),
        ),
        (server: _savedServer, television: false));
  });

  test('Linux startup does not probe Android device or connectivity channels',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugLinuxWifi =
        LinuxWifi(connect: () => throw StateError('No system bus'));
    addTearDown(() => debugLinuxWifi = null);
    final database = await SembastSqfDb.createInMemory();
    globals.db = database;
    addTearDown(database.close);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    for (final name in [
      'dev.fluttercommunity.plus/device_info',
      'videre/network',
      'videre/network_changes',
    ]) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add('$name.${call.method}');
        throw MissingPluginException();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    expect(await isDeviceTv(), isFalse);
    expect(await readDownloadConnectivity(), (wifi: false, online: true));
    expect(await isNetworkConnected(), isNull);
    expect(await readNetworkRoute(), isNull);
    final subscriber = networkConnectivityChanges.listen((_) {});
    await subscriber.cancel();
    expect(calls, isEmpty);
  });

  testWidgets('slow storage draws a frame without starting account work',
      (tester) async {
    final release = Completer<void>();
    final views = <Widget>[];
    var accountReads = 0;
    final opening = prepareStartupSession(
      prepareStorage: () => release.future,
      selectServer: () async {
        accountReads++;
        return _savedServer;
      },
      detectTelevision: () async => false,
      show: views.add,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(views.single);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(accountReads, 0);
    release.complete();
    expect(await opening, (server: _savedServer, television: false));
    expect(accountReads, 1);
  });

  testWidgets('retry cannot start a second concurrent storage open',
      (tester) async {
    final views = <Widget>[];
    final release = Completer<void>();
    var attempts = 0;
    final opening = prepareStartupSession(
      prepareStorage: () async {
        if (++attempts == 1) throw TimeoutException('private diagnostic');
        await release.future;
      },
      selectServer: () async => _savedServer,
      detectTelevision: () async => false,
      show: views.add,
    );
    await tester.idle();
    await tester.pumpWidget(views.single);
    await tester.pumpAndSettle();
    expect(find.textContaining('private diagnostic'), findsNothing);
    expect(find.textContaining('Your library could not be reopened'),
        findsOneWidget);
    final retry = find.text('Retry');
    await tester.tap(retry);
    await tester.tap(retry);
    await tester.pumpWidget(views.last);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(attempts, 2);
    expect(views, hasLength(2));
    release.complete();
    expect(await opening, (server: _savedServer, television: false));
  });

  for (final holdAccount in [false, true]) {
    testWidgets(
        'a delayed initial route stays visible after storage '
        '(account lookup pending: $holdAccount)', (tester) async {
      final views = <Widget>[];
      final release = Completer<void>();
      final opening = prepareStartupSession(
        prepareStorage: () async {},
        selectServer: () async {
          if (holdAccount) await release.future;
          return _savedServer;
        },
        detectTelevision: () async {
          if (!holdAccount) await release.future;
          return true;
        },
        show: views.add,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(views.single);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      release.complete();
      expect(await opening, (server: _savedServer, television: true));
      expect(views, hasLength(1));
    });
  }

  for (final lateError in [false, true]) {
    testWidgets(
        'a device capability read with no reply still opens the app '
        '(late native error: $lateError)', (tester) async {
      final views = <Widget>[];
      final nativeReply = Completer<bool>();
      final startups = <({Server? server, bool television})>[];
      var storageOpens = 0;
      var accountReads = 0;
      var deviceReads = 0;
      final opening = prepareStartupSession(
        prepareStorage: () async {
          storageOpens++;
        },
        selectServer: () async {
          accountReads++;
          return _savedServer;
        },
        detectTelevision: () {
          deviceReads++;
          return nativeReply.future;
        },
        show: views.add,
      ).then(startups.add);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(views.single);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(startups, [(server: _savedServer, television: false)]);
      expect(nativeReply.isCompleted, isFalse);
      await opening;
      var acted = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TextButton(
            onPressed: () => acted = true,
            child: const Text('Use the app'),
          ),
        ),
      ));
      await tester.tap(find.text('Use the app'));
      expect(acted, isTrue);

      if (lateError) {
        nativeReply.completeError(PlatformException(code: 'late_error'));
      } else {
        nativeReply.complete(true);
      }
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(startups, [(server: _savedServer, television: false)]);
      expect(storageOpens, 1);
      expect(accountReads, 1);
      expect(deviceReads, 1);
      expect(views, hasLength(1));
      expect(find.text('Use the app'), findsOneWidget);
    });
  }

  for (final failAccountRead in [false, true]) {
    testWidgets(
        'startup retries the initial route without reopening storage '
        '(account lookup failure: $failAccountRead)', (tester) async {
      final views = <Widget>[];
      final diagnostics = <LogRecord>[];
      final logs = Logger.root.onRecord
          .where((record) => record.loggerName == 'Startup')
          .listen(diagnostics.add);
      addTearDown(logs.cancel);
      var storageOpens = 0;
      var accountReads = 0;
      var modeReads = 0;
      final opening = prepareStartupSession(
        prepareStorage: () async {
          storageOpens++;
        },
        selectServer: () async {
          if (++accountReads == 1 && failAccountRead) {
            throw StateError('private account error');
          }
          return _savedServer;
        },
        detectTelevision: () async {
          if (++modeReads == 1 && !failAccountRead) {
            throw PlatformException(code: 'private_platform_error');
          }
          return true;
        },
        show: views.add,
      );
      await tester.idle();
      await tester.pumpWidget(views.single);
      expect(find.textContaining('private'), findsNothing);
      expect(find.text('Videre could not finish starting.'), findsOneWidget);
      expect(find.textContaining('Your library could not be reopened'),
          findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(find.text('Retry'));
      expect(await opening, (server: _savedServer, television: true));
      expect(storageOpens, 1);
      expect(accountReads, 2);
      expect(modeReads, failAccountRead ? 1 : 2);
      final diagnostic = diagnostics.single;
      expect(diagnostic.message,
          contains(failAccountRead ? 'account lookup' : 'device mode'));
      expect(diagnostic.message, isNot(contains('private')));
      expect(diagnostic.error, isNull);
      expect(diagnostic.stackTrace, isNull);
    });
  }
}
