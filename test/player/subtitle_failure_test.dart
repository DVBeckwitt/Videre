import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/interfaces/media_player.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/tv_player_settings.dart';
import 'package:clipious/player/states/video_player.dart';
import 'package:clipious/player/views/components/player_controls.dart';
import 'package:clipious/player/views/components/subtitle_failure_notice.dart';
import 'package:clipious/player/views/tv/components/player_settings.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:river_player/river_player.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _VideoWithoutNative extends VideoPlayerCubit {
  _VideoWithoutNative(super.initialState, super.player, super.settings);

  WatchSubtitleTimingTarget? timingTarget;

  @override
  void onInit() {}

  @override
  void disposeControllers() => videoController = null;

  @override
  WatchSubtitleTimingTarget? get subtitleTimingTarget => timingTarget;

  @override
  Future<void> adjustSubtitleTiming(WatchSubtitleTimingTarget target,
      {Duration? shift}) async {
    final controller = videoController!;
    controller.setSubtitleOffset(shift == null
        ? Duration.zero
        : controller.subtitleOffset.value + shift);
  }
}

class _SettingsWithHeldSubtitleWrite extends TestSettingsCubit {
  _SettingsWithHeldSubtitleWrite(super.initialState, super.appCubit);

  final firstChangeStarted = Completer<void>();
  final releaseFirstChange = Completer<void>();

  @override
  Future<void> changeSubtitleSize({required bool increase}) async {
    if (!firstChangeStarted.isCompleted) {
      firstChangeStarted.complete();
      await releaseFirstChange.future;
    }
    await super.changeSubtitleSize(increase: increase);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late _SettingsWithHeldSubtitleWrite settings;
  late TestPlayerCubit player;
  late _VideoWithoutNative video;
  late BetterPlayerController controller;
  final english = BetterPlayerSubtitlesSource(
    type: BetterPlayerSubtitlesSourceType.memory,
    name: 'English',
    content: 'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nWorking caption\n\n',
  );
  final japanese = BetterPlayerSubtitlesSource(
    type: BetterPlayerSubtitlesSourceType.memory,
    name: 'Japanese',
    content: '',
  );

  setUp(() async {
    db = await createPlayerTestDatabase();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = _SettingsWithHeldSubtitleWrite(SettingsState.init(), app);
    player = TestPlayerCubit(PlayerState.init(null), settings);
    video = _VideoWithoutNative(
      VideoPlayerState(
        colors: ColorScheme.fromSeed(seedColor: Colors.blue),
        overFlowTextColor: Colors.white,
        key: GlobalKey(),
        video: const Video(videoId: 'caption-test'),
      ),
      player,
      settings,
    );
    controller = BetterPlayerController(const BetterPlayerConfiguration());
    controller.betterPlayerSubtitlesSourceList.addAll([english, japanese]);
    controller.addEventsListener(video.onVideoListener);
    video.videoController = controller;
    player.setEvent(const MediaEvent(state: MediaState.pause));
  });

  tearDown(() async {
    controller.removeEventsListener(video.onVideoListener);
    await video.close();
    controller.dispose(forceDispose: true);
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> loadAndRememberEnglish() async {
    final saved =
        settings.stream.firstWhere((state) => state.lastSubtitles == 'English');
    await controller.setupSubtitleSource(english);
    await saved;
  }

  test('failed captions preserve the last valid language and paused playback',
      () async {
    await loadAndRememberEnglish();
    expect(settings.state.lastSubtitles, 'English');
    expect(video.selectedSubtitle(), 0);
    final pausedEvent = player.state.mediaEvent;

    await controller.setupSubtitleSource(japanese);
    expect(video.state.subtitleFailed, isTrue);
    expect(video.selectedSubtitle(), 0);
    expect(settings.state.lastSubtitles, 'English');
    expect(player.state.mediaEvent, same(pausedEvent));
    expect(controller.subtitlesLines.single.texts, ['Working caption']);

    await video.retrySubtitles();
    expect(video.state.subtitleFailed, isTrue);
    expect(video.selectedSubtitle(), 0);
    await controller.setupSubtitleSource(english);
    expect(video.state.subtitleFailed, isFalse);
    expect(player.state.mediaEvent, same(pausedEvent));
  });

  test('TV selection remembers only successfully loaded captions', () async {
    await loadAndRememberEnglish();
    final tv =
        TvPlayerSettingsCubit(const TvPlayerSettingsState(), video, settings);
    tv.changeSubtitles('Japanese');
    await Future<void>.delayed(Duration.zero);
    expect(video.state.subtitleFailed, isTrue);
    expect(settings.state.lastSubtitles, 'English');
    expect(video.selectedSubtitle(), 0);
    tv.changeSubtitles('English');
    await Future<void>.delayed(Duration.zero);
    expect(video.state.subtitleFailed, isFalse);
    await tv.close();
  });

  test('changing the data source clears an obsolete caption retry', () async {
    await controller.setupSubtitleSource(japanese);
    expect(video.state.subtitleFailed, isTrue);
    video.onVideoListener(
        BetterPlayerEvent(BetterPlayerEventType.setupDataSource));
    expect(video.state.subtitleFailed, isFalse);
    await video.retrySubtitles();
    expect(video.state.subtitleFailed, isFalse);
  });

  Widget host(
          {double width = 400,
          double height = 220,
          bool autofocus = false,
          Widget? child}) =>
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              height: height,
              child: child is PlayerControls
                  ? child
                  : SubtitleFailureOverlay(
                      player: video,
                      autofocus: autofocus,
                      child: child ?? const ColoredBox(color: Colors.black),
                    ),
            ),
          ),
        ),
      );

  Widget watchControls({required bool television}) => MultiBlocProvider(
        providers: [
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<VideoPlayerCubit>.value(value: video),
          BlocProvider<SettingsCubit>.value(value: settings),
        ],
        child: host(
          width: 790,
          height: 390,
          child: television
              ? const TvPlayerSettings()
              : PlayerControls(mediaPlayerCubit: video),
        ),
      );

  bool hasFocus(Finder finder) {
    final target = finder.evaluate().single;
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == target) return true;
    var focused = false;
    context?.visitAncestorElements((element) {
      focused = element == target;
      return !focused;
    });
    return focused;
  }

  testWidgets(
      'caption failure exposes retry and dismiss without stopping video',
      (tester) async {
    await controller.setupSubtitleSource(japanese);
    await tester.pumpWidget(host());
    expect(find.textContaining('Subtitles unavailable'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('subtitle-retry')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Subtitles unavailable'), findsOneWidget);
    expect(player.state.mediaEvent.state, MediaState.pause);
    await tester.tap(find.byKey(const ValueKey('subtitle-dismiss')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Subtitles unavailable'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV can lower the largest subtitle size on opening the picker',
      (tester) async {
    app_main.darkColorScheme = const ColorScheme.dark();
    player.showBigPlayer();
    player.setEvent(const MediaEvent(state: MediaState.pause));
    await tester.runAsync(() => settings.setSubtitleSize(200));
    settings.releaseFirstChange.complete();
    await tester.pumpWidget(watchControls(television: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('player-subtitle-size-open')));
    await tester.pumpAndSettle();
    final decrease =
        find.byKey(const ValueKey('player-subtitle-size-decrease'));
    final increase =
        find.byKey(const ValueKey('player-subtitle-size-increase'));
    expect(tester.widget<IconButton>(increase).onPressed, isNull);
    expect(hasFocus(decrease), isTrue);
    await tester.runAsync(() async {
      final changed = settings.stream.firstWhere((s) => s.subtitleSize == 199);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await changed.timeout(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(increase).onPressed, isNotNull);
    expect(find.text('199'), findsOneWidget);
  });

  for (final television in [false, true]) {
    testWidgets(
        '${television ? 'TV' : 'phone'} changes saved subtitle size in the player',
        (tester) async {
      app_main.darkColorScheme = const ColorScheme.dark();
      player.showBigPlayer();
      player.setEvent(const MediaEvent(state: MediaState.pause));
      await tester.pumpWidget(watchControls(television: television));
      await tester.pumpAndSettle();
      final open = find.byKey(const ValueKey('player-subtitle-size-open'));
      if (television) {
        expect(open, findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        if (!hasFocus(open)) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pumpAndSettle();
        }
        expect(hasFocus(open), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();
        await tester.ensureVisible(open);
        await tester.tap(open);
      }
      await tester.pumpAndSettle();

      final increase =
          find.byKey(const ValueKey('player-subtitle-size-increase'));
      expect(increase, findsOneWidget);
      await tester.runAsync(() async {
        final sizes = <double>[];
        final changes = settings.stream
            .map((state) => state.subtitleSize)
            .where((size) => size > 14)
            .distinct()
            .listen(sizes.add);
        Future<void> increaseSize() async {
          if (television) {
            await tester.sendKeyEvent(LogicalKeyboardKey.select);
          } else {
            await tester.tap(increase);
          }
        }

        await increaseSize();
        await settings.firstChangeStarted.future
            .timeout(const Duration(seconds: 2));
        await increaseSize();
        await increaseSize();
        if (!television) {
          await tester.tap(find.text('Close'));
          await tester.pumpAndSettle();
          expect(increase, findsNothing);
        }
        final complete = settings.stream
            .firstWhere((state) => state.subtitleSize == 17)
            .timeout(const Duration(seconds: 2));
        settings.releaseFirstChange.complete();
        try {
          await complete;
          expect(sizes, [15, 16, 17]);
        } finally {
          await changes.cancel();
        }
      });
      await tester.pumpAndSettle();
      expect(controller.subtitleFontSize.value, 17);
      expect(db.getSettings(subtitleSizeSettingName)?.value, '17.0');
      expect(player.state.mediaEvent.state, MediaState.pause);
      if (television) expect(find.text('17'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        '${television ? 'TV' : 'phone'} adjusts and resets Watch subtitle timing',
        (tester) async {
      app_main.darkColorScheme = const ColorScheme.dark();
      player.showBigPlayer();
      await tester.runAsync(loadAndRememberEnglish);
      player.setEvent(const MediaEvent(state: MediaState.pause));
      final pausedEvent = player.state.mediaEvent;
      video.timingTarget = (
        videoId: 'caption-test',
        generation: 1,
        profileId: db.profileId,
        sessionRevision: app.state.sessionRevision,
      );
      await tester.pumpWidget(watchControls(television: television));
      await tester.pumpAndSettle();

      final open = find.byKey(const ValueKey('player-subtitle-timing-open'));
      Future<void> remoteKey(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      if (television) {
        final size = find.byKey(const ValueKey('player-subtitle-size-open'));
        expect(open, findsOneWidget);
        await remoteKey(LogicalKeyboardKey.arrowDown);
        if (hasFocus(size)) await remoteKey(LogicalKeyboardKey.arrowRight);
        expect(hasFocus(open), isTrue);
        await remoteKey(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();
        await tester.ensureVisible(open);
        await tester.tap(open);
        await tester.pumpAndSettle();
      }

      final dialog = find.byType(AlertDialog);
      Finder action(String label) => find.descendant(
            of: dialog,
            matching: find.widgetWithText(TextButton, label),
          );
      final earlier = action('Earlier');
      final later = action('Later');
      final reset = action('Reset');
      expect(
          find.descendant(of: dialog, matching: find.text('Subtitle timing')),
          findsOneWidget);
      expect(find.text('0 ms'), findsOneWidget);
      expect(tester.widget<TextButton>(reset).onPressed, isNull);

      Future<void> activate(Finder button) async {
        if (television) {
          expect(hasFocus(button), isTrue);
          await remoteKey(LogicalKeyboardKey.select);
        } else {
          await tester.tap(button);
          await tester.pumpAndSettle();
        }
      }

      await activate(earlier);
      expect(find.text('-100 ms'), findsOneWidget);
      expect(
          controller.subtitleOffset.value, const Duration(milliseconds: -100));

      if (television) await remoteKey(LogicalKeyboardKey.arrowRight);
      await activate(later);
      expect(find.text('0 ms'), findsOneWidget);
      await activate(later);
      expect(find.text('+100 ms'), findsOneWidget);
      expect(
          controller.subtitleOffset.value, const Duration(milliseconds: 100));

      if (television) await remoteKey(LogicalKeyboardKey.arrowRight);
      await activate(reset);
      expect(find.text('0 ms'), findsOneWidget);
      expect(controller.subtitleOffset.value, Duration.zero);
      expect(controller.betterPlayerSubtitlesSource, same(english));
      expect(player.state.mediaEvent, same(pausedEvent));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'mini player retains the failure without overflowing its controls',
      (tester) async {
    await controller.setupSubtitleSource(japanese);
    await tester.pumpWidget(host(width: 117, height: 66));
    expect(find.byKey(const ValueKey('subtitle-retry')), findsNothing);
    expect(video.state.subtitleFailed, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(host());
    expect(find.byKey(const ValueKey('subtitle-retry')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fullscreen caption retry stays reachable unless touch locked',
      (tester) async {
    const viewport = Size(1000, 400);
    const padding = FakeViewPadding(left: 32, right: 48, bottom: 30);
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    app_main.darkColorScheme = const ColorScheme.dark();
    player.showBigPlayer();
    player.setFullScreen(FullScreenState.fullScreen);
    await controller.setupSubtitleSource(japanese);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: host(
        width: viewport.width,
        height: viewport.height,
        child: PlayerControls(mediaPlayerCubit: video),
      ),
    ));
    await tester.pumpAndSettle();

    final retry = find.byKey(const ValueKey('subtitle-retry'));
    final dismiss = find.byKey(const ValueKey('subtitle-dismiss'));
    final seekBar = find.byType(Slider);
    final exitFullscreen =
        find.widgetWithIcon(IconButton, Icons.fullscreen_exit);
    expect(
        tester.getRect(dismiss).bottom, lessThan(tester.getRect(seekBar).top));
    expect(tester.getRect(dismiss).bottom,
        lessThan(tester.getRect(exitFullscreen).top));
    expect(seekBar.hitTestable(), findsOneWidget);
    expect(exitFullscreen.hitTestable(), findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
    expect(dismiss.hitTestable(), findsOneWidget);

    await tester.tap(find.byTooltip('Lock touch controls'));
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(dismiss, findsNothing);
    expect(video.state.subtitleFailed, isTrue);
    await tester.tap(find.text('Unlock touch controls'));
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);

    await tester.tap(dismiss);
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('caption failure keeps inline fullscreen and mute reachable',
      (tester) async {
    tester.view.physicalSize = const Size(360, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    app_main.darkColorScheme = const ColorScheme.dark();
    final videoState = video.state;
    controller.removeEventsListener(video.onVideoListener);
    await tester.runAsync(() async {
      await video.close();
      await player.close();
    });
    final playing = videoState.video!;
    player = TestPlayerCubit(
        PlayerState.init(null).copyWith(
          isMini: false,
          isHidden: false,
          currentlyPlaying: playing,
        ),
        settings);
    video = _VideoWithoutNative(videoState, player, settings);
    video.videoController = controller;
    controller.addEventsListener(video.onVideoListener);
    await controller.setupSubtitleSource(japanese);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<PlayerCubit>.value(value: player),
        BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: host(
          width: 360,
          height: 203,
          child: PlayerControls(mediaPlayerCubit: video)),
    ));
    player.setEvent(const MediaEvent<Duration>(
      state: MediaState.pause,
      type: MediaEventType.durationChanged,
      value: Duration(seconds: 60),
    ));
    await tester.pumpAndSettle();

    final retry = find.byKey(const ValueKey('subtitle-retry'));
    final dismiss = find.byKey(const ValueKey('subtitle-dismiss'));
    final mute = find.widgetWithIcon(IconButton, Icons.volume_up_rounded);
    final fullscreen =
        find.widgetWithIcon(IconButton, Icons.fullscreen_rounded);
    final forward = find.widgetWithIcon(IconButton, Icons.fast_forward);
    final fit = find.byKey(const ValueKey('player-video-display-cycle'));
    expect(tester.getRect(dismiss).bottom,
        lessThan(tester.getRect(fullscreen).top));
    expect(forward.hitTestable(), findsOneWidget,
        reason:
            'Forward ${tester.getRect(forward)} remains accessible between the header and subtitle notice.');
    expect(fit.hitTestable(), findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
    expect(dismiss.hitTestable(), findsOneWidget);
    expect(mute.hitTestable(), findsOneWidget);

    await controller.setupSubtitleSource(english);
    await tester.pumpAndSettle();
    final viewport = tester.getRect(find.byType(PlayerControls));
    final play = find.widgetWithIcon(IconButton, Icons.play_arrow);
    final primary = tester.getRect(play);
    final insets = controller.subtitleControlInsets.value!;
    expect(primary.top, greaterThanOrEqualTo(tester.getRect(fit).bottom));
    expect(primary.bottom, closeTo(viewport.top + insets.top, 0.01));
    expect(primary.height, greaterThanOrEqualTo(44));
    expect(viewport.bottom - insets.bottom - primary.bottom,
        greaterThanOrEqualTo(32));
    await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      content: 'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\n'
          'A new line while the player remains paused\n\n',
    ));
    await tester.pumpAndSettle();
    expect(tester.getRect(play), primary);
    await tester.tap(fullscreen);
    expect(player.state.fullScreenState, FullScreenState.fullScreen);
  });

  for (final scenario in [
    (name: 'short drag', distance: 35.0, cancel: false, mini: true),
    (name: 'long drag', distance: 260.0, cancel: false, mini: false),
    // Flutter ends an already accepted drag when its pointer is cancelled.
    (name: 'cancelled drag', distance: 260.0, cancel: true, mini: false),
  ]) {
    testWidgets('expanding the video preview preserves a ${scenario.name}',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      app_main.darkColorScheme = const ColorScheme.dark();
      const clip = Video(videoId: 'gesture-test', lengthSeconds: 60);
      final gesturePlayer = TestPlayerCubit(
        PlayerState.init([clip]).copyWith(
          currentlyPlaying: clip,
          isMini: true,
          isHidden: false,
          isPlaying: true,
        ),
        settings,
      );
      final gestureVideo = _VideoWithoutNative(
        VideoPlayerState(
          video: clip,
          colors: const ColorScheme.dark(),
          overFlowTextColor: Colors.white,
          key: GlobalKey(),
        ),
        gesturePlayer,
        settings,
      );
      addTearDown(gestureVideo.close);
      addTearDown(gesturePlayer.close);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<PlayerCubit>.value(value: gesturePlayer),
          BlocProvider<SettingsCubit>.value(value: settings),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: BlocBuilder<PlayerCubit, PlayerState>(
              builder: (context, state) => Align(
                alignment: Alignment.bottomLeft,
                child: SizedBox(
                  width: state.isMini ? 117 : 390,
                  height: state.isMini ? 66 : 220,
                  child: PlayerControls(mediaPlayerCubit: gestureVideo),
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pump(const Duration(seconds: 4));
      final controls = tester.element(find.byType(PlayerControls));
      final gesture = await tester
          .startGesture(tester.getCenter(find.byType(PlayerControls)));
      await gesture.moveBy(const Offset(0, -25));
      await tester.pump();
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump();
      expect(gesturePlayer.state.isDragging, isTrue);
      expect(gesturePlayer.state.isMini, isFalse);
      expect(tester.element(find.byType(PlayerControls)), same(controls));
      if (scenario.distance > 35) {
        await gesture.moveBy(Offset(0, 35 - scenario.distance));
        await tester.pump();
      }
      if (scenario.cancel) {
        await gesture.cancel();
      } else {
        await gesture.up();
      }
      await tester.pump();
      expect(gesturePlayer.state.isDragging, isFalse);
      expect(gesturePlayer.state.isMini, scenario.mini);
      expect(gesturePlayer.state.top, scenario.mini ? isNull : 0);
      expect(gesturePlayer.state.isHidden, isFalse);
      expect(gesturePlayer.state.isPlaying, isTrue);
      expect(tester.element(find.byType(PlayerControls)), same(controls));
      // Expanding mounts the Watch chrome. Run its zero-delay animation
      // callbacks after checking the first frame and before tearing it down.
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('TV failure takes remote focus and restores it after dismissal',
      (tester) async {
    final playbackFocus = FocusNode();
    addTearDown(playbackFocus.dispose);
    var failures = 0;
    controller.addEventsListener((event) {
      if (event.betterPlayerEventType ==
          BetterPlayerEventType.subtitleLoadFailed) {
        failures++;
      }
    });
    await tester.pumpWidget(host(
      autofocus: true,
      child: TextButton(
        focusNode: playbackFocus,
        autofocus: true,
        onPressed: () {},
        child: const Text('Playback controls'),
      ),
    ));
    await tester.pumpAndSettle();
    expect(playbackFocus.hasFocus, isTrue);
    await controller.setupSubtitleSource(japanese);
    await tester.pumpAndSettle();
    expect(playbackFocus.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(failures, 2);
    await tester.tap(find.byKey(const ValueKey('subtitle-dismiss')));
    await tester.pumpAndSettle();
    expect(playbackFocus.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });
}
