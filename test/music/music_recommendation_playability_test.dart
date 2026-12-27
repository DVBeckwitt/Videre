import 'dart:async';
import 'dart:io';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/services/music_discovery_checks.dart';
import 'package:clipious/music/services/music_playability_probe.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/shared_music_queue_catalog.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _primary = Server(
    id: 'primary',
    url: 'https://music.example',
    inUse: true,
    customHeaders: {'x-instance-access': 'sample-only'});
const _song = Video(videoId: 'abcdefghijk', title: 'Reference', isListed: true);
const _other = Video(videoId: 'bcdefghijkl', title: 'Second', isListed: true);
const _third = Video(videoId: 'cdefghijklm', title: 'Third', isListed: true);

AdaptiveFormat _audio(String name, String mime, {String bitrate = '128000'}) =>
    AdaptiveFormat.fromJson({
      'url': 'https://music.example/videoplayback/$name',
      'type': mime,
      'itag': '140',
      'bitrate': bitrate,
    });

Future<bool?> _probe(List<AdaptiveFormat> audio,
        Future<http.Response> Function(http.Request) respond,
        {Server server = _primary, bool Function()? current}) =>
    probeMusicRenditions(_song.copyWith(adaptiveFormats: audio), server,
        quality: MusicStreamingQuality.auto,
        isCurrent: current ?? () => true,
        openClient: () => MockClient(respond));

final class _Trickle extends http.BaseClient {
  _Trickle([this.opening = const [0, 0, 0]]);

  final List<int> opening;
  final _body = StreamController<List<int>>();
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _body.add(opening);
    return http.StreamedResponse(_body.stream, 200,
        headers: {'content-type': 'audio/mp4'});
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    unawaited(_body.close());
  }
}

class _GenreMetadata extends Service {
  Video detail = _song;
  int reads = 0;
  VoidCallback? onRead;
  Completer<void>? pending;

  @override
  Future<Video> getMusicRecommendationMetadata(String videoId,
      {required Server serverOverride,
      required bool Function() isCurrent}) async {
    reads++;
    onRead?.call();
    await pending?.future;
    return detail;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final aac =
      File('test/fixtures/music_playability/tone.m4a').readAsBytesSync();
  final opus =
      File('test/fixtures/music_playability/tone.webm').readAsBytesSync();
  http.Response opened(List<int> bytes, String mime) =>
      http.Response.bytes(bytes, 206, headers: {
        'content-type': mime,
        'content-range': 'bytes 0-${bytes.length - 1}/${bytes.length}',
      });

  test('reads a bounded opening of real AAC and Opus audio', () async {
    for (final (bytes, mime) in [(aac, 'audio/mp4'), (opus, 'audio/webm')]) {
      final result = await _probe([_audio('sound', mime)], (request) async {
        expect(request.headers['range'], 'bytes=0-65535');
        expect(request.followRedirects, isFalse);
        return opened(bytes, mime);
      });
      expect(result, isTrue, reason: mime);
    }
  });

  test('accepts a bounded opening when the server omits the full track size',
      () async {
    for (final range in [
      'bytes 0-${aac.length - 1}/*',
      'Bytes 0-${aac.length - 1}/${aac.length}',
    ]) {
      expect(
          await _probe(
              [_audio('song', 'audio/mp4')],
              (_) async => http.Response.bytes(aac, 206, headers: {
                    'content-range': range,
                    'content-type': 'audio/mp4',
                  })),
          isTrue,
          reason: range);
    }
  });

  test('a cold single AAC decode can use the remaining probe budget', () async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'decode');
      await Future<void>.delayed(const Duration(milliseconds: 3200));
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    String? decoded;
    final result = await probeMusicRenditions(
      _song.copyWith(adaptiveFormats: [_audio('cold', 'audio/mp4')]),
      _primary,
      quality: MusicStreamingQuality.auto,
      isCurrent: () => true,
      onDecodedRendition: (url) => decoded = url,
      openClient: () => MockClient((_) async => opened(aac, 'audio/mp4')),
    );
    expect(result, isTrue);
    expect(decoded, endsWith('/cold'));
  });

  test('a native decode failure falls through to the exact working rendition',
      () async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final samples = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'decode');
      final bytes = call.arguments as Uint8List;
      samples.add(bytes.length);
      return listEquals(bytes, opus);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final attempts = <String>[];
    String? decoded;
    final result = await probeMusicRenditions(
      _song.copyWith(adaptiveFormats: [
        _audio('bad', 'audio/mp4', bitrate: '160000'),
        _audio('good', 'audio/webm'),
      ]),
      _primary,
      quality: MusicStreamingQuality.auto,
      isCurrent: () => true,
      onDecodedRendition: (url) => decoded = url,
      openClient: () => MockClient((request) async {
        expect(request.headers['range'], 'bytes=0-262143');
        final name = request.url.pathSegments.last;
        attempts.add(name);
        return name == 'bad'
            ? opened(aac, 'audio/mp4')
            : opened(opus, 'audio/webm');
      }),
    );
    expect(result, isTrue);
    expect(attempts, ['bad', 'good']);
    expect(samples, [aac.length, opus.length]);
    expect(decoded, 'https://music.example/videoplayback/good');
  });

  test('rejects HTML gateway, malformed range and MIME-only media', () async {
    final adaptive = [_audio('fallback', 'audio/mp4')];
    expect(
        await _probe(
            adaptive,
            (_) async => http.Response('<!doctype html><html>Sign in', 200,
                headers: {'content-type': 'text/html'})),
        isFalse);
    expect(
        await _probe(
            adaptive,
            (_) async => http.Response.bytes(aac, 206, headers: {
                  'content-range': 'bytes 4096-5990/20000',
                  'content-type': 'audio/mp4',
                })),
        isFalse);
    expect(
        await _probe(
            adaptive,
            (_) async => http.Response('<html>Not audio</html>', 200,
                headers: {'content-type': 'audio/mp4'})),
        isNull);
    expect(
        await _probe(
            adaptive, (_) async => opened(aac.take(23).toList(), 'audio/mp4')),
        isNull);
  });

  test('tries a fallback and distinguishes definitive and transient replies',
      () async {
    final requests = <String>[];
    final adaptive = [
      _audio('preferred', 'audio/mp4'),
      _audio('fallback', 'audio/mp4', bitrate: '64000')
    ];
    expect(
        await _probe(adaptive, (request) async {
          requests.add(request.url.pathSegments.last);
          return request.url.path.endsWith('preferred')
              ? http.Response('missing', 410)
              : opened(aac, 'audio/mp4');
        }),
        isTrue);
    expect(requests, ['preferred', 'fallback']);
    expect(
        await _probe([adaptive.first], (_) async => http.Response('gone', 404)),
        isFalse);
    expect(
        await _probe(
            [adaptive.first],
            (_) async =>
                http.Response('busy', 503, headers: {'retry-after': '90'})),
        isNull);
    expect(
        await _probe([adaptive.first, _audio('unassessed', 'audio/unknown')],
            (_) async => http.Response('gone', 404)),
        isNull);
  });

  test('an unprobed ChocolateMoo Music manifest stays unknown', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const server = Server(url: 'https://yt.chocolatemoo53.com');
    final audio = AdaptiveFormat.fromJson({
      'url': '${server.url}/videoplayback/audio',
      'type': 'audio/mp4',
      'itag': '140',
      'bitrate': '128000',
    });
    final video = _song.copyWith(
      adaptiveFormats: [audio],
      hlsUrl: '${server.url}/api/manifest/hls_playlist/id/${_song.videoId}',
    );
    final requested = <Uri>[];
    Future<bool?> probe(Video detail,
            {MusicStreamingQuality quality = MusicStreamingQuality.auto,
            int status = 404}) =>
        probeMusicRenditions(detail, server,
            quality: quality,
            isCurrent: () => true,
            openClient: () => MockClient((request) async {
                  requested.add(request.url);
                  return status == 206
                      ? opened(aac, 'audio/mp4')
                      : http.Response('Unavailable', status);
                }));

    expect(await probe(video), isNull);
    expect(await probe(video, status: 410), isNull);
    expect(await probe(video, status: 206), isTrue);
    for (final status in [401, 403, 429]) {
      expect(await probe(video, status: status), isNull);
    }
    expect(
        await probe(
            video.copyWith(hlsUrl: 'https://unapproved.example/live.m3u8')),
        isFalse);
    expect(await probe(video.copyWith(isListed: false)), isFalse);
    expect(
        await probe(video, quality: MusicStreamingQuality.dataSaver), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(await probe(video), isFalse);
    expect(requested, hasLength(10));
    expect(requested, everyElement(Uri.parse(audio.url)));

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await probe(video.copyWith(adaptiveFormats: [])), isNull);
    expect(requested, hasLength(10));

    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    await database.upsertServer(server.copyWith(inUse: true));
    final policy = MusicRecommendationPlayability.installForTesting(database,
        respectStartupPriority: false,
        preflight: (candidate, _, current) => probe(candidate));
    expect(await policy.filter([video], toVideo: (candidate) => candidate),
        isEmpty);
    expect(policy.isKnownPlayable(video), isFalse);
    expect(policy.isKnownUnplayable(video), isFalse);
    expect(policy.canPreviewDiscovery(video, server.copyWith(inUse: true)),
        isTrue);
  });

  test('guest admission requires actual bytes for the selected recording',
      () async {
    final database = await SembastSqfDb.createInMemory();
    globals.db = database;
    addTearDown(database.close);
    const playable =
        Video(videoId: 'mnopqrstuvw', title: 'Confirmed', isListed: true);
    final probes = <String>[];
    final outcomes = {
      _song.videoId: http.Response('missing', 404),
      _other.videoId: http.Response('<html>Login required</html>', 200,
          headers: {'content-type': 'text/html'}),
      _third.videoId: http.Response('<html>Unknown opening</html>', 200,
          headers: {'content-type': 'audio/mp4'}),
      playable.videoId: opened(aac, 'audio/mp4'),
    };
    final policy = MusicRecommendationPlayability.installForTesting(database,
        respectStartupPriority: false, preflight: (song, _, current) {
      probes.add(song.videoId);
      // Metadata advertises a valid AAC rendition for every candidate.
      // Only the actual Range response establishes a usable opening.
      return _probe([_audio('about-to-open', 'audio/mp4')], (request) async {
        expect(request.headers['range'], 'bytes=0-65535');
        return outcomes[song.videoId]!;
      }, current: current);
    });
    var active = true;
    Future<Video?> resolve(Video song) => resolveSharedMusicQueueCandidate(song,
        playability: policy, isCurrent: () => active);
    expect(await resolve(_song), isNull);
    expect(await resolve(_other), isNull);
    expect(await resolve(_third), isNull);
    expect(await resolve(playable), same(playable));
    expect(await resolve(playable), same(playable));
    expect(probes, outcomes.keys);
    active = false;
    expect(await resolve(playable), isNull);
  });

  test('follows approved media redirects without sending instance headers',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final server =
        _primary.copyWith(mediaCompanionOrigins: ['https://edge.example']);
    final seen = <Uri>[];
    expect(
        await _probe([_audio('preferred', 'audio/mp4')], (request) async {
          seen.add(request.url);
          if (request.url.host == 'music.example') {
            expect(request.headers['x-instance-access'], 'sample-only');
            return http.Response('', 307, headers: {
              'location': 'https://edge.example/videoplayback/audio.m4a'
            });
          }
          expect(request.headers['x-instance-access'], isNull);
          expect(request.headers['cookie'], isNull);
          expect(request.headers['range'], 'bytes=0-65535');
          return opened(aac, 'audio/mp4');
        }, server: server),
        isTrue);
    expect(seen.map((uri) => uri.host), ['music.example', 'edge.example']);

    for (final destination in [
      '/login/audio.m4a',
      'https://unapproved.example/videoplayback/audio',
      'https://rr1.googlevideo.com/videoplayback/audio',
    ]) {
      var requests = 0;
      final result =
          await _probe([_audio('preferred', 'audio/mp4')], (_) async {
        requests++;
        return http.Response('', 307, headers: {'location': destination});
      }, server: server);
      expect(result, isNull);
      expect(requests, 1);
    }
  });

  test('a same-host redirect cannot leave the selected installation path',
      () async {
    final selected = _primary.copyWith(url: 'https://music.example/instance');
    final candidate = _audio('preferred', 'audio/mp4')
      ..url = 'https://music.example/instance/videoplayback/audio';
    var requests = 0;
    expect(
        await _probe([candidate], (request) async {
          requests++;
          expect(request.url.path, '/instance/videoplayback/audio');
          return http.Response('', 307,
              headers: {'location': '/different/videoplayback/audio'});
        }, server: selected),
        isNull);
    expect(requests, 1);
  });

  test('a slow full-track response can confirm its opening before EOF',
      () async {
    final client = _Trickle(aac);
    final result = await probeMusicRenditions(
      _song.copyWith(adaptiveFormats: [_audio('slow', 'audio/mp4')]),
      _primary,
      quality: MusicStreamingQuality.auto,
      isCurrent: () => true,
      openClient: () => client,
    );
    expect(result, isTrue);
    expect(client.closed, isTrue);
  });

  test('a chart can confirm decoded audio while a 200 response stays open',
      () async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final samples = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final bytes = call.arguments as Uint8List;
      samples.add(bytes.length);
      return listEquals(bytes, aac);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final client = _Trickle(aac);
    String? decoded;
    final result = await probeMusicRenditions(
      _song.copyWith(adaptiveFormats: [_audio('slow', 'audio/mp4')]),
      _primary,
      quality: MusicStreamingQuality.auto,
      isCurrent: () => true,
      openClient: () => client,
      onDecodedRendition: (url) => decoded = url,
    );
    expect(result, isTrue);
    expect(samples, [aac.length]);
    expect(decoded, endsWith('/slow'));
    expect(client.closed, isTrue);
  });

  test('a recognized 200 opening still requires successful chart decoding',
      () async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var attempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      attempts++;
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final result = await probeMusicRenditions(
      _song.copyWith(adaptiveFormats: [_audio('bad', 'audio/mp4')]),
      _primary,
      quality: MusicStreamingQuality.auto,
      isCurrent: () => true,
      openClient: () => MockClient((_) async => http.Response.bytes(aac, 200,
          headers: {'content-type': 'audio/mp4'})),
      onDecodedRendition: (_) => fail('No decoded audio'),
    );
    expect(result, isNull);
    expect(attempts, 1);
  });

  test('a partial 200 frame can finish after an inconclusive early decode',
      () async {
    const channel = MethodChannel('com.github.dvbeckwitt.videre/music_opening');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final client = _Trickle(aac.sublist(0, aac.length - 32));
    final attempts = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final bytes = call.arguments as Uint8List;
      attempts.add(bytes.length);
      if (attempts.length == 1) {
        client._body.add(aac.sublist(bytes.length));
        unawaited(client._body.close());
      }
      return listEquals(bytes, aac);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final result = await probeMusicRenditions(
      _song.copyWith(adaptiveFormats: [_audio('partial', 'audio/mp4')]),
      _primary,
      quality: MusicStreamingQuality.auto,
      isCurrent: () => true,
      openClient: () => client,
      onDecodedRendition: (_) {},
    );
    expect(result, isTrue);
    expect(attempts, [aac.length - 32, aac.length]);
  });

  test('a stalling response closes before the next rendition', () async {
    final slow = _Trickle();
    final next = MockClient((request) async {
      expect(slow.closed, isTrue);
      expect(request.url.path, '/videoplayback/next');
      return opened(aac, 'audio/mp4');
    });
    final clients = <http.Client>[slow, next].iterator;
    final format = _song.copyWith(adaptiveFormats: [
      _audio('slow', 'audio/mp4'),
      _audio('next', 'audio/mp4', bitrate: '64000'),
    ]);
    expect(
        await probeMusicRenditions(format, _primary,
            quality: MusicStreamingQuality.auto,
            isCurrent: () => true,
            openClient: () {
              expect(clients.moveNext(), isTrue);
              return clients.current;
            }),
        isTrue);
  });

  test('a revoked context cannot dispatch a redirect', () async {
    var alive = true;
    var requests = 0;
    final result = await _probe([_audio('preferred', 'audio/mp4')], (_) async {
      requests++;
      alive = false;
      return http.Response('', 307,
          headers: {'location': '/videoplayback/next'});
    }, current: () => alive);
    expect(result, isNull);
    expect(requests, 1);
  });

  test('a retired database discards an in-flight verification cleanly',
      () async {
    final database = await SembastSqfDb.createInMemory();
    await database.upsertServer(_primary);
    final began = Completer<void>();
    final reading = Completer<bool?>();
    final policy = MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) {
      began.complete();
      return reading.future;
    });
    final pending = policy.filter([_song], toVideo: (song) => song);
    await began.future;
    await database.close();
    reading.complete(true);
    expect(await pending, isEmpty);
    expect(policy.isKnownPlayable(_song), isFalse);
  });

  testWidgets('a metadata HTTP rejection withholds the recommendation cleanly',
      (tester) async {
    final database = (await tester.runAsync(() async {
      final owner = await SembastSqfDb.createInMemory();
      await owner.upsertServer(_primary);
      await owner.useServer(_primary);
      return owner;
    }))!;
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('Rejected', 400, request: request);
    });
    globals.db = database;
    globals.service = Service(httpClient: client);
    addTearDown(() async {
      client.close();
      await database.close();
    });
    final policy =
        MusicRecommendationPlayability.forProfile(database, database.profileId);
    expect(await policy.filter([_song], toVideo: (song) => song), isEmpty);
    expect(policy.isKnownUnplayable(_song), isFalse);
    expect(await policy.filter([_song], toVideo: (song) => song), isEmpty);
    expect(requests, [
      Uri.parse('${_primary.url}/api/v1/videos/${_song.videoId}?local=true')
    ]);
  });

  group('discovery metadata deadline', () {
    late SembastSqfDb database;
    late Service previous;
    late _GenreMetadata api;
    late Completer<void> pending;
    late Completer<void> dispatched;
    late Completer<void> cancelled;
    late DateTime now;
    late MusicRecommendationPlayability policy;

    setUp(() async {
      database = await SembastSqfDb.createInMemory();
      await database.upsertServer(_primary);
      globals.db = database;
      previous = globals.service;
      pending = Completer<void>();
      dispatched = Completer<void>();
      cancelled = Completer<void>();
      now = DateTime.utc(2026);
      policy = MusicRecommendationPlayability.installForTesting(database,
          primary: _primary, preflight: null, clock: () => now);
      globals.service = api = _GenreMetadata()
        ..pending = pending
        ..onRead = () {
          if (!dispatched.isCompleted) {
            dispatched.complete();
            HttpRequestCancellation.current!.onCancel(cancelled.complete);
          }
        };
    });
    tearDown(() async {
      if (!pending.isCompleted) pending.complete();
      globals.service = previous;
      await database.close();
    });

    List<String> serveIncompleteDetails({Future<void>? gate}) {
      final paths = <String>[];
      final client = MockClient((request) async {
        paths.add(request.url.path);
        if (gate != null) await gate;
        final id = request.url.pathSegments.last;
        return http.Response(
            '{"videoId":"$id","isListed":true,"genre":"",'
            '"lengthSeconds":0,"formatStreams":[],"adaptiveFormats":[],'
            '"dashUrl":"${_primary.url}/api/manifest/dash/id/$id"}',
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      globals.service = Service(httpClient: client);
      return paths;
    }

    test('a slow visible lookup keeps the discovery probe deadline', () async {
      await database.useServer(_primary);
      final row = _song.copyWith(
          musicMetadata:
              const MusicMetadata(title: 'Reference', artist: 'Artist'));
      var reads = 0;
      final client = MockClient((request) async {
        reads++;
        if (!dispatched.isCompleted) dispatched.complete();
        await pending.future;
        return http.Response(
            '{"videoId":"${row.videoId}","isListed":true,'
            '"title":"Late Shift (DJ Set)","adaptiveFormats":['
            '{"itag":140,"type":"audio/mp4","url":"/videoplayback?part=1"}]}',
            200,
            request: request,
            headers: {'content-type': 'application/json'});
      });
      globals.service = Service(httpClient: client);
      try {
        final preload =
            globals.service.preloadMusicMetadata(row, isCurrent: () => true);
        await Future.any([dispatched.future, preload]);
        expect(reads, 1);
        final check = policy.filter([row], discovery: true, toVideo: (v) => v);
        await Future<void>.delayed(const Duration(milliseconds: 1300));
        final inconclusive = policy.hasInconclusiveEvidence(row);
        pending.complete();
        await preload;
        await check;
        expect(inconclusive, isFalse);
        expect(policy.isCollectionUpload(row), isTrue);
        expect(reads, 1);
      } finally {
        globals.service.clearSessionCaches();
        client.close();
      }
    });

    test(
        'incomplete public Music details defer discovery without opening audio',
        () async {
      final paths = serveIncompleteDetails();
      var openings = 0;
      await HttpOverrides.runZoned(() async {
        Future<List<Video>> check() =>
            policy.filter([_song], discovery: true, toVideo: (v) => v);
        expect(await check(), isEmpty);
        expect(policy.hasInconclusiveEvidence(_song), isTrue);
        expect(policy.isKnownUnplayable(_song), isFalse);
        expect(policy.remainingMetadataBackoff(_song),
            MusicRecommendationPlayability.unknownLifetime);
        expect(await check(), isEmpty);
      }, createHttpClient: (_) {
        openings++;
        throw const SocketException('Unexpected audio opening');
      });
      expect(paths, ['/api/v1/videos/${_song.videoId}']);
      expect(openings, 0);
    });

    testWidgets(
        'incomplete Music details from replaced rows cannot stop the grid',
        (tester) async {
      final gate = Completer<void>();
      final paths = serveIncompleteDetails(gate: gate.future);
      final queue = MusicDiscoveryChecks(policy, () => true, (_) {});
      try {
        queue.update(const [_song, _other], catalogBusy: false);
        await tester.pump();
        expect(paths, hasLength(2));
        queue.update(const [_third], catalogBusy: false);
        gate.complete();
        await tester.pump();
        expect(paths, hasLength(3));
        expect(queue.incompleteMetadata, isFalse);
        expect(policy.hasInconclusiveEvidence(_third), isTrue);
      } finally {
        queue.cancel();
        globals.service.clearSessionCaches();
      }
    });

    for (final error in [
      null,
      TimeoutException('Metadata read timed out'),
      InvidiousServiceError('Server error', statusCode: 500),
    ]) {
      testWidgets(
          'incomplete Music discovery queue with ${error ?? 'DASH only'}',
          (tester) async {
        final songs =
            List.generate(8, (i) => _song.copyWith(videoId: 'abcdefghij$i'));
        final paths = error == null ? serveIncompleteDetails() : null;
        if (error != null) api.onRead = () => throw error;
        final queue = MusicDiscoveryChecks(policy, () => true, (_) {});
        try {
          queue.update(songs, catalogBusy: false);
          await tester.pump();
          expect(queue.incompleteMetadata, error == null);
          if (paths == null) {
            expect(api.reads, greaterThanOrEqualTo(3));
            return;
          }
          final count = paths.length;
          expect(count, inInclusiveRange(3, 4));
          expect(paths.toSet(), hasLength(count));
          queue.update(songs.reversed, catalogBusy: false);
          await tester.pump();
          expect(paths, hasLength(count));
          expect(queue.checking(songs.last.videoId), isFalse);
        } finally {
          queue.cancel();
          globals.service.clearSessionCaches();
        }
      });
    }

    for (final (condition, detail) in [
      ('private', _song.copyWith(isListed: false)),
      ('filtered', _song.copyWith(filtered: true)),
      ('wrong ID', _other),
    ]) {
      test('incomplete Music details stay excluded when $condition', () async {
        api.detail = detail.copyWith(
            lengthSeconds: 0,
            genre: '',
            formatStreams: const [],
            adaptiveFormats: const [],
            dashUrl: '${_primary.url}/api/manifest/dash/id/${detail.videoId}');
        pending.complete();
        expect(await policy.filter([_song], discovery: true, toVideo: (v) => v),
            isEmpty);
        expect(api.reads, 1);
        expect(policy.isKnownUnplayable(_song), isTrue);
        expect(policy.hasInconclusiveEvidence(_song), isFalse);
        expect(policy.remainingMetadataBackoff(_song), isNull);
      });
    }

    for (final (error, retryable) in [
      (TimeoutException('Metadata read timed out'), true),
      (InvidiousServiceError('Server error', statusCode: 500), true),
      (InvidiousServiceError('Denied', statusCode: 403), false),
      (InvidiousServiceError('Limited', statusCode: 429), false),
    ]) {
      test('only isolated metadata errors expose a backoff: $error', () async {
        api.onRead = () => throw error;
        await policy.filter([_song], discovery: true, toVideo: (v) => v);
        now = now.add(const Duration(seconds: 1));
        expect(
            policy.remainingMetadataBackoff(_song),
            retryable
                ? MusicRecommendationPlayability.unknownLifetime -
                    const Duration(seconds: 1)
                : null);
        expect(policy.remainingMetadataBackoff(_other), isNull);
        policy.recordPlayback(_song, BackendPlayback(_primary),
            MusicPlayabilityOutcome.unavailable);
        expect(policy.remainingMetadataBackoff(_song), isNull);
      });
    }

    test('a late probe deadline leaves the scheduled shelf retry eligible',
        () async {
      void Function()? expireProbe;
      Future<List<Video>> check() =>
          policy.filter([_song], discovery: true, toVideo: (v) => v);
      final first = runZoned(check, zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
        if (duration == const Duration(seconds: 5) && expireProbe == null) {
          final timer = parent.createTimer(zone, duration, () {});
          expireProbe = zone.bindCallback(() {
            timer.cancel();
            callback();
          });
          return timer;
        }
        return parent.createTimer(zone, duration, callback);
      }));
      await dispatched.future;
      expect(await first, isEmpty);
      final retryAt = now.add(MusicRecommendationPlayability.unknownLifetime);
      now = now.add(const Duration(milliseconds: 250));
      expireProbe!();
      await cancelled.future;
      pending.complete();
      await Future<void>.delayed(Duration.zero);
      expect(await check(), isEmpty);
      expect(api.reads, 1);
      now = retryAt;
      await check();
      expect(api.reads, 2);
    });

    for (final ordinary in [false, true]) {
      test('another shelf reuses the timeout, ordinary=$ordinary', () async {
        Future<List<Video>> check({bool discovery = true}) =>
            policy.filter([_song], discovery: discovery, toVideo: (v) => v);
        final first = check();
        await dispatched.future;
        expect(api.reads, 1);
        expect(await first, isEmpty);
        await cancelled.future;
        pending.complete();
        await Future<void>.delayed(Duration.zero);
        expect(await check(), isEmpty);
        expect(api.reads, 1);
        expect(policy.hasInconclusiveEvidence(_song), isTrue);
        expect(policy.remainingMetadataBackoff(_song),
            MusicRecommendationPlayability.unknownLifetime);
        expect(policy.isKnownUnplayable(_song), isFalse);
        if (!ordinary) {
          now = now.add(MusicRecommendationPlayability.unknownLifetime);
          expect(policy.hasInconclusiveEvidence(_song), isFalse);
          expect(policy.remainingMetadataBackoff(_song), isNull);
        }
        await check(discovery: !ordinary);
        expect(api.reads, 2);
      });
    }

    for (final interruption in [
      'cancel',
      'retire',
      'playback',
      'join',
      'decoder'
    ]) {
      test('does not retain an interrupted read: $interruption', () async {
        final cancel = HttpRequestCancellation();
        var current = true;
        final first = cancel.run(() => policy.filter([_song],
            toVideo: (v) => v, discovery: true, isCurrent: () => current));
        await dispatched.future;
        expect(api.reads, 1);
        Future<List<Video>>? waiter;
        switch (interruption) {
          case 'cancel':
            cancel.cancel();
          case 'retire':
            current = false;
          case 'playback':
            MusicStartupPriority.begin(policy, _song);
          case 'join':
            waiter = policy.filter([_song], toVideo: (v) => v);
          case 'decoder':
            policy.recordPlayback(_song, BackendPlayback(_primary),
                MusicPlayabilityOutcome.played);
        }
        await Future<void>.delayed(Duration.zero);
        try {
          await first;
          await waiter;
          await cancelled.future;
          expect(policy.hasInconclusiveEvidence(_song), isFalse);
          expect(policy.remainingMetadataBackoff(_song), isNull);
          expect(policy.isKnownPlayable(_song), interruption == 'decoder');
          expect(api.reads, 1);
        } finally {
          if (interruption == 'playback') {
            MusicStartupPriority.end(policy, _song);
          }
          pending.complete();
          await Future<void>.delayed(Duration.zero);
        }
      });
    }
  });

  for (final (first, second, retire) in [
    (503, 403, false),
    (403, 503, false),
    (503, 500, false),
    (503, 503, false),
    (503, null, false),
    (503, 403, true),
  ]) {
    test(
        'parallel discovery metadata $first then ${second ?? 'timeout'} (switch account: $retire)',
        () async {
      final database = await SembastSqfDb.createInMemory();
      await database.upsertServer(_primary);
      await database.useServer(_primary);
      final previousService = globals.service;
      final bothStarted = Completer<void>();
      final responses = <Completer<int>>[];
      final client = MockClient((request) async {
        final reply = Completer<int>();
        responses.add(reply);
        if (responses.length == 2) bothStarted.complete();
        return http.Response('{"error":"Unavailable"}', await reply.future,
            request: request);
      });
      globals.db = database;
      globals.service = Service(httpClient: client);
      addTearDown(() async {
        globals.service = previousService;
        client.close();
        await database.close();
      });
      final policy = MusicRecommendationPlayability.forProfile(
          database, database.profileId);
      final route = policy.routeFailureRevision;
      final checks = Future.wait([
        for (final song in [_song, _other])
          policy.filter([song],
              toVideo: (v) => v,
              discovery: true,
              isCurrent: () => policy.routeFailureRevision == route)
      ]);
      await bothStarted.future;
      responses.first.complete(first);
      await Future<void>.delayed(Duration.zero);
      if (retire) {
        await database
            .useServer(const Server(id: 'other', url: 'https://other.example'));
      }
      if (second != null) responses.last.complete(second);
      await checks;
      if (second == null) {
        responses.last.complete(403);
        await Future<void>.delayed(Duration.zero);
      }
      expect(policy.routeFailureRevision, retire ? route : route + 1);
      expect(policy.routeFailureTransient, second == 500 || second == null);
      if (first == 503 && second == 503) {
        expect(policy.routeFailureRetryAfter, greaterThan(Duration.zero));
      }
      expect(responses, hasLength(2));
    });
  }

  for (final join in ['none', 'ordinary', 'discovery']) {
    test('collection metadata skips only discovery openings (waiter: $join)',
        () async {
      final database = await SembastSqfDb.createInMemory();
      await database.upsertServer(_primary);
      final previousService = globals.service;
      globals.db = database;
      final api = _GenreMetadata()
        ..detail = _song.copyWith(
            title: 'Late Shift (DJ Set)',
            adaptiveFormats: [_audio('sample', 'audio/mp4')])
        ..pending = Completer<void>();
      globals.service = api;
      addTearDown(() async {
        globals.service = previousService;
        await database.close();
      });
      var now = DateTime.utc(2026);
      final policy = MusicRecommendationPlayability.installForTesting(database,
          preflight: null, primary: _primary, clock: () => now);
      var openings = 0;
      await HttpOverrides.runZoned(() async {
        final started = Completer<void>();
        final discovery = policy.filter([_song],
            toVideo: (v) => v,
            discovery: true,
            onProbeConsidered: (_) => started.complete());
        await started.future;
        final joined = Completer<void>();
        Future<Video?> ordinary() => policy.pickPreferred([_song],
            toVideo: (v) => v,
            isCurrent: () => true,
            maximumUnknownProbes: 1,
            onProbeConsidered: (_) => joined.complete());
        final waiter = switch (join) {
          'ordinary' => ordinary(),
          'discovery' => policy.filter([_song],
              toVideo: (v) => v,
              discovery: true,
              onProbeConsidered: (_) => joined.complete()),
          _ => null,
        };
        if (waiter != null) await joined.future;
        api.pending!.complete();
        await discovery;
        await waiter;
        expect(openings, join == 'ordinary' ? 1 : 0);
        expect(policy.isCollectionUpload(_song), isTrue);
        expect(policy.isKnownUnplayable(_song), isFalse);
        expect(policy.isKnownPlayable(_song), isFalse);
        await policy.filter([_song], toVideo: (v) => v, discovery: true);
        expect(api.reads, 1);
        if (join == 'discovery') {
          now = now.add(const Duration(minutes: 9));
          expect(policy.isCollectionUpload(_song), isFalse);
          await policy.filter([_song], toVideo: (v) => v, discovery: true);
          expect(api.reads, 2);
          expect(openings, 0);
          expect(policy.isCollectionUpload(_song), isTrue);
          await database.useServer(
              const Server(id: 'other', url: 'https://other.example'));
          expect(policy.isCollectionUpload(_song), isFalse);
          return;
        }
        if (waiter == null) await ordinary();
        expect(openings, 1);
        expect(api.reads, join == 'ordinary' ? 1 : 2);
        expect(policy.isCollectionUpload(_song), isTrue);
      }, createHttpClient: (_) {
        openings++;
        throw const SocketException(
            'Synthetic opening stopped before transport');
      });
    });
  }

  for (final (startup, discovery) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
        'waiting for ${startup ? 'selected playback' : 'a probe slot'} does not report a metadata timeout (discovery=$discovery)',
        () async {
      final database = await SembastSqfDb.createInMemory();
      await database.upsertServer(_primary);
      final previousService = globals.service;
      final occupied = Completer<void>();
      final reading = Completer<void>();
      final api = _GenreMetadata()..pending = occupied;
      globals.db = database;
      globals.service = api;
      addTearDown(() async {
        globals.service = previousService;
        await database.close();
      });
      final policy = MusicRecommendationPlayability.installForTesting(database,
          preflight: null, primary: _primary);
      final playback = Object();
      Future<List<Video>>? existing;
      if (startup) {
        MusicStartupPriority.begin(policy, playback);
        addTearDown(() => MusicStartupPriority.end(policy, playback));
      } else {
        final bothStarted = Completer<void>();
        existing = policy.filter([_song, _other],
            toVideo: (v) => v,
            onProbeConsidered: (id) {
              if (id == _other.videoId) bothStarted.complete();
            });
        await bothStarted.future;
      }
      var failures = 0;
      final expired = Completer<void>();
      final queued = policy.filter([_third],
          discovery: discovery,
          toVideo: (v) => v,
          onMetadataServerError: () => failures++);
      try {
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(api.reads, startup ? 0 : 2);
        api
          ..pending = reading
          ..onRead =
              () => HttpRequestCancellation.current!.onCancel(expired.complete);
        if (startup) MusicStartupPriority.end(policy, playback);
        occupied.complete();
        await existing;
        expect(await queued, isEmpty);
        expect(api.reads, startup ? 1 : 3);
        expect(failures, 0);
        await expired.future;
        expect(policy.hasInconclusiveEvidence(_third), isFalse);
      } finally {
        if (!occupied.isCompleted) occupied.complete();
        reading.complete();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }

  test('genre collection proof refreshes from matching full details', () async {
    final database = await SembastSqfDb.createInMemory();
    await database.upsertServer(_primary);
    final previousService = globals.service;
    globals.db = database;
    final api = _GenreMetadata();
    globals.service = api;
    addTearDown(() async {
      globals.service = previousService;
      await database.close();
    });
    final policy =
        MusicRecommendationPlayability.forProfile(database, database.profileId);
    Future<Video?> refresh() => policy.pickPreferred([_song],
        toVideo: (v) => v, isCurrent: () => true, retryFailedProbes: true);
    api.detail = _song.copyWith(title: 'Late Shift (DJ Set)');
    await refresh();
    expect(api.reads, 1);
    expect(policy.isCollectionUpload(_song), isTrue);
    policy.recordPlayback(
        _song, BackendPlayback(_primary), MusicPlayabilityOutcome.played);
    expect(await refresh(), _song);
    expect(api.reads, 1);
    expect(policy.isCollectionUpload(_song), isTrue);
    await database.setMusicHistoryRecordingPaused(true);
    api.detail = _song;
    await refresh();
    expect(api.reads, 2);
    expect(policy.isCollectionUpload(_song), isFalse);
    api.detail = _other.copyWith(title: 'Another DJ Set');
    await refresh();
    expect(api.reads, 3);
    expect(policy.isCollectionUpload(_song), isFalse);
  });

  group('recommendation evidence', () {
    late SembastSqfDb database;
    late DateTime clock;
    late MusicRecommendationPlayability policy;
    late MusicRecommendationPreflight preflight;

    setUp(() async {
      database = await SembastSqfDb.createInMemory();
      await database.upsertServer(_primary);
      await NetworkProxy.instance
          .initialize(saved: '{}', configureNative: false);
      clock = DateTime.utc(2026, 12, 14);
      policy = MusicRecommendationPlayability.installForTesting(database,
          preflight: (candidate, server, current) =>
              preflight(candidate, server, current),
          clock: () => clock);
    });
    tearDown(() async => database.close());

    Future<List<Video>> filter(List<Video> candidates) =>
        policy.filter(candidates, toVideo: (candidate) => candidate);

    for (final fromPlayback in [false, true]) {
      test(
          'genre collection proof survives later openings (playback: $fromPlayback)',
          () async {
        var reads = 0;
        preflight = (_, __, ___) async {
          reads++;
          return true;
        };
        final route = BackendPlayback(_primary);
        final detail = _song.copyWith(
            lengthSeconds: 3900,
            description: 'Tracklist:\n0:00 Opening\n4:00 Eastbound');
        if (fromPlayback) {
          policy.recordPlayback(detail, route, MusicPlayabilityOutcome.played);
        } else {
          expect(
              await policy.verifyPreparedOpening(detail, route,
                  isCurrent: () => true),
              isTrue);
        }
        expect(policy.isCollectionUpload(_song), isTrue);
        expect(policy.isCollectionUpload(_other), isFalse);
        expect(
            policy.isCollectionUpload(_song.copyWith(
                watchSource: WatchVideoAccount.fromServer(
                    _primary.copyWith(id: 'another-account')))),
            isFalse);
        expect(
            await policy.verifyPreparedOpening(_song, route,
                isCurrent: () => true),
            isTrue);
        expect(policy.isCollectionUpload(_song), isTrue);
        policy.recordPlayback(_song, route, MusicPlayabilityOutcome.played);
        clock = clock.add(const Duration(minutes: 9));
        expect(policy.isCollectionUpload(_song), isTrue);
        final before = reads;
        expect(await filter([_song]), [_song]);
        expect(reads, before);

        final profile = database.profileId;
        final otherProfile = await database.createProfile('Another listener');
        await database.useProfile(otherProfile.id);
        final otherPolicy = MusicRecommendationPlayability.forProfile(
            database, otherProfile.id);
        expect(await otherPolicy.filter([_song], toVideo: (v) => v), [_song]);
        expect(otherPolicy.isCollectionUpload(_song), isFalse);
        expect(policy.isCollectionUpload(_song), isFalse);
        await database.useProfile(profile);
        expect(policy.isCollectionUpload(_song), isTrue);

        clock = clock.add(const Duration(hours: 6));
        expect(policy.isCollectionUpload(_song), isFalse);
        expect(await filter([_song]), [_song]);
        expect(policy.isCollectionUpload(_song), isFalse);
      });
    }

    test('caches exact confirmed routes but keeps unknown out of queue denial',
        () async {
      var reads = 0;
      preflight = (candidate, server, current) async {
        expect(server.accountId, _primary.accountId);
        reads++;
        return candidate == _song ? true : null;
      };
      expect(await filter([_song, _other]), [_song]);
      expect(policy.isKnownPlayable(_song), isTrue);
      expect(policy.isKnownPlayable(_other), isFalse);
      expect(policy.isKnownUnplayable(_other), isFalse);
      expect(policy.hasInconclusiveEvidence(_song), isFalse);
      expect(policy.hasInconclusiveEvidence(_other), isTrue);
      expect(policy.remainingMetadataBackoff(_other), isNull);
      expect(policy.hasInconclusiveEvidence(_third), isFalse);
      expect(await filter([_song, _other]), [_song]);
      expect(reads, 2);
      clock = clock.add(MusicRecommendationPlayability.unknownLifetime);
      expect(policy.hasInconclusiveEvidence(_other), isFalse);

      await NetworkProxy.instance
          .initialize(saved: '{}', configureNative: false);
      expect(policy.isKnownPlayable(_song), isFalse);
      expect(await filter([_song]), [_song]);
      expect(reads, 3);
    });

    test('known shelves convert once and recheck admission on each projection',
        () async {
      preflight = (video, _, __) async => video.videoId == _song.videoId;
      expect(await filter([_song, _other]), [_song]);
      final rows = [
        _song.copyWith(downloadPlaybackOnly: true),
        _other,
        _song,
        _third
      ];
      for (final prefer in [false, true]) {
        final converted = <Video>[];
        expect(
            policy.knownPlayable(rows, toVideo: (song) {
              converted.add(song);
              return song;
            }, preferEquivalentVersions: prefer),
            [_song]);
        expect(converted, rows);
      }
      await database.saveSetting(SettingsValue(musicStreamingQualitySettingName,
          MusicStreamingQuality.dataSaver.name));
      for (final prefer in [false, true]) {
        expect(
            policy.knownPlayable(rows,
                toVideo: (song) => song, preferEquivalentVersions: prefer),
            isEmpty);
      }
    });

    test('For You removes collections from cached and partial song suggestions',
        () async {
      preflight = (_, __, ___) async => true;
      final single = _song.copyWith(
          title: 'Harbor',
          author: 'Maple Circuit - Topic',
          authorId: 'UC0123456789012345678901',
          genre: 'Music',
          lengthSeconds: 248,
          musicMetadata:
              const MusicMetadata(title: 'Harbor', artist: 'Maple Circuit'));
      final cached = single.copyWith(videoId: _other.videoId);
      final labelled = _third.copyWith(title: 'Overnight DJ Set');
      await filter([single]);
      policy.recordPlayback(
          cached.copyWith(description: 'Tracklist:\n0:00 North\n1:40 West'),
          BackendPlayback(_primary),
          MusicPlayabilityOutcome.played);
      final rows = [cached, labelled, single];
      for (final route in [_primary, null]) {
        for (final familiar in [
          <Video>[],
          [cached]
        ]) {
          expect(
              policy.discoveryCandidates(rows,
                  previewOn: route, familiar: familiar, toVideo: (v) => v),
              [single]);
        }
      }
      expect(policy.excludedFromDiscovery(cached), isTrue);
      expect(policy.excludedFromDiscovery(labelled), isTrue);
      expect(policy.excludedFromDiscovery(single), isFalse);
      expect(await filter(rows), rows);
      clock = clock.add(const Duration(hours: 6));
      expect(policy.canPreviewDiscovery(cached, _primary), isTrue);
      expect(policy.canPreviewDiscovery(labelled, _primary), isFalse);
    });

    test('Discover rechecks quality, expiry and history before hiding copies',
        () async {
      preflight = (_, __, ___) async => true;
      const row = Video(
          videoId: 'recording01',
          title: 'Harbor',
          author: 'Maple Circuit - Topic',
          authorId: 'UC0123456789012345678901',
          isListed: true,
          genre: 'Music',
          lengthSeconds: 188,
          musicMetadata: MusicMetadata(
              title: 'Harbor', artist: 'Maple Circuit', album: 'Sessions'));
      final played = row.copyWith(videoId: 'recording02');
      final route = BackendPlayback(_primary);
      void record() {
        policy.recordPlayback(played, route, MusicPlayabilityOutcome.played);
        policy.recordPlayback(
            _other, route, MusicPlayabilityOutcome.decoderFailure);
      }

      final tracks = [row, _song, _other, _third];
      List<Video> previews() {
        final converted = <Video>[];
        final visible = policy.discoveryCandidates(tracks,
            previewOn: _primary, familiar: [played], toVideo: (video) {
          converted.add(video);
          return video;
        });
        expect(converted, unorderedEquals([...tracks, played]));
        return visible;
      }

      await filter([_song]);
      record();
      expect(previews(), [_song, _third]);
      expect(
          policy.discoveryCandidates(tracks,
              previewOn: null, familiar: [played], toVideo: (video) => video),
          [_song, _other, _third]);
      await database.saveSetting(SettingsValue(musicStreamingQualitySettingName,
          MusicStreamingQuality.dataSaver.name));
      expect(previews(), tracks);
      record();
      expect(previews(), [_song, _third]);
      clock = clock.add(const Duration(minutes: 3));
      expect(previews(), [_song, _other, _third]);
      await database.setMusicHistoryRecordingPaused(true);
      expect(previews(), tracks);
      await database.setMusicHistoryRecordingPaused(false);
      expect(previews(), tracks);
    });

    test('prefers native progress within the same recording and visible order',
        () async {
      const artist = 'UC0123456789012345678901';
      const recording = Video(
          videoId: 'recording01',
          title: 'Song',
          author: 'Artist - Topic',
          authorId: artist,
          genre: 'Music',
          lengthSeconds: 180,
          isListed: true,
          musicMetadata: MusicMetadata(
              title: 'Song',
              album: 'Album',
              artist: 'Artist',
              artistCredits: [MusicArtistCredit(name: 'Artist', id: artist)]));
      final confirmed = recording.copyWith(
          videoId: 'recording02', title: 'Artist – Song (Official Audio)');
      final live = recording.copyWith(
          videoId: 'recording03',
          title: 'Song (Live)',
          musicMetadata:
              const MusicMetadata(title: 'Song (Live)', artist: 'Artist'));
      final ambiguous = recording.copyWith(
          videoId: 'recording04',
          authorId: 'UC1123456789012345678901',
          musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
      final otherEdition = recording.copyWith(
          videoId: 'recording05',
          musicMetadata: const MusicMetadata(
              title: 'Song',
              artist: 'Artist',
              album: 'Another release',
              artistCredits: [MusicArtistCredit(name: 'Artist', id: artist)]));
      final attempted = <String>[];
      preflight = (candidate, _, __) async {
        attempted.add(candidate.videoId);
        return true;
      };
      await filter([recording, _other]);
      final route = BackendPlayback(_primary);
      policy.recordPlayback(confirmed, route, MusicPlayabilityOutcome.played);
      for (final independent in [live, ambiguous, otherEdition]) {
        policy.recordPlayback(
            independent, route, MusicPlayabilityOutcome.played);
      }
      final candidates = [
        recording,
        _other,
        live,
        ambiguous,
        otherEdition,
        confirmed
      ];
      expect(
          policy.knownPlayable(candidates,
              toVideo: (song) => song, preferEquivalentVersions: true),
          [confirmed, _other, live, ambiguous, otherEdition]);
      expect(
          await policy.pickPreferred([recording, confirmed],
              toVideo: (song) => song, isCurrent: () => true),
          confirmed);
      expect(attempted, [recording.videoId, _other.videoId]);
      expect(policy.preferenceFor(recording, route),
          MusicPlayabilityPreference.verifiedOpening);
      expect(policy.preferenceFor(confirmed, route),
          MusicPlayabilityPreference.played);

      policy.recordPlayback(
          confirmed, route, MusicPlayabilityOutcome.decoderFailure);
      expect(
          await policy.pickPreferred([confirmed, recording],
              toVideo: (song) => song, isCurrent: () => true),
          recording);
      expect(attempted, [recording.videoId, _other.videoId]);
    });

    test('initial evidence cannot move to another quality or account',
        () async {
      final attempted = <String>[];
      preflight = (candidate, _, __) async {
        attempted.add(candidate.videoId);
        return candidate == _song;
      };
      final firstRoute = BackendPlayback(_primary);
      policy.recordPlayback(_other, firstRoute, MusicPlayabilityOutcome.played);
      Future<Video?> pick() => policy.pickPreferred([_other, _song],
          toVideo: (song) => song, isCurrent: () => true);
      expect(await pick(), _other);
      expect(attempted, isEmpty);
      await database.saveSetting(SettingsValue(musicStreamingQualitySettingName,
          MusicStreamingQuality.dataSaver.name));
      expect(await pick(), _song);
      expect(attempted, [_other.videoId, _song.videoId]);
      policy.recordPlayback(_other, firstRoute, MusicPlayabilityOutcome.played);
      expect(await pick(), _other);

      final replacement =
          _primary.copyWith(id: 'another-account', inUse: false);
      await database.upsertServer(replacement);
      await database.useServer(replacement);
      expect(await pick(), _song);
      expect(attempted,
          [_other.videoId, _song.videoId, _other.videoId, _song.videoId]);
    });

    test('terminal decoder result wins over an in-flight proof and expires',
        () async {
      final began = Completer<void>();
      final pending = Completer<bool?>();
      preflight = (_, __, ___) {
        began.complete();
        return pending.future;
      };
      final loading = filter([_song]);
      await began.future;
      final route = BackendPlayback(_primary);
      policy.recordPlayback(
          _song, route, MusicPlayabilityOutcome.decoderFailure);
      pending.complete(true);
      expect(await loading, isEmpty);
      expect(policy.isKnownUnplayable(_song), isTrue);
      expect(policy.isKnownUnplayable(_other), isFalse);
      expect(await filter([_song]), isEmpty);

      clock = clock.add(const Duration(minutes: 2));
      expect(policy.isKnownUnplayable(_song), isFalse);
      preflight = (_, __, ___) async => true;
      expect(await filter([_song]), [_song]);
      policy.recordPlayback(_song, route, MusicPlayabilityOutcome.unavailable);
      expect(policy.isKnownUnplayable(_song), isTrue);
      policy.recordPlayback(_song, route, MusicPlayabilityOutcome.played);
      expect(policy.isKnownPlayable(_song), isTrue);
    });

    test('a retry waits for a cancelled opening without spending its probe',
        () async {
      final started = Completer<void>();
      final held = Completer<bool?>();
      final retryStarted = Completer<void>();
      final ids = <String>[];
      preflight = (candidate, _, __) {
        ids.add(candidate.videoId);
        if (ids.length == 1) {
          started.complete();
          return held.future;
        }
        if (candidate == _other) retryStarted.complete();
        return Future.value(true);
      };
      final owner = HttpRequestCancellation();
      final stale = owner.run(() => policy.filter([_song],
          toVideo: (v) => v, isCurrent: () => !owner.isCancelled));
      await started.future;
      owner.cancel();
      final retried = filter([_song, _other]);
      await retryStarted.future;
      held.complete(false);
      expect(await stale, isEmpty);
      expect(await retried, [_song, _other]);
      expect(ids, [_song.videoId, _other.videoId, _song.videoId]);
    });

    test('concurrent shelves share a recording and wait for unrelated slots',
        () async {
      final first = Completer<bool?>();
      final second = Completer<bool?>();
      final began = Completer<void>();
      final ids = <String>[];
      preflight = (candidate, server, current) {
        ids.add(candidate.videoId);
        if (ids.length == 2) began.complete();
        return candidate == _song
            ? first.future
            : candidate == _other
                ? second.future
                : Future.value(true);
      };
      final one = filter([_song, _other]);
      await began.future;
      final two = filter([_song]);
      final three = filter([_third]);
      first.complete(true);
      second.complete(true);
      expect(await one, [_song, _other]);
      expect(await two, [_song]);
      expect(await three, [_third]);
      expect(ids, [_song.videoId, _other.videoId, _third.videoId]);
    });

    test('bound cards stay on their account and retire after a profile change',
        () async {
      preflight = (_, __, ___) async => true;
      final own =
          _song.copyWith(watchSource: WatchVideoAccount.fromServer(_primary));
      final foreign = _other.copyWith(
          watchSource: WatchVideoAccount.fromServer(
              _primary.copyWith(id: 'another', url: 'https://other.example')));
      expect(await filter([own, foreign]), [own]);
      final otherProfile = await database.createProfile('Other listener');
      await database.useProfile(otherProfile.id);
      expect(policy.isKnownPlayable(own), isFalse);
      expect(await filter([own]), isEmpty);
    });

    test('background verification waits for the selected decoder', () async {
      final owner = Object();
      final starting = Object();
      MusicStartupPriority.begin(owner, starting);
      addTearDown(() => MusicStartupPriority.end(owner, starting));
      var reads = 0;
      preflight = (_, __, ___) async {
        reads++;
        return true;
      };
      final loading = filter([_song]);
      await Future<void>.delayed(Duration.zero);
      expect(reads, 0);
      MusicStartupPriority.end(owner, starting);
      expect(await loading, [_song]);
      expect(reads, 1);
    });

    test(
        'pausing history retains prior preflight but drops decoder-only evidence',
        () async {
      preflight = (_, __, ___) async => true;
      expect(await filter([_song]), [_song]);
      final route = BackendPlayback(_primary);
      policy.recordPlayback(_other, route, MusicPlayabilityOutcome.played);
      expect(policy.isKnownPlayable(_other), isTrue);
      await database.setMusicHistoryRecordingPaused(true);
      expect(policy.isKnownPlayable(_song), isTrue);
      expect(policy.isKnownPlayable(_other), isFalse);
    });

    test('keeps catalog checks available while Music history is paused',
        () async {
      await database.setMusicHistoryRecordingPaused(true);
      preflight = (_, __, ___) async => true;
      expect(await filter([_song]), [_song]);
      policy.recordPlayback(_song, BackendPlayback(_primary),
          MusicPlayabilityOutcome.decoderFailure);
      expect(policy.isKnownPlayable(_song), isTrue);
    });
  });
}
