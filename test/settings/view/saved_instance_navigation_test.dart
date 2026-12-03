import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/network/nerdvpn_origin.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/utils/file_db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _BackgroundMirror extends Fake implements FileDB {
  Server? selected;

  @override
  Future<void> useProfile(String id) async {}

  @override
  Future<void> useServer(Server server) async => selected = server;

  @override
  Future<void> syncWithDb() async {}

  @override
  Future<void> insertLogs(AppLog log) async {}

  @override
  Future<void> upsertServer(Server server) async => selected = server;
}

class _NavigationApp extends AppCubit {
  _NavigationApp(super.initialState, {required super.backgroundDatabase});

  @override
  void onReady() {}
}

class _LibraryLoginService extends Service {
  final calls = <(String, String?)>[];
  String? grant;

  @override
  Future<void> validateCurrentSessionSafely() async {}

  @override
  Future<void> syncHistory() async {}

  @override
  Future<String?> logIn(String accountId, {String? profileId}) async {
    calls.add((accountId, profileId));
    final owner = db.forProfile(profileId!);
    final saved = owner.getAccount(accountId)!;
    if (grant != null) {
      await owner.upsertServer(saved.copyWith(authToken: grant));
    }
    return grant;
  }
}

void main() {
  const primary =
      Server(id: 'primary', name: 'Primary', url: 'https://primary.example');
  const added =
      Server(id: 'added', name: 'Added', url: 'https://added.example');
  late AppCubit app;
  late _BackgroundMirror mirror;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    mirror = _BackgroundMirror();
    app = _NavigationApp(AppState(0, null, HomeLayout()),
        backgroundDatabase: mirror);
    app.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    await app.initState();
  });

  tearDown(() async {
    await app.close();
    await db.close();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  AutoRoute validationRoute(Server account, {bool television = false}) {
    return AutoRoute(
      path: '/validate',
      page: PageInfo(television ? TvAddServerRoute.name : AddServerRoute.name,
          builder: (_) => Scaffold(body: Builder(builder: (context) {
                return TextButton(
                  onPressed: () => context.router
                      .maybePop<ValidatedSetupAccount>(
                          (server: account, mediaCompanionDecision: null)),
                  child: const Text('Return validated instance'),
                );
              }))),
    );
  }

  Future<void> mount(WidgetTester tester, RootStackRouter router,
      {bool withPrimary = true}) async {
    if (withPrimary) {
      await tester.runAsync(() async {
        await db.upsertServer(primary);
        await app.initState();
      });
    }
    addTearDown(router.dispose);
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp.router(
        routerConfig: router.config(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ));
    await settle(tester);
  }

  for (final television in [false, true]) {
    testWidgets('instance setup returns to the same draft (TV: $television)',
        (tester) async {
      final settings = PageInfo('TestSettings', builder: (_) {
        return Scaffold(body: Builder(builder: (context) {
          return TextButton(
            onPressed: () =>
                openInstancesSettings(context, television: television),
            child: const Text('Open Instances'),
          );
        }));
      });
      // Phone settings are nested while the setup route belongs to the root.
      final root = television
          ? AutoRoute(page: settings, path: '/')
          : AutoRoute(
              page: PageInfo('TestMain', builder: (_) => const AutoRouter()),
              path: '/',
              children: [AutoRoute(page: settings, path: '', initial: true)]);
      final router = RootStackRouter.build(routes: [
        root,
        validationRoute(added, television: television),
      ]);
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await mount(tester, router);
      await tester.tap(find.text('Open Instances'));
      await settle(tester);
      await tester.tap(find.text('Video playback'));
      await settle(tester);

      final first = find.text('First choice');
      final firstTile = find.widgetWithText(ListTile, 'First choice');
      const label = 'Primary · https://primary.example';
      final save = find.widgetWithText(FilledButton, 'Save');
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      await tester.tap(first);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(SimpleDialog), matching: find.text(label)));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

      await tester.tap(find.text('Add instance'));
      await tester.pumpAndSettle();
      expect(
          find.text('Return validated instance').hitTestable(), findsOneWidget);
      await tester
          .runAsync(() => tester.tap(find.text('Return validated instance')));
      await settle(tester);

      expect(first.hitTestable(), findsOneWidget);
      expect(find.descendant(of: firstTile, matching: find.text(label)),
          findsOneWidget);
      expect(find.text('Add instance'), findsNothing);
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      expect(db.getAccount(added.accountId), isNotNull);
      final selected = await tester.runAsync(db.getCurrentlySelectedServer);
      expect(selected?.accountId, primary.accountId);
      expect(
          InstanceActivityPreferences.preference(db, InstanceActivity.video)
              .primaryChoice,
          isNull);
    });
  }

  group('NerdVPN library linking after setup', () {
    const keyOnly = Server(
        id: 'new-account',
        name: 'NerdVPN',
        url: 'https://invidious.nerdvpn.de');
    const prompt = 'Link your NerdVPN library?';
    late _LibraryLoginService login;
    late Service previous;

    setUp(() {
      previous = service;
      service = login = _LibraryLoginService();
    });
    tearDown(() => service = previous);

    Future<RootStackRouter> save(WidgetTester tester, Server account,
        {bool television = false, Completer<void>? firstSetup}) async {
      final home = television ? const TvHomeRoute() : const MainRoute();
      final router = RootStackRouter.build(routes: [
        AutoRoute(
          path: '/',
          page: PageInfo('TestOnboarding',
              builder: (_) => Scaffold(body: Builder(builder: (context) {
                    return TextButton(
                        onPressed: () async {
                          await AddServerScreen.openSetup(context,
                              television: television);
                          firstSetup?.complete();
                        },
                        child: const Text('Start setup'));
                  }))),
        ),
        validationRoute(account, television: television),
        if (firstSetup != null)
          AutoRoute(
              path: '/home',
              page: PageInfo(home.routeName,
                  builder: (_) => const Scaffold(body: Text('Home')))),
        AutoRoute(
            path: '/manage',
            page: PageInfo(
                television
                    ? TvManageSingleServerRoute.name
                    : ManageSingleServerRoute.name,
                builder: (_) => const Scaffold(body: Text('Manage account')))),
      ]);
      if (firstSetup != null) {
        app.resetNavigation = (hasServer) async {
          expect(hasServer, isTrue);
          await router.replaceAll([home], updateExistingRoutes: false);
        };
      }
      await mount(tester, router, withPrimary: firstSetup == null);
      await tester.tap(find.text('Start setup'));
      await settle(tester);
      await tester
          .runAsync(() => tester.tap(find.text('Return validated instance')));
      await settle(tester);
      expect(db.getAccount(account.accountId),
          account.copyWith(inUse: firstSetup != null));
      return router;
    }

    Future<void> expectManaged(
        WidgetTester tester, RootStackRouter router, Server account) async {
      expect(find.text(prompt), findsNothing);
      expect(find.text('Manage account').hitTestable(), findsOneWidget);
      expect(
          router.current.argsAs<ManageSingleServerRouteArgs>().server, account);
      expect(db.getAccount(account.accountId), account);
      expect(app.state.server?.accountId, primary.accountId);
      final active = await tester.runAsync(db.getCurrentlySelectedServer);
      expect(active?.accountId, primary.accountId);
    }

    for (final dismiss in [false, true]) {
      testWidgets(
          dismiss
              ? 'Back keeps the key-only account'
              : 'Keep browsing keeps the key-only account', (tester) async {
        final router = await save(tester, keyOnly);
        expect(find.text(prompt), findsOneWidget);
        if (dismiss) {
          await tester.binding.handlePopRoute();
        } else {
          await tester.tap(find.text('Keep browsing'));
        }
        await settle(tester);
        expect(login.calls, isEmpty);
        await expectManaged(tester, router, keyOnly);
      });
    }

    for (final grant in [null, 'fixture-library-token']) {
      testWidgets(
          grant == null
              ? 'canceling browser sign-in keeps the key-only account'
              : 'sign-in links the just-saved account', (tester) async {
        login.grant = grant;
        final router = await save(tester, keyOnly);
        expect(find.text(prompt), findsOneWidget);
        await tester
            .runAsync(() => tester.tap(find.text('Sign in to link library')));
        await settle(tester);
        expect(login.calls, [(keyOnly.accountId, keyOnly.profileId)]);
        await expectManaged(tester, router, keyOnly.copyWith(authToken: grant));
      });
    }

    group('first account', () {
      for (final television in [false, true]) {
        testWidgets(
            'links before Welcome is replaced by Home (TV: $television)',
            (tester) async {
          expect(await tester.runAsync(db.getServers), isEmpty);
          login.grant = 'fixture-first-account-token';
          final finished = Completer<void>();
          final router = await save(tester, keyOnly,
              television: television, firstSetup: finished);
          expect(find.text(prompt), findsOneWidget);
          expect(app.state.server, isNull);
          await tester
              .runAsync(() => tester.tap(find.text('Sign in to link library')));
          for (var attempt = 0;
              !finished.isCompleted && attempt < 150;
              attempt++) {
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 5)));
            await tester.pump(const Duration(milliseconds: 50));
          }
          await settle(tester);
          final expected =
              keyOnly.copyWith(inUse: true, authToken: login.grant);
          expect(login.calls, [(keyOnly.accountId, keyOnly.profileId)]);
          expect(router.stack.map((page) => page.name),
              [television ? TvHomeRoute.name : MainRoute.name]);
          expect(find.text('Home').hitTestable(), findsOneWidget);
          expect(finished.isCompleted, isTrue);
          expect(app.state.server, expected);
          expect(mirror.selected, expected);
          expect(
              await tester.runAsync(db.getCurrentlySelectedServer), expected);
        });
      }
    });

    for (final (name, account) in [
      ('token', keyOnly.copyWith(authToken: 'existing-test-token')),
      ('cookie', keyOnly.copyWith(sidCookie: 'existing-test-cookie')),
      ('onion', keyOnly.copyWith(url: 'http://$nerdVpnOnionHost')),
    ]) {
      testWidgets('$name account goes straight to management', (tester) async {
        final router = await save(tester, account);
        expect(login.calls, isEmpty);
        await expectManaged(tester, router, account);
      });
    }
  });
}
