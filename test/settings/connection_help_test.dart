import 'dart:async';

import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app;
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/views/components/backend_recovery_notice.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/services/gateway_auth.dart';
import 'package:clipious/settings/views/components/server_account_dialogs.dart';
import 'package:clipious/settings/views/screens/add_server.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:clipious/videos/views/components/watch_recording_failure.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/link.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../test_app_cubit.dart';

class _FailedWatch extends Fake implements VideoCubit {
  @override
  bool canChoosePlaybackInstance(WatchRecordingFailure failure) => false;
}

class _Launcher extends UrlLauncherPlatform {
  final calls = <({String url, LaunchOptions options})>[];
  bool succeeds = true;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    calls.add((url: url, options: options));
    return succeeds;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const torChannel = MethodChannel('videre/tor_browser');
  const playerChannel = MethodChannel('videre/instance_player');
  final browserCalls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final torCalls = <MethodCall>[];
  final platformCalls = <MethodCall>[];
  const server = Server(
      url: 'https://instance.example/invidious',
      customHeaders: {'Authorization': 'Basic private'},
      authToken: 'private-token');
  late _Launcher launcher;
  late UrlLauncherPlatform originalLauncher;

  setUp(() async {
    browserCalls.clear();
    messenger.setMockMethodCallHandler(playerChannel, (call) async {
      browserCalls.add(call);
      return true;
    });
    torCalls.clear();
    platformCalls.clear();
    messenger.setMockMethodCallHandler(torChannel, (call) async {
      torCalls.add(call);
      return true;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call);
      return null;
    });
    app.isTv = false;
    db = await SembastSqfDb.createInMemory();
    await db.useServer(server);
    originalLauncher = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = launcher = _Launcher();
  });
  tearDown(() async {
    app.isTv = false;
    service = Service();
    UrlLauncherPlatform.instance = originalLauncher;
    messenger.setMockMethodCallHandler(torChannel, null);
    messenger.setMockMethodCallHandler(playerChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    await db.close();
  });

  Future<void> pumpHelp(WidgetTester tester,
      {String? videoId, AppCubit? appCubit}) async {
    final material = MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
            onPressed: () =>
                AddServerScreen.showConnectionHelp(context, videoId: videoId),
            child: const Text('Help'));
      })),
    );
    await tester.pumpWidget(appCubit == null
        ? material
        : BlocProvider.value(value: appCubit, child: material));
    await tester.tap(find.text('Help'));
    await tester.pumpAndSettle();
  }

  Future<void> pumpWebPlayer(WidgetTester tester,
      {bool audio = false,
      Locale? locale,
      String? videoId = 'emptyclip01',
      Server account = server,
      String? policy = '{}'}) async {
    if (policy != null) {
      await NetworkProxy.instance
          .initialize(saved: policy, configureNative: false);
    }
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: RecordingConnectionActionButton(
            failure: RecordingPlaybackFailure(
                error: InvidiousServiceError('hidden server response',
                    statusCode: 502),
                instance: account,
                stage: audio
                    ? RecordingFailureStage.audio
                    : RecordingFailureStage.video,
                webPlayerVideoId: videoId)),
      ),
    ));
    await tester.pumpAndSettle();
  }

  for (final audio in [false, true]) {
    testWidgets(
        'web player sends only the approved public item once (audio=$audio)',
        (tester) async {
      await pumpWebPlayer(tester, audio: audio);
      final open = find.text('Web player');
      final uri = '${server.url}/watch?v=emptyclip01&quality=sabr&local=true'
          '${audio ? '&listen=1' : ''}';
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text(uri), findsOneWidget);
      expect(find.textContaining('IP address'), findsOneWidget);
      expect(find.textContaining('cookies'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(find.textContaining('hidden server response'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(browserCalls, isEmpty);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(browserCalls, isEmpty);
      await tester.tap(find.text('Open once'));
      await tester.pumpAndSettle();
      expect(browserCalls.single.method, 'open');
      expect(browserCalls.single.arguments,
          {'server': server.url, 'videoId': 'emptyclip01', 'audio': audio});
      expect(launcher.calls, isEmpty);
      expect(torCalls, isEmpty);
      expect(
          platformCalls.where((c) => c.method == 'Clipboard.setData'), isEmpty);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text('Open once'), findsOneWidget);
      expect(browserCalls, hasLength(1));
    });
  }

  testWidgets('web player never offers a direct handoff on a protected route',
      (tester) async {
    for (final policy in ['{"enabled":true}', 'invalid']) {
      await pumpWebPlayer(tester, policy: policy);
      expect(find.text('Web player'), findsNothing);
    }
    for (final id in [null, 'v&bad=extra', '12345678901&']) {
      await pumpWebPlayer(tester, videoId: id);
      expect(find.text('Web player'), findsNothing);
    }
    for (final url in [
      'http://invidious.example',
      'https://test.onion',
      'https://youtube.com',
      'https://instance.example/?token=data',
      'https://name@instance.example',
    ]) {
      final account = Server(url: url);
      await tester.runAsync(() => db.useServer(account));
      await pumpWebPlayer(tester, account: account);
      expect(find.text('Web player'), findsNothing, reason: url);
    }
    expect(browserCalls, isEmpty);
  });

  testWidgets('web player explains privacy in French before opening a tab',
      (tester) async {
    await pumpWebPlayer(tester, locale: const Locale('fr'));
    await tester.tap(find.text('Lecteur web'));
    await tester.pumpAndSettle();
    expect(find.textContaining('adresse IP'), findsOneWidget);
    expect(find.textContaining('cookies'), findsOneWidget);
    expect(find.text('Ouvrir une fois'), findsOneWidget);
    expect(browserCalls, isEmpty);
  });

  Future<void> removeAccount(WidgetTester tester) async {
    await tester.runAsync(() async {
      await db.useServer(const Server(url: 'https://other.example'));
      await db.deleteServerById(server);
    });
  }

  for (final change in ['account', 'connection', 'recording']) {
    testWidgets(
        'web player cancels when the $change changes during the warning',
        (tester) async {
      await pumpWebPlayer(tester);
      await tester.tap(find.text('Web player'));
      await tester.pumpAndSettle();
      switch (change) {
        case 'account':
          await removeAccount(tester);
        case 'connection':
          await NetworkProxy.instance
              .initialize(saved: '{"enabled":true}', configureNative: false);
          await NetworkProxy.instance
              .initialize(saved: '{}', configureNative: false);
        case 'recording':
          await pumpWebPlayer(tester, videoId: 'emptyclip02', policy: null);
      }
      if (find.text('Open once').evaluate().isNotEmpty) {
        await tester.tap(find.text('Open once'));
        await tester.pumpAndSettle();
      }
      expect(browserCalls, isEmpty);
    });
  }

  testWidgets('connection help stops sharing a removed account’s video link',
      (tester) async {
    await pumpHelp(tester, videoId: 'emptyclip01');
    await tester.tap(find.text('External link'));
    await tester.pumpAndSettle();
    await removeAccount(tester);
    await tester.tap(find.text('Copy to clipboard'));
    await tester.pumpAndSettle();
    expect(platformCalls.where((call) => call.method == 'Clipboard.setData'),
        isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('External link'));
    await tester.pumpAndSettle();
    expect(find.text('Copy to clipboard'), findsNothing);
  });

  Future<void> Function() expectDialogBack(WidgetTester tester) {
    var playerBacks = 0;
    bool playerBack(bool stopped, RouteInfo info) {
      playerBacks++;
      return true;
    }

    BackButtonInterceptor.add(playerBack, zIndex: 2, ifNotYetIntercepted: true);
    addTearDown(() => BackButtonInterceptor.remove(playerBack));
    return () async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.navigation.name,
          SystemChannels.navigation.codec
              .encodeMethodCall(const MethodCall('popRoute')),
          null);
      await tester.pumpAndSettle();
      expect(playerBacks, 0);
    };
  }

  testWidgets('player Back closes the copied address then connection help',
      (tester) async {
    final back = expectDialogBack(tester);
    await pumpHelp(tester);
    await tester.tap(find.text('External link'));
    await tester.pumpAndSettle();
    await back();
    expect(find.text('Test connection'), findsOneWidget);
    await back();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('web player offers a copyable link when a tab is unavailable',
      (tester) async {
    final back = expectDialogBack(tester);
    messenger.setMockMethodCallHandler(playerChannel, (call) async => false);
    await pumpWebPlayer(tester);
    await tester.tap(find.text('Web player'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open once'));
    await tester.pumpAndSettle();
    expect(find.textContaining('could not open'), findsOneWidget);
    expect(find.text('Copy to clipboard'), findsOneWidget);
    expect(launcher.calls, isEmpty);
    expect(torCalls, isEmpty);
    await back();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Choose instance opens Instances settings without a request',
      (tester) async {
    final appCubit = TestAppCubit(AppState(0, server, HomeLayout()));
    appCubit.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    addTearDown(appCubit.close);
    var requests = 0;
    service = Service(httpClient: MockClient((_) async {
      requests++;
      return http.Response('unexpected request', 500);
    }));
    await pumpHelp(tester, appCubit: appCubit);
    await tester.tap(find.text('Choose instance'));
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(InstancesScreen), findsOneWidget);
    expect(find.text('Manage saved accounts'), findsOneWidget);
    expect(requests, 0);
  });

  Future<void> pumpError(WidgetTester tester, Object error,
      {Locale? locale, bool savedAccount = false}) async {
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
            onPressed: () {
              if (savedAccount) {
                runServerAccountAction(context, () async => throw error);
              } else {
                AddServerScreen.handleError(context, error);
              }
            },
            child: const Text('Show error'));
      })),
    ));
    await tester.tap(find.text('Show error'));
    await tester.pumpAndSettle();
  }

  for (final savedAccount in [true, false]) {
    testWidgets(
        'NerdVPN shows the outage and retry time in French (saved: $savedAccount)',
        (tester) async {
      final error = NerdVpnSignInFailed(NerdVpnSignInProblem.serviceUnavailable,
          DateTime(2027, 3, 21, 18, 42, 8));
      await pumpError(tester, error,
          locale: const Locale('fr'), savedAccount: savedAccount);
      expect(find.textContaining('temporairement indisponible (HTTP 503)'),
          findsOneWidget);
      expect(find.textContaining('21 mars 2027'), findsOneWidget);
      expect(find.textContaining('18:42:08'), findsOneWidget);
      expect(find.text(error.toString()), findsNothing);
    });
  }

  for (final error in [
    const GatewaySignInFailed(
        'Enable SOCKS5/Orbot in Network proxy to use this onion server.'),
    const NerdVpnAccessRequired('proxyRequired'),
  ]) {
    testWidgets('${error.runtimeType} explains missing onion proxy only once',
        (tester) async {
      await pumpError(tester, error);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(error.toString()), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('connection error retains a distinct upstream detail',
      (tester) async {
    final error =
        InvidiousServiceError('fixture upstream rejection', statusCode: 403);
    await pumpError(tester, error);
    final locals =
        AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    expect(find.text(locals.instanceForbiddenHelp), findsOneWidget);
    expect(find.text(error.toString()), findsOneWidget);
  });

  testWidgets('pending API approval is explained without connection advice',
      (tester) async {
    await pumpError(tester, const NerdVpnAccessRequired('waiting'));
    expect(find.text('NerdVPN approval pending'), findsOneWidget);
    expect(find.textContaining('not approved API access'), findsOneWidget);
    expect(find.textContaining('Check eligibility'), findsOneWidget);
    final locals =
        AppLocalizations.of(tester.element(find.byType(AlertDialog)))!;
    expect(find.text(locals.instanceConnectionHelp), findsNothing);
    expect(find.text(locals.error), findsNothing);
  });

  testWidgets('a connection failure is not presented as pending approval',
      (tester) async {
    await pumpError(tester, http.ClientException('Connection closed'));
    expect(find.text('NerdVPN approval pending'), findsNothing);
    expect(find.textContaining('not approved API access'), findsNothing);
    expect(find.text('Error'), findsOneWidget);
  });

  testWidgets('stats success does not hide a blocked video API',
      (tester) async {
    final requests = <Uri>[];
    service = Service(httpClient: MockClient((request) async {
      requests.add(request.url);
      return request.url.path.endsWith('/stats')
          ? http.Response('{"software":{"name":"invidious"}}', 200)
          : http.Response('{"error":"private response text"}', 403);
    }));
    await pumpHelp(tester);
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(requests.map((url) => url.path), [
      '/invidious/api/v1/stats',
      '/invidious/api/v1/videos/dQw4w9WgXcQ',
    ]);
    expect(find.textContaining('The statistics check passed.'), findsOneWidget);
    expect(find.textContaining('The video metadata check failed.'),
        findsOneWidget);
    expect(find.textContaining('HTTP status 403'), findsOneWidget);
    expect(find.textContaining('denied API access'), findsOneWidget);
    expect(find.textContaining('private response text'), findsNothing);
    expect(find.textContaining('video API responded'), findsNothing);
  });

  testWidgets('statistics failure keeps its status and skips video metadata',
      (tester) async {
    final requests = <http.Request>[];
    service = Service(httpClient: MockClient((request) async {
      requests.add(request);
      return http.Response('<html>private response text</html>', 503);
    }));
    await pumpHelp(tester);
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(requests.single.url.path, '/invidious/api/v1/stats');
    expect(requests.single.headers['Cache-Control'], 'no-cache');
    expect(find.textContaining('The instance statistics check failed.'),
        findsOneWidget);
    expect(find.textContaining('HTTP status 503'), findsOneWidget);
    expect(find.textContaining('browser page instead of Invidious statistics'),
        findsOneWidget);
    expect(find.textContaining('private response text'), findsNothing);
    expect(find.textContaining('video metadata check failed'), findsNothing);
  });

  testWidgets('a timed out connection probe cancels its HTTP response body',
      (tester) async {
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () => cancelled = true);
    addTearDown(body.close);
    service = Service(httpClient: MockClient.streaming((request, _) async {
      return http.StreamedResponse(body.stream, 200, request: request);
    }));
    await pumpHelp(tester);
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    expect(cancelled, isFalse);
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
    expect(find.textContaining('The instance statistics check failed.'),
        findsOneWidget);
    expect(find.textContaining('took too long to respond'), findsOneWidget);
  });

  for (final extra in [
    '',
    ',"dashUrl":"https://stream.example/manifest"',
    ',"hlsUrl":"https://stream.example/live"',
    ',"isUpcoming":true',
    ',"liveNow":true',
  ]) {
    testWidgets('Connection help distinguishes missing streams $extra',
        (tester) async {
      final paths = <String>[];
      service = Service(httpClient: MockClient((request) async {
        paths.add(request.url.path);
        return http.Response(
            request.url.path.endsWith('/stats')
                ? '{"software":{"name":"invidious"}}'
                : '{"videoId":"sample","formatStreams":[],"adaptiveFormats":[]$extra}',
            200);
      }));
      await pumpHelp(tester, videoId: 'sample');
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(paths,
          ['/invidious/api/v1/stats', '/invidious/api/v1/videos/sample']);
      expect(find.textContaining('Invidious Companion'),
          extra.isEmpty ? findsOneWidget : findsNothing);
      expect(find.textContaining('video API responded'),
          extra.isEmpty ? findsNothing : findsOneWidget);
    });
  }

  for (final (fields, incomplete) in [
    ('"lengthSeconds":0,"isListed":true', true),
    ('"lengthSeconds":12,"isListed":true', false),
    ('"lengthSeconds":0,"isListed":true,"liveNow":true', false),
    ('"lengthSeconds":0,"isListed":true,"isUpcoming":true', false),
    (
      '"lengthSeconds":0,"isListed":true,"hlsUrl":"https://stream.example/live"',
      false
    ),
    ('"lengthSeconds":0,"isListed":false', false),
  ]) {
    testWidgets('DASH-only connection advice respects video metadata $fields',
        (tester) async {
      final paths = <String>[];
      service = Service(httpClient: MockClient((request) async {
        paths.add(request.url.path);
        return http.Response(
            request.url.path.endsWith('/stats')
                ? '{"software":{"name":"invidious"}}'
                : '{"videoId":"sample","formatStreams":[],"adaptiveFormats":[],'
                    '"dashUrl":"https://watch.example/api/manifest/dash/id/sample?key=hidden",$fields}',
            200);
      }));
      await pumpHelp(tester, videoId: 'sample');
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(paths,
          ['/invidious/api/v1/stats', '/invidious/api/v1/videos/sample']);
      expect(find.textContaining('DASH'),
          incomplete ? findsOneWidget : findsNothing);
      expect(find.textContaining('Invidious Companion'),
          incomplete ? findsOneWidget : findsNothing);
      expect(find.textContaining('without usable streams'), findsNothing);
      expect(find.textContaining('key=hidden'), findsNothing);
    });
  }

  testWidgets('Watch connection help tests the failed playback instance',
      (tester) async {
    const playback = Server(id: 'watch', url: 'https://watch.example');
    await tester.runAsync(() => db.upsertServer(playback));
    final requests = <Uri>[];
    service = Service(httpClient: MockClient((request) async {
      requests.add(request.url);
      return request.url.path.endsWith('/stats')
          ? http.Response('{"software":{"name":"invidious"}}', 200)
          : http.Response('{"videoId":"dQw4w9WgXcQ"}', 200);
    }));
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
            body: WatchRecordingFailureView(
                cubit: _FailedWatch(),
                state: VideoState.init(videoId: 'source-bound').copyWith(
                    recordingFailure: WatchRecordingFailure(
                        InvidiousServiceError('Unavailable', statusCode: 500),
                        playback))))));
    await tester.tap(find.text('Connection help'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(requests.map((url) => url.toString()), [
      'https://watch.example/api/v1/stats',
      'https://watch.example/api/v1/videos/dQw4w9WgXcQ?local=true',
    ]);
    await tester.tap(find.text('External link'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(SelectableText, playback.url), findsOneWidget);
  });

  testWidgets('test and copied address retain the failed video and instance',
      (tester) async {
    final requests = <http.Request>[];
    service = Service(httpClient: MockClient((request) async {
      requests.add(request);
      return request.url.path.endsWith('/stats')
          ? http.Response('{"software":{"name":"invidious"}}', 200)
          : http.Response('{"videoId":"failed-video"}', 200);
    }));
    await pumpHelp(tester, videoId: 'failed-video');
    expect(requests, isEmpty);
    expect(launcher.calls, isEmpty);
    await tester.runAsync(
        () => db.useServer(const Server(url: 'https://other.example')));
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(requests.last.url.toString(),
        'https://instance.example/invidious/api/v1/videos/failed-video?local=true');
    expect(requests.every((request) => request.url.host == 'instance.example'),
        isTrue);
    expect(requests.last.headers['Authorization'], 'Basic private');
    expect(find.textContaining('video API responded'), findsOneWidget);

    await tester.tap(find.text('External link'));
    await tester.pumpAndSettle();
    const address =
        'https://instance.example/invidious/watch?v=failed-video&local=true';
    expect(find.widgetWithText(SelectableText, address), findsOneWidget);
    expect(launcher.calls, isEmpty);
    await tester.tap(find.text('Copy to clipboard'));
    await tester.pumpAndSettle();
    final copied = platformCalls
        .where((call) => call.method == 'Clipboard.setData')
        .single;
    expect(copied.arguments, {'text': address});
    expect(copied.arguments.toString(), isNot(contains('private')));
    expect(torCalls, isEmpty);
  });

  testWidgets(
      'generic onion links show the complete watch URL without launching',
      (tester) async {
    await tester.runAsync(() => db.useServer(const Server(
        url: 'http://other.onion/invidious',
        customHeaders: {'Authorization': 'Basic private'},
        authToken: 'private-token')));
    await pumpHelp(tester, videoId: 'failed-video');
    expect(torCalls, isEmpty);
    await tester.tap(find.text('External link'));
    await tester.pumpAndSettle();
    expect(torCalls, isEmpty);
    expect(
        find.widgetWithText(SelectableText,
            'http://other.onion/invidious/watch?v=failed-video&local=true'),
        findsOneWidget);
    expect(launcher.calls, isEmpty);
    expect(
        platformCalls.where((call) => const {
              'Clipboard.getData',
              'Clipboard.setData'
            }.contains(call.method)),
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final failure in ['unavailable', 'rejected', 'missing']) {
    testWidgets('onion address copying does not depend on browser $failure',
        (tester) async {
      await tester.runAsync(() =>
          db.useServer(const Server(url: 'http://other.onion/invidious')));
      messenger.setMockMethodCallHandler(torChannel, (call) async {
        torCalls.add(call);
        if (failure == 'rejected') {
          throw PlatformException(code: 'UNAVAILABLE');
        }
        if (failure == 'missing') throw MissingPluginException();
        return false;
      });
      await pumpHelp(tester, videoId: 'failed-video');
      await tester.tap(find.text('External link'));
      await tester.pumpAndSettle();
      expect(torCalls, isEmpty);
      expect(launcher.calls, isEmpty);
      expect(
          find.widgetWithText(SelectableText,
              'http://other.onion/invidious/watch?v=failed-video&local=true'),
          findsOneWidget);
      final copy = find.widgetWithText(TextButton, 'Copy to clipboard');
      expect(copy, findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Open Tor Browser'), findsNothing);
      // SelectableText checks Clipboard.hasStrings for its editing toolbar;
      // showing guidance must not read or overwrite clipboard content.
      expect(
          platformCalls.where((call) => const {
                'Clipboard.getData',
                'Clipboard.setData'
              }.contains(call.method)),
          isEmpty);

      await tester.tap(copy);
      await tester.pumpAndSettle();
      expect(torCalls, isEmpty);
      expect(launcher.calls, isEmpty);
      expect(
          platformCalls
              .where((call) => call.method == 'Clipboard.setData')
              .single
              .arguments,
          {
            'text':
                'http://other.onion/invidious/watch?v=failed-video&local=true'
          });
      expect(platformCalls.where((call) => call.method == 'Clipboard.getData'),
          isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final tv in [false, true]) {
    testWidgets(
        '${tv ? 'TV' : 'phone'} shows a copyable safe address without launching',
        (tester) async {
      app.isTv = tv;
      launcher.succeeds = false;
      await pumpHelp(tester, videoId: 'failed-video');
      await tester.tap(find.text('External link'));
      await tester.pumpAndSettle();
      expect(
          find.widgetWithText(SelectableText,
              'https://instance.example/invidious/watch?v=failed-video&local=true'),
          findsOneWidget);
      expect(launcher.calls, isEmpty);
      expect(torCalls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  test('browser links preserve prefixes and reject embedded credentials', () {
    expect(AddServerScreen.instanceBrowserUrl(server)?.toString(), server.url);
    expect(
        AddServerScreen.instanceBrowserUrl(server, videoId: 'a&b')
            ?.queryParameters,
        {'v': 'a&b', 'local': 'true'});
    for (final address in [
      'https://user:secret@instance.example',
      'https://instance.example/?token=secret',
      'javascript:alert(1)'
    ]) {
      expect(AddServerScreen.instanceBrowserUrl(Server(url: address)), isNull);
    }
  });

  testWidgets('closing during a test skips further requests and UI updates',
      (tester) async {
    final response = Completer<http.Response>();
    var requests = 0;
    service = Service(httpClient: MockClient((_) {
      requests++;
      return response.future;
    }));
    await pumpHelp(tester, videoId: 'failed-video');
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    response.complete(http.Response('{"software":{"name":"invidious"}}', 200));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('removing the tested account stops its pending video probe',
      (tester) async {
    final stats = Completer<http.Response>();
    final requests = <Uri>[];
    service = Service(httpClient: MockClient((request) {
      requests.add(request.url);
      return stats.future;
    }));
    await pumpHelp(tester);
    await tester.tap(find.text('Test connection'));
    await tester.pump();
    await tester.runAsync(() async {
      await db.useServer(const Server(url: 'https://other.example'));
      await db.deleteServerById(server);
    });
    stats.complete(http.Response('{"software":{"name":"invidious"}}', 200));
    await tester.pumpAndSettle();
    expect(requests.map((url) => url.path), ['/invidious/api/v1/stats']);
    expect(find.text('Unavailable'), findsOneWidget);
  });

  test(
      'connection advice distinguishes rate limits, access and invalid responses',
      () {
    final locals = lookupAppLocalizations(const Locale('en'));
    expect(
        AddServerScreen.connectionAdvice(
            InvidiousServiceError('limited',
                statusCode: 429, retryAfter: const Duration(seconds: 30)),
            locals),
        contains('30 seconds'));
    expect(
        AddServerScreen.connectionAdvice(
            InvidiousServiceError('limited', statusCode: 429), locals),
        locals.instanceRateLimitedHelp);
    expect(
        AddServerScreen.connectionAdvice(
            InvidiousServiceError('private',
                statusCode: 401, responseWasHtml: true),
            locals),
        locals.instanceUnauthorizedHelp);
    expect(
        AddServerScreen.connectionAdvice(
            InvidiousServiceError('denied', statusCode: 403), locals),
        locals.instanceForbiddenHelp);
    expect(
        AddServerScreen.connectionAdvice(
            InvidiousServiceError('challenge',
                statusCode: 403, responseWasHtml: true),
            locals),
        locals.instanceBrowserChallengeHelp);
    expect(
        AddServerScreen.connectionAdvice(
            InvidiousServiceError('invalid JSON', statusCode: 200), locals),
        locals.instanceInvalidResponseHelp);
  });

  for (final body in ['', 'not-json', '[]']) {
    testWidgets('invalid video response "$body" offers retry', (tester) async {
      service = Service(
          httpClient: MockClient((request) async =>
              request.url.path.endsWith('/stats')
                  ? http.Response('{"software":{"name":"invidious"}}', 200)
                  : http.Response(body, 200)));
      await pumpHelp(tester, videoId: 'failed-video');
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(
          find.textContaining('empty or invalid video data'), findsOneWidget);
      for (final label in ['Choose instance', 'Test connection']) {
        expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, label))
                .onPressed,
            isNotNull);
      }
      expect(find.text('External link'), findsOneWidget);
    });
  }

  for (final status in [401, 500, 530]) {
    testWidgets('HTTP $status offers recovery without automatic retry loops',
        (tester) async {
      var requests = 0;
      service = Service(httpClient: MockClient((request) async {
        requests++;
        return request.url.path.endsWith('/stats')
            ? http.Response('{"software":{"name":"invidious"}}', 200)
            : http.Response('Instance unavailable', status);
      }));
      await pumpHelp(tester, videoId: 'failed-video');
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(requests, 2);
      for (final label in ['Choose instance', 'Test connection']) {
        expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, label))
                .onPressed,
            isNotNull);
      }
      expect(find.text('External link'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
