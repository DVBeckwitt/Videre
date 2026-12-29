import 'dart:async';
import 'dart:collection';

import 'package:back_button_interceptor/back_button_interceptor.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/video_display_mode.dart';
import 'package:clipious/player/models/watch_audio_track.dart';
import 'package:clipious/player/services/watch_local_subtitles.dart';
import 'package:clipious/player/states/audio_player.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/player_controls.dart';
import 'package:clipious/player/states/tv_player_controls.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/player/views/components/flow_floating_mini.dart';
import 'package:clipious/player/views/components/flow_video_gestures.dart';
import 'package:clipious/player/views/components/fullscreen_video_zoom.dart';
import 'package:clipious/player/views/components/mini_player_controls.dart';
import 'package:clipious/player/views/components/minimize_on_swipe_down.dart';
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/player/views/components/seek_preview.dart';
import 'package:clipious/player/views/components/video_display_mode_picker.dart';
import 'package:clipious/player/views/components/watch_chapter_markers.dart';
import 'package:clipious/player/views/tv/components/player_controls.dart';
import 'package:clipious/player/views/tv/components/player_settings.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/video_left_hold.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/models/pair.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:clipious/videos/views/components/flow_watch_body.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _ChapterReads extends UnmodifiableListView<VideoChapter> {
  _ChapterReads(super.source);

  int reads = 0;

  @override
  VideoChapter operator [](int index) {
    reads++;
    return super[index];
  }
}

class _ControlsTestPlayer extends TestPlayerCubit {
  _ControlsTestPlayer(super.initialState, super.settings);

  List<Server>? instanceChoices;
  @override
  String? savedWatchAudioTrackId;
  int choiceRevision = 0;
  int reloads = 0;
  final chosenInstances = <(Server, int)>[];
  final queueModes = <bool>[];
  final seeks = <Duration>[];

  @override
  void seek(Duration position) {
    seeks.add(position);
    super.seek(position);
  }

  @override
  void generatePlayQueue() {
    queueModes.add(musicQueueShuffled);
    super.generatePlayQueue();
  }

  @override
  int get playbackInstanceChoiceGeneration =>
      super.playbackInstanceChoiceGeneration + choiceRevision;

  @override
  bool get canChangePlaybackInstance =>
      instanceChoices != null || super.canChangePlaybackInstance;

  @override
  Future<List<Server>> playbackInstanceChoices() async => instanceChoices ?? [];

  @override
  Future<void> reloadCurrentVideo() async => reloads++;

  @override
  Future<void> selectPlaybackInstance(Server choice,
      {required int expectedGeneration}) async {
    chosenInstances.add((choice, expectedGeneration));
  }

  void replaceOccurrence() => emit(state.copyWith(
      currentlyPlaying: const Video(videoId: 'next-track', lengthSeconds: 60)));

  void replaceOffline(DownloadedVideo download) =>
      emit(state.copyWith(offlineCurrentlyPlaying: download));

  void showPip(bool active) => emit(state.copyWith(isPip: active));

  void reportPosition(Duration position) => emit(state.copyWith(
        position: position,
        mediaEvent: MediaEvent<Duration>(
            state: MediaState.playing,
            type: MediaEventType.progress,
            value: position),
      ));

  void replaceWithChapteredVideo() => emit(state.copyWith(
        currentlyPlaying: const Video(
          videoId: 'description-chapters',
          lengthSeconds: 60,
          description: '0:00 Intro\n0:30 Setup',
        ),
      ));
}

class _SpeedBoostVideo extends VideoPlayerCubit {
  _SpeedBoostVideo(super.initialState, super.player, super.settings);

  final speedChanges = <double>[];
  final rewindChanges = <double>[];
  int rewindReleases = 0;
  int rewindCancels = 0;
  bool onionPlayback = false;
  List<String> qualityTracks = [];
  List<String> audioTracks = [];
  List<String> subtitleTracks = [];
  final selectedAudioTracks = <int>[];
  final audioChoices = <(int?, bool)>[];
  @override
  bool canResetUnlistedWatchAudioPreference = false;
  final selectedSubtitleTracks = <int>[];
  Completer<bool>? qualityPreparation;
  bool qualityPreparationResult = true;
  int qualityPreparationCalls = 0;
  @override
  bool canManageLocalSubtitles = false;
  @override
  String? localSubtitleName;
  Completer<WatchLocalSubtitleResult>? subtitlePicker;
  int subtitlePickerCalls = 0;

  @override
  bool get isOnionPlayback => onionPlayback;

  @override
  List<String> getVideoTracks() => qualityTracks;

  @override
  List<String> getAudioTracks() => audioTracks;

  @override
  List<String> getSubtitles() => subtitleTracks;

  @override
  Future<void> selectAudioTrack(int index) async =>
      selectedAudioTracks.add(index);

  @override
  Future<bool> chooseWatchAudioTrack(int? index,
      {bool original = false}) async {
    audioChoices.add((index, original));
    if (index != null) await selectAudioTrack(index);
    return true;
  }

  @override
  void selectSubtitle(int index) => selectedSubtitleTracks.add(index);

  @override
  Future<WatchLocalSubtitleResult> pickLocalSubtitle() async {
    subtitlePickerCalls++;
    final result =
        await subtitlePicker?.future ?? WatchLocalSubtitleResult.done;
    if (result == WatchLocalSubtitleResult.done) {
      localSubtitleName = 'festival.srt';
    }
    return result;
  }

  @override
  Future<WatchLocalSubtitleResult> removeLocalSubtitle() async {
    localSubtitleName = null;
    return WatchLocalSubtitleResult.done;
  }

  @override
  Future<bool> prepareVideoTracks() async {
    qualityPreparationCalls++;
    final pending = qualityPreparation;
    return pending == null ? qualityPreparationResult : await pending.future;
  }

  @override
  void onInit() {}

  @override
  void disposeControllers() {}

  @override
  VoidCallback? startSpeedBoost({VoidCallback? onEnded}) {
    speedChanges.add(2);
    return () {
      speedChanges.add(1.37);
      onEnded?.call();
    };
  }

  @override
  ({VoidCallback release, VoidCallback cancel})? startRewindHold(
      {required double rate, VoidCallback? onEnded}) {
    rewindChanges.add(rate);
    return (
      release: () {
        rewindReleases++;
        onEnded?.call();
      },
      cancel: () {
        rewindCancels++;
        onEnded?.call();
      },
    );
  }
}

class _WatchTrackAudio extends AudioPlayerCubit {
  _WatchTrackAudio(super.initialState, super.player, super.settings);

  final selections = <String?>[];
  bool switchSucceeds = true;
  bool discoverySucceeds = true;
  int discoveryCalls = 0;

  @override
  bool canCheckOtherAudioTracks = false;

  @override
  Future<bool> checkOtherAudioTracks() async {
    discoveryCalls++;
    if (discoverySucceeds) {
      watchAudioTracks = [
        ...watchAudioTracks,
        (id: 'es.dub', label: 'Spanish'),
      ];
      canCheckOtherAudioTracks = false;
    }
    return discoverySucceeds;
  }

  @override
  List<WatchAudioTrack> watchAudioTracks = const [
    (id: 'en.original', label: 'English (original)'),
    (id: 'es.dub', label: 'Spanish'),
  ];

  @override
  String? selectedWatchAudioTrackId = 'en.original';

  @override
  void onInit() {}

  @override
  Future<bool> selectWatchAudioTrack(String? trackId) async {
    selections.add(trackId);
    if (switchSucceeds) {
      selectedWatchAudioTrackId = trackId;
      (player as _ControlsTestPlayer).savedWatchAudioTrackId = trackId;
    }
    return switchSucceeds;
  }
}

const _zoomViewport = Size(400, 240);
const _zoomSource = Size(400, 75);
const _zoomPictureKey = ValueKey('fullscreen-zoom-test-picture');

Future<void> _showZoomSurface(
  WidgetTester tester,
  FullscreenVideoZoom zoom,
  List<Duration> seeks, {
  VoidCallback? onVerticalDrag,
  VoidCallback? exitFullscreen,
}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Center(
        child: SizedBox.fromSize(
          size: _zoomViewport,
          child: Stack(
            fit: StackFit.expand,
            children: [
              zoom.buildSurface(
                FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox.fromSize(
                    key: _zoomPictureKey,
                    size: _zoomSource,
                    child: const ColoredBox(color: Colors.black),
                  ),
                ),
                _zoomSource,
                BoxFit.contain,
              ),
              FullscreenVideoZoomScope(
                zoom: zoom,
                child: FlowVideoGestures(
                  video: null,
                  duration: const Duration(minutes: 3),
                  readPosition: () => const Duration(minutes: 1),
                  canSeek: true,
                  toggleControls: () {},
                  togglePlayback: () {},
                  rewind: () {},
                  fastForward: () {},
                  seek: seeks.add,
                  exitFullscreen: exitFullscreen,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragStart:
                        onVerticalDrag == null ? null : (_) => onVerticalDrag(),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _ControlsTestPlayer player;

  // Widget player teardown uses the real-time checkpoint queue.
  setUpAll(() => PlaybackSessionPersistence.pendingWrites);

  setUp(() async {
    db = await createPlayerTestDatabase();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _ControlsTestPlayer(
        PlayerState.init(null).copyWith(isMini: false), settings);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Widget hostControls(Widget child, {Locale? locale}) {
    app_main.darkColorScheme = ColorScheme.fromSeed(
        seedColor: Colors.blue, brightness: Brightness.dark);
    return MultiBlocProvider(
      providers: [
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Center(child: child)),
      ),
    );
  }

  Future<_SpeedBoostVideo> createPlayingVideo(WidgetTester tester,
      {double aspectRatio = 16 / 9,
      int lengthSeconds = 60,
      Video? source,
      DownloadedVideo? download,
      List<Pair<int>> sponsorSegments = const [],
      bool playing = true,
      Orientation orientation = Orientation.portrait}) async {
    final video = download == null
        ? source ?? Video(videoId: 'boost-test', lengthSeconds: lengthSeconds)
        : null;
    await tester.runAsync(player.close);
    player = _ControlsTestPlayer(
      PlayerState.init(null).copyWith(
        isMini: false,
        isHidden: false,
        isPlaying: playing,
        currentlyPlaying: video,
        offlineCurrentlyPlaying: download,
        sponsorSegments: sponsorSegments,
        forwardStep: settings.state.skipStep,
        rewindStep: settings.state.skipStep,
        speed: 1.37,
        aspectRatio: aspectRatio,
        orientation: orientation,
      ),
      settings,
    );
    final videoPlayer = _SpeedBoostVideo(
      VideoPlayerState(
        video: video,
        offlineVideo: download,
        colors: const ColorScheme.dark(),
        overFlowTextColor: Colors.white,
        key: GlobalKey(),
      ),
      player,
      settings,
    );
    addTearDown(videoPlayer.close);
    return videoPlayer;
  }

  Future<_WatchTrackAudio> createPlayingAudio(WidgetTester tester,
      {MusicMetadata? music}) async {
    final video =
        Video(videoId: 'watch-audio', lengthSeconds: 60, musicMetadata: music);
    await tester.runAsync(player.close);
    player = _ControlsTestPlayer(
      PlayerState.init(null).copyWith(
        isMini: false,
        isHidden: false,
        isPlaying: true,
        isAudio: true,
        currentlyPlaying: video,
      ),
      settings,
    );
    final audio =
        _WatchTrackAudio(AudioPlayerState(video: video), player, settings);
    addTearDown(audio.close);
    return audio;
  }

  const floatingVideo = Video(
    videoId: 'floating-video',
    queueEntryId: 'floating-video-occurrence',
    lengthSeconds: 35,
  );
  const previousVideo = Video(videoId: 'previous-video');
  const nextVideo = Video(videoId: 'next-video');

  Future<void> createFloatingVideo(
    WidgetTester tester,
    Video video, {
    bool playing = false,
  }) async {
    await tester.runAsync(player.close);
    player = _ControlsTestPlayer(
      PlayerState(
        currentlyPlaying: video,
        videos: [previousVideo, video, nextVideo],
        playedVideos: [previousVideo.videoId],
        playQueue: ListQueue.of([nextVideo.videoId]),
        isHidden: false,
        isPlaying: playing,
        position: const Duration(seconds: 17),
        mediaEvent: MediaEvent(
          state: playing ? MediaState.playing : MediaState.pause,
        ),
      ),
      settings,
    );
  }

  Widget floatingControls({required bool wide}) => hostControls(SizedBox(
        width: wide ? 374 : 175,
        height: wide ? 210 : 98,
        child: FlowFloatingMiniControls(
          largeWindow: false,
          wide: wide,
          scale: wide ? 2.1 : 1,
        ),
      ));

  final previousVideoButton = find.byIcon(Icons.skip_previous_rounded);
  final nextVideoButton = find.byIcon(Icons.skip_next_rounded);
  final replay = find.byTooltip('Back 10 seconds');
  final forward = find.byTooltip('Forward 10 seconds');

  for (final playing in [false, true]) {
    final playback = playing ? 'playing' : 'paused';
    testWidgets('wide floating video seeks ten seconds while $playback',
        (tester) async {
      await createFloatingVideo(tester, floatingVideo, playing: playing);
      await tester.pumpWidget(floatingControls(wide: true));

      expect(previousVideoButton.hitTestable(), findsOneWidget);
      expect(nextVideoButton.hitTestable(), findsOneWidget);
      expect(tester.getRect(previousVideoButton).right,
          lessThan(tester.getRect(replay).left));
      expect(tester.getRect(forward).right,
          lessThan(tester.getRect(nextVideoButton).left));

      for (final (button, seconds) in [
        (forward, 27),
        (forward, 35),
        (replay, 25),
        (replay, 15),
        (replay, 5),
        (replay, 0),
      ]) {
        await tester.tap(button);
        await tester.pump();

        final target = Duration(seconds: seconds);
        expect(player.state.mediaCommand?.type, MediaCommandType.seek);
        expect(player.state.mediaCommand?.value, target);
        expect(player.state.position, target);
        expect(player.state.isPlaying, playing);
        expect(player.state.currentQueueId, floatingVideo.queueEntryId);
        expect(player.state.playedVideos, [previousVideo.videoId]);
        expect(player.state.playQueue, [nextVideo.videoId]);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('floating video updates only its progress line during playback',
      (tester) async {
    await createFloatingVideo(tester, floatingVideo, playing: true);
    await tester.pumpWidget(floatingControls(wide: true));
    await tester.pumpAndSettle();
    final play = find.byKey(const ValueKey('watch-mini-play'));
    final button = tester.widget<IconButton>(play);
    final controls = tester.renderObject(find.byType(FlowFloatingMiniControls));
    final page = tester.renderObject<RenderRepaintBoundary>(find
        .ancestor(
            of: find.byType(Scaffold), matching: find.byType(RepaintBoundary))
        .first);
    page.debugResetMetrics();
    player.reportPosition(const Duration(seconds: 21));
    await tester.pump(Duration.zero, EnginePhase.layout);
    final repaint = controls.debugNeedsPaint;
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        0.6);
    expect(repaint, isFalse);
    expect(tester.widget<IconButton>(play), same(button));
    expect(page.debugAsymmetricPaintCount + page.debugSymmetricPaintCount, 0);
  });

  testWidgets('floating video keeps buffering visible across range updates',
      (tester) async {
    await createFloatingVideo(tester, floatingVideo);
    await tester.pumpWidget(floatingControls(wide: false));
    player.setEvent(const MediaEvent(state: MediaState.buffering));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    player.setEvent(const MediaEvent<Duration>(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: Duration(seconds: 24)));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    player.setEvent(const MediaEvent(state: MediaState.ready));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('floating video hides time seeks when compact or unseekable',
      (tester) async {
    void expectQueueOnly() {
      expect(replay, findsNothing);
      expect(forward, findsNothing);
      expect(previousVideoButton.hitTestable(), findsOneWidget);
      expect(nextVideoButton.hitTestable(), findsOneWidget);
    }

    await createFloatingVideo(tester, floatingVideo);
    await tester.pumpWidget(floatingControls(wide: false));
    expectQueueOnly();

    await tester.pumpWidget(floatingControls(wide: true));
    expect(replay, findsOneWidget);
    expect(forward, findsOneWidget);

    await createFloatingVideo(tester, floatingVideo.copyWith(liveNow: true));
    await tester.pumpWidget(floatingControls(wide: true));
    expectQueueOnly();

    await createFloatingVideo(
        tester, floatingVideo.copyWith(lengthSeconds: null));
    await tester.pumpWidget(floatingControls(wide: true));
    expectQueueOnly();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Flow watch time pill toggles and the idle timeline seeks',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final video = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: video),
    )));
    player.setEvent(const MediaEvent<Duration>(
      state: MediaState.ready,
      type: MediaEventType.durationChanged,
      value: Duration(seconds: 60),
    ));
    await tester.pump();
    final pill = find.byKey(const ValueKey('flow-watch-time-pill'));
    expect(pill, findsOneWidget);
    await tester.tap(pill);
    await tester.pump();
    expect(find.descendant(of: pill, matching: find.textContaining('-')),
        findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(pill, findsNothing);

    final timeline = find.byKey(const ValueKey('flow-watch-seekbar'));
    final bounds = tester.getRect(timeline);
    await tester.tapAt(bounds.center + const Offset(0, 10));
    await tester.pumpAndSettle();
    expect(player.state.position.inSeconds, closeTo(30, 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('portrait watch keeps fullscreen and mute at the video edge',
      (tester) async {
    tester.view.physicalSize = const Size(540, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final video = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 512,
      height: 288,
      child: PlayerControls(mediaPlayerCubit: video),
    )));
    player.setEvent(const MediaEvent<Duration>(
      state: MediaState.ready,
      type: MediaEventType.durationChanged,
      value: Duration(minutes: 33, seconds: 8),
    ));
    await tester.pump();
    final frame = tester.getRect(find.byType(PlayerControls));
    final pill = find.byKey(const ValueKey('flow-watch-time-pill'));
    final fullscreen =
        find.widgetWithIcon(IconButton, Icons.fullscreen_rounded);
    final mute = find.widgetWithIcon(IconButton, Icons.volume_up_rounded);
    for (final remaining in [false, true]) {
      if (remaining) {
        await tester.tap(pill);
        await tester.pump();
      }
      expect(tester.getRect(pill).left - frame.left, 8);
      expect(frame.right - tester.getRect(fullscreen).right, 8);
      expect(tester.getRect(mute).right, tester.getRect(fullscreen).left);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('closing controls cancels pending feedback and hide timers',
      (tester) async {
    final controls = PlayerControlsCubit(const PlayerControlsState(), player);
    controls.doubleTapFastForward();
    controls.doubleTapRewind();
    controls.onStreamEvent(const MediaEvent(
        state: MediaState.playing, type: MediaEventType.sponsorSkipped));
    await controls.close();
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('fullscreen brightness yields to Android and releases on exit',
      (tester) async {
    const channel = 'github.com/aaassseee/screen_brightness';
    final messenger = tester.binding.defaultBinaryMessenger;
    double systemLevel = 0.4;
    double? windowLevel;
    MockStreamHandlerEventSink? systemChanges;
    final writes = <double?>[];
    Completer<void>? pendingReset;
    messenger.setMockMethodCallHandler(const MethodChannel(channel),
        (call) async {
      switch (call.method) {
        case 'getApplicationScreenBrightness':
          return windowLevel ?? systemLevel;
        case 'setApplicationScreenBrightness':
          windowLevel = call.arguments['brightness'] as double;
        case 'resetApplicationScreenBrightness':
          if (pendingReset != null) await pendingReset.future;
          windowLevel = null;
        default:
          fail('Unexpected brightness call: ${call.method}');
      }
      writes.add(windowLevel);
      return null;
    });
    messenger.setMockStreamHandler(
      const EventChannel('$channel/system_brightness_changed'),
      MockStreamHandler.inline(onListen: (_, events) {
        systemChanges = events;
      }),
    );

    final video = await createPlayingVideo(tester);
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 540,
      height: 320,
      child: PlayerControls(mediaPlayerCubit: video),
    )));
    final frame = tester.getRect(find.byType(PlayerControls));
    Future<void> brighten() async {
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      final gesture = await tester.startGesture(
          frame.topLeft + Offset(frame.width / 4, frame.height * 0.8));
      await gesture.moveBy(const Offset(0, -32));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      await gesture.up();
      await tester.pump();
    }

    expect(writes, isEmpty);
    await brighten();
    expect(windowLevel, greaterThan(systemLevel));
    systemLevel = 0.1;
    systemChanges?.success(systemLevel);
    await tester.pump();
    expect(windowLevel, isNull, reason: 'Android must own brightness again');

    await brighten();
    expect(windowLevel, greaterThan(systemLevel));
    // Disposing another controls instance cannot release this window override.
    final other = PlayerControlsCubit(const PlayerControlsState(), player);
    await other.close();
    expect(windowLevel, isNotNull);
    player.setFullScreen(FullScreenState.notFullScreen);
    await tester.pump();
    expect(windowLevel, isNull);
    expect(writes.where((value) => value == null), hasLength(2));

    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pump();
    await brighten();
    expect(windowLevel, isNotNull);
    // Android's notification shade can take focus before the brightness
    // observer reports a settings change.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(windowLevel, isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    await brighten();
    expect(windowLevel, isNotNull);
    pendingReset = Completer<void>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(windowLevel, isNotNull);
    // A temporarily detached Activity can fail to accept the reset. Resume
    // before the failed call completes and verify the retry still occurs.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final failedReset = pendingReset;
    pendingReset = null;
    failedReset.completeError(PlatformException(code: '-1'));
    await tester.pump();
    expect(windowLevel, isNull);

    await brighten();
    expect(windowLevel, isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(windowLevel, isNull);
  });

  testWidgets(
      'fullscreen swipes route brightness, exit, and volume by touch-down',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const brightnessChannel = 'github.com/aaassseee/screen_brightness';
    const volumeChannel = 'com.yosemiteyss.flutter_volume_controller/method';
    final brightness = <double>[];
    final volume = <double>[];
    messenger.setMockMethodCallHandler(const MethodChannel(brightnessChannel),
        (call) async {
      if (call.method == 'getApplicationScreenBrightness') return 0.5;
      if (call.method == 'setApplicationScreenBrightness') {
        brightness.add(call.arguments['brightness'] as double);
      }
      return null;
    });
    messenger.setMockStreamHandler(
        const EventChannel('$brightnessChannel/system_brightness_changed'),
        MockStreamHandler.inline(onListen: (_, __) {}));
    messenger.setMockMethodCallHandler(const MethodChannel(volumeChannel),
        (call) async {
      if (call.method == 'getVolume') return '0.5';
      if (call.method == 'setVolume') {
        volume.add(call.arguments['volume'] as double);
      }
      return null;
    });

    final video = await createPlayingVideo(tester);
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(
        SizedBox(
          width: 540,
          height: 320,
          child: PlayerControls(mediaPlayerCubit: video),
        ),
        locale: const Locale('ar')));
    await tester.pump(const Duration(seconds: 4));
    final frame = tester.getRect(find.byType(PlayerControls));
    Future<void> drag(double x, double dy,
        {double dx = 0, bool cancel = false}) async {
      final touch = await tester.startGesture(
          frame.topLeft + Offset(frame.width * x, frame.height * .5));
      await touch.moveBy(Offset(0, dy.sign * 24));
      await tester.pump();
      await touch.moveBy(Offset(dx, dy - dy.sign * 24));
      await tester.pump();
      if (cancel) {
        await touch.cancel();
      } else {
        await touch.up();
      }
      await tester.pump();
    }

    await drag(.25, 100);
    expect(brightness, isNotEmpty);
    expect(volume, isEmpty);
    expect(player.state.fullScreenState, FullScreenState.fullScreen);
    brightness.clear();
    await drag(.75, -100);
    expect(volume, isNotEmpty);
    expect(brightness, isEmpty);
    expect(player.state.fullScreenState, FullScreenState.fullScreen);
    volume.clear();

    await drag(.5, -100);
    await drag(.5, 30);
    await drag(.5, 100, cancel: true);
    expect(player.state.fullScreenState, FullScreenState.fullScreen);
    expect(brightness, isEmpty);
    expect(volume, isEmpty);

    // Crossing into the volume zone after starting in the center still exits.
    await drag(.6, 120, dx: 68);
    expect(player.state.fullScreenState, FullScreenState.notFullScreen);
    expect(player.state.isMini, isFalse);
    expect(player.state.mediaCommand?.type, MediaCommandType.exitFullScreen);
    expect(brightness, isEmpty);
    expect(volume, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final cancel in [false, true]) {
    testWidgets(
        'fullscreen volume slider hides after ${cancel ? 'cancel' : 'release'}',
        (tester) async {
      final setVolume = Completer<void>();
      var volumeWrites = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel(
              'com.yosemiteyss.flutter_volume_controller/method'),
          (call) async {
        if (call.method == 'getVolume') return '0.5';
        if (call.method == 'setVolume' && ++volumeWrites == 2) {
          await setVolume.future;
        }
        return null;
      });

      final video = await createPlayingVideo(tester);
      player.setFullScreen(FullScreenState.fullScreen);
      await tester.pumpWidget(hostControls(SizedBox(
        width: 540,
        height: 320,
        child: PlayerControls(mediaPlayerCubit: video),
      )));
      await tester.pump(const Duration(seconds: 4));
      final controls = find.byType(PlayerControls);
      final cubit = tester
          .element(find
              .descendant(of: controls, matching: find.byType(LayoutBuilder))
              .first)
          .read<PlayerControlsCubit>();
      final frame = tester.getRect(controls);
      final touch = await tester.startGesture(
          frame.topLeft + Offset(frame.width * .75, frame.height * .5));
      await touch.moveBy(const Offset(0, -24));
      await tester.pump();
      await touch.moveBy(const Offset(0, -40));
      await tester.pump();
      expect(cubit.state.showVolumeSlider, isTrue);
      await touch.moveBy(const Offset(0, -20));
      await tester.pump();
      expect(volumeWrites, 2);

      if (cancel) {
        await touch.cancel();
      } else {
        await touch.up();
      }
      await tester.pump();
      final hiddenWhenSwipeStopped = !cubit.state.showVolumeSlider;
      setVolume.complete();
      await tester.pump();

      expect(hiddenWhenSwipeStopped, isTrue);
      expect(cubit.state.showVolumeSlider, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('center swipe can exit with controls visible and sliders off',
      (tester) async {
    await tester.runAsync(() => settings.setScreenControls(false));
    final video = await createPlayingVideo(tester, playing: false);
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 540,
      height: 320,
      child: PlayerControls(mediaPlayerCubit: video),
    )));
    await tester.pump();
    expect(find.byTooltip('Lock touch controls'), findsOneWidget);
    final frame = tester.getRect(find.byType(PlayerControls));
    await tester.dragFrom(
        frame.topLeft + Offset(frame.width / 2, frame.height * .35),
        const Offset(0, 125));
    await tester.pump();
    expect(player.state.fullScreenState, FullScreenState.notFullScreen);
    expect(player.state.isMini, isFalse);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a second touch cancels an in-progress fullscreen exit swipe',
      (tester) async {
    final zoom = FullscreenVideoZoom();
    addTearDown(zoom.dispose);
    var exits = 0;
    await _showZoomSurface(tester, zoom, [], exitFullscreen: () => exits++);
    final center = tester.getCenter(find.byType(FlowVideoGestures));
    final first = await tester.startGesture(center - const Offset(0, 45));
    await first.moveBy(const Offset(0, 32));
    final second = await tester.startGesture(center + const Offset(22, -45));
    await second.moveBy(const Offset(0, 92));
    await first.moveBy(const Offset(0, 92));
    await second.up();
    await first.up();
    await tester.pump();
    expect(exits, 0);

    await tester.dragFrom(center - const Offset(0, 45), const Offset(0, 105));
    await tester.pump();
    expect(exits, 1);
  });

  testWidgets('a held swipe cannot reverse its action when fullscreen changes',
      (tester) async {
    await tester.runAsync(() => settings.setScreenControls(false));
    final video = await createPlayingVideo(tester, playing: false);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 540,
      height: 320,
      child: PlayerControls(mediaPlayerCubit: video),
    )));
    await tester.pump();

    final surface = tester.getRect(find.byType(FlowVideoGestures));
    final left = surface.centerLeft + Offset(surface.width / 6, 0);
    final swipe = await tester.startGesture(left);
    await swipe.moveBy(const Offset(0, -36));
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pump();
    await swipe.moveBy(const Offset(0, 116));
    await swipe.up();
    await tester.pump();
    expect(player.state.fullScreenState, FullScreenState.fullScreen);

    await tester.dragFrom(
        surface.center - const Offset(0, 45), const Offset(0, 105));
    await tester.pump();
    expect(player.state.fullScreenState, FullScreenState.notFullScreen);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (orientation, viewport, stage) in [
    (Orientation.portrait, const Size(390, 844), const Size(390, 220)),
    (Orientation.landscape, const Size(844, 390), const Size(460, 260)),
  ]) {
    testWidgets(
        'an upward video swipe enters fullscreen in ${orientation.name}',
        (tester) async {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final video = await createPlayingVideo(tester,
          orientation: orientation, lengthSeconds: 180);
      const initialPosition = Duration(seconds: 60);
      player.seek(initialPosition);
      final minimizeUpdates = <double>[];
      final minimizeEndings = <bool>[];
      await tester.pumpWidget(hostControls(MinimizeDragScope(
        identity: video,
        onUpdate: minimizeUpdates.add,
        onEnd: minimizeEndings.add,
        child: MinimizeOnSwipeDown(
          enabled: orientation == Orientation.portrait,
          onSwipeDown: player.showMiniPlayer,
          child: SizedBox.fromSize(
            size: stage,
            child: PlayerControls(mediaPlayerCubit: video),
          ),
        ),
      )));
      await tester.pump(const Duration(seconds: 4));

      final bounds = tester.getRect(find.byType(PlayerControls));
      final start =
          bounds.topLeft + Offset(bounds.width * .42, stage.height * .7);
      final short = await tester.startGesture(start);
      await short.moveBy(const Offset(0, -28));
      await short.up();
      await tester.pump();
      expect(player.state.fullScreenState, FullScreenState.notFullScreen);

      final canceled = await tester.startGesture(start);
      await canceled.moveBy(const Offset(0, -36));
      await canceled.moveBy(const Offset(0, -86));
      await canceled.cancel();
      await tester.pump();
      expect(player.state.fullScreenState, FullScreenState.notFullScreen);
      expect(player.state.position, initialPosition);

      final seek = await tester.startGesture(start);
      await seek.moveBy(const Offset(36, 0));
      await seek.moveBy(const Offset(100, -122));
      await tester.pump();
      expect(find.byType(SeekPreview), findsOneWidget);
      await seek.up();
      await tester.pump();
      expect(player.state.fullScreenState, FullScreenState.notFullScreen);
      expect(player.state.mediaCommand?.type, MediaCommandType.seek);
      expect(player.state.position, greaterThan(initialPosition));

      final beforeFullscreen = player.state.position;
      final upward = await tester.startGesture(start);
      await upward.moveBy(const Offset(0, -36));
      await upward.moveBy(const Offset(0, -86));
      await tester.pump();
      expect(player.state.fullScreenState, FullScreenState.notFullScreen);
      expect(player.state.isDragging, isFalse);
      expect(find.byType(SeekPreview), findsNothing);
      await upward.up();
      await tester.pump();
      expect(player.state.fullScreenState, FullScreenState.fullScreen);
      expect(player.state.mediaCommand?.type, MediaCommandType.enterFullScreen);
      expect(player.state.mediaCommand?.value, isTrue);
      expect(player.state.isMini, isFalse);
      expect(player.state.isDragging, isFalse);
      expect(player.state.position, beforeFullscreen);
      expect(minimizeUpdates, isEmpty);
      expect(minimizeEndings, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('cancelled mini-player drag restores its docked position',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.showMiniPlayer();
    await tester.pumpWidget(hostControls(SizedBox(
      width: 300,
      height: 120,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pump(const Duration(seconds: 4));
    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PlayerControls)));
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(player.state.isDragging, isTrue);
    await gesture.cancel();
    await tester.pump();
    expect(player.state.isDragging, isFalse);
    expect(player.state.isMini, isTrue);
    expect(player.state.top, isNull);
    expect(player.state.showMiniPlaceholder, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'hidden video controls leave expanded pulls to the minimize scope',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    final updates = <double>[];
    final endings = <bool>[];
    var fallbackMinimizes = 0;
    await tester.pumpWidget(hostControls(MinimizeDragScope(
      identity: videoPlayer,
      onUpdate: updates.add,
      onEnd: (commit) {
        endings.add(commit);
        if (commit) player.showMiniPlayer();
      },
      child: MinimizeOnSwipeDown(
        enabled: true,
        onSwipeDown: () {
          fallbackMinimizes++;
          player.showMiniPlayer();
        },
        child: SizedBox(
          width: 390,
          height: 220,
          child: PlayerControls(mediaPlayerCubit: videoPlayer),
        ),
      ),
    )));
    player.setEvent(const MediaEvent<Duration>(
      state: MediaState.ready,
      type: MediaEventType.durationChanged,
      value: Duration(seconds: 60),
    ));
    await tester.pump(const Duration(seconds: 4));
    final controls = tester
        .element(find.byType(LayoutBuilder).last)
        .read<PlayerControlsCubit>();
    expect(controls.state.displayControls, isFalse);
    expect(controls.state.duration, const Duration(seconds: 60));
    final initialPosition = player.state.position;

    // A vertical gesture retains minimize ownership even if the finger
    // subsequently moves horizontally over the video surface.
    final bent = await tester
        .startGesture(tester.getCenter(find.byType(PlayerControls)));
    await bent.moveBy(const Offset(3, 24));
    await bent.moveBy(const Offset(2, 20));
    await bent.moveBy(const Offset(90, 0));
    await tester.pump();
    expect(updates, isNotEmpty);
    expect(find.byType(SeekPreview), findsNothing);
    await bent.cancel();
    await tester.pump();
    expect(player.state.position, initialPosition);
    expect(player.state.isMini, isFalse);

    for (final finish in ['short', 'cancel', 'commit']) {
      updates.clear();
      endings.clear();
      final gesture = await tester
          .startGesture(tester.getCenter(find.byType(PlayerControls)));
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      expect(updates, isNotEmpty);
      expect(updates.last, 40);
      expect(player.state.isMini, isFalse);
      expect(player.state.isDragging, isFalse);
      expect(endings, isEmpty);
      expect(find.byType(SeekPreview), findsNothing);
      expect(player.state.position, initialPosition);

      await gesture.moveBy(Offset(0, finish == 'short' ? 75 : 220));
      await tester.pump();
      expect(updates.last, finish == 'short' ? 115 : 260);
      expect(player.state.isMini, isFalse);
      expect(player.state.isDragging, isFalse);
      expect(endings, isEmpty);
      expect(videoPlayer.isClosed, isFalse);
      expect(find.byType(SeekPreview), findsNothing);
      expect(player.state.position, initialPosition);

      if (finish == 'cancel') {
        await gesture.cancel();
      } else {
        await gesture.up();
      }
      await tester.pump();
      expect(endings, [finish == 'commit']);
      expect(player.state.isMini, finish == 'commit');
      expect(player.state.isDragging, isFalse);
      expect(fallbackMinimizes, 0);
      expect(videoPlayer.isClosed, isFalse);
      expect(find.byType(SeekPreview), findsNothing);
      expect(player.state.position, initialPosition);
      expect(tester.takeException(), isNull);
    }
    // Committing mounts the compact controls' deferred animation starters.
    // Let those controls settle before disposing their owning subtree.
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('short minimize gestures respect outer and nested scrolling',
      (tester) async {
    var minimizes = 0;
    var horizontalMoves = 0;
    const body = ValueKey('minimize-test-body');
    const lyrics = ValueKey('minimize-test-lyrics');
    await tester.pumpWidget(hostControls(SizedBox(
      width: 360,
      height: 440,
      child: MinimizeOnSwipeDown(
        enabled: true,
        scrollable: true,
        allowShortSwipe: true,
        onSwipeDown: () => minimizes++,
        child: Column(children: [
          GestureDetector(
            key: body,
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (_) => horizontalMoves++,
            child: const SizedBox(width: double.infinity, height: 200),
          ),
          SizedBox(
            height: 150,
            child: ListView(
              key: lyrics,
              children: const [SizedBox(height: 500)],
            ),
          ),
          const SizedBox(height: 400),
        ]),
      ),
    )));
    final scrollables = find.descendant(
        of: find.byType(MinimizeOnSwipeDown),
        matching: find.byType(Scrollable));
    final outer = tester.state<ScrollableState>(scrollables.first).position;
    final nested = tester.state<ScrollableState>(scrollables.last).position;
    nested.jumpTo(80);
    await tester.pump();
    await tester.fling(find.byKey(lyrics), const Offset(0, 56), 1200);
    await tester.pumpAndSettle();
    expect(nested.pixels, lessThan(80));
    expect(minimizes, 0);

    outer.jumpTo(80);
    await tester.pump();
    expect(find.byKey(body).hitTestable(), findsOneWidget);
    await tester.fling(find.byKey(body), const Offset(0, 56), 1200);
    await tester.pumpAndSettle();
    expect(outer.pixels, lessThan(80));
    expect(minimizes, 0);
    outer.jumpTo(0);
    await tester.pump();

    final seek = await tester.startGesture(tester.getCenter(find.byKey(body)));
    await seek.moveBy(const Offset(40, 0));
    await seek.moveBy(const Offset(30, 0));
    await seek.moveBy(const Offset(0, 130));
    await seek.up();
    await tester.pumpAndSettle();
    expect(horizontalMoves, greaterThan(0));
    expect(minimizes, 0);

    await tester.timedDrag(find.byKey(body), const Offset(0, 56),
        const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(minimizes, 0);
    await tester.fling(find.byKey(body), const Offset(0, 56), 1200);
    await tester.pumpAndSettle();
    expect(minimizes, 1);
    await tester.timedDrag(find.byKey(body), const Offset(0, 110),
        const Duration(milliseconds: 550));
    await tester.pumpAndSettle();
    expect(minimizes, 2);
  });

  testWidgets('artwork minimize respects a diagonally won horizontal drag',
      (tester) async {
    var horizontalEnds = 0;
    final updates = <double>[];
    final endings = <bool>[];
    const artwork = ValueKey('minimize-test-artwork');
    await tester.pumpWidget(hostControls(MinimizeDragScope(
      identity: artwork,
      onUpdate: updates.add,
      onEnd: endings.add,
      child: MinimizeOnSwipeDown(
        enabled: true,
        allowShortSwipe: true,
        onSwipeDown: () => fail('The artwork also minimized'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragEnd: (_) => horizontalEnds++,
          child: const SizedBox(key: artwork, width: 300, height: 220),
        ),
      ),
    )));

    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(artwork)));
    await gesture.moveBy(const Offset(24, 28));
    await gesture.moveBy(const Offset(66, 120));
    await gesture.up();
    await tester.pump();

    expect(horizontalEnds, 1);
    expect(updates, isEmpty);
    expect(endings, isEmpty);
  });

  testWidgets('reenabling a minimize surface does not revive a held drag',
      (tester) async {
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    final updates = <double>[];
    final endings = <bool>[];
    const body = ValueKey('minimize-test-body');
    await tester.pumpWidget(hostControls(MinimizeDragScope(
      identity: enabled,
      onUpdate: updates.add,
      onEnd: endings.add,
      child: SizedBox(
        width: 300,
        height: 220,
        child: ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (_, enabled, child) => MinimizeOnSwipeDown(
            key: body,
            enabled: enabled,
            allowShortSwipe: true,
            scrollable: true,
            onSwipeDown: () => fail('The held drag minimized'),
            child: child!,
          ),
          child: const SizedBox(height: 400),
        ),
      ),
    )));

    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(body)));
    await gesture.moveBy(const Offset(0, 30));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(updates.last, 60);
    enabled.value = false;
    await tester.pump();
    expect(endings, [false]);
    enabled.value = true;
    await tester.pump();
    await gesture.moveBy(const Offset(0, 100));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(updates.last, 60);
    expect(endings, [false]);

    await tester.fling(find.byKey(body), const Offset(0, 56), 1200);
    await tester.pumpAndSettle();
    expect(endings, [false, true]);
  });

  testWidgets('removing a held minimize surface cancels its preview',
      (tester) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final updates = <double>[];
    final endings = <bool>[];
    const surface = ValueKey('minimize-surface');
    await tester.pumpWidget(hostControls(MinimizeDragScope(
      identity: visible,
      onUpdate: updates.add,
      onEnd: endings.add,
      child: ValueListenableBuilder<bool>(
        valueListenable: visible,
        builder: (context, visible, _) => visible
            ? MinimizeOnSwipeDown(
                key: surface,
                enabled: true,
                allowShortSwipe: true,
                onSwipeDown: () => fail('The removed surface minimized'),
                child: const SizedBox(width: 300, height: 220),
              )
            : const SizedBox.shrink(),
      ),
    )));
    final gesture =
        await tester.startGesture(tester.getCenter(find.byKey(surface)));
    await gesture.moveBy(const Offset(0, 45));
    expect(updates, [45]);
    expect(endings, isEmpty);

    visible.value = false;
    await tester.pump();
    expect(endings, [false]);
    await gesture.moveBy(const Offset(0, 220));
    await gesture.up();
    expect(updates, [45]);
    expect(endings, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explicit minimize clears an interrupted drag', (tester) async {
    await createPlayingVideo(tester);
    player.videoDragStarted(DragStartDetails());
    player.videoDragged(DragUpdateDetails(
        delta: const Offset(0, 250), globalPosition: const Offset(100, 1200)));
    expect(player.state.isDragging, isTrue);
    player.showMiniPlayer();
    expect(player.state.isDragging, isFalse);
    expect(player.state.top, isNull);
    expect(player.state.dragDistance, 0);
  });

  testWidgets('controls appearing mid-drag retain the cancellation handler',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.showMiniPlayer();
    await tester.pumpWidget(hostControls(SizedBox(
      width: 300,
      height: 120,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pump(const Duration(seconds: 4));
    final controls = tester
        .element(find.byType(LayoutBuilder).last)
        .read<PlayerControlsCubit>();
    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PlayerControls)));
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(player.state.isDragging, isTrue);
    controls.showControls();
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(player.state.isDragging, isFalse);
    expect(player.state.isMini, isTrue);
    expect(player.state.top, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('separate controls keep their own hide deadlines',
      (tester) async {
    final first = PlayerControlsCubit(const PlayerControlsState(), player);
    await tester.pump(const Duration(seconds: 1));
    final second = PlayerControlsCubit(const PlayerControlsState(), player);
    await tester.pump(const Duration(seconds: 2));
    expect(first.state.displayControls, isFalse);
    expect(second.state.displayControls, isTrue);
    await first.close();
    await tester.pump(const Duration(seconds: 1));
    expect(second.state.displayControls, isFalse);
    await second.close();
  });

  testWidgets('reopened controls show the current buffer only until a new load',
      (tester) async {
    const end = Duration(seconds: 33);
    player.setEvent(const MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: end));
    final controls = PlayerControlsCubit(const PlayerControlsState(), player);
    expect(controls.state.buffer, end);
    controls.onStreamEvent(const MediaEvent(state: MediaState.loading));
    expect(controls.state.buffer, Duration.zero);
    await controls.close();
  });

  testWidgets(
      'Watch actions stay mounted during ticks and follow speed changes',
      (tester) async {
    await createPlayingVideo(tester);
    await tester.pumpWidget(
        hostControls(const MiniPlayerControls(directActions: true)));
    final speed = find.byKey(const ValueKey('watch-speed-open'));
    var replacements = 0;
    var previous = tester.widget<IconButton>(speed);
    for (var second = 1; second <= 6; second++) {
      player.reportPosition(Duration(seconds: second));
      await tester.pump();
      await tester.pump();
      final current = tester.widget<IconButton>(speed);
      if (!identical(previous, current)) replacements++;
      previous = current;
    }
    expect(replacements, 0);
    player.setEvent(const MediaEvent<double>(
        state: MediaState.ready,
        type: MediaEventType.speedChanged,
        value: 1.5));
    await tester.pump();
    await tester.pump();
    expect(tester.widget<IconButton>(speed).tooltip, contains('1.5'));
  });

  testWidgets('a paused retry clears the previous Watch error when ready',
      (tester) async {
    final controls = PlayerControlsCubit(const PlayerControlsState(), player);
    controls.onStreamEvent(const MediaEvent(state: MediaState.loading));
    controls.onStreamEvent(const MediaEvent(state: MediaState.error));
    expect(controls.state.errored, isTrue);
    expect(controls.state.buffering, isFalse);
    controls.onStreamEvent(const MediaEvent(state: MediaState.loading));
    expect(controls.state.errored, isFalse);
    expect(controls.state.buffering, isTrue);
    controls.onStreamEvent(const MediaEvent(state: MediaState.ready));
    expect(controls.state.buffering, isFalse);
    expect(controls.state.errored, isFalse);
    expect(player.state.isPlaying, isFalse);
    await controls.close();
  });

  testWidgets(
      'Watch tracks buffering across mounting, range updates and recovery',
      (tester) async {
    await createPlayingVideo(tester, playing: false);
    const waiting = MediaEvent(state: MediaState.buffering);
    player.setEvent(waiting);
    final controls = PlayerControlsCubit(const PlayerControlsState(), player);
    expect(controls.state.buffering, isTrue);
    controls.onStreamEvent(const MediaEvent(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: Duration(seconds: 20)));
    expect(controls.state.buffering, isTrue);
    expect(controls.state.buffer, const Duration(seconds: 20));
    controls.onStreamEvent(const MediaEvent(
        state: MediaState.buffering,
        type: MediaEventType.progress,
        value: Duration(seconds: 6)));
    expect(controls.state.position, const Duration(seconds: 6));
    expect(controls.state.buffering, isTrue);
    controls.onStreamEvent(const MediaEvent(state: MediaState.playing));
    expect(controls.state.buffering, isFalse);
    controls.onStreamEvent(waiting);
    expect(controls.state.buffering, isTrue);
    controls.onStreamEvent(const MediaEvent(state: MediaState.completed));
    expect(controls.state.buffering, isFalse);
    expect(controls.state.buffer, Duration.zero);
    await controls.close();
  });

  testWidgets('paused decoder readiness clears the loading overlay',
      (tester) async {
    final controls = PlayerControlsCubit(const PlayerControlsState(), player);
    controls.onStreamEvent(const MediaEvent(state: MediaState.loading));
    expect(controls.state.buffering, isTrue);
    // Metadata can arrive while the decoder is still loading.
    controls.onStreamEvent(const MediaEvent<double>(
        state: MediaState.ready, type: MediaEventType.speedChanged, value: 1));
    expect(controls.state.buffering, isTrue);
    // A paused decoder may never send a progress event after becoming ready.
    controls.onStreamEvent(const MediaEvent(state: MediaState.ready));
    expect(controls.state.buffering, isFalse);
    expect(player.state.isPlaying, isFalse);
    await controls.close();
  });

  for (final fullscreen in [false, true]) {
    for (final fraction in [.15, .85]) {
      testWidgets(
          'holding the timeline at $fraction keeps seeking (fullscreen=$fullscreen)',
          (tester) async {
        final video = await createPlayingVideo(tester, lengthSeconds: 180);
        if (fullscreen) player.setFullScreen(FullScreenState.fullScreen);
        await tester.pumpWidget(hostControls(SizedBox(
          width: 640,
          height: 360,
          child: PlayerControls(mediaPlayerCubit: video),
        )));
        await tester.pumpAndSettle();
        final track = tester.getRect(find.byType(Slider));
        final gesture = await tester
            .startGesture(track.centerLeft + Offset(track.width * fraction, 0));
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 150));
        expect(video.speedChanges, isEmpty);
        expect(video.rewindChanges, isEmpty);
        expect(player.state.position, Duration.zero);
        final preview = find.byType(SeekPreview);
        final first = tester.widget<SeekPreview>(preview).position;
        await gesture.moveBy(Offset(fraction < .5 ? 32 : -32, 0));
        await gesture.moveTo(track.center);
        await tester.pump();
        final target = tester.widget<SeekPreview>(preview).position;
        expect(target, isNot(first));
        expect(player.state.position, Duration.zero);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(player.state.position, target);
        expect(preview, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('holding left rewinds and holding right boosts until release',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();

    final bounds = tester.getRect(find.byType(PlayerControls));
    Offset pointAt(double fraction) =>
        bounds.topLeft + Offset(bounds.width * fraction, bounds.height * .25);
    final rewindIndicator = find.text('Rewind 2×');
    final boostIndicator = find.text('2×');
    final transportButton = find.byIcon(Icons.pause);
    final seekbar = find.byKey(const ValueKey('flow-watch-seekbar'));

    expect(transportButton, findsOneWidget);
    expect(seekbar, findsOneWidget);
    final left = await tester.startGesture(pointAt(.15));
    await tester.pump(const Duration(milliseconds: 199));
    expect(videoPlayer.speedChanges, isEmpty);
    expect(videoPlayer.rewindChanges, isEmpty);
    expect(rewindIndicator, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(videoPlayer.rewindChanges, [2]);
    expect(videoPlayer.speedChanges, isEmpty);
    expect(rewindIndicator, findsOneWidget);
    player.reportVideoRewindPosition(const Duration(seconds: 12));
    expect(player.state.position, const Duration(seconds: 12));
    await tester.pumpAndSettle();
    expect(find.text('00:12'), findsOneWidget);
    player.reportVideoRewindPosition(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('00:10'), findsOneWidget);

    // The controls can auto-hide while the same finger is still held down.
    await tester.pump(const Duration(seconds: 4));
    expect(transportButton, findsNothing);
    expect(seekbar, findsOneWidget);
    expect(rewindIndicator, findsOneWidget);
    await left.up();
    // Restoring speed must not wait for another frame or a release timer.
    expect(videoPlayer.rewindReleases, 1);
    await tester.pump();
    expect(rewindIndicator, findsNothing);
    expect(find.text('00:10'), findsNothing);

    final interrupted = await tester.startGesture(pointAt(.15));
    await tester.pump(const Duration(milliseconds: 200));
    expect(rewindIndicator, findsOneWidget);
    await interrupted.cancel();
    await tester.pump();
    expect(videoPlayer.rewindReleases, 1);
    expect(videoPlayer.rewindCancels, 1);
    expect(rewindIndicator, findsNothing);

    final right = await tester.startGesture(pointAt(.85));
    await tester.pump(const Duration(milliseconds: 200));
    expect(videoPlayer.speedChanges, [2]);
    expect(boostIndicator, findsOneWidget);
    await right.cancel();
    expect(videoPlayer.speedChanges, [2, 1.37]);
    await tester.pump();
    expect(boostIndicator, findsNothing);

    final center = await tester.startGesture(pointAt(.5));
    await tester.pump(kLongPressTimeout);
    await center.up();
    await tester.pump();
    expect(videoPlayer.rewindChanges, [2, 2]);
    expect(videoPlayer.speedChanges, [2, 1.37]);
    expect(boostIndicator, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('left-side hold respects settings in a right-to-left layout',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(
      SizedBox(
        width: 390,
        height: 220,
        child: PlayerControls(mediaPlayerCubit: videoPlayer),
      ),
      locale: const Locale('ar'),
    ));
    await tester.pumpAndSettle();

    Future<void> holdAt(double x) async {
      final bounds = tester.getRect(find.byType(PlayerControls));
      final gesture = await tester.startGesture(
          bounds.topLeft + Offset(bounds.width * x, bounds.height * .25));
      await tester.pump(const Duration(milliseconds: 200));
      await gesture.up();
      await tester.pumpAndSettle();
    }

    await tester
        .runAsync(() => settings.setVideoLeftHold(VideoLeftHold.rewind1x));
    await tester.pumpAndSettle();
    await holdAt(.15);
    await tester
        .runAsync(() => settings.setVideoLeftHold(VideoLeftHold.rewind4x));
    await tester.pumpAndSettle();
    await holdAt(.15);
    expect(videoPlayer.rewindChanges, [1, 4]);
    expect(videoPlayer.rewindReleases, 2);
    expect(videoPlayer.speedChanges, isEmpty);

    await tester
        .runAsync(() => settings.setVideoLeftHold(VideoLeftHold.fastForward));
    await tester.pumpAndSettle();
    await holdAt(.15);
    expect(videoPlayer.speedChanges, [2, 1.37]);

    await tester.runAsync(() => settings.setVideoLeftHold(VideoLeftHold.off));
    await tester.pumpAndSettle();
    await holdAt(.15);
    expect(videoPlayer.rewindChanges, [1, 4]);
    expect(videoPlayer.speedChanges, [2, 1.37]);

    await holdAt(.85);
    expect(videoPlayer.speedChanges, [2, 1.37, 2, 1.37]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('quick taps, double-tap seeking and drags do not boost speed',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pump(const Duration(seconds: 4));
    final controls = tester
        .element(find.byType(LayoutBuilder).last)
        .read<PlayerControlsCubit>();
    final bounds = tester.getRect(find.byType(PlayerControls));
    final point =
        bounds.topLeft + Offset(bounds.width * .85, bounds.height * .25);

    await tester.tapAt(point);
    await tester.pump(kDoubleTapTimeout);
    expect(controls.state.displayControls, isTrue);
    expect(videoPlayer.speedChanges, isEmpty);

    controls.hideControls();
    await tester.pumpAndSettle();
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(point);
    await tester.pump();
    expect(controls.state.justDoubleTappedSkip, isTrue);
    expect(videoPlayer.speedChanges, isEmpty);

    controls.hideControls();
    await tester.pump(const Duration(seconds: 1));
    final drag = await tester.startGesture(point);
    await drag.moveBy(const Offset(0, 50));
    await drag.moveBy(const Offset(0, 25));
    await tester.pump(const Duration(milliseconds: 300));
    expect(player.state.isDragging, isTrue);
    expect(videoPlayer.speedChanges, isEmpty);
    await drag.cancel();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero); // Flush animation startup callbacks.
  });

  testWidgets('Flow double tap toggles at the center and seeks on either side',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.seek(const Duration(seconds: 30));
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pump();
    final bounds = tester.getRect(find.byType(PlayerControls));
    Offset point(double x) => bounds.topLeft + Offset(x, bounds.height * .30);
    Future<void> doubleTap(double x) async {
      await tester.tapAt(point(x));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(point(x));
      await tester.pump();
    }

    // At 42% of the stage an even split would rewind, while Flow's middle
    // third pauses. This point is outside the center button's hit target.
    await doubleTap(bounds.width * .42);
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(player.state.position, const Duration(seconds: 30));

    final forward = player.state.forwardStep;
    await doubleTap(bounds.width * .85);
    expect(player.state.position, Duration(seconds: 30 + forward));
    final nextForward = player.state.forwardStep;
    await tester.tapAt(point(bounds.width * .85));
    await tester.pump();
    expect(
        player.state.position, Duration(seconds: 30 + forward + nextForward));

    final beforeBack = player.state.position;
    final back = player.state.rewindStep;
    await doubleTap(bounds.width * .15);
    expect(player.state.position, beforeBack - Duration(seconds: back));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (label, height, insets) in [
    ('wide', 220.0, const FakeViewPadding()),
    ('tall', 680.0, const FakeViewPadding(left: 20, right: 24)),
  ]) {
    testWidgets('Flow $label stage seeks on edge taps and ignores edge swipes',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.systemGestureInsets = insets;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetSystemGestureInsets);
      await tester.runAsync(() => settings.setSkipStep(15));
      final videoPlayer = await createPlayingVideo(tester,
          aspectRatio: 390 / height, lengthSeconds: 180);
      const startingPosition = Duration(seconds: 60);
      player.seek(startingPosition);
      await tester.pumpWidget(hostControls(SizedBox(
        width: 390,
        height: height,
        child: PlayerControls(mediaPlayerCubit: videoPlayer),
      )));
      await tester.pump();
      final bounds = tester.getRect(find.byType(PlayerControls));
      final left = bounds.topLeft + Offset(5, bounds.height * .3);
      final right = bounds.topRight + Offset(-5, bounds.height * .3);

      Future<void> doubleTap(Offset point) async {
        await tester.tapAt(point);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(point);
        await tester.pump();
      }

      await doubleTap(left);
      expect(player.state.position, const Duration(seconds: 45));
      await doubleTap(right);
      expect(player.state.position, startingPosition);

      await tester.pump(const Duration(seconds: 1));
      for (final (point, inward) in [(left, 1.0), (right, -1.0)]) {
        final swipe = await tester.startGesture(point);
        await swipe.moveBy(Offset(30 * inward, 0));
        await swipe.moveBy(Offset(130 * inward, 0));
        await tester.pump();
        expect(find.byType(SeekPreview), findsNothing);
        await swipe.up();
        await tester.pump();
        expect(player.state.position, startingPosition);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final (label, stage, fullscreen) in [
    ('inline wide', const Size(320, 180), false),
    ('fullscreen tall', const Size(320, 600), true),
  ]) {
    testWidgets('portrait $label surface requires deliberate horizontal intent',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final seeks = <Duration>[];
      final haptics = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call);
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox.fromSize(
            size: stage,
            child: FlowVideoGestures(
              video: null,
              duration: const Duration(minutes: 3),
              readPosition: () => const Duration(minutes: 1),
              canSeek: true,
              toggleControls: () {},
              togglePlayback: () {},
              rewind: () {},
              fastForward: () {},
              seek: seeks.add,
              exitFullscreen: fullscreen ? () {} : null,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ));
      final start = tester.getCenter(find.byType(FlowVideoGestures));
      final preview = find.byType(SeekPreview);

      // Other recognizers can leave the arena before the new intent threshold.
      // Many little horizontal moves still must not preview or seek.
      final jitter = await tester.startGesture(start);
      for (var i = 0; i < 7; i++) {
        await jitter.moveBy(const Offset(4, 0));
        await tester.pump();
        expect(preview, findsNothing);
      }
      await jitter.up();
      await tester.pump();
      expect(seeks, isEmpty);
      expect(haptics, isEmpty);

      for (final moves in [
        [const Offset(0, 22), const Offset(0, 8), const Offset(90, -30)],
        [const Offset(12, 10), const Offset(12, 10), const Offset(80, -20)],
      ]) {
        final rejected = await tester.startGesture(start);
        for (final delta in moves) {
          await rejected.moveBy(delta);
          await tester.pump();
          expect(preview, findsNothing);
        }
        await rejected.up();
        await tester.pump();
        expect(seeks, isEmpty);
        expect(haptics, isEmpty);
      }

      final deliberate = await tester.startGesture(start);
      for (var i = 0; i < 8; i++) {
        await deliberate.moveBy(const Offset(4, 0));
        await tester.pump();
      }
      expect(preview, findsNothing); // no jump on intent activation
      expect(haptics, isEmpty);
      await deliberate.moveBy(const Offset(40, 0));
      await tester.pump();
      const target = Duration(milliseconds: 71250);
      expect(tester.widget<SeekPreview>(preview).position, target);
      expect(seeks, isEmpty);
      await deliberate.up();
      await tester.pump();
      expect(preview, findsNothing);
      expect(seeks, [target]);

      // A single large first move retains only the travel beyond the gate.
      final oneMove = await tester.startGesture(start);
      await oneMove.moveBy(const Offset(72, 0));
      await tester.pump();
      expect(tester.widget<SeekPreview>(preview).position, target);
      await oneMove.up();
      await tester.pump();
      expect(seeks, [target, target]);

      final canceled = await tester.startGesture(start);
      await canceled.moveBy(const Offset(-36, 0));
      await canceled.moveBy(const Offset(-60, 4));
      await tester.pump();
      expect(preview, findsOneWidget);
      await canceled.cancel();
      await tester.pump();
      expect(preview, findsNothing);
      expect(seeks, [target, target]);
    });
  }

  testWidgets('portrait surface honors a larger device touch slop',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final seeks = <Duration>[];
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          gestureSettings: const DeviceGestureSettings(touchSlop: 48),
        ),
        child: child!,
      ),
      home: Center(
        child: SizedBox(
          width: 320,
          height: 180,
          child: FlowVideoGestures(
            video: null,
            duration: const Duration(minutes: 3),
            readPosition: () => const Duration(minutes: 1),
            canSeek: true,
            toggleControls: () {},
            togglePlayback: () {},
            rewind: () {},
            fastForward: () {},
            seek: seeks.add,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    ));
    final start = tester.getCenter(find.byType(FlowVideoGestures));
    final swipe = await tester.startGesture(start);
    await swipe.moveBy(const Offset(42, 0));
    await tester.pump();
    expect(find.byType(SeekPreview), findsNothing);
    await swipe.moveBy(const Offset(6, 0));
    await tester.pump();
    expect(find.byType(SeekPreview), findsNothing);
    await swipe.moveBy(const Offset(40, 0));
    await tester.pump();
    const target = Duration(milliseconds: 71250);
    expect(
        tester.widget<SeekPreview>(find.byType(SeekPreview)).position, target);
    await swipe.up();
    await tester.pump();
    expect(seeks, [target]);
  });

  testWidgets(
      'Flow horizontal drag previews 90s across the stage and commits on release',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester, lengthSeconds: 180);
    player.seek(const Duration(seconds: 60));
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pump(const Duration(seconds: 4));
    final bounds = tester.getRect(find.byType(PlayerControls));
    final start =
        bounds.topLeft + Offset(bounds.width * .30, bounds.height * .35);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(30, 0)); // Claim the horizontal axis.
    await gesture.moveBy(Offset(bounds.width / 3, 0));
    await tester.pump();
    expect(find.byType(SeekPreview), findsOneWidget);
    expect(player.state.position, const Duration(seconds: 60));
    await gesture.up();
    await tester.pump();
    expect(find.byType(SeekPreview), findsNothing);
    expect(player.state.mediaCommand?.type, MediaCommandType.seek);
    expect(player.state.position, const Duration(seconds: 90));

    final canceled = await tester.startGesture(start);
    await canceled.moveBy(const Offset(-30, 0));
    await canceled.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(find.byType(SeekPreview), findsOneWidget);
    await canceled.cancel();
    await tester.pump();
    expect(find.byType(SeekPreview), findsNothing);
    expect(player.state.position, const Duration(seconds: 90));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'fullscreen zoom waits for two-finger motion and preserves seek',
    (tester) async {
      final zoom = FullscreenVideoZoom();
      final seeks = <Duration>[];
      var transforms = 0;
      var exits = 0;
      zoom.addListener(() => transforms++);
      addTearDown(zoom.dispose);
      await _showZoomSurface(tester, zoom, seeks,
          exitFullscreen: () => exits++);
      final center = tester.getCenter(find.byType(FlowVideoGestures));
      final updatesAtRest = transforms;

      final first = await tester.startGesture(center - const Offset(30, 0));
      final second = await tester.startGesture(center + const Offset(30, 0));
      await first.moveBy(const Offset(-kTouchSlop * 0.8, 0));
      await first.up();
      await second.up();
      await tester.pump(kDoubleTapTimeout);
      expect(transforms, updatesAtRest);
      expect(zoom.scale, 1);
      expect(zoom.offset, Offset.zero);
      expect(seeks, isEmpty);

      final swipe = await tester.startGesture(center - const Offset(80, 0));
      await swipe.moveBy(const Offset(32, 0));
      await swipe.moveBy(const Offset(80, 0));
      await tester.pump();
      expect(find.byType(SeekPreview), findsOneWidget);
      expect(seeks, isEmpty);

      final lateFinger = await tester.startGesture(
        center + const Offset(50, 0),
      );
      await lateFinger.moveBy(const Offset(30, 0));
      await swipe.moveBy(const Offset(30, 0));
      await lateFinger.up();
      await swipe.up();
      await tester.pump();
      expect(seeks, hasLength(1));
      expect(seeks.single, greaterThan(const Duration(minutes: 1)));
      expect(zoom.scale, 1);
      expect(find.byType(SeekPreview), findsNothing);

      final upper = await tester.startGesture(center - const Offset(0, 45));
      final lower = await tester.startGesture(center + const Offset(0, 15));
      await lower.moveBy(const Offset(0, 80));
      await upper.moveBy(const Offset(0, -30));
      await lower.up();
      await upper.up();
      await tester.pump();
      expect(zoom.scale, greaterThan(1));
      expect(exits, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'fullscreen pinch and pan respect the viewport, letterboxing and reset',
    (tester) async {
      final zoom = FullscreenVideoZoom();
      final seeks = <Duration>[];
      var verticalDrags = 0;
      addTearDown(zoom.dispose);
      await _showZoomSurface(
        tester,
        zoom,
        seeks,
        onVerticalDrag: () => verticalDrags++,
      );
      final center = tester.getCenter(find.byType(FlowVideoGestures));
      final picture = find.byKey(_zoomPictureKey);
      final fittedFrame = tester.getRect(picture);

      final left = await tester.startGesture(center - const Offset(40, 0));
      final right = await tester.startGesture(center + const Offset(40, 0));
      await left.moveBy(const Offset(-25, 0));
      await right.moveBy(const Offset(25, 0));
      await left.up();
      await right.up();
      await tester.pump();
      expect(zoom.scale, greaterThan(1));
      expect(zoom.scale * _zoomSource.height, lessThan(_zoomViewport.height));

      // With both fingers down, pan must win over the nested vertical drag.
      final panLeft = await tester.startGesture(center - const Offset(75, 0));
      final panRight = await tester.startGesture(center + const Offset(75, 0));
      await panRight.moveBy(const Offset(0, 42));
      await panLeft.moveBy(const Offset(0, 42));
      await panRight.moveBy(const Offset(42, 0));
      await panLeft.moveBy(const Offset(42, 0));
      await tester.pump();
      expect(zoom.offset.dx, greaterThan(0));
      expect(zoom.offset.dy, 0);
      expect(verticalDrags, 0);
      await panLeft.up();
      final zoomAtLift = (zoom.scale, zoom.offset);
      await panRight.moveBy(const Offset(90, 90));
      await panRight.up();
      expect((zoom.scale, zoom.offset), zoomAtLift);

      final outerLeft = await tester.startGesture(center - const Offset(15, 0));
      final outerRight = await tester.startGesture(
        center + const Offset(15, 0),
      );
      await outerLeft.moveBy(const Offset(-500, 180));
      await outerRight.moveBy(const Offset(1100, 180));
      await tester.pump();
      expect(zoom.scale, 6);
      final expandedFrame = tester.getRect(picture);
      final viewport = Rect.fromCenter(
        center: center,
        width: _zoomViewport.width,
        height: _zoomViewport.height,
      );
      expect(expandedFrame.left, lessThanOrEqualTo(viewport.left + .01));
      expect(expandedFrame.right, greaterThanOrEqualTo(viewport.right - .01));
      expect(expandedFrame.top, lessThanOrEqualTo(viewport.top + .01));
      expect(expandedFrame.bottom, greaterThanOrEqualTo(viewport.bottom - .01));
      expect(seeks, isEmpty);
      expect(verticalDrags, 0);

      zoom.reset();
      await outerLeft.moveBy(const Offset(60, 0));
      await outerLeft.up();
      await outerRight.up();
      await tester.pump();
      expect(zoom.scale, 1);
      expect(zoom.offset, Offset.zero);
      expect(tester.getRect(picture), fittedFrame);

      final swipe = await tester.startGesture(center);
      await swipe.moveBy(const Offset(0, 42));
      await swipe.moveBy(const Offset(0, 20));
      await swipe.up();
      expect(verticalDrags, 1);
      expect(zoom.scale, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final playing in [true, false]) {
    testWidgets(
        'buffering keeps the center control tappable (playing=$playing)',
        (tester) async {
      final videoPlayer = await createPlayingVideo(tester, playing: playing);
      player.setEvent(const MediaEvent(state: MediaState.buffering));
      await tester.pumpWidget(hostControls(SizedBox(
        width: 640,
        height: 360,
        child: PlayerControls(mediaPlayerCubit: videoPlayer),
      )));
      await tester.pump(Duration.zero);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final control = find.byIcon(playing ? Icons.pause : Icons.play_arrow);
      expect(control.hitTestable(), findsOneWidget);
      await tester.tap(control);
      expect(player.state.mediaCommand?.type,
          playing ? MediaCommandType.pause : MediaCommandType.play);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a quick Flow center-button tap pauses without a tap delay',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));

    await tester.pump(Duration.zero); // Start the transport animations.
    await tester.tap(find.byIcon(Icons.pause));
    expect(player.state.mediaCommand?.type, MediaCommandType.pause,
        reason: 'A button tap must complete as soon as the finger lifts');
    expect(videoPlayer.speedChanges, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a deliberate center-button press still pauses playback',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    final press =
        await tester.startGesture(tester.getCenter(find.byIcon(Icons.pause)));
    await tester.pump(const Duration(milliseconds: 300));
    await press.up();
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(videoPlayer.speedChanges, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('rewind hold preserves the device touch movement tolerance',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(MediaQuery(
      data: const MediaQueryData(
          gestureSettings: DeviceGestureSettings(touchSlop: 40)),
      child: SizedBox(
        width: 390,
        height: 220,
        child: PlayerControls(mediaPlayerCubit: videoPlayer),
      ),
    )));
    final bounds = tester.getRect(find.byType(PlayerControls));
    final hold =
        await tester.startGesture(bounds.topLeft + const Offset(40, 60));
    // More than Flutter's default 18, less than this device's tolerance.
    await hold.moveBy(const Offset(24, 0));
    await tester.pump(const Duration(milliseconds: 200));
    expect(videoPlayer.rewindChanges, [2]);
    await hold.up();
    expect(videoPlayer.rewindReleases, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (width, seconds, count) in const [
    (411.0, 1233, 40),
    (910 / 3, 910, 29),
  ]) {
    test('chapter markers respect the 10 dp threshold at width $width', () {
      final track = Rect.fromLTWH(0, 0, width, 5);
      final duration = Duration(seconds: seconds);
      final chapters = [
        for (var i = 1; i <= count; i++)
          VideoChapter(title: 'Part $i', start: Duration(seconds: 30 * i)),
      ];
      for (final direction in TextDirection.values) {
        void Function(Canvas) draw(Duration length) =>
            (canvas) => paintWatchChapterMarkers(canvas, track,
                chapters: chapters, duration: length, textDirection: direction);
        expect(draw(duration), paintsExactlyCountTimes(#drawRect, 2 * count));
        expect(draw(duration + const Duration(microseconds: 1)),
            paintsExactlyCountTimes(#drawRect, 2 * ((count + 1) ~/ 2)));
      }
    });
  }

  test('chapter markers keep contrasting, separated boundaries and mirror RTL',
      () {
    const chapters = [
      VideoChapter(title: 'Start', start: Duration.zero),
      VideoChapter(title: 'Middle', start: Duration(seconds: 25)),
      VideoChapter(title: 'Close', start: Duration(seconds: 26)),
      VideoChapter(title: 'Later', start: Duration(seconds: 60)),
      VideoChapter(title: 'End', start: Duration(seconds: 100)),
      VideoChapter(title: 'Past end', start: Duration(seconds: 110)),
    ];
    const track = Rect.fromLTWH(4, 8, 100, 5);
    void Function(Canvas) draw(TextDirection direction, Duration duration) =>
        (canvas) => paintWatchChapterMarkers(canvas, track,
            chapters: chapters, duration: duration, textDirection: direction);
    const duration = Duration(seconds: 100);
    expect(draw(TextDirection.ltr, duration),
        paintsExactlyCountTimes(#drawRect, 4));
    expect(
        draw(TextDirection.ltr, duration),
        paints
          ..rect(
              rect: const Rect.fromLTRB(27.5, 8, 30.5, 13), color: Colors.black)
          ..rect(
              rect: const Rect.fromLTRB(28.5, 8, 29.5, 13), color: Colors.white)
          ..rect(
              rect: const Rect.fromLTRB(62.5, 8, 65.5, 13),
              color: Colors.black));
    expect(
        draw(TextDirection.rtl, duration),
        paints
          ..rect(
              rect: const Rect.fromLTRB(77.5, 8, 80.5, 13), color: Colors.black)
          ..rect(
              rect: const Rect.fromLTRB(78.5, 8, 79.5, 13), color: Colors.white)
          ..rect(
              rect: const Rect.fromLTRB(42.5, 8, 45.5, 13),
              color: Colors.black));
    expect(draw(TextDirection.ltr, Duration.zero), paintsNothing);
  });

  for (final (size, fullscreen) in const [
    (Size(320, 180), false),
    (Size(720, 405), false),
    (Size(640, 360), true),
  ]) {
    testWidgets(
        'Watch chapter picker follows the playhead and jumps in ${fullscreen ? 'fullscreen' : 'embedded video'} at ${size.width} dp',
        (tester) async {
      const source = Video(
          videoId: 'transport-chapters',
          lengthSeconds: 90,
          description: '0:00 Opening\n0:30 Setup\n1:00 Final section');
      final video = await createPlayingVideo(tester,
          source: source,
          playing: false,
          sponsorSegments: const [Pair(20000, 40000)]);
      if (fullscreen) player.setFullScreen(FullScreenState.fullScreen);
      await tester.pumpWidget(hostControls(Builder(builder: (context) {
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.6)),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: PlayerControls(mediaPlayerCubit: video),
            ),
          ),
        );
      })));
      await tester.pumpAndSettle();
      final action = find.byKey(const ValueKey('watch-transport-chapters'));
      expect(action.hitTestable(), findsOneWidget);
      expect(tester.getSize(action).shortestSide,
          greaterThanOrEqualTo(kMinInteractiveDimension));
      expect(find.byTooltip('Chapters\n00:00 · Opening'), findsOneWidget);
      player.reportPosition(const Duration(seconds: 35));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Chapters\n00:30 · Setup'), findsOneWidget);
      if (size.width >= 600) {
        expect(
            find.descendant(of: action, matching: find.text('00:30 · Setup')),
            findsOneWidget);
      }
      final slider = find
          .byKey(ValueKey(fullscreen ? 'watch-seekbar' : 'flow-watch-seekbar'));
      expect(slider.hitTestable(), findsOneWidget);
      expect(Directionality.of(tester.element(slider)),
          fullscreen ? TextDirection.rtl : TextDirection.ltr);
      expect(tester.widget<Slider>(slider).semanticFormatterCallback!(35000),
          '00:35 · Setup');
      final trackPaint = paints;
      if (!fullscreen) {
        trackPaint.something((method, args) =>
            method == #drawRect &&
            (args[0] as Rect).left > 60 &&
            (args[1] as Paint).color.toARGB32() == 0xff42bba9);
      }
      expect(
          slider,
          trackPaint
            ..something((method, args) =>
                method == #drawRect && (args[1] as Paint).color == Colors.black)
            ..rect(color: Colors.white));
      final initialBounds = tester.getRect(slider);
      final pointer = await tester.startGesture(initialBounds.center);
      await pointer.moveBy(const Offset(-40, 0));
      await tester.pump();
      expect(action, findsNothing);
      expect(find.byKey(const ValueKey('flow-watch-time-pill')), findsNothing);
      expect(tester.getRect(slider), initialBounds);
      await pointer.cancel();
      await tester.pumpAndSettle();
      expect(player.state.position, const Duration(seconds: 35));
      expect(action.hitTestable(), findsOneWidget);
      await tester.tap(action);
      await tester.pumpAndSettle();
      final setup = find.descendant(
          of: find.byKey(const ValueKey('watch-chapter-list')),
          matching: find.widgetWithText(ListTile, 'Setup'));
      expect(tester.widget<ListTile>(setup).selected, isTrue);
      await tester.tap(find.widgetWithText(ListTile, 'Final section'));
      await tester.pumpAndSettle();
      expect(player.state.position, const Duration(seconds: 60));
      expect(player.state.isPlaying, isFalse);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  Future<PlayerControlsCubit> mountSeekbar(WidgetTester tester,
      {bool fullscreen = true}) async {
    final video = await createPlayingVideo(tester,
        source: const Video(videoId: 'description-chapters', lengthSeconds: 60),
        playing: false);
    if (fullscreen) player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 640,
      height: 360,
      child: PlayerControls(mediaPlayerCubit: video),
    )));
    await tester.pumpAndSettle();
    return tester.element(find.byType(Slider)).read<PlayerControlsCubit>();
  }

  for (final fullscreen in [false, true]) {
    testWidgets(
        'Watch updates the timeline without rebuilding controls (fullscreen: $fullscreen)',
        (tester) async {
      await mountSeekbar(tester, fullscreen: fullscreen);
      final rewind = find.widgetWithIcon(IconButton, Icons.fast_rewind);
      final before = tester.widget<IconButton>(rewind);
      for (var second = 1; second <= 6; second++) {
        player.reportPosition(Duration(seconds: second));
        await tester.pump();
        await tester.pump();
        expect(
            tester.widget<Slider>(find.byType(Slider)).value, second * 1000.0);
        expect(tester.widget<IconButton>(rewind), same(before));
      }
    });
  }

  testWidgets(
      'Watch seekbar preserves its buffered range when a seek starts buffering',
      (tester) async {
    final controls = await mountSeekbar(tester, fullscreen: false);
    final slider = find.byKey(const ValueKey('flow-watch-seekbar'));
    Future<void> observe(MediaEvent event, int expectedSeconds) async {
      player.setEvent(event);
      await tester.pump();
      await tester.pump();
      expect(player.state.bufferedPosition, Duration(seconds: expectedSeconds));
      expect(controls.state.buffer, player.state.bufferedPosition);
      expect(tester.widget<Slider>(slider).secondaryTrackValue,
          expectedSeconds * 1000.0);
    }

    const range = MediaEvent<Duration>(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: Duration(seconds: 33));
    await observe(range, 33);
    await observe(const MediaEvent(state: MediaState.buffering), 33);
    await observe(const MediaEvent(state: MediaState.ready), 33);
    await observe(
        const MediaEvent<Duration>(
            state: MediaState.playing,
            type: MediaEventType.bufferChanged,
            value: Duration.zero),
        0);
    await observe(range, 33);
    player.replaceOccurrence();
    await observe(const MediaEvent(state: MediaState.loading), 0);
    await observe(
        const MediaEvent<Duration>(
            state: MediaState.ready,
            type: MediaEventType.durationChanged,
            value: Duration(seconds: 20)),
        0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets(
      'mounted and reopened Watch controls agree after terminal and invalid buffer updates',
      (tester) async {
    final video = await createPlayingVideo(tester);
    Future<void> mount() async {
      await tester.pumpWidget(hostControls(SizedBox(
          width: 390,
          height: 220,
          child: PlayerControls(key: UniqueKey(), mediaPlayerCubit: video))));
      await tester.pumpAndSettle();
    }

    await mount();
    final slider = find.byKey(const ValueKey('flow-watch-seekbar'));
    final clears = [
      for (final state in [
        MediaState.idle,
        MediaState.completed,
        MediaState.error
      ])
        MediaEvent(state: state),
      const MediaEvent<Duration>(
          state: MediaState.playing,
          type: MediaEventType.bufferChanged,
          value: Duration(seconds: -1)),
      const MediaEvent(
          state: MediaState.playing, type: MediaEventType.bufferChanged),
    ];
    for (final clear in clears) {
      player.setEvent(const MediaEvent<Duration>(
          state: MediaState.playing,
          type: MediaEventType.bufferChanged,
          value: Duration(seconds: 33)));
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(slider).secondaryTrackValue, 33000);
      final mounted = tester.element(slider).read<PlayerControlsCubit>();
      player.setEvent(clear);
      await tester.pumpAndSettle();
      expect(player.state.bufferedPosition, Duration.zero);
      expect(mounted.state.buffer, Duration.zero);
      player.setEvent(const MediaEvent(state: MediaState.ready));
      await mount();
      expect(tester.element(slider).read<PlayerControlsCubit>(),
          isNot(same(mounted)));
      expect(tester.widget<Slider>(slider).secondaryTrackValue, 0);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final fullscreen in [false, true]) {
    testWidgets(
        'diagonal timeline drag seeks only on release (fullscreen=$fullscreen)',
        (tester) async {
      tester.view.physicalSize = const Size(540, 1080);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final video =
          await createPlayingVideo(tester, lengthSeconds: 750, playing: false);
      const initial = Duration(seconds: 32);
      player.reportPosition(initial);
      if (fullscreen) player.setFullScreen(FullScreenState.fullScreen);
      final minimizeUpdates = <double>[];
      final minimizeEndings = <bool>[];
      await tester.pumpWidget(hostControls(MinimizeDragScope(
          identity: video,
          onUpdate: minimizeUpdates.add,
          onEnd: minimizeEndings.add,
          child: MinimizeOnSwipeDown(
              enabled: !fullscreen,
              onSwipeDown: player.showMiniPlayer,
              child: SizedBox(
                width: 360,
                height: fullscreen ? 720 : 202.5,
                child: PlayerControls(mediaPlayerCubit: video),
              )))));
      await tester.pumpAndSettle();
      final mode = player.state.fullScreenState;
      final slider = find
          .byKey(ValueKey(fullscreen ? 'watch-seekbar' : 'flow-watch-seekbar'));
      final bounds = tester.getRect(slider);
      final start =
          bounds.centerLeft + Offset(85 / tester.view.devicePixelRatio, 0);
      final drag = await tester.startGesture(start);
      Duration preview() =>
          tester.widget<SeekPreview>(find.byType(SeekPreview)).position;
      const steps = 60;
      final travel = const Offset(248, 209) - const Offset(85, 399);
      final step = travel / tester.view.devicePixelRatio / steps.toDouble();
      final frame = const Duration(seconds: 3) ~/ steps;
      await tester.pump();
      if (!fullscreen) expect(preview(), const Duration(milliseconds: 110714));
      late Duration from;
      late Duration coarse;
      late Duration beforeLast;
      for (var i = 0; i < steps; i++) {
        await drag.moveBy(step);
        await tester.pump(frame);
        expect(player.state.position, initial, reason: 'step $i');
        if (i == steps ~/ 4) from = preview();
        if (i == steps ~/ 4 + 1) coarse = preview() - from;
        if (i == steps - 2) beforeLast = preview();
      }
      expect(find.text('¼×'), findsOneWidget);
      final target = preview();
      expect(coarse, greaterThan(Duration.zero));
      expect((target - beforeLast).inMilliseconds,
          closeTo(coarse.inMilliseconds / 4, 1));
      expect(player.seeks, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(player.seeks, [target]);
      expect(player.state.fullScreenState, mode);
      expect(player.state.isPlaying, isFalse);
      if (!fullscreen) {
        final horizontal = await tester.startGesture(start);
        await horizontal.moveTo(
            bounds.centerLeft + Offset(279 / tester.view.devicePixelRatio, 0));
        await horizontal.up();
        await tester.pumpAndSettle();
        expect(player.state.position, const Duration(milliseconds: 387857));
      }
      await tester.tapAt(bounds.centerRight - const Offset(1, 0));
      await tester.pumpAndSettle();
      expect(player.state.position, const Duration(seconds: 750));
      await tester.tapAt(bounds.centerLeft + const Offset(1, 0));
      await tester.pumpAndSettle();
      expect(player.state.position, Duration.zero);
      final down = await tester.startGesture(bounds.center);
      await down.moveBy(const Offset(15, 80));
      await down.moveTo(bounds.center + const Offset(25, 235));
      await down.up();
      await tester.pumpAndSettle();
      expect(minimizeUpdates, isEmpty);
      expect(minimizeEndings, isEmpty);
      expect(player.state.isMini, isFalse);
      expect(player.state.fullScreenState, mode);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('timeline keeps Material keyboard and accessibility adjustments',
      (tester) async {
    final semantics = tester.ensureSemantics();
    await mountSeekbar(tester);
    final slider = find.byType(Slider);
    final data = tester.getSemantics(slider).getSemanticsData();
    expect(data.hasAction(SemanticsAction.increase), isTrue);
    semantics.dispose();
    final track = find.descendant(
        of: slider, matching: find.byType(CompositedTransformTarget));
    Focus.of(tester.element(track)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(player.state.position, greaterThan(Duration.zero));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('fading Watch controls leaves every seek target in place',
      (tester) async {
    final controls = await mountSeekbar(tester, fullscreen: false);
    final timeline = find.byKey(const ValueKey('flow-watch-seekbar'));
    final bounds = tester.getRect(timeline);
    final point = bounds.centerLeft + Offset(bounds.width / 6, 0);
    await tester.tapAt(point);
    await tester.pumpAndSettle();
    final target = player.seeks.single;
    controls.hideControls();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('flow-watch-time-pill')), findsNothing);
    final drag = await tester.startGesture(bounds.center);
    await drag.moveTo(point);
    await tester.pump();
    expect(
        tester.widget<SeekPreview>(find.byType(SeekPreview)).position, target);
    await drag.up();
    await tester.pumpAndSettle();
    expect(player.seeks, [target, target]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const scrubStep = Offset(40, 0);
  Future<TestGesture> startScrub(
      WidgetTester tester, PlayerControlsCubit controls) async {
    final drag =
        await tester.startGesture(tester.getCenter(find.byType(Slider)));
    await drag.moveBy(scrubStep);
    await tester.pump();
    expect(controls.state.draggingPositionSlider, isTrue);
    return drag;
  }

  Future<void> finishScrub(WidgetTester tester, PlayerControlsCubit controls,
      TestGesture drag) async {
    final before = controls.state.position;
    final playingAt = player.state.position;
    await drag.moveBy(scrubStep);
    await tester.pump();
    final target =
        tester.widget<SeekPreview>(find.byType(SeekPreview)).position;
    expect(player.state.position, playingAt);
    await drag.up();
    await tester.pumpAndSettle();
    expect(controls.state.draggingPositionSlider, isFalse);
    expect(find.byType(SeekPreview), findsNothing);
    expect(target, greaterThan(before));
    expect(player.state.position, target);
    expect(player.state.isPlaying, isFalse);
  }

  for (final left in [true, false]) {
    testWidgets(
        'fullscreen drag stays at the endpoint in the ${left ? "left" : "right"} gutter',
        (tester) async {
      final controls = await mountSeekbar(tester);
      final bounds = tester.getRect(find.byType(Slider));
      final edge = left ? bounds.centerLeft : bounds.centerRight;
      final inward = Offset(left ? 1 : -1, 0);
      final endpoint = left ? Duration.zero : controls.state.duration;
      final inset = const RoundSliderOverlayShape().overlayRadius;
      final drag = await tester.startGesture(edge + inward);
      await drag.moveTo(edge + inward * inset);
      await tester.pump();
      expect(controls.state.position, endpoint);
      await drag.moveTo(edge - inward * inset);
      await drag.moveTo(edge - inward);
      await drag.up();
      await tester.pumpAndSettle();
      expect(player.seeks, [endpoint]);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final fullscreen in [false, true]) {
    testWidgets(
        'a missing timeline duration cancels a held touch (fullscreen=$fullscreen)',
        (tester) async {
      final controls = await mountSeekbar(tester, fullscreen: fullscreen);
      final drag = await startScrub(tester, controls);
      await drag.moveBy(const Offset(0, -80));
      await tester.pump();
      expect(find.text('¼×'), findsOneWidget);
      controls.setDuration(Duration.zero);
      await tester.pumpAndSettle();
      expect(find.text('¼×'), findsNothing);
      if (!fullscreen) expect(find.byType(Slider), findsNothing);
      controls.setDuration(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('¼×'), findsNothing);
      await drag.up();
      await tester.pumpAndSettle();
      expect(controls.state.draggingPositionSlider, isFalse);
      expect(player.seeks, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a fullscreen seek survives chapters arriving mid-drag',
      (tester) async {
    final controls = await mountSeekbar(tester);
    final drag = await startScrub(tester, controls);
    final preview = find.byType(SeekPreview);
    expect(tester.widget<SeekPreview>(preview).chapterTitle, isNull);
    expect(player.state.position, Duration.zero);
    player.replaceWithChapteredVideo();
    await tester.pumpAndSettle();
    expect(tester.widget<SeekPreview>(preview).chapterTitle, 'Setup');
    expect(player.state.position, Duration.zero);
    await finishScrub(tester, controls, drag);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final entering in [true, false]) {
    testWidgets(
        '${entering ? "entering" : "leaving"} fullscreen cancels a seek mid-drag',
        (tester) async {
      final controls = await mountSeekbar(tester, fullscreen: !entering);
      final slider = find.byType(Slider);
      final drag = await startScrub(tester, controls);
      expect(find.byType(SeekPreview), findsOneWidget);
      player.setFullScreen(entering
          ? FullScreenState.fullScreen
          : FullScreenState.notFullScreen);
      await tester.pumpAndSettle();
      expect(controls.state.draggingPositionSlider, isFalse);
      await drag.up();
      await tester.pumpAndSettle();
      expect(controls.state.draggingPositionSlider, isFalse);
      expect(find.byType(SeekPreview), findsNothing);
      expect(player.state.position, Duration.zero);
      expect(controls.state.position, player.state.position);
      await tester.tap(slider);
      await tester.pumpAndSettle();
      expect(player.state.position, greaterThan(Duration.zero));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final fullscreen in [true, false]) {
    testWidgets(
        'picture-in-picture retires the held seek (fullscreen=$fullscreen)',
        (tester) async {
      final controls = await mountSeekbar(tester, fullscreen: fullscreen);
      final drag = await startScrub(tester, controls);
      player.showPip(true);
      await tester.pumpAndSettle();
      expect(controls.state.draggingPositionSlider, isFalse);
      expect(find.byType(Slider), findsNothing);
      await drag.up();
      player.showPip(false);
      await tester.pumpAndSettle();
      expect(player.state.position, Duration.zero);
      expect(find.byType(SeekPreview), findsNothing);
      player.reportPosition(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(controls.state.position, const Duration(seconds: 7));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'fullscreen change retires a picture drag (fullscreen=$fullscreen)',
        (tester) async {
      await mountSeekbar(tester, fullscreen: fullscreen);
      final surface = tester.getRect(find.byType(FlowVideoGestures));
      final drag =
          await tester.startGesture(surface.topLeft + const Offset(120, 110));
      await drag.moveBy(scrubStep);
      await drag.moveBy(scrubStep);
      await tester.pump();
      expect(find.byType(SeekPreview), findsOneWidget);
      player.setFullScreen(fullscreen
          ? FullScreenState.notFullScreen
          : FullScreenState.fullScreen);
      await tester.pumpAndSettle();
      await drag.moveBy(scrubStep);
      await drag.up();
      await tester.pumpAndSettle();
      expect(player.state.position, Duration.zero);
      expect(find.byType(SeekPreview), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final hidden in [true, false]) {
    testWidgets(
        'fullscreen double-tap feedback expires mid-drag (controls hidden: $hidden)',
        (tester) async {
      final controls = await mountSeekbar(tester);
      if (hidden) {
        controls.hideControls();
        await tester.pumpAndSettle();
      }
      final bounds = tester.getRect(find.byType(PlayerControls));
      final right =
          bounds.topLeft + Offset(bounds.width * .85, bounds.height * .3);
      await tester.tapAt(right);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(right);
      await tester.pumpAndSettle();
      expect(controls.state.justDoubleTappedSkip, isTrue);
      expect(controls.state.displayControls, !hidden);
      final skipped = player.state.position;
      expect(skipped, greaterThan(Duration.zero));
      final slider = find.byKey(const ValueKey('watch-seekbar'));
      final drag = await startScrub(tester, controls);
      await tester.pump(const Duration(seconds: 2));
      expect(controls.state.justDoubleTappedSkip, isFalse);
      expect(slider, findsOneWidget);
      expect(player.state.position, skipped);
      await finishScrub(tester, controls, drag);
      expect(slider, hidden ? findsNothing : findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('fullscreen chapter controls and gestures seek while paused',
      (tester) async {
    final videoPlayer = await createPlayingVideo(
      tester,
      source: const Video(videoId: 'chapters', lengthSeconds: 90, chapters: [
        VideoChapter(title: 'Intro', start: Duration(seconds: 10)),
        VideoChapter(title: 'Setup', start: Duration(seconds: 30)),
        VideoChapter(title: 'Results', start: Duration(seconds: 60)),
      ]),
      playing: false,
    );
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 540,
      height: 320,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();

    final bounds = tester.getRect(find.byType(PlayerControls));
    Future<void> doubleTapWithTwoFingers(double x) async {
      for (var tap = 0; tap < 2; tap++) {
        final first = await tester
            .startGesture(bounds.topLeft + Offset(x, bounds.height / 3));
        final second = await tester.startGesture(
            bounds.topLeft + Offset(x + 30, bounds.height / 3 + 16));
        await first.up();
        await second.up();
        await tester.pump(const Duration(milliseconds: 60));
      }
      await tester.pump(kDoubleTapTimeout);
    }

    Finder chapterButton(String label) => find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == label);
    final previous = chapterButton('Previous chapter');
    final next = chapterButton('Next chapter');
    expect(tester.widget<IconButton>(previous).onPressed, isNull);
    await doubleTapWithTwoFingers(70);
    expect(player.state.position, Duration.zero);
    expect(player.state.mediaCommand?.type, MediaCommandType.enterFullScreen);
    await tester.tap(next);
    await tester.pump();
    expect(player.state.position, const Duration(seconds: 10));
    expect(player.state.mediaCommand?.type, MediaCommandType.seek);

    await doubleTapWithTwoFingers(410);
    expect(player.state.position, const Duration(seconds: 30));
    await doubleTapWithTwoFingers(70);
    expect(player.state.position, const Duration(seconds: 10));

    player.seek(const Duration(seconds: 34));
    await tester.pump();
    await tester.tap(previous);
    await tester.pump();
    expect(player.state.position, const Duration(seconds: 30));

    await tester.tap(next);
    await tester.pump();
    final lastSeek = player.state.mediaCommand;
    expect(player.state.position, const Duration(seconds: 60));
    expect(tester.widget<IconButton>(next).onPressed, isNull);
    await doubleTapWithTwoFingers(410);
    expect(player.state.mediaCommand, same(lastSeek));
    expect(player.state.isPlaying, isFalse);
    expect(videoPlayer.speedChanges, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'previous and next chapter actions require fullscreen and loaded chapters',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 540,
      height: 320,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    final chapterAction = find.byTooltip('Next chapter');
    final picker = find.byKey(const ValueKey('watch-transport-chapters'));
    expect(chapterAction, findsNothing);
    expect(picker, findsNothing);
    expect(player.skipFullscreenChapter(forward: true), isFalse);

    player.setFullScreen(FullScreenState.notFullScreen);
    player.replaceWithChapteredVideo();
    await tester.pumpAndSettle();
    expect(chapterAction, findsNothing);
    expect(picker.hitTestable(), findsOneWidget);
    expect(player.skipFullscreenChapter(forward: true), isFalse);

    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpAndSettle();
    expect(player.fullscreenChapterTargets.next?.start,
        const Duration(seconds: 30));
    expect(chapterAction, findsOneWidget);
    await tester.tap(chapterAction);
    expect(player.state.position, const Duration(seconds: 30));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const offlineChapters = DownloadedVideo(
    videoId: 'saved-chapters',
    title: 'Saved video',
    downloadComplete: true,
    lengthSeconds: 90,
    quality: '720p',
    chapters: [
      VideoChapter(title: 'Saved intro', start: Duration.zero),
      VideoChapter(title: 'Saved setup', start: Duration(seconds: 30)),
      VideoChapter(title: 'Saved results', start: Duration(seconds: 60)),
    ],
  );

  Future<void> mountSavedQueue(WidgetTester tester) async {
    await tester.runAsync(() => settings.setShuffle(true));
    await tester.runAsync(player.close);
    player = _ControlsTestPlayer(
        PlayerState.init(null).copyWith(
          isMini: false,
          isHidden: false,
          offlineCurrentlyPlaying: offlineChapters,
          offlineVideos: [
            for (final id in ['past', 'saved-chapters', 'next', 'last'])
              offlineChapters.copyWith(videoId: id),
          ],
          playedVideos: const ['past'],
          playQueue: ListQueue.of(['last', 'next']),
        ),
        settings);
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    await tester.pumpAndSettle();
  }

  testWidgets('mini transport pauses without rewinding in the last percent',
      (tester) async {
    await createPlayingVideo(tester, lengthSeconds: 100);
    player.showMiniPlayer();
    const nearEnd = Duration(milliseconds: 99500);
    player.reportPosition(nearEnd);
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    await tester.tap(find.byIcon(Icons.pause));
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(player.state.position, nearEnd);
  });

  testWidgets('mini transport ignores progress ticks while playing',
      (tester) async {
    await createPlayingVideo(tester);
    player.showMiniPlayer();
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    final button = find.widgetWithIcon(IconButton, Icons.pause);
    final first = tester.widget<IconButton>(button);
    for (var second = 1; second < 10; second++) {
      player.reportPosition(Duration(seconds: second));
      await tester.pump();
      expect(tester.widget<IconButton>(button), same(first));
    }
  });

  Future<void> finishPlayback(WidgetTester tester) async {
    // EOF also writes Watch history using a real asynchronous transaction.
    await tester.runAsync(() async {
      player.setEvent(const MediaEvent(state: MediaState.completed));
      await PlaybackSessionPersistence.pendingWrites;
    });
  }

  testWidgets('floating video replays after a late range update at completion',
      (tester) async {
    await createFloatingVideo(tester, floatingVideo);
    await tester.pumpWidget(floatingControls(wide: false));
    player.pause();
    player.reportPosition(const Duration(milliseconds: 34900));
    await finishPlayback(tester);
    player.setEvent(const MediaEvent<Duration>(
        state: MediaState.playing,
        type: MediaEventType.bufferChanged,
        value: Duration(seconds: 35)));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.replay_rounded));
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.position, Duration.zero);
  });

  testWidgets('floating video honors repeat at the end of a video',
      (tester) async {
    await createFloatingVideo(tester, floatingVideo);
    player.reportPosition(const Duration(seconds: 35));
    await tester.pumpWidget(floatingControls(wide: false));
    expect(find.byIcon(Icons.replay_rounded), findsOneWidget);
    await tester.runAsync(() => settings.setRepeatMode(PlayerRepeat.repeatOne));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.position, const Duration(seconds: 35));
  });

  for (final mini in [true, false]) {
    testWidgets(
        '${mini ? "mini" : "Watch"} transport resumes a long video until completion',
        (tester) async {
      final video =
          await createPlayingVideo(tester, lengthSeconds: 3600, playing: false);
      if (mini) player.showMiniPlayer();
      await tester.pumpWidget(hostControls(mini
          ? const MiniPlayerControls()
          : SizedBox(
              width: 390,
              height: 220,
              child: PlayerControls(mediaPlayerCubit: video))));
      const nearEnd = Duration(minutes: 59, seconds: 30);
      player.reportPosition(nearEnd);
      await tester.pump(Duration.zero);
      await tester.tap(find.byIcon(Icons.play_arrow));
      expect(player.state.mediaCommand?.type, MediaCommandType.play);
      expect(player.state.position, nearEnd);
      player.pause();
      player.reportPosition(const Duration(milliseconds: 3599900));
      await finishPlayback(tester);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.refresh));
      expect(player.state.mediaCommand?.type, MediaCommandType.play);
      expect(player.state.position, Duration.zero);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('mini transport resumes a seek away from the completed position',
      (tester) async {
    await createPlayingVideo(tester, lengthSeconds: 3600, playing: false);
    player.showMiniPlayer();
    player.pause();
    player.reportPosition(const Duration(hours: 1));
    await finishPlayback(tester);
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    const target = Duration(minutes: 59, seconds: 30);
    player.seek(target);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.play_arrow));
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.position, target);
  });

  testWidgets('mini transport honors repeat at the end of a video',
      (tester) async {
    await createPlayingVideo(tester, playing: false);
    player.showMiniPlayer();
    player.reportPosition(const Duration(seconds: 60));
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    await tester.runAsync(() => settings.setRepeatMode(PlayerRepeat.repeatOne));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.play_arrow));
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.position, const Duration(seconds: 60));
  });

  testWidgets('mini transport resumes unknown duration without seeking',
      (tester) async {
    await createPlayingVideo(tester, lengthSeconds: 0, playing: false);
    player.showMiniPlayer();
    player.reportPosition(const Duration(seconds: 8));
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    await tester.tap(find.byIcon(Icons.play_arrow));
    expect(player.state.mediaCommand?.type, MediaCommandType.play);
    expect(player.state.position, const Duration(seconds: 8));
  });

  testWidgets('saved video shuffle restores original order after turning off',
      (tester) async {
    await mountSavedQueue(tester);
    final shuffle = find.byIcon(Icons.shuffle);
    await tester.tap(shuffle);
    await tester.pumpAndSettle();
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.queueModes, [false]);
    expect(player.state.playQueue.toList(), ['next', 'last']);
    expect(player.state.currentQueueId, 'saved-chapters');
    expect(player.state.playedVideos, ['past']);
    await tester.tap(shuffle);
    await tester.tap(shuffle);
    await tester.pumpAndSettle();
    expect(settings.state.playerShuffleMode, isFalse);
    expect(player.queueModes, [false, true, false]);
    expect(player.state.playQueue.toList(), ['next', 'last']);
  });

  testWidgets('a stale saved shuffle button cannot reorder the replacement',
      (tester) async {
    await mountSavedQueue(tester);
    final press = tester
        .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.shuffle))
        .onPressed!;
    // The replacement owns a real database checkpoint. Let it commit before
    // the fake widget clock is disposed.
    await tester.runAsync(() async {
      player.replaceOffline(offlineChapters.copyWith(videoId: 'next'));
      press();
      await PlaybackSessionPersistence.pendingWrites;
    });
    await tester.pumpAndSettle();
    expect(settings.state.playerShuffleMode, isTrue);
    expect(player.queueModes, isEmpty);
    expect(player.state.playQueue.toList(), ['last', 'next']);
  });

  testWidgets('an open saved chapter picker avoids full scans on progress',
      (tester) async {
    final chapters = _ChapterReads(List.generate(
        512,
        (i) =>
            VideoChapter(title: 'Part $i', start: Duration(seconds: i * 10))));
    await createPlayingVideo(tester,
        download:
            offlineChapters.copyWith(chapters: chapters, lengthSeconds: 5120),
        playing: false);
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('watch-open-chapters')));
    await tester.pumpAndSettle();
    const current = ValueKey('watch-current-chapter');
    expect(tester.widget<Text>(find.byKey(current)).data, 'Part 0');
    chapters.reads = 0;
    player.reportPosition(const Duration(seconds: 2));
    await tester.pump();
    expect(chapters.reads, lessThan(chapters.length));
    player.reportPosition(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(current)).data, 'Part 1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('saved chapter touch actions seek and reject a stale list',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester,
        download: offlineChapters, playing: false);
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 540,
      height: 320,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Next chapter'));
    expect(player.state.position, const Duration(seconds: 30));

    player.setFullScreen(FullScreenState.notFullScreen);
    await tester.pumpWidget(hostControls(const MiniPlayerControls()));
    await tester.pumpAndSettle();
    final opener = find.byKey(const ValueKey('watch-open-chapters'));
    await tester.tap(opener);
    await tester.pumpAndSettle();
    final results = find.widgetWithText(ListTile, 'Saved results');
    expect(find.descendant(of: results, matching: find.text('01:00')),
        findsOneWidget);
    await tester.tap(results);
    await tester.pump();
    expect(player.state.position, const Duration(seconds: 60));
    expect(player.state.isPlaying, isFalse);

    player.replaceOffline(offlineChapters.copyWith(chapters: null));
    await tester.pump();
    expect(tester.widget<ListTile>(results).enabled, isFalse);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(opener, findsNothing);
    player.replaceOffline(offlineChapters.copyWith(audioOnly: true));
    await tester.pump();
    expect(opener, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV remote selects a saved chapter and returns to transport',
      (tester) async {
    app_main.isTv = true;
    addTearDown(() => app_main.isTv = false);
    await createPlayingVideo(tester, download: offlineChapters, playing: false);
    await tester.pumpWidget(hostControls(const SizedBox.expand(
      child: TvPlayerControls(),
    )));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final opener = find.text('Chapters');
    expect(opener, findsOneWidget);
    Focus.of(tester.element(opener)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    Finder chapterLabel(String title) => find.descendant(
        of: find.byKey(const ValueKey('watch-chapter-list')),
        matching: find.text(title));
    expect(
        Focus.of(tester.element(chapterLabel('Saved intro'))).hasPrimaryFocus,
        isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
        Focus.of(tester.element(chapterLabel('Saved setup'))).hasPrimaryFocus,
        isTrue);
    await tester.pump(controlFadeOut);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(player.state.position, const Duration(seconds: 30));
    expect(find.text('Saved setup'), findsNothing);
    expect(Focus.of(tester.element(opener)).hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(controlFadeOut);
  });

  for (final (layout, viewport, videoAspect) in [
    ('portrait', const Size(390, 844), 21 / 9),
    ('ultrawide', const Size(1000, 400), 9 / 16),
  ]) {
    testWidgets('fullscreen controls fill the $layout viewport with insets',
        (tester) async {
      const padding = FakeViewPadding(left: 24, top: 36, right: 32, bottom: 18);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      tester.view.padding = padding;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);

      final videoPlayer =
          await createPlayingVideo(tester, aspectRatio: videoAspect);
      player.setFullScreen(FullScreenState.fullScreen);
      await tester.pumpWidget(hostControls(Stack(
        alignment: Alignment.center,
        children: [
          AspectRatio(
            aspectRatio: videoAspect,
            child: const ColoredBox(
              key: ValueKey('test-video-picture'),
              color: Colors.black,
            ),
          ),
          PlayerControls(mediaPlayerCubit: videoPlayer),
        ],
      )));
      await tester.pumpAndSettle();

      final bounds = tester.getRect(find.byType(PlayerControls));
      expect(bounds, Offset.zero & viewport);

      final options = tester.getRect(find.byIcon(Icons.more_vert));
      expect(options.top, greaterThanOrEqualTo(padding.top));
      expect(options.right, closeTo(viewport.width - padding.right, 12));

      final slider = tester.getRect(find.byType(Slider));
      expect(slider.left, closeTo(padding.left, 1));
      expect(slider.bottom, closeTo(viewport.height - padding.bottom, 1));

      final sidePoint = Offset(viewport.width * .15, viewport.height * .25);
      final picture =
          tester.getRect(find.byKey(const ValueKey('test-video-picture')));
      expect(picture.contains(sidePoint), isFalse);
      final hold = await tester.startGesture(sidePoint);
      await tester.pump(kLongPressTimeout);
      expect(videoPlayer.rewindChanges, [2]);
      await hold.up();
      await tester.pump();
      expect(videoPlayer.rewindReleases, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('fullscreen touch lock shields playback and has a focused Unlock',
      (tester) async {
    final video = await createPlayingVideo(tester, lengthSeconds: 180);
    const position = Duration(seconds: 60);
    player.seek(position);
    player.setFullScreen(FullScreenState.fullScreen);
    var underlyingTaps = 0;
    await tester.pumpWidget(hostControls(Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => underlyingTaps++,
        ),
        PlayerControls(mediaPlayerCubit: video),
      ],
    )));
    await tester.pump();

    final lock = find.byTooltip('Lock touch controls');
    final unlock = find.bySemanticsLabel('Unlock touch controls');
    final bounds = tester.getRect(find.byType(PlayerControls));
    final edge = Offset(bounds.width * .85, bounds.height * .35);
    final seekStart = Offset(bounds.width * .3, bounds.height * .35);
    final timeline = tester.getCenter(find.byType(Slider));
    final baseline = player.state.mediaCommand;
    await tester.tap(lock);
    await tester.pumpAndSettle();

    expect(lock, findsNothing);
    expect(find.byType(Slider), findsNothing);
    expect(find.byType(FlowVideoGestures), findsNothing);
    expect(find.byType(FullscreenVideoZoomGestures), findsNothing);
    expect(
      tester.getSemantics(unlock),
      containsSemantics(isButton: true, isFocused: true, isLiveRegion: true),
    );

    await tester.tapAt(bounds.center);
    await tester.tapAt(edge);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(edge);
    await tester.tapAt(timeline);
    final swipe = await tester.startGesture(seekStart);
    await swipe.moveBy(const Offset(30, 0));
    await swipe.moveBy(const Offset(140, 0));
    await tester.pump();
    expect(find.byType(SeekPreview), findsNothing);
    await swipe.up();
    await tester.dragFrom(bounds.center, const Offset(0, 115));
    await tester.longPressAt(edge);
    await tester.pump(const Duration(seconds: 4));

    expect(player.state.position, position);
    expect(player.state.fullScreenState, FullScreenState.fullScreen);
    expect(player.state.isPlaying, isTrue);
    expect(player.state.mediaCommand, baseline);
    expect(video.speedChanges, isEmpty);
    expect(video.rewindChanges, isEmpty);
    expect(underlyingTaps, 0);
    expect(unlock, findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(unlock, findsNothing);
    expect(lock, findsOneWidget);

    final forward = Duration(seconds: player.state.forwardStep);
    await tester.tapAt(edge);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(edge);
    await tester.pump();
    expect(player.state.position, position + forward);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('touch lock clears when leaving fullscreen and re-entering',
      (tester) async {
    final video = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(
      PlayerControls(mediaPlayerCubit: video),
    ));
    final lock = find.byTooltip('Lock touch controls');
    final unlock = find.text('Unlock touch controls');
    expect(lock, findsNothing);

    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpAndSettle();
    await tester.tap(lock);
    await tester.pumpAndSettle();
    expect(unlock, findsOneWidget);

    player.setFullScreen(FullScreenState.notFullScreen);
    await tester.pumpAndSettle();
    expect(unlock, findsNothing);
    expect(lock, findsNothing);

    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpAndSettle();
    await tester.tap(lock);
    await tester.pumpAndSettle();
    expect(unlock, findsOneWidget);

    // An exit and re-entry can arrive before the controls build again.
    player.setFullScreen(FullScreenState.notFullScreen);
    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpAndSettle();
    expect(unlock, findsNothing);
    expect(lock, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('video options apply a new display mode during playback',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('player-video-display-open')));
    await tester.pumpAndSettle();

    expect(
        tester.widget<ListTile>(find.widgetWithText(ListTile, 'Fit')).selected,
        isTrue);
    await tester.tap(find.byKey(const ValueKey('video-display-mode-stretch')));
    await tester.pumpAndSettle();

    expect(settings.state.videoDisplayMode, VideoDisplayMode.stretch);
    expect(player.state.isPlaying, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Watch cycles display modes inline and in narrow fullscreen',
      (tester) async {
    tester.view.physicalSize = const Size(300, 540);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 24, right: 32);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    final semantics = tester.ensureSemantics();
    final videoPlayer = await createPlayingVideo(tester);
    player.seek(const Duration(seconds: 17));
    await tester.pumpWidget(hostControls(SizedBox(
      width: 300,
      height: 210,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();

    final cycle = find.byKey(const ValueKey('player-video-display-cycle'));
    Finder modeLabel(String label) =>
        find.descendant(of: cycle, matching: find.text(label));
    expect(modeLabel('Fit'), findsOneWidget);
    for (final (mode, label) in [
      (VideoDisplayMode.crop, 'Crop'),
      (VideoDisplayMode.stretch, 'Stretch'),
      (VideoDisplayMode.ratio4x3, '4:3'),
      (VideoDisplayMode.ratio3x2, '3:2'),
      (VideoDisplayMode.ratio16x9, '16:9'),
      (VideoDisplayMode.ratio21x9, '21:9'),
      (VideoDisplayMode.fit, 'Fit'),
    ]) {
      await tester.tap(cycle);
      expect(settings.state.videoDisplayMode, mode);
      await tester.pump();
      expect(modeLabel(label), findsOneWidget);
    }

    player.setFullScreen(FullScreenState.fullScreen);
    await tester.pumpAndSettle();
    await tester.tap(cycle);
    await tester.tap(cycle);
    expect(settings.state.videoDisplayMode, VideoDisplayMode.stretch);
    await tester.pumpAndSettle();
    expect(modeLabel('Stretch'), findsOneWidget);
    final buttonSemantics = tester.getSemantics(cycle).getSemanticsData();
    expect(buttonSemantics.label, 'Cycle video display mode');
    expect(buttonSemantics.value, 'Stretch');
    expect(buttonSemantics.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
    expect(player.state.position, const Duration(seconds: 17));
    expect(player.state.isPlaying, isTrue);
    expect(player.reloads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV D-pad reaches and cycles video display during playback',
      (tester) async {
    tester.view.physicalSize = const Size(720, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await createPlayingVideo(tester);
    await tester.pumpWidget(hostControls(const Shortcuts(
      shortcuts: {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      child: SizedBox.expand(child: TvPlayerControls()),
    )));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final cycle = find.byKey(const ValueKey('player-video-display-cycle'));
    Finder modeLabel(String label) =>
        find.descendant(of: cycle, matching: find.text(label));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(modeLabel('Fit'))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(settings.state.videoDisplayMode, VideoDisplayMode.stretch);
    await tester.pumpAndSettle();
    expect(
        Focus.of(tester.element(modeLabel('Stretch'))).hasPrimaryFocus, isTrue);
    expect(player.state.isPlaying, isTrue);
    expect(player.reloads, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(controlFadeOut);
  });

  const defaultInstance = Server(url: 'https://default.example');
  const otherInstance = Server(url: 'https://other.example', name: 'Other');

  Future<void> mountWatchDetails(WidgetTester tester, Video video) async {
    await tester.runAsync(() async {
      await settings.setDistractionFreeMode(true);
      await settings.setUseReturnYoutubeDislike(false);
    });
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      child: SingleChildScrollView(
        child: FlowWatchBody(video: video, inPlayer: true, showRelated: false),
      ),
    )));
    await tester.pumpAndSettle();
  }

  testWidgets('Watch quick control identifies the mounted backup safely',
      (tester) async {
    const mounted = Server(
        url: 'https://test-user:test-password@other.example/private?token=test',
        name: 'Other');
    final video = Video(
        videoId: 'ABCDEFGHIJK',
        title: 'Public recording',
        isListed: true,
        lengthSeconds: 60,
        playbackConnection:
            BackendPlayback.instanceFallback(defaultInstance, mounted));
    await createPlayingVideo(tester, playing: false, source: video);
    player.instanceChoices = [defaultInstance, mounted];
    await mountWatchDetails(tester, video);

    final quick = find.byKey(const ValueKey('watch-instance-quick'));
    final label =
        find.descendant(of: quick, matching: find.text('Instance: Other'));
    expect(label.hitTestable(), findsOneWidget);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      final button =
          find.descendant(of: quick, matching: find.bySubtype<TextButton>());
      expect(
          tester
              .getSemantics(button)
              .getSemanticsData()
              .hasAction(SemanticsAction.tap),
          isTrue);
    } finally {
      semantics.dispose();
    }
    await tester.tap(quick);
    await tester.pumpAndSettle();

    final current =
        find.widgetWithText(ListTile, 'Other · https://other.example');
    expect(tester.widget<ListTile>(current).selected, isTrue);
    expect(find.textContaining('test-password'), findsNothing);
    expect(find.textContaining('/private'), findsNothing);
    expect(find.textContaining('token=test'), findsNothing);
    await tester.tap(find.widgetWithText(ListTile, 'https://default.example'));
    await tester.pumpAndSettle();
    expect(player.chosenInstances,
        [(defaultInstance, player.playbackInstanceChoiceGeneration)]);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('account-bound Watch quick control explains its restriction',
      (tester) async {
    final video = WatchVideoSelection.bind(
        const Video(videoId: 'ABCDEFGHIJK', isListed: true, lengthSeconds: 60),
        otherInstance);
    await createPlayingVideo(tester, playing: false, source: video);
    await mountWatchDetails(tester, video);

    final quick = find.byKey(const ValueKey('watch-instance-quick'));
    const reason = 'This item is limited to its original instance or account.';
    expect(find.descendant(of: quick, matching: find.byTooltip(reason)),
        findsOneWidget);
    await tester.tap(quick);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text(reason)),
        findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.byType(ListTile)),
        findsNothing);
    expect(player.chosenInstances, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Watch settings explain instance switching for an offline file',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester,
        download: offlineChapters, playing: false);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(PlayerControls));
    await tester
        .tap(find.byTooltip(MaterialLocalizations.of(context).showMenuTooltip));
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('player-instance-open'));
    const reason = 'Playing from a file on this device.';
    expect(
        find.descendant(of: tile, matching: find.text(reason)), findsOneWidget);
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text(reason)),
        findsOneWidget);
    expect(player.chosenInstances, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone player menu offers reload and a temporary instance',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.instanceChoices = [defaultInstance, otherInstance];
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(PlayerControls));
    final locals = AppLocalizations.of(context)!;
    final menu =
        find.byTooltip(MaterialLocalizations.of(context).showMenuTooltip);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(locals.reloadPlayback));
    await tester.pumpAndSettle();
    expect(player.reloads, 1);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text(locals.switchPlaybackInstance));
    await tester.pumpAndSettle();
    expect(find.text(locals.playbackChooseInstanceHelp), findsOneWidget);
    await tester.tap(find.text('Other · https://other.example'));
    await tester.pumpAndSettle();
    expect(player.chosenInstances,
        [(otherInstance, player.playbackInstanceChoiceGeneration)]);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV remote chooses a saved instance and rejects a stale dialog',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.instanceChoices = [defaultInstance, otherInstance];
    await tester.pumpWidget(hostControls(BlocProvider<VideoPlayerCubit>.value(
      value: videoPlayer,
      child: const TvPlayerSettings(),
    )));
    await tester.pumpAndSettle();
    final locals =
        AppLocalizations.of(tester.element(find.byType(TvPlayerSettings)))!;

    Future<void> openPicker() async {
      Focus.of(tester.element(find.text(locals.switchPlaybackInstance)))
          .requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
    }

    await openPicker();
    final other = find.text('Other · https://other.example');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(other)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(player.chosenInstances,
        [(otherInstance, player.playbackInstanceChoiceGeneration)]);

    await openPicker();
    player.choiceRevision++;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(player.chosenInstances, hasLength(1));
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV Up reaches the Watch instance control with long metadata',
      (tester) async {
    final formerTv = app_main.isTv;
    app_main.isTv = true;
    addTearDown(() => app_main.isTv = formerTv);
    tester.view.physicalSize = const Size(720, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final title = 'Concert live in the city ' * 4;
    final channel = 'World Music Performances ' * 2;
    await createPlayingVideo(tester,
        playing: false,
        source: Video(
            videoId: 'ABCDEFGHIJK',
            title: title,
            author: channel,
            isListed: true,
            lengthSeconds: 60,
            playbackConnection: BackendPlayback(otherInstance)));
    player.instanceChoices = [defaultInstance, otherInstance];
    await tester.pumpWidget(hostControls(const SizedBox.expand(
      child: TvPlayerControls(),
    )));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final displayMode = find.descendant(
        of: find.byKey(const ValueKey('player-video-display-cycle')),
        matching: find.text('Fit'));
    final transportFocus = Focus.of(tester.element(displayMode));
    expect(tester.getRect(find.text(channel)).right, lessThanOrEqualTo(720));
    expect(tester.getRect(find.text(channel)).bottom,
        lessThan(tester.getRect(displayMode).top));
    transportFocus.requestFocus();
    await tester.pump();
    expect(transportFocus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    final label = find.descendant(
        of: find.byKey(const ValueKey('tv-watch-instance-quick')),
        matching: find.text('Instance: Other'));
    expect(Focus.of(tester.element(label)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    final current =
        find.widgetWithText(ListTile, 'Other · https://other.example');
    expect(tester.widget<ListTile>(current).selected, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(player.chosenInstances,
        [(defaultInstance, player.playbackInstanceChoiceGeneration)]);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(controlFadeOut);
  });

  testWidgets('TV playback recovery actions wrap with large text',
      (tester) async {
    final videoPlayer = await createPlayingVideo(tester);
    player.instanceChoices = [defaultInstance, otherInstance];
    await tester.pumpWidget(hostControls(Builder(builder: (context) {
      return MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
        child: SizedBox(
          width: 330,
          child: BlocProvider<VideoPlayerCubit>.value(
            value: videoPlayer,
            child: const TvPlayerSettings(),
          ),
        ),
      );
    })));
    await tester.pumpAndSettle();

    final reload = find.byKey(const ValueKey('player-reload'));
    final choose = find.byKey(const ValueKey('player-instance-open'));
    expect(tester.takeException(), isNull);
    expect(
        tester.getCenter(choose).dy, greaterThan(tester.getCenter(reload).dy));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<AppLocalizations> openPhoneQuality(
      WidgetTester tester, _SpeedBoostVideo videoPlayer) async {
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();
    final locals =
        AppLocalizations.of(tester.element(find.byType(PlayerControls)))!;
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(locals.quality));
    await tester.tap(find.text(locals.quality));
    await tester.pump();
    return locals;
  }

  Future<void> pressAndroidBack(WidgetTester tester) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.navigation.name,
      SystemChannels.navigation.codec
          .encodeMethodCall(const MethodCall('popRoute')),
      null,
    );
    await tester.pumpAndSettle();
    // Minimizing mounts controls whose Animate initialization starts on a
    // zero-delay future after the last frame. Let that start before settling
    // again and disposing the tree; keep the real Back/state assertions below.
    await tester.pump();
    await tester.pumpAndSettle();
  }

  for (final subtitles in [false, true]) {
    final kind = subtitles ? 'subtitle' : 'audio';
    for (final transition in ['replacement', 'track order', 'none']) {
      testWidgets('phone $kind picker handles $transition while open',
          (tester) async {
        final videoPlayer = (await createPlayingVideo(tester))
          ..audioTracks = ['English audio', 'Spanish audio']
          ..subtitleTracks = ['English captions', 'Spanish captions'];
        await tester.pumpWidget(hostControls(SizedBox(
          width: 390,
          height: 220,
          child: PlayerControls(mediaPlayerCubit: videoPlayer),
        )));
        await tester.pumpAndSettle();
        final locals =
            AppLocalizations.of(tester.element(find.byType(PlayerControls)))!;
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();
        final option =
            find.text(subtitles ? locals.subtitles : locals.audioLanguage);
        await tester.ensureVisible(option);
        await tester.tap(option);
        await tester.pumpAndSettle();
        final selectedLabel = subtitles ? 'Spanish captions' : 'Spanish audio';
        expect(find.text(selectedLabel), findsOneWidget);

        if (transition == 'replacement') {
          player.replaceOccurrence();
        } else if (transition == 'track order') {
          videoPlayer.audioTracks = ['Spanish audio', 'English audio'];
          videoPlayer.subtitleTracks = ['Spanish captions', 'English captions'];
        }
        await tester.pump();
        await tester.tap(find.text(selectedLabel));
        await tester.pumpAndSettle();

        expect(
            subtitles
                ? videoPlayer.selectedSubtitleTracks
                : videoPlayer.selectedAudioTracks,
            transition == 'none' ? [1] : isEmpty);
        expect(find.byType(BottomSheet), findsNothing);
        expect(player.state.isPlaying, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('phone $kind options retire when the occurrence changes',
        (tester) async {
      final videoPlayer = (await createPlayingVideo(tester))
        ..audioTracks = ['English audio', 'Spanish audio']
        ..subtitleTracks = ['English captions', 'Spanish captions'];
      await tester.pumpWidget(hostControls(SizedBox(
        width: 390,
        height: 220,
        child: PlayerControls(mediaPlayerCubit: videoPlayer),
      )));
      await tester.pumpAndSettle();
      final locals =
          AppLocalizations.of(tester.element(find.byType(PlayerControls)))!;
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      player.replaceOccurrence();
      await tester.pump();
      final option =
          find.text(subtitles ? locals.subtitles : locals.audioLanguage);
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(videoPlayer.selectedAudioTracks, isEmpty);
      expect(videoPlayer.selectedSubtitleTracks, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  final watchAudioTrackMenu =
      find.byKey(const ValueKey('player-audio-track-open'));

  testWidgets('phone caption menu attaches and removes a file without tracks',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..canManageLocalSubtitles = true
      ..subtitlePicker = Completer<WatchLocalSubtitleResult>();
    await tester.pumpWidget(hostControls(SizedBox(
      width: 390,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: videoPlayer),
    )));
    await tester.pumpAndSettle();
    final locals =
        AppLocalizations.of(tester.element(find.byType(PlayerControls)))!;
    final captions = find.byKey(const ValueKey('player-subtitles-open'));
    final pick = find.byKey(const ValueKey('player-local-subtitle-pick'));
    final remove = find.byKey(const ValueKey('player-local-subtitle-remove'));

    Future<void> openCaptions() async {
      final options = find.byIcon(Icons.more_vert);
      if (options.evaluate().isEmpty) {
        tester
            .element(find.byType(LayoutBuilder).last)
            .read<PlayerControlsCubit>()
            .showControls();
        await tester.pumpAndSettle();
      }
      await tester.tap(options);
      await tester.pumpAndSettle();
      await tester.ensureVisible(captions);
      await tester.tap(captions);
      await tester.pumpAndSettle();
    }

    await openCaptions();
    expect(find.text(locals.localSubtitleAttach), findsOneWidget);
    await tester.tap(pick);
    await tester.pump();
    expect(tester.widget<ListTile>(pick).enabled, isFalse);
    videoPlayer.subtitlePicker!.complete(WatchLocalSubtitleResult.invalidFile);
    await tester.pumpAndSettle();
    expect(find.text(locals.localSubtitleInvalidFile), findsOneWidget);

    videoPlayer.subtitlePicker = null;
    await tester.tap(pick);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await openCaptions();
    expect(find.text(locals.localSubtitleRelink), findsOneWidget);
    expect(find.text('festival.srt'), findsOneWidget);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await openCaptions();
    expect(find.text(locals.localSubtitleAttach), findsOneWidget);
    expect(remove, findsNothing);
    player.replaceOccurrence();
    await tester.pump();
    await tester.tap(pick);
    await tester.pumpAndSettle();
    expect(videoPlayer.subtitlePickerCalls, 2);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'TV audio language chooser focuses the selected option and switches a variant',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..audioTracks = [
        'French · Original · Stable Volume',
        'French · Original',
        'English · Dubbed',
      ];
    await tester.pumpWidget(hostControls(BlocProvider<VideoPlayerCubit>.value(
      value: videoPlayer,
      child: const TvPlayerSettings(),
    )));
    await tester.pumpAndSettle();

    final language = find.text('Audio language');
    Focus.of(tester.element(language)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final defaultRow = find.text('Video default');
    expect(Focus.of(tester.element(defaultRow)).hasPrimaryFocus, isTrue);
    final variant = find.text('French · Original');
    Focus.of(tester.element(variant)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(videoPlayer.selectedAudioTracks, [1]);
    expect(find.byKey(const ValueKey('audio-language-picker')), findsNothing);
    expect(Focus.of(tester.element(language)).hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('TV chooser disables unavailable Original and focuses reset',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..canResetUnlistedWatchAudioPreference = true;
    player.savedWatchAudioTrackId = watchOriginalAudioPreference;
    await tester.pumpWidget(hostControls(BlocProvider<VideoPlayerCubit>.value(
      value: videoPlayer,
      child: const TvPlayerSettings(),
    )));
    await tester.pumpAndSettle();
    final language = find.text('Audio language');
    Focus.of(tester.element(language)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    final original = tester.widget<ListTile>(
        find.byKey(const ValueKey('audio-language-original')));
    expect(original.selected, isTrue);
    expect(original.enabled, isFalse);
    expect(original.onTap, isNull);
    final defaultRow = find.text('Video default');
    expect(Focus.of(tester.element(defaultRow)).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(videoPlayer.audioChoices, [(null, false)]);
    expect(find.byKey(const ValueKey('audio-language-picker')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('TV remote activates local subtitle actions in the caption tab',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..canManageLocalSubtitles = true;
    await tester.pumpWidget(hostControls(BlocProvider<VideoPlayerCubit>.value(
      value: videoPlayer,
      child: const TvPlayerSettings(),
    )));
    await tester.pumpAndSettle();
    final locals =
        AppLocalizations.of(tester.element(find.byType(TvPlayerSettings)))!;
    Focus.of(tester.element(find.text(locals.subtitles))).requestFocus();
    await tester.pumpAndSettle();

    Future<void> activate(String label) async {
      Focus.of(tester.element(find.text(label))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
    }

    await activate(locals.localSubtitleAttach);
    expect(find.text(locals.localSubtitleRelink), findsOneWidget);
    expect(find.text('festival.srt'), findsOneWidget);
    await activate(locals.localSubtitleRemove);
    expect(find.text(locals.localSubtitleAttach), findsOneWidget);
    expect(find.text('festival.srt'), findsNothing);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<void> openAudioOptions(
      WidgetTester tester, _WatchTrackAudio audio) async {
    await tester.pumpWidget(hostControls(SizedBox(
      width: 320,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: audio),
    )));
    await tester.pumpAndSettle();
    if (audio.state.video?.musicMetadata == null) {
      final tooltip =
          MaterialLocalizations.of(tester.element(find.byType(PlayerControls)))
              .showMenuTooltip;
      expect(find.byTooltip(tooltip), findsOneWidget);
    }
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
  }

  Future<void> openWatchTrackPicker(WidgetTester tester) async {
    await tester.ensureVisible(watchAudioTrackMenu);
    await tester.tap(watchAudioTrackMenu);
    await tester.pumpAndSettle();
  }

  testWidgets('ordinary audio options announce and switch the exact track',
      (tester) async {
    final audio = await createPlayingAudio(tester);
    await openAudioOptions(tester, audio);
    await openWatchTrackPicker(tester);

    final english = find.byKey(const ValueKey('audio-language-0'));
    final spanish = find.text('Spanish');
    expect(
        tester
            .getSemantics(find.text('Video default'))
            .flagsCollection
            .isSelected,
        true);
    expect(
        tester.getSemantics(english).flagsCollection.isSelected, isNot(true));
    expect(
        tester.getSemantics(spanish).flagsCollection.isSelected, isNot(true));
    await tester.tap(spanish);
    await tester.pumpAndSettle();

    expect(audio.selections, ['es.dub']);
    expect(audio.selectedWatchAudioTrackId, 'es.dub');
    expect(player.state.isPlaying, isTrue);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ordinary Listen exposes a direct language shortcut',
      (tester) async {
    final audio = await createPlayingAudio(tester);
    await tester.pumpWidget(hostControls(SizedBox(
      width: 320,
      height: 220,
      child: PlayerControls(mediaPlayerCubit: audio),
    )));
    await tester.pumpAndSettle();

    final shortcut = find.byKey(const ValueKey('audio-language-shortcut'));
    expect(shortcut, findsOneWidget);
    await tester.tap(shortcut);
    await tester.pumpAndSettle();

    expect(find.text('Playing now · English (original)'), findsOneWidget);
    expect(find.text('Video default'), findsOneWidget);
    await tester.tap(find.text('Spanish'));
    await tester.pumpAndSettle();
    expect(audio.selections, ['es.dub']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Listen discovers alternate tracks and retries a failed check',
      (tester) async {
    final audio = (await createPlayingAudio(tester))
      ..watchAudioTracks = const [(id: 'en.original', label: 'English')]
      ..canCheckOtherAudioTracks = true
      ..discoverySucceeds = false;
    await openAudioOptions(tester, audio);
    await openWatchTrackPicker(tester);
    expect(find.text('Only one audio track is available.'), findsNothing);

    final check = find.text('Check other audio tracks');
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(audio.discoveryCalls, 1);
    expect(find.text('Could not check other audio tracks'), findsOneWidget);

    audio.discoverySucceeds = true;
    final retry = find.text('Retry');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(audio.discoveryCalls, 2);
    expect(find.text('Spanish'), findsOneWidget);
    await tester.ensureVisible(find.text('Spanish'));
    await tester.tap(find.text('Spanish'));
    await tester.pumpAndSettle();
    expect(audio.selections, ['es.dub']);
    expect(audio.selectedWatchAudioTrackId, 'es.dub');
    expect(find.byKey(const ValueKey('audio-language-picker')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('ordinary audio can reset a saved choice with one labeled track',
      (tester) async {
    final audio = (await createPlayingAudio(tester))
      ..watchAudioTracks = const [(id: 'es.dub', label: 'Spanish')]
      ..selectedWatchAudioTrackId = 'es.dub';
    player.savedWatchAudioTrackId = 'es';
    await openAudioOptions(tester, audio);
    await openWatchTrackPicker(tester);

    expect(
        tester
            .getSemantics(find.byKey(const ValueKey('audio-language-0')))
            .flagsCollection
            .isSelected,
        true);
    final useDefault = find.text('Video default');
    await tester.tap(useDefault);
    await tester.pumpAndSettle();
    expect(audio.selections, [null]);
    expect(player.savedWatchAudioTrackId, isNull);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ordinary audio offers a single dub for an unlabeled original',
      (tester) async {
    final audio = (await createPlayingAudio(tester))
      ..watchAudioTracks = const [(id: 'es.dub', label: 'Spanish')]
      ..selectedWatchAudioTrackId = null;
    await openAudioOptions(tester, audio);
    await openWatchTrackPicker(tester);

    await tester.tap(find.text('Spanish'));
    await tester.pumpAndSettle();
    expect(audio.selections, ['es.dub']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final music in [false, true]) {
    testWidgets(
        music
            ? 'Music controls omit the ordinary audio track chooser'
            : 'ordinary audio with a single track explains the available options',
        (tester) async {
      final audio = await createPlayingAudio(tester,
          music: music
              ? const MusicMetadata(title: 'Music', artist: 'Artist')
              : null);
      if (!music) audio.watchAudioTracks = [audio.watchAudioTracks.first];
      await openAudioOptions(tester, audio);
      expect(watchAudioTrackMenu, music ? findsNothing : findsOneWidget);
      if (!music) {
        await openWatchTrackPicker(tester);
        expect(find.text('Only one audio track is available.'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final replaceOccurrence in [false, true]) {
    testWidgets(
        replaceOccurrence
            ? 'ordinary audio chooser ignores a replaced queue occurrence'
            : 'ordinary audio chooser ignores a replaced ID with the same label',
        (tester) async {
      final audio = await createPlayingAudio(tester);
      await openAudioOptions(tester, audio);
      await openWatchTrackPicker(tester);
      if (replaceOccurrence) {
        player.replaceOccurrence();
      } else {
        audio.watchAudioTracks = [
          audio.watchAudioTracks.first,
          (id: 'es.another', label: 'Spanish'),
        ];
      }

      await tester.tap(find.text('Spanish'));
      await tester.pumpAndSettle();
      expect(audio.selections, isEmpty);
      expect(find.byType(BottomSheet), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'ordinary audio announces a rejected switch with no selected track',
      (tester) async {
    final audio = (await createPlayingAudio(tester))
      ..selectedWatchAudioTrackId = null
      ..switchSucceeds = false;
    await openAudioOptions(tester, audio);
    await openWatchTrackPicker(tester);
    final spanish = find.text('Spanish');
    expect(
        tester.getSemantics(spanish).flagsCollection.isSelected, isNot(true));

    await tester.tap(spanish);
    await tester.pumpAndSettle();
    expect(audio.selections, ['es.dub']);
    expect(audio.selectedWatchAudioTrackId, isNull);
    expect(find.text('Could not switch audio tracks.'), findsOneWidget);
    audio.switchSucceeds = true;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(audio.selections, ['es.dub', 'es.dub']);
    expect(audio.selectedWatchAudioTrackId, 'es.dub');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'ordinary audio distinguishes tracks with the same provider label',
      (tester) async {
    final audio = (await createPlayingAudio(tester))
      ..watchAudioTracks = const [
        (id: 'en.original', label: 'English'),
        (id: 'en.alternate', label: 'English'),
      ];
    await openAudioOptions(tester, audio);
    await openWatchTrackPicker(tester);
    expect(
        find.widgetWithText(ListTile, 'English (en.original)'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('audio-language-1')));
    await tester.pumpAndSettle();
    expect(audio.selections, ['en.alternate']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final quality in [false, true]) {
    for (final fullscreen in [false, true]) {
      testWidgets(
          'Android Back dismisses ${quality ? 'quality' : 'options'} before ${fullscreen ? 'leaving fullscreen' : 'minimizing playback'}',
          (tester) async {
        final videoPlayer = (await createPlayingVideo(tester))
          ..qualityTracks = ['720p', '1080p'];
        if (fullscreen) player.setFullScreen(FullScreenState.fullScreen);
        BackButtonInterceptor.add(player.handleBackButton,
            name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
        final interceptorsBefore = BackButtonInterceptor.describe();
        await tester.pumpWidget(hostControls(SizedBox(
          width: 390,
          height: 220,
          child: PlayerControls(mediaPlayerCubit: videoPlayer),
        )));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();
        if (quality) {
          final locals =
              AppLocalizations.of(tester.element(find.byType(PlayerControls)))!;
          await tester.ensureVisible(find.text(locals.quality));
          await tester.tap(find.text(locals.quality));
          await tester.pumpAndSettle();
          expect(find.text('1080p'), findsOneWidget);
        }
        expect(find.byType(BottomSheet), findsOneWidget);
        final initialFullscreen = player.state.fullScreenState;

        await pressAndroidBack(tester);
        expect(find.byType(BottomSheet), findsNothing);
        expect(player.state.isMini, isFalse);
        expect(player.state.isPlaying, isTrue);
        expect(player.state.fullScreenState, initialFullscreen);
        expect(BackButtonInterceptor.describe(), interceptorsBefore);

        await pressAndroidBack(tester);
        expect(player.state.isMini, !fullscreen);
        expect(player.state.fullScreenState, FullScreenState.notFullScreen);
        expect(player.state.isPlaying, isTrue);
        if (fullscreen) {
          await pressAndroidBack(tester);
          expect(player.state.isMini, isTrue);
          expect(player.state.isPlaying, isTrue);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  for (final television in [false, true]) {
    testWidgets(
        '${television ? 'TV' : 'phone'} explains when only one quality is available',
        (tester) async {
      final videoPlayer = (await createPlayingVideo(tester))
        ..qualityTracks = ['360p'];
      if (television) {
        await tester.pumpWidget(hostControls(
          BlocProvider<VideoPlayerCubit>.value(
            value: videoPlayer,
            child: const TvPlayerSettings(),
          ),
        ));
        await tester.pumpAndSettle();
        final quality = find.ancestor(
            of: find.text('360p'), matching: find.byType(TvSettingButton));
        expect(tester.widget<TvSettingButton>(quality).onPressed, isNull);
      } else {
        await openPhoneQuality(tester, videoPlayer);
        await tester.pumpAndSettle();
        final quality = find.widgetWithText(ListTile, '360p');
        expect(tester.widget<ListTile>(quality).onTap, isNull);
      }
      expect(find.text('No alternate video qualities are available.'),
          findsOneWidget);
      expect(player.state.isPlaying, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('phone quality waits for preparation and reads the fresh tracks',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..qualityTracks = ['720p']
      ..qualityPreparation = Completer<bool>();
    final locals = await openPhoneQuality(tester, videoPlayer);
    expect(videoPlayer.qualityPreparationCalls, 1);
    expect(find.text(locals.quality), findsOneWidget);
    expect(find.text('1080p'), findsNothing);
    expect(find.text('720p'), findsNothing);
    expect(player.state.isPlaying, isTrue);

    videoPlayer.qualityTracks = ['720p', '1080p'];
    videoPlayer.qualityPreparation!.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);
    expect(videoPlayer.qualityPreparationCalls, 1);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'dismissed phone options cannot reopen after preparation completes',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..qualityTracks = ['720p']
      ..qualityPreparation = Completer<bool>();
    BackButtonInterceptor.add(player.handleBackButton,
        name: 'miniPlayer', zIndex: 2, ifNotYetIntercepted: true);
    await openPhoneQuality(tester, videoPlayer);
    expect(videoPlayer.qualityPreparationCalls, 1);
    await pressAndroidBack(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(player.state.isMini, isFalse);

    videoPlayer.qualityTracks = ['720p', '1080p'];
    videoPlayer.qualityPreparation!.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('1080p'), findsNothing);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone quality failure keeps the local choice with feedback',
      (tester) async {
    final videoPlayer = (await createPlayingVideo(tester))
      ..qualityTracks = ['720p']
      ..qualityPreparationResult = false;
    final locals = await openPhoneQuality(tester, videoPlayer);
    await tester.pumpAndSettle();
    expect(videoPlayer.qualityPreparationCalls, 1);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text(locals.couldntLoadVideo), findsOneWidget);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV quality retains local choices while preparing fresh tracks',
      (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videoPlayer = (await createPlayingVideo(tester))
      ..qualityTracks = ['720p']
      ..qualityPreparation = Completer<bool>();
    await tester.pumpWidget(hostControls(BlocProvider<VideoPlayerCubit>.value(
      value: videoPlayer,
      child: const TvPlayerSettings(),
    )));
    await tester.pump();
    expect(videoPlayer.qualityPreparationCalls, 1);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('1080p'), findsNothing);
    expect(player.state.isPlaying, isTrue);

    videoPlayer.qualityTracks = ['720p', '1080p'];
    videoPlayer.qualityPreparation!.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);
    expect(videoPlayer.qualityPreparationCalls, 1);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV quality failure keeps local choices with inline feedback',
      (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videoPlayer = (await createPlayingVideo(tester))
      ..qualityTracks = ['720p']
      ..qualityPreparationResult = false;
    await tester.pumpWidget(hostControls(BlocProvider<VideoPlayerCubit>.value(
      value: videoPlayer,
      child: const TvPlayerSettings(),
    )));
    await tester.pumpAndSettle();
    final locals =
        AppLocalizations.of(tester.element(find.byType(TvPlayerSettings)))!;
    expect(videoPlayer.qualityPreparationCalls, 1);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text(locals.couldntLoadVideo), findsOneWidget);
    expect(player.state.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final television in [false, true]) {
    for (final onion in [false, true]) {
      testWidgets(
          '${television ? 'TV' : 'phone'} quality guidance for onion=$onion playback',
          (tester) async {
        tester.view.physicalSize =
            television ? const Size(720, 360) : const Size(320, 480);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final videoPlayer = (await createPlayingVideo(tester))
          ..onionPlayback = onion
          ..qualityTracks = ['360p', '720p', '1080p'];
        final originalQuality = settings.state.lastVideoQuality;
        await tester.pumpWidget(hostControls(
          BlocProvider<VideoPlayerCubit>.value(
            value: videoPlayer,
            child: television
                ? const TvPlayerSettings()
                : PlayerControls(mediaPlayerCubit: videoPlayer),
          ),
          // The English template supplies new strings until translations arrive.
          locale: const Locale('de'),
        ));
        await tester.pumpAndSettle();
        if (!television) {
          await tester.tap(find.byIcon(Icons.more_vert));
          await tester.pumpAndSettle();
          final locals =
              AppLocalizations.of(tester.element(find.byType(PlayerControls)))!;
          await tester.ensureVisible(find.text(locals.quality));
          await tester.tap(find.text(locals.quality));
          await tester.pumpAndSettle();
        }
        final hint = find.byKey(const ValueKey('onion-quality-help'));
        expect(hint, onion ? findsOneWidget : findsNothing);
        if (onion) {
          expect(tester.widget<Text>(hint).data, contains('Higher bitrates'));
          expect(
              tester.widget<Text>(hint).data, contains('maximum you select'));
        }
        expect(find.text('1080p'), findsOneWidget);
        expect(settings.state.lastVideoQuality, originalQuality);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('a stale display picker cannot change another profile',
      (tester) async {
    final originalOwner = db.forProfile(db.profileId);
    final other = await tester.runAsync(() => db.createProfile('Other'));
    final otherOwner = db.forProfile(other!.id);
    await tester.runAsync(() => otherOwner.saveSetting(SettingsValue(
        videoDisplayModeSettingName, VideoDisplayMode.crop.name)));
    await tester.pumpWidget(hostControls(Builder(
      builder: (context) => TextButton(
        onPressed: () => showVideoDisplayModePicker(context),
        child: const Text('Display options'),
      ),
    )));
    await tester.tap(find.text('Display options'));
    await tester.pumpAndSettle();

    // A dialog result can outlive the profile that opened it. Do not apply
    // that result to whichever profile owns the database when it completes.
    await tester.runAsync(() => db.useProfile(other.id));
    await tester.tap(find.byKey(const ValueKey('video-display-mode-stretch')));
    await tester.pumpAndSettle();

    expect(otherOwner.getSettings(videoDisplayModeSettingName)?.value,
        VideoDisplayMode.crop.name);
    expect(originalOwner.getSettings(videoDisplayModeSettingName), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV remote selects a ratio and returns to the settings button',
      (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final videoPlayer = await createPlayingVideo(tester);
    await tester.runAsync(() => settings.saveSetting(SettingsValue(
        videoDisplayModeSettingName, VideoDisplayMode.ratio4x3.name)));
    await tester.pumpWidget(hostControls(
      BlocProvider<VideoPlayerCubit>.value(
        value: videoPlayer,
        child: const Shortcuts(
          shortcuts: {
            SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          },
          child: TvPlayerSettings(),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final opener = find.byKey(const ValueKey('player-video-display-open'));
    final openerLabel =
        find.descendant(of: opener, matching: find.text('Video display'));
    Focus.of(tester.element(openerLabel)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(Focus.of(tester.element(find.text('4:3'))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('3:2'))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(settings.state.videoDisplayMode, VideoDisplayMode.ratio3x2);
    expect(Focus.of(tester.element(openerLabel)).hasPrimaryFocus, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV settings stay open until Back, then controls auto-hide',
      (tester) async {
    final controls =
        TvPlayerControlsCubit(const TvPlayerControlsState(), player);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    addTearDown(controls.close);

    controls.showUi();
    controls.displaySettings();
    // A held slider key is consumed by the child, so the parent sees no key
    // events until release. The existing hide deadline must not close settings.
    await tester.pump(controlFadeOut + const Duration(seconds: 1));
    expect(controls.state.showSettings, isTrue);
    expect(controls.state.controlsOpacity, 1);

    expect(
      controls.handleRemoteEvents(
        focusNode,
        const KeyUpEvent(
          physicalKey: PhysicalKeyboardKey.browserBack,
          logicalKey: LogicalKeyboardKey.goBack,
          timeStamp: Duration.zero,
        ),
      ),
      KeyEventResult.handled,
    );
    expect(controls.state.showSettings, isFalse);
    expect(controls.state.displayControls, isTrue);

    await tester.pump(controlFadeOut + const Duration(seconds: 1));
    expect(controls.state.displayControls, isFalse);
    expect(controls.state.controlsOpacity, 0);
  });
}
