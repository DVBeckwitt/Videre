import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as application;
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart'
    as tv_settings;
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_settings_cubit.dart';

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout()));

  @override
  void onReady() {
    intentDataStreamSubscription = const Stream<void>.empty().listen((_) {});
  }

  @override
  Future<void> initState() async {}
}

class _IdlePlayer extends Cubit<PlayerState> implements PlayerCubit {
  _IdlePlayer() : super(PlayerState.init(null));

  final restoreCalls = <String>[];

  @override
  Future<void> prepareForProfileSwitch() async => restoreCalls.add('prepare');

  @override
  Future<void> reloadForProfile() async => restoreCalls.add('reload');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RestoreSettings extends TestSettingsCubit {
  _RestoreSettings(super.initialState, super.appCubit);

  late Future<void> backupOperation;

  @override
  Future<void> backupLibrary(BuildContext context, {bool restore = false}) =>
      backupOperation = super.backupLibrary(context, restore: restore);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const files = MethodChannel('videre/files');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documents;
  late _App app;
  late _IdlePlayer player;
  late _RestoreSettings settings;
  late DownloadManagerCubit downloads;
  late String backupText;

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('videre-restore-test-');
    db = await SembastSqfDb.createInMemory();
    app = _App();
    player = _IdlePlayer();
    settings = _RestoreSettings(SettingsState.init(), app);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(files, null);
    messenger.setMockMethodCallHandler(pathProvider, null);
    await downloads.close();
    await settings.close();
    await player.close();
    await app.close();
    await db.close();
    await documents.delete(recursive: true);
  });

  Widget routedApp(RootStackRouter router) => MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        ],
        child: MaterialApp.router(
          routerConfig: router.config(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      );

  for (final tv in [false, true]) {
    testWidgets('Welcome restores Music and opens Home directly, TV=$tv',
        (tester) async {
      final previousTv = application.isTv;
      application.isTv = tv;
      addTearDown(() => application.isTv = previousTv);
      const song = MusicLibraryEntry(
        kind: MusicLibraryKind.song,
        id: 'abcdefghijk',
        title: 'Restored song',
      );
      final library = MusicLibraryService.forProfile(db, db.profileId);
      final welcomeName =
          tv ? TvWelcomeWizardRoute.name : WelcomeWizardRoute.name;
      final homeName = tv ? TvHomeRoute.name : MainRoute.name;
      final productionRouter = AppRouter(hasServer: false);
      addTearDown(productionRouter.dispose);
      final router =
          RootStackRouter.build(guards: productionRouter.guards, routes: [
        AutoRoute(
          page: tv ? TvWelcomeWizardRoute.page : WelcomeWizardRoute.page,
          path: '/',
          initial: true,
        ),
        AutoRoute(page: tv ? TvAddServerRoute.page : AddServerRoute.page),
        NamedRouteDef(
          name: homeName,
          path: '/home',
          builder: (_, __) =>
              Scaffold(body: Text(library.entries.single.title)),
        ),
      ]);
      addTearDown(router.dispose);
      final navigation = <bool>[];
      app.resetNavigation = (openHome) async {
        navigation.add(openHome);
        await router.replaceAll(
          [if (tv) const TvHomeRoute() else const MainRoute()],
          updateExistingRoutes: false,
        ).timeout(const Duration(seconds: 5));
      };
      await tester.runAsync(() async {
        final source = await SembastSqfDb.createInMemory();
        await MusicLibraryService.forProfile(source, source.profileId)
            .save(song);
        backupText = (await source.exportBackup()).encode();
        await source.close();
        downloads = DownloadManagerCubit(const DownloadManagerState(), player);
      });
      String? pickedText;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(files, (call) async {
        calls.add(call.method);
        return pickedText;
      });
      messenger.setMockMethodCallHandler(
          pathProvider, (call) async => documents.path);
      await tester.pumpWidget(routedApp(router));
      await tester.pumpAndSettle();

      if (tv) {
        final setup = find.descendant(
          of: find.widgetWithText(tv_settings.SettingsTile, 'Add instance'),
          matching: find.byType(ListTile),
        );
        final focus = Focus.of(tester.element(setup));
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text('Enter an instance address'));
      }
      await tester.pumpAndSettle();
      expect(router.current.name,
          tv ? TvAddServerRoute.name : AddServerRoute.name);
      expect(calls, isEmpty);
      expect(library.entries, isEmpty);
      expect(await router.maybePop(), isTrue);
      await tester.pumpAndSettle();

      tester.view.physicalSize =
          tv ? const Size(720, 360) : const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (!tv) {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      }
      await tester.pumpAndSettle();
      final entry = find.text('Restore library backup');
      await tester.ensureVisible(entry);
      await tester.pumpAndSettle();
      expect(entry.hitTestable(), findsOneWidget);
      expect(
          tester.getSemantics(entry).getSemanticsData().hasAction(
                SemanticsAction.tap,
              ),
          isTrue);

      Future<void> openRestore() async {
        if (tv) {
          final profiles = find.descendant(
            of: find.byKey(const ValueKey('welcome-profiles')),
            matching: find.text('Profiles'),
          );
          Focus.of(tester.element(profiles)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pumpAndSettle();
          expect(Focus.of(tester.element(entry)).hasFocus, isTrue);
          await tester
              .runAsync(() => tester.sendKeyEvent(LogicalKeyboardKey.select));
        } else {
          await tester.runAsync(() => tester.tap(entry));
        }
        await tester.pumpAndSettle();
      }

      await openRestore();
      await tester.runAsync(() => settings.backupOperation);
      expect(find.byType(AlertDialog), findsNothing);
      expect(library.entries, isEmpty);
      expect(router.current.name, welcomeName);

      pickedText = 'invalid backup';
      await openRestore();
      expect(find.text('Error'), findsOneWidget);
      expect(find.text('Merge'), findsNothing);
      expect(library.entries, isEmpty);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(router.current.name, welcomeName);

      pickedText = backupText;
      await openRestore();
      expect(find.textContaining('1 entries ready'), findsOneWidget);
      expect(library.entries, isEmpty);
      final cancel = find.text('Cancel');
      expect(cancel.hitTestable(), findsOneWidget);
      await tester.tap(cancel);
      await tester.pump();
      await tester.runAsync(() => settings.backupOperation);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(library.entries, isEmpty);
      expect(router.current.name, welcomeName);
      expect(navigation, isEmpty);
      expect(app.state.sessionRevision, 0);

      await openRestore();
      final merge = find.text('Merge');
      if (tv) {
        Focus.of(tester.element(merge)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(merge);
      }
      await tester.pump();
      await tester.runAsync(() => settings.backupOperation);
      await tester.pumpAndSettle();
      expect(calls, List.filled(4, 'open'));
      expect(library.entries.single.id, song.id);
      expect(await tester.runAsync(() => db.getServers()), isEmpty);
      expect(navigation, [true]);
      expect(router.stack.map((page) => page.name), [homeName]);
      expect(entry, findsNothing);
      expect(find.text('Start using Videre'), findsNothing);
      expect(find.text(song.title), findsOneWidget);
      expect(find.text('Library restored.'), findsOneWidget);
      expect(player.restoreCalls, ['prepare', 'reload']);
      expect(app.state.sessionRevision, 1);
      final restoredLibrary =
          db.getSettings(restoredLibrarySettingName)?.value == 'true';
      expect(restoredLibrary, isTrue);
      final restartedRouter =
          AppRouter(hasServer: false, restoredLibrary: restoredLibrary);
      addTearDown(restartedRouter.dispose);
      expect(
          restartedRouter.routes
              .where((route) => route.initial)
              .map((route) => route.page.name),
          [homeName]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Settings restore retains the instance and returns to Home',
      (tester) async {
    const server = Server(url: 'https://saved.example', id: 'existing');
    const song = MusicLibraryEntry(
      kind: MusicLibraryKind.song,
      id: 'abcdefghijk',
      title: 'Merged song',
    );
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      final source = await SembastSqfDb.createInMemory();
      await MusicLibraryService.forProfile(source, source.profileId).save(song);
      backupText = (await source.exportBackup()).encode();
      await source.close();
      await db.upsertServer(server);
      await db.useServer(server);
      downloads = DownloadManagerCubit(const DownloadManagerState(), player);
    });
    messenger.setMockMethodCallHandler(files, (_) async => backupText);
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);

    const settingsRoute = NamedRoute('RestoreSettings');
    final router = RootStackRouter.build(routes: [
      NamedRouteDef(
        name: MainRoute.name,
        path: '/',
        builder: (_, __) => Scaffold(
          body: Text(library.entries.singleOrNull?.title ?? 'Home'),
        ),
      ),
      NamedRouteDef(
        name: settingsRoute.routeName,
        path: '/settings',
        builder: (context, _) => Scaffold(
          body: TextButton(
            onPressed: () => settings.backupLibrary(context, restore: true),
            child: const Text('Restore'),
          ),
        ),
      ),
    ]);
    addTearDown(router.dispose);
    app.resetNavigation = (_) =>
        router.replaceAll([const MainRoute()], updateExistingRoutes: false);
    await tester.pumpWidget(routedApp(router));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    router.push<void>(settingsRoute);
    await tester.pumpAndSettle();

    await tester.runAsync(() => tester.tap(find.text('Restore')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Merge'));
    await tester.pump();
    await tester.runAsync(() => settings.backupOperation);
    await tester.pumpAndSettle();

    expect(router.stack.map((page) => page.name), [MainRoute.name]);
    expect(find.text(song.title), findsOneWidget);
    expect(find.text('Restore'), findsNothing);
    expect(find.text('Library restored.'), findsOneWidget);
    expect(app.state.server?.accountId, server.accountId);
    expect(
        (await tester.runAsync(() => db.getCurrentlySelectedServer()))!
            .accountId,
        server.accountId);
    expect(app.state.sessionRevision, 1);
    expect(tester.takeException(), isNull);
  });

  Widget restoreButton() => MultiBlocProvider(
        providers: [
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<DownloadManagerCubit>.value(value: downloads),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
              body: Builder(
                  builder: (context) => TextButton(
                        onPressed: () =>
                            settings.backupLibrary(context, restore: true),
                        child: const Text('Restore'),
                      ))),
        ),
      );

  for (final scenario in [
    (existing: false, imported: true, replace: true, expected: true),
    (existing: true, imported: false, replace: true, expected: false),
    (existing: false, imported: true, replace: false, expected: false),
  ]) {
    testWidgets(
        'restore immediately applies effective Wi-Fi preference $scenario',
        (tester) async {
      await tester.runAsync(() async {
        final source = await SembastSqfDb.createInMemory();
        await source.saveSetting(
            SettingsValue('downloads-wifi-only', '${scenario.imported}'));
        backupText = (await source.exportBackup()).encode();
        await source.close();
        await db.saveSetting(
            SettingsValue('downloads-wifi-only', '${scenario.existing}'));
        downloads = DownloadManagerCubit(const DownloadManagerState(), player);
        await downloads.setWifiOnly(scenario.existing);
      });
      messenger.setMockMethodCallHandler(files, (call) async => backupText);
      messenger.setMockMethodCallHandler(
          pathProvider, (call) async => documents.path);
      await tester.pumpWidget(restoreButton());
      // Keep the restore's file and database continuations on the real clock.
      await tester.runAsync(() async {
        await tester.tap(find.text('Restore'));
      });
      await tester.pumpAndSettle();
      await tester
          .tap(find.text(scenario.replace ? 'Replace local data' : 'Merge'));
      await tester.pump();
      await tester.runAsync(() => settings.backupOperation);
      await tester.pumpAndSettle();
      expect(downloads.state.wifiOnly, scenario.expected);
      expect(downloads.state.waitingForWifi, scenario.expected);
      expect(
          db.getSettings('downloads-wifi-only')?.value, '${scenario.expected}');
      expect(settings.state.settings['downloads-wifi-only']?.value,
          '${scenario.expected}');
      expect(find.text('Library restored.'), findsOneWidget);
    });
  }

  testWidgets('restore confirmation cannot replace a different profile',
      (tester) async {
    const wifiOnly = 'downloads-wifi-only';
    final owner = db.forProfile(db.profileId);
    late String otherProfile;
    await tester.runAsync(() async {
      await owner.saveSetting(SettingsValue(wifiOnly, 'true'));
      backupText = (await owner.exportBackup()).encode();
      await owner.saveSetting(SettingsValue(wifiOnly, 'false'));
      otherProfile = (await db.createProfile('Other')).id;
      await db
          .forProfile(otherProfile)
          .saveSetting(SettingsValue(wifiOnly, 'false'));
      downloads = DownloadManagerCubit(const DownloadManagerState(), player);
    });
    messenger.setMockMethodCallHandler(files, (_) async => backupText);
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    await tester.pumpWidget(restoreButton());
    await tester.runAsync(() => tester.tap(find.text('Restore')));
    await tester.pumpAndSettle();

    await tester.runAsync(() => db.useProfile(otherProfile));
    await tester.tap(find.text('Replace local data'));
    await tester.pump();
    await tester.runAsync(() => settings.backupOperation);
    await tester.pumpAndSettle();

    expect(owner.getSettings(wifiOnly)?.value, 'false');
    expect(db.getSettings(wifiOnly)?.value, 'false');
    expect(find.text('Library restored.'), findsNothing);
  });
}
