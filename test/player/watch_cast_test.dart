import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clipious/network/gateway_context.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/services/watch_cast_sender.dart';
import 'package:clipious/player/services/watch_cast_source.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

FormatStream _stream(String url, String type) =>
    FormatStream(url, '18', type, 'medium', 'mp4', null, null, null, null);

Uint8List _packet(int opcode, [Map<String, Object>? body]) {
  final payload = body == null ? <int>[] : utf8.encode(jsonEncode(body));
  final frame = Uint8List(payload.length + 5);
  ByteData.sublistView(frame).setUint32(0, payload.length + 1, Endian.little);
  frame[4] = opcode;
  frame.setRange(5, frame.length, payload);
  return frame;
}

Future<(int, Map<String, Object?>?)> _read(StreamIterator<int> bytes) async {
  final header = Uint8List(5);
  for (var index = 0; index < header.length; index++) {
    expect(await bytes.moveNext(), isTrue);
    header[index] = bytes.current;
  }
  final length = ByteData.sublistView(header).getUint32(0, Endian.little) - 1;
  final body = Uint8List(length);
  for (var index = 0; index < length; index++) {
    expect(await bytes.moveNext(), isTrue);
    body[index] = bytes.current;
  }
  return (
    header[4],
    body.isEmpty
        ? null
        : (jsonDecode(utf8.decode(body)) as Map<String, Object?>),
  );
}

void main() {
  test('only selects a combined compatible stream through the video route', () {
    const server = Server(url: 'https://videre.example');
    const supported = 'video/mp4; codecs="avc1.42001E, mp4a.40.2"';
    final video = Video(
      videoId: 'fixture',
      backendPlayback: BackendPlayback(server),
      formatStreams: [
        _stream('https://rr1.googlevideo.com/videoplayback?id=x&sig=a%2Bb',
            supported),
        _stream('https://elsewhere.example/videoplayback', supported),
        _stream('/videoplayback', 'video/mp4; codecs="avc1.42001E"'),
      ],
    );
    final source = selectWatchCastSource(video);
    expect(source.uri.host, 'videre.example');
    expect(source.uri.queryParameters['host'], 'rr1.googlevideo.com');
    expect(source.uri.queryParameters['sig'], 'a+b');
    expect(
      () => selectWatchCastSource(video.copyWith(
          backendPlayback:
              BackendPlayback(server.copyWith(gatewayEnabled: true)))),
      throwsA(WatchCastFailure.unsupportedRoute),
    );
    expect(
      () => selectWatchCastSource(video.copyWith(
          backendPlayback:
              BackendPlayback(const Server(url: 'https://googlevideo.com')),
          formatStreams: [_stream('/videoplayback', supported)])),
      throwsA(WatchCastFailure.unsupportedVideo),
    );
  });

  test('relay scopes upstream secret and range to selected media', () async {
    final loopback = InternetAddress.loopbackIPv4;
    final origin = await HttpServer.bind(loopback, 0);
    addTearDown(() => origin.close(force: true));
    var calls = 0;
    origin.listen((request) async {
      calls++;
      expect(request.uri.path, '/videoplayback');
      expect(request.uri.queryParameters['secret'], 'signed-query');
      expect(request.headers.value('X-Instance-Access'), 'phone-only');
      expect(request.headers.value(gatewayContextHeader), isNull);
      expect(request.headers.value(instanceOriginHeader), isNull);
      expect(request.headers.value(HttpHeaders.rangeHeader), 'bytes=1-2');
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.contentType = ContentType('video', 'mp4')
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 1-2/9')
        ..headers.set('Set-Cookie', 'instance-token=secret')
        ..add([1, 2]);
      await request.response.close();
    });
    final relay = await WatchCastRelay.start(
      (
        uri: Uri.parse(
            'http://127.0.0.1:${origin.port}/videoplayback?secret=signed-query'),
        mime: 'video/mp4',
        headers: const {
          'X-Instance-Access': 'phone-only',
          gatewayContextHeader: 'internal-account-context',
          instanceOriginHeader: 'internal-route-marker',
        },
      ),
      loopback,
      loopback,
    );
    addTearDown(relay.close);
    expect(relay.url.toString(), isNot(contains('signed-query')));
    final receiver = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => receiver.close(force: true));
    final wrong = await receiver.getUrl(relay.url.replace(path: '/other'));
    final denied = await wrong.close();
    expect(denied.statusCode, 404);
    await denied.drain<void>();

    final request = await receiver.getUrl(relay.url);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=1-2');
    final response = await request.close();
    expect(response.statusCode, 206);
    expect(
        response.headers.value(HttpHeaders.contentRangeHeader), 'bytes 1-2/9');
    expect(response.headers.value('Set-Cookie'), isNull);
    expect(await response.expand((bytes) => bytes).toList(), [1, 2]);
    expect(relay.hasServedMedia, isTrue);
    expect(calls, 1);
    await relay.close();
    await expectLater(Socket.connect(loopback, relay.url.port),
        throwsA(isA<SocketException>()));
  });

  test('relay uses the selected SOCKS route and rejects stale requests',
      () async {
    final loopback = InternetAddress.loopbackIPv4;
    final server = await ServerSocket.bind(loopback, 0);
    addTearDown(server.close);
    final proxy = NetworkProxy.instance;
    await proxy.initialize(
        saved: jsonEncode(
            {'enabled': true, 'host': '127.0.0.1', 'port': server.port}),
        configureNative: false);
    addTearDown(() => proxy.initialize(saved: '{}', configureNative: false));

    final downstream = server.first;
    final resource = (
      uri: Uri.parse('http://videre-proxy.invalid/videoplayback'),
      mime: 'video/mp4',
      headers: const {'X-Instance-Access': 'phone-only'},
    );
    final relay = await WatchCastRelay.start(resource, loopback, loopback);
    addTearDown(relay.close);
    final receiver = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => receiver.close(force: true));
    final request = await receiver.getUrl(relay.url);
    final reply = request.close();

    final socket = await downstream;
    addTearDown(socket.destroy);
    final bytes = StreamIterator<int>(socket.expand((data) => data));
    Future<List<int>> read(int length) async => [
          for (var index = 0; index < length; index++)
            if (await bytes.moveNext()) bytes.current,
        ];
    expect(await read(3), [5, 1, 0]);
    socket.add([5, 0]);
    await socket.flush();
    final address = await read(5);
    expect(address.take(4), [5, 1, 0, 3]);
    expect(utf8.decode(await read(address.last)), 'videre-proxy.invalid');
    expect(await read(2), [0, 80]);
    socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
    await socket.flush();
    final headers = <int>[];
    do {
      expect(await bytes.moveNext(), isTrue);
      headers.add(bytes.current);
    } while (headers.length < 4 ||
        utf8.decode(headers.sublist(headers.length - 4)) != '\r\n\r\n');
    final sent = utf8.decode(headers).toLowerCase();
    expect(sent, contains('get /videoplayback'));
    expect(sent, contains('x-instance-access: phone-only'));
    socket.add(ascii.encode(
        'HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Type: video/mp4\r\nConnection: close\r\n\r\nx'));
    await socket.flush();
    final response = await reply;
    expect(response.statusCode, 200);
    expect(await utf8.decoder.bind(response).join(), 'x');
    await proxy.initialize(saved: '{}', configureNative: false);
    final stale = await receiver.getUrl(relay.url);
    final refused = await stale.close();
    expect(refused.statusCode, 404);
    await refused.drain<void>();
    await bytes.cancel();
  });
  test('FCast framing handles fragmented progress, seek and disconnect',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final incoming = server.first;
    final connect = FWatchCastSender.connect(WatchCastReceiver(
        WatchCastKind.fcast, 'fixture', 'Fixture',
        address: server.address.address, port: server.port, version: 3));
    final socket = await incoming;
    addTearDown(socket.destroy);
    final bytes = StreamIterator<int>(socket.expand((bytes) => bytes));
    final version = await _read(bytes);
    expect(version.$1, 11);
    expect(version.$2, {'version': 3});
    expect((await _read(bytes)).$1, 12);
    socket.add(_packet(13));
    final sender = await connect;
    addTearDown(sender.close);

    await sender.load(Uri.parse('http://192.168.1.41/test'), 'video/mp4',
        'Fixture', const Duration(seconds: 12));
    final load = await _read(bytes);
    expect(load.$1, 1);
    expect(load.$2?['time'], 12);
    expect(load.$2?['container'], 'video/mp4');

    final progress = _packet(6, {'state': 1, 'time': 12.5});
    socket.add(progress.sublist(0, 2));
    await socket.flush();
    socket.add(progress.sublist(2));
    await socket.flush();
    final deadline = Stopwatch()..start();
    while ((await sender.status()).phase == WatchCastPhase.waiting &&
        deadline.elapsed < const Duration(seconds: 2)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(await sender.status(), (
      phase: WatchCastPhase.playing,
      position: const Duration(milliseconds: 12500),
    ));

    await sender.seek(const Duration(seconds: 21));
    final seek = await _read(bytes);
    expect(seek.$1, 5);
    expect(seek.$2, {'time': 21.0});
    socket.destroy();
    final lostDeadline = Stopwatch()..start();
    while ((await sender.status()).phase != WatchCastPhase.lost &&
        lostDeadline.elapsed < const Duration(seconds: 2)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect((await sender.status()).phase, WatchCastPhase.lost);
    expect(
        (await sender.status()).position, const Duration(milliseconds: 12500));
    await bytes.cancel();
  });
}
