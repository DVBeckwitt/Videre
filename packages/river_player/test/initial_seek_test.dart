import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/video_player/method_channel_video_player.dart';

class _DelayedSeekPlatform extends VideoPlayerPlatform {
  final streams = <int, StreamController<VideoEvent>>{};
  final commands = <String>[];
  final sources = <({int textureId, DataSource source})>[];
  final trackChanges = <({int? textureId, int? height, int sourceCount})>[];
  Completer<void>? creationReleased;
  Completer<void> seekStarted = Completer<void>();
  Completer<void> seekReleased = Completer<void>();
  bool playing = false;
  bool holdInitialization = false;
  Duration? reportedInitialPosition;
  int nextId = 0;
  Duration duration = const Duration(minutes: 3);

  void reset() {
    commands.clear();
    sources.clear();
    trackChanges.clear();
    creationReleased = null;
    seekStarted = Completer<void>();
    seekReleased = Completer<void>();
    playing = false;
    holdInitialization = false;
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
        ));
  }

  @override
  Future<void> dispose(int? textureId) async =>
      streams.remove(textureId)?.close();

  Future<void> disposeRemainingTextures() async {
    await Future.wait(streams.keys.toList().map(dispose));
  }

  @override
  Future<void> setLooping(int? textureId, bool looping) async {}
  @override
  Future<void> setVolume(int? textureId, double volume) async {}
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
