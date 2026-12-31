import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/models/playback_pitch.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/format_stream.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' hide PlayerState;
import 'package:river_player/river_player.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _VideoWithoutAutostart extends VideoPlayerCubit {
  _VideoWithoutAutostart(super.initialState, super.player, super.settings);

  late Future<void> sourceSetup;

  @override
  void onInit() {}

  @override
  Future<void> playVideo(bool offline,
      {Duration? startAt,
      bool preservePlaybackIntent = false,
      bool recoveringPlayback = false}) {
    return sourceSetup = super.playVideo(offline,
        startAt: startAt,
        preservePlaybackIntent: preservePlaybackIntent,
        recoveringPlayback: recoveringPlayback);
  }
}

class _RetainedAudioPlayer implements AudioPlayer {
  @override
  bool get androidMusicGainEnabled => false;

  @override
  bool skipSilenceEnabled = false;

  @override
  Future<void> setSkipSilenceEnabled(bool value) async {
    skipSilenceEnabled = value;
  }

  @override
  double volume = 1;

  @override
  Future<void> setVolume(double value) async {
    volume = value;
  }

  bool nativePlaying = false;
  double nativeSpeed = 1;
  double nativePitch = 1;
  ProcessingState nativeProcessingState = ProcessingState.idle;
  Duration nativePosition = Duration.zero;
  Duration? nativeDuration;
  final pitchesAtPlay = <double>[];
  final speedCalls = <double>[];
  final speedsAtPlay = <double>[];
  final sources = <AudioSource>[];
  Completer<Duration?>? heldSource;

  @override
  double get speed => nativeSpeed;

  @override
  int? get androidAudioSessionId => null;

  @override
  Stream<int?> get androidAudioSessionIdStream => const Stream.empty();

  @override
  ProcessingState get processingState => nativeProcessingState;

  @override
  bool get playing => nativePlaying;

  @override
  Duration get position => nativePosition;

  @override
  Duration? get duration => nativeDuration;

  @override
  Future<Duration?> setAudioSource(AudioSource source,
      {bool preload = true,
      int? initialIndex,
      Duration? initialPosition}) async {
    sources.add(source);
    nativePosition = initialPosition ?? Duration.zero;
    nativeProcessingState = ProcessingState.loading;
    final duration = heldSource == null
        ? const Duration(minutes: 1)
        : await heldSource!.future;
    nativeProcessingState = ProcessingState.ready;
    return nativeDuration = duration;
  }

  @override
  Future<void> setSpeed(double speed) async {
    nativeSpeed = speed;
    speedCalls.add(speed);
  }

  @override
  Future<void> setPitch(double pitch) async => nativePitch = pitch;

  @override
  double get pitch => nativePitch;

  @override
  Future<bool> playReady({
    required bool Function() canPlay,
    required void Function(Object) onError,
    bool preferAndroidMusicOffload = false,
  }) async {
    if (!canPlay()) return false;
    await play();
    return true;
  }

  @override
  Future<void> play() async {
    nativePlaying = true;
    speedsAtPlay.add(nativeSpeed);
    pitchesAtPlay.add(nativePitch);
  }

  @override
  Future<void> pause() async => nativePlaying = false;

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AudioWithoutAutostart extends AudioPlayerCubit {
  final _RetainedAudioPlayer native;

  _AudioWithoutAutostart(
      super.initialState, super.player, super.settings, this.native);

  @override
  void onInit() {}

  @override
  void initPlayer() => audioPlayer ??= native;
}

Video _video(String id) => Video(
      videoId: id,
      lengthSeconds: 60,
      adaptiveFormats: [],
      formatStreams: [
        FormatStream('https://instance.example/$id-360.mp4', '18', 'video/mp4',
            'medium', 'mp4', null, '360p', '360p', '640x360'),
        FormatStream('https://instance.example/$id-144.mp4', '17', 'video/mp4',
            'small', 'mp4', null, '144p', '144p', '256x144'),
      ],
    );

Future<void> _flush() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const nativeChannel = MethodChannel('better_player_channel');
  const events = MethodChannel('better_player_channel/videoEvents1');
  const wakelockChannel =
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;
  late double nativeVideoSpeed;
  late double nativeVideoVolume;
  late double nativeVideoPitch;
  late Size? nativeVideoSize;
  late bool rejectDoubleSpeed;
  Completer<void>? pendingVideoSpeed;
  double? delayedVideoSpeed;
  Completer<void>? pendingVideoSource;
  late int videoPitchCalls;
  late List<double> videoSpeedCalls;
  late List<String> videoSources;
  late List<int> videoSeeks;
  late int nativeVideoPosition;
  late bool nativeVideoPlaying;
  late int videoPlayCalls;
  late List<({double rate, bool audio})> reverseStarts;
  late List<({bool resume, bool commitTarget})> reverseStops;
  late bool nativeReverseReady;
  Completer<void>? nextReverseStart;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    const server = Server(url: 'https://instance.example');
    await db.upsertServer(server);
    await db.useServer(server);
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setUseDash(false);
    // Use combined streams for audio as well, without any network requests.
    player = TestPlayerCubit(PlayerState.init(null), settings);
    nativeVideoSpeed = 1;
    nativeVideoVolume = 1;
    nativeVideoPitch = 1;
    nativeVideoSize = const Size(640, 360);
    rejectDoubleSpeed = false;
    pendingVideoSpeed = null;
    delayedVideoSpeed = null;
    pendingVideoSource = null;
    videoPitchCalls = 0;
    videoSpeedCalls = [];
    videoSources = [];
    videoSeeks = [];
    nativeVideoPosition = 0;
    nativeVideoPlaying = false;
    videoPlayCalls = 0;
    reverseStarts = [];
    reverseStops = [];
    nativeReverseReady = true;
    nextReverseStart = null;
    messenger.setMockMessageHandler(
        wakelockChannel,
        (_) async =>
            const StandardMessageCodec().encodeMessage(<Object?>[null]));
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(nativeChannel, (call) async {
      if (call.method == 'create') return {'textureId': 1};
      if (call.method == 'position') return nativeVideoPosition;
      if (call.method == 'play') {
        nativeVideoPlaying = true;
        videoPlayCalls++;
      }
      if (call.method == 'pause') nativeVideoPlaying = false;
      if (call.method == 'startReversePlayback') {
        reverseStarts.add((
          rate: call.arguments['rate'] as double,
          audio: call.arguments['playAudio'] as bool,
        ));
        if (!nativeReverseReady) return false;
        nativeVideoPlaying = false;
        await nextReverseStart?.future;
        return true;
      }
      if (call.method == 'stopReversePlayback') {
        final resume = call.arguments['resume'] as bool;
        reverseStops.add((
          resume: resume,
          commitTarget: call.arguments['commitTarget'] as bool,
        ));
        nativeVideoPlaying = resume;
        return nativeVideoPosition;
      }
      if (call.method == 'seekTo') {
        final location = call.arguments['location'] as int;
        videoSeeks.add(location);
        nativeVideoPosition = location;
      }
      if (call.method == 'setVolume') {
        nativeVideoVolume = (call.arguments['volume'] as num).toDouble();
      }
      if (call.method == 'setPitch') {
        videoPitchCalls++;
        nativeVideoPitch = (call.arguments['pitch'] as num).toDouble();
      }
      if (call.method == 'setSpeed') {
        final speed = (call.arguments['speed'] as num).toDouble();
        if (speed == delayedVideoSpeed) await pendingVideoSpeed?.future;
        if (rejectDoubleSpeed && speed == 2) {
          throw PlatformException(code: 'speed_rejected');
        }
        nativeVideoSpeed = speed;
        videoSpeedCalls.add(nativeVideoSpeed);
      }
      if (call.method == 'setDataSource') {
        videoSources.add(call.arguments['dataSource']['uri'] as String);
        await pendingVideoSource?.future;
        // Native players retain their rate across sources. The Dart wrapper
        // independently resets its value to 1, so asserting the UI is not enough.
        final size = nativeVideoSize;
        await messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope({
              'event': 'initialized',
              'duration': 60000,
              if (size != null) 'width': size.width,
              if (size != null) 'height': size.height,
              'isLiveStream': false,
            }),
            (_) {});
      }
      return null;
    });
  });

  tearDown(() async {
    await _flush();
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
    messenger.setMockMethodCallHandler(nativeChannel, null);
    messenger.setMockMethodCallHandler(events, null);
    messenger.setMockMessageHandler(wakelockChannel, null);
  });

  _VideoWithoutAutostart videoCubit() => _VideoWithoutAutostart(
        VideoPlayerState(
            video: _video('first'),
            colors: ColorScheme.fromSeed(seedColor: Colors.blue),
            overFlowTextColor: Colors.white,
            key: GlobalKey()),
        player,
        settings,
      );

  test('desktop volume reaches new and playing video decoders', () async {
    player.setDesktopVolume(0.35);
    final video = videoCubit();
    try {
      await video.playVideo(false);
      expect(nativeVideoVolume, 0.35);
      player.setDesktopVolume(0);
      await _flush();
      expect(nativeVideoVolume, 0);
      player.setDesktopVolume(0.6);
      await _flush();
      expect(nativeVideoVolume, 0.6);
      video.toggleVolume(false);
      await _flush();
      expect(nativeVideoVolume, 0);
      video.toggleVolume(true);
      await _flush();
      expect(nativeVideoVolume, 0.6);
    } finally {
      await video.close();
    }
  });

  test('fresh Android VOD skips default tuning and a reused decoder resets it',
      () async {
    final video = videoCubit();
    try {
      await video.playVideo(false);
      expect(videoSpeedCalls, isEmpty);
      expect(videoPitchCalls, 0);
      expect((nativeVideoSpeed, nativeVideoPitch), (1.0, 1.0));
      expect(nativeVideoPlaying, isTrue);

      await video.setSpeed(1.5);
      video.setPitchSemitones(12);
      await _flush();
      expect((nativeVideoSpeed, nativeVideoPitch), (1.5, 2.0));
      video.switchVideo(_video('second'));
      await video.sourceSetup;
      expect(videoSpeedCalls, [1.5, 1.0]);
      expect(videoPitchCalls, 2);
      expect((nativeVideoSpeed, nativeVideoPitch), (1.0, 1.0));
    } finally {
      await video.close();
    }
  });

  test('a rejected choice preserves the last accepted video speed', () async {
    await settings.setRememberPlayBackSpeed(true);
    final video = videoCubit();
    try {
      await video.playVideo(false);
      await video.setSpeed(1.25);
      rejectDoubleSpeed = true;

      await video.setSpeed(2);

      expect(nativeVideoSpeed, 1.25);
      expect(video.getSpeed(), 1.25);
      expect(player.state.speed, 1.25);
      expect(settings.state.lastSpeed, 1.25);
    } finally {
      await video.close();
    }
  });

  test('an accepted speed survives rejection of the next pending choice',
      () async {
    final video = videoCubit();
    final first = Completer<void>();
    try {
      await video.playVideo(false);
      delayedVideoSpeed = 1.25;
      pendingVideoSpeed = first;
      rejectDoubleSpeed = true;

      final accepted = video.setSpeed(1.25);
      final rejected = video.setSpeed(2);
      await _flush();
      expect(videoSpeedCalls, isEmpty);
      expect(settings.state.lastSpeed, 1);
      first.complete();
      await Future.wait([accepted, rejected]);

      expect(videoSpeedCalls, [1.25]);
      expect(video.getSpeed(), 1.25);
      expect(player.state.speed, 1.25);
      expect(settings.state.lastSpeed, 1.25);
    } finally {
      if (!first.isCompleted) first.complete();
      await video.close();
    }
  });

  test('a speed acknowledged after a source switch belongs to the old video',
      () async {
    final video = videoCubit();
    final first = Completer<void>();
    try {
      await settings.setRememberPlayBackSpeed(true);
      await video.playVideo(false);
      delayedVideoSpeed = 1.75;
      pendingVideoSpeed = first;
      final stale = video.setSpeed(1.75);
      await _flush();

      video.switchVideo(_video('second'));
      await _flush();
      expect(videoSources.last, contains('second'));
      final current = video.setSpeed(1.5);
      first.complete();
      await Future.wait([stale, current, video.sourceSetup]);

      expect(nativeVideoSpeed, 1.5);
      expect(video.getSpeed(), 1.5);
      expect(player.state.speed, 1.5);
      expect(settings.state.lastSpeed, 1.5);
      expect(videoSpeedCalls, [1.75, 1, 1.5]);
    } finally {
      if (!first.isCompleted) first.complete();
      await video.close();
    }
  });

  for (final offline in [false, true]) {
    test(
        'a rejected loading speed preserves the accepted rate with offline=$offline',
        () async {
      final video = videoCubit();
      final loaded = Completer<void>();
      try {
        await settings.setRememberPlayBackSpeed(true);
        await settings.setLastSpeed(1.25);
        pendingVideoSource = loaded;
        if (offline) {
          video.switchToOfflineVideo(const DownloadedVideo(
            videoId: 'saved',
            title: 'Saved',
            lengthSeconds: 60,
            audioOnly: false,
            quality: '720p',
            downloadComplete: true,
            storageUri: 'content://documents/tree/folder/document/saved.webm',
          ));
        } else {
          unawaited(video.playVideo(false));
        }
        await _flush();
        expect(videoSources, hasLength(1));
        rejectDoubleSpeed = true;

        await video.setSpeed(2);
        expect(settings.state.lastSpeed, 1.25);
        loaded.complete();
        await video.sourceSetup;

        expect(nativeVideoSpeed, 1.25);
        expect(video.getSpeed(), 1.25);
        expect(player.state.speed, 1.25);
        expect(settings.state.lastSpeed, 1.25);
      } finally {
        if (!loaded.isCompleted) loaded.complete();
        await video.close();
      }
    });
  }

  test('a rejected base rate after boost restores the prior accepted speed',
      () async {
    final video = videoCubit();
    try {
      await video.playVideo(false);
      await video.setSpeed(1.25);
      final release = video.startSpeedBoost()!;
      await _flush();
      expect(nativeVideoSpeed, 2);

      await video.setSpeed(2);
      rejectDoubleSpeed = true;
      release();
      await _flush();

      expect(nativeVideoSpeed, 1.25);
      expect(video.getSpeed(), 1.25);
      expect(player.state.speed, 1.25);
      expect(settings.state.lastSpeed, 1.25);
    } finally {
      await video.close();
    }
  });

  for (final remember in [false, true]) {
    test('video new source applies native rate with remember=$remember',
        () async {
      await settings.setRememberPlayBackSpeed(remember);
      final video = videoCubit();
      try {
        await video.playVideo(false);
        await video.videoController!.setSpeed(2);
        await _flush();
        expect(nativeVideoSpeed, 2);
        expect(settings.state.lastSpeed, 2);
        video.setPitchSemitones(7);
        await _flush();
        expect(nativeVideoPitch, closeTo(pitchFactorForSemitones(7), 0.000001));
        expect(nativeVideoSpeed, 2);

        video.switchVideo(_video('second'));
        await video.sourceSetup;

        expect(videoSources.last, contains('second'));
        expect(nativeVideoSpeed, remember ? 2 : 1);
        expect(player.state.speed, remember ? 2 : 1);
        expect(videoSpeedCalls.last, remember ? 2 : 1);
        final nextPitch = remember ? 7 : 0;
        expect(nativeVideoPitch,
            closeTo(pitchFactorForSemitones(nextPitch), 0.000001));
        expect(player.state.pitchSemitones, nextPitch);
        expect(video.getPitchSemitones(), nextPitch);
      } finally {
        await video.close();
      }
    });
  }

  test('video speed boost restores the latest chosen rate without saving 2x',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    final video = videoCubit();
    try {
      expect(video.startSpeedBoost(), isNull);
      await video.playVideo(false);
      video.setSpeed(1.25);
      await _flush();
      videoSpeedCalls.clear();

      final release = video.startSpeedBoost();
      expect(release, isNotNull);
      await _flush();
      expect(nativeVideoSpeed, 2);
      expect(video.getSpeed(), 1.25);
      expect(player.state.speed, 1.25);
      expect(settings.state.lastSpeed, 1.25);

      video.setSpeed(1.5);
      await _flush();
      expect(videoSpeedCalls, everyElement(2));
      expect(nativeVideoSpeed, 2);
      expect(video.getSpeed(), 1.5);
      expect(player.state.speed, 1.5);
      expect(settings.state.lastSpeed, 1.5);

      videoSpeedCalls.clear();
      release!();
      await _flush();
      expect(videoSpeedCalls, [1.5]);
      expect(nativeVideoSpeed, 1.5);

      await video.videoController!.pause();
      expect(video.startSpeedBoost(), isNull);
    } finally {
      await video.close();
    }
  });

  test('switching videos clears a speed boost and invalidates its release',
      () async {
    await settings.setRememberPlayBackSpeed(false);
    final video = videoCubit();
    try {
      await video.playVideo(false);
      video.setSpeed(1.75);
      await _flush();

      final releaseFirst = video.startSpeedBoost();
      expect(releaseFirst, isNotNull);
      await _flush();
      expect(nativeVideoSpeed, 2);

      video.switchVideo(_video('second'));
      await video.sourceSetup;
      expect(videoSources.last, contains('second'));
      expect(nativeVideoSpeed, 1);
      expect(player.state.speed, 1);

      final releaseSecond = video.startSpeedBoost();
      expect(releaseSecond, isNotNull);
      await _flush();
      videoSpeedCalls.clear();
      releaseFirst!();
      await _flush();
      expect(videoSpeedCalls, isEmpty);
      expect(nativeVideoSpeed, 2);

      releaseSecond!();
      await _flush();
      expect(videoSpeedCalls, [1]);
      expect(nativeVideoSpeed, 1);
    } finally {
      await video.close();
    }
  });

  test('a rejected speed boost ends the hold and clears the override',
      () async {
    final video = videoCubit();
    try {
      await video.playVideo(false);
      video.setSpeed(1.25);
      await _flush();

      rejectDoubleSpeed = true;
      var endings = 0;
      final release = video.startSpeedBoost(onEnded: () => endings++);
      expect(release, isNotNull);
      await _flush();
      expect(endings, 1);
      expect(nativeVideoSpeed, 1.25);

      video.setSpeed(1.5);
      release!();
      await _flush();
      expect(endings, 1);
      expect(nativeVideoSpeed, 1.5);
    } finally {
      await video.close();
    }
  });

  testWidgets('Android rewind uses the native playhead with sound by default',
      (tester) async {
    final video = (await tester.runAsync(() async {
      final video = videoCubit();
      addTearDown(video.close);
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 10));
      videoSeeks.clear();
      return video;
    }))!;
    // Start the playback poller on the widget test's clock.
    video.pause();
    await tester.pump();
    video.play();
    await tester.pump();
    final forwardPlays = videoPlayCalls;
    final release = video.startRewindHold(rate: 2);
    expect(release, isNotNull);
    await tester.pump();
    expect(reverseStarts, [(rate: 2.0, audio: true)]);
    expect(nativeVideoPlaying, isFalse);
    nativeVideoPosition = 8300;
    await tester.pump(const Duration(milliseconds: 350));
    expect(player.state.position.inMilliseconds, 8300);
    nativeVideoPosition = 8123;
    release!.release();
    await tester.pump();
    expect(reverseStops, [(resume: true, commitTarget: true)]);
    expect(player.state.position.inMilliseconds, 8123);
    expect(nativeVideoPlaying, isTrue);
    expect(videoPlayCalls, forwardPlays);
    expect(videoSeeks, isEmpty);
    video.pause();
    await tester.pump();
  });

  testWidgets(
      'Android touch cancellation resumes without committing the rewind target',
      (tester) async {
    final video = (await tester.runAsync(() async {
      final video = videoCubit();
      addTearDown(video.close);
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 10));
      videoSeeks.clear();
      return video;
    }))!;
    final hold = video.startRewindHold(rate: 2)!;
    await tester.pump();
    expect(nativeVideoPlaying, isFalse);

    hold.cancel();
    await tester.pump();
    expect(reverseStops, [(resume: true, commitTarget: false)]);
    expect(videoSeeks, isEmpty);
    expect(nativeVideoPlaying, isTrue);
  });

  testWidgets('Android cancels a muted rewind even while start is pending',
      (tester) async {
    final video = (await tester.runAsync(() async {
      final video = videoCubit();
      addTearDown(video.close);
      await settings.setVideoRewindAudio(false);
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 10));
      videoSeeks.clear();
      return video;
    }))!;
    final pending = nextReverseStart = Completer<void>();
    final release = video.startRewindHold(rate: 1);
    expect(release, isNotNull);
    await tester.pump();
    expect(reverseStarts, [(rate: 1.0, audio: false)]);
    video.pause();
    await tester.pump();
    expect(reverseStops, [(resume: false, commitTarget: false)]);
    pending.complete();
    release!.release();
    await tester.pump();
    expect(reverseStops, [(resume: false, commitTarget: false)]);
    expect(videoSeeks, isEmpty);
    expect(nativeVideoPlaying, isFalse);
  });

  testWidgets('Android leaves forward playback alone if reverse is unavailable',
      (tester) async {
    final video = (await tester.runAsync(() async {
      final video = videoCubit();
      addTearDown(video.close);
      await video.playVideo(false);
      await video.seek(const Duration(seconds: 10));
      videoSeeks.clear();
      return video;
    }))!;
    nativeReverseReady = false;
    var ended = 0;
    final release = video.startRewindHold(rate: 2, onEnded: () => ended++);
    await tester.pump();
    expect(ended, 1);
    release!.release();
    await tester.pump();
    expect(reverseStops, isEmpty);
    expect(videoSeeks, isEmpty);
    expect(nativeVideoPlaying, isTrue);
    video.pause();
    await tester.pump();
  });

  test('fullscreen uses a safe aspect ratio without decoder dimensions',
      () async {
    nativeVideoSize = null;
    final video = videoCubit();
    try {
      await video.playVideo(false);
      await _flush();
      expect(player.state.aspectRatio, 16 / 9);
      video.onEnterFullScreen();
      expect(video.videoController!.getAspectRatio(), 16 / 9);
    } finally {
      await video.close();
    }
  });

  testWidgets('a same-video reload clears the speed boost before release',
      (tester) async {
    final video = await tester.runAsync(() async {
      await player.close();
      player = TestPlayerCubit(
          PlayerState.init(null).copyWith(
            currentlyPlaying: _video('first'),
            isMini: false,
            isHidden: false,
          ),
          settings);
      final video = videoCubit();
      addTearDown(video.close);
      await video.playVideo(false);
      video.setSpeed(1.25);
      await _flush();
      return video;
    });
    app_main.darkColorScheme = const ColorScheme.dark();
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 390,
              height: 220,
              child: PlayerControls(mediaPlayerCubit: video),
            ),
          ),
        ),
      ),
    ));
    final bounds = tester.getRect(find.byType(PlayerControls));
    final hold =
        await tester.startGesture(bounds.topRight + const Offset(-40, 60));
    try {
      await tester.pump(kLongPressTimeout);
      expect(nativeVideoSpeed, 2);
      expect(find.text('2×'), findsOneWidget);

      await tester.runAsync(() async {
        await video!.playVideo(false);
        await _flush();
      });
      await tester.pump();
      expect(videoSources, hasLength(2));
      expect(nativeVideoSpeed, 1.25);
      expect(player.state.isPlaying, isTrue);
      expect(find.text('2×'), findsNothing);
    } finally {
      await hold.up();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  test('offline audio uses the persisted document URI', () async {
    const uri = 'content://documents/tree/folder/document/audio.webm';
    await player.close();
    player = TestPlayerCubit(
        PlayerState.init(null).copyWith(isAudio: true), settings);
    final native = _RetainedAudioPlayer();
    final audio = _AudioWithoutAutostart(
        const AudioPlayerState(
            offlineVideo: DownloadedVideo(
                videoId: 'offline',
                title: 'Offline',
                audioOnly: true,
                lengthSeconds: 60,
                quality: '720p',
                downloadComplete: true,
                storageUri: uri)),
        player,
        settings,
        native);
    try {
      await audio.playVideo(true);
      expect((native.sources.single as UriAudioSource).uri.toString(), uri);
    } finally {
      await audio.close();
    }
  });

  test(
      'video pause/resume and same-video source changes retain the chosen rate',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    final video = videoCubit();
    try {
      await video.playVideo(false);
      await video.videoController!.setSpeed(1.75);
      video.setPitchSemitones(-5);
      await _flush();
      await video.videoController!.pause();
      // A stored preference must not override the current video's rate on resume.
      await settings.setLastSpeed(2.5);
      await video.videoController!.play();
      await _flush();
      expect(nativeVideoSpeed, 1.75);

      await video.videoController!.pause();
      await video.videoController!.setSpeed(1.75);
      expect(video.isPlaying(), isFalse);
      await video.videoController!.play();
      await video.selectVideoTrack(1);
      await _flush();
      expect(nativeVideoSpeed, 1.75);
      expect(video.getSpeed(), 1.75);
      expect(video.isPlaying(), isTrue);
      expect(nativeVideoPitch, closeTo(pitchFactorForSemitones(-5), 0.000001));
      expect(player.state.pitchSemitones, -5);

      await video.playVideo(false);
      await _flush();
      expect(nativeVideoSpeed, 1.75);
      expect(video.getSpeed(), 1.75);
    } finally {
      await video.close();
    }
  });

  for (final remember in [false, true]) {
    test('audio new source applies rate before play with remember=$remember',
        () async {
      await settings.setRememberPlayBackSpeed(remember);
      await player.close();
      player = TestPlayerCubit(
          PlayerState.init(null).copyWith(isAudio: true), settings);
      final native = _RetainedAudioPlayer();
      final audio = _AudioWithoutAutostart(
          AudioPlayerState(video: _video('first')), player, settings, native);
      try {
        await audio.playVideo(false);
        audio.setSpeed(2);
        audio.setPitchSemitones(-12);
        await _flush();
        expect(native.nativePitch, 0.5);
        expect(native.nativeSpeed, 2);
        audio.switchVideo(_video('second'));
        await _flush();
        expect(native.sources, hasLength(2));
        expect(native.nativeSpeed, remember ? 2 : 1);
        expect(native.speedsAtPlay.last, remember ? 2 : 1);
        expect(native.nativePitch, remember ? 0.5 : 1);
        expect(native.pitchesAtPlay.last, remember ? 0.5 : 1);
        expect(player.state.pitchSemitones, remember ? -12 : 0);
      } finally {
        await audio.close();
      }
    });
  }

  for (final newVideo in [false, true]) {
    test('audio honors a speed change while loading with newVideo=$newVideo',
        () async {
      await player.close();
      player = TestPlayerCubit(
          PlayerState.init(null).copyWith(isAudio: true), settings);
      final native = _RetainedAudioPlayer();
      final audio = _AudioWithoutAutostart(
          AudioPlayerState(video: _video('first')), player, settings, native);
      try {
        await audio.playVideo(false);
        audio.setSpeed(1.75);
        await _flush();

        final held = native.heldSource = Completer<Duration?>();
        if (newVideo) {
          audio.switchVideo(_video('second'));
        } else {
          unawaited(audio.playVideo(false));
        }
        await _flush();
        expect(native.sources, hasLength(2));
        expect(native.speedsAtPlay, hasLength(1));
        audio.setSpeed(2.25);
        audio.setPitchSemitones(12);
        held.complete(const Duration(minutes: 1));
        await _flush();

        expect(native.nativeSpeed, 2.25);
        expect(native.speedsAtPlay, [1, 2.25]);
        expect(native.nativePitch, 2);
        expect(native.pitchesAtPlay, [1, 2]);
      } finally {
        await audio.close();
      }
    });
  }
  test(
      'audio resume and same-video reload preserve speed; cancelled load cannot reset it',
      () async {
    await player.close();
    player = TestPlayerCubit(
        PlayerState.init(null).copyWith(isAudio: true), settings);
    final native = _RetainedAudioPlayer();
    final audio = _AudioWithoutAutostart(
        AudioPlayerState(video: _video('first')), player, settings, native);
    try {
      await audio.playVideo(false);
      audio.setSpeed(1.75);
      await _flush();
      audio.pause();
      audio.play();
      await audio.playVideo(false);
      expect(native.nativeSpeed, 1.75);
      expect(native.speedsAtPlay.last, 1.75);

      final held = native.heldSource = Completer<Duration?>();
      audio.switchVideo(_video('second'));
      await _flush();
      final callsBeforeStop = native.speedCalls.length;
      await audio.stopForProxyChange();
      held.complete(const Duration(minutes: 1));
      await _flush();
      expect(native.speedCalls, hasLength(callsBeforeStop));
      expect(native.nativeSpeed, 1.75);
    } finally {
      await audio.close();
    }
  });

  for (final remember in [false, true]) {
    test('speed follows video/audio mode changes with remember=$remember',
        () async {
      await settings.setRememberPlayBackSpeed(remember);
      final video = videoCubit();
      final native = _RetainedAudioPlayer();
      AudioPlayerCubit? audio;
      VideoPlayerCubit? replacement;
      try {
        await video.playVideo(false);
        await video.videoController!.setSpeed(1.25);
        await _flush();
        await video.close();
        player.setAudio(true);
        audio = _AudioWithoutAutostart(
            AudioPlayerState(video: _video('first')), player, settings, native);
        await audio.playVideo(false);
        expect(native.nativeSpeed, 1.25);
        expect(player.state.speed, 1.25);

        audio.setSpeed(1.75);
        await _flush();
        await audio.close();
        player.setAudio(false);
        replacement = videoCubit();
        await replacement.playVideo(false);
        await _flush();
        expect(nativeVideoSpeed, 1.75);
        expect(player.state.speed, 1.75);

        replacement.switchVideo(_video('second'));
        await _flush();
        expect(nativeVideoSpeed, remember ? 1.75 : 1);
        expect(player.state.speed, remember ? 1.75 : 1);
      } finally {
        if (!video.isClosed) await video.close();
        if (audio != null && !audio.isClosed) await audio.close();
        await replacement?.close();
      }
    });
  }

  test('the same ID can switch between independent video and Music settings',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    final video = videoCubit();
    final native = _RetainedAudioPlayer();
    final first = _video('first');
    final song = first.copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    AudioPlayerCubit? audio;
    try {
      await video.playVideo(false);
      await video.setSpeed(1.75);
      video.setPitchSemitones(7);
      await video.close();
      player.setAudio(true);
      audio = _AudioWithoutAutostart(
          AudioPlayerState(video: song), player, settings, native);
      await audio.playVideo(false);
      expect((native.speedsAtPlay.last, native.pitchesAtPlay.last), (1.0, 1.0));
      audio.setSpeed(0.75);
      audio.setPitchSemitones(-12);
      audio.switchVideo(first); // The same ordinary video in audio-only mode.
      await _flush();
      expect(native.speedsAtPlay.last, 1.75);
      expect(native.pitchesAtPlay.last,
          closeTo(pitchFactorForSemitones(7), 0.000001));
      audio.switchVideo(song);
      await _flush();
      expect(
          (native.speedsAtPlay.last, native.pitchesAtPlay.last), (0.75, 0.5));
    } finally {
      if (!video.isClosed) await video.close();
      await audio?.close();
    }
  });

  test(
      'live playback starts neutral and keeps adjustments out of saved video settings',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    final video = videoCubit();
    try {
      await video.playVideo(false);
      await video.setSpeed(1.75);
      video.setPitchSemitones(7);
      video.switchVideo(_video('live').copyWith(liveNow: true));
      await _flush();
      expect((nativeVideoSpeed, nativeVideoPitch), (1.0, 1.0));
      video.setSpeed(1.25);
      video.setPitchSemitones(-12);
      await _flush();
      video.switchVideo(_video('next'));
      await _flush();
      expect(nativeVideoSpeed, 1.75);
      expect(nativeVideoPitch, closeTo(pitchFactorForSemitones(7), 0.000001));
    } finally {
      await video.close();
    }
  });

  test(
      'late native notifications cannot replace a newer choice or Music settings',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    final song = _video('first').copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    final video = videoCubit();
    try {
      video.switchVideo(song);
      await _flush();
      video.setSpeed(1.75);
      video.setPitchSemitones(12);
      await _flush();
      video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.setSpeed,
          parameters: {'speed': 1.25}));
      video.onVideoListener(BetterPlayerEvent(BetterPlayerEventType.setPitch,
          parameters: {'pitch': 0.5}));
      expect((player.state.speed, player.state.pitchSemitones), (1.75, 12));
      player.setAudio(true);
      await video.videoController!.setSpeed(1.5);
      await video.videoController!.setPitch(0.5);
      expect(settings.state.playbackSpeed(music: true), 1);
      expect(settings.state.playbackPitch(music: true), 0);
      expect(settings.state.playbackSpeed(music: false), 1.75);
      expect(settings.state.playbackPitch(music: false), 12);
    } finally {
      await video.close();
    }
  });

  test('speed chosen before native creation survives a mode change', () async {
    final video = videoCubit();
    final native = _RetainedAudioPlayer();
    AudioPlayerCubit? audio;
    try {
      player.playbackTuningFor(_video('first'));
      video.setSpeed(1.5);
      expect(videoSpeedCalls, isEmpty);
      expect(player.state.speed, 1.5);
      await video.close();
      player.setAudio(true);
      audio = _AudioWithoutAutostart(
          AudioPlayerState(video: _video('first')), player, settings, native);
      await audio.playVideo(false);
      expect(native.nativeSpeed, 1.5);
      expect(player.state.speed, 1.5);
    } finally {
      if (!video.isClosed) await video.close();
      await audio?.close();
    }
  });

  test('pitch follows video/audio mode changes for the same video', () async {
    final video = videoCubit();
    final native = _RetainedAudioPlayer();
    AudioPlayerCubit? audio;
    VideoPlayerCubit? replacement;
    try {
      await video.playVideo(false);
      video.setPitchSemitones(7);
      await _flush();
      await video.close();
      player.setAudio(true);
      audio = _AudioWithoutAutostart(
          AudioPlayerState(video: _video('first')), player, settings, native);
      await audio.playVideo(false);
      expect(native.nativePitch, closeTo(pitchFactorForSemitones(7), 0.000001));
      expect(audio.getPitchSemitones(), 7);

      audio.setPitchSemitones(-5);
      await _flush();
      await audio.close();
      player.setAudio(false);
      replacement = videoCubit();
      await replacement.playVideo(false);
      await _flush();
      expect(nativeVideoPitch, closeTo(pitchFactorForSemitones(-5), 0.000001));
      expect(replacement.getPitchSemitones(), -5);
      expect(player.state.pitchSemitones, -5);
    } finally {
      if (!video.isClosed) await video.close();
      if (audio != null && !audio.isClosed) await audio.close();
      await replacement?.close();
    }
  });

  test('unsupported platforms load video without calling the pitch bridge',
      () async {
    await settings.setRememberPlayBackSpeed(true);
    await settings.setLastPitch(7, music: false);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final video = videoCubit();
    try {
      await video.playVideo(false);
      video.setPitchSemitones(12);
      await _flush();
      expect(videoSources, isNotEmpty);
      expect(videoPitchCalls, 0);
      expect(video.getPitchSemitones(), 0);
      expect(player.state.pitchSemitones, 0);
    } finally {
      await video.close();
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('pitch selected before decoder creation is applied when video loads',
      () async {
    final video = videoCubit();
    video.videoController = BetterPlayerController(
        const BetterPlayerConfiguration(allowedScreenSleep: true));
    try {
      player.playbackTuningFor(_video('first'));
      video.setPitchSemitones(12);
      await _flush();
      expect(videoPitchCalls, 0);
      expect(player.state.pitchSemitones, 12);
      await video.playVideo(false);
      await _flush();
      expect(nativeVideoPitch, 2);
      expect(video.getPitchSemitones(), 12);
    } finally {
      await video.close();
    }
  });
}
