import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/hls/hls_parser/exception.dart';
import 'package:river_player/src/hls/hls_parser/hls_master_playlist.dart';
import 'package:river_player/src/hls/hls_parser/hls_media_playlist.dart';
import 'package:river_player/src/hls/hls_parser/hls_playlist_parser.dart';
import 'package:river_player/src/hls/hls_parser/util.dart';
import 'package:river_player/src/video_player/method_channel_video_player.dart';
import 'package:river_player/src/video_player/video_player.dart'
    show VideoPlayerController;

class _DelayedSeekPlatform extends VideoPlayerPlatform {
  final streams = <int, StreamController<VideoEvent>>{};
  final commands = <String>[];
  final defaults = <String>[];
  final disposedTextures = <int?>[];
  final sources = <({int textureId, DataSource source})>[];
  final trackChanges = <({int? textureId, int? height, int sourceCount})>[];
  Completer<void>? creationReleased;
  Completer<void> seekStarted = Completer<void>();
  Completer<void> seekReleased = Completer<void>();
  bool playing = false;
  bool holdInitialization = false;
  bool rejectPausedAdoption = false;
  Completer<void>? pausedAdoptionReleased;
  Duration? reportedInitialPosition;
  int nextId = 0;
  Duration duration = const Duration(minutes: 3);

  void reset() {
    commands.clear();
    defaults.clear();
    disposedTextures.clear();
    sources.clear();
    trackChanges.clear();
    creationReleased = null;
    seekStarted = Completer<void>();
    seekReleased = Completer<void>();
    playing = false;
    holdInitialization = false;
    rejectPausedAdoption = false;
    pausedAdoptionReleased = null;
    reportedInitialPosition = null;
    duration = const Duration(minutes: 3);
  }

  @override
  Future<void> init() async {}
  @override
  Future<int?> create({
    BetterPlayerBufferingConfiguration? bufferingConfiguration,
  }) async {
    if (creationReleased != null) await creationReleased!.future;
    final id = ++nextId;
    streams[id] = StreamController<VideoEvent>.broadcast();
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int? textureId) =>
      streams[textureId]!.stream;

  void emit(int textureId, VideoEvent event) => streams[textureId]!.add(event);
  @override
  Future<void> setDataSource(int? textureId, DataSource source) async {
    sources.add((textureId: textureId!, source: source));
    if (source.adoptPaused) {
      if (rejectPausedAdoption) {
        throw PlatformException(code: 'PausedSourceUnavailable');
      }
      await pausedAdoptionReleased?.future;
      return;
    }
    if (source.startPlaying) playing = true;
    if (!holdInitialization) initialize(sources.last);
  }

  void initialize(({int textureId, DataSource source}) load) {
    emit(
        load.textureId,
        VideoEvent(
          key: load.source.key,
          eventType: VideoEventType.initialized,
          duration: duration,
          position: reportedInitialPosition ?? load.source.initialPosition,
          startedEarly: load.source.startPlaying && playing,
        ));
  }

  @override
  Future<void> dispose(int? textureId) async {
    disposedTextures.add(textureId);
    await streams.remove(textureId)?.close();
  }

  Future<void> disposeRemainingTextures() async {
    await Future.wait(streams.keys.toList().map(dispose));
  }

  @override
  Future<void> setLooping(int? textureId, bool looping) async {
    defaults.add('loop:$looping');
  }

  @override
  Future<void> setVolume(int? textureId, double volume) async {
    defaults.add('volume:$volume');
  }

  @override
  Future<void> setTrackParameters(
      int? textureId, int? width, int? height, int? bitrate) async {
    trackChanges.add(
        (textureId: textureId, height: height, sourceCount: sources.length));
  }

  @override
  Future<void> play(int? textureId) async {
    commands.add('play');
    playing = true;
  }

  @override
  Future<void> pause(int? textureId) async {
    commands.add('pause');
    playing = false;
  }

  @override
  Future<void> seekTo(int? textureId, Duration? position) async {
    commands.add('seek:${position!.inSeconds}');
    seekStarted.complete();
    await seekReleased.future;
    commands.add('seek-completed');
  }

  @override
  Future<Duration> getPosition(int? textureId) async =>
      const Duration(seconds: 40);
  @override
  Future<DateTime?> getAbsolutePosition(int? textureId) async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _DelayedSeekPlatform();
  VideoPlayerPlatform.instance = platform;
  setUp(platform.reset);
  tearDown(platform.disposeRemainingTextures);

  group('track discovery', () {
    const origin = 'https://instance.example';
    const dash = '''<MPD><Period><AdaptationSet mimeType="video/mp4">
      <Representation id="1" width="1280" height="720" bandwidth="1000000"/>
      </AdaptationSet><AdaptationSet mimeType="audio/mp4" lang="en"/>
      </Period></MPD>''';
    const hls = '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=100000,RESOLUTION=640x360\n'
        'video.m3u8\n';
    BetterPlayerController createController() {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
          autoPlay: false, handleLifecycle: false, allowedScreenSleep: true));
      addTearDown(() async {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      });
      return controller;
    }

    for (final (format, url, body, height) in [
      (BetterPlayerVideoFormat.dash, '$origin/manifest.mpd', dash, 720),
      (BetterPlayerVideoFormat.hls, '$origin/dash/playlist.m3u8', hls, 360),
      (BetterPlayerVideoFormat.other, '$origin/video.mp4?q=dash', null, null),
      (BetterPlayerVideoFormat.ss, '$origin/m3u8/stream', null, null),
      (null, '$origin/dash/manifest', dash, 720),
      (null, '$origin/manifest.mpd', dash, 720),
      (null, '$origin/video.mp4?token=dash', null, null),
      (null, '$origin/playlist.m3u8', hls, 360),
      (null, '$origin/bom.m3u8', '\uFEFF \t$hls', 360),
      (null, '$origin/playlist.m3u8?token=dash', hls, 360),
      (null, '$origin/dash/playlist.m3u8', hls, 360),
      (BetterPlayerVideoFormat.hls, '$origin/blank.m3u8', ' \n ', null),
      (BetterPlayerVideoFormat.dash, '$origin/empty.mpd', '', null),
      (BetterPlayerVideoFormat.dash, 'https://media.example/dash', null, null),
    ]) {
      test('uses $format for $url', () async {
        final controller = createController();
        final requests = <String>[];
        await controller.setupDataSource(
            BetterPlayerDataSource(BetterPlayerDataSourceType.network, url,
                videoFormat: format, mediaCompanions: const {'origin': origin},
                trackManifestLoader: (requested) async {
              requests.add(requested);
              return body;
            }),
            initialAudioTrackSelector: (_) => null);
        expect(requests, [if (body != null) url]);
        expect(controller.betterPlayerAsmsTracks.lastOrNull?.height, height);
        if (height == 720) {
          expect(controller.betterPlayerAsmsAudioTracks!.single.language, 'en');
        }
        if (height == null) {
          expect(controller.betterPlayerAsmsAudioTracks, isNull);
        }
        expect(platform.sources.single.source.uri, url);
      });
    }

    test('a repeated source drops its previous manifest before parsing',
        () async {
      final controller = createController();
      final pending = Completer<String?>();
      var requests = 0;
      final source = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network, '$origin/manifest.mpd',
          videoFormat: BetterPlayerVideoFormat.dash,
          mediaCompanions: const {'origin': origin},
          trackManifestLoader: (_) =>
              ++requests == 1 ? pending.future : Future.value(dash));
      try {
        await expectLater(() async {
          await controller.setupDataSource(source);
          await controller.setupDataSource(source,
              initialAudioTrackSelector: (_) => null);
          pending.complete('<broken');
          await Future<void>.delayed(Duration.zero);
        }, prints(isNot(contains('Exception on DASH parse'))));
        expect(requests, 2);
        expect(controller.betterPlayerAsmsTracks.single.height, 720);
      } finally {
        if (!pending.isCompleted) pending.complete(null);
      }
    });

    test(
        'overlapping loads of the same source add only one subtitle off option',
        () async {
      final controller = createController();
      final source = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network, '$origin/manifest.mpd',
          videoFormat: BetterPlayerVideoFormat.dash, inlineDashManifest: dash);
      await Future.wait([
        controller.setupDataSource(source),
        controller.setupDataSource(source),
      ]);
      expect(controller.betterPlayerSubtitlesSourceList.single.type,
          BetterPlayerSubtitlesSourceType.none);
    });

    Future<HlsMediaPlaylist> hlsTiming(String timestamp,
            {String offset = '-1', String first = '1.5'}) async =>
        await HlsPlaylistParser.create().parseString(
            null,
            '#EXTM3U\n#EXT-X-TARGETDURATION:3\n#EXT-X-START:TIME-OFFSET=$offset\n'
            '#EXTINF:$first,\na.ts\n#EXT-X-PROGRAM-DATE-TIME:$timestamp\n'
            '#EXTINF:2.25,\nb.ts\n#EXT-X-ENDLIST\n') as HlsMediaPlaylist;

    test('HLS includes the last segment in duration and negative offsets',
        () async {
      final playlist = await hlsTiming('2026-12-26T03:00:01Z');
      expect(playlist.durationUs, 3750000);
      expect(playlist.startOffsetUs, 2750000);
    });

    test('HLS preserves whole microseconds in fractional segment times',
        () async {
      final playlist = await hlsTiming('2026-12-26T03:00:01Z',
          first: '2.002', offset: '2.002');
      expect(playlist.segments.last.relativeStartTimeUs, 2002000);
      expect(playlist.startOffsetUs, 2002000);
      expect(playlist.durationUs, 4252000);
    });

    test('HLS caps preferred start positions at the playlist boundaries',
        () async {
      const time = '2026-12-26T03:00:01Z';
      expect((await hlsTiming(time, offset: '-10')).startOffsetUs, 0);
      expect((await hlsTiming(time, offset: '10')).startOffsetUs, 3750000);
    });

    test('HLS selection flags ignore quoted values and vendor attributes',
        () async {
      final playlist = await HlsPlaylistParser.create().parseString(
          Uri.parse('https://instance.example/master.m3u8'),
          '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",URI="fr.m3u8?DEFAULT=YES",'
          'NAME="fr,DEFAULT=YES,AUTOSELECT=YES,FORCED=YES,fr",X-DEFAULT=YES,DEFAULT=NO\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",'
          'URI="en.m3u8",DEFAULT=YES,AUTOSELECT=YES\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=100000,AUDIO="audio"\n'
          'video.m3u8\n') as HlsMasterPlaylist;
      expect(playlist.audios.first.format.selectionFlags, 0);
      expect(playlist.audios.last.format.selectionFlags,
          Util.selectionFlagDefault | Util.selectionFlagAutoSelect);
    });

    test('HLS program time uses microseconds and the segment offset', () async {
      final epoch = DateTime.utc(2026, 12, 26, 3, 0, 0, 123, 456);
      for (final timestamp in [
        '2026-12-26T03:00:01.623456Z',
        '2026-12-26t03:00:01.623456z',
        '2026-12-26t08:30:01,623456+5:30',
        '2026-12-26T03:00:01.623456',
        '2026-12-26T08:30:01.623456+05:30',
        '2026-12-25T22:00:01.623456-0500',
      ]) {
        final playlist = await hlsTiming(timestamp);
        expect(playlist.startTimeUs, epoch.microsecondsSinceEpoch,
            reason: timestamp);
      }
      await expectLater(
          hlsTiming('bad timestamp'), throwsA(isA<ParserException>()));
    });

    test('the HLS parser rejects missing and truncated headers', () async {
      for (final input in [' \n ', '#EXT']) {
        await expectLater(HlsPlaylistParser.create().parseString(null, input),
            throwsA(isA<UnrecognizedInputFormatException>()));
      }
    });
  });

  test('delayed memory staging cannot replace the current decoder source',
      () async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final cache = await Directory.systemTemp.createTemp('river-memory-');
    final requested = Completer<void>();
    final directory = Completer<String>();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'getTemporaryDirectory')
        throw MissingPluginException();
      requested.complete();
      return directory.future;
    });
    try {
      final stale = controller.setupDataSource(BetterPlayerDataSource.memory(
        const [1, 2, 3],
        videoExtension: 'mp4',
      ));
      await requested.future.timeout(const Duration(seconds: 3));
      const current = 'file:///local/current.mp4';
      await controller.setupDataSource(
          BetterPlayerDataSource(BetterPlayerDataSourceType.podcast, current));
      directory.complete(cache.path);
      await stale;
      expect(platform.sources.map((load) => load.source.uri), [current]);
      expect(cache.listSync(), isEmpty);
    } finally {
      if (!directory.isCompleted) directory.complete(cache.path);
      messenger.setMockMethodCallHandler(channel, null);
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      await cache.delete(recursive: true);
    }
  });

  test('publisher video opens only as a progressive podcast source', () async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    const url = 'https://publisher.example/episode.mp4';
    try {
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.podcast,
        url,
        headers: const {'Authorization': 'private-test-header'},
        mediaCompanions: const {'origin': 'https://instance.example'},
      ));
      final source = platform.sources.single.source;
      const channel = MethodChannel('better_player_channel');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Map<Object?, Object?>? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent = (call.arguments as Map)['dataSource'] as Map<Object?, Object?>;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await MethodChannelVideoPlayer().setDataSource(12, source);
      expect(sent!['podcast'], true);
      expect(sent!['uri'], url);
      expect(sent!['formatHint'], 'other');
      expect(sent!['headers'], isNull);
      expect(sent!.containsKey('mediaCompanions'), isFalse);
      expect(sent!.containsKey('playbackCache'), isFalse);
      expect(sent!['useCache'], false);
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('downloaded podcast video carries the podcast marker on its file source',
      () async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    const url = 'file:///private/video%20episode.mp4';
    try {
      await controller.setupDataSource(
          BetterPlayerDataSource(BetterPlayerDataSourceType.podcast, url));
      final source = platform.sources.single.source;
      expect(source.sourceType, DataSourceType.file);
      expect(source.uri, url);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('better_player_channel');
      Map<Object?, Object?>? sent;
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent = (call.arguments as Map)['dataSource'] as Map<Object?, Object?>;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await MethodChannelVideoPlayer().setDataSource(12, source);
      expect(sent!['podcast'], true);
      expect(sent!['formatHint'], 'other');
      expect(sent!['uri'], url);
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('audio interruption event carries the native pause position and key',
      () async {
    const channel = EventChannel('better_player_channel/videoEvents42');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(onListen: (_, events) {
        events.success(<String, Object>{
          'event': 'nativePause',
          'key': 'load:1',
          'position': 17500,
        });
      }),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));
    final pause = await MethodChannelVideoPlayer().videoEventsFor(42).first;
    expect(pause.eventType.name, 'nativePause');
    expect(pause.key, 'load:1');
    expect(pause.position, const Duration(milliseconds: 17500));
  });

  test('a native audio pause updates only the matching active source',
      () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false, handleLifecycle: false, allowedScreenSleep: true));
    final events = <BetterPlayerEventType>[];
    controller
        .addEventsListener((event) => events.add(event.betterPlayerEventType));
    const pauseAt = Duration(seconds: 17);
    try {
      for (final name in ['first', 'replacement']) {
        await controller.setupDataSource(BetterPlayerDataSource(
            BetterPlayerDataSourceType.podcast,
            'https://publisher.example/$name.mp4'));
      }
      final native = controller.videoPlayerController!;
      await native.play();
      final first = platform.sources.first;
      final current = platform.sources.last;
      platform.commands.clear();
      events.clear();

      for (final key in [first.source.key, null]) {
        platform.emit(
            current.textureId,
            VideoEvent(
                eventType: VideoEventType.nativePause,
                key: key,
                position: pauseAt));
      }
      await Future<void>.delayed(Duration.zero);
      expect(native.value.isPlaying, isTrue);
      expect(events, isNot(contains(BetterPlayerEventType.pause)));

      platform.emit(
          current.textureId,
          VideoEvent(
              eventType: VideoEventType.nativePause,
              key: current.source.key,
              position: pauseAt));
      await Future<void>.delayed(Duration.zero);
      expect(native.value.isPlaying, isFalse);
      expect(native.value.position, pauseAt);
      expect(events, contains(BetterPlayerEventType.pause));
      expect(platform.commands, isEmpty);
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('a native audio pause wins over an in-flight replay seek', () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false, handleLifecycle: false, allowedScreenSleep: true));
    try {
      await controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast,
          'https://publisher.example/episode.mp4'));
      final native = controller.videoPlayerController!;
      final load = platform.sources.single;
      platform.emit(
          load.textureId,
          VideoEvent(
              eventType: VideoEventType.completed, key: load.source.key));
      await Future<void>.delayed(Duration.zero);
      final seek = native.seekTo(Duration.zero);
      await platform.seekStarted.future;
      platform.emit(
          load.textureId,
          VideoEvent(
              eventType: VideoEventType.nativePause, key: load.source.key));
      await Future<void>.delayed(Duration.zero);
      platform.seekReleased.complete();
      await seek;
      expect(native.value.isPlaying, isFalse);
      expect(platform.commands, isNot(contains('play')));
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('a native audio pause cancels a pending foreground resume', () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false, allowedScreenSleep: true));
    try {
      await controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast,
          'https://publisher.example/episode.mp4'));
      final load = platform.sources.single;
      await controller.play();
      controller.setAppLifecycleState(AppLifecycleState.paused);
      await Future<void>.delayed(Duration.zero);

      platform.emit(
          load.textureId,
          VideoEvent(
              eventType: VideoEventType.nativePause, key: load.source.key));
      await Future<void>.delayed(Duration.zero);
      platform.commands.clear();
      controller.setAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(controller.isPlaying(), isFalse);
      expect(platform.commands, isNot(contains('play')));
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('unknown duration from Media3 stays unknown on the Dart timeline',
      () async {
    const channel = EventChannel('better_player_channel/videoEvents42');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(onListen: (_, events) {
        events.success(<String, Object>{
          'event': 'initialized',
          'duration': -9223372036854775807, // Media3 C.TIME_UNSET
          'isLiveStream': false,
        });
      }),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));
    final initialized =
        await MethodChannelVideoPlayer().videoEventsFor(42).first;
    expect(initialized.duration, Duration.zero);
  });

  for (final target in [Duration.zero, const Duration(seconds: 50)]) {
    test('unknown duration ignores seek to ${target.inSeconds}s', () async {
      const current = Duration(seconds: 40);
      platform.duration = Duration.zero;
      platform.reportedInitialPosition = current;
      platform.seekReleased.complete();
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false,
        handleLifecycle: false,
        allowedScreenSleep: true,
      ));
      final events = <BetterPlayerEventType>[];
      controller.addEventsListener((e) => events.add(e.betterPlayerEventType));
      try {
        await controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.network,
          'https://example.com/video.mp4',
          videoFormat: BetterPlayerVideoFormat.other,
        ));
        final native = controller.videoPlayerController!;
        expect(native.value.position, current);
        platform.commands.clear();
        events.clear();
        await controller.seekTo(target);
        expect(platform.commands, isEmpty);
        expect(events, isNot(contains(BetterPlayerEventType.seekTo)));
        expect(events, isNot(contains(BetterPlayerEventType.finished)));
        expect(native.value.position, current);
        expect(native.value.isPlaying, isFalse);

        await native.seekTo(target);
        expect(platform.commands, isEmpty);
        expect(native.value.position, current);
        expect(native.value.isPlaying, isFalse);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }

  test('a seek past a known end clamps and emits completion', () async {
    platform.duration = const Duration(seconds: 40);
    platform.seekReleased.complete();
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
      autoPlay: false,
      handleLifecycle: false,
      allowedScreenSleep: true,
    ));
    final events = <BetterPlayerEventType>[];
    controller.addEventsListener((e) => events.add(e.betterPlayerEventType));
    try {
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/video.mp4',
        videoFormat: BetterPlayerVideoFormat.other,
      ));
      await controller.seekTo(const Duration(seconds: 50));
      expect(platform.commands, contains('seek:40'));
      expect(
          controller.videoPlayerController!.value.position, platform.duration);
      expect(events, contains(BetterPlayerEventType.finished));
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  group('explicit initial position', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      // A regression to the post-prepare seek should fail an assertion
      // rather than block the test waiting on the seek fake.
      platform.seekReleased.complete();
    });

    BetterPlayerController controllerWithResume() => BetterPlayerController(
          const BetterPlayerConfiguration(
            startAt: Duration(seconds: 40),
            autoPlay: false,
            handleLifecycle: false,
            allowedScreenSleep: true,
          ),
        );

    BetterPlayerDataSource video() => BetterPlayerDataSource(
          BetterPlayerDataSourceType.network,
          'https://example.com/video.mp4',
          videoFormat: BetterPlayerVideoFormat.other,
        );

    test('a ready paused source is adopted on its original texture and load',
        () async {
      final events = <BetterPlayerEventType>[];
      final stages = <String>[];
      void stage(String phase, String reason) => stages.add('$phase:$reason');
      final controller = controllerWithResume()
        ..addEventsListener((event) => events.add(event.betterPlayerEventType));
      final source = video();
      const position = Duration(seconds: 20);
      platform.holdInitialization = true;
      try {
        final preparing = controller.preparePausedSource(source,
            grant: 'test-lease', initialPosition: position, onStage: stage);
        await Future<void>.delayed(Duration.zero);
        final prepared = platform.sources.single;
        expect(controller.videoPlayerController, isNull);
        expect(events, isEmpty);
        expect(stages, ['riverPrepare:allocating', 'riverPrepare:sourceSent']);
        expect(platform.commands, isEmpty);
        expect(
            await controller.adoptPausedSource(source,
                grant: 'test-lease', initialPosition: position, onStage: stage),
            isFalse);
        expect(stages.last, 'riverAdopt:ineligible');

        platform.initialize(prepared);
        expect(await preparing, isTrue);
        expect(stages.last, 'riverPrepare:initialized');
        expect(events, isEmpty);
        expect(
            await controller.adoptPausedSource(source,
                grant: 'test-lease', initialPosition: position, onStage: stage),
            isTrue);
        expect(stages.sublist(stages.length - 2),
            ['riverAdopt:dispatched', 'riverAdopt:adopted']);
        final adopted = platform.sources.last;
        expect(adopted.textureId, prepared.textureId);
        expect(adopted.source.key, prepared.source.key);
        expect(adopted.source.adoptPaused, isTrue);
        expect(prepared.source.adoptPaused, isFalse);
        expect(prepared.source.pausedPlaybackToken, 'test-lease');
        expect(adopted.source.pausedPlaybackToken, 'test-lease');
        expect(controller.videoPlayerController?.value.position, position);
        expect(events, contains(BetterPlayerEventType.initialized));
        expect(platform.commands, isEmpty);

        await controller.play();
        expect(platform.commands, ['play']);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('native refusal leaves a prepared texture hidden and releases it',
        () async {
      final controller = controllerWithResume();
      final source = video();
      try {
        expect(
            await controller.preparePausedSource(source, grant: 'test-lease'),
            isTrue);
        final texture = platform.sources.single.textureId;
        platform.rejectPausedAdoption = true;
        expect(await controller.adoptPausedSource(source, grant: 'test-lease'),
            isFalse);
        expect(controller.videoPlayerController, isNull);
        expect(platform.commands, isEmpty);
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(platform.disposedTextures, [texture]);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('an expired preview is declined before dispatching adoption',
        () async {
      final controller = controllerWithResume();
      final source = video();
      final events = <BetterPlayerEventType>[];
      final stages = <String>[];
      controller.addEventsListener(
          (event) => events.add(event.betterPlayerEventType));
      try {
        expect(
            await controller.preparePausedSource(source, grant: 'test-lease'),
            isTrue);
        final prepared = platform.sources.single;
        platform.streams[prepared.textureId]!.addError(PlatformException(
          code: 'PausedSourceUnavailable',
          message: 'The paused video expired.',
          details: {'key': prepared.source.key},
        ));
        await Future<void>.delayed(Duration.zero);

        expect(
            await controller.adoptPausedSource(source,
                grant: 'test-lease',
                onStage: (phase, reason) => stages.add('$phase:$reason')),
            isFalse);
        expect(stages, ['riverAdopt:ineligible']);
        expect(platform.sources, hasLength(1));
        expect(controller.videoPlayerController, isNull);
        expect(events, isEmpty);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('a failure during native adoption retains the selected source error',
        () async {
      final controller = controllerWithResume();
      final source = video();
      final events = <BetterPlayerEventType>[];
      controller.addEventsListener(
          (event) => events.add(event.betterPlayerEventType));
      final released = platform.pausedAdoptionReleased = Completer<void>();
      try {
        expect(
            await controller.preparePausedSource(source, grant: 'test-lease'),
            isTrue);
        final prepared = platform.sources.single;
        final adoption =
            controller.adoptPausedSource(source, grant: 'test-lease');
        await Future<void>.delayed(Duration.zero);
        expect(platform.sources.last.source.adoptPaused, isTrue);
        platform.streams[prepared.textureId]!.addError(PlatformException(
          code: 'VideoError',
          message: 'Selected playback was refused.',
          details: {
            'key': prepared.source.key,
            'instanceRetryDisallowed': true,
            'nerdVpnRateLimited': true,
          },
        ));
        await Future<void>.delayed(Duration.zero);
        released.complete();

        expect(await adoption, isTrue);
        expect(controller.videoPlayerController?.textureId, prepared.textureId);
        expect(controller.videoPlayerController?.value.hasError, isTrue);
        expect(events, contains(BetterPlayerEventType.exception));
        expect(events, isNot(contains(BetterPlayerEventType.initialized)));
        final outcome = controller.currentSourceInitializationEvent;
        expect(outcome?.betterPlayerEventType, BetterPlayerEventType.exception);
        expect(outcome?.parameters?['instanceRetryDisallowed'], isTrue);
        expect(outcome?.parameters?['nerdVpnRateLimited'], isTrue);
        expect(outcome?.parameters?['backendRetryable'], isFalse);
        expect(platform.sources, hasLength(2));
        expect(platform.commands, isEmpty);
      } finally {
        if (!released.isCompleted) released.complete();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
      expect(platform.disposedTextures, hasLength(1));
    });

    test('a late refusal supersedes an adopted source initialization',
        () async {
      final controller = controllerWithResume();
      final source = video();
      try {
        expect(
            await controller.preparePausedSource(source, grant: 'test-lease'),
            isTrue);
        final prepared = platform.sources.single;
        expect(await controller.adoptPausedSource(source, grant: 'test-lease'),
            isTrue);
        expect(
            controller.currentSourceInitializationEvent?.betterPlayerEventType,
            BetterPlayerEventType.initialized);

        platform.streams[prepared.textureId]!.addError(PlatformException(
          code: 'VideoError',
          message: 'Selected playback was refused.',
          details: {
            'key': prepared.source.key,
            'mediaOriginBlocked': true,
            'nadekoMediaRefused': true,
            'instanceRetryDisallowed': true,
          },
        ));
        await Future<void>.delayed(Duration.zero);
        final outcome = controller.currentSourceInitializationEvent;
        expect(outcome?.betterPlayerEventType, BetterPlayerEventType.exception);
        expect(outcome?.parameters?['mediaOriginBlocked'], isTrue);
        expect(outcome?.parameters?['nadekoMediaRefused'], isTrue);
        expect(outcome?.parameters?['instanceRetryDisallowed'], isTrue);
        expect(platform.sources, hasLength(2));
        expect(platform.commands, isEmpty);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('fresh Android VOD avoids defaults and reuse still resets playback',
        () async {
      final controller = controllerWithResume();
      try {
        await controller.setupDataSource(video(),
            initialPosition: Duration.zero);
        expect(platform.commands, isEmpty);
        expect(platform.defaults, isEmpty);
        await controller.play();
        expect(platform.playing, isTrue);
        await controller.setupDataSource(video(),
            initialPosition: Duration.zero);
        expect(platform.commands, ['play', 'pause']);
        expect(platform.playing, isFalse);
        expect(platform.defaults, ['loop:false']);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('adopts native startup after Ready without another Play command',
        () async {
      final controller = controllerWithResume();
      platform.holdInitialization = true;
      try {
        final setup = controller.setupDataSource(video(),
            initialPosition: Duration.zero, canStartPlayback: () => true);
        await Future<void>.delayed(Duration.zero);
        final load = platform.sources.single;
        expect(load.source.startPlaying, isTrue);
        expect(platform.playing, isTrue);
        final native = controller.videoPlayerController!;
        expect(native.value.isPlaying, isFalse);
        platform.initialize(load);
        await setup;
        expect(native.value.isPlaying, isTrue);
        await controller.play();
        expect(platform.commands, isEmpty);
        expect(controller.hasCurrentDataSourceStarted, isTrue);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('armed Watch samples decoder progress before steady polling',
        () async {
      final controller = controllerWithResume();
      await controller.setupDataSource(video(),
          initialPosition: Duration.zero, canStartPlayback: () => true);
      final native = controller.videoPlayerController!;
      try {
        // A regular poll is scheduled at 300 ms. The armed source must
        // report an actual native position before that first regular poll.
        expect(
            await native.nativePositionStream.first
                .timeout(const Duration(milliseconds: 290)),
            const Duration(seconds: 40));
      } finally {
        await native.pause();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('buffering pause rejects a delayed early playback acknowledgment',
        () async {
      final controller = controllerWithResume();
      platform.holdInitialization = true;
      try {
        final setup = controller.setupDataSource(video(),
            initialPosition: Duration.zero, canStartPlayback: () => true);
        await Future<void>.delayed(Duration.zero);
        final load = platform.sources.single;
        expect(load.source.startPlaying, isTrue);
        await controller.pause();
        expect(platform.playing, isFalse);
        platform.emit(
            load.textureId,
            VideoEvent(
              key: load.source.key,
              eventType: VideoEventType.initialized,
              duration: platform.duration,
              startedEarly: true,
            ));
        await setup;
        expect(controller.isPlaying(), isFalse);
        expect(platform.commands, isNot(contains('play')));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('cancellation is checked after texture creation and before dispatch',
        () async {
      final release = platform.creationReleased = Completer<void>();
      final controller = controllerWithResume();
      var current = true;
      try {
        final setup = controller.setupDataSource(video(),
            initialPosition: Duration.zero, canStartPlayback: () => current);
        current = false;
        release.complete();
        await setup;
        expect(platform.sources.single.source.startPlaying, isFalse);
        expect(platform.commands, isEmpty);
        expect(controller.isPlaying(), isFalse);
      } finally {
        if (!release.isCompleted) release.complete();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('replacing a buffering source cancels its armed native Play',
        () async {
      final controller = controllerWithResume();
      platform.holdInitialization = true;
      try {
        final first = controller.setupDataSource(video(),
            initialPosition: Duration.zero, canStartPlayback: () => true);
        await Future<void>.delayed(Duration.zero);
        expect(platform.playing, isTrue);
        final second = controller.setupDataSource(video(),
            initialPosition: Duration.zero, canStartPlayback: () => true);
        await Future<void>.delayed(Duration.zero);
        await first;
        expect(platform.sources, hasLength(2));
        expect(platform.sources.last.source.startPlaying, isFalse);
        expect(platform.playing, isFalse);
        final stale = platform.sources.first;
        platform.emit(
            stale.textureId,
            VideoEvent(
              key: stale.source.key,
              eventType: VideoEventType.initialized,
              duration: platform.duration,
              startedEarly: true,
            ));
        platform.initialize(platform.sources.last);
        await second;
        expect(controller.isPlaying(), isFalse);
        expect(platform.commands, isNot(contains('play')));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('Android applies volume and looping selected during texture creation',
        () async {
      final release = platform.creationReleased = Completer<void>();
      final native = VideoPlayerController();
      try {
        await native.setVolume(0.4);
        await native.setLooping(true);
        final setup = native.setNetworkDataSource(video().url);
        expect(platform.defaults, isEmpty);
        release.complete();
        await setup;
        expect(platform.defaults, ['loop:true', 'volume:0.4']);
      } finally {
        if (!release.isCompleted) release.complete();
        await native.dispose();
      }
    });

    test('indexed quality discovery runs after Android receives the source',
        () async {
      final release = platform.creationReleased = Completer<void>();
      final controller = controllerWithResume();
      platform.holdInitialization = true;
      final source = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network, 'https://example.com/video.mpd',
          videoFormat: BetterPlayerVideoFormat.dash,
          useAsmsAudioTracks: false,
          useAsmsSubtitles: false,
          inlineDashManifest:
              '''<MPD><Period><AdaptationSet mimeType="video/mp4">
          <Representation id="one" width="640" height="360" bandwidth="500000" />
          </AdaptationSet></Period></MPD>''');
      try {
        final setup = controller.setupDataSource(source,
            initialPosition: Duration.zero, initialDashHeight: 360);
        await Future<void>.delayed(Duration.zero);
        expect(platform.sources, isEmpty);
        expect(controller.betterPlayerAsmsTracks, isEmpty);
        release.complete();
        await Future<void>.delayed(Duration.zero);
        final load = platform.sources.single;
        expect(load.source.initialDashHeight, 360);
        expect(controller.betterPlayerAsmsTracks.single.height, 360);
        platform.initialize(load);
        await setup;
        expect(controller.betterPlayerAsmsTrack?.height, 360);
      } finally {
        if (!release.isCompleted) release.complete();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('an empty Android player remains private until source setup',
        () async {
      final controller = controllerWithResume();
      final source = video();
      final release = controller.prepareAndroidPlayer(source)!;
      try {
        await Future<void>.delayed(Duration.zero);
        final texture = platform.streams.keys.single;
        expect(controller.videoPlayerController, isNull);
        expect(controller.betterPlayerDataSource, isNull);
        expect(platform.sources, isEmpty);
        expect(platform.commands, isEmpty);
        expect(controller.prepareAndroidPlayer(source), isNull);

        await controller.setupDataSource(source,
            initialPosition: const Duration(seconds: 5));
        release();
        expect(platform.sources.single.textureId, texture);
        expect(platform.sources.single.source.initialPosition,
            const Duration(seconds: 5));
        expect(controller.videoPlayerController!.value.initialized, isTrue);
        expect(controller.prepareAndroidPlayer(source), isNull);
        expect(platform.disposedTextures, isEmpty);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    for (final phase in ['abandoned', 'disposed', 'attaching']) {
      test('a late texture is released once when $phase', () async {
        final controller = controllerWithResume();
        final source = video();
        final create = platform.creationReleased = Completer<void>();
        final release = controller.prepareAndroidPlayer(source)!;
        final setup = phase == 'attaching'
            ? controller.setupDataSource(source, initialPosition: Duration.zero)
            : null;
        if (phase == 'abandoned') release();
        controller.dispose();
        release();
        create.complete();
        await setup;
        await Future<void>.delayed(Duration.zero);
        expect(platform.disposedTextures, [platform.nextId]);
        expect(platform.streams, isEmpty);
        expect(platform.sources, isEmpty);
        expect(platform.commands, isEmpty);
      });
    }

    test('failed preparation falls back to normal creation', () async {
      final controller = controllerWithResume();
      final source = video();
      final create = platform.creationReleased = Completer<void>();
      final release = controller.prepareAndroidPlayer(source)!;
      try {
        create.completeError(PlatformException(code: 'CreateFailed'));
        platform.creationReleased = null;
        await Future<void>.delayed(Duration.zero);
        await controller.setupDataSource(source,
            initialPosition: Duration.zero);
        expect(platform.sources.single.textureId, platform.streams.keys.single);
        expect(platform.disposedTextures, isEmpty);
      } finally {
        release();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('failed creation unblocks source setup and disposal', () async {
      final create = platform.creationReleased = Completer<void>();
      final controller = VideoPlayerController();
      final setup = controller.setNetworkDataSource(video().url);
      create.completeError(PlatformException(code: 'CreateFailed'));
      await expectLater(setup, throwsA(isA<PlatformException>()));
      await controller.dispose();
      expect(platform.disposedTextures, isEmpty);
      expect(platform.sources, isEmpty);
    });

    test('prepares at the requested position and keeps native position',
        () async {
      final controller = controllerWithResume();
      final source = video();
      const requested = Duration(seconds: 21);
      const reported = Duration(milliseconds: 20500);
      try {
        platform.reportedInitialPosition = reported;
        await controller.setupDataSource(source, initialPosition: requested);
        expect(platform.sources.single.source.initialPosition, requested);
        expect(controller.videoPlayerController!.value.position, reported);
        expect(platform.commands, isNot(contains(startsWith('seek:'))));

        platform.reportedInitialPosition = null;
        await controller.setupDataSource(source,
            initialPosition: Duration.zero);
        expect(platform.sources.last.source.initialPosition, Duration.zero);
        expect(controller.videoPlayerController!.value.position, Duration.zero);
        expect(platform.commands, isNot(contains(startsWith('seek:'))));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('shared cache identity survives source copy and native setup',
        () async {
      final controller = controllerWithResume();
      const identity = <String, Object?>{
        'version': 1,
        'profileId': 'person',
        'sessionId': 'occurrence'
      };
      final source = video()
          .copyWith(playbackCache: identity)
          .copyWith(url: 'https://instance.example/refreshed.mp4');
      try {
        await controller.setupDataSource(source);
        final native = platform.sources.single.source;
        expect(native.playbackCache, identity);
        expect(native.useCache, isFalse);
        expect(native.uri, 'https://instance.example/refreshed.mp4');
        expect(native.headers, isEmpty);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('native position samples exclude synthetic seek presentation',
        () async {
      final controller = controllerWithResume();
      final samples = <Duration>[];
      StreamSubscription<Duration>? subscription;
      try {
        await controller.setupDataSource(video());
        final native = controller.videoPlayerController!;
        subscription = native.nativePositionStream.listen(samples.add);
        platform.seekStarted = Completer<void>();
        await native.seekTo(const Duration(seconds: 17));
        await Future<void>.delayed(Duration.zero);
        expect(samples, isEmpty);
        await native.play();
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(samples, isNotEmpty);
        expect(samples.every((sample) => sample == const Duration(seconds: 40)),
            isTrue);
      } finally {
        await subscription?.cancel();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('same URL ignores initialization from a replaced load', () async {
      final controller = controllerWithResume();
      final source = video();
      platform.holdInitialization = true;
      try {
        final first = controller.setupDataSource(source,
            initialPosition: const Duration(seconds: 20));
        await Future<void>.delayed(Duration.zero);
        expect(platform.sources, hasLength(1));
        final second = controller.setupDataSource(source,
            initialPosition: const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        expect(platform.sources, hasLength(2));
        await first.timeout(const Duration(seconds: 1));

        platform.initialize(platform.sources.first);
        await Future<void>.delayed(Duration.zero);
        expect(controller.videoPlayerController!.value.initialized, isFalse);

        platform.initialize(platform.sources.last);
        await second;
        expect(controller.videoPlayerController!.value.position,
            const Duration(seconds: 5));
        expect(platform.commands, isNot(contains(startsWith('seek:'))));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('a fresh end seek reports completion once when readiness arrives',
        () async {
      final events = <BetterPlayerEventType>[];
      final controller = controllerWithResume()
        ..addEventsListener((event) => events.add(event.betterPlayerEventType));
      platform.holdInitialization = true;
      try {
        final setup = controller.setupDataSource(video(),
            initialPosition: platform.duration);
        await Future<void>.delayed(Duration.zero);
        final load = platform.sources.single;
        platform.initialize(load);
        platform.emit(
            load.textureId,
            VideoEvent(
                key: load.source.key, eventType: VideoEventType.completed));
        await setup.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(Duration.zero);
        expect(controller.videoPlayerController!.value.hasError, isFalse);
        expect(events.where((event) => event == BetterPlayerEventType.finished),
            hasLength(1));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('ending before readiness fails setup without finishing the video',
        () async {
      final events = <BetterPlayerEventType>[];
      final controller = controllerWithResume()
        ..addEventsListener((event) => events.add(event.betterPlayerEventType));
      final source = video();
      try {
        await controller.setupDataSource(source,
            initialPosition: Duration.zero);
        final previous = platform.sources.single;
        platform.holdInitialization = true;
        final setup = controller.setupDataSource(source);
        await Future<void>.delayed(Duration.zero);
        final active = platform.sources.last;
        void end(String key) => platform.emit(active.textureId,
            VideoEvent(key: key, eventType: VideoEventType.completed));

        end(previous.source.key);
        await Future<void>.delayed(Duration.zero);
        expect(controller.currentSourceInitializationEvent, isNull);
        end(active.source.key);
        await expectLater(setup.timeout(const Duration(seconds: 1)),
            throwsA(isA<PlatformException>()));
        expect(events, contains(BetterPlayerEventType.exception));
        expect(events, isNot(contains(BetterPlayerEventType.finished)));

        final replacement = controller.setupDataSource(source,
            initialPosition: platform.duration);
        await Future<void>.delayed(Duration.zero);
        final last = platform.sources.last;
        platform.initialize(last);
        end(last.source.key);
        await replacement;
        await Future<void>.delayed(Duration.zero);
        expect(controller.videoPlayerController!.value.hasError, isFalse);
        expect(events.where((event) => event == BetterPlayerEventType.finished),
            hasLength(1));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    for (final earlyEnd in [false, true]) {
      test('an immediate retry owns its own setup error (ended: $earlyEnd)',
          () async {
        final native = VideoPlayerController();
        addTearDown(native.dispose);
        final url = video().url;
        Future<Object?> open() => native
            .setNetworkDataSource(url)
            .then<Object?>((_) => null, onError: (Object failure) => failure);
        late Future<Object?> retry;
        void onFailure() {
          if (!native.value.hasError) return;
          native.removeListener(onFailure);
          retry = open();
        }

        native.addListener(onFailure);
        platform.holdInitialization = true;
        final original = open();
        await Future<void>.delayed(Duration.zero);
        final load = platform.sources.single;
        platform.holdInitialization = false;
        if (earlyEnd) {
          platform.emit(
              load.textureId,
              VideoEvent(
                  key: load.source.key, eventType: VideoEventType.completed));
        } else {
          platform.streams[load.textureId]!.addError(PlatformException(
              code: 'VideoError', details: {'key': load.source.key}));
        }
        expect(await original, isA<PlatformException>());
        expect(await retry, isNull);
        expect(native.value.initialized, isTrue);
      });
    }

    test('initialization cannot pause a replacement started by a listener',
        () async {
      final native = VideoPlayerController();
      addTearDown(native.dispose);
      late Future<void> next;
      void replace() {
        if (!native.value.initialized) return;
        native.removeListener(replace);
        platform.holdInitialization = true;
        next = native.setNetworkDataSource(video().url);
      }

      native.addListener(replace);
      await native.setNetworkDataSource(video().url);
      expect(platform.sources, hasLength(2));
      expect(platform.commands, isNot(contains('pause')));
      platform.initialize(platform.sources.last);
      await next;
    });

    test('retry resumes only the current recording at its failed position',
        () async {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
          handleLifecycle: false, allowedScreenSleep: true));
      addTearDown(controller.dispose);
      final events = <BetterPlayerEventType>[];
      controller.addEventsListener(
          (event) => events.add(event.betterPlayerEventType));
      for (final second in [5, 11]) {
        await controller.setupDataSource(video(),
            initialPosition: Duration(seconds: second));
        final load = platform.sources.last;
        platform.streams[load.textureId]!.addError(PlatformException(
            code: 'VideoError', details: {'key': load.source.key}));
        await Future<void>.delayed(Duration.zero);
        expect(controller.videoPlayerController!.value.hasError, isTrue);
      }
      events.clear();
      await controller.retryDataSource();
      expect(platform.sources.last.source.initialPosition,
          const Duration(seconds: 11));
      expect(controller.videoPlayerController!.value.position,
          const Duration(seconds: 11));
      expect(platform.commands, isNot(contains(startsWith('seek:'))));
      expect(events.where((e) => e == BetterPlayerEventType.initialized),
          hasLength(1));
    });

    test('retry with a configured start and autoplay resumes once', () async {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
          startAt: Duration(seconds: 40),
          autoPlay: true,
          handleLifecycle: false,
          allowedScreenSleep: true));
      addTearDown(controller.dispose);
      await controller.setupDataSource(video(),
          initialPosition: const Duration(seconds: 5));
      final load = platform.sources.last;
      platform.streams[load.textureId]!.addError(PlatformException(
          code: 'VideoError',
          details: {'key': load.source.key, 'positionMs': 11000}));
      await Future<void>.delayed(Duration.zero);
      platform.commands.clear();
      await controller.retryDataSource();
      expect(platform.sources.last.source.initialPosition,
          const Duration(seconds: 11));
      expect(
          platform.commands.where((c) => c == 'play' || c.startsWith('seek:')),
          ['play']);
    });

    test('a track chosen while loading stays selected without a starting cap',
        () async {
      final controller = controllerWithResume();
      addTearDown(controller.dispose);
      platform.holdInitialization = true;
      final setup =
          controller.setupDataSource(video(), initialPosition: Duration.zero);
      await Future<void>.delayed(Duration.zero);
      final selected =
          BetterPlayerAsmsTrack('mid', 640, 360, 200000, 30, null, null);
      controller.setTrack(selected);
      platform.initialize(platform.sources.single);
      await setup;
      expect(controller.betterPlayerAsmsTrack, same(selected));
    });

    test('errors keep the active load and its last good position', () async {
      final controller = controllerWithResume();
      final source = video();
      const lastGoodPosition = Duration(seconds: 5);
      try {
        await controller.setupDataSource(source,
            initialPosition: const Duration(seconds: 20));
        final replaced = platform.sources.single;
        await controller.setupDataSource(source,
            initialPosition: lastGoodPosition);
        final active = platform.sources.last;

        void fail(String key, int positionMs) {
          platform.streams[active.textureId]!.addError(PlatformException(
            code: 'VideoError',
            message: 'Playback failed',
            details: {
              'key': key,
              'positionMs': positionMs,
              'backendRetryable': true,
            },
          ));
        }

        final decoder = controller.videoPlayerController!;
        fail(replaced.source.key, 20000);
        await Future<void>.delayed(Duration.zero);
        expect(decoder.value.hasError, isFalse);
        expect(decoder.value.position, lastGoodPosition);

        fail(active.source.key, 0);
        await Future<void>.delayed(Duration.zero);
        expect(decoder.value.backendRetryable, isTrue);
        expect(decoder.value.position, lastGoodPosition);
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('uncapped DASH retry keeps a track selected before native creation',
        () async {
      final controller = controllerWithResume();
      addTearDown(controller.dispose);
      final release = platform.creationReleased = Completer<void>();
      final original = controller.setupDataSource(
          BetterPlayerDataSource(BetterPlayerDataSourceType.network,
              'https://example.com/video.mpd',
              videoFormat: BetterPlayerVideoFormat.dash,
              inlineDashManifest: '<MPD><Period/></MPD>'),
          initialPosition: Duration.zero);
      final picked = BetterPlayerAsmsTrack(
          'selected', 854, 480, 1000000, null, null, 'video/mp4');
      controller.setTrack(picked);
      final retry = controller.retryDataSource();
      release.complete();
      await Future.wait([original, retry]);
      expect(platform.sources.single.source.initialDashHeight, 480);
      expect(controller.betterPlayerAsmsTrack, same(picked));
    });

    test(
        'a DASH track picked during native creation survives readiness and retry',
        () async {
      final controller = controllerWithResume();
      final releaseCreation = platform.creationReleased = Completer<void>();
      platform.holdInitialization = true;
      final source = BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/video.mpd',
        videoFormat: BetterPlayerVideoFormat.dash,
        inlineDashManifest: '''<MPD><Period><AdaptationSet mimeType="video/mp4">
          <Representation id="1" width="640" height="360"
            bandwidth="500000" codecs="avc1.42001E" />
          </AdaptationSet></Period></MPD>''',
      );
      try {
        final setup = controller.setupDataSource(source,
            initialPosition: Duration.zero, initialDashHeight: 360);
        expect(controller.betterPlayerAsmsTrack?.height, 360);
        final picked = BetterPlayerAsmsTrack(
            'manual', 854, 480, 1000000, null, null, 'video/mp4');
        controller.setTrack(picked);
        expect(platform.trackChanges, isEmpty);
        releaseCreation.complete();
        await Future<void>.delayed(Duration.zero);

        final load = platform.sources.single;
        expect(load.source.initialDashHeight, 360);
        expect(platform.trackChanges, [
          (textureId: load.textureId, height: 480, sourceCount: 1),
        ]);
        platform.initialize(load);
        await setup;
        expect(controller.betterPlayerAsmsTrack, same(picked));
        expect(platform.trackChanges, hasLength(1),
            reason: 'Readiness must not send a late Auto reset');

        platform.holdInitialization = false;
        await controller.retryDataSource();
        final retry = platform.sources.last.source;
        expect(retry.initialDashHeight, 480);
        expect(retry.retryDashTrackFromLoadId, load.source.loadId);
        expect(retry.key, isNot(load.source.key));
        expect(controller.betterPlayerAsmsTrack, same(picked));
        expect(platform.trackChanges, hasLength(1));

        await controller.setupDataSource(source,
            initialPosition: Duration.zero, initialDashHeight: 0);
        expect(platform.sources.last.source.initialDashHeight, 0);
        expect(platform.sources.last.source.retryDashTrackFromLoadId, isNull);
        expect(controller.betterPlayerAsmsTrack?.height, 0);
      } finally {
        if (!releaseCreation.isCompleted) releaseCreation.complete();
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });

    test('uses the existing seek path on a platform without native support',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final controller = controllerWithResume();
      try {
        await controller.setupDataSource(video(),
            initialPosition: const Duration(seconds: 21));
        expect(platform.sources.single.source.initialPosition, isNull);
        expect(platform.commands, contains('seek:21'));
        expect(controller.videoPlayerController!.value.position,
            const Duration(seconds: 21));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  });

  test('retry while loading cannot autoplay the replacement before readiness',
      () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: true, handleLifecycle: false, allowedScreenSleep: true));
    addTearDown(controller.dispose);
    platform.holdInitialization = true;
    final original = controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network, 'https://example.com/video.mp4',
        videoFormat: BetterPlayerVideoFormat.other));
    await Future<void>.delayed(Duration.zero);
    expect(platform.sources, hasLength(1));
    final retry = controller.retryDataSource();
    final selected =
        BetterPlayerAsmsTrack('mid', 640, 360, 200000, 30, null, null);
    controller.setTrack(selected);
    await original;
    expect(platform.sources, hasLength(2));
    expect(platform.commands, isNot(contains('play')));
    expect(controller.betterPlayerAsmsTrack, same(selected));
    platform.initialize(platform.sources.last);
    await retry;
    expect(
        platform.commands.where((command) => command == 'play'), hasLength(1));
  });

  test(
      'a late seek cannot play a failed decoder or overwrite its last position',
      () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: true, handleLifecycle: false, allowedScreenSleep: true));
    addTearDown(controller.dispose);
    await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.podcast, 'file:///local/episode.mp4'));
    final load = platform.sources.single;
    final events = <BetterPlayerEventType>[];
    controller
        .addEventsListener((event) => events.add(event.betterPlayerEventType));
    platform.commands.clear();
    final seek = controller.seekTo(const Duration(seconds: 40));
    await platform.seekStarted.future;
    platform.streams[load.textureId]!.addError(PlatformException(
        code: 'VideoError',
        details: {'key': load.source.key, 'positionMs': 11000}));
    await Future<void>.delayed(Duration.zero);
    platform.seekReleased.complete();
    await seek;
    expect(platform.commands, isNot(contains('play')));
    expect(events, isNot(contains(BetterPlayerEventType.seekTo)));
    expect(controller.videoPlayerController!.value.position,
        const Duration(seconds: 11));
  });

  for (final interruption in ['pause', 'error']) {
    test('podcast retry seeks once and respects $interruption during the seek',
        () async {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
          autoPlay: true, handleLifecycle: false, allowedScreenSleep: true));
      addTearDown(controller.dispose);
      await controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast, 'file:///local/episode.mp4'));
      final load = platform.sources.single;
      platform.streams[load.textureId]!.addError(PlatformException(
          code: 'VideoError',
          details: {'key': load.source.key, 'positionMs': 11000}));
      await Future<void>.delayed(Duration.zero);
      platform.commands.clear();
      final retry = controller.retryDataSource();
      await platform.seekStarted.future;
      if (interruption == 'pause') {
        await controller.pause();
      } else {
        final active = platform.sources.last;
        platform.streams[active.textureId]!.addError(PlatformException(
            code: 'VideoError', details: {'key': active.source.key}));
        await Future<void>.delayed(Duration.zero);
      }
      platform.seekReleased.complete();
      await retry;
      expect(
          platform.commands.where((c) => c == 'play' || c.startsWith('seek:')),
          ['seek:11']);
      expect(controller.isPlaying(), isFalse);
      if (interruption == 'error') {
        platform.seekStarted = Completer<void>();
        platform.commands.clear();
        await controller.retryDataSource();
        expect(
            platform.commands
                .where((c) => c == 'play' || c.startsWith('seek:')),
            ['seek:11', 'play']);
      }
    });
  }

  for (final endedBySeek in [false, true]) {
    test('a finished podcast cancels pending autoplay (seek: $endedBySeek)',
        () async {
      platform.duration = const Duration(seconds: 40);
      platform.seekReleased.complete();
      final controller = BetterPlayerController(BetterPlayerConfiguration(
          startAt: endedBySeek ? const Duration(seconds: 50) : null,
          autoPlay: true,
          handleLifecycle: true,
          allowedScreenSleep: true));
      addTearDown(controller.dispose);
      final events = <BetterPlayerEventType>[];
      controller.addEventsListener(
          (event) => events.add(event.betterPlayerEventType));
      if (!endedBySeek)
        controller.setAppLifecycleState(AppLifecycleState.paused);
      await controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast, 'file:///local/episode.mp4'));
      if (!endedBySeek) {
        final load = platform.sources.single;
        platform.emit(
            load.textureId,
            VideoEvent(
                key: load.source.key, eventType: VideoEventType.completed));
        await Future<void>.delayed(Duration.zero);
        controller.setAppLifecycleState(AppLifecycleState.resumed);
      }
      expect(events, contains(BetterPlayerEventType.finished));
      expect(platform.commands, isNot(contains('play')));
      expect(controller.isPlaying(), isFalse);
    });
  }

  for (final manual in [false, true]) {
    test(
        'hidden podcast waits for visibility and respects explicit pause: $manual',
        () async {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
          autoPlay: true, handleLifecycle: true, allowedScreenSleep: true));
      addTearDown(controller.dispose);
      platform.holdInitialization = true;
      final setup = controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast, 'file:///local/episode.mp4'));
      await Future<void>.delayed(Duration.zero);
      controller.setAppLifecycleState(AppLifecycleState.paused);
      platform.initialize(platform.sources.single);
      await setup;
      expect(platform.playing, isFalse);
      if (manual) await controller.pause();
      controller.setAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);
      expect(platform.playing, !manual);
    });
  }

  test('a manual pause during setup cancels pending autoplay', () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: true, handleLifecycle: false, allowedScreenSleep: true));
    addTearDown(controller.dispose);
    platform.holdInitialization = true;
    final setup = controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.podcast, 'file:///local/episode.mp4'));
    await Future<void>.delayed(Duration.zero);
    await controller.pause();
    platform.initialize(platform.sources.single);
    await setup;
    expect(platform.commands, isNot(contains('play')));
    expect(controller.isPlaying(), isFalse);
  });

  for (final retry in [false, true]) {
    test('queued completion cannot finish a new load (retry: $retry)',
        () async {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
          handleLifecycle: false, allowedScreenSleep: true));
      final source = BetterPlayerDataSource(
          BetterPlayerDataSourceType.network, 'https://example.com/video.mp4',
          videoFormat: BetterPlayerVideoFormat.other);
      final events = <BetterPlayerEventType>[];
      controller.addEventsListener(
          (event) => events.add(event.betterPlayerEventType));
      try {
        await controller.setupDataSource(source);
        await controller.play();
        final native = controller.videoPlayerController!;
        late Future<void> next;
        void replace() {
          if (native.value.isPlaying ||
              native.value.position != platform.duration) return;
          native.removeListener(replace);
          next = retry
              ? controller.retryDataSource()
              : controller.setupDataSource(source);
        }

        native.addListener(replace);
        void end() {
          final load = platform.sources.last;
          platform.emit(
              load.textureId,
              VideoEvent(
                  key: load.source.key, eventType: VideoEventType.completed));
        }

        platform.holdInitialization = true;
        end();
        await Future<void>.delayed(Duration.zero);
        expect(platform.sources, hasLength(2));
        expect(events, isNot(contains(BetterPlayerEventType.finished)));
        final loading = platform.sources.last;
        platform.emit(
            loading.textureId,
            VideoEvent(
                key: loading.source.key,
                eventType: VideoEventType.bufferingStart));
        platform.emit(
            loading.textureId,
            VideoEvent(
                key: loading.source.key,
                eventType: VideoEventType.bufferingUpdate,
                buffered: [
                  DurationRange(Duration.zero, const Duration(seconds: 2))
                ]));
        await Future<void>.delayed(Duration.zero);
        expect(
            events,
            containsAllInOrder([
              BetterPlayerEventType.bufferingStart,
              BetterPlayerEventType.bufferingUpdate,
            ]));
        platform.initialize(loading);
        await next;
        end();
        await Future<void>.delayed(Duration.zero);
        expect(events.where((e) => e == BetterPlayerEventType.finished),
            hasLength(1));
      } finally {
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }

  test('a late completion cannot finish a replacement playing the same URL',
      () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
      handleLifecycle: false,
      allowedScreenSleep: true,
    ));
    final source = BetterPlayerDataSource(
        BetterPlayerDataSourceType.network, 'https://example.com/video.mp4',
        videoFormat: BetterPlayerVideoFormat.other);
    final finished = <BetterPlayerEvent>[];
    controller.addEventsListener((event) {
      if (event.betterPlayerEventType == BetterPlayerEventType.finished) {
        finished.add(event);
      }
    });
    try {
      await controller.setupDataSource(source);
      final first = platform.sources.single;
      await controller.setupDataSource(source);
      final current = platform.sources.last;
      await controller.play();
      platform.streams[current.textureId]!.add(VideoEvent(
          key: first.source.key, eventType: VideoEventType.completed));
      await Future<void>.delayed(Duration.zero);
      expect(finished, isEmpty);
      expect(controller.videoPlayerController!.value.isPlaying, isTrue);

      platform.streams[current.textureId]!.add(VideoEvent(
          key: current.source.key, eventType: VideoEventType.completed));
      await Future<void>.delayed(Duration.zero);
      expect(finished, hasLength(1));
      expect(controller.videoPlayerController!.value.isPlaying, isFalse);
    } finally {
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  test('changing videos discards a pending subtitle selection', () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
      handleLifecycle: false,
      allowedScreenSleep: true,
    ));
    try {
      final pending =
          controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.memory,
        content: 'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nOld video\n\n',
      ));
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/new-video.mp4',
        videoFormat: BetterPlayerVideoFormat.other,
      ));
      await pending;

      expect(controller.betterPlayerSubtitlesSource?.type,
          BetterPlayerSubtitlesSourceType.none);
      expect(controller.subtitlesLines, isEmpty);
    } finally {
      controller.dispose();
    }
  });

  for (final autoPlay in [false, true]) {
    test('source setup awaits initial seek with autoPlay=$autoPlay', () async {
      final controller = BetterPlayerController(BetterPlayerConfiguration(
        autoPlay: autoPlay,
        startAt: const Duration(seconds: 40),
        handleLifecycle: false,
        allowedScreenSleep: true,
      ));
      var setupCompleted = false;
      final setup = controller
          .setupDataSource(BetterPlayerDataSource(
            BetterPlayerDataSourceType.network,
            'https://example.com/video.mp4',
            videoFormat: BetterPlayerVideoFormat.other,
          ))
          .then((_) => setupCompleted = true);
      try {
        await platform.seekStarted.future;
        await Future<void>.delayed(Duration.zero);
        expect(setupCompleted, isFalse,
            reason: 'The caller must not race a pending resume seek.');
        platform.seekReleased.complete();
        await setup;
        expect(controller.videoPlayerController!.value.isPlaying, autoPlay);
        expect(platform.playing, autoPlay);

        // Videre starts the paused configuration explicitly after setup.
        // A late completion of the initial seek must not pause that playback.
        if (!autoPlay) await controller.play();
        await Future<void>.delayed(Duration.zero);
        expect(platform.playing, isTrue);
        expect(controller.videoPlayerController!.value.isPlaying, isTrue);
        expect(platform.commands.last, 'play');
        expect(controller.videoPlayerController!.value.position,
            const Duration(seconds: 40));
      } finally {
        if (!platform.seekReleased.isCompleted)
          platform.seekReleased.complete();
        await setup;
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }

  for (final initiallyPlaying in [false, true]) {
    test(
        'pending seek preserves a newer playback command from $initiallyPlaying',
        () async {
      final controller = BetterPlayerController(BetterPlayerConfiguration(
        autoPlay: initiallyPlaying,
        handleLifecycle: false,
        allowedScreenSleep: true,
      ));
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/video.mp4',
        videoFormat: BetterPlayerVideoFormat.other,
      ));
      final seek = controller.seekTo(const Duration(seconds: 40));
      try {
        await platform.seekStarted.future;
        if (initiallyPlaying) {
          await controller.pause();
        } else {
          await controller.play();
        }
        platform.seekReleased.complete();
        await seek;
        expect(platform.playing, !initiallyPlaying);
        expect(controller.videoPlayerController!.value.isPlaying,
            !initiallyPlaying);
      } finally {
        if (!platform.seekReleased.isCompleted)
          platform.seekReleased.complete();
        await seek;
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }

  test('pending seek can finish after the player is disposed', () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
      autoPlay: false,
      handleLifecycle: false,
      allowedScreenSleep: true,
    ));
    await controller.setupDataSource(BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      'https://example.com/video.mp4',
      videoFormat: BetterPlayerVideoFormat.other,
    ));
    final seek = controller.seekTo(const Duration(seconds: 40));
    await platform.seekStarted.future;
    controller.dispose();
    await Future<void>.delayed(Duration.zero);
    platform.seekReleased.complete();
    await seek;
    expect(platform.commands.last, 'seek-completed');
  });

  test('a replaced source ignores completion of its old pending seek',
      () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
      autoPlay: false,
      handleLifecycle: false,
      allowedScreenSleep: true,
    ));
    final events = <BetterPlayerEventType>[];
    controller
        .addEventsListener((event) => events.add(event.betterPlayerEventType));
    await controller.setupDataSource(BetterPlayerDataSource(
      BetterPlayerDataSourceType.network,
      'https://example.com/long.mp4',
      videoFormat: BetterPlayerVideoFormat.other,
    ));
    final seek = controller.seekTo(const Duration(seconds: 40));
    try {
      await platform.seekStarted.future;
      platform.duration = const Duration(seconds: 30);
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/short.mp4',
        videoFormat: BetterPlayerVideoFormat.other,
      ));
      events.clear();
      platform.commands.clear();
      platform.seekReleased.complete();
      await seek;

      expect(events, isNot(contains(BetterPlayerEventType.finished)),
          reason: 'An old seek must not advance the new video queue entry.');
      expect(controller.videoPlayerController!.value.position, Duration.zero);
      expect(events, isNot(contains(BetterPlayerEventType.seekTo)));
      expect(platform.commands, ['seek-completed']);
    } finally {
      if (!platform.seekReleased.isCompleted) platform.seekReleased.complete();
      await seek;
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
    }
  });

  for (final pauseDuringSeek in [false, true]) {
    test('replay from the end respects pause during seek: $pauseDuringSeek',
        () async {
      final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false,
        handleLifecycle: false,
        allowedScreenSleep: true,
      ));
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/video.mp4',
        videoFormat: BetterPlayerVideoFormat.other,
      ));
      final native = controller.videoPlayerController!;
      native.value = native.value.copyWith(position: native.value.duration);
      final seek = controller.seekTo(Duration.zero);
      try {
        await platform.seekStarted.future;
        if (pauseDuringSeek) await controller.pause();
        platform.seekReleased.complete();
        await seek;
        expect(platform.playing, !pauseDuringSeek);
        expect(native.value.isPlaying, !pauseDuringSeek);
      } finally {
        if (!platform.seekReleased.isCompleted)
          platform.seekReleased.complete();
        await seek;
        controller.dispose();
        await Future<void>.delayed(Duration.zero);
      }
    });
  }
}
