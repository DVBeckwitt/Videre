import 'dart:async';
import 'dart:io';

import 'package:clipious/music/services/music_playability_probe.dart';
import 'package:clipious/network/direct_http_client.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

final _audio =
    File('test/fixtures/music_playability/tone.m4a').readAsBytesSync();
const _instance = Server(url: 'https://music.example');

Future<bool?> _read(MusicProbeRoute route,
    {Server server = _instance,
    String name = 'song',
    bool slow = false,
    void Function()? onSlowOpening,
    http.Client Function()? open}) {
  final audio = AdaptiveFormat.fromJson({
    'url': '${server.url}/videoplayback/$name',
    'type': 'audio/mp4',
    'itag': '140',
    'bitrate': '128000',
  });
  return probeMusicRenditions(
      Video(videoId: 'abcdefghijk', title: 'Test', adaptiveFormats: [audio]),
      server,
      quality: MusicStreamingQuality.auto,
      advice: (slow: slow, verified: null),
      isCurrent: () => true,
      onSlowOpening: onSlowOpening,
      clients: route,
      openClient: open);
}

class _Client extends http.BaseClient {
  final gate = Completer<void>();
  int calls = 0;
  final paths = <String>[];
  int closes = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls++;
    paths.add(request.url.path);
    expect(closes, 0);
    if (request.url.path.endsWith('hold')) await gate.future;
    final ignored = request.url.path.endsWith('ignored');
    return http.StreamedResponse(Stream.value(_audio), ignored ? 200 : 206,
        contentLength: _audio.length,
        headers: {
          'content-type': 'audio/mp4',
          if (!ignored)
            'content-range': 'bytes 0-${_audio.length - 1}/${_audio.length}',
        });
  }

  @override
  void close() {
    closes++;
    if (!gate.isCompleted) gate.complete();
  }
}

void main() {
  late MusicProbeClients pool;
  late List<_Client> clients;
  _Client create() {
    final next = _Client();
    clients.add(next);
    return next;
  }

  setUp(() {
    pool = MusicProbeClients();
    clients = [];
    addTearDown(pool.close);
  });

  for (final missing in [true, false]) {
    test('a shared opening only falls back on a missing format ($missing)',
        () async {
      final urls = ['first', 'other'];
      final formats = [
        for (final (index, path) in urls.indexed)
          AdaptiveFormat.fromJson({
            'url': '${_instance.url}/videoplayback/$path',
            'type': 'audio/mp4',
            'itag': index == 0 ? '140' : '139',
            'bitrate': index == 0 ? '128000' : '48000',
          }),
      ];
      String? first;
      var refusals = 0;
      final verified = await probeMusicRenditions(
          Video(
              videoId: 'abcdefghijk', title: 'Test', adaptiveFormats: formats),
          _instance,
          quality: MusicStreamingQuality.auto,
          isCurrent: () => true,
          clients: pool.forScope(1),
          openClient: create,
          onRouteFailure: () => refusals++,
          sharedOpening: (url) async {
            first = Uri.parse(url).path;
            throw PlatformException(
                code: missing
                    ? 'MUSIC_PREFETCH_UPLOAD_UNAVAILABLE'
                    : 'MUSIC_PREFETCH_RETRY');
          });
      expect(first, isNotNull);
      if (missing) {
        expect(verified, isTrue);
        expect(clients.single.paths, hasLength(1));
        expect(clients.single.paths.single, isNot(first));
        expect(refusals, 0);
      } else {
        expect(verified, isNull);
        expect(clients, isEmpty);
        expect(refusals, 1);
      }
    });
  }

  test('bounded audio openings reuse a real socket only within one route',
      () async {
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => host.close(force: true));
    final ports = <int>[];
    final server = Server(url: 'http://127.0.0.1:${host.port}');
    host.listen((request) async {
      ports.add(request.connectionInfo!.remotePort);
      expect(request.headers.value('range'), 'bytes=0-65535');
      expect(request.headers.value('accept-encoding'), 'identity');
      if (request.uri.path.endsWith('redirect')) {
        request.response
          ..statusCode = 307
          ..headers.set('location', '/videoplayback/next')
          ..write('Moved');
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 206
        ..headers.contentType = ContentType('audio', 'mp4')
        ..headers.set(
            'content-range', 'bytes 0-${_audio.length - 1}/${_audio.length}')
        ..contentLength = _audio.length
        ..add(_audio);
      await request.response.close();
    });
    await HttpOverrides.runZoned(() async {
      for (final scope in [1, 1, 2]) {
        expect(
            await _read(pool.forScope(scope),
                server: server, name: 'recording-${ports.length}'),
            isTrue);
      }
      expect(await _read(pool.forScope(2), server: server, name: 'redirect'),
          isTrue);
    }, createHttpClient: (_) => createDirectHttpClient());
    expect(ports, hasLength(5));
    expect(ports[1], ports.first);
    expect(ports[2], isNot(ports.first));
  });

  test('cancelling a worker leaves its sibling usable', () async {
    final route = pool.forScope(1);
    final cancellation = HttpRequestCancellation();
    final first =
        cancellation.run(() => _read(route, name: 'hold', open: create));
    final second = _read(route, name: 'hold', open: create);
    expect(clients, hasLength(2));
    cancellation.cancel();
    expect(clients.first.closes, 1);
    expect(clients.last.closes, 0);
    clients.last.gate.complete();
    expect(await first, isNull);
    expect(await second, isTrue);
    expect(await _read(route, open: create), isTrue);
    expect(clients.last.calls, 2);
    expect(clients, hasLength(2));
    pool.close();
    expect(clients.map((c) => c.closes), [1, 1]);
  });

  test('retiring a route revokes its idle and in-flight transports', () async {
    final route = pool.forScope(1);
    final first = _read(route, name: 'hold', open: create);
    expect(await _read(route, open: create), isTrue);
    final next = pool.forScope(2);
    expect(clients.map((c) => c.closes), [1, 1]);
    expect(await first, isNull);
    expect(await _read(route, open: create), isNull);
    expect(await _read(next, open: create), isTrue);
    expect(clients, hasLength(3));
  });

  test('a selected song retires speculative workers', () async {
    final route = pool.forScope(1);
    final first = _read(route, name: 'hold', open: create);
    expect(await _read(route, open: create), isTrue);
    final owner = Object();
    final request = Object();
    MusicStartupPriority.begin(owner, request);
    try {
      expect(clients.map((c) => c.closes), [1, 1]);
      expect(await first, isNull);
      expect(await _read(pool.forScope(1), open: create), isNull);
      expect(clients, hasLength(2));
    } finally {
      MusicStartupPriority.end(owner, request);
    }
  });

  test('an unbounded response cannot return its client to the pool', () async {
    final route = pool.forScope(1);
    expect(await _read(route, name: 'ignored', open: create), isTrue);
    expect(clients.single.closes, 1);
    expect(await _read(route, open: create), isTrue);
    expect(clients, hasLength(2));
  });

  testWidgets('a pooled opening can finish beyond the old 1.6 second deadline',
      (tester) async {
    final pending = _read(pool.forScope(1), name: 'hold', open: create);
    await tester.pump(const Duration(milliseconds: 2200));
    expect(clients.single.closes, 0);
    clients.single.gate.complete();
    expect(await pending, isTrue);
    pool.close();
  });

  testWidgets('a stalled pooled opening releases its worker at 2.6 seconds',
      (tester) async {
    var slow = 0;
    final pending = _read(pool.forScope(1),
        name: 'hold', open: create, onSlowOpening: () => slow++);
    await tester.pump(const Duration(milliseconds: 2599));
    expect(clients.single.closes, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(await pending, isNull);
    expect(clients.single.closes, 1);
    expect(slow, 1);
  });

  testWidgets(
      'a slow route gives its first opening time within the same budget',
      (tester) async {
    final route = pool.forScope(1);
    final pending = _read(route, name: 'hold', slow: true, open: create);
    await tester.pump(const Duration(milliseconds: 3600));
    expect(clients.single.closes, 0);
    clients.single.gate.complete();
    expect(await pending, isTrue);
    expect(MusicProbeRoute.timeoutMilliseconds(0, Duration.zero, slow: true),
        4200);
    expect(
        MusicProbeRoute.timeoutMilliseconds(
            1, const Duration(milliseconds: 4200),
            slow: true),
        600);
    pool.close();
  });

  test('fallbacks take at most 1.6 seconds within 4.8 seconds overall', () {
    int timeout(int index, int spent) => MusicProbeRoute.timeoutMilliseconds(
        index, Duration(milliseconds: spent));
    expect(timeout(0, 0), 2600);
    expect(timeout(1, 2600), 1600);
    expect(timeout(2, 2000), 1600);
    expect(timeout(2, 4200), 600);
    expect(timeout(2, 4801), 0);
  });

  testWidgets('idle connections expire after a quiet interval', (tester) async {
    final route = pool.forScope(1);
    expect(await _read(route, open: create), isTrue);
    expect(clients.single.closes, 0);
    await tester.pump(const Duration(seconds: 11));
    expect(clients.single.closes, 1);
  });
}
