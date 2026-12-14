import 'dart:async';

import 'package:clipious/app/views/components/startup_storage.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/no_server_selected.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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

  for (final failAccountRead in [false, true]) {
    testWidgets(
        'startup retries the initial route without reopening storage '
        '(account lookup failure: $failAccountRead)', (tester) async {
      final views = <Widget>[];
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
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(find.text('Retry'));
      expect(await opening, (server: _savedServer, television: true));
      expect(storageOpens, 1);
      expect(accountReads, 2);
      expect(modeReads, failAccountRead ? 1 : 2);
    });
  }
}
