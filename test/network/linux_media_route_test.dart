import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/linux_media_route.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/adaptive_dash_manifest.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

import '../music/support/rejecting_socks.dart';

void main() {
  late HttpServer origin;
  late HttpClient player;
  late Uri source;
  late Server account;
  final proxy = NetworkProxy.instance;
  final loopback = InternetAddress.loopbackIPv4;
  setUp(() async {
    await proxy.initialize(saved: '{}', configureNative: false);
    origin = await HttpServer.bind(loopback, 0);
    addTearDown(() => origin.close(force: true));
    source = Uri.parse('http://127.0.0.1:${origin.port}/videoplayback?a=1&b=2');
    account = Server(
        url: source.origin, customHeaders: const {'X-Access': 'fixture'});
    player = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => player.close(force: true));
  });

  Future<LinuxMediaRoute> open(
      {String? manifest, bool Function()? current}) async {
    final route = await LinuxMediaRoute.open(
        uri: source,
        headers: account.headersForUrl(source.toString()),
        inlineManifest: manifest,
        isCurrent: current);
    addTearDown(route.close);
    return route;
  }

  Future<_HttpResult> fetch(Uri uri,
      {String? range, String method = 'GET'}) async {
    final request = await player.openUrl(method, uri);
    if (range != null) request.headers.set('Range', range);
    request.headers.set('X-Player', 'not upstream');
    final response = await request.close();
    return (
      status: response.statusCode,
      headers: response.headers,
      body: await response.expand((b) => b).toList()
    );
  }

  test('local path scopes a signed source and preserves seek and HEAD requests',
      () async {
    var current = true;
    var calls = 0;
    origin.listen((request) async {
      calls++;
      expect(request.uri.query, 'a=1&b=2');
      expect(request.headers.value('X-Access'), 'fixture');
      expect(request.headers.value('X-Player'), isNull);
      expect(request.headers.value(instanceOriginHeader), isNull);
      expect(request.headers.value(gatewayContextHeader), isNull);
      final response = request.response
        ..headers.contentType = ContentType('video', 'mp4')
        ..headers.set('Set-Cookie', 'fixture')
        ..headers.set('Accept-Ranges', 'bytes');
      if (request.method == 'GET') {
        expect(request.headers.value('Range'), 'bytes=1-2');
        response
          ..statusCode = 206
          ..headers.set('Content-Range', 'bytes 1-2/7')
          ..contentLength = 2
          ..add([1, 2]);
      } else {
        response.contentLength = 7;
      }
      await response.close();
    });
    final route = await open(current: () => current);
    expect(route.uri.host, loopback.address);
    expect(route.uri.toString(), isNot(contains('a=1')));
    expect((await fetch(route.uri.replace(query: 'a=1'))).status, 404);
    expect((await fetch(route.uri.resolve('other'))).status, 404);
    expect((await fetch(route.uri, range: 'bytes=1-2,4-5')).status, 404);
    expect((await fetch(route.uri, method: 'POST')).status, 404);
    final head = await fetch(route.uri, method: 'HEAD');
    expect(head.headers.contentLength, 7);
    final read = await fetch(route.uri, range: 'bytes=1-2');
    expect(read.status, 206);
    expect(read.headers.value('Content-Range'), 'bytes 1-2/7');
    expect(read.headers.value('Set-Cookie'), isNull);
    expect(read.body, [1, 2]);
    current = false;
    expect((await fetch(route.uri)).status, 404);
    expect(calls, 2);
    await route.close();
    await expectLater(Socket.connect(route.uri.host, route.uri.port),
        throwsA(isA<SocketException>()));
  });

  test('same-origin handoff keeps the scope and other origins are refused',
      () async {
    final forbidden = await HttpServer.bind(loopback, 0);
    addTearDown(() => forbidden.close(force: true));
    var leaked = false;
    forbidden.listen((request) {
      leaked = true;
      unawaited(request.response.close());
    });
    var crossOrigin = false;
    origin.listen((request) async {
      if (request.uri.path == '/videoplayback') {
        request.response
          ..statusCode = 302
          ..headers.set(
              'Location',
              crossOrigin
                  ? 'http://127.0.0.1:${forbidden.port}/media'
                  : '/media');
      } else {
        expect(request.headers.value('X-Access'), 'fixture');
        request.response
          ..headers.contentType = ContentType('audio', 'mp4')
          ..add([1, 2]);
      }
      await request.response.close();
    });
    final route = await open();
    expect((await fetch(route.uri)).body, [1, 2]);
    crossOrigin = true;
    final refused = await fetch(route.uri);
    expect(refused.status, 502);
    expect(refused.headers.value('Location'), isNull);
    expect(route.isRetryableFailure(), isFalse);
    expect(leaked, isFalse);
  });

  for (final (status, delay, canRetry) in [
    (403, false, false),
    (429, false, false),
    (503, true, false),
    (503, false, true)
  ]) {
    test('HTTP $status with retry header $delay retains retry decision',
        () async {
      origin.listen((request) async {
        request.response.statusCode = status;
        if (delay) request.response.headers.set('Retry-After', '90');
        request.response.write('upstream error details');
        await request.response.close();
      });
      final route = await open();
      final result = await fetch(route.uri);
      expect(result.status, status);
      expect(result.body, isEmpty);
      expect(route.isRetryableFailure(), canRetry);
    });
  }

  test('only public podcast enclosures follow a publisher to another CDN',
      () async {
    final cdn = await HttpServer.bind(loopback, 0);
    addTearDown(() => cdn.close(force: true));
    var received = 0;
    cdn.listen((request) async {
      received++;
      expect(request.headers.value('Range'), 'bytes=0-');
      expect(request.headers.value('Cookie'), isNull);
      expect(request.headers.value(gatewayContextHeader), isNull);
      request.response
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add([1, 2]);
      await request.response.close();
    });
    origin.listen((request) async {
      request.response
        ..statusCode = 302
        ..headers.set('Set-Cookie', 'ignored=ignored')
        ..headers.set('Location', 'http://127.0.0.1:${cdn.port}/episode.mp3');
      await request.response.close();
    });
    await expectLater(
        LinuxMediaRoute.open(
            uri: source,
            headers: account.headersForUrl(source.toString()),
            podcast: true),
        throwsA(isA<FormatException>()));
    await expectLater(
        LinuxMediaRoute.open(
            uri: Uri.parse('https://feedburner.com/audio.mp3'),
            headers: null,
            podcast: true),
        throwsA(isA<FormatException>()));
    final ordinary = await LinuxMediaRoute.open(uri: source, headers: null);
    addTearDown(ordinary.close);
    expect((await fetch(ordinary.uri)).status, 502);
    expect(received, 0);
    final podcast =
        await LinuxMediaRoute.open(uri: source, headers: null, podcast: true);
    addTearDown(podcast.close);
    expect((await fetch(podcast.uri, range: 'bytes=0-')).body, [1, 2]);
    expect(received, 1);
  });

  test('a redirect with cooldown never dispatches a second request', () async {
    var calls = 0;
    origin.listen((request) async {
      calls++;
      if (calls == 1) {
        request.response
          ..statusCode = 302
          ..headers.set('Location', '/next')
          ..headers.set('Retry-After', '90');
      } else {
        request.response.statusCode = 503;
      }
      await request.response.close();
    });
    final route = await open();
    expect((await fetch(route.uri)).status, 502);
    expect(route.isRetryableFailure(), isFalse);
    expect(calls, 1);
  });

  test(
      'an access refusal stops further range requests and supersedes a transient failure',
      () async {
    var calls = 0;
    origin.listen((request) async {
      request.response.statusCode = ++calls == 1 ? 503 : 403;
      await request.response.close();
    });
    final route = await open();
    expect((await fetch(route.uri)).status, 503);
    expect(route.isRetryableFailure(), isTrue);
    expect((await fetch(route.uri)).status, 403);
    expect(route.isRetryableFailure(), isFalse);
    expect((await fetch(route.uri, range: 'bytes=0-')).status, 404);
    expect(calls, 2);
  });

  test('remote manifest and account endpoints cannot reach the player',
      () async {
    for (final value in [
      'https://www.youtube.com/media',
      'https://test.example/login',
      'https://test.example/playlist.m3u8',
      'https://test.example/api/manifest/dash/id/123'
    ]) {
      await expectLater(
          LinuxMediaRoute.open(uri: Uri.parse(value), headers: null),
          throwsA(isA<FormatException>()));
    }
    origin.listen((request) async {
      request.response
        ..headers.contentType = ContentType('application', 'dash+xml')
        ..write('<MPD/>');
      await request.response.close();
    });
    final route = await open();
    expect((await fetch(route.uri)).status, 502);
    expect(route.isRetryableFailure(), isFalse);
  });

  test(
      'the active SOCKS policy owns external DNS and proxy changes retire a route',
      () async {
    final socks = await ServerSocket.bind(loopback, 0);
    addTearDown(socks.close);
    final rejected = socks.first.then(rejectSocksConnect);
    await proxy.initialize(
        saved: jsonEncode(
            {'enabled': true, 'host': loopback.address, 'port': socks.port}),
        configureNative: false);
    addTearDown(() => proxy.initialize(saved: '{}', configureNative: false));
    final route = await LinuxMediaRoute.open(
        uri: Uri.parse('https://media.invalid/track'), headers: null);
    addTearDown(route.close);
    expect((await fetch(route.uri)).status, 502);
    expect(await rejected, ('media.invalid', 443));
    await proxy.changeCertificates(() async {});
    await expectLater(Socket.connect(route.uri.host, route.uri.port),
        throwsA(isA<SocketException>()));
  });

  test(
      'generated DASH exposes only leased track URLs and rejects nested resources',
      () async {
    AdaptiveFormat track(String type, String id) => AdaptiveFormat.fromJson({
          'itag': id,
          'type': type,
          'url': '$source&itag=$id',
          'index': '741-1192',
          'init': '0-740',
          'bitrate': '3457375',
          'clen': '51194259',
          'lmt': '123',
          'projectionType': 'RECTANGULAR',
          'size': '640x360'
        });
    final generated = buildAdaptiveDashManifest(
        formats: [
          track('video/mp4; codecs="avc1.42001E"', '137'),
          track('audio/mp4; codecs="mp4a.40.2"', '140')
        ],
        duration: const Duration(seconds: 6),
        resolveMediaUrl: (value) => value)!;
    for (final bad in [
      generated.replaceFirst(source.origin, 'https://other.example'),
      generated.replaceFirst('<Initialization ',
          '<Initialization sourceURL="https://other.example/" ')
    ]) {
      await expectLater(open(manifest: bad), throwsA(isA<FormatException>()));
    }
    final uris = <Uri>[];
    origin.listen((request) async {
      uris.add(request.uri);
      request.response
        ..headers.contentType = ContentType('video', 'mp4')
        ..add([1, 2]);
      await request.response.close();
    });
    final route = await open(manifest: generated);
    final result = await fetch(route.uri);
    expect(result.headers.contentType?.mimeType, 'application/dash+xml');
    final body = utf8.decode(result.body);
    expect(body, isNot(contains(source.origin)));
    expect(body, isNot(contains('itag')));
    final tracks = XmlDocument.parse(body)
        .findAllElements('BaseURL')
        .map((e) => route.uri.resolve(e.innerText))
        .toList();
    expect(tracks, hasLength(2));
    for (final track in tracks) {
      expect(track.origin, route.uri.origin);
      expect((await fetch(track)).body, [1, 2]);
    }
    expect(
        uris.map((uri) => uri.query), ['a=1&b=2&itag=137', 'a=1&b=2&itag=140']);
  });
}

typedef _HttpResult = ({int status, HttpHeaders headers, List<int> body});
