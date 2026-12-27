import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/hls/better_player_hls_utils.dart';
import 'package:river_player/src/video_player/video_player.dart';

class _PausedVideo implements VideoPlayerController {
  @override
  VideoPlayerValue value = VideoPlayerValue(
      duration: const Duration(minutes: 2),
      position: const Duration(seconds: 1),
      isPlaying: false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _validCaptions =
    'WEBVTT\n\n00:00:00.200 --> 00:00:05.000\nWorking captions\n\n';

Future<void> _respond(HttpRequest request,
    {String body = _validCaptions, int status = 200}) async {
  request.response.statusCode = status;
  request.response.headers.contentType = ContentType('text', 'vtt');
  request.response.write(body);
  await request.response.close();
}

void main() {
  late HttpServer server;
  late Completer<HttpRequest> delayedRequest;
  late BetterPlayerController controller;
  late List<BetterPlayerEvent> events;
  String? receivedCookie;
  late List<String> requests;

  BetterPlayerSubtitlesSource source(String path) =>
      BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.network,
        name: path,
        urls: ['http://127.0.0.1:${server.port}/$path'],
        headers: {'Cookie': 'COMPANION_ID=7'},
      );

  setUp(() async {
    events = [];
    requests = [];
    receivedCookie = null;
    controller = BetterPlayerController(
        BetterPlayerConfiguration(eventListener: events.add));
    delayedRequest = Completer<HttpRequest>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request.uri.path);
      receivedCookie = request.headers.value('Cookie');
      switch (request.uri.path) {
        case '/text/subs.m3u8':
          await _respond(request,
              body: '#EXTM3U\n#EXT-X-TARGETDURATION:6\n'
                  '#EXTINF:4.25,\na.vtt\n#EXTINF:5.5,\n/b.vtt\n#EXT-X-ENDLIST\n');
        case '/delayed':
          delayedRequest.complete(request);
        case '/empty':
          await _respond(request, body: '');
        case '/malformed':
          await _respond(request,
              body: 'WEBVTT\n\nbad --> worse\nBroken cue\n\n');
        case '/denied':
          await _respond(request, status: 403);
        default:
          await _respond(request);
      }
    });
  });

  tearDown(() async {
    controller.dispose();
    await server.close(force: true);
  });

  test('loads valid captions and forwards backend routing headers', () async {
    final selected = source('valid');
    await controller.setupSubtitleSource(selected);

    expect(receivedCookie, 'COMPANION_ID=7');
    expect(controller.betterPlayerSubtitlesSource, same(selected));
    expect(controller.subtitlesLines.single.texts, ['Working captions']);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.changedSubtitles);
  });

  test('custom content is lazy and each failed selection can be retried',
      () async {
    var calls = 0;
    final selected = BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      contentLoader: () async {
        calls++;
        if (calls == 1) throw const HttpException('Unavailable');
        return _validCaptions;
      },
    );
    expect(calls, 0);
    await controller.setupSubtitleSource(selected);
    expect(calls, 1);
    expect(controller.betterPlayerSubtitlesSource, isNull);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.subtitleLoadFailed);

    events.clear();
    await controller.setupSubtitleSource(selected);
    expect(calls, 2);
    expect(controller.betterPlayerSubtitlesSource, same(selected));
    expect(controller.subtitlesLines.single.texts, ['Working captions']);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.changedSubtitles);
  });

  test('a late custom loader cannot replace a newer selection', () async {
    final pending = Completer<String>();
    final older = controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      contentLoader: () => pending.future,
    ));
    final newer = BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.none,
    );
    await controller.setupSubtitleSource(newer);
    pending.complete(_validCaptions);
    await older;
    expect(controller.betterPlayerSubtitlesSource, same(newer));
    expect(controller.subtitlesLines, isEmpty);
    expect(events, hasLength(1));
  });

  test('loads a single SRT cue without a trailing blank line', () async {
    final selected = BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      content: '1\r\n00:00:00,000 --> 00:00:05,000\r\nWorking captions',
    );

    await controller.setupSubtitleSource(selected);

    expect(controller.betterPlayerSubtitlesSource, same(selected));
    expect(controller.subtitlesLines.single.start, Duration.zero);
    expect(controller.subtitlesLines.single.texts, ['Working captions']);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.changedSubtitles);
  });

  test('rejects non-success HTTP responses even if their body has cues',
      () async {
    await expectLater(
        BetterPlayerSubtitlesFactory.parseSubtitles(source('denied')),
        throwsA(isA<HttpException>()));
  });

  for (final failure in ['empty', 'denied', 'malformed']) {
    test('$failure captions report failure and preserve confirmed selection',
        () async {
      final working = source('valid');
      final failed = source(failure);
      await controller.setupSubtitleSource(working);
      events.clear();

      await controller.setupSubtitleSource(failed);

      expect(controller.betterPlayerSubtitlesSource, same(working));
      expect(controller.subtitlesLines.single.texts, ['Working captions']);
      expect(events.single.betterPlayerEventType,
          BetterPlayerEventType.subtitleLoadFailed);
      expect(events.single.parameters!['source'], same(failed));
    });
  }

  test('an initially empty remembered track is not marked selected', () async {
    await controller.setupSubtitleSource(source('empty'),
        sourceInitialize: true);

    expect(controller.betterPlayerSubtitlesSource, isNull);
    expect(controller.subtitlesLines, isEmpty);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.subtitleLoadFailed);
  });

  test('a failed track can be retried successfully', () async {
    final selected = source('delayed');
    final first = controller.setupSubtitleSource(selected);
    await _respond(await delayedRequest.future, body: '');
    await first;
    expect(controller.betterPlayerSubtitlesSource, isNull);

    delayedRequest = Completer<HttpRequest>();
    events.clear();
    final retry = controller.setupSubtitleSource(selected);
    await _respond(await delayedRequest.future);
    await retry;

    expect(controller.betterPlayerSubtitlesSource, same(selected));
    expect(controller.subtitlesLines.single.texts, ['Working captions']);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.changedSubtitles);
  });

  test('a stalled caption request reports a timeout', () async {
    await controller.setupSubtitleSource(source('delayed'));

    expect(controller.betterPlayerSubtitlesSource, isNull);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.subtitleLoadFailed);
    expect(events.single.parameters!['exception'], isA<TimeoutException>());
  });

  test('a late load cannot overwrite a newer subtitle selection', () async {
    final older = controller.setupSubtitleSource(source('delayed'));
    final request = await delayedRequest.future;
    final newer = source('valid');
    await controller.setupSubtitleSource(newer);
    await _respond(request);
    await older;

    expect(controller.betterPlayerSubtitlesSource, same(newer));
    expect(controller.subtitlesLines, hasLength(1));
    expect(events, hasLength(1));
  });

  test('turning subtitles off discards pending failures', () async {
    final loading = controller.setupSubtitleSource(source('delayed'));
    final request = await delayedRequest.future;
    final off =
        BetterPlayerSubtitlesSource(type: BetterPlayerSubtitlesSourceType.none);
    await controller.setupSubtitleSource(off);
    await _respond(request, body: '', status: 503);
    await loading;

    expect(controller.betterPlayerSubtitlesSource, same(off));
    expect(controller.subtitlesLines, isEmpty);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.changedSubtitles);
  });

  test('disposing the player discards pending loads', () async {
    final loading = controller.setupSubtitleSource(source('delayed'));
    final request = await delayedRequest.future;
    controller.dispose();
    await _respond(request);
    await loading;

    expect(controller.subtitlesLines, isEmpty);
    expect(events, isEmpty);
  });

  test('segmented tracks may be selected before their first cue arrives',
      () async {
    final segmented = BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.network,
        asmsIsSegmented: true,
        asmsSegments: []);
    await controller.setupSubtitleSource(segmented);

    expect(controller.betterPlayerSubtitlesSource, same(segmented));
    expect(controller.subtitlesLines, isEmpty);
    expect(events.single.betterPlayerEventType,
        BetterPlayerEventType.changedSubtitles);
  });

  test('HLS discovery skips caption requests only when disabled', () async {
    final master = 'http://127.0.0.1:${server.port}/master.m3u8';
    const manifest = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",LANGUAGE="en",URI="en.m3u8"\n'
        '#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="text",NAME="English",DEFAULT=YES,URI="text/subs.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=48000,AUDIO="audio",SUBTITLES="text"\nvideo.m3u8\n';
    for (final captions in [false, true]) {
      final result = await BetterPlayerHlsUtils.parse(manifest, master,
          loadSubtitles: captions);
      expect(result.tracks, hasLength(2));
      expect(result.tracks!.last.bitrate, 48000);
      expect(result.audios!.single.language, 'en');
      expect(result.subtitles, hasLength(captions ? 1 : 0));
      if (captions) expect(result.subtitles!.single.isDefault, isTrue);
      expect(requests, captions ? ['/text/subs.m3u8'] : isEmpty);
    }
  });

  test('HLS caption segments preserve fractional starts and relative paths',
      () async {
    final base = 'http://127.0.0.1:${server.port}';
    final tracks = await BetterPlayerHlsUtils.parseSubtitles(
        '#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="text",NAME="English",URI="$base/text/subs.m3u8"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=48000,SUBTITLES="text"\nvideo.m3u8\n',
        '$base/master.m3u8');
    final parts = tracks.single.segments!;
    expect(
        parts.map((part) =>
            (part.startTime.inMilliseconds, part.endTime.inMilliseconds)),
        [(0, 4250), (4250, 9750)]);
    expect(tracks.single.realUrls, ['$base/text/a.vtt', '$base/b.vtt']);
  });

  BetterPlayerAsmsSubtitleSegment part(int start, String name) =>
      BetterPlayerAsmsSubtitleSegment(
          Duration(seconds: start),
          Duration(seconds: start + 5),
          'http://127.0.0.1:${server.port}/$name');

  test('a paused segmented track presents the current cue before lookahead',
      () async {
    controller.videoPlayerController = _PausedVideo();
    try {
      await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.network,
        asmsIsSegmented: true,
        asmsSegmentsTime: 5000,
        asmsSegments: [
          part(0, 'current'),
          part(5, 'delayed'),
          part(10, 'later')
        ],
      ));
      final held =
          await delayedRequest.future.timeout(const Duration(seconds: 2));
      expect(requests, ['/current', '/delayed']);
      expect(controller.subtitlesLines.single.texts, ['Working captions']);
      await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
          type: BetterPlayerSubtitlesSourceType.none));
      await _respond(held);
      await Future<void>.delayed(Duration.zero);
      expect(controller.subtitlesLines, isEmpty);
      expect(requests, ['/current', '/delayed']);
    } finally {
      controller.videoPlayerController = null;
    }
  });

  test('a failed segment does not lose a pending seek to an exact boundary',
      () async {
    final paused = _PausedVideo();
    controller.videoPlayerController = paused;
    try {
      await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.network,
        asmsIsSegmented: true,
        asmsSegmentsTime: 0,
        asmsSegments: [
          part(0, 'delayed'),
          part(35, 'previous'),
          part(40, 'current')
        ],
      ));
      final held =
          await delayedRequest.future.timeout(const Duration(seconds: 2));
      final redraw = controller.controllerEventStream.first;
      paused.value =
          paused.value.copyWith(position: const Duration(seconds: 41));
      controller.setSubtitleOffset(const Duration(seconds: 1));
      await _respond(held, status: 503);
      await redraw.timeout(const Duration(seconds: 2));
      expect(requests, ['/delayed', '/current']);
      expect(controller.subtitlesLines, hasLength(1));
      expect(events, hasLength(1));
    } finally {
      controller.videoPlayerController = null;
    }
  });
}
