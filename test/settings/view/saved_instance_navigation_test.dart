import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';

void main() {
  const primary =
      Server(id: 'primary', name: 'Primary', url: 'https://primary.example');
  const added =
      Server(id: 'added', name: 'Added', url: 'https://added.example');
  late AppCubit app;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(primary);
    app = TestAppCubit(AppState(0, primary, HomeLayout()));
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
        AutoRoute(
          path: '/validate',
          page: PageInfo(
              television ? TvAddServerRoute.name : AddServerRoute.name,
              builder: (_) => Scaffold(body: Builder(builder: (context) {
                    return TextButton(
                      onPressed: () => context.router
                          .maybePop<ValidatedSetupAccount>(
                              (server: added, mediaCompanionDecision: null)),
                      child: const Text('Return validated instance'),
                    );
                  }))),
        ),
      ]);
      addTearDown(router.dispose);
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp.router(
          routerConfig: router.config(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ));
      await settle(tester);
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
}
