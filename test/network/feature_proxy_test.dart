import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart';
import 'package:clipious/http_overrides.dart';
import 'package:clipious/network/gateway_http_client.dart';
import 'package:clipious/network/instance_redirect_refused.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/origin_scoped_http_client.dart'
    show OriginScopedHttpClient;
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:dio/dio.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'fixtures/instance_tls.dart';

class _NetworkBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _NetworkBinding();
  final proxy = NetworkProxy.instance;
  final previousOverrides = HttpOverrides.current;
  const body = '{"software":{"name":"invidious"}}';

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await proxy.initialize(saved: '{}', configureNative: false);
    HttpOverrides.global = MyHttpOverrides();
  });

  tearDown(() async {
    await proxy.initialize(saved: '{}', configureNative: false);
    HttpOverrides.global = previousOverrides;
    await db.close();
  });

  Future<Uri> serveTls(void Function(HttpRequest) handler) async {
    final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4, 0, instanceTestTls());
    addTearDown(() => server.close(force: true));
    server.listen(handler, onError: (Object _) {});
    return Uri.parse('https://127.0.0.1:${server.port}');
  }

  test('instance TLS covers login, cached artwork and streaming downloads',
      () async {
    final uri = await serveTls((request) async {
      await request.drain<void>();
      if (request.uri.path == '/login') {
        expect(request.method, 'POST');
        request.response
          ..statusCode = HttpStatus.found
          ..cookies.add(Cookie('SID', 'fixture'));
      } else {
        request.response.write(body);
      }
      await request.response.close();
    });
    final api = Service();
    final artwork = HttpFileService();
    final dio = Dio();
    final directory = await Directory.systemTemp.createTemp('instance-tls-');
    final file = File('${directory.path}/media');
    addTearDown(api.httpClient.close);
    addTearDown(() => dio.close(force: true));
    addTearDown(() => directory.delete(recursive: true));
    await db.saveSetting(SettingsValue(skipSslVerificationSettingName, 'true'));
    Future<void> validate() => api.validateServer(uri.origin, null);
    await expectLater(validate(), throwsA(isA<CannotAddServerError>()));
    await expectLater(api.loginWithCookies(uri.origin, 'fixture', 'fixture'),
        throwsA(isA<HandshakeException>()));
    await trustFixtureOrigin(uri);
    await validate();
    expect(await api.loginWithCookies(uri.origin, 'fixture', 'fixture'),
        'SID=fixture');
    final image = await artwork.get('$uri/cover.jpg');
    expect(await image.content.transform(utf8.decoder).join(), body);
    final media = uri.resolve('/videoplayback');
    await GatewayHttpClient.withDownloadMedia(Server(url: uri.origin), media,
        (_) => false, () => dio.download(media.toString(), file.path));
    expect(await file.readAsString(), body);
    await trustFixtureOrigin(null);
    await expectLater(validate(), throwsA(isA<CannotAddServerError>()));
  });

  test('instance TLS cannot cross ports or escape on automatic redirects',
      () async {
    var outsideRequests = 0;
    final outside = await serveTls((request) {
      outsideRequests++;
      request.response.close();
    });
    final instance = await serveTls((request) async {
      if (request.uri.path == '/allowed') {
        request.response.write('ok');
      } else {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader,
              request.uri.path == '/same' ? '/allowed' : outside.toString());
      }
      await request.response.close();
    });
    await trustFixtureOrigin(instance);
    final client = HttpClient();
    final strict = HttpClient(context: SecurityContext(withTrustedRoots: true));
    addTearDown(() => client.close(force: true));
    addTearDown(() => strict.close(force: true));

    Future<String> read(HttpClient client, Uri uri) async {
      final request = await client.getUrl(uri);
      request.headers.set('X-Instance-Access', 'fixture');
      return (await request.close()).transform(utf8.decoder).join();
    }

    for (final enabled in [false, true]) {
      await proxy.initialize(
          saved: jsonEncode(
              {'enabled': enabled, 'host': '127.0.0.1', 'port': 9050}),
          configureNative: false);
      expect(await read(client, instance.resolve('/same')), 'ok');
      await expectLater(
          read(client, outside), throwsA(isA<HandshakeException>()));
      await expectLater(
          read(strict, instance), throwsA(isA<HandshakeException>()));
      final managed = HttpClient();
      addTearDown(() => managed.close(force: true));
      proxy.configureClient(managed, requireValidCertificate: true);
      await expectLater(
          read(managed, instance), throwsA(isA<HandshakeException>()));
      await expectLater(
          read(client, instance), throwsA(isA<InstanceRedirectRefused>()));
    }
    expect(outsideRequests, 0);
  });

  test(
      'an API redirect cannot replay headers after replacing certificate trust',
      () async {
    final paths = <String>[];
    final uri = await serveTls((request) async {
      paths.add(request.uri.path);
      if (request.uri.path == '/first') {
        await request.response.redirect(Uri.parse('/second'));
      } else {
        await request.response.close();
      }
    });
    await trustFixtureOrigin(uri);
    final client = OriginScopedHttpClient(http.Client(), sameOriginOnly: true,
        beforeRedirect: () async {
      await trustFixtureOrigin(null);
      await trustFixtureOrigin(uri);
    });
    addTearDown(client.close);
    await expectLater(
        client.get(uri.resolve('/first'),
            headers: {'X-Instance-Access': 'fixture'}),
        throwsA(isA<http.ClientException>()));
    expect(paths, ['/first']);
  });

  test('a protected redirect cannot replay headers after a trust change',
      () async {
    final paths = <String>[];
    final uri = await serveTls((request) async {
      paths.add(request.uri.path);
      if (request.uri.path == '/first') {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, '/second');
      }
      await request.response.close();
    });
    await trustFixtureOrigin(uri);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(uri.resolve('/first'));
    request
      ..followRedirects = false
      ..headers.set(instanceOriginHeader, uri.origin)
      ..headers.set('X-Instance-Access', 'fixture');
    final response = await request.close();
    await response.drain<void>();
    await trustFixtureOrigin(null);
    await trustFixtureOrigin(uri);
    await expectLater(response.redirect(), throwsA(isA<HttpException>()));
    expect(paths, ['/first']);
  });

  for (final feature in ['API', 'downloads', 'cached artwork']) {
    test('$feature follows SOCKS changes and fails with an unavailable proxy',
        () async {
      final first = await _FeatureSocks.start(body);
      final second = await _FeatureSocks.start(body);
      addTearDown(first.close);
      addTearDown(second.close);
      await proxy
          .apply(SocksProxyConfig(enabled: true, port: first.server.port));

      // Construct the same default clients used by the app, without injecting
      // an HTTP client or configuring their routing individually.
      const host = 'feature-without-local-dns.invalid';
      const url = 'http://$host';
      late Future<void> Function() fetch;
      late Matcher failure;
      switch (feature) {
        case 'API':
          final client = Service();
          addTearDown(client.httpClient.close);
          fetch = () => client.validateServer(url, null);
          failure = isA<CannotAddServerError>();
        case 'downloads':
          final client = Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 30)));
          final directory = await Directory.systemTemp.createTemp('proxy-');
          final file = File('${directory.path}/media');
          addTearDown(() => client.close(force: true));
          addTearDown(() => directory.delete(recursive: true));
          fetch = () async {
            await client.download('$url/media', file.path);
            expect(await file.readAsString(), body);
          };
          failure = isA<DioException>();
        case 'cached artwork':
          // HttpFileService is the default network layer of the cache used by
          // CachedNetworkImage and audio_service's notification artwork.
          final client = HttpFileService();
          fetch = () async {
            final response = await client.get('$url/cover.jpg');
            expect(response.statusCode, 200);
            expect(await response.content.transform(utf8.decoder).join(), body);
          };
          failure = isA<http.ClientException>();
      }

      await fetch();
      expect(first.destinations, [host]);
      await proxy
          .apply(SocksProxyConfig(enabled: true, port: second.server.port));
      await fetch();
      expect(first.destinations, [host]);
      expect(second.destinations, [host]);

      // Retain the same clients after their active endpoint disappears. A
      // successful response or continued use of the old endpoint is a failure.
      await second.close();
      await expectLater(fetch(), throwsA(failure));
      expect(first.destinations, [host]);
      expect(second.destinations, [host]);
    });
  }

  test(
      'setup media discovery times out through SOCKS without closing an active API request',
      () async {
    final releaseApi = Completer<void>();
    final socks =
        await _FeatureSocks.start(body, beforeReply: releaseApi.future);
    addTearDown(socks.close);
    await proxy.apply(SocksProxyConfig(enabled: true, port: socks.server.port));
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = previousPlatform);
    const channel = MethodChannel('videre/gateway_sessions');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'resolve');
      return {'enabled': false, 'needsSignIn': false};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final client = Service();
    addTearDown(client.httpClient.close);
    final api = client.validateServer('http://active-api.invalid', null);
    const origin = 'https://setup-probe.invalid';
    try {
      expect(
          await client.discoverMediaCompanionsForSetup(
              const Server(url: origin),
              const Video(videoId: 'sample', dashUrl: '$origin/manifest.mpd'),
              isCurrent: () => true),
          isEmpty);
      expect(socks.destinations,
          unorderedEquals(['active-api.invalid', 'setup-probe.invalid']));
    } finally {
      releaseApi.complete();
      await api;
    }
  });

  for (final cached in [false, true]) {
    for (final sameOrigin in [false, true]) {
      test('HTTP asset boundary cache=$cached sameOrigin=$sameOrigin',
          () async {
        var outsideRequests = 0;
        final outside = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => outside.close(force: true));
        outside.listen((request) async {
          outsideRequests++;
          request.response.write('outside');
          await request.response.close();
        });
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => origin.close(force: true));
        final server = Server(
            url: 'http://127.0.0.1:${origin.port}',
            customHeaders: const {'X-Instance-Access': 'fixture'});
        final paths = <String>[];
        origin.listen((request) async {
          paths.add(request.uri.path);
          expect(request.headers.value(instanceOriginHeader), isNull);
          expect(request.headers.value('X-Instance-Access'), 'fixture');
          if (request.uri.path == '/cover') {
            await request.response.redirect(Uri.parse(sameOrigin
                ? '/next'
                : 'http://127.0.0.1:${outside.port}/cover'));
          } else {
            request.response.write('artwork');
            await request.response.close();
          }
        });
        final url = '${server.url}/cover';
        final headers = server.headersForUrl(url)!;
        late Future<void> Function() fetch;
        if (cached) {
          final client = HttpFileService();
          fetch = () async {
            final response = await client.get(url, headers: headers);
            expect(await response.content.transform(utf8.decoder).join(),
                'artwork');
          };
        } else {
          final client = Dio();
          addTearDown(() => client.close(force: true));
          fetch = () async {
            final response = await client.get<String>(url,
                options: Options(headers: headers));
            expect(response.data, 'artwork');
          };
        }
        if (sameOrigin) {
          await fetch();
          expect(paths, ['/cover', '/next']);
        } else {
          await expectLater(
              fetch(),
              throwsA(
                  cached ? isA<http.ClientException>() : isA<DioException>()));
          expect(paths, ['/cover']);
        }
        expect(outsideRequests, 0);
      });
    }
  }
}

class _FeatureSocks {
  final ServerSocket server;
  final String body;
  final Future<void>? beforeReply;
  final destinations = <String>[];
  final _sockets = <Socket>[];
  bool _closed = false;

  _FeatureSocks(this.server, this.body, this.beforeReply) {
    server.listen((socket) {
      _sockets.add(socket);
      var phase = 0;
      var pending = <int>[];
      socket.listen((chunk) async {
        pending.addAll(chunk);
        if (phase == 0) {
          if (pending.length < 3) return;
          expect(pending.take(3), [5, 1, 0]);
          pending = pending.sublist(3);
          socket.add([5, 0]);
          phase = 1;
        }
        if (phase == 1) {
          if (pending.length < 5) return;
          // SOCKS receives the unresolved destination rather than a locally
          // resolved IP, including when a retained client changes endpoints.
          expect(pending.take(4), [5, 1, 0, 3]);
          final length = pending[4];
          if (pending.length < 7 + length) return;
          destinations.add(ascii.decode(pending.sublist(5, 5 + length)));
          pending = pending.sublist(7 + length);
          socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]);
          phase = 2;
        }
        if (phase == 2 && latin1.decode(pending).contains('\r\n\r\n')) {
          phase = 3;
          await beforeReply;
          socket.add(utf8.encode('HTTP/1.1 200 OK\r\n'
              'Content-Type: application/json\r\n'
              'Content-Length: ${utf8.encode(body).length}\r\n'
              'Connection: close\r\n\r\n$body'));
          unawaited(socket.flush().then((_) => socket.close()));
        }
      }, onError: (Object _) {});
    });
  }

  static Future<_FeatureSocks> start(String body,
          {Future<void>? beforeReply}) async =>
      _FeatureSocks(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
          body, beforeReply);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final socket in _sockets) {
      socket.destroy();
    }
    await server.close();
  }
}
