import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clipious/player/dash_manifest_resolver.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

const server = Server(
  url: 'https://inv.example',
  customHeaders: {'X-Instance-Auth': 'test-only'},
);
const videoId = 'dQw4w9WgXcQ';
const original = 'https://inv.example/companion/api/manifest/dash/id/$videoId'
    '?local=true';
const recovered = 'https://inv.example/companion/api/manifest/dash/id/$videoId'
    '?local=true&unique_res=1&check=test%2Bsignature%3D';
const mpd = '<?xml version="1.0"?><MPD xmlns="urn:mpeg:dash:schema:mpd:2011"/>';
const staticMpd = '<?xml version="1.0"?>'
    '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static"/>';

String watchPage(String src) => '''
<!doctype html><html><body>
<video id="player"><source label="dash" type='application/dash+xml'
src="$src"></video></body></html>
''';

void main() {
  test(
      'track discovery follows a local redirect and stops before another origin',
      () async {
    final instance = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final companion = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => instance.close(force: true));
    addTearDown(() => companion.close(force: true));
    var companionRequests = 0;
    companion.listen((request) async {
      companionRequests++;
      await request.response.close();
    });
    final receivedHeaders = <String?>[];
    instance.listen((request) async {
      final response = request.response;
      receivedHeaders.add(request.headers.value('x-instance-only'));
      switch (request.uri.path) {
        case '/start':
          response.statusCode = 302;
          response.headers.set('location', '/local');
        case '/external':
          response.statusCode = 302;
          response.headers
              .set('location', 'http://127.0.0.1:${companion.port}/manifest');
        default:
          response.write('manifest');
      }
      await response.close();
    });
    final origin = 'http://127.0.0.1:${instance.port}';
    final client = IOClient(_LoopbackHttpOverrides().createHttpClient(null));
    addTearDown(client.close);
    final resolver = DashManifestResolver(client);
    final selected =
        Server(url: origin, customHeaders: const {'x-instance-only': 'test'});
    expect(await resolver.loadTrackManifest('$origin/start', selected),
        'manifest');
    expect(
        await resolver.loadTrackManifest('$origin/external', selected), isNull);
    expect(receivedHeaders, ['test', 'test', 'test']);
    expect(companionRequests, 0);
  });

  for (final trackDiscovery in [false, true]) {
    test('shared manifests stop after revocation (tracks: $trackDiscovery)',
        () async {
      final started = Completer<void>();
      final response = Completer<http.Response>();
      final requests = <Uri>[];
      final manifests = <String>[];
      var sharing = true;
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request.url);
        if (requests.length == 1) {
          started.complete();
          return response.future;
        }
        return http.Response(staticMpd, 200, request: request);
      }));
      final resolving = trackDiscovery
          ? resolver.loadTrackManifest(original, server,
              isCurrent: () => sharing)
          : resolver.resolve(original, videoId, server,
              isCurrent: () => sharing, onManifest: manifests.add);
      await started.future;
      sharing = false;
      response
          .complete(http.Response('', 302, headers: {'location': recovered}));
      expect(await resolving, isNull);
      expect(requests, [Uri.parse(original)]);
      expect(manifests, isEmpty);
    });
  }

  for (final scheme in ['http', 'https']) {
    testWidgets('slow $scheme onion manifests retain adaptive playback',
        (tester) async {
      final onion = Server(url: '$scheme://instance.onion');
      final url = '${onion.url}/api/manifest/dash/id/$videoId?local=true';
      final response = Completer<http.Response>();
      late http.Request request;
      final resolver = DashManifestResolver(MockClient((value) {
        request = value;
        return response.future;
      }));
      final bodies = <String>[];
      var finished = false;
      final resolving = resolver
          .resolve(url, videoId, onion, onManifest: bodies.add)
          .whenComplete(() => finished = true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      expect(finished, isFalse,
          reason: 'Tor startup must not discard DASH after five seconds');
      response.complete(http.Response(staticMpd, 200, request: request));
      await tester.pump();
      expect(await resolving, url);
      expect(bodies, [staticMpd]);
    });
  }

  testWidgets('onion manifest requests keep a bounded transport budget',
      (tester) async {
    const onion = Server(url: 'http://instance.onion');
    final url = '${onion.url}/api/manifest/dash/id/$videoId?local=true';
    final response = Completer<http.Response>();
    final resolver = DashManifestResolver(MockClient((_) => response.future));
    var finished = false;
    final resolving = resolver
        .resolve(url, videoId, onion)
        .whenComplete(() => finished = true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 44));
    expect(finished, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(await resolving, isNull);
    response.complete(http.Response(mpd, 200));
    await tester.pump();
  });

  for (final host in ['instance.onion.example', 'onion.example']) {
    testWidgets('$host retains the normal manifest deadline', (tester) async {
      final account = Server(url: 'https://$host');
      final response = Completer<http.Response>();
      final resolver = DashManifestResolver(MockClient((_) => response.future));
      final resolving = resolver.resolve(
          '${account.url}/api/manifest/dash/id/$videoId', videoId, account);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      expect(await resolving, isNull);
      response.complete(http.Response(mpd, 200));
      await tester.pump();
    });
  }

  testWidgets('an explicit timeout also applies to onion manifests',
      (tester) async {
    const onion = Server(url: 'https://instance.onion');
    final response = Completer<http.Response>();
    final resolver = DashManifestResolver(MockClient((_) => response.future),
        timeout: const Duration(milliseconds: 10));
    final resolving = resolver.resolve(
        '${onion.url}/api/manifest/dash/id/$videoId', videoId, onion);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 11));
    expect(await resolving, isNull);
    response.complete(http.Response(mpd, 200));
    await tester.pump();
  });

  test('each eligible play receives its own static manifest on a warm route',
      () async {
    final bodies = <String>[];
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      return http.Response('$staticMpd<!--$calls-->', 200, request: request);
    }));

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(bodies, ['$staticMpd<!--1-->']);
    expect(calls, 1);

    bodies.clear();
    final second = original.replaceAll(videoId, 'next-video');
    expect(
        await resolver.resolve(second, 'next-video', server,
            onManifest: bodies.add),
        second);
    expect(calls, 2);
    expect(bodies, ['$staticMpd<!--2-->']);
  });

  test('missing-check recovery supplies only the fresh signed manifest body',
      () async {
    final bodies = <String>[];
    final requested = <Uri>[];
    var successfulManifests = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      requested.add(request.url);
      if (request.url.path == '/watch') {
        final id = request.url.queryParameters['v']!;
        return http.Response(watchPage(recovered.replaceAll(videoId, id)), 200,
            request: request);
      }
      if (!request.url.queryParameters.containsKey('check')) {
        return http.Response('No check ID.', 400, request: request);
      }
      successfulManifests++;
      return http.Response('$staticMpd<!--$successfulManifests-->', 200,
          request: request);
    }));

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        recovered);
    expect(requested, hasLength(3));
    expect(requested.first.toString(), original);
    expect(requested[1].path, '/watch');
    expect(requested.last.toString(), recovered);
    expect(bodies, ['$staticMpd<!--1-->']);

    requested.clear();
    final next = original.replaceAll(videoId, 'next-video');
    final nextSigned = recovered.replaceAll(videoId, 'next-video');
    expect(
        await resolver.resolve(next, 'next-video', server,
            onManifest: bodies.add),
        nextSigned);
    expect(requested.map((uri) => uri.path),
        ['/watch', '/companion/api/manifest/dash/id/next-video']);
    expect(requested.last.toString(), nextSigned);
    expect(bodies, ['$staticMpd<!--1-->', '$staticMpd<!--2-->']);
  });

  test('manifest reuse never crosses credentials or route-cache expiry',
      () async {
    var now = DateTime(2026);
    var calls = 0;
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      return http.Response('$staticMpd<!--$calls-->', 200, request: request);
    }), now: () => now);

    await resolver.resolve(original, videoId, server, onManifest: bodies.add);
    await resolver.resolve(
        original,
        videoId,
        server
            .copyWith(customHeaders: {'X-Instance-Auth': 'other-test-account'}),
        onManifest: bodies.add);
    expect(calls, 2);
    expect(bodies, ['$staticMpd<!--1-->', '$staticMpd<!--2-->']);

    now = now.add(const Duration(minutes: 3));
    await resolver.resolve(original, videoId, server, onManifest: bodies.add);
    expect(calls, 3);
    expect(bodies.last, '$staticMpd<!--3-->');
  });

  test('a static same-origin redirect uses the final URI for relative media',
      () async {
    const redirected = 'https://inv.example/redirected/manifest.mpd';
    const body = '<?xml version="1.0"?>'
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static">'
        '<BaseURL>segments/</BaseURL></MPD>';
    final bodies = <String>[];
    final requested = <Uri>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requested.add(request.url);
      expect(request.followRedirects, isFalse);
      expect(request.headers['X-Instance-Auth'], 'test-only');
      if (request.url.toString() == original) {
        return http.Response('', 302,
            headers: {'location': '/redirected/manifest.mpd'},
            request: request);
      }
      expect(request.url.toString(), redirected);
      return http.Response(body, 200, request: request);
    }));

    for (var attempt = 0; attempt < 2; attempt++) {
      final base = await resolver.resolve(original, videoId, server,
          onManifest: bodies.add);
      expect(base, redirected);
      expect(Uri.parse(base!).resolve('segments/').toString(),
          'https://inv.example/redirected/segments/');
    }
    expect(requested.map((uri) => uri.toString()),
        [original, redirected, original, redirected]);
    expect(bodies, [body, body]);
  });

  test('a redirected response attributed to the original URL is not reused',
      () async {
    final bodies = <String>[];
    final requested = <Uri>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requested.add(request.url);
      if (requested.length == 1) {
        return http.Response('', 302,
            headers: {'location': '/redirected/manifest.mpd'},
            request: request);
      }
      final responseRequest = requested.length == 2
          ? http.Request('GET', Uri.parse(original))
          : request;
      return http.Response(staticMpd, 200, request: responseRequest);
    }));

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(requested, hasLength(2));
    expect(requested.last.path, '/redirected/manifest.mpd');
    expect(bodies, isEmpty);

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(requested, hasLength(2));
    expect(bodies, isEmpty);

    final next = original.replaceAll(videoId, 'next-video');
    expect(
        await resolver.resolve(next, 'next-video', server,
            onManifest: bodies.add),
        next);
    expect(requested.last.toString(), next);
    expect(requested, hasLength(3));
    expect(bodies, [staticMpd]);
  });

  test('same-origin manifest redirect refusal remains terminal', () async {
    final bodies = <String>[];
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      if (calls == 1) {
        return http.Response('', 302,
            headers: {'location': '/refused.mpd'}, request: request);
      }
      expect(request.url.path, '/refused.mpd');
      return http.Response('Refused', 403, request: request);
    }));
    await expectLater(
        resolver.resolve(original, videoId, server,
            throwRetryable: true, onManifest: bodies.add),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 403)));
    expect(calls, 2);
    expect(bodies, isEmpty);
  });

  test('a redirected signed manifest keeps its validated final base', () async {
    const finalPath = '/redirected/signed.mpd?local=true';
    final requested = <Uri>[];
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requested.add(request.url);
      return switch (requested.length) {
        1 => http.Response('No check ID.', 400, request: request),
        2 => http.Response(watchPage(recovered), 200, request: request),
        3 => http.Response('', 302,
            headers: {'location': finalPath}, request: request),
        _ => http.Response(staticMpd, 200, request: request),
      };
    }));

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        'https://inv.example$finalPath');
    expect(requested, hasLength(4));
    expect(requested[2].toString(), recovered);
    expect(requested.last.toString(), 'https://inv.example$finalPath');
    expect(bodies, [staticMpd]);
  });

  test('unattributed or mismatched response bodies cannot be reused', () async {
    for (final request in [
      null,
      http.Request(
          'GET', Uri.parse(original.replaceAll(videoId, 'other-video'))),
      http.Request(
          'GET', Uri.parse(original.replaceAll('inv.example', 'elsewhere'))),
    ]) {
      final bodies = <String>[];
      final resolver = DashManifestResolver(MockClient(
          (_) async => http.Response(staticMpd, 200, request: request)));
      expect(
          await resolver.resolve(original, videoId, server,
              onManifest: bodies.add),
          original);
      expect(bodies, isEmpty);
    }
  });

  for (final body in [
    mpd,
    staticMpd.replaceFirst('type="static"', 'type="dynamic"'),
    '<html><body>Sign in to this instance</body></html>',
    '<html><body><MPD type="static"/></body></html>',
    '<!-- <MPD type="static"/> --><html><body><MPD type="static"/></body></html>',
  ]) {
    test('non-static or unrecognized response preserves native loading: $body',
        () async {
      final bodies = <String>[];
      var calls = 0;
      final resolver = DashManifestResolver(MockClient((request) async {
        calls++;
        return http.Response(body, 200, request: request);
      }));
      for (var attempt = 0; attempt < 2; attempt++) {
        expect(
            await resolver.resolve(original, videoId, server,
                onManifest: bodies.add),
            original);
      }
      expect(calls, 1);
      expect(bodies, isEmpty);
    });
  }

  test('inline size limit counts bytes and leaves oversized URLs usable',
      () async {
    final maximum = DashManifestResolver.maxInlineManifestBytes;
    final boundary = staticMpd.padRight(maximum);
    final oversized =
        '$staticMpd<!--${List.filled(maximum ~/ 2, 'é').join()}-->';
    expect(oversized.length, lessThan(maximum));
    for (final (body, reusable) in [(boundary, true), (oversized, false)]) {
      final bodies = <String>[];
      final resolver = DashManifestResolver(MockClient((request) async =>
          http.Response(body, 200,
              headers: {'content-type': 'application/dash+xml; charset=utf-8'},
              request: request)));
      expect(
          await resolver.resolve(original, videoId, server,
              onManifest: bodies.add),
          original);
      expect(bodies, reusable ? [body] : isEmpty);
    }
  });

  for (final signed in [false, true]) {
    test('oversized ${signed ? 'signed' : 'cold'} bodies cancel their stream',
        () async {
      var cancelled = false;
      final body =
          StreamController<List<int>>(onCancel: () => cancelled = true);
      body.add(Uint8List(4 * 1024 * 1024));
      body.add([0]);
      // Do not close: the read must stop at its bound, not at EOF or timeout.
      final bodies = <String>[];
      final resolver = DashManifestResolver(
          MockClient.streaming((request, _) async =>
              http.StreamedResponse(body.stream, 200, request: request)),
          timeout: const Duration(seconds: 5));
      try {
        expect(
            await resolver
                .resolve(signed ? recovered : original, videoId, server,
                    requireManifest: signed, onManifest: bodies.add)
                .timeout(const Duration(seconds: 1)),
            isNull);
        expect(cancelled, isTrue);
        expect(bodies, isEmpty);
      } finally {
        unawaited(body.close());
      }
    });
  }

  for (final status in [200, 403, 429]) {
    test('cold timeout cancels body and preserves status $status', () async {
      var cancelled = false;
      final body =
          StreamController<List<int>>(onCancel: () => cancelled = true);
      final resolver = DashManifestResolver(
          MockClient.streaming((request, _) async =>
              http.StreamedResponse(body.stream, status, request: request)),
          timeout: const Duration(milliseconds: 20));
      try {
        final resolving = resolver.resolve(original, videoId, server);
        if (status == 200) {
          expect(await resolving, isNull);
        } else {
          await expectLater(
              resolving,
              throwsA(isA<InvidiousServiceError>()
                  .having((error) => error.statusCode, 'status', status)));
        }
        expect(cancelled, isTrue);
      } finally {
        unawaited(body.close());
      }
    });
  }

  test('UTF-8 manifest text is reused exactly without a response charset',
      () async {
    const body = '<?xml version="1.0" encoding="UTF-8"?>'
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static">'
        '<ProgramInformation><Title>Björk 日本語</Title></ProgramInformation>'
        '</MPD>';
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async =>
        http.Response.bytes(utf8.encode(body), 200,
            headers: {'content-type': 'application/dash+xml'},
            request: request)));

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(bodies, [body]);
  });

  test('invalid UTF-8 or unsupported XML encodings keep native loading',
      () async {
    final invalidUtf8 = [
      ...utf8.encode(staticMpd),
      ...utf8.encode('<!--'),
      0xff,
      ...utf8.encode('-->'),
    ];
    for (final bytes in [
      invalidUtf8,
      utf8.encode(staticMpd.replaceFirst(
          '<?xml version="1.0"?>', '<?xml version="1.0" encoding="UTF-16"?>')),
      utf8.encode(staticMpd.replaceFirst('<?xml version="1.0"?>',
          '<?xml version="1.0" encoding="ISO-8859-1"?>')),
    ]) {
      final bodies = <String>[];
      final resolver = DashManifestResolver(MockClient((request) async =>
          http.Response.bytes(bytes, 200, request: request)));
      expect(
          await resolver.resolve(original, videoId, server,
              onManifest: bodies.add),
          original);
      expect(bodies, isEmpty);
    }
  });

  test('a response completed after timeout cannot deliver a manifest body',
      () async {
    final pending = Completer<http.Response>();
    final started = Completer<http.Request>();
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) {
      started.complete(request);
      return pending.future;
    }), timeout: const Duration(milliseconds: 10));
    final resolving =
        resolver.resolve(original, videoId, server, onManifest: bodies.add);
    final request = await started.future;
    expect(await resolving, isNull);
    pending.complete(http.Response(staticMpd, 200, request: request));
    await Future<void>.delayed(Duration.zero);
    expect(bodies, isEmpty);
  });

  test('already signed API URLs add no startup request', () async {
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((_) async {
      fail('Signed sources do not need missing-check recovery');
    }));
    expect(
        await resolver.resolve(recovered, videoId, server,
            onManifest: bodies.add),
        recovered);
    expect(bodies, isEmpty);
  });

  test('healthy routes skip repeated probes, expire, and respect credentials',
      () async {
    var now = DateTime(2026);
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((_) async {
      calls++;
      return http.Response(mpd, 200);
    }), now: () => now);
    await resolver.resolve(original, videoId, server);
    final second = original.replaceAll(videoId, 'next-video');
    expect(await resolver.resolve(second, 'next-video', server), second);
    expect(calls, 1);
    await resolver.resolve(
        second, 'next-video', server.copyWith(customHeaders: {}));
    expect(calls, 2);
    await resolver.resolve(
        second.replaceAll('local=true', 'local=false'), 'next-video', server);
    expect(calls, 3);
    resolver.invalidate(second, server);
    await resolver.resolve(second, 'next-video', server);
    expect(calls, 4);
    now = now.add(const Duration(minutes: 3));
    await resolver.resolve(second, 'next-video', server);
    expect(calls, 5);
  });

  test('a warmed unsigned route can begin requiring signed manifests',
      () async {
    final urls = <String>[];
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      urls.add(request.url.toString());
      return switch (urls.length) {
        1 => http.Response(staticMpd, 200, request: request),
        2 => http.Response('No check ID.', 400, request: request),
        3 => http.Response(watchPage(recovered), 200, request: request),
        _ => http.Response('$staticMpd<!--signed-->', 200, request: request),
      };
    }));

    expect(await resolver.resolve(original, videoId, server), original);
    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        recovered);
    expect(urls, hasLength(4));
    expect(urls.take(2), [original, original]);
    expect(Uri.parse(urls[2]).path, '/watch');
    expect(urls.last, recovered);
    expect(bodies, ['$staticMpd<!--signed-->']);
  });

  test('a warm optional manifest fetch failure keeps native URL loading',
      () async {
    var calls = 0;
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      if (calls == 1) return http.Response(staticMpd, 200, request: request);
      throw http.ClientException('Transient manifest failure');
    }));
    await resolver.resolve(original, videoId, server);
    expect(
        await resolver.resolve(original, videoId, server,
            throwRetryable: true, onManifest: bodies.add),
        original);
    expect(calls, 2);
    expect(bodies, isEmpty);
  });

  test('a slow warm manifest uses native loading and drops a late redirect',
      () async {
    final pending = Completer<http.Response>();
    final requested = <Uri>[];
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requested.add(request.url);
      if (requested.length == 1) {
        return http.Response(staticMpd, 200, request: request);
      }
      return pending.future;
    }), timeout: const Duration(milliseconds: 20));

    await resolver.resolve(original, videoId, server);
    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    pending.complete(
        http.Response('', 302, headers: {'location': '/late-manifest.mpd'}));
    await Future<void>.delayed(Duration.zero);

    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(requested, [Uri.parse(original), Uri.parse(original)]);
    expect(bodies, isEmpty);
  });

  test('a warm refusal survives a stalled response body and cancellation',
      () async {
    final cancellation = Completer<void>();
    var cancelled = false;
    final body = StreamController<List<int>>(onCancel: () {
      cancelled = true;
      return cancellation.future;
    });
    var calls = 0;
    final resolver =
        DashManifestResolver(MockClient.streaming((request, _) async {
      if (++calls == 1) {
        return http.StreamedResponse(Stream.value(utf8.encode(staticMpd)), 200,
            request: request);
      }
      return http.StreamedResponse(body.stream, 429,
          request: request, headers: {'retry-after': '60'});
    }), timeout: const Duration(milliseconds: 20));

    try {
      await resolver.resolve(original, videoId, server);
      await expectLater(
          resolver
              .resolve(original, videoId, server, onManifest: (_) {})
              .timeout(const Duration(seconds: 1)),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', 429)
              .having((error) => error.retryAfter, 'retry delay',
                  const Duration(seconds: 60))));
      expect(calls, 2);
      expect(cancelled, isTrue);
    } finally {
      cancellation.complete();
      await body.close();
    }
  });

  for (final timeoutFirst in [false, true]) {
    testWidgets('signature evidence wins over a warm timeout ($timeoutFirst)',
        (tester) async {
      const nextId = 'next-video';
      final next = original.replaceAll(videoId, nextId);
      final signedNext = recovered.replaceAll(videoId, nextId);
      final pending = Completer<http.Response>();
      final signature = Completer<http.Response>();
      final requested = <String>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        final url = request.url.toString();
        requested.add(url);
        if (url == original && requested.length == 2) return pending.future;
        if (url == next) return signature.future;
        if (request.url.path == '/watch') {
          final signed = request.url.queryParameters['v'] == nextId
              ? signedNext
              : recovered;
          return http.Response(watchPage(signed), 200);
        }
        return http.Response(staticMpd, 200, request: request);
      }), timeout: const Duration(milliseconds: 20));

      await resolver.resolve(original, videoId, server);
      final slow =
          resolver.resolve(original, videoId, server, onManifest: (_) {});
      await tester.pump(const Duration(milliseconds: 10));
      final signed = resolver.resolve(next, nextId, server, onManifest: (_) {});
      if (timeoutFirst) await tester.pump(const Duration(milliseconds: 10));
      signature.complete(http.Response('No check ID.', 400));
      expect(await signed, signedNext);
      if (!timeoutFirst) await tester.pump(const Duration(milliseconds: 10));
      expect(await slow, original);
      pending.complete(http.Response(staticMpd, 200));

      expect(
          await resolver.resolve(original, videoId, server, onManifest: (_) {}),
          recovered);
      expect(requested.where((url) => url == original), hasLength(2));
    });
  }

  for (final (status, retryAfter) in [(401, null), (429, null), (503, '10')]) {
    test('warm manifest refusal $status cannot reach native fallback',
        () async {
      var calls = 0;
      final bodies = <String>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        calls++;
        if (calls == 1) return http.Response(staticMpd, 200, request: request);
        return http.Response('Refused', status,
            request: request,
            headers: {if (retryAfter != null) 'retry-after': retryAfter});
      }));
      await resolver.resolve(original, videoId, server);
      await expectLater(
          resolver.resolve(original, videoId, server,
              throwRetryable: true, onManifest: bodies.add),
          throwsA(isA<InvidiousServiceError>()
              .having((error) => error.statusCode, 'status', status)
              .having(isBackendRetryable, 'backend retry', isFalse)));
      expect(calls, 2);
      expect(bodies, isEmpty);
    });
  }

  test('known affected routes get fresh signatures without repeating the 400',
      () async {
    final paths = <String>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      paths.add(request.url.path);
      if (request.url.path == '/watch') {
        final id = request.url.queryParameters['v']!;
        return http.Response(watchPage(recovered.replaceAll(videoId, id)), 200);
      }
      return request.url.queryParameters.containsKey('check')
          ? http.Response(mpd, 200)
          : http.Response('No check ID.', 400);
    }));
    expect(await resolver.resolve(original, videoId, server), recovered);
    paths.clear();
    expect(
        await resolver.resolve(
            original.replaceAll(videoId, 'next-video'), 'next-video', server),
        recovered.replaceAll(videoId, 'next-video'));
    expect(paths, ['/watch', '/companion/api/manifest/dash/id/next-video']);
  });

  test('a signed route hint does not suppress the next public player URL',
      () async {
    final next = original.replaceAll(videoId, 'next-video');
    final calls = <Uri>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      final uri = request.url;
      calls.add(uri);
      if (uri.path == '/watch') {
        final first = uri.queryParameters['v'] == videoId;
        return http.Response(watchPage(first ? recovered : next), 200);
      }
      if (uri.toString() == original) return http.Response('No check ID.', 400);
      return http.Response(staticMpd, 200, request: request);
    }));
    expect(await resolver.resolve(original, videoId, server), recovered);
    calls.clear();
    final bodies = <String>[];
    expect(
        await resolver.resolve(next, 'next-video', server,
            onManifest: bodies.add),
        next);
    expect(calls.map((u) => u.path), ['/watch', Uri.parse(next).path]);
    expect(bodies, [staticMpd]);
    calls.clear();
    expect(await resolver.resolve(next, 'next-video', server), next);
    expect(calls, isEmpty);
  });

  test('a video-specific server failure does not blacklist other videos',
      () async {
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((_) async {
      calls++;
      return calls == 1
          ? http.Response('Unavailable', 500)
          : http.Response(mpd, 200);
    }));
    expect(await resolver.resolve(original, videoId, server), isNull);
    final second = original.replaceAll(videoId, 'next-video');
    expect(await resolver.resolve(second, 'next-video', server), second);
    expect(calls, 2);
  });

  for (final (status, type, eligible) in [
    (408, 'application/json', true),
    (500, 'application/json', true),
    (500, 'text/html', false),
  ]) {
    test('DASH reports HTTP $status $type for configured backups only',
        () async {
      final client = MockClient((request) async => http.Response(
          'Unavailable', status,
          request: request, headers: {'content-type': type}));
      addTearDown(client.close);
      final failures = <InvidiousServiceError>[];
      final resolver = DashManifestResolver(client);
      expect(
          await resolver.resolve(original, videoId, server,
              throwRetryable: true, onRecoverableHttpFailure: failures.add),
          isNull);
      expect(failures.map((failure) => failure.statusCode),
          [if (eligible) status]);
    });
  }

  test('fixed instance uses the normal API URL without fetching a page',
      () async {
    final requests = <http.Request>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requests.add(request);
      return http.Response(mpd, 200);
    }));
    expect(await resolver.resolve(original, videoId, server), original);
    expect(requests.map((r) => r.url.toString()), [original]);
    expect(requests.single.headers['X-Instance-Auth'], 'test-only');
    expect(requests.single.followRedirects, isFalse);
  });

  for (final src in [
    recovered,
    recovered.replaceAll('&', '&amp;'),
    recovered.replaceFirst('https://inv.example', ''),
    recovered.replaceFirst('https:', '').replaceAll('&', '&#38;'),
  ]) {
    test('recovers the player source, decoding HTML: $src', () async {
      final requests = <http.Request>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request);
        switch (requests.length) {
          case 1:
            return http.Response('No check ID.\n', 400);
          case 2:
            expect(request.url.path, '/watch');
            expect(request.url.queryParameters,
                {'v': videoId, 'quality': 'dash', 'local': 'true'});
            return http.Response(watchPage(src), 200);
          default:
            expect(request.url.toString(), recovered);
            return http.Response(mpd, 200);
        }
      }));
      expect(await resolver.resolve(original, videoId, server), recovered);
      expect(requests, hasLength(3));
      expect(requests.every((r) => !r.followRedirects), isTrue);
      expect(requests.every((r) => r.headers['X-Instance-Auth'] == 'test-only'),
          isTrue);
    });
  }

  for (final failure in [
    (400, 'Invalid check ID.'),
    (500, 'No check ID.'),
  ]) {
    test('does not scrape for unrelated error $failure', () async {
      var calls = 0;
      final resolver = DashManifestResolver(MockClient((request) async {
        calls++;
        return http.Response(failure.$2, failure.$1);
      }));
      expect(await resolver.resolve(original, videoId, server), isNull);
      expect(calls, 1);
    });
  }

  for (final (status, challenge) in [
    (401, null),
    (403, null),
    (407, null),
    (429, null),
    (451, null),
    (400, 'WWW-Authenticate'),
    (503, 'Proxy-Authenticate'),
  ]) {
    for (final failedStep in [1, 2, 3]) {
      test('DASH HTTP $status stops fallback at request $failedStep', () async {
        var calls = 0;
        final bodies = <String>[];
        final resolver = DashManifestResolver(MockClient((_) async {
          calls++;
          if (calls == failedStep) {
            return http.Response(
                status == 400 ? 'No check ID.' : 'Refused', status,
                headers: {if (challenge != null) challenge: 'Basic'});
          }
          return calls == 1
              ? http.Response('No check ID.', 400)
              : http.Response(watchPage(recovered), 200);
        }));
        await expectLater(
            resolver.resolve(original, videoId, server,
                throwRetryable: true, onManifest: bodies.add),
            throwsA(isA<InvidiousServiceError>()
                .having((error) => error.statusCode, 'status', status)));
        expect(calls, failedStep);
        expect(bodies, isEmpty);
      });
    }
  }

  test('authentication headers leave successful manifest responses intact',
      () async {
    final resolver = DashManifestResolver(MockClient((request) async =>
        http.Response(staticMpd, 200,
            request: request, headers: {'WWW-Authenticate': 'Basic'})));
    final bodies = <String>[];
    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(bodies, [staticMpd]);
  });

  for (final retryAfter in ['10', 'invalid', 'Tue, 10 Nov 2026 12:00:10 GMT']) {
    test('DASH cooldown $retryAfter cannot become backend fallback', () async {
      var calls = 0;
      final bodies = <String>[];
      final resolver = DashManifestResolver(MockClient((_) async {
        calls++;
        return http.Response('Unavailable', 503,
            headers: {'retry-after': retryAfter});
      }), now: () => DateTime.utc(2026, 11, 10, 12));
      await expectLater(
          resolver.resolve(original, videoId, server,
              throwRetryable: true, onManifest: bodies.add),
          throwsA(isA<InvidiousServiceError>()
              .having(isBackendRetryable, 'backend retry', isFalse)));
      expect(calls, 1);
      expect(bodies, isEmpty);
    });
  }

  for (final retryAfter in ['0', 'Tue, 10 Nov 2026 11:59:00 GMT']) {
    test('DASH elapsed cooldown $retryAfter allows bounded backend fallback',
        () async {
      final resolver = DashManifestResolver(MockClient((_) async {
        return http.Response('Unavailable', 503,
            headers: {'retry-after': retryAfter});
      }), now: () => DateTime.utc(2026, 11, 10, 12));
      await expectLater(
          resolver.resolve(original, videoId, server, throwRetryable: true),
          throwsA(isA<BackendPlaybackFailure>()));
    });
  }

  for (final failure in [
    const HandshakeException('Certificate refused'),
    const SocketException('Privacy policy refused'),
  ]) {
    test('DASH preserves a terminal ${failure.runtimeType}', () async {
      var calls = 0;
      final resolver = DashManifestResolver(MockClient((_) async {
        calls++;
        throw failure;
      }));
      await expectLater(
          resolver.resolve(original, videoId, server, throwRetryable: true),
          throwsA(same(failure)));
      expect(calls, 1);
    });
  }

  for (final page in [
    '<html>Page layout changed</html>',
    '<!-- ${watchPage(recovered)} -->',
    '<script>${watchPage(recovered)}</script>',
    watchPage(recovered.replaceFirst('inv.example', 'evil.example')),
    watchPage(recovered.replaceFirst('https:', 'http:')),
    watchPage(recovered.replaceFirst('inv.example', 'inv.example:444')),
    watchPage(
        recovered.replaceFirst('inv.example', 'user:password@inv.example')),
    watchPage(recovered.replaceFirst(videoId, 'another-video')),
    watchPage(recovered.replaceFirst('local=true', 'local=false')),
    watchPage(original),
    watchPage('javascript:alert(1)'),
  ]) {
    test('fails safely for absent or untrusted player source: $page', () async {
      var calls = 0;
      final resolver = DashManifestResolver(MockClient((request) async {
        calls++;
        return calls == 1
            ? http.Response('No check ID.', 400)
            : http.Response(page, 200);
      }));
      expect(await resolver.resolve(original, videoId, server), isNull);
      expect(calls, 2);
    });
  }

  test('failed recovery is retried only once', () async {
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      return calls == 2
          ? http.Response(watchPage(recovered), 200)
          : http.Response('No check ID.', 400);
    }));
    expect(await resolver.resolve(original, videoId, server), isNull);
    expect(calls, 3);
  });

  test('same-origin redirects can recover missing check ID before native setup',
      () async {
    final requests = <http.Request>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requests.add(request);
      switch (requests.length) {
        case 1:
          return http.Response('', 302,
              headers: {'location': '/companion/unsigned'});
        case 2:
          expect(request.url.path, '/companion/unsigned');
          return http.Response('No check ID.', 400);
        case 3:
          return http.Response(watchPage(recovered), 200);
        default:
          return http.Response(mpd, 200);
      }
    }));
    expect(await resolver.resolve(original, videoId, server), recovered);
    expect(requests, hasLength(4));
    expect(requests.every((r) => !r.followRedirects), isTrue);
  });

  test('same-origin redirect loops are bounded', () async {
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((_) async {
      calls++;
      return http.Response('', 302, headers: {'location': original});
    }));
    expect(await resolver.resolve(original, videoId, server), original);
    expect(calls, 4);
  });

  test('failed watch-page request uses fallback', () async {
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      return calls == 1
          ? http.Response('No check ID.', 400)
          : http.Response('Unavailable', 503);
    }));
    expect(await resolver.resolve(original, videoId, server), isNull);
    expect(calls, 2);
  });

  test('external manifests are not admitted for native playback', () async {
    final resolver = DashManifestResolver(MockClient((_) async {
      fail('External manifest must not be probed');
    }));
    const direct = 'https://r1.googlevideo.com/manifest.mpd';
    expect(await resolver.resolve(direct, videoId, server), isNull);
  });

  test('redirects retain native handling without forwarding credentials',
      () async {
    var calls = 0;
    final bodies = <String>[];
    final resolver = DashManifestResolver(MockClient((_) async {
      calls++;
      return http.Response('', 302,
          headers: {'location': 'https://elsewhere/'});
    }));
    expect(
        await resolver.resolve(original, videoId, server,
            onManifest: bodies.add),
        original);
    expect(calls, 1);
    expect(bodies, isEmpty);
  });

  for (final trusted in [false, true]) {
    for (final recoverSignature in [false, true]) {
      test(
          'media redirect trusted=$trusted after signature recovery=$recoverSignature',
          () async {
        final instance = server.copyWith(
            mediaCompanionOrigins: trusted ? ['https://media.example'] : []);
        final seen = <Uri>[];
        final resolver = DashManifestResolver(MockClient((request) async {
          seen.add(request.url);
          expect(request.url.origin, instance.url);
          expect(request.followRedirects, isFalse);
          if (recoverSignature && request.url.toString() == original) {
            return http.Response('No check ID.', 400);
          }
          if (request.url.path == '/watch') {
            return http.Response(watchPage(recovered), 200);
          }
          return http.Response('', 307,
              headers: {'location': 'https://media.example/video.mpd'});
        }));
        var blocked = 0;
        expect(
            await resolver.resolve(original, videoId, instance,
                onMediaOriginBlocked: () => blocked++),
            trusted ? (recoverSignature ? recovered : original) : isNull);
        expect(blocked, trusted ? 0 : 1);
        expect(seen, hasLength(recoverSignature ? 3 : 1));
      });
    }
  }

  const signedCompanion =
      'https://media.example:8443/companion/api/manifest/dash/id/$videoId'
      '?local=true&check=sig%2bABC%3d&part=1&part=2';
  final companionAccount =
      server.copyWith(mediaCompanionOrigins: ['https://media.example:8443']);

  const tokenizedMpd =
      'https://media.example:8443/assets/video.mpd?token=sig%2bABC%3d&part=1&part=2';
  final unsignedApi = signedCompanion.split('&check=').first;
  for (final (description, location, expected) in [
    ('keeps a tokenized MPD', tokenizedMpd, tokenizedMpd),
    ('stops a repeated unsigned API redirect', unsignedApi, null),
  ]) {
    test('unsigned Companion recovery $description', () async {
      final requests = <Uri>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request.url);
        if (request.url.path == '/watch') {
          return http.Response(watchPage(recovered), 200);
        }
        return http.Response('', 302, headers: {'location': location});
      }));
      var blocked = false;
      final result = await resolver.resolve(original, videoId, companionAccount,
          recoverUnsigned: true,
          hasNativeCompanionContext: true,
          onMediaOriginBlocked: () => blocked = true);
      expect(result, expected);
      expect(blocked, isFalse);
      expect(requests, [
        Uri.parse('${server.url}/watch?v=$videoId&quality=dash&local=true'),
        Uri.parse(recovered),
      ]);
    });
  }

  for (final recoverSignature in [false, true]) {
    test(
        'approved opaque DASH redirect keeps native frontend replay '
        '(signature recovery=$recoverSignature)', () async {
      final requests = <Uri>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request.url);
        expect(request.url.origin, server.url);
        expect(request.followRedirects, isFalse);
        if (recoverSignature && request.url.toString() == original) {
          return http.Response('No check ID.', 400);
        }
        if (request.url.path == '/watch') {
          return http.Response(watchPage(recovered), 200);
        }
        return http.Response('', 302, headers: {
          'location': 'https://media.example:8443/manifest?token=test'
        });
      }));
      expect(
          await resolver.resolve(original, videoId, companionAccount,
              hasNativeCompanionContext: true,
              onMediaOriginBlocked: () =>
                  fail('Approved opaque route was blocked')),
          recoverSignature ? recovered : original);
      expect(requests, hasLength(recoverSignature ? 3 : 1));
    });
  }

  for (final (location, expected) in [
    (
      'https://media.example:8443/assets/video.mpd?part=1&part=2',
      'https://media.example:8443/assets/video.mpd?part=1&part=2'
    ),
    (signedCompanion.replaceFirst(videoId, 'different-recording'), null),
    (signedCompanion.replaceFirst(videoId, 'different-recording.mpd'), null),
    (signedCompanion.replaceFirst(':8443', ''), null),
    ('$signedCompanion#section', null),
    ('https://media.example:8443/login/playlist.mpd', null),
    ('https://media.example:8443/stream.m3u8', null),
    ('https://media.example:8443/videoplayback', null),
    ('https://media.example:8443/assets/track.mp4', null),
  ]) {
    test(
        'native DASH redirect validates the approved manifest route: $location',
        () async {
      final requests = <Uri>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request.url);
        return http.Response('', 302, headers: {'location': location});
      }));
      var blocked = false;
      expect(
          await resolver.resolve(original, videoId, companionAccount,
              hasNativeCompanionContext: true,
              onMediaOriginBlocked: () => blocked = true),
          expected);
      expect(blocked, expected == null);
      expect(requests, [Uri.parse(original)]);
    });
  }

  test('an approved redirect remains on the frontend for manifest discovery',
      () async {
    final requests = <Uri>[];
    final resolver = DashManifestResolver(MockClient((request) async {
      requests.add(request.url);
      return http.Response('', 302, headers: {'location': signedCompanion});
    }));
    expect(
        await resolver.resolve(original, videoId, companionAccount,
            requireManifest: true,
            hasNativeCompanionContext: true,
            onManifest: (_) => fail('No manifest body was received'),
            onMediaOriginBlocked: () => fail('Host is approved')),
        original);
    expect(requests, [Uri.parse(original)]);
  });

  for (final recoverSignature in [false, true]) {
    for (final relative in [false, true]) {
      test(
          'approved DASH redirect hands the exact URL to native '
          '(signature recovery=$recoverSignature, relative=$relative)',
          () async {
        final requests = <String>[];
        final resolver = DashManifestResolver(MockClient((request) async {
          requests.add(request.url.toString());
          expect(request.url.origin, server.url);
          expect(request.followRedirects, isFalse);
          expect(request.headers['X-Instance-Auth'], 'test-only');
          if (recoverSignature && request.url.toString() == original) {
            return http.Response('No check ID.', 400);
          }
          if (request.url.path == '/watch') {
            return http.Response(watchPage(recovered), 200);
          }
          final location = relative
              ? signedCompanion.substring('https:'.length)
              : signedCompanion;
          return http.Response('', 302, headers: {'location': location});
        }));
        expect(
            await resolver.resolve(original, videoId, companionAccount,
                hasNativeCompanionContext: true,
                onMediaOriginBlocked: () => fail('Approved redirect'),
                onManifest: (_) => fail('Only native may read this manifest')),
            signedCompanion);
        expect(requests, [
          original,
          if (recoverSignature) ...[
            '${server.url}/watch?v=$videoId&quality=dash&local=true',
            recovered,
          ],
        ]);
      });
    }
  }

  for (final localStatus in [200, 302, 404, 403]) {
    test('signed frontend takes priority over a companion, status=$localStatus',
        () async {
      final requests = <String>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        final url = request.url.toString();
        requests.add(url);
        if (url == original) return http.Response('No check ID.', 400);
        if (request.url.path == '/watch') {
          return http.Response('''<video id="player">
            <source type="application/dash+xml" src="$signedCompanion">
            <source type="application/dash+xml" src="$recovered">
          </video>''', 200);
        }
        expect(url, recovered);
        return http.Response(localStatus == 200 ? staticMpd : '', localStatus,
            request: request,
            headers: localStatus == 302
                ? {'location': 'https://unapproved.example/other'}
                : {});
      }));
      final result = resolver.resolve(original, videoId, companionAccount,
          onMediaOriginBlocked: () => fail('Both sources are permitted'));
      if (localStatus == 403) {
        await expectLater(
            result,
            throwsA(isA<InvidiousServiceError>()
                .having((e) => e.statusCode, 'status', 403)));
      } else {
        expect(await result, localStatus == 200 ? recovered : signedCompanion);
      }
      expect(requests, hasLength(3));
      expect(requests.last, recovered);
    });
  }

  for (final relative in [false, true]) {
    test('signed watch-page companion is handed to native, relative=$relative',
        () async {
      final requests = <Uri>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request.url);
        expect(request.url.origin, server.url);
        expect(request.headers['X-Instance-Auth'], 'test-only');
        if (request.url.toString() == original) {
          return http.Response('No check ID.', 400);
        }
        final src = relative ? signedCompanion.substring(6) : signedCompanion;
        return http.Response(watchPage(src.replaceAll('&', '&amp;')), 200);
      }));
      expect(
          await resolver.resolve(original, videoId, companionAccount,
              onMediaOriginBlocked: () => fail('Host is approved'),
              onManifest: (_) => fail('Native owns the companion request')),
          signedCompanion);
      expect(requests.map((uri) => uri.path),
          [Uri.parse(original).path, '/watch']);
    });
  }

  for (final (label, src, expectedBlocked) in [
    ('wrong port', signedCompanion.replaceFirst(':8443', ''), true),
    ('wrong ID', signedCompanion.replaceFirst(videoId, 'other'), false),
    ('missing check', signedCompanion.replaceFirst('check=', 'other='), false),
    (
      'local disabled',
      signedCompanion.replaceFirst('local=true', 'local=false'),
      false
    ),
    ('conflicting local flags', '$signedCompanion&local=true', false),
    ('duplicate check', '$signedCompanion&check=other', false),
    ('username', signedCompanion.replaceFirst('media.', 'user@media.'), false),
    ('HTTP', signedCompanion.replaceFirst('https:', 'http:'), false),
    (
      'upstream',
      signedCompanion.replaceFirst('media.example:8443', 'r1.googlevideo.com'),
      false
    ),
  ]) {
    test('signed watch-page companion rejected for $label', () async {
      var calls = 0;
      var blocked = false;
      final resolver = DashManifestResolver(MockClient((request) async {
        calls++;
        expect(request.url.origin, server.url);
        return calls == 1
            ? http.Response('No check ID.', 400)
            : http.Response(watchPage(src), 200);
      }));
      expect(
          await resolver.resolve(original, videoId, companionAccount,
              onMediaOriginBlocked: () => blocked = true),
          isNull);
      expect(blocked, expectedBlocked);
      expect(calls, 2);
    });
  }

  for (final download in [false, true]) {
    test('signed watch-page companion stays native-only for download=$download',
        () async {
      final requests = <Uri>[];
      final resolver = DashManifestResolver(MockClient((request) async {
        requests.add(request.url);
        expect(request.url.origin, server.url);
        return requests.length == 1
            ? http.Response('No check ID.', 400)
            : http.Response(watchPage(signedCompanion), 200);
      }));
      expect(
          await resolver.resolve(original, videoId, companionAccount,
              requireManifest: download,
              onMediaOriginBlocked: download
                  ? () => fail('Download cannot follow a companion')
                  : null),
          isNull);
      expect(requests, hasLength(2));
    });
  }

  test(
      'a later valid signed watch-page source clears earlier blocked candidates',
      () async {
    final resolver = DashManifestResolver(MockClient((request) async {
      expect(request.url.origin, server.url);
      if (request.url.toString() == original) {
        return http.Response('No check ID.', 400);
      }
      final unapproved =
          signedCompanion.replaceFirst('media.example', 'other.example');
      return http.Response('''<video id="player">
        <source type="application/dash+xml" src="https://[invalid">
        <source type="application/dash+xml" src="$unapproved">
        <source type="application/dash+xml" src="$signedCompanion">
      </video>''', 200);
    }));
    expect(
        await resolver.resolve(original, videoId, companionAccount,
            onMediaOriginBlocked: () => fail('A later source is approved')),
        signedCompanion);
  });

  test('a watch-page refusal never hands a signed companion to native',
      () async {
    var requests = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      requests++;
      expect(request.url.origin, server.url);
      return requests == 1
          ? http.Response('No check ID.', 400)
          : http.Response(watchPage(signedCompanion), 403);
    }));
    await expectLater(
        resolver.resolve(original, videoId, companionAccount,
            onMediaOriginBlocked: () => fail('Access refusal is terminal')),
        throwsA(isA<InvidiousServiceError>()
            .having((error) => error.statusCode, 'status', 403)));
    expect(requests, 2);
  });

  for (final approved in [true, false]) {
    test(
        'an external manifest redirect with a cooldown stays terminal (approved=$approved)',
        () async {
      final resolver = DashManifestResolver(MockClient((request) async {
        expect(request.url.toString(), original);
        return http.Response('', 307, headers: {
          'location': signedCompanion,
          'retry-after': '60',
        });
      }));
      await expectLater(
          resolver.resolve(
              original, videoId, approved ? companionAccount : server,
              hasNativeCompanionContext: true,
              onMediaOriginBlocked: () =>
                  fail('Cooldown cannot start fallback')),
          throwsA(isA<InvidiousServiceError>().having(
              (e) => e.retryAfter, 'retryAfter', const Duration(minutes: 1))));
    });
  }

  for (final scheme in ['http', 'https']) {
    for (final destination in [
      'https://invidious.nerdvpn.de',
      'http://other.onion'
    ]) {
      test('$scheme onion manifest refuses redirect to $destination', () async {
        final onion = Server(url: '$scheme://instance.onion');
        final requests = <Uri>[];
        final bodies = <String>[];
        final resolver = DashManifestResolver(MockClient((request) async {
          requests.add(request.url);
          return http.Response('', 302,
              headers: {'location': '$destination/companion/manifest'},
              request: request);
        }));
        final url = '${onion.url}/api/manifest/dash/id/$videoId';
        expect(
            await resolver.resolve(url, videoId, onion, onManifest: bodies.add),
            isNull);
        expect(requests, [Uri.parse(url)]);
        expect(bodies, isEmpty);
      });
    }
  }

  test('network failure and timeout use fallback', () async {
    final resolver = DashManifestResolver(MockClient((_) async {
      throw http.ClientException('offline');
    }));
    expect(await resolver.resolve(original, videoId, server), isNull);
    final pending = Completer<http.Response>();
    final slow = DashManifestResolver(MockClient((_) => pending.future),
        timeout: const Duration(milliseconds: 10));
    expect(await slow.resolve(original, videoId, server), isNull);
    pending.complete(http.Response(mpd, 200));
  });

  test('supports instances hosted under a path prefix', () async {
    const nestedServer = Server(url: 'https://inv.example/invidious/');
    var calls = 0;
    final resolver = DashManifestResolver(MockClient((request) async {
      calls++;
      if (calls == 1) return http.Response('No check ID.', 400);
      if (calls == 2) {
        expect(request.url.path, '/invidious/watch');
        return http.Response(
            watchPage('companion/api/manifest/dash/id/'
                '$videoId?local=true&check=nested'),
            200);
      }
      expect(request.url.path,
          '/invidious/companion/api/manifest/dash/id/$videoId');
      return http.Response(mpd, 200);
    }));
    expect(
        await resolver.resolve(original, videoId, nestedServer),
        'https://inv.example/invidious/companion/api/manifest/dash/id/'
        '$videoId?local=true&check=nested');
  });
}
