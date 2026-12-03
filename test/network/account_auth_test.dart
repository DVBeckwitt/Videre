import 'dart:async';
import 'dart:io';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/playlists/services/playlist_library_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/server_settings.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/subscription_management/states/manage_subscriptions.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../test_app_cubit.dart';

const _webAuth = MethodChannel('flutter_web_auth_2');
const _gatewaySessions = MethodChannel('videre/gateway_sessions');
const _gatewayBrowser = MethodChannel('videre/gateway_auth');
const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');
const _disabledGateway = {
  'supported': true,
  'enabled': false,
  'needsSignIn': false,
};

class _ObservedLoginService extends Service {
  _ObservedLoginService({required super.httpClient});

  final loginStarted = Completer<void>();

  @override
  Future<String?> logIn(String accountId, {String? profileId}) {
    final pending = super.logIn(accountId, profileId: profileId);
    loginStarted.complete();
    return pending;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late SembastSqfDb database;
  late Directory documents;
  late Service api;
  late MockClient client;
  final requests = <http.Request>[];
  const account = Server(url: 'https://instance.example', id: 'person-account');

  void browser(FutureOr<String?> Function(GatewayRequestContext) handler) {
    messenger.setMockMethodCallHandler(_gatewayBrowser, (call) async {
      if (call.method == 'close') return null;
      expect(call.method, 'signIn');
      final arguments = Map<String, Object?>.from(call.arguments as Map);
      expect(arguments['persistSession'], false);
      expect(arguments['serverUrl'], account.url);
      final context =
          GatewayRequestContext.tryParse(arguments['context'] as String)!;
      expect(context.origin, Uri.parse(account.url));
      return handler(context);
    });
  }

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    documents = await Directory.systemTemp.createTemp('videre-account-auth-');
    messenger.setMockMethodCallHandler(
        _pathProvider, (_) async => documents.path);
    messenger.setMockMethodCallHandler(
        _gatewaySessions, (_) async => _disabledGateway);
    messenger.setMockMethodCallHandler(_gatewayBrowser, (_) async => null);
    messenger.setMockMethodCallHandler(_webAuth, (call) async {
      fail('Videre must not launch an external authentication browser');
    });
    db = database = await SembastSqfDb.createInMemory();
    await database.upsertServer(account);
    await fileDb.useServer(await database.getCurrentlySelectedServer());
    requests.clear();
    client = MockClient((request) async {
      requests.add(request);
      expect(request.url.path, '/api/v1/auth/history');
      return http.Response('[]', 200);
    });
    service = api = Service(httpClient: client);
  });

  tearDown(() async {
    service = Service();
    client.close();
    await database.close();
    for (final channel in [
      _webAuth,
      _gatewaySessions,
      _gatewayBrowser,
      _pathProvider
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    debugDefaultTargetPlatformOverride = null;
    await documents.delete(recursive: true);
  });

  for (final login in ['token', 'cookie']) {
    test('mounted subscriptions follow $login sign-in and logout', () async {
      const local =
          OfflineSubscription(channelId: 'local', channelName: 'Local channel');
      await database.addOfflineSubscription(local);
      final accountPaths = <String>[];
      final feedClient = MockClient((request) async {
        expect(request.url.origin, account.url);
        final path = request.url.path;
        if (path == '/login') {
          return http.Response('', 302,
              headers: {'set-cookie': 'SID=fixture; HttpOnly'});
        }
        if (path == urlGetSubscriptions || path == urlGetUserFeed) {
          expect(request.headers[login == 'token' ? 'authorization' : 'cookie'],
              login == 'token' ? 'Bearer fixture' : contains('SID=fixture'));
          accountPaths.add(path);
        }
        final body = switch (path) {
          '/api/v1/auth/history' => '[]',
          urlGetSubscriptions =>
            '[{"author":"Account channel","authorId":"remote"}]',
          urlGetUserFeed =>
            '{"videos":[{"videoId":"remote-item01","title":"Account upload"}]}',
          '/api/v1/channels/local/videos' =>
            '{"videos":[{"videoId":"local-item01","title":"Local upload"}]}',
          _ => throw StateError('Unexpected request to $path'),
        };
        return http.Response(body, 200,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(feedClient.close);
      service = api = Service(httpClient: feedClient);
      browser((_) => 'fixture');

      final manager = ManageSubscriptionCubit(const ManageSubscriptionsState());
      final feed = ItemListCubit<Video>(
          ItemListState(itemList: SubscriptionVideoList()));
      addTearDown(manager.close);
      addTearDown(feed.close);
      Future<void> expectDisplayed(bool signedIn) async {
        if (manager.state.loading) {
          await manager.stream.firstWhere((value) => !value.loading);
        }
        if (feed.state.loading) {
          await feed.stream.firstWhere((value) => !value.loading);
        }
        expect(manager.state.isLoggedIn, signedIn);
        expect(manager.state.subs.map((sub) => sub.authorId),
            signedIn ? ['remote'] : isEmpty);
        expect(manager.state.offlineSubs, [local]);
        expect(feed.state.items.map((item) => item.videoId),
            unorderedEquals(['local-item01', if (signedIn) 'remote-item01']));
      }

      await expectDisplayed(false);
      expect(accountPaths, isEmpty);
      if (login == 'token') {
        await api.logIn(account.accountId);
      } else {
        await api.logInAccountWithCookie(account, 'person', 'password');
      }
      await expectDisplayed(true);
      expect(
          accountPaths, unorderedEquals([urlGetSubscriptions, urlGetUserFeed]));
      accountPaths.clear();
      await api.logOutProtected(database.getAccount(account.accountId)!);
      await expectDisplayed(false);
      expect(accountPaths, isEmpty);
    });
  }

  test(
      'old subscription requests cannot replace a new login on the same account',
      () async {
    final selected = await database.getCurrentlySelectedServer();
    await database.upsertServer(selected.copyWith(authToken: 'old-fixture'));
    final oldStarted = {
      urlGetSubscriptions: Completer<void>(),
      urlGetUserFeed: Completer<void>(),
    };
    final releaseOld = Completer<void>();
    final reads = <(String, String)>[];
    final feedClient = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/v1/auth/history') return http.Response('[]', 200);
      final identity = switch (request.headers['authorization']) {
        'Bearer old-fixture' => 'old',
        'Bearer new-fixture' => 'new',
        _ => throw StateError('Unexpected authentication for $path'),
      };
      reads.add((identity, path));
      if (identity == 'old') {
        oldStarted[path]!.complete();
        await releaseOld.future;
      }
      final body = switch (path) {
        urlGetSubscriptions => '[{"author":"Channel","authorId":"$identity"}]',
        urlGetUserFeed =>
          '{"videos":[{"videoId":"$identity","title":"Upload"}]}',
        _ => throw StateError('Unexpected request to $path'),
      };
      return http.Response(body, 200,
          headers: {'content-type': 'application/json'});
    });
    addTearDown(feedClient.close);
    service = api = Service(httpClient: feedClient);
    final manager = ManageSubscriptionCubit(const ManageSubscriptionsState());
    final feed =
        ItemListCubit<Video>(ItemListState(itemList: SubscriptionVideoList()));
    addTearDown(manager.close);
    addTearDown(feed.close);
    try {
      await Future.wait(oldStarted.values.map((started) => started.future));
      final newSubs = manager.stream.firstWhere((state) => !state.loading);
      final newFeed = feed.stream.firstWhere((state) => !state.loading);
      browser((_) => 'new-fixture');
      await api.logIn(account.accountId);
      expect((await newSubs).subs.map((sub) => sub.authorId), ['new']);
      expect((await newFeed).items.map((video) => video.videoId), ['new']);
      expect(
          reads,
          unorderedEquals([
            ('old', urlGetSubscriptions),
            ('old', urlGetUserFeed),
            ('new', urlGetSubscriptions),
            ('new', urlGetUserFeed),
          ]));
    } finally {
      releaseOld.complete();
      await pumpEventQueue();
    }
    expect(manager.state.subs.map((sub) => sub.authorId), ['new']);
    expect(feed.state.items.map((video) => video.videoId), ['new']);
    final cursor =
        await fileDb.forAccount(selected).getLastSubscriptionNotification();
    expect(cursor?.lastSeenVideoId, 'new');
  });

  test('credentials reload only the explicit subscription source', () async {
    const source = Server(
        id: 'subscriptions',
        url: 'https://subscriptions.example',
        authToken: 'existing-fixture');
    await database.upsertServer(source);
    await SubscriptionAccount.save(database, source.accountId);
    final reads = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/login') {
        return http.Response('', 302,
            headers: {'set-cookie': 'SID=new-fixture; HttpOnly'});
      }
      if (path == '/api/v1/auth/history') return http.Response('[]', 200);
      expect(path, urlGetSubscriptions);
      expect(request.url.origin, source.url);
      final identity =
          request.headers['cookie']?.contains('SID=new-fixture') == true
              ? 'new'
              : 'existing';
      reads.add(identity);
      return http.Response('[{"author":"Channel","authorId":"$identity"}]', 200,
          headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    service = api = Service(httpClient: client);
    final manager = ManageSubscriptionCubit(const ManageSubscriptionsState());
    addTearDown(manager.close);
    await manager.stream.firstWhere((state) => !state.loading);
    browser((_) => 'playback-fixture');
    await api.logIn(account.accountId);
    await api.logOutProtected(database.getAccount(account.accountId)!);
    expect(reads, ['existing']);
    expect(manager.state.subs.single.authorId, 'existing');

    await api.logOutProtected(database.getAccount(source.accountId)!);
    if (manager.state.loading) {
      await manager.stream.firstWhere((state) => !state.loading);
    }
    expect(manager.state.isLoggedIn, isFalse);
    expect(manager.state.subs, isEmpty);
    await api.logInAccountWithCookie(
        database.getAccount(source.accountId)!, 'person', 'password');
    if (manager.state.loading) {
      await manager.stream.firstWhere((state) => !state.loading);
    }
    expect(manager.state.subs.single.authorId, 'new');
    expect(reads, ['existing', 'new']);
    expect((await database.getCurrentlySelectedServer()).accountId,
        account.accountId);
  });

  test(
      'owned playlists follow the playback account when subscriptions use another',
      () async {
    const other =
        Server(id: 'other', url: 'https://other.example', authToken: 'fixture');
    await database.upsertServer(other);
    await SubscriptionAccount.save(database, other.accountId);
    final changes =
        PlaylistLibraryService.forProfile(database, database.profileId)
            .accountChanges;
    var reloads = 0;
    void record() => reloads++;
    changes.addListener(record);
    addTearDown(() => changes.removeListener(record));
    browser((_) => 'playback-fixture');
    await api.logIn(account.accountId);
    expect(reloads, 1);
    await api.logOutProtected(database.getAccount(other.accountId)!);
    expect(reloads, 1);
    await api.logOutProtected(database.getAccount(account.accountId)!);
    expect(reloads, 2);
  });

  test('logout cancels an older pending token callback', () async {
    final opened = Completer<void>();
    final response = Completer<String>();
    browser((_) {
      opened.complete();
      return response.future;
    });
    final pending = api.logIn(account.accountId);
    final cancelled = expectLater(pending, completion(isNull));
    await opened.future;

    await api.logOutProtected(database.getServer(account.accountId)!);
    response.complete('late-token');
    await cancelled;

    expect(database.getServer(account.accountId)!.authToken, isNull);
    expect((await fileDb.getCurrentlySelectedServer()).authToken, isNull);
    expect(requests, isEmpty);
  });

  test('sign-in for a removed URL-key account cannot target its replacement',
      () async {
    const removed = Server(url: 'https://legacy.example');
    final replacement = removed.copyWith(
        id: 'replacement-account', authToken: 'replacement-token');
    await database.upsertServer(removed);
    await database.upsertServer(replacement);
    await database.deleteServer(removed);
    var browserOpened = false;
    browser((_) {
      browserOpened = true;
      return 'unexpected-login';
    });

    await expectLater(
        api.logIn(removed.accountId), throwsA(isA<InvidiousServiceError>()));

    expect(browserOpened, isFalse);
    expect(database.getAccount(replacement.accountId)!.authToken,
        'replacement-token');
    expect(database.getAccount(removed.accountId), isNull);
  });

  test('the newest token login wins and preserves intervening account edits',
      () async {
    final opened = Completer<void>();
    final oldResponse = Completer<String>();
    var calls = 0;
    browser((_) async {
      if (calls++ == 0) {
        opened.complete();
        return oldResponse.future;
      }
      return 'fresh%2Fliteral';
    });
    final pending = api.logIn(account.accountId);
    final cancelled = expectLater(pending, completion(isNull));
    await opened.future;
    await database.upsertServer(database.getServer(account.accountId)!.copyWith(
        name: 'Updated name', customHeaders: {'X-Preference': 'kept'}));

    await api.logIn(account.accountId);
    oldResponse.complete('stale-token');
    await cancelled;

    final saved = database.getServer(account.accountId)!;
    expect(saved.authToken, 'fresh%2Fliteral');
    expect(saved.gatewayEnabled, isFalse);
    expect(saved.name, 'Updated name');
    expect(saved.customHeaders, {'X-Preference': 'kept'});
    expect((await fileDb.getCurrentlySelectedServer()).authToken,
        'fresh%2Fliteral');
  });

  test('late cookie login cannot replace a newer token login', () async {
    final cookieStarted = Completer<void>();
    final cookieResponse = Completer<http.Response>();
    final delayedClient = MockClient((request) async {
      if (request.url.path == '/login') {
        cookieStarted.complete();
        return cookieResponse.future;
      }
      expect(request.url.path, '/api/v1/auth/history');
      return http.Response('[]', 200);
    });
    addTearDown(delayedClient.close);
    service = api = Service(httpClient: delayedClient);
    browser((_) => 'new-token');
    final pending = api.logInAccountWithCookie(
        database.getServer(account.accountId)!, 'person', 'password');
    final rejected =
        expectLater(pending, throwsA(isA<InvidiousServiceError>()));
    await cookieStarted.future;

    await api.logIn(account.accountId);
    cookieResponse.complete(http.Response('', 302,
        headers: {'set-cookie': 'SID=late-cookie; Secure; HttpOnly'}));
    await rejected;

    final saved = database.getServer(account.accountId)!;
    expect(saved.authToken, 'new-token');
    expect(saved.sidCookie, isNull);
  });

  test('same-ID accounts in different profiles keep independent sign-ins',
      () async {
    final origin = database.forProfile(database.profileId);
    final other = await database.createProfile('Second person');
    final otherOwner = database.forProfile(other.id);
    await otherOwner.upsertServer(account.copyWith(profileId: other.id));
    final opened = Completer<String>();
    final firstResponse = Completer<String>();
    var calls = 0;
    browser((context) async {
      if (calls++ == 0) {
        opened.complete(context.key);
        return firstResponse.future;
      }
      expect(context.key, isNot(await opened.future));
      return 'second-person-token';
    });

    final firstLogin = api.logIn(account.accountId);
    await opened.future;
    await database.useProfile(other.id);
    await fileDb.useProfile(other.id);
    await fileDb.useServer(await otherOwner.getCurrentlySelectedServer());
    await api.logIn(account.accountId);
    firstResponse.complete('first-person-token');
    await firstLogin;

    expect(
        origin.getServer(account.accountId)!.authToken, 'first-person-token');
    expect(otherOwner.getServer(account.accountId)!.authToken,
        'second-person-token');
    final background = await fileDb.getCurrentlySelectedServer();
    expect(background.profileId, other.id);
    expect(background.authToken, 'second-person-token');
    // Inactive credentials are mirrored only when that person is selected.
    await database.useProfile(origin.profileId);
    await fileDb.syncWithDb();
    expect((await fileDb.getCurrentlySelectedServer()).authToken,
        'first-person-token');
  });

  test('an old unauthorized check cannot clear a login during gateway status',
      () async {
    await database.upsertServer(database
        .getServer(account.accountId)!
        .copyWith(authToken: 'old-token'));
    final statusStarted = Completer<void>();
    final statusResponse = Completer<Map<String, Object>>();
    messenger.setMockMethodCallHandler(_gatewaySessions, (call) {
      expect(call.method, 'status');
      statusStarted.complete();
      return statusResponse.future;
    });
    final validationClient = MockClient((request) async => http.Response(
        request.url.path.endsWith('/subscriptions') ? '{}' : '[]',
        request.url.path.endsWith('/subscriptions') ? 401 : 200));
    addTearDown(validationClient.close);
    service = api = Service(httpClient: validationClient);
    browser((_) => 'fresh-token');

    final validation = api.validateCurrentSession();
    await statusStarted.future;
    await api.logIn(account.accountId);
    await database.upsertServer(database
        .getServer(account.accountId)!
        .copyWith(customHeaders: {'X-After-Login': 'preserved'}));
    statusResponse.complete(_disabledGateway);
    expect(await validation, isFalse);

    final saved = database.getServer(account.accountId)!;
    expect(saved.authToken, 'fresh-token');
    expect(saved.customHeaders, {'X-After-Login': 'preserved'});
  });

  test('an old unauthorized response cannot clear a reissued identical token',
      () async {
    await database.upsertServer(database
        .getServer(account.accountId)!
        .copyWith(authToken: 'same-token'));
    final requested = Completer<void>();
    final unauthorized = Completer<http.Response>();
    final validationClient = MockClient((request) async {
      if (request.url.path.endsWith('/subscriptions')) {
        requested.complete();
        return unauthorized.future;
      }
      return http.Response('[]', 200);
    });
    addTearDown(validationClient.close);
    service = api = Service(httpClient: validationClient);
    browser((_) => 'same-token');

    final validation = api.validateCurrentSession();
    await requested.future;
    await api.logIn(account.accountId);
    unauthorized.complete(http.Response('{}', 401));
    expect(await validation, isFalse);

    expect(database.getServer(account.accountId)!.authToken, 'same-token');
    expect((await fileDb.getCurrentlySelectedServer()).authToken, 'same-token');
  });

  test('a delayed logout cannot clear a newer login from reopened settings',
      () async {
    final selected = await database.getCurrentlySelectedServer();
    final app = TestAppCubit(AppState(0, selected, HomeLayout()));
    app.intentDataStreamSubscription = const Stream.empty().listen((_) {});
    final oldSettings =
        ServerSettingsCubit(ServerSettingsState(server: selected), app);
    final reopened =
        ServerSettingsCubit(ServerSettingsState(server: selected), app);
    addTearDown(() async {
      await oldSettings.close();
      await reopened.close();
      await app.close();
    });
    final statusStarted = Completer<void>();
    final statusResponse = Completer<Map<String, Object>>();
    var statusReads = 0;
    messenger.setMockMethodCallHandler(_gatewaySessions, (call) {
      expect(call.method, 'status');
      if (statusReads++ == 0) {
        statusStarted.complete();
        return statusResponse.future;
      }
      // Closing an installing gateway browser is followed by a fresh status
      // read. The native session remains disabled after this ordinary login.
      return Future.value(_disabledGateway);
    });
    browser((_) => 'newer-login');
    final observed = _ObservedLoginService(httpClient: client);
    service = observed;

    final loggingOut = oldSettings.logOut();
    await statusStarted.future;
    final loggingIn = reopened.logInWithToken();
    // Reopened settings clear cached recommendations before starting the login.
    // Hold the old status response until the ordinary account has a new intent.
    await observed.loginStarted.future;
    statusResponse.complete(_disabledGateway);
    await loggingIn;
    await loggingOut;

    expect(statusReads, 1);
    expect(database.getServer(account.accountId)!.authToken, 'newer-login');
    expect(
        (await fileDb.getCurrentlySelectedServer()).authToken, 'newer-login');
  });

  test('a rejected protected authentication does not persist credentials',
      () async {
    browser((_) {
      throw PlatformException(code: 'GATEWAY_PROXY_UNSUPPORTED');
    });

    await expectLater(api.logIn(account.accountId), throwsException);

    expect(database.getServer(account.accountId)!.authToken, isNull);
    expect(requests, isEmpty);
  });
}
