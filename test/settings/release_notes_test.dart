import 'dart:async';
import 'dart:convert';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart' show db;
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/services/app_updates.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/app_updates.dart';
import 'package:clipious/settings/views/screens/app_updates.dart';
import 'package:clipious/settings/views/screens/release_notes.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _UpdateSettings extends TestSettingsCubit {
  _UpdateSettings(super.initialState, super.appCubit);
  int requests = 0;
  Future<String?> Function() response = () async => '1.2.4';

  @override
  Future<String?> fetchAppUpdate(String installed) {
    requests++;
    return response();
  }
}

void main() {
  group('App updates', () {
    Map<String, Object> release(String tag) => {
          'tag_name': 'v$tag',
          'prerelease': tag.contains('-'),
          'draft': false,
          'assets': [
            {'name': 'app-release.apk', 'state': 'uploaded'}
          ],
          'html_url': 'https://elsewhere.invalid/',
        };

    test(
        'stable checks use the official endpoint without credentials or redirects',
        () async {
      final requests = <http.Request>[];
      final result = await latestAppUpdate('1.2.3+777',
          createClient: () => MockClient((request) async {
                requests.add(request);
                return http.Response(jsonEncode(release('1.2.4')), 200);
              }));
      final request = requests.single;
      expect(request.url.toString(),
          'https://api.github.com/repos/DVBeckwitt/Videre/releases/latest');
      expect(request.followRedirects, isFalse);
      expect(request.headers['User-Agent'], 'Videre');
      expect(request.headers['Authorization'], isNull);
      expect(request.headers['Cookie'], isNull);
      expect(result, '1.2.4');
      await expectLater(
          latestAppUpdate('1.2.3',
              createClient: () => MockClient((_) async =>
                  http.Response(jsonEncode(release('1.2.4-beta.1')), 200))),
          throwsFormatException);
    });

    test('beta checks compare eligible APKs and ignore drafts and other builds',
        () async {
      Future<String?> check(List<Object> versions) =>
          latestAppUpdate('1.2.4-beta.2',
              createClient: () => MockClient(
                  (_) async => http.Response(jsonEncode(versions), 200)));
      final releases = [
        release('1.2.4-beta.10'),
        release('1.2.4-beta.2'),
        release('1.2.5-fdroid'),
        {...release('1.2.6'), 'draft': true},
        {...release('1.2.7'), 'assets': []},
      ];
      expect(await check(releases), '1.2.4-beta.10');
      expect(await check([...releases, release('1.2.4')]), '1.2.4');
      expect(await check([release('1.2.4-beta.2')]), isNull);
      expect(await check([release('1.2.3')]), isNull);
    });

    test('installed version changes and invalid cached links clear the badge',
        () {
      final now = DateTime.utc(2026, 12, 17);
      final status = AppUpdateStatus('1.2.3', now, available: '1.2.4');
      expect(status.due(now.add(const Duration(hours: 23))), isFalse);
      expect(status.due(now.add(const Duration(days: 1))), isTrue);
      expect(AppUpdateStatus.read(status.encode(), '1.2.4'), isNull);
      expect(
          AppUpdateStatus.read(
              status.encode().replaceFirst('1.2.4', '../other'), '1.2.3'),
          isNull);
    });

    group('profile', () {
      late TestAppCubit app;
      late _UpdateSettings settings;

      setUp(() async {
        db = await SembastSqfDb.createInMemory();
        app = TestAppCubit(AppState(0, null, HomeLayout()));
        await app.initState();
        app.intentDataStreamSubscription =
            const Stream<void>.empty().listen((_) {});
        final info = PackageInfo(
            appName: 'Videre',
            packageName: 'videre',
            version: '1.2.3',
            buildNumber: '3');
        settings = _UpdateSettings(
            SettingsState.init().copyWith(packageInfo: info), app);
      });

      tearDown(() async {
        await settings.close();
        await app.close();
        await db.close();
      });

      test(
          'automatic checks require opt-in, share requests and keep results offline',
          () async {
        await settings.checkForAppUpdate(automatic: true);
        expect(settings.requests, 0);
        await settings.setAppUpdateChecks(true);
        final first = settings.checkForAppUpdate(automatic: true);
        final second = settings.checkForAppUpdate();
        expect(await first, isTrue);
        expect(await second, isTrue);
        await settings.checkForAppUpdate(automatic: true);
        expect(settings.requests, 1);
        settings.response = () async => throw const FormatException();
        expect(await settings.checkForAppUpdate(), isFalse);
        expect(settings.requests, 2);
        expect(settings.state.appUpdateStatus?.available, '1.2.4');
        final cached = SettingsState.init()
            .copyWith(packageInfo: settings.state.packageInfo);
        expect(cached.appUpdateStatus?.available, '1.2.4');
        expect(cached.appUpdateChecks, isTrue);
        settings.response = () async => null;
        await settings.checkForAppUpdate();
        expect(settings.state.appUpdateStatus?.available, isNull);
      });

      test('turning checks off discards a pending automatic result', () async {
        await settings.setAppUpdateChecks(true);
        final response = Completer<String?>();
        settings.response = () => response.future;
        final checking = settings.checkForAppUpdate(automatic: true);
        await settings.setAppUpdateChecks(false);
        response.complete('1.2.4');
        expect(await checking, isFalse);
        expect(settings.state.appUpdateStatus, isNull);
      });

      testWidgets(
          'automatic checks wait for a quiet foreground and yield to music',
          (tester) async {
        final pending = Completer<String?>();
        settings.response = () => pending.future;
        final oldLifecycle = tester.binding.lifecycleState;
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        if (oldLifecycle != null) {
          addTearDown(() =>
              tester.binding.handleAppLifecycleStateChanged(oldLifecycle));
        }
        final player = (await tester.runAsync(() async {
          await settings.setAppUpdateChecks(true);
          return TestPlayerCubit(PlayerState.init(null), settings);
        }))!;
        addTearDown(player.close);
        await tester.pumpWidget(MultiBlocProvider(providers: [
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
        ], child: const IdleAppUpdateCheck()));
        await tester.pump(const Duration(seconds: 14));
        expect(settings.requests, 0);
        final owner = Object();
        final budget = Object();
        MusicStartupPriority.begin(owner, budget);
        addTearDown(() => MusicStartupPriority.end(owner, budget));
        await tester.pump(const Duration(seconds: 17));
        expect(settings.requests, 0);
        MusicStartupPriority.end(owner, budget);
        await tester.pump();
        await tester.pump(const Duration(seconds: 16));
        expect(settings.requests, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => settings.setAppUpdateChecks(false));
        pending.complete('1.2.4');
        await tester.pump();
        expect(settings.state.appUpdateStatus, isNull);
      });

      testWidgets('TV Select checks for an update on the focused button',
          (tester) async {
        await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
            value: settings,
            child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: AppUpdatesScreen(television: true))));
        await tester.pumpAndSettle();
        expect(
            Focus.of(tester.element(find.text('Check now'))).hasFocus, isTrue);
        expect(settings.requests, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(settings.requests, 1);
        expect(find.text('Videre 1.2.4 is available'), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
      }, variant: TargetPlatformVariant({TargetPlatform.android}));

      for (final tv in [false, true]) {
        testWidgets(
            'gear quietly marks the release and shows a copy-only link (TV: $tv)',
            (tester) async {
          final copied = <Object?>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform,
              (call) async {
            if (call.method == 'Clipboard.setData') copied.add(call.arguments);
            return null;
          });
          addTearDown(() => messenger.setMockMethodCallHandler(
              SystemChannels.platform, null));
          await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
              value: settings,
              child: MaterialApp(
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  home: Builder(
                      builder: (context) => Scaffold(
                          body: IconButton(
                              onPressed: () =>
                                  openAppUpdates(context, television: tv),
                              icon: const SettingsUpdateIcon()))))));
          expect(find.byType(Badge), findsNothing);
          await tester.runAsync(() => settings.checkForAppUpdate());
          await tester.pumpAndSettle();
          expect(find.byType(Badge), findsOneWidget);
          expect(tester.widget<Icon>(find.byIcon(Icons.settings)).semanticLabel,
              'Videre 1.2.4 is available');
          expect(find.byType(Dialog), findsNothing);
          await tester.tap(find.byIcon(Icons.settings));
          await tester.pumpAndSettle();
          expect(find.text('Videre 1.2.4 is available'), findsOneWidget);
          expect(settings.state.appUpdateChecks, isFalse);
          expect(copied, isEmpty);
          await tester.ensureVisible(find.text('Copy release link'));
          await tester.tap(find.text('Copy release link'));
          await tester.pumpAndSettle();
          expect(copied, [
            {'text': 'https://github.com/DVBeckwitt/Videre/releases/tag/v1.2.4'}
          ]);
          expect(find.byType(Dialog), findsNothing);
          expect(settings.requests, 1);
        });
      }
    });
  });

  test('bundled tags sort stable releases and beta numbers in release order',
      () {
    expect(
        releaseVersionsFromAssets([
          'docs/releases/v1.2.10-beta.2.md',
          'docs/releases/v1.2.9.md',
          'docs/releases/v1.2.10.md',
          'docs/releases/v1.2.10-beta.10.md',
          'docs/releases/README.md',
          'docs/releases/verification.md',
          'other/v2.0.0.md',
        ]),
        ['1.2.10', '1.2.10-beta.10', '1.2.10-beta.2', '1.2.9']);
  });

  Future<void> open(WidgetTester tester, String version,
      {bool television = false}) async {
    final assets = PlatformAssetBundle();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) =>
          DefaultAssetBundle(bundle: assets, child: child!),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) {
        return Scaffold(
          body: TextButton(
            onPressed: () =>
                openReleaseNotes(context, version, television: television),
            child: const Text('About'),
          ),
        );
      }),
    ));
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
  }

  Future<void> selectRelease(WidgetTester tester, String version) async {
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    final option = find.text(version).hitTestable();
    await tester.scrollUntilVisible(option, 150,
        scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    await tester.tap(option.last);
    await tester.pumpAndSettle();
  }

  testWidgets('reads the installed beta offline and opens another release',
      (tester) async {
    await open(tester, '1.22.51-beta.4+60955');
    expect(find.text('1.22.51-beta.4 (installed)'), findsOneWidget);
    expect(find.text('Videre 1.22.51 Beta 4'), findsOneWidget);
    expect(find.textContaining('• Audio-only playback.'), findsOneWidget);
    expect(find.textContaining('**'), findsNothing);
    await selectRelease(tester, '1.22.50');
    expect(find.text('Videre 1.22.50'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('About'), findsOneWidget);
  });

  testWidgets('a missing installed release can still browse bundled history',
      (tester) async {
    await open(tester, '1.99.0');
    expect(find.text('1.99.0 (installed)'), findsOneWidget);
    expect(find.textContaining('aren’t included'), findsOneWidget);
    await selectRelease(tester, '1.22.51');
    expect(find.text('Videre 1.22.51'), findsOneWidget);
    expect(find.textContaining('aren’t included'), findsNothing);
  });

  testWidgets('a TV remote can read past the first screen and choose a release',
      (tester) async {
    await open(tester, '1.22.51', television: true);
    final list = tester.widget<ListView>(find.byType(ListView));
    final scroll = list.controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
    }
    expect(scroll.offset, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Videre 1.22.51 Beta 4'), findsOneWidget);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  for (final television in [false, true]) {
    testWidgets(
        'a note link offers its tagged address for copying (TV: $television)',
        (tester) async {
      final copied = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add(call.arguments);
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await open(tester, '1.22.40', television: television);
      const label = 'Music network details';
      const address =
          'https://github.com/DVBeckwitt/Videre/blob/v1.22.40/docs/music.md#network-boundary';
      if (television) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.text('GitHub release page'), findsOneWidget);
        final menuLink = find.descendant(
            of: find.byType(PopupMenuItem<Uri>), matching: find.text(label));
        for (var i = 0;
            i < 3 && !Focus.of(tester.element(menuLink)).hasFocus;
            i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        final inlineLink = find.text(label).hitTestable();
        await tester.scrollUntilVisible(inlineLink, 200);
        await tester.pumpAndSettle();
        await tester.tap(inlineLink);
      }
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SelectableText, address), findsOneWidget);
      expect(copied, isEmpty);
      await tester.tap(find.text('Copy to clipboard'));
      await tester.pumpAndSettle();
      expect(copied, [
        {'text': address}
      ]);
    }, variant: TargetPlatformVariant({TargetPlatform.android}));
  }
}
