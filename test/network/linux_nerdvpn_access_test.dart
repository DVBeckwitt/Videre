import 'package:clipious/globals.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/gateway_session_bridge.dart';
import 'package:clipious/network/nerdvpn_access.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/add_server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const server = Server(url: 'https://invidious.nerdvpn.de', id: 'one');
  final access = NerdVpnAccess.instance;
  final bridge = GatewaySessionBridge.instance;
  final key = 'nvpn_${'a' * 32}';
  final replacement = 'nvpn_${'b' * 32}';
  final secrets = <String, String>{};
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  String context(Server account) => GatewayRequestContext.forAccount(
          account.profileId, account.accountId, account.url)!
      .encoded;

  Future<GatewayResolvedSession> resolve(Server account,
          {String? target, bool readOnly = false}) =>
      bridge.resolve(
          context(account), Uri.parse(target ?? '${account.url}/videoplayback'),
          readOnly: readOnly);

  Future<NerdVpnAccessStatus> reject(GatewayResolvedSession session,
          {int status = 401, String error = 'invalid_credentials'}) =>
      access.recover(context(server),
          error: error,
          statusCode: status,
          failedKey: session.apiKey,
          revision: session.apiKeyRevision,
          failedIntent: session.apiKeyIntent);

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    secrets.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      final scope = call.arguments['key'] as String;
      switch (call.method) {
        case 'read':
          return secrets[scope];
        case 'write':
          secrets[scope] = call.arguments['value'] as String;
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('manual key follows only its profile, account and exact origin',
      () async {
    expect((await access.status(server)).state, 'missing');
    await access.setKey(server, key);
    expect((await resolve(server)).apiKey == key, isTrue);
    for (final other in [
      server.copyWith(id: 'two'),
      server.copyWith(profileId: 'other'),
      server.copyWith(url: 'http://$nerdVpnOnionHost'),
    ]) {
      final session = await resolve(other);
      expect(session.apiKey, isNull);
      expect(session.accessError, 'missing');
    }
    for (final url in [
      'https://other.invalid/videoplayback',
      '${server.url}/api/v1/auth/api_key',
      '${server.url}/api/v1/token',
    ]) {
      final session = await resolve(server, target: url);
      expect(session.apiKey, isNull);
      expect(session.accessError, isNull);
    }
    expect(secrets.keys.single, matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test('a stale verification or rejection cannot undo a replacement', () async {
    final first = await access.setKey(server, key);
    final pending = await resolve(server);
    await access.replaceKey(server, replacement, first);
    expect((await reject(pending)).ready, isTrue);
    await expectLater(
        access.markKeyChecked(server, first),
        throwsA(isA<NerdVpnAccessRequired>()
            .having((e) => e.state, 'state', 'superseded')));
    expect((await resolve(server)).apiKey == replacement, isTrue);
    final session = await resolve(server);
    expect((await reject(session, status: 503, error: 'unavailable')).ready,
        isFalse);
    expect((await resolve(server)).apiKey == replacement, isTrue);
    expect((await reject(session)).state, 'signInRequired');
    expect((await resolve(server)).apiKey, isNull);
    expect(secrets.values.single.contains(replacement), isFalse);
  });

  test('a connection restriction retains a key only for manual verification',
      () async {
    await access.setKey(server, key);
    final denied = await reject(await resolve(server),
        status: 403, error: 'access_denied');
    expect(denied.state, 'denied');
    expect((await resolve(server)).apiKey, isNull);
    expect((await resolve(server, readOnly: true)).apiKey == key, isTrue);
    expect((await access.markKeyChecked(server, denied)).ready, isTrue);
    expect((await resolve(server)).apiKey == key, isTrue);
  });

  test('encrypted restore cannot overwrite an account or undo sign-out',
      () async {
    final target = server.copyWith(profileId: 'imported');
    await access.setKey(server, key);
    final archive = await bridge.exportBackup(server);
    expect(archive.keys, ['nerdVpnKey']);
    expect(await bridge.restoreBackup(target, archive), isTrue);
    expect(await bridge.restoreBackup(target, archive), isFalse);
    final pending = access.clear(target);
    final restore = bridge.restoreBackup(target, archive);
    await pending;
    expect(await restore, isFalse);
    expect((await resolve(target)).apiKey, isNull);
    expect(await bridge.exportBackup(target), isEmpty);
    expect(
        await bridge.restoreBackup(
            server.copyWith(url: 'https://other.invalid'), archive),
        isFalse);
    expect((await resolve(server)).apiKey == key, isTrue);
  });

  test(
      'unavailable or invalid keyring fails closed without affecting other instances',
      () async {
    await access.setKey(server, key);
    secrets[secrets.keys.single] = '{malformed';
    await expectLater(
        resolve(server), throwsA(isA<GatewayTransportUnavailable>()));
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'locked', message: 'private details');
    });
    await expectLater(
        access.status(server),
        throwsA(isA<NerdVpnAccessRequired>()
            .having((e) => e.state, 'state', 'unavailable')));
    await expectLater(
        resolve(server),
        throwsA(isA<GatewayTransportUnavailable>().having((e) => e.toString(),
            'safe message', isNot(contains('private details')))));
    expect(
        (await resolve(server.copyWith(url: 'https://other.invalid'))).apiKey,
        isNull);
  });

  test('public setup requires a complete manual key before authentication',
      () async {
    final database = await SembastSqfDb.createInMemory();
    db = database;
    addTearDown(database.close);
    final cubit = AddServerCubit(const AddServerState())
      ..selectPublicInstance(server.url);
    addTearDown(cubit.close);
    expect(cubit.usesManualNerdVpnKey, isTrue);
    await expectLater(
        cubit.validateServer(), throwsA(isA<NerdVpnApiKeyException>()));
    expect(secrets, isEmpty);
  });
}
