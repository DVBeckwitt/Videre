import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/http_overrides.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'support/legacy_music_catalog.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../network/fixtures/instance_tls.dart';

class _CatalogNetworkBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _CatalogNetworkBinding();
  final proxy = NetworkProxy.instance;
  final previousOverrides = HttpOverrides.current;
  const sessions = MethodChannel('videre/gateway_sessions');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Service previousService;

  setUp(() async {
    messenger.setMockMethodCallHandler(
        sessions,
        (call) async => call.method == 'resolve'
            ? {'enabled': false, 'needsSignIn': false}
            : false);
    previousService = service;
    db = await SembastSqfDb.createInMemory();
    await proxy.initialize(saved: '{}', configureNative: false);
    await trustFixtureOrigin(Uri.https('music-instance.example'));
    HttpOverrides.global = MyHttpOverrides();
    service = Service();
  });

  tearDown(() async {
    service.httpClient.close();
    service = previousService;
    await proxy.initialize(saved: '{}', configureNative: false);
    HttpOverrides.global = previousOverrides;
    await db.close();
    messenger.setMockMethodCallHandler(sessions, null);
  });

  test('an imported instance certificate must match the host over SOCKS',
      () async {
    final fixture = await _CatalogSocks.start('unused');
    addTearDown(fixture.close);
    final wrongHost = Uri.https('other-instance.example', '/api/v1/search');
    await trustFixtureOrigin(wrongHost);
    await proxy
        .apply(SocksProxyConfig(enabled: true, port: fixture.server.port));
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    await expectLater(
        client.getUrl(wrongHost), throwsA(isA<HandshakeException>()));
    expect(fixture.destinations, [(wrongHost.host, 443)]);
    expect(fixture.paths, isEmpty);
  });

  for (final proxyVideos in [false, true]) {
    test(
        'Invidious Music uses SOCKS and denies Google with saved proxy=$proxyVideos',
        () async {
      await db.saveSetting(
          SettingsValue(useProxySettingName, proxyVideos.toString()));
      final first = await _CatalogSocks.start('first-route-visitor');
      final second = await _CatalogSocks.start('second-route-visitor');
      addTearDown(first.close);
      addTearDown(second.close);
      await proxy
          .apply(SocksProxyConfig(enabled: true, port: first.server.port));

      const instance = Server(url: 'https://music-instance.example');
      await db.upsertServer(instance);
      final catalog = InvidiousMusicCatalogService(api: service);
      expect((await catalog.searchSongs('Get Lucky')).single.title,
          'first-route-visitor');
      await expectLater(
          catalog.getTrendingSongs(), throwsA(isA<MusicCatalogUnsupported>()));
      expect(first.destinations, [('music-instance.example', 443)]);
      expect(first.paths, ['/api/v1/search']);

      // The retired direct client exists only as a test fixture. Even an
      // explicit attempt through the app transport cannot contact Google.
      final retired = LegacyMusicCatalogFixture(httpClient: service.httpClient);
      await expectLater(retired.searchSongs('Get Lucky'),
          throwsA(isA<MusicCatalogException>()));
      expect(first.destinations, hasLength(1));

      await proxy
          .apply(SocksProxyConfig(enabled: true, port: second.server.port));
      expect((await catalog.searchSongs('Another song')).single.title,
          'second-route-visitor');
      expect(second.paths, ['/api/v1/search']);
      expect(second.destinations, [('music-instance.example', 443)]);
      expect(first.paths, hasLength(1));

      await second.close();
      await expectLater(catalog.searchSongs('Uncached song'), throwsException);
      expect(first.paths, hasLength(1));
      expect(second.paths, hasLength(1));
    });
  }

  test(
      'verified discovery search and metadata both use the selected SOCKS origin',
      () async {
    final fixture = await _CatalogSocks.start('verified music');
    addTearDown(fixture.close);
    await proxy
        .apply(SocksProxyConfig(enabled: true, port: fixture.server.port));
    await db.upsertServer(const Server(url: 'https://music-instance.example'));
    final catalog = InvidiousMusicCatalogService(api: service);
    final songs = await catalog.getDiscoverySongs();
    expect(songs.single.title, 'verified music');
    expect(songs.single.playbackVideo, isNull);
    expect(fixture.paths, ['/api/v1/search', '/api/v1/videos/4D7u5KF7SP8']);
    expect(fixture.destinations,
        [('music-instance.example', 443), ('music-instance.example', 443)]);
  });
}

class _CatalogSocks {
  final ServerSocket server;
  final SecurityContext tls;
  final String visitor;
  final destinations = <(String, int)>[];
  final paths = <String>[];
  final _sockets = <Socket>[];
  bool _closed = false;

  _CatalogSocks(this.server, this.tls, this.visitor) {
    server.listen((socket) {
      _sockets.add(socket);
      unawaited(_handle(socket));
    });
  }

  static Future<_CatalogSocks> start(String visitor) async {
    return _CatalogSocks(
        await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
        instanceTestTls(),
        visitor);
  }

  Future<void> _handle(Socket socket) async {
    var input = _SocketReader(socket);
    try {
      expect(await input.read(3), [5, 1, 0]);
      socket.add([5, 0]);
      await socket.flush();
      // SOCKS receives the Invidious hostname without local DNS resolution.
      expect(await input.read(4), [5, 1, 0, 3]);
      final host = ascii.decode(await input.read((await input.read(1)).single));
      final port = await input.read(2);
      destinations.add((host, port[0] * 256 + port[1]));
      socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]);
      await socket.flush();
      input.subscription.pause();
      socket = await SecureSocket.secureServer(socket, tls);
      _sockets.add(socket);
      input = _SocketReader(socket);
      final header = <int>[];
      while (!latin1.decode(header).endsWith('\r\n\r\n')) {
        header.addAll(await input.read(1));
      }
      final lines = latin1.decode(header).split('\r\n');
      final path = Uri.parse(lines.first.split(' ')[1]).path;
      final headers = <String, String>{};
      for (final line in lines.skip(1)) {
        final colon = line.indexOf(':');
        if (colon > 0) {
          headers[line.substring(0, colon).toLowerCase()] =
              line.substring(colon + 1).trim();
        }
      }
      await input.read(int.parse(headers['content-length'] ?? '0'));
      expect(headers['host'], 'music-instance.example');
      expect(headers.containsKey('authorization'), isFalse);
      expect(headers.containsKey('cookie'), isFalse);
      paths.add(path);
      expect(headers.containsKey('x-goog-visitor-id'), isFalse);
      expect(path, anyOf('/api/v1/search', '/api/v1/videos/4D7u5KF7SP8'));
      final video = {
        'type': 'video',
        'videoId': '4D7u5KF7SP8',
        'title': visitor,
        'author': 'Fixture artist',
        'lengthSeconds': 370,
        'videoThumbnails': [],
        // The full metadata is authoritative, even if search says otherwise.
        'genre': path == '/api/v1/search' ? 'Sports' : 'Music',
      };
      final response = jsonEncode(path == '/api/v1/search' ? [video] : video);
      final bytes = utf8.encode(response);
      socket.add(ascii.encode('HTTP/1.1 200 OK\r\n'
          'Content-Type: application/json\r\n'
          'Content-Length: ${bytes.length}\r\n'
          'Connection: close\r\n\r\n'));
      socket.add(bytes);
      await socket.flush();
    } on HandshakeException {
      // A rejected hostname ends the TLS handshake before any HTTP traffic.
    } on SocketException {
      // Closing a fixture endpoint intentionally interrupts its connections.
    } finally {
      socket.destroy();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final socket in _sockets) {
      socket.destroy();
    }
    await server.close();
  }
}

class _SocketReader {
  final _bytes = <int>[];
  late final StreamSubscription<Uint8List> subscription;
  Completer<void>? _changed;
  bool _closed = false;

  _SocketReader(Socket socket) {
    subscription = socket.listen((data) {
      _bytes.addAll(data);
      _wake();
    }, onError: (Object _) => _close(), onDone: _close);
  }

  void _wake() {
    _changed?.complete();
    _changed = null;
  }

  void _close() {
    _closed = true;
    _wake();
  }

  Future<List<int>> read(int count) async {
    while (_bytes.length < count) {
      if (_closed) throw const SocketException('Test socket closed');
      _changed = Completer<void>();
      await _changed!.future;
    }
    final result = _bytes.sublist(0, count);
    _bytes.removeRange(0, count);
    return result;
  }
}
