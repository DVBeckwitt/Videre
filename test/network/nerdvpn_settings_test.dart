import 'dart:async';
import 'dart:io';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app;
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/instance_connection_probe_failure.dart';
import 'package:clipious/settings/services/media_companion_probe.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/settings/views/components/nerdvpn_access_settings.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/settings/views/screens/manage_single_server.dart';
import 'package:clipious/settings/views/tv/screens/add_server.dart';
import 'package:clipious/settings/views/tv/screens/manage_single_server.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart' as tv;
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/tv/components/tv_text_field.dart';
import 'package:clipious/utils/views/tv/components/tv_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';
import 'package:settings_ui/settings_ui.dart' as phone;
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/link.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

const _access = MethodChannel('videre/nerdvpn_access');
const _torBrowser = MethodChannel('videre/tor_browser');
const _account =
    Server(id: 'nerdvpn-account', url: 'https://invidious.nerdvpn.de');
const _onionOrigin =
    'http://nerdvpneaggggfdiurknszkbmhvjndks5z5k3g5yp4nhphflh3n3boad.onion';
const _onionAccount = Server(id: 'onion-account', url: _onionOrigin);
const _manualKey = 'nvpn_0123456789abcdefghijklmnopqrstuv';
const _replacementKey = 'nvpn_ABCDEFGHIJKLMNOPQRSTUVWXYZ012345';
const _savedKeyStatus = {
  'state': 'ready',
  'hasKey': true,
  'revision': 7,
  'authIntent': 9,
};

http.Response _probeResponse(String path) => http.Response(
    path == urlStats
        ? '{"software":{"name":"invidious"}}'
        : '{"videoId":"$setupSampleVideoId"}',
    200,
    headers: {'content-type': 'application/json'});

class _PreferencesLauncher extends UrlLauncherPlatform {
  final urls = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    urls.add(url);
    return true;
  }
}

class _SettingsApp extends AppCubit {
  _SettingsApp() : super(AppState(0, null, HomeLayout()));

  @override
  void onReady() {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  void initState() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var nativeStatus = <String, Object?>{};
  final calls = <String>[];
  final browserCalls = <MethodCall>[];
  var torBrowserAvailable = false;
  late _PreferencesLauncher launcher;
  late UrlLauncherPlatform originalLauncher;
  late bool originalTv;

  setUp(() {
    originalTv = app.isTv;
    app.isTv = false;
    originalLauncher = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = launcher = _PreferencesLauncher();
    nativeStatus = {'state': 'ready'};
    calls.clear();
    browserCalls.clear();
    torBrowserAvailable = false;
    messenger.setMockMethodCallHandler(_torBrowser, (call) async {
      browserCalls.add(call);
      return torBrowserAvailable;
    });
    messenger.setMockMethodCallHandler(_access, (call) async {
      calls.add(call.method);
      return nativeStatus;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_access, null);
    messenger.setMockMethodCallHandler(_torBrowser, null);
    UrlLauncherPlatform.instance = originalLauncher;
    app.isTv = originalTv;
  });

  Future<void> showPanel(WidgetTester tester,
      {Future<void> Function()? onCheck,
      Future<void> Function(String)? onSaveKey,
      Server account = _account,
      bool authenticating = false,
      bool verifiedAfterCheck = false}) async {
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: NerdVpnAccessSettings(
            account: account,
            authenticating: authenticating,
            onCheck: () async {
              await onCheck?.call();
              return verifiedAfterCheck;
            },
            onSaveKey: onSaveKey ?? (_) async {},
          ),
        ),
      ),
    ));
    if (authenticating) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    } else {
      await tester.pumpAndSettle();
    }
  }

  Future<void> showManager(WidgetTester tester,
      {required bool television, Server account = _account}) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final documents = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('videre-nerdvpn-settings-')))!;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(
        pathProvider, (_) async => documents.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(pathProvider, null);
      await documents.delete(recursive: true);
    });
    db = (await tester.runAsync(() => SembastSqfDb.createInMemory()))!;
    await tester.runAsync(() => db.upsertServer(account));
    final app = _SettingsApp();
    addTearDown(() async {
      await app.close();
      await db.close();
    });
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: television
            ? TvManageSingleServerScreen(server: account)
            : ManageSingleServerScreen(server: account),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<MethodCall> openSignIn(WidgetTester tester,
      {required bool television, required String label, String? grant}) async {
    const browser = MethodChannel('videre/gateway_auth');
    final signIns = <MethodCall>[];
    messenger.setMockMethodCallHandler(browser, (call) async {
      if (call.method == 'signIn') signIns.add(call);
      return call.method == 'signIn' ? grant : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(browser, null));
    final button = find.text(label);
    expect(button, findsOneWidget);
    await tester.ensureVisible(button);
    if (find
        .ancestor(of: button, matching: find.byType(NerdVpnAccessSettings))
        .evaluate()
        .isNotEmpty) {
      final cubit = tester.element(button).read<ServerSettingsCubit>();
      if (television) {
        Focus.of(tester.element(button)).requestFocus();
        await tester.pump();
      }
      await tester.runAsync(() async {
        final finished = cubit.stream
            .skipWhile((state) => !state.authenticating)
            .firstWhere((state) => !state.authenticating);
        if (television) {
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(button);
        }
        await finished.timeout(const Duration(seconds: 5));
      });
    } else {
      final tile = find.ancestor(
          of: button,
          matching:
              find.byType(television ? tv.SettingsTile : phone.SettingsTile));
      final action = television
          ? tester.widget<tv.SettingsTile>(tile).onSelected!
          : tester.widget<phone.SettingsTile>(tile).onPressed!;
      await tester.runAsync(() async => await action(tester.element(tile)));
    }
    await tester.pumpAndSettle();
    return signIns.single;
  }

  void mockService(Future<http.Response> Function(http.Request) request) {
    final original = service;
    final client = MockClient(request);
    service = Service(httpClient: client);
    addTearDown(() {
      service = original;
      client.close();
    });
  }

  test('existing HTTP authorization keeps the configured gateway sign-in', () {
    final state = ServerSettingsState(
        server: _account
            .copyWith(customHeaders: {'authorization': 'Basic fixture'}));
    expect(state.hasBasicAuth, isTrue);
    expect(state.usesNerdVpnAccountSignIn, isFalse);
  });

  testWidgets(
      'waiting state displays the server date and offers an explicit eligibility check',
      (tester) async {
    final availableAt = DateTime.utc(2031, 2, 18, 9, 30);
    nativeStatus = {
      'state': 'waiting',
      'availableAt': availableAt.toIso8601String(),
    };
    var checks = 0;
    await showPanel(tester, onCheck: () async {
      checks++;
      nativeStatus = {'state': 'ready'};
    });

    final displayDate =
        DateFormat.yMMMd('en').add_jm().format(availableAt.toLocal());
    expect(find.textContaining(displayDate), findsOneWidget);
    expect(find.textContaining('not approved API access'), findsOneWidget);
    expect(find.text('Check eligibility'), findsOneWidget);
    final locals = AppLocalizations.of(
        tester.element(find.byType(NerdVpnAccessSettings)))!;
    expect(find.text(locals.chooseInstance), findsOneWidget);
    expect(checks, 0);
    await tester.tap(find.text('Check eligibility'));
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(find.text('An API key is saved securely for this account.'),
        findsOneWidget);
  });

  testWidgets(
      'waiting without a date still explains pending approval and the next step',
      (tester) async {
    nativeStatus = {'state': 'waiting'};
    await showPanel(tester);
    expect(find.textContaining('not approved API access'), findsOneWidget);
    expect(find.textContaining('temporarily unavailable'), findsNothing);
    expect(find.text('Check eligibility'), findsOneWidget);
    expect(calls, ['status']);
  });

  testWidgets('a failed refresh keeps the known pending status visible',
      (tester) async {
    nativeStatus = {
      'state': 'waiting',
      'availableAt': '2031-02-18T09:30:00Z',
    };
    await showPanel(tester, onCheck: () async {
      throw StateError('private-token');
    });
    await tester.tap(find.text('Check eligibility'));
    await tester.pumpAndSettle();
    expect(find.textContaining('not approved API access'), findsOneWidget);
    expect(find.textContaining('private-token'), findsNothing);
    expect(find.text('Check eligibility'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'disabled access waits for Check again and coalesces a pending UI action',
      (tester) async {
    nativeStatus = {'state': 'disabled'};
    final checked = Completer<void>();
    var checks = 0;
    await showPanel(tester, onCheck: () {
      checks++;
      return checked.future;
    });

    expect(find.textContaining('turned off in your NerdVPN preferences'),
        findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(checks, 0);
    expect(calls, ['status']);
    await tester.tap(find.text('Check again'));
    await tester.pump();
    final button = tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Check again'));
    expect(button.onPressed, isNull);
    expect(checks, 1);
    checked.complete();
    await tester.pumpAndSettle();
    expect(checks, 1);
    expect(calls, ['status', 'status']);
  });

  testWidgets('manual key entry is obscured and validates before saving',
      (tester) async {
    final saved = <String>[];
    await showPanel(tester, onSaveKey: (key) async => saved.add(key));
    await tester.tap(find.text('Enter API key'));
    await tester.pumpAndSettle();
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    expect(tester.widget<TextField>(input).enableSuggestions, isFalse);
    await tester.enterText(input, 'invalid-key');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.textContaining('32 letters or digits'), findsOneWidget);

    await tester.enterText(input, _manualKey);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(saved, [_manualKey]);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(_manualKey), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('onion API key entry uses its own account status',
      (tester) async {
    final contexts = <GatewayRequestContext>[];
    messenger.setMockMethodCallHandler(_access, (call) async {
      contexts.add(GatewayRequestContext.tryParse(
          (call.arguments as Map)['context'] as String)!);
      return nativeStatus;
    });
    final saved = <String>[];
    await showPanel(tester,
        account: _onionAccount, onSaveKey: (key) async => saved.add(key));
    await tester.tap(find.text('Enter API key'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), _manualKey);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(saved, [_manualKey]);
    expect(contexts, hasLength(2));
    expect(contexts.every((context) => context.origin.origin == _onionOrigin),
        isTrue);
    expect(
        contexts.first.key,
        isNot(GatewayRequestContext.forAccount(
                _onionAccount.profileId, _onionAccount.accountId, _account.url)!
            .key));
    expect(find.text(_manualKey), findsNothing);
  });

  testWidgets('open key dialog cannot save into a different account',
      (tester) async {
    final originalSaves = <String>[];
    final replacementSaves = <String>[];
    await showPanel(tester, onSaveKey: (key) async => originalSaves.add(key));
    await tester.tap(find.text('Enter API key'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), _manualKey);
    await showPanel(tester,
        account: _account.copyWith(profileId: 'another-profile'),
        onSaveKey: (key) async => replacementSaves.add(key));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(originalSaves, isEmpty);
    expect(replacementSaves, isEmpty);
  });

  testWidgets('HTTPS preferences show the address without a browser handoff',
      (tester) async {
    await showPanel(tester);
    await tester.tap(find.text('Open NerdVPN preferences'));
    await tester.pumpAndSettle();
    expect(launcher.urls, isEmpty);
    expect(browserCalls, isEmpty);
    expect(
        find.widgetWithText(SelectableText,
            'https://invidious.nerdvpn.de/preferences#api-access'),
        findsOneWidget);
    expect(find.text('Copy to clipboard'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('a refused key check shows its advice and leaves Check enabled',
      (tester) async {
    nativeStatus = {'state': 'ready'};
    var checks = 0;
    await showPanel(tester, onCheck: () async {
      if (++checks == 1) {
        throw NerdVpnAccessRequired('rateLimited',
            retryAt: DateTime.utc(2031, 2, 19));
      }
    });
    final button = find.text('Check again');
    await tester.tap(button);
    await tester.pumpAndSettle();
    final locals = AppLocalizations.of(tester.element(button))!;
    expect(find.text(locals.instanceRateLimitedHelp), findsOneWidget);
    expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(checks, 2);
    expect(find.text(locals.instanceRateLimitedHelp), findsNothing);
  });

  testWidgets('onion access without SOCKS explains how to enable Tor routing',
      (tester) async {
    nativeStatus = {'state': 'proxyRequired'};
    await showPanel(tester, account: _onionAccount);
    final locals = AppLocalizations.of(
        tester.element(find.byType(NerdVpnAccessSettings)))!;
    expect(find.text(locals.nerdVpnProxyRequired), findsOneWidget);
    expect(find.text(locals.accountActionFailed), findsNothing);
    expect(find.text('Check again'), findsOneWidget);
  });

  testWidgets(
      'failed access checks show a generic message without exception details',
      (tester) async {
    await showPanel(tester, onCheck: () async {
      throw StateError('private-token $_manualKey');
    });
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.textContaining('private-token'), findsNothing);
    expect(find.text(_manualKey), findsNothing);
    final locals = AppLocalizations.of(
        tester.element(find.byType(NerdVpnAccessSettings)))!;
    expect(find.text(locals.accountActionFailed), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an active sign-in disables access actions', (tester) async {
    await showPanel(tester, authenticating: true);
    for (final button
        in tester.widgetList<TextButton>(find.byType(TextButton))) {
      expect(button.onPressed, isNull);
    }
  });

  testWidgets('external authentication clears feedback and refreshes status',
      (tester) async {
    await showPanel(tester, verifiedAfterCheck: true);
    final panel = find.byType(NerdVpnAccessSettings);
    final locals = AppLocalizations.of(tester.element(panel))!;
    await tester.tap(find.text(locals.nerdVpnCheckAccess));
    await tester.pumpAndSettle();
    expect(find.text(locals.nerdVpnKeyVerified), findsOneWidget);

    await showPanel(tester, authenticating: true);
    expect(find.text(locals.nerdVpnKeyVerified), findsNothing);
    nativeStatus = {'state': 'missing'};
    await showPanel(tester);
    expect(find.text(locals.nerdVpnAccessSignIn), findsOneWidget);
    expect(find.text(locals.nerdVpnAccessReady), findsNothing);
  });

  testWidgets('Check again validates the edited account and reports rejection',
      (tester) async {
    nativeStatus = {..._savedKeyStatus};
    final context = GatewayRequestContext.forAccount(
            _account.profileId, _account.accountId, _account.url)!
        .encoded;
    final paths = <String>[];
    var rejectVideo = true;
    var releaseStats = Completer<void>();
    mockService((request) async {
      expect(request.headers[gatewayContextHeader], context);
      expect(request.url.origin, _account.url);
      final path = request.url.path;
      expect(request.followRedirects, isFalse);
      paths.add(path);
      if (path == urlStats) await releaseStats.future;
      if (path != urlStats && rejectVideo) {
        return http.Response('{"message":"private $_manualKey"}', 401,
            headers: {'content-type': 'application/json'});
      }
      return _probeResponse(path);
    });
    messenger.setMockMethodCallHandler(_access, (call) async {
      calls.add(call.method);
      expect((call.arguments as Map)['context'], context);
      if (call.method == 'markKeyChecked') {
        expect(call.arguments['expectedRevision'], 7);
        expect(call.arguments['expectedAuthIntent'], 9);
      }
      return nativeStatus;
    });
    await showManager(tester, television: false);
    await tester.runAsync(() => db.upsertServer(_account.copyWith(
        id: 'different-account', name: 'Selected', inUse: true)));
    final panel = find.byType(NerdVpnAccessSettings);
    final panelState = tester.state(panel);
    final locals = AppLocalizations.of(tester.element(panel))!;
    final check = find.text(locals.nerdVpnCheckAccess);
    expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
    expect(find.text(locals.nerdVpnKeyVerified), findsNothing);
    await tester.tap(check);
    await tester.pump();
    expect(tester.widget<NerdVpnAccessSettings>(panel).authenticating, isTrue);
    releaseStats.complete();
    await tester.pumpAndSettle();
    expect(tester.state(panel), same(panelState));
    final expectedPaths = [urlStats, '/api/v1/videos/$setupSampleVideoId'];
    expect(paths, expectedPaths);
    expect(calls, isNot(contains('check')));
    expect(calls, isNot(contains('markKeyChecked')));
    expect(find.textContaining('401'), findsOneWidget);
    expect(find.textContaining(_manualKey), findsNothing);
    expect(find.text(locals.nerdVpnAccessReady), findsNothing);

    rejectVideo = false;
    releaseStats = Completer<void>();
    await tester.tap(check);
    await tester.pump();
    expect(tester.widget<NerdVpnAccessSettings>(panel).authenticating, isTrue);
    releaseStats.complete();
    await tester.pumpAndSettle();
    expect(tester.state(panel), same(panelState));
    expect(paths, [...expectedPaths, ...expectedPaths]);
    expect(calls.where((method) => method == 'markKeyChecked'), hasLength(1));
    expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
    expect(find.text(locals.nerdVpnKeyVerified), findsOneWidget);
    expect(find.textContaining('401'), findsNothing);
  });

  testWidgets('a replacement check must succeed before saving the candidate',
      (tester) async {
    nativeStatus = {..._savedKeyStatus};
    var rejectVideo = true;
    var videoAccepted = false;
    var releaseStats = Completer<void>();
    mockService((request) async {
      if (request.url.path == urlStats) {
        await releaseStats.future;
      } else {
        if (rejectVideo) {
          return http.Response('{"error":"invalid_credentials"}', 401,
              headers: {'content-type': 'application/json'});
        }
        videoAccepted = true;
      }
      return _probeResponse(request.url.path);
    });
    messenger.setMockMethodCallHandler(_access, (call) async {
      calls.add(call.method);
      if (call.method == 'replaceKey') {
        expect(videoAccepted, isTrue);
        expect(call.arguments['key'], _replacementKey);
        expect(call.arguments['expectedRevision'], 7);
        expect(call.arguments['expectedAuthIntent'], 9);
        nativeStatus = {...nativeStatus, 'revision': 8, 'authIntent': 10};
      }
      return nativeStatus;
    });
    await showManager(tester, television: false);
    final panel = find.byType(NerdVpnAccessSettings);
    final locals = AppLocalizations.of(tester.element(panel))!;
    Future<void> enterReplacement() async {
      await tester.tap(find.text(locals.nerdVpnManualKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), _replacementKey);
      await tester.tap(find.text(locals.ok));
      await tester.pump();
      expect(
          tester.widget<NerdVpnAccessSettings>(panel).authenticating, isTrue);
      releaseStats.complete();
      await tester.pumpAndSettle();
    }

    await enterReplacement();
    expect(nativeStatus, _savedKeyStatus);
    expect(calls, isNot(contains('replaceKey')));
    expect(
        find.textContaining(locals.nerdVpnNewKeyCheckFailed), findsOneWidget);
    expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
    expect(find.text(locals.nerdVpnKeyVerified), findsNothing);
    expect(find.textContaining(_replacementKey), findsNothing);

    rejectVideo = false;
    releaseStats = Completer<void>();
    await enterReplacement();
    expect(calls.where((method) => method == 'replaceKey'), hasLength(1));
    expect(nativeStatus['revision'], 8);
    expect(db.getAccount(_account.accountId)?.customHeaders, isEmpty);
    expect(find.text(locals.nerdVpnKeyVerified), findsOneWidget);
    expect(find.textContaining(locals.nerdVpnNewKeyCheckFailed), findsNothing);
  });

  testWidgets('a late rejected probe is discarded after credentials change',
      (tester) async {
    nativeStatus = {..._savedKeyStatus};
    mockService((request) async {
      nativeStatus = {...nativeStatus, 'revision': 8, 'authIntent': 10};
      return http.Response('unavailable', 503);
    });
    await showManager(tester, television: false);
    final cubit = tester
        .element(find.byType(NerdVpnAccessSettings))
        .read<ServerSettingsCubit>();
    await tester.runAsync(() => expectLater(cubit.setApiKey(_replacementKey),
        throwsA(isA<InstanceConnectionProbeCancelled>())));
    expect(calls, isNot(contains('replaceKey')));
    await tester.pumpAndSettle();
  });

  for (final television in [false, true]) {
    testWidgets(
        '${television ? 'TV' : 'phone'} onion preferences show the address even when Tor Browser is installed',
        (tester) async {
      app.isTv = television;
      torBrowserAvailable = true;
      await showPanel(tester, account: _onionAccount);
      await tester.tap(find.text('Open NerdVPN preferences'));
      await tester.pumpAndSettle();
      expect(browserCalls, isEmpty);
      expect(launcher.urls, isEmpty);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('$_onionOrigin/preferences#api-access'), findsOneWidget);
      expect(find.text('Copy to clipboard'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final scheme in ['http', 'https']) {
      testWidgets(
          '${television ? 'TV' : 'phone'} $scheme onion preferences preserve the selected origin with Tor guidance',
          (tester) async {
        app.isTv = television;
        final origin = _onionOrigin.replaceFirst('http:', '$scheme:');
        await showPanel(tester, account: _onionAccount.copyWith(url: origin));
        await tester.tap(find.text('Open NerdVPN preferences'));
        await tester.pumpAndSettle();
        expect(launcher.urls, isEmpty);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('$origin/preferences#api-access'), findsOneWidget);
        expect(find.textContaining('Copy this address and open it'),
            findsOneWidget);
        expect(browserCalls, isEmpty);
        expect(
            find.textContaining('https://invidious.nerdvpn.de'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
        '${television ? 'TV' : 'phone'} onion account exposes managed API access',
        (tester) async {
      await showManager(tester, television: television, account: _onionAccount);
      expect(find.byType(NerdVpnAccessSettings), findsOneWidget);
      expect(find.text('Enter API key'), findsOneWidget);
      expect(find.text('Log in with cookie'), findsNothing);
      expect(find.text('Log in with token'), findsNothing);
      final locals = AppLocalizations.of(
          tester.element(find.byType(NerdVpnAccessSettings)))!;
      expect(find.text(locals.protectedServerSignIn), findsNothing);
      expect(find.text(locals.nerdVpnAccountSignIn), findsNothing);
      expect(find.text(locals.logout), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} regular sign-in syncs a saved key-only account',
        (tester) async {
      nativeStatus['intent'] = 1;
      final original = service;
      var historyReads = 0;
      final client = MockClient((request) async {
        expect(request.url.path, '/api/v1/auth/history');
        expect(
            request.headers['Authorization'], 'Bearer fixture-library-grant');
        historyReads++;
        return http.Response('[]', 200);
      });
      service = Service(httpClient: client);
      addTearDown(() {
        service = original;
        client.close();
      });
      await showManager(tester, television: television);
      final panel = find.byType(NerdVpnAccessSettings);
      final locals = AppLocalizations.of(tester.element(panel))!;
      final primary = find.descendant(
          of: panel, matching: find.text(locals.nerdVpnAccountSignIn));
      void expectDisconnected() {
        expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
        expect(find.text(locals.nerdVpnAccountSignInHelp), findsOneWidget);
        expect(primary, findsOneWidget);
        expect(db.getAccount(_account.accountId)?.authToken, isNull);
      }

      expectDisconnected();
      final cancel = await openSignIn(tester,
          television: television, label: locals.nerdVpnAccountSignIn);
      expect(cancel.arguments['serverUrl'], _account.url);
      expect(cancel.arguments['persistSession'], isFalse);
      expectDisconnected();
      expect(calls, isNot(contains('authorize')));
      expect(historyReads, 0);

      const grant = 'fixture-library-grant';
      final accepted = await openSignIn(tester,
          television: television,
          label: locals.nerdVpnAccountSignIn,
          grant: grant);
      expect(accepted.arguments['context'], cancel.arguments['context']);
      expect(calls.where((method) => method == 'authorize'), hasLength(1));
      expect(calls, isNot(contains('clear')));
      expect(db.getAccount(_account.accountId)?.authToken, grant);
      expect(find.descendant(of: panel, matching: find.text(locals.loggedIn)),
          findsOneWidget);
      expect(historyReads, 1);
      expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
      expect(primary, findsOneWidget);
      expect(find.text(grant), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} manual-key-only account can clear its key without deleting the account',
        (tester) async {
      const gatewaySessions = MethodChannel('videre/gateway_sessions');
      messenger.setMockMethodCallHandler(
          gatewaySessions, (_) async => {'supported': true, 'enabled': false});
      addTearDown(
          () => messenger.setMockMethodCallHandler(gatewaySessions, null));
      messenger.setMockMethodCallHandler(_access, (call) async {
        calls.add(call.method);
        if (call.method == 'clear') nativeStatus = {'state': 'missing'};
        return nativeStatus;
      });
      await showManager(tester, television: television);
      final panel = tester.element(find.byType(NerdVpnAccessSettings));
      final locals = AppLocalizations.of(panel)!;
      expect(find.text(locals.nerdVpnAccessReady), findsOneWidget);
      final logout = find.text(locals.logout);
      if (television) {
        expect(
            tester
                .widget<tv.SettingsTile>(find.ancestor(
                    of: logout, matching: find.byType(tv.SettingsTile)))
                .enabled,
            isTrue);
      } else {
        expect(
            tester
                .widget<phone.SettingsTile>(find.ancestor(
                    of: logout, matching: find.byType(phone.SettingsTile)))
                .enabled,
            isTrue);
      }
      await tester.runAsync(() => panel.read<ServerSettingsCubit>().logOut());
      await tester.pumpAndSettle();
      expect(calls.where((method) => method == 'clear'), hasLength(1));
      expect(calls, isNot(contains('setKey')));
      expect(nativeStatus['state'], 'missing');
      final saved = db.getAccount(_account.accountId);
      expect(saved, isNotNull);
      expect(saved!.authToken, isNull);
      expect(saved.sidCookie, isNull);
      expect(saved.customHeaders, isEmpty);
      expect(find.text(locals.nerdVpnAccessReady), findsNothing);
      expect(find.text(locals.nerdVpnAccessSignIn), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} unsigned generic account still disables logout',
        (tester) async {
      await showManager(tester,
          television: television,
          account: const Server(id: 'generic', url: 'https://other.example'));
      final logout = find.text('Log out');
      if (television) {
        expect(
            tester
                .widget<tv.SettingsTile>(find.ancestor(
                    of: logout, matching: find.byType(tv.SettingsTile)))
                .enabled,
            isFalse);
      } else {
        expect(
            tester
                .widget<phone.SettingsTile>(find.ancestor(
                    of: logout, matching: find.byType(phone.SettingsTile)))
                .enabled,
            isFalse);
      }
      expect(calls, isEmpty);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} generic key header validates and safely reports storage failure',
        (tester) async {
      await showManager(tester, television: television);
      final panel = tester.element(find.byType(NerdVpnAccessSettings));
      final locals = AppLocalizations.of(panel)!;
      if (television) {
        tester
            .widget<TvManageSingleServerScreen>(
                find.byType(TvManageSingleServerScreen))
            .showAddHeaderDialog(panel);
      } else {
        tester
            .widget<ManageSingleServerScreen>(
                find.byType(ManageSingleServerScreen))
            .showAddHeaderDialog(panel);
      }
      await tester.pumpAndSettle();
      final inputs = find.byType(TextField);
      Future<void> activate(String label) async {
        if (television) {
          final button = find.ancestor(
              of: find.text(label).last, matching: find.byType(TvButton));
          tester.widget<TvButton>(button).onPressed!(tester.element(button));
        } else {
          await tester.tap(find.text(label).last);
        }
      }

      Future<void> enterHeader(String key, String value) async {
        if (television) {
          final fields =
              tester.widgetList<TvTextField>(find.byType(TvTextField)).toList();
          fields[0].controller.text = key;
          fields[1].controller.text = value;
        } else {
          await tester.enterText(inputs.at(0), key);
          await tester.enterText(inputs.at(1), value);
        }
      }

      await enterHeader('X-Invidious-Token', 'invalid-key');
      await activate(locals.add);
      await tester.pumpAndSettle();
      expect(find.text(locals.nerdVpnKeyInvalid), findsOneWidget);
      expect(calls, isNot(contains('setKey')));
      expect(tester.takeException(), isNull);
      await activate(locals.ok);
      await tester.pumpAndSettle();

      nativeStatus = {..._savedKeyStatus};
      mockService((request) async => _probeResponse(request.url.path));
      messenger.setMockMethodCallHandler(_access, (call) async {
        calls.add(call.method);
        if (call.method == 'replaceKey') {
          throw PlatformException(
              code: 'SECURE_STORAGE_UNAVAILABLE', message: _manualKey);
        }
        return nativeStatus;
      });
      await enterHeader('X-Invidious-Token', _manualKey);
      await activate(locals.add);
      await tester.pumpAndSettle();
      expect(find.textContaining('temporarily unavailable'), findsOneWidget);
      expect(calls.where((method) => method == 'replaceKey'), hasLength(1));
      expect(tester.takeException(), isNull);
      await activate(locals.ok);
      await tester.pumpAndSettle();
      expect(
          find.byType(television ? TvTextField : TextField), findsNWidgets(2));
      expect(db.getAccount(_account.accountId)!.customHeaders, isEmpty);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} typed URL updates NerdVPN guidance while validity stays true',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      db = (await tester.runAsync(() => SembastSqfDb.createInMemory()))!;
      addTearDown(() => db.close());
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: television ? const TvAddServerScreen() : const AddServerScreen(),
      ));
      await tester.pumpAndSettle();
      final formContext = tester.element(find.byType(FilledButton));
      final cubit = formContext.read<AddServerCubit>();
      final locals = AppLocalizations.of(formContext)!;

      Future<void> enterUrl(String value) async {
        if (television) {
          // The TV keyboard route edits the same controller held by the form.
          cubit.urlController.text = value;
        } else {
          await tester.enterText(find.byType(TextField).first, value);
        }
        await tester.pumpAndSettle();
      }

      await enterUrl('https://other.example');
      expect(cubit.state.valid, isTrue);
      expect(find.text(locals.instanceAddressDescription), findsOneWidget);
      expect(find.text(locals.testAndAddServer), findsOneWidget);
      expect(find.text(locals.accountName), findsOneWidget);
      final validState = cubit.state;

      await enterUrl('https://invidious.nerdvpn.de');
      expect(identical(cubit.state, validState), isTrue);
      expect(find.text(locals.nerdVpnAccessSignIn), findsOneWidget);
      expect(find.text(locals.nerdVpnSignInAndAdd), findsOneWidget);
      expect(find.text(locals.instanceAddressDescription), findsNothing);
      expect(find.text(locals.accountName), findsNothing);
      expect(find.text(locals.nerdVpnKeyFallback), findsOneWidget);
      expect(find.text(locals.protectedServer), findsNothing);
      cubit.setShowAdvanced(true);
      await tester.pumpAndSettle();
      expect(find.text(locals.protectedServer), findsOneWidget);
      cubit.setShowAdvanced(false);
      await tester.pumpAndSettle();

      cubit.apiKeyController.text = _manualKey;
      await tester.pumpAndSettle();
      expect(find.text(locals.testAndAddServer), findsOneWidget);
      expect(find.text(locals.nerdVpnSignInAndAdd), findsNothing);
      expect(find.text(locals.protectedServer), findsNothing);
      expect(find.text(locals.alsoTestServerConfig), findsNothing);
      cubit.apiKeyController.clear();
      await tester.pumpAndSettle();
      expect(find.text(locals.nerdVpnSignInAndAdd), findsOneWidget);

      await enterUrl(_onionOrigin);
      expect(cubit.state.valid, isTrue);
      expect(find.text(locals.nerdVpnOnionSetup), findsOneWidget);
      expect(find.text(locals.nerdVpnAccessSignIn), findsNothing);
      expect(find.text(locals.nerdVpnSignInAndAdd), findsNothing);
      expect(find.text(locals.nerdVpnTorAddress), findsOneWidget);
      expect(find.text(locals.nerdVpnManualKey), findsOneWidget);
      expect(find.text(locals.protectedServer), findsNothing);
      expect(find.text(locals.alsoTestServerConfig), findsNothing);
      expect(find.text(locals.instanceAddressDescription), findsNothing);
      expect(find.text(locals.accountName), findsNothing);

      await cubit.addHeader('X-Invidious-Token', _manualKey);
      await tester.pumpAndSettle();
      expect(find.text(locals.testAndAddServer), findsOneWidget);
      expect(find.text(locals.nerdVpnSignInAndAdd), findsNothing);
      cubit.removeHeader('X-Invidious-Token');
      await tester.pumpAndSettle();
      expect(find.text(locals.testAndAddServer), findsOneWidget);
      expect(find.text(locals.nerdVpnSignInAndAdd), findsNothing);

      await enterUrl('https://different.example');
      expect(cubit.state.valid, isTrue);
      expect(find.text(locals.instanceAddressDescription), findsOneWidget);
      expect(find.text(locals.testAndAddServer), findsOneWidget);
      expect(find.text(locals.nerdVpnAccessSignIn), findsNothing);
      expect(find.text(locals.accountName), findsOneWidget);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} generic gateway sign-in preserves the configured base path',
        (tester) async {
      const account = Server(
          id: 'private-gateway',
          url: 'https://gateway.example:8443/services/invidious');
      await showManager(tester, television: television, account: account);
      final locals =
          AppLocalizations.of(tester.element(find.byType(Scaffold).first))!;
      expect(find.byType(NerdVpnAccessSettings), findsNothing);
      expect(find.text(locals.nerdVpnAccountSignIn), findsNothing);
      final signIn = await openSignIn(tester,
          television: television, label: locals.protectedServerSignIn);
      expect(signIn.arguments['persistSession'], isTrue);
      expect(signIn.arguments['serverUrl'], account.url);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    for (final gateway in [false, true]) {
      testWidgets(
          '${television ? 'TV' : 'phone'} NerdVPN sign-in honors saved gateway mode $gateway and masks legacy keys',
          (tester) async {
        final account = _account.copyWith(
          authToken: 'existing-account-token',
          gatewayEnabled: gateway,
          customHeaders: {'X-Invidious-Token': _manualKey},
        );
        nativeStatus['intent'] = 1;
        await showManager(tester, television: television, account: account);
        final locals = AppLocalizations.of(
            tester.element(find.byType(NerdVpnAccessSettings)))!;
        final label = gateway
            ? locals.protectedServerSignIn
            : locals.nerdVpnAccountSignIn;
        expect(
            find.text(gateway
                ? locals.nerdVpnAccountSignIn
                : locals.protectedServerSignIn),
            findsNothing);
        if (!gateway) expect(find.text(locals.cookieLogin), findsNothing);
        expect(find.text(_manualKey), findsNothing);
        expect(find.text('········'), findsOneWidget);
        final signIn =
            await openSignIn(tester, television: television, label: label);
        expect(signIn.arguments['persistSession'], gateway);
        expect(signIn.arguments['serverUrl'], account.url);
        expect(db.getAccount(account.accountId)?.authToken, account.authToken);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
