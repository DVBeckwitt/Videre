import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/player/models/playback_reliability.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/views/components/instance_playback_recovery.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecoveryApp extends AppCubit {
  _RecoveryApp() : super(AppState(0, null, HomeLayout()));

  @override
  void initState() {}

  @override
  void onReady() {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }
}

void main() {
  late _RecoveryApp app;
  const primary = Server(id: 'primary', url: 'https://primary.example');
  final retries =
      find.byKey(const ValueKey('playback-backend-retries-setting'));
  final reliability =
      find.byKey(const ValueKey('playback-reliability-setting'));
  final sharing = find.byKey(const ValueKey('playback-backup-sharing-setting'));

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    app = _RecoveryApp();
  });

  tearDown(() async {
    await app.close();
    await db.close();
  });

  Future<void> mount(WidgetTester tester, {bool television = false}) async {
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InstancePlaybackRecoveryScreen(television: television),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('backend attempts can be changed from the default to 4 and 0',
      (tester) async {
    await tester.runAsync(() => db.upsertServer(primary));
    await mount(tester);
    expect(tester.widget<ListTile>(retries).autofocus, isFalse);
    expect(
        find.descendant(of: retries, matching: find.text('2')), findsOneWidget);

    for (final count in [4, 0]) {
      await tester.tap(retries);
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('$count').last));
      await settle(tester);
      expect(PlaybackInstanceFallback.backendRetries(db), count);
      expect(find.descendant(of: retries, matching: find.text('$count')),
          findsOneWidget);
    }
  });

  testWidgets('source profile can grant and revoke access from recovery',
      (tester) async {
    await tester.runAsync(() => db.upsertServer(primary));
    final recipient = (await tester.runAsync(() async {
      final profile = await db.createProfile('Recipient profile');
      return db.forProfile(profile.id);
    }))!;
    final receiver = Server(
        id: 'recipient',
        profileId: recipient.profileId,
        url: 'https://recipient.example');
    await tester.runAsync(() => recipient.upsertServer(receiver));
    await mount(tester);
    expect(tester.widget<SwitchListTile>(sharing).value, isFalse);

    await tester.runAsync(() => tester.tap(sharing));
    await settle(tester);
    expect(tester.widget<SwitchListTile>(sharing).value, isTrue);
    expect(PlaybackInstanceFallback.sharingEnabled(recipient), isFalse);
    final id = PlaybackInstanceFallback.choiceId(recipient, primary);
    await tester.runAsync(() => PlaybackInstanceFallback.save(recipient, id));
    expect(
        PlaybackInstanceFallback.admittedTarget(recipient, receiver, id)
            ?.accountId,
        primary.accountId);

    await tester.runAsync(() => tester.tap(sharing));
    await settle(tester);
    expect(tester.widget<SwitchListTile>(sharing).value, isFalse);
    expect(PlaybackInstanceFallback.admittedTarget(recipient, receiver, id),
        isNull);
  });

  testWidgets('reliability shows instance and backend totals and hides revokes',
      (tester) async {
    final instance = Server(
      id: 'watch',
      name: 'Playback server',
      url: 'https://playback.example',
      backendSelector: BackendSelector('ROUTE', [
        const BackendOption('a', 'First backend'),
        const BackendOption('b', 'Second backend'),
      ]),
    );
    final shared = (await tester.runAsync(() async {
      await db.upsertServer(instance);
      final profile = await db.createProfile('Shared profile');
      final owner = db.forProfile(profile.id);
      await owner.upsertServer(Server(
        id: 'shared',
        profileId: profile.id,
        name: 'Shared server',
        url: 'https://shared.example',
      ));
      await PlaybackInstanceFallback.saveSharing(owner, true);
      final recorded = Completer<void>();
      void updated() {
        if (!recorded.isCompleted &&
            PlaybackReliability.account(db, instance).attempts == 2) {
          recorded.complete();
        }
      }

      PlaybackReliability.revision.addListener(updated);
      try {
        PlaybackReliability.record(db, instance,
            backendIndex: 0, success: true);
        PlaybackReliability.record(db, instance,
            backendIndex: 1, success: false);
        await recorded.future.timeout(const Duration(seconds: 3));
      } finally {
        PlaybackReliability.revision.removeListener(updated);
      }
      return owner;
    }))!;

    await mount(tester);
    await tester.tap(reliability);
    await settle(tester);
    expect(find.text('Playback server · https://playback.example'),
        findsOneWidget);
    expect(find.text('First backend'), findsOneWidget);
    expect(find.text('Second backend'), findsOneWidget);
    expect(find.text('1 started · 1 failed'), findsOneWidget);
    expect(find.text('1 started · 0 failed'), findsOneWidget);
    expect(find.text('0 started · 1 failed'), findsOneWidget);
    const sharedLabel =
        'Shared profile · Shared server · https://shared.example';
    expect(find.text(sharedLabel), findsOneWidget);

    await tester
        .runAsync(() => PlaybackInstanceFallback.saveSharing(shared, false));
    await settle(tester);
    expect(find.text(sharedLabel), findsNothing);
  });

  testWidgets('TV select opens reliability and arrows reveal later backends',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, 360);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final account = Server(
      name: 'Playback server',
      url: 'https://playback.example',
      backendSelector: BackendSelector('ROUTE', [
        for (var i = 0; i < 12; i++) BackendOption('$i', 'Backend $i'),
      ]),
    );
    await tester.runAsync(() => db.upsertServer(account));
    await mount(tester, television: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Backend 0').hitTestable(), findsOneWidget);
    final last = find.text('Backend 11');
    expect(last.hitTestable(), findsNothing);
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(last.hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
