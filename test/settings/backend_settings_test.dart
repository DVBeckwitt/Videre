import 'dart:async';
import 'dart:io';

import 'package:auto_route/auto_route.dart';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/service.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/services/backend_discovery.dart';
import 'package:clipious/settings/services/media_companion_downloads.dart';
import 'package:clipious/settings/views/components/backend_picker.dart';
import 'package:clipious/settings/views/screens/manage_single_server.dart';
import 'package:clipious/settings/views/tv/screens/manage_single_server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/tv/components/tv_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_io.dart' show databaseFactoryIo;

import '../network/fixtures/instance_tls.dart';
import '../support/media_companion_transport.dart';
import '../test_app_cubit.dart';
import '../test_settings_cubit.dart';

class _CompanionCheck extends Service {
  final requests = <Server>[];
  final hosts = <String>{};
  bool unavailable = false;

  @override
  Future<Set<String>> findMediaCompanions(Server server,
      {required bool Function() isCurrent}) async {
    expect(isCurrent(), isTrue);
    requests.add(server);
    if (unavailable) throw StateError('private stream details');
    return hosts;
  }
}

void main() {
  late TestAppCubit app;
  Directory? savedBackendDirectory;
  final selector = BackendSelector('COMPANION_ID', [
    for (var i = 0; i < 8; i++) BackendOption('$i', 'Backend ${i + 1}'),
  ]);
  final server =
      Server(url: 'https://invidious.example', backendSelector: selector);
  final setting = find.byKey(const ValueKey('backend-setting'));
  final save = find.byKey(const ValueKey('backend-save'));
  final cancel = find.byKey(const ValueKey('backend-cancel'));
  final automatic = find.byKey(const ValueKey('backend-automatic'));
  final refresh = find.byKey(const ValueKey('backend-refresh'));
  final retry = find.byKey(const ValueKey('backend-retry'));
  Finder choice(String? value) =>
      find.byKey(ValueKey('backend-${value ?? 'default'}'));

  setUp(() async {
    savedBackendDirectory = null;
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    await app.initState();
    await db
        .upsertServer(const Server(url: 'https://other.example', inUse: true));
  });

  tearDown(() async {
    await app.close();
    await db.close();
    await savedBackendDirectory?.delete(recursive: true);
  });

  Widget testApp(Widget home) => BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: home,
        ),
      );

  testWidgets(
      'a private certificate recommends cookie login only while trusted',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(820, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() => db.upsertServer(server));
    await tester.pumpWidget(testApp(ManageSingleServerScreen(server: server)));
    await tester.pumpAndSettle();
    expect(find.text('Recommended way to log in'), findsOneWidget);
    await trustFixtureOrigin(Uri.parse(server.url));
    await tester.pumpAndSettle();
    expect(find.text('Recommended way to log in'), findsNothing);
    expect(
        find.textContaining('Use your username and password'), findsOneWidget);
    expect(
        find.textContaining('Token sign-in requires Android'), findsOneWidget);
    await trustFixtureOrigin(null);
    await tester.pumpAndSettle();
    expect(find.text('Recommended way to log in'), findsOneWidget);
  });

  Future<void> pumpPicker(WidgetTester tester,
      {Server? initial,
      Future<Server> Function()? discover,
      bool settle = true,
      required BackendPreferenceSave onSave}) async {
    await tester.pumpWidget(testApp(Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showBackendPicker(context,
              server: initial ?? server,
              onDiscover: discover ?? () async => server,
              onSave: onSave),
          child: const Text('Open picker'),
        ),
      ),
    )));
    await tester.tap(find.text('Open picker'));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> selectChoice(WidgetTester tester, String? value) async {
    await tester.ensureVisible(choice(value));
    await tester.pumpAndSettle();
    await tester.tap(choice(value));
    await tester.pumpAndSettle();
  }

  Future<void> toggleAutomatic(WidgetTester tester) async {
    await tester.ensureVisible(automatic);
    await tester.pumpAndSettle();
    await tester.tap(automatic);
    await tester.pumpAndSettle();
  }

  for (final tv in [false, true]) {
    testWidgets(
        '${tv ? 'TV' : 'phone'} media host recovery opens the companion controls',
        (tester) async {
      mockMediaCompanionTransport();
      final previous = service;
      final previousTv = app_main.isTv;
      final check = _CompanionCheck();
      service = check;
      app_main.isTv = tv;
      addTearDown(() {
        app_main.isTv = previousTv;
        service = previous;
        check.httpClient.close();
      });
      await tester.binding
          .setSurfaceSize(tv ? const Size(960, 540) : const Size(390, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const account = Server(url: 'https://eu.yt.chocolatemoo53.com');
      await tester.runAsync(() => db.upsertServer(account));
      final router = RootStackRouter.build(routes: [
        NamedRouteDef(
            name: 'RecoveryRoute',
            path: '/',
            builder: (_, __) => const Scaffold(
                body: RecordingMediaHostButton(
                    failure: RecordingPlaybackFailure(
                        error: PlaybackFailureReason.separateMediaHost,
                        reason: PlaybackFailureReason.separateMediaHost,
                        stage: RecordingFailureStage.video,
                        instance: account)))),
        AutoRoute(
            page: tv
                ? TvManageSingleServerRoute.page
                : ManageSingleServerRoute.page),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp.router(
          routerConfig: router.config(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ));
      await tester.pumpAndSettle();
      final heading = find.text('Media companion hosts');
      await tester.tap(heading);
      await tester.pumpAndSettle();
      expect(find.byType(RecordingMediaHostButton), findsNothing);
      expect(heading.hitTestable(), findsOneWidget);
      final help = find.text('How do I find this address?');
      expect(help.hitTestable(), findsOneWidget);
      if (tv) {
        final tile = find.ancestor(of: help, matching: find.byType(ListTile));
        expect(Focus.of(tester.element(tile)).hasFocus, isTrue);
      }
      expect(check.requests, isEmpty);
      expect(db.getServer(account.accountId)!.mediaCompanionOrigins, isEmpty);
      expect(allowsMediaCompanionDownloads(db, account), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        '${tv ? 'TV' : 'phone'} explicitly allows and removes a companion on one account',
        (tester) async {
      mockMediaCompanionTransport();
      final previous = service;
      final check = _CompanionCheck();
      service = check;
      addTearDown(() {
        service = previous;
        check.httpClient.close();
      });
      await tester.binding.setSurfaceSize(const Size(820, 2200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const account = Server(url: 'https://invidious.example');
      const origin = 'https://media.example.org';
      await tester.runAsync(() => db.upsertServer(account));
      await tester.pumpWidget(testApp(tv
          ? const TvManageSingleServerScreen(server: account)
          : Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const ManageSingleServerScreen(server: account),
              ),
            )));
      await tester.pumpAndSettle();

      Future<void> selectTile(String label) async {
        final tile = find.text(label);
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
        if (tv) {
          final listTile =
              find.ancestor(of: tile, matching: find.byType(ListTile)).first;
          Focus.of(tester.element(listTile)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(tile);
        }
        await tester.pumpAndSettle();
        if (!tv && find.byType(AlertDialog).evaluate().isNotEmpty) {
          final dialog = tester.element(find.byType(AlertDialog));
          expect(Navigator.of(dialog),
              same(Navigator.of(dialog, rootNavigator: true)),
              reason:
                  'The floating player covers dialogs in the inner navigator.');
        }
      }

      await selectTile('How do I find this address?');
      expect(find.textContaining('leave this list empty'), findsOneWidget);
      expect(find.textContaining('https://media.example.org:8443/companion'),
          findsOneWidget);
      expect(find.text('Invidious Companion configuration'), findsOneWidget);
      await tester.tap(find.text('Videre’s media host guide'));
      await tester.pumpAndSettle();
      expect(
          find.text(
              'https://github.com/DVBeckwitt/Videre/blob/master/README.md#media-companion-hosts'),
          findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(check.requests, isEmpty);
      await selectTile('Allow a media host');
      final allow = find.widgetWithText(FilledButton, 'Allow a media host');
      Future<void> confirm() async {
        if (tv) {
          final label = find.descendant(of: allow, matching: find.byType(Text));
          Focus.of(tester.element(label)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(allow);
        }
        await tester.pumpAndSettle();
      }

      Future<void> enter(String address) async {
        if (tv) {
          tester.widget<TvTextField>(find.byType(TvTextField)).controller.text =
              address;
        } else {
          await tester.enterText(find.byType(TextField), address);
        }
      }

      await enter('https://*.example.org');
      await confirm();
      expect(find.textContaining('Enter a separate public HTTPS host'),
          findsOneWidget);
      expect(db.getServer(account.accountId)!.mediaCompanionOrigins, isEmpty);

      await enter(origin);
      await confirm();
      expect(find.byType(AlertDialog), findsNothing);
      expect(db.getServer(account.accountId)!.mediaCompanionOrigins, [origin]);
      expect(allowsMediaCompanionDownloads(db, account), isFalse);
      await selectTile('Allow downloads from approved media hosts');
      expect(allowsMediaCompanionDownloads(db, account), isTrue);
      await selectTile('Allow downloads from approved media hosts');
      expect(allowsMediaCompanionDownloads(db, account), isFalse);
      expect(db.getServer('https://other.example')!.mediaCompanionOrigins,
          isEmpty);

      const suggested = 'https://sample-media.example.org:8443';
      check.hosts.addAll({origin, suggested});
      await selectTile('Find media hosts');
      expect(check.requests.single.url, account.url);
      expect(find.text('Allow $suggested'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(db.getServer(account.accountId)!.mediaCompanionOrigins, [origin]);
      await selectTile('Find media hosts');
      await tester.tap(find.widgetWithText(FilledButton, 'Allow $suggested'));
      await tester.pumpAndSettle();
      expect(db.getServer(account.accountId)!.mediaCompanionOrigins,
          unorderedEquals([origin, suggested]));
      await selectTile('Find media hosts');
      expect(find.textContaining('This sample did not reveal'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      check.unavailable = true;
      await selectTile('Find media hosts');
      expect(find.textContaining('Videre could not check the sample video'),
          findsOneWidget);
      expect(find.textContaining('private stream details'), findsNothing);
      expect(find.textContaining('This sample did not reveal'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      if (tv) {
        await selectTile(origin);
      } else {
        await tester
            .tap(find.byTooltip('Remove $origin from allowed media hosts'));
        await tester.pumpAndSettle();
      }
      expect(
          db.getServer(account.accountId)!.mediaCompanionOrigins, [suggested]);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${tv ? 'TV' : 'phone'} backend setting survives leaving the account and reopening its database',
        (tester) async {
      final initial = server.copyWith(
        id: 'backend-account',
        name: 'Backend test account',
        customHeaders: {
          'Cookie': 'session=keep; COMPANION_ID=future',
          'Authorization': 'Basic unchanged',
        },
      );
      final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('videre-saved-backend-')))!;
      savedBackendDirectory = directory;
      final dbPath = '${directory.path}/settings.db';
      Future<void> openDatabase() async {
        db = SembastSqfDb(await databaseFactoryIo.openDatabase(dbPath));
        await db.getProfiles();
      }

      final otherProfile = (await tester.runAsync(() async {
        await db.close();
        await openDatabase();
        await db.upsertServer(
            const Server(url: 'https://other.example', inUse: true));
        await db.upsertServer(initial);
        await db.upsertServer(selector.withSelection(
            initial.copyWith(id: 'same-instance', name: 'Same instance'), '2'));
        final profile = await db.createProfile('Another person');
        await db.forProfile(profile.id).upsertServer(selector.withSelection(
            initial.copyWith(profileId: profile.id), '3'));
        return profile.id;
      }))!;

      final settings = TestSettingsCubit(SettingsState.init(), app);
      addTearDown(settings.close);

      Future<void> settle() async {
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<RootStackRouter> openAccounts() async {
        final router = RootStackRouter.build(routes: [
          AutoRoute(
              page: tv
                  ? TvSettingsManageServersRoute.page
                  : ManageServersRoute.page,
              path: '/'),
          AutoRoute(
              page: tv
                  ? TvManageSingleServerRoute.page
                  : ManageSingleServerRoute.page),
        ]);
        addTearDown(router.dispose);
        await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AppCubit>.value(value: app),
            BlocProvider<SettingsCubit>.value(value: settings),
          ],
          child: MaterialApp.router(
            routerConfig: router.config(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ));
        await settle();
        final account = find.text(initial.name).first;
        await tester.ensureVisible(account);
        if (tv) {
          final tile =
              find.ancestor(of: account, matching: find.byType(ListTile)).first;
          Focus.of(tester.element(tile)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(account);
        }
        await settle();
        expect(setting, findsOneWidget);
        return router;
      }

      final router = await openAccounts();
      expect(find.text('Custom selection'), findsOneWidget);

      Future<void> openSetting() async {
        await tester.ensureVisible(setting);
        await tester.pumpAndSettle();
        if (tv) {
          Focus.of(tester.element(find
                  .descendant(of: setting, matching: find.byType(ListTile))
                  .first))
              .requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(setting);
        }
        await tester.pumpAndSettle();
      }

      Future<void> savePicker() async {
        // The picker closes after the database write and account refresh.
        await tester.runAsync(() => tester.tap(save));
        final picker = find.byType(BackendPicker);
        final deadline = Stopwatch()..start();
        do {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 100));
        } while (picker.evaluate().isNotEmpty &&
            deadline.elapsed < const Duration(seconds: 5));
        expect(picker, findsNothing);
      }

      await openSetting();
      expect(tester.widget<ListTile>(choice('future')).selected, isTrue);
      expect(tester.widget<SwitchListTile>(automatic).value, isTrue);
      await toggleAutomatic(tester);
      await savePicker();
      final withCustom = db.getAccount(initial.accountId)!;
      expect(withCustom.customHeaders, initial.customHeaders);
      expect(withCustom.backendSelector!.automaticFallback, isFalse);

      await openSetting();
      expect(tester.widget<ListTile>(choice('future')).selected, isTrue);
      expect(tester.widget<SwitchListTile>(automatic).value, isFalse);
      await selectChoice(tester, '4');
      await savePicker();
      final saved = db.getAccount(initial.accountId)!;
      expect(selector.selectedValue(saved), '4');
      expect(saved.backendSelector!.automaticFallback, isFalse);
      expect(saved.customHeaders['Cookie'], contains('session=keep'));
      expect(saved.customHeaders['Authorization'], 'Basic unchanged');
      expect((await tester.runAsync(db.getCurrentlySelectedServer))!.url,
          'https://other.example');

      router.pop();
      await settle();
      expect(setting, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
      await tester.runAsync(() async {
        await db.close();
        await openDatabase();
      });

      await openAccounts();
      expect(find.text(selector.options[4].label), findsOneWidget);
      await openSetting();
      expect(tester.widget<ListTile>(choice('4')).selected, isTrue);
      expect(tester.widget<SwitchListTile>(automatic).value, isFalse);
      await selectChoice(tester, '1');
      await toggleAutomatic(tester);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(selector.selectedValue(db.getAccount(initial.accountId)!), '4');
      expect(
          db.getAccount(initial.accountId)!.backendSelector!.automaticFallback,
          isFalse);
      expect(selector.selectedValue(db.getAccount('same-instance')!), '2');
      expect(
          selector.selectedValue(
              db.forProfile(otherProfile).getAccount(initial.accountId)!),
          '3');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${tv ? 'TV' : 'phone'} reopens the backend picker with a preference saved while account settings stayed open',
        (tester) async {
      final initial = selector.withSelection(server, '0');
      await tester.runAsync(() => db.upsertServer(initial));
      await tester.pumpWidget(testApp(tv
          ? TvManageSingleServerScreen(server: initial)
          : ManageSingleServerScreen(server: initial)));
      await tester.pumpAndSettle();

      // Player preferences can change while this route stays mounted under
      // phone playback or while another settings route is above it on TV.
      await tester.runAsync(
          () => db.upsertServer(selector.withSelection(initial, '4')));
      await tester.ensureVisible(setting);
      await tester.pumpAndSettle();
      if (tv) {
        final tile =
            find.descendant(of: setting, matching: find.byType(ListTile)).first;
        Focus.of(tester.element(tile)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(setting);
      }
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(choice('4')).selected, isTrue);
    });

    testWidgets(
        '${tv ? 'TV' : 'phone'} offers backend discovery without saved configuration',
        (tester) async {
      const other = Server(url: 'https://invidious.example');
      await tester.pumpWidget(testApp(tv
          ? const TvManageSingleServerScreen(server: other)
          : const ManageSingleServerScreen(server: other)));
      await tester.pumpAndSettle();
      expect(setting, findsOneWidget);
      expect(find.text('Backend'), findsOneWidget);
      expect(find.text('Check available backends'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('D-pad arrows only move focus and Select chooses before Save',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final saved = <String?>[];
    await pumpPicker(tester,
        onSave: (value, _, {required selectionChanged}) async {
      expect(selectionChanged, isTrue);
      saved.add(value);
    });
    expect(tester.widget<ListTile>(choice(null)).selected, isTrue);
    expect(tester.getSemantics(choice(null)).flagsCollection.isChecked, isTrue);
    expect(
        tester
            .getSemantics(choice(null))
            .flagsCollection
            .isInMutuallyExclusiveGroup,
        isTrue);
    semantics.dispose();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(choice(null)).selected, isTrue);
    expect(tester.widget<ListTile>(choice('0')).selected, isFalse);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(choice('0')).selected, isTrue);
    expect(saved, isEmpty);
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, ['0']);
    expect(find.byType(BackendPicker), findsNothing);
  });

  testWidgets('Back leaves reverted choices and can discard a pending toggle',
      (tester) async {
    var saves = 0;
    await pumpPicker(tester,
        onSave: (_, __, {required selectionChanged}) async => saves++);
    await toggleAutomatic(tester);
    await toggleAutomatic(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BackendPicker), findsNothing);
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    await toggleAutomatic(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Save your changes?'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(automatic).value, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(BackendPicker), findsNothing);
    expect(saves, 0);
  });

  testWidgets('Back prompt enables Save when backend discovery finishes',
      (tester) async {
    final pending = Completer<Server>();
    final saved = <String?>[];
    await pumpPicker(tester,
        discover: () => pending.future,
        onSave: (value, _, {required selectionChanged}) async =>
            saved.add(value));
    await selectChoice(tester, '0');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final promptSave = find.widgetWithText(FilledButton, 'Save').last;
    expect(tester.widget<FilledButton>(promptSave).onPressed, isNull);
    pending.complete(server);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(promptSave).onPressed, isNotNull);
    await tester.tap(promptSave);
    await tester.pumpAndSettle();
    expect(saved, ['0']);
  });

  testWidgets('pending save from Back disables controls and can be retried',
      (tester) async {
    final pending = Completer<void>();
    var calls = 0;
    await pumpPicker(tester, onSave: (_, __, {required selectionChanged}) {
      calls++;
      return calls == 1 ? pending.future : Future.value();
    });
    await selectChoice(tester, '0');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(tester.widget<TextButton>(cancel).onPressed, isNull);
    expect(tester.widget<ListTile>(choice('1')).enabled, isFalse);
    expect(tester.widget<SwitchListTile>(automatic).onChanged, isNull);
    expect(tester.widget<OutlinedButton>(refresh).onPressed, isNull);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(BackendPicker), findsOneWidget);
    pending.completeError(StateError('private implementation details'));
    await tester.pumpAndSettle();
    expect(
        find
            .text('Could not save the backend. Please try again.')
            .hitTestable(),
        findsOneWidget);
    expect(find.textContaining('private implementation'), findsNothing);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.byType(BackendPicker), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom selection can stay in place when saving fallback',
      (tester) async {
    final saved = <(String?, bool?, bool)>[];
    await pumpPicker(tester,
        initial:
            server.copyWith(customHeaders: {'Cookie': 'COMPANION_ID=future'}),
        onSave: (value, automatic, {required selectionChanged}) async =>
            saved.add((value, automatic, selectionChanged)));
    expect(find.text('Custom selection'), findsOneWidget);
    expect(find.textContaining('future'), findsNothing);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await toggleAutomatic(tester);
    expect(tester.widget<ListTile>(choice('future')).selected, isTrue);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, [('future', false, false)]);
    expect(find.byType(BackendPicker), findsNothing);

    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    await selectChoice(tester, null);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved.last, (null, null, true));
  });

  testWidgets(
      '320px with large text scrolls all choices and keeps actions usable',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final saved = <String?>[];
    await pumpPicker(tester,
        onSave: (value, _, {required selectionChanged}) async =>
            saved.add(value));
    expect(tester.takeException(), isNull);
    await selectChoice(tester, '7');
    expect(tester.takeException(), isNull);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, ['7']);
    expect(find.byType(BackendPicker), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved last backend opens focused and visible with large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPicker(tester,
        initial: server.copyWith(customHeaders: {'Cookie': 'COMPANION_ID=7'}),
        onSave: (_, __, {required selectionChanged}) async {});
    expect(choice('7').hitTestable(), findsOneWidget);
    expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<ListTile>()
            ?.key,
        const ValueKey('backend-7'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('discovery shows loading then choices without saving a selection',
      (tester) async {
    final pending = Completer<Server>();
    var saves = 0;
    await pumpPicker(tester,
        initial: const Server(url: 'https://custom.example'),
        settle: false,
        discover: () => pending.future,
        onSave: (_, __, {required selectionChanged}) async => saves++);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Checking available backends…'), findsOneWidget);
    expect(save, findsNothing);
    pending.complete(server);
    await tester.pumpAndSettle();
    expect(choice('0'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(automatic).value, isTrue);
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(saves, 0);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(saves, 0);
  });

  for (final unsupported in [true, false]) {
    testWidgets(
        'discovery ${unsupported ? 'unsupported' : 'network failure'} has a usable Retry',
        (tester) async {
      var calls = 0;
      await pumpPicker(tester,
          initial: const Server(url: 'https://custom.example'),
          discover: () async {
        if (++calls == 1) {
          if (unsupported) throw BackendDiscoveryUnsupported();
          throw StateError('private network details');
        }
        return server;
      }, onSave: (_, __, {required selectionChanged}) async {});
      expect(
          find.text(unsupported
              ? 'This instance does not expose a compatible backend selector.'
              : 'Could not check available backends. Check your connection and try again.'),
          findsOneWidget);
      expect(find.textContaining('private network'), findsNothing);
      expect(retry.hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(choice('0'), findsOneWidget);
      expect(retry, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'refresh replaces metadata while preserving unsaved choice and fallback',
      (tester) async {
    final saved = <(String?, bool?)>[];
    var calls = 0;
    await pumpPicker(tester,
        discover: () async {
          calls++;
          return server.copyWith(
              backendSelector: BackendSelector('COMPANION_ID', [
            ...selector.options,
            const BackendOption('8', 'New backend'),
          ]));
        },
        onSave: (value, automatic, {required selectionChanged}) async =>
            saved.add((value, automatic)));
    expect(calls, 0);
    await selectChoice(tester, '4');
    await toggleAutomatic(tester);
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(choice('8'), findsOneWidget);
    expect(tester.widget<ListTile>(choice('4')).selected, isTrue);
    expect(tester.widget<SwitchListTile>(automatic).value, isFalse);
    expect(saved, isEmpty);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, [('4', false)]);
  });

  testWidgets('closing discovery ignores a late response', (tester) async {
    final pending = Completer<Server>();
    var saves = 0;
    await pumpPicker(tester,
        initial: const Server(url: 'https://custom.example'),
        settle: false,
        discover: () => pending.future,
        onSave: (_, __, {required selectionChanged}) async => saves++);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    pending.complete(server);
    await tester.pumpAndSettle();
    expect(find.byType(BackendPicker), findsNothing);
    expect(saves, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed refresh retains the saved list and unsaved choices',
      (tester) async {
    final saved = <(String?, bool?)>[];
    await pumpPicker(tester,
        discover: () async => throw StateError('offline'),
        onSave: (value, automatic, {required selectionChanged}) async =>
            saved.add((value, automatic)));
    await selectChoice(tester, '4');
    await toggleAutomatic(tester);
    await tester.ensureVisible(refresh);
    await tester.pumpAndSettle();
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
    expect(tester.widget<ListTile>(choice('4')).selected, isTrue);
    expect(tester.widget<SwitchListTile>(automatic).value, isFalse);
    expect(saved, isEmpty);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, [('4', false)]);
  });

  testWidgets('automatic fallback alone requires Save and can be cancelled',
      (tester) async {
    final saved = <bool?>[];
    await pumpPicker(tester,
        onSave: (_, automatic, {required selectionChanged}) async =>
            saved.add(automatic));
    await toggleAutomatic(tester);
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    expect(saved, isEmpty);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    await pumpPicker(tester,
        onSave: (_, automatic, {required selectionChanged}) async {
      expect(selectionChanged, isFalse);
      saved.add(automatic);
    });
    await toggleAutomatic(tester);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved, [false]);
  });
}
