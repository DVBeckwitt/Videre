import 'dart:async';
import 'dart:ui' show AppLifecycleState, Size;

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:river_player/river_player.dart';
import 'package:river_player/src/video_player/video_player.dart';

class _DelayedPlayPlatform extends VideoPlayerPlatform {
  final streams = <int, StreamController<VideoEvent>>{};
  final pendingPlays = <Completer<void>>[];
  Completer<void>? heldPause;
  int nextId = 0;
  Completer<Duration>? heldPosition;
  Completer<DateTime?>? heldAbsolutePosition;
  Completer<void> positionStarted = Completer<void>();
  Completer<void> absolutePositionStarted = Completer<void>();
  Duration position = const Duration(seconds: 1);
  Completer<void>? heldCreate;
  bool holdInitialization = false;
  final pendingSources = <int, DataSource>{};
  final audioSelections = <(int?, String?, int?)>[];
  bool audioSelectionSucceeds = true;

  void reset() {
    pendingPlays.clear();
    heldPause = null;
    heldPosition = null;
    heldAbsolutePosition = null;
    positionStarted = Completer<void>();
    absolutePositionStarted = Completer<void>();
    position = const Duration(seconds: 1);
    heldCreate = null;
    holdInitialization = false;
    pendingSources.clear();
    audioSelections.clear();
    audioSelectionSucceeds = true;
  }

  @override
  Future<void> init() async {}

  @override
  Future<int?> create({
    BetterPlayerBufferingConfiguration? bufferingConfiguration,
  }) async {
    final id = ++nextId;
    streams[id] = StreamController<VideoEvent>.broadcast();
    await heldCreate?.future;
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int? textureId) =>
      streams[textureId]!.stream;

  @override
  Future<void> setDataSource(int? textureId, DataSource source) async {
    if (holdInitialization) {
      pendingSources[textureId!] = source;
      return;
    }
    initialize(textureId!, source);
  }

  void initialize(int textureId, DataSource source) {
    streams[textureId]!.add(VideoEvent(
      key: source.key,
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 3),
    ));
  }

  @override
  Future<void> dispose(int? textureId) async =>
      streams.remove(textureId)?.close();
  @override
  Future<void> setLooping(int? textureId, bool looping) async {}
  @override
  Future<void> setVolume(int? textureId, double volume) async {}
  @override
  Future<void> play(int? textureId) {
    final pending = Completer<void>();
    pendingPlays.add(pending);
    return pending.future;
  }

  @override
  Future<void> pause(int? textureId) => heldPause?.future ?? Future.value();
  @override
  Future<void> seekTo(int? textureId, Duration? position) async {}
  @override
  Future<void> setTrackParameters(
      int? textureId, int? width, int? height, int? bitrate) async {}
  @override
  Future<void> setAudioTrack(int? textureId, String? name, int? index) async {
    audioSelections.add((textureId, name, index));
  }

  @override
  Future<bool> confirmAudioTrack(int? textureId, String? name, int? index,
      {String? adaptationSetId, String? language, bool isDash = false}) async {
    await setAudioTrack(textureId, name, index);
    return audioSelectionSucceeds;
  }

  @override
  Future<Duration> getPosition(int? textureId) async {
    if (!positionStarted.isCompleted) positionStarted.complete();
    final held = heldPosition;
    if (held != null) return held.future;
    return position;
  }

  @override
  Future<DateTime?> getAbsolutePosition(int? textureId) async {
    if (!absolutePositionStarted.isCompleted)
      absolutePositionStarted.complete();
    return heldAbsolutePosition?.future;
  }
}

Future<void> trackTimers(Future<void> Function(List<Timer>) body) async {
  final timers = <Timer>[];
  try {
    await runZoned(
      () => body(timers),
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createPeriodicTimer(zone, duration, callback);
          timers.add(timer);
          return timer;
        },
      ),
    );
  } finally {
    for (final timer in timers) {
      timer.cancel();
    }
  }
}

class _LinuxDecoder extends kit.PlatformPlayer {
  _LinuxDecoder({required super.configuration});

  late kit.Media media;
  bool closed = false;

  @override
  Future<void> open(kit.Playable playable, {bool play = true}) async {
    media = playable as kit.Media;
    state = state.copyWith(
        playing: play,
        duration: const Duration(minutes: 2),
        width: 640,
        height: 360);
    widthController.add(state.width);
    heightController.add(state.height);
    durationController.add(state.duration);
  }

  void finish() => completedController.add(true);
  void fail() => errorController.add('Private decoder details');
  void buffer(Duration end) {
    bufferingController.add(true);
    bufferController.add(end);
    bufferingController.add(false);
  }

  @override
  Future<void> play() async => state = state.copyWith(playing: true);
  @override
  Future<void> pause() async => state = state.copyWith(playing: false);
  @override
  Future<void> seek(Duration duration) async =>
      state = state.copyWith(position: duration);
  @override
  Future<void> setVolume(double volume) async =>
      state = state.copyWith(volume: volume);
  @override
  Future<void> setRate(double rate) async => state = state.copyWith(rate: rate);
  @override
  Future<void> setPitch(double pitch) async =>
      state = state.copyWith(pitch: pitch);
  @override
  Future<void> setPlaylistMode(kit.PlaylistMode playlistMode) async =>
      state = state.copyWith(playlistMode: playlistMode);

  @override
  Future<void> dispose() async {
    closed = true;
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _DelayedPlayPlatform();
  VideoPlayerPlatform.instance = platform;
  setUp(platform.reset);

  BetterPlayerController adaptivePlayer() =>
      BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false,
        handleLifecycle: false,
        allowedScreenSleep: true,
      ));

  BetterPlayerDataSource dashSource(String name) => BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/$name.mpd',
        videoFormat: BetterPlayerVideoFormat.dash,
        inlineDashManifest: '<MPD type="static"><Period>'
            '<AdaptationSet mimeType="audio/mp4" lang="en" default="true"/>'
            '<AdaptationSet mimeType="audio/mp4" lang="es"/>'
            '</Period></MPD>',
      );

  Future<void> flush() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  group('Linux video', () {
    late LinuxVideoPlayer linux;
    late int id;
    final decoders = <_LinuxDecoder>[];
    final events = <VideoEvent>[];
    final failures = <PlatformException>[];
    final released = <String>[];
    final originalRoute = LinuxVideoPlayer.openMedia;

    setUp(() async {
      decoders.clear();
      events.clear();
      failures.clear();
      released.clear();
      linux = LinuxVideoPlayer(playerFactory: (configuration) {
        final decoder = _LinuxDecoder(configuration: configuration);
        decoders.add(decoder);
        return kit.Player(platformPlayer: decoder);
      });
      id = await linux.create();
      linux.videoEventsFor(id).listen(events.add,
          onError: (Object error) => failures.add(error as PlatformException));
      LinuxVideoPlayer.openMedia = null;
    });

    tearDown(() async {
      LinuxVideoPlayer.openMedia = originalRoute;
      await linux.dispose(id);
    });

    test('only scoped media reaches the decoder, preserving load identity',
        () async {
      final local = Uri.parse('http://127.0.0.1:12345/manifest.mpd');
      LinuxVideoPlayer.openMedia =
          (uri, headers, current, manifest, podcast) async {
        expect(headers, {'X-Fixture': 'route'});
        expect(podcast, isFalse);
        expect(current(), isTrue);
        expect(manifest, '<MPD/>');
        return (
          uri: local,
          close: () async => released.add(uri.path),
          isRetryableFailure: () => true
        );
      };
      await linux.setVolume(id, 0.25);
      await linux.setLooping(id, true);
      await linux.setDataSource(
          id,
          DataSource(
              sourceType: DataSourceType.network,
              uri: 'https://host.example/media',
              headers: {'X-Fixture': 'route'},
              formatHint: VideoFormat.dash,
              inlineDashManifest: '<MPD/>',
              loadId: 3));
      await flush();
      final decoder = decoders.single;
      expect(decoder.media.httpHeaders, isEmpty);
      expect(decoder.media.uri, local.toString());
      expect(decoder.state.volume, 25);
      expect(decoder.state.playlistMode, kit.PlaylistMode.single);
      expect(decoder.state.playing, isFalse);
      expect(events.single.eventType, VideoEventType.initialized);
      expect(events.single.size, const Size(640, 360));
      await linux.play(id);
      expect(decoder.state.playing, isTrue);
      await linux.setSpeed(id, 1.5);
      await linux.setPitch(id, 0.75);
      await linux.seekTo(id, const Duration(seconds: 11));
      expect(await linux.getPosition(id), const Duration(seconds: 11));
      expect(decoder.state.rate, 1.5);
      expect(decoder.state.pitch, 0.75);
      await linux.pause(id);
      expect(decoder.state.playing, isFalse);
      decoder.buffer(const Duration(seconds: 20));
      await flush();
      expect(events.map((e) => e.eventType), [
        VideoEventType.initialized,
        VideoEventType.bufferingStart,
        VideoEventType.bufferingUpdate,
        VideoEventType.bufferingEnd,
      ]);
      expect(events[2].buffered!.single.end, const Duration(seconds: 20));
      expect(events.every((e) => e.key == 'load:3'), isTrue);
      decoder.fail();
      await flush();
      expect(failures.single.details, containsPair('instanceRetryable', true));
      expect(failures.single.details, containsPair('key', 'load:3'));
      expect(failures.single.message, isNot(contains('Private')));
      expect(released, ['/media']);
      expect(decoder.closed, isTrue);
    });

    test('publisher routes are explicit and cannot carry account headers',
        () async {
      LinuxVideoPlayer.openMedia =
          (uri, headers, current, manifest, podcast) async {
        expect(podcast, isTrue);
        expect(headers, isEmpty);
        expect(manifest, isNull);
        return (
          uri: Uri.parse('http://127.0.0.1:12345/enclosure'),
          close: () async => released.add(uri.path),
          isRetryableFailure: () => false
        );
      };
      for (final sendHeaders in [true, false]) {
        await linux.setDataSource(
            id,
            DataSource(
                sourceType: DataSourceType.network,
                uri: 'https://publisher.example/podcast.mp4',
                podcast: true,
                headers: sendHeaders ? {'X-Fixture': 'route'} : null,
                loadId: sendHeaders ? 1 : 2));
      }
      await flush();
      expect(failures.single.details, containsPair('key', 'load:1'));
      expect(events.single.key, 'load:2');
      expect(decoders.single.media.httpHeaders, isEmpty);
    });

    test('a pending route cannot replace a later local file', () async {
      final started = Completer<void>();
      final ready = Completer<void>();
      LinuxVideoPlayer.openMedia =
          (uri, headers, current, manifest, podcast) async {
        started.complete();
        await ready.future;
        expect(current(), isFalse);
        return (
          uri: Uri.parse('http://127.0.0.1:12345/first'),
          close: () async => released.add(uri.path),
          isRetryableFailure: () => false
        );
      };
      final first = linux.setDataSource(
          id,
          DataSource(
              sourceType: DataSourceType.network,
              uri: 'https://host.example/first',
              loadId: 1));
      await started.future;
      await linux.setDataSource(
          id,
          DataSource(
              sourceType: DataSourceType.file,
              uri: 'file:///tmp/test%20video.mp4',
              loadId: 2));
      ready.complete();
      await first;
      await flush();
      expect(released, ['/first']);
      expect(events.single.key, 'load:2');
      expect(decoders.single.configuration.protocolWhitelist, ['file']);
      decoders.single.finish();
      await flush();
      expect(events.last.eventType, VideoEventType.completed);
      expect(failures, isEmpty);
      await linux.dispose(id);
      expect(decoders.single.closed, isTrue);
    });

    test(
        'network playback needs a loopback route and never opens a remote manifest',
        () async {
      final source = DataSource(
          sourceType: DataSourceType.network,
          uri: 'https://host.example/media',
          loadId: 1);
      await linux.setDataSource(id, source);
      LinuxVideoPlayer.openMedia =
          (uri, headers, current, manifest, podcast) async => (
                uri: uri,
                close: () async => released.add(uri.path),
                isRetryableFailure: () => false
              );
      await linux.setDataSource(id, source);
      await linux.setDataSource(
          id,
          DataSource(
              sourceType: DataSourceType.network,
              uri: 'https://host.example/manifest',
              formatHint: VideoFormat.dash,
              loadId: 2));
      await flush();
      expect(released, ['/media']);
      expect(decoders, isEmpty);
      expect(failures, hasLength(3));
      expect(failures.map((e) => e.details['instanceRetryable']),
          everyElement(isFalse));
    });
  });

  for (final chooseBeforeReady in [false, true]) {
    test('inline audio waits for native creation ($chooseBeforeReady)',
        () async {
      final created = platform.heldCreate = Completer<void>();
      final controller = adaptivePlayer();
      final setup = controller.setupDataSource(dashSource('first'));
      try {
        if (chooseBeforeReady) {
          controller.setAudioTrack(
              BetterPlayerAsmsAudioTrack(id: 1, label: 'es', language: 'es'));
        }
        await flush();
        final beforeCreation = List.of(platform.audioSelections);
        created.complete();
        await setup;
        await flush();
        expect(beforeCreation, isEmpty,
            reason: 'Native creation has not supplied a texture ID yet.');
        expect(platform.audioSelections, [
          (
            platform.nextId,
            chooseBeforeReady ? 'es' : 'en',
            chooseBeforeReady ? 1 : 0
          )
        ]);
      } finally {
        if (!created.isCompleted) created.complete();
        controller.dispose();
        await flush();
      }
    });
  }

  for (final (first, second, preferDub, expected) in [
    ('NO', 'YES', false, 1),
    ('NO', 'YES', true, 0),
    ('NO', 'NO', false, 0),
    ('YES', 'YES', false, null),
  ]) {
    test('HLS audio defaults $first/$second with preferred dub $preferDub',
        () async {
      final controller = adaptivePlayer();
      try {
        await controller.setupDataSource(
          BetterPlayerDataSource(
            BetterPlayerDataSourceType.network,
            'https://instance.example/master.m3u8',
            mediaCompanions: const {'origin': 'https://instance.example'},
            trackManifestLoader: (_) async => '#EXTM3U\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="Dub",LANGUAGE="fr",DEFAULT=$first,AUTOSELECT=YES,URI="fr.m3u8"\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="English",LANGUAGE="en",DEFAULT=$second,AUTOSELECT=YES,URI="en.m3u8"\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=100000,AUDIO="a"\nvideo.m3u8\n',
          ),
          initialAudioTrackSelector: (tracks) =>
              preferDub ? tracks.first : null,
        );
        await flush();
        expect(platform.audioSelections, [
          if (expected != null)
            (platform.nextId, expected == 0 ? 'Dub' : 'English', expected),
        ]);
        expect(controller.betterPlayerAsmsAudioTracks!.map((t) => t.isDefault),
            [first == 'YES', second == 'YES']);
        expect(controller.betterPlayerAsmsAudioTrack?.id, expected);
      } finally {
        controller.dispose();
        await flush();
      }
    });
  }

  test('a rejected audio switch preserves the confirmed selection', () async {
    final controller = adaptivePlayer();
    try {
      await controller.setupDataSource(dashSource('first'));
      await flush();
      expect(controller.betterPlayerAsmsAudioTrack?.language, 'en');
      final target = controller.betterPlayerAsmsAudioTracks!.last;
      platform.audioSelectionSucceeds = false;
      expect(await controller.setAudioTrack(target), isFalse);
      expect(controller.betterPlayerAsmsAudioTrack?.language, 'en');
      platform.audioSelectionSucceeds = true;
      expect(await controller.setAudioTrack(target), isTrue);
      expect(controller.betterPlayerAsmsAudioTrack, same(target));
    } finally {
      controller.dispose();
      await flush();
    }
  });

  test('ambiguous DASH audio leaves the native automatic choice alone',
      () async {
    final controller = adaptivePlayer();
    try {
      await controller.setupDataSource(BetterPlayerDataSource(
        BetterPlayerDataSourceType.network,
        'https://example.com/ambiguous.mpd',
        videoFormat: BetterPlayerVideoFormat.dash,
        inlineDashManifest: '<MPD><Period>'
            '<AdaptationSet mimeType="audio/mp4" lang="en"/>'
            '<AdaptationSet mimeType="audio/mp4" lang="fr"/>'
            '</Period></MPD>',
      ));
      await flush();
      expect(controller.betterPlayerAsmsAudioTracks, hasLength(2));
      expect(platform.audioSelections, isEmpty);
    } finally {
      controller.dispose();
      await flush();
    }
  });

  test('replacement audio waits for its own initialization', () async {
    final controller = adaptivePlayer();
    try {
      await controller.setupDataSource(dashSource('first'));
      platform.audioSelections.clear();
      platform.holdInitialization = true;
      final setup = controller.setupDataSource(dashSource('replacement'));
      await flush();
      controller.setAudioTrack(controller.betterPlayerAsmsAudioTracks!.last);
      final beforeInitialization = List.of(platform.audioSelections);
      final pending = platform.pendingSources.entries.single;
      platform.initialize(pending.key, pending.value);
      await setup;
      await flush();
      expect(beforeInitialization, isEmpty);
      expect(platform.audioSelections, [(pending.key, 'es', 1)]);
    } finally {
      controller.dispose();
      await flush();
    }
  });

  test('disposing discards a pending inline audio selection', () async {
    final controller = adaptivePlayer();
    platform.holdInitialization = true;
    unawaited(controller.setupDataSource(dashSource('pending')));
    await flush();
    final pendingTrack = controller.betterPlayerAsmsAudioTracks!.last;
    final beforeDisposal = List.of(platform.audioSelections);
    controller.dispose();
    await flush();
    platform.audioSelections.clear();
    controller.setAudioTrack(pendingTrack);
    await flush();
    expect(beforeDisposal, isEmpty);
    expect(platform.audioSelections, isEmpty);
  });

  const play = BetterPlayerEventType.play;
  const pause = BetterPlayerEventType.pause;
  for (final (first, next) in [
    (play, pause),
    (pause, play),
    (play, play),
    (play, null),
    (pause, null),
  ]) {
    test(
        'a delayed ${first.name} cannot override ${next?.name ?? 'a new load'}',
        () async {
      final controller = adaptivePlayer();
      final events = <BetterPlayerEventType>[];
      controller.addEventsListener((event) {
        final type = event.betterPlayerEventType;
        if (type == play || type == pause) events.add(type);
      });
      try {
        final source = dashSource('first');
        await controller.setupDataSource(source);
        if (first == pause) platform.heldPause = Completer<void>();
        final pending = first == play ? controller.play() : controller.pause();
        final held = platform.heldPause ?? platform.pendingPlays.single;
        platform.heldPause = null;
        if (next == null) {
          await controller.setupDataSource(source);
        } else if (next == play) {
          final latest = controller.play();
          platform.pendingPlays.last.complete();
          await latest;
        } else {
          await controller.pause();
        }
        held.complete();
        await pending;
        expect(events, [if (next != null) next]);
        expect(controller.isPlaying(), next == play);
        expect(controller.hasCurrentDataSourceStarted, next == play);
      } finally {
        controller.dispose();
        await flush();
      }
    });
  }

  test('pausing during an automatic resume prevents a later restart', () async {
    final controller = BetterPlayerController(const BetterPlayerConfiguration(
        autoPlay: false, allowedScreenSleep: true));
    try {
      await controller.setupDataSource(BetterPlayerDataSource(
          BetterPlayerDataSourceType.podcast,
          'https://publisher.example/episode.mp4'));
      final initial = controller.play();
      platform.pendingPlays.single.complete();
      await initial;
      controller.setAppLifecycleState(AppLifecycleState.paused);
      await flush();
      expect(controller.isPlaying(), isFalse);
      controller.setAppLifecycleState(AppLifecycleState.resumed);
      expect(platform.pendingPlays, hasLength(2));

      await controller.pause();
      platform.pendingPlays.last.complete();
      await flush();
      controller.onPlayerVisibilityChanged(1);
      expect(platform.pendingPlays, hasLength(2));
      expect(controller.isPlaying(), isFalse);
    } finally {
      controller.dispose();
      await flush();
    }
  });

  Future<VideoPlayerController> player() async {
    final controller = VideoPlayerController();
    await controller.setNetworkDataSource('https://example.com/video.mp4');
    return controller;
  }

  test(
      'a pending play cannot restart position polling after pause',
      () => trackTimers((timers) async {
            final controller = await player();
            try {
              final play = controller.play();
              await controller.pause();
              platform.pendingPlays.single.complete();
              await play;

              expect(controller.value.isPlaying, isFalse);
              expect(timers.where((timer) => timer.isActive), isEmpty);
            } finally {
              await controller.dispose();
            }
          }));

  test(
      'a pending play cannot leave a timer after disposal',
      () => trackTimers((timers) async {
            final controller = await player();
            final play = controller.play();
            await controller.dispose();
            platform.pendingPlays.single.complete();
            await play;

            expect(timers.where((timer) => timer.isActive), isEmpty);
          }));

  test(
      'overlapping play completions keep only one position poller',
      () => trackTimers((timers) async {
            final controller = await player();
            try {
              final first = controller.play();
              final second = controller.play();
              platform.pendingPlays[0].complete();
              await first;
              platform.pendingPlays[1].complete();
              await second;

              expect(controller.value.isPlaying, isTrue);
              expect(timers.where((timer) => timer.isActive), hasLength(1));

              await controller.pause();
              expect(timers.where((timer) => timer.isActive), isEmpty);
            } finally {
              await controller.dispose();
            }
          }));

  for (final heldStage in ['position', 'absolute position']) {
    test(
        'a pending $heldStage poll cannot update a replacement source',
        () => trackTimers((timers) async {
              final controller = await player();
              final heldPosition = heldStage == 'position'
                  ? platform.heldPosition = Completer<Duration>()
                  : null;
              final heldAbsolute = heldStage == 'absolute position'
                  ? platform.heldAbsolutePosition = Completer<DateTime?>()
                  : null;
              platform.position = const Duration(seconds: 40);
              try {
                final play = controller.play();
                platform.pendingPlays.last.complete();
                await play;
                await (heldPosition != null
                    ? platform.positionStarted.future
                    : platform.absolutePositionStarted.future);
                await controller.setNetworkDataSource(
                    'https://example.com/replacement.mp4');
                heldPosition?.complete(const Duration(seconds: 40));
                heldAbsolute?.complete(DateTime.utc(2026, 1, 1));
                await Future<void>.delayed(Duration.zero);
                await Future<void>.delayed(Duration.zero);

                expect(controller.value.position, Duration.zero);
                expect(controller.value.absolutePosition, isNull);
                expect(controller.value.isPlaying, isFalse);
                expect(timers.where((timer) => timer.isActive), isEmpty);
              } finally {
                if (heldPosition != null && !heldPosition.isCompleted) {
                  heldPosition.complete(const Duration(seconds: 40));
                }
                if (heldAbsolute != null && !heldAbsolute.isCompleted) {
                  heldAbsolute.complete(null);
                }
                await controller.dispose();
              }
            }));
  }

  test(
      'a pending position poll cannot release a newer seek target',
      () => trackTimers((timers) async {
            final controller = await player();
            final held = platform.heldPosition = Completer<Duration>();
            try {
              final play = controller.play();
              platform.pendingPlays.last.complete();
              await play;
              await platform.positionStarted.future;
              await controller.pause();
              await controller.seekTo(const Duration(seconds: 18));
              held.complete(const Duration(seconds: 40));
              await Future<void>.delayed(Duration.zero);
              await Future<void>.delayed(Duration.zero);

              platform.heldPosition = null;
              platform.position = const Duration(seconds: 12);
              platform.positionStarted = Completer<void>();
              final resume = controller.play();
              platform.pendingPlays.last.complete();
              await resume;
              await platform.positionStarted.future;
              await Future<void>.delayed(Duration.zero);
              await controller.pause();
              expect(controller.value.position, const Duration(seconds: 18),
                  reason: 'A pre-seek poll must not release the seek target; '
                      'the native decoder has not yet reached it.');
            } finally {
              if (!held.isCompleted) held.complete(const Duration(seconds: 40));
              await controller.dispose();
            }
          }));
}
