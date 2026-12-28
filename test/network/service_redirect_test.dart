import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/network/native_proxy_http_client.dart';
import 'package:clipious/network/origin_scoped_http_client.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/errors/cannot_add_server_error.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';

class _DirectOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<HttpServer> server(Future<void> Function(HttpRequest) handle) async {
    final result = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => result.close(force: true));
    result.listen((request) => unawaited(handle(request)));
    return result;
  }

  Uri url(HttpServer server, [String path = '/']) =>
      Uri.parse('http://127.0.0.1:${server.port}$path');

  http.Client client() {
    final result =
        Service(httpClient: IOClient(_DirectOverrides().createHttpClient(null)))
            .httpClient;
    addTearDown(result.close);
    return result;
  }

  test('general requests strip supplied headers on cross-origin redirects',
      () async {
    Map<String, List<String>>? received;
    final destination = await server((request) async {
      received = {};
      request.headers.forEach((name, values) => received![name] = values);
      request.response.write('ok');
      await request.response.close();
    });
    final origin = await server((request) async {
      expect(request.headers.value('X-Instance-Access'), 'synthetic-access');
      await request.response.redirect(url(destination));
    });

    final response = await client().get(url(origin), headers: {
      'X-Instance-Access': 'synthetic-access',
      'Authorization': 'Bearer synthetic-token',
      'Cookie': 'SID=synthetic-session',
    });

    expect(response.body, 'ok');
    expect(received, isNot(contains('x-instance-access')));
    expect(received, isNot(contains('authorization')));
    expect(received, isNot(contains('cookie')));
  });

  test('same-origin redirects retain instance headers', () async {
    final visited = <String>[];
    final origin = await server((request) async {
      visited.add(request.uri.path);
      expect(request.headers.value('X-Instance-Access'), 'synthetic-access');
      if (request.uri.path == '/') {
        await request.response.redirect(Uri.parse('/next'));
      } else {
        request.response.write('ok');
        await request.response.close();
      }
    });

    expect(
        (await client().get(url(origin),
                headers: {'X-Instance-Access': 'synthetic-access'}))
            .body,
        'ok');
    expect(visited, ['/', '/next']);
  });

  test('POST see-other redirects drop the body and cross-origin headers',
      () async {
    String? method;
    String? body;
    String? access;
    final destination = await server((request) async {
      method = request.method;
      body = await utf8.decoder.bind(request).join();
      access = request.headers.value('X-Instance-Access');
      request.response.write('ok');
      await request.response.close();
    });
    final origin = await server((request) async {
      expect(request.method, 'POST');
      expect(await utf8.decoder.bind(request).join(), 'name=value');
      await request.response
          .redirect(url(destination), status: HttpStatus.seeOther);
    });

    expect(
        (await client().post(url(origin),
                headers: {'X-Instance-Access': 'synthetic-access'},
                body: {'name': 'value'}))
            .body,
        'ok');
    expect(method, 'GET');
    expect(body, isEmpty);
    expect(access, isNull);
  });

  test('an explicit no-follow request preserves the redirect response',
      () async {
    var requests = 0;
    final inner = MockClient((request) async {
      requests++;
      return http.Response('', 302, headers: {'location': '/next'});
    });
    addTearDown(inner.close);
    final request = http.Request('GET', Uri.parse('https://instance.invalid/'))
      ..followRedirects = false;
    final response = await Service(httpClient: inner).httpClient.send(request);
    await response.stream.drain<void>();

    expect(response.statusCode, 302);
    expect(requests, 1);
  });

  test('redirect limits bound loops without forwarding credentials back',
      () async {
    final received = <http.Request>[];
    final inner = MockClient((request) async {
      received.add(request);
      return http.Response('', 302, headers: {
        'location': request.url.host == 'instance.invalid'
            ? 'https://other.invalid/'
            : 'https://instance.invalid/',
      });
    });
    addTearDown(inner.close);
    final request = http.Request('GET', Uri.parse('https://instance.invalid/'))
      ..maxRedirects = 2
      ..headers['X-Instance-Access'] = 'synthetic-access';

    await expectLater(Service(httpClient: inner).httpClient.send(request),
        throwsA(isA<http.ClientException>()));
    expect(received, hasLength(3));
    expect(received.first.headers['X-Instance-Access'], 'synthetic-access');
    for (final redirected in received.skip(1)) {
      expect(redirected.headers, isNot(contains('X-Instance-Access')));
    }
  });

  test('POST redirects that would replay a mutation remain responses',
      () async {
    for (final status in [301, 302, 307, 308]) {
      var requests = 0;
      final inner = MockClient((request) async {
        requests++;
        return http.Response('', status, headers: {'location': '/next'});
      });
      addTearDown(inner.close);

      final response = await Service(httpClient: inner)
          .httpClient
          .post(Uri.parse('https://instance.invalid/'), body: 'mutation');
      expect(response.statusCode, status);
      expect(requests, 1);
    }
  });

  test('native transport retains one redirect chain and its total timeout',
      () async {
    const channel = MethodChannel('videre/proxy');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map;
      expect(arguments['followRedirects'], isTrue);
      expect(arguments['maxRedirects'], 5);
      return {
        'statusCode': 200,
        'headers': <String, String>{},
        'body': Uint8List(0),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final transport = NativeProxyHttpClient();
    addTearDown(transport.close);

    final response = await Service(httpClient: transport)
        .httpClient
        .get(Uri.parse('https://instance.invalid/'));
    expect(response.statusCode, 200);
  });

  group('selected instance redirects', () {
    for (final destination in [
      'https://other.invalid/next',
      'http://instance.invalid/next',
      'https://instance.invalid:8443/next',
    ]) {
      test('rejects $destination before a second request', () async {
        final received = <http.Request>[];
        final inner = MockClient((request) async {
          received.add(request);
          return http.Response('', 302, headers: {'location': destination});
        });
        addTearDown(inner.close);
        final scoped = OriginScopedHttpClient(inner, sameOriginOnly: true);

        await expectLater(
            scoped.get(Uri.parse('https://instance.invalid/api/v1/stats')),
            throwsA(isA<http.ClientException>()));
        expect(received, hasLength(1));
      });
    }

    for (final (location, cooldown, canUseBackup) in [
      ('https://yt.chocolatemoo53.com', false, true),
      ('https://yt.chocolatemoo53.com/', true, false),
      ('https://yt.chocolatemoo53.com/login', false, false),
      ('https://[invalid', false, false),
    ]) {
      test('refuses $location without waiting for the redirect body', () async {
        final opened = Completer<void>();
        final body = StreamController<List<int>>(onListen: opened.complete);
        addTearDown(body.close);
        final inner = MockClient.streaming((request, _) async =>
            http.StreamedResponse(body.stream, 301, request: request, headers: {
              'location': location,
              if (cooldown) 'retry-after': '120',
            }));
        addTearDown(inner.close);
        final scoped = OriginScopedHttpClient(inner, sameOriginOnly: true);
        final failed = expectLater(
            scoped.get(Uri.parse(
                'https://eu.yt.chocolatemoo53.com/api/v1/videos/ABCDEFGHIJK')),
            throwsA(isA<InstanceRedirectRefused>()
                .having(
                    isPlaybackMetadataRetryable, 'saved backup', canUseBackup)
                .having(
                    (e) => isPlaybackRefreshRetryable(e, hasAlternate: true),
                    'same origin retry',
                    false)));
        await opened.future;
        await pumpEventQueue();
        final waitedForBody = body.hasListener;
        await body.close();
        await failed;
        expect(waitedForBody, isFalse);
      });
    }

    test('follows same-origin paths and retains instance headers', () async {
      final received = <http.Request>[];
      final inner = MockClient((request) async {
        received.add(request);
        return received.length == 1
            ? http.Response('', 302, headers: {'location': '/next'})
            : http.Response('ok', 200);
      });
      addTearDown(inner.close);
      final scoped = OriginScopedHttpClient(inner, sameOriginOnly: true);

      final response = await scoped.get(Uri.parse('https://instance.invalid/'),
          headers: {'X-Instance-Access': 'synthetic-access'});
      expect(response.body, 'ok');
      expect(received.map((request) => request.url.path), ['/', '/next']);
      expect(received.last.headers['X-Instance-Access'], 'synthetic-access');
    });

    test('service validation rejects an off-origin API response', () async {
      final received = <http.Request>[];
      final inner = MockClient((request) async {
        received.add(request);
        return http.Response('', 302,
            headers: {'location': 'https://other.invalid/api/v1/stats'});
      });
      final api = Service(httpClient: inner);
      addTearDown(api.httpClient.close);

      await expectLater(api.validateServer('http://instance.invalid', null),
          throwsA(isA<CannotAddServerError>()));
      expect(received, hasLength(1));
      expect(received.single.url.host, 'instance.invalid');
    });

    test('cookie login refuses cross-origin see-other redirects', () async {
      final received = <http.Request>[];
      final inner = MockClient((request) async {
        received.add(request);
        return http.Response('', 303,
            headers: {'location': 'https://other.invalid/login'});
      });
      final api = Service(httpClient: inner);
      addTearDown(api.httpClient.close);

      await expectLater(
          api.loginWithCookies('https://instance.invalid', 'user', 'password'),
          throwsA(isA<InvidiousServiceError>()));
      expect(received, hasLength(1));
    });

    test('cookie login retains the expected session redirect response',
        () async {
      var calls = 0;
      final inner = MockClient((request) async {
        calls++;
        return http.Response('', 302, headers: {
          'location': '/',
          'set-cookie': 'SID=synthetic-session; Path=/; HttpOnly',
        });
      });
      final api = Service(httpClient: inner);
      addTearDown(api.httpClient.close);

      expect(
          await api.loginWithCookies(
              'https://instance.invalid', 'user', 'password'),
          'SID=synthetic-session');
      expect(calls, 1);
    });

    test('explicit no-follow requests retain the redirect for admission',
        () async {
      var calls = 0;
      final inner = MockClient((request) async {
        calls++;
        return http.Response('', 302,
            headers: {'location': 'https://other.invalid/'});
      });
      addTearDown(inner.close);
      final scoped = OriginScopedHttpClient(inner, sameOriginOnly: true);
      final request =
          http.Request('GET', Uri.parse('https://instance.invalid/'))
            ..followRedirects = false;

      final response = await scoped.send(request);
      await response.stream.drain<void>();
      expect(response.statusCode, 302);
      expect(calls, 1);
    });

    test('native instance calls retain the chain and request origin admission',
        () async {
      const channel = MethodChannel('videre/proxy');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        final arguments = call.arguments as Map;
        expect(arguments['followRedirects'], isTrue);
        expect(arguments['maxRedirects'], 5);
        expect(arguments['sameOriginOnly'], isTrue);
        return {
          'statusCode': 200,
          'headers': <String, String>{},
          'body': Uint8List.fromList(
              utf8.encode('{"software":{"name":"invidious"}}')),
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final api = Service(httpClient: NativeProxyHttpClient());
      addTearDown(api.httpClient.close);

      await api.validateServer('http://instance.invalid', null);
      expect(calls, 1);
    });
  });
}
