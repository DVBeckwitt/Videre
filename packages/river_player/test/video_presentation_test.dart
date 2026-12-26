import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/controls/better_player_cupertino_controls.dart';
import 'package:river_player/src/controls/better_player_cupertino_progress_bar.dart';
import 'package:river_player/src/controls/better_player_material_controls.dart';
import 'package:river_player/src/controls/better_player_material_progress_bar.dart';
import 'package:river_player/src/core/better_player_with_controls.dart';
import 'package:river_player/src/video_player/video_player.dart';
import 'package:visibility_detector/visibility_detector.dart';

class _PausedVideo extends ValueNotifier<VideoPlayerValue>
    implements VideoPlayerController {
  _PausedVideo()
      : super(VideoPlayerValue(
          duration: const Duration(seconds: 20),
          position: const Duration(seconds: 5),
          size: const Size(400, 300),
        ));

  @override
  int? get textureId => null;

  bool get subscribed => hasListeners;

  @override
  Future<void> pause() async => value = value.copyWith(isPlaying: false);

  @override
  Future<void> dispose() async => super.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends BetterPlayerController {
  _Controller()
      : super(const BetterPlayerConfiguration(
          controlsConfiguration:
              BetterPlayerControlsConfiguration(showControls: false),
          overlay: SizedBox.expand(key: ValueKey('overlay')),
        ));

  @override
  bool isLiveStream() => false;

  @override
  BetterPlayerDataSource get betterPlayerDataSource => BetterPlayerDataSource(
        BetterPlayerDataSourceType.file,
        'unused.mp4',
      );
}

class _SeekController extends _Controller {
  final seeks = <Duration>[];
  int plays = 0;
  Future<void>? pending;

  @override
  Future<void> seekTo(Duration moment) async {
    seeks.add(moment);
    await pending;
  }

  @override
  Future<void> play() async => plays++;
}

class _MenuController extends Fake implements BetterPlayerController {
  _MenuController(this.track);
  final BetterPlayerAsmsAudioTrack track;
  @override
  final translations =
      BetterPlayerTranslations(generalDefault: 'Localized default');
  @override
  final betterPlayerConfiguration = const BetterPlayerConfiguration();
  @override
  final List<BetterPlayerSubtitlesSource> betterPlayerSubtitlesSourceList = [];
  @override
  BetterPlayerSubtitlesSource? betterPlayerSubtitlesSource;
  @override
  List<BetterPlayerAsmsAudioTrack> get betterPlayerAsmsAudioTracks => [track];
  @override
  BetterPlayerAsmsAudioTrack? get betterPlayerAsmsAudioTrack => track;
  BetterPlayerAsmsAudioTrack? tappedAudio;
  @override
  Future<bool> setAudioTrack(BetterPlayerAsmsAudioTrack track) async {
    tappedAudio = track;
    return true;
  }

  @override
  Future<void> setupSubtitleSource(BetterPlayerSubtitlesSource source,
      {bool sourceInitialize = false}) async {
    betterPlayerSubtitlesSource = source;
  }
}

class _Controls extends StatefulWidget {
  const _Controls(this.controller);
  final _MenuController controller;
  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends BetterPlayerControlsState<_Controls> {
  @override
  BetterPlayerController get betterPlayerController => widget.controller;
  @override
  BetterPlayerControlsConfiguration get betterPlayerControlsConfiguration =>
      const BetterPlayerControlsConfiguration(
          enablePlaybackSpeed: false, enableQualities: false);
  @override
  VideoPlayerValue? get latestValue => null;
  @override
  void cancelAndRestartTimer() {}
  @override
  Widget build(BuildContext context) =>
      TextButton(onPressed: onShowMoreClicked, child: const Text('Options'));
}

void _viewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openSelector(
    WidgetTester tester, _MenuController controller, String menu) async {
  _viewport(tester, const Size(320, 680));
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.6)),
      child: child!,
    ),
    home: Scaffold(body: _Controls(controller)),
  ));
  await tester.tap(find.text('Options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(menu));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('no active subtitle selects None', (tester) async {
    final controller = _MenuController(BetterPlayerAsmsAudioTrack());
    await _openSelector(tester, controller, 'Subtitles');
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.check_outlined), findsOneWidget);
    await tester.tap(find.text('None'));
    await tester.pumpAndSettle();
    expect(controller.betterPlayerSubtitlesSource?.type,
        BetterPlayerSubtitlesSourceType.none);
    expect(find.text('None'), findsNothing);
  });
  testWidgets('unlabeled audio track keeps identity under localized fallback',
      (tester) async {
    final controller = _MenuController(BetterPlayerAsmsAudioTrack(id: 42));
    await _openSelector(tester, controller, 'Audio');
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Localized default'));
    await tester.pumpAndSettle();
    expect(controller.tappedAudio, same(controller.track));
    expect(find.text('Localized default'), findsNothing);
  });
  testWidgets('long selected audio label wraps on a narrow scaled display',
      (tester) async {
    const label =
        'English commentary with descriptive narration and alternative sound mix';
    final controller =
        _MenuController(BetterPlayerAsmsAudioTrack(label: label));
    await _openSelector(tester, controller, 'Audio');
    expect(tester.takeException(), isNull);
    expect(tester.getRect(find.text(label)).right, lessThanOrEqualTo(320));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    expect(controller.tappedAudio, same(controller.track));
  });
  for (final cupertino in [false, true]) {
    testWidgets('controls release the previous player (Cupertino: $cupertino)',
        (tester) async {
      const config = BetterPlayerControlsConfiguration(
          enablePip: false, enableFullscreen: false);
      Future<void> show(_Controller player) => tester.pumpWidget(MaterialApp(
            home: Scaffold(
              body: BetterPlayerControllerProvider(
                  controller: player,
                  child: cupertino
                      ? BetterPlayerCupertinoControls(
                          controlsConfiguration: config,
                          onControlsVisibilityChanged: (_) {})
                      : BetterPlayerMaterialControls(
                          controlsConfiguration: config,
                          onControlsVisibilityChanged: (_) {})),
            ),
          ));
      final old = _PausedVideo();
      final next = _PausedVideo();
      final replacement = _PausedVideo();
      final player = _Controller()..videoPlayerController = next;
      await show(_Controller()..videoPlayerController = old);
      expect(old.subscribed, isTrue);
      await show(player);
      expect(old.subscribed, isFalse);
      expect(next.subscribed, isTrue);
      player.setControlsVisibility(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final state = tester.state<BetterPlayerControlsState>(find.byType(
          cupertino
              ? BetterPlayerCupertinoControls
              : BetterPlayerMaterialControls));
      expect(state.controlsNotVisible, isTrue);
      player.videoPlayerController = replacement;
      await show(player);
      expect(next.subscribed, isFalse);
      expect(replacement.subscribed, isTrue);
      await tester.pumpWidget(const SizedBox());
      expect(replacement.subscribed, isFalse);
    });

    group('progress bar (Cupertino: $cupertino)', () {
      late _PausedVideo video;
      late _SeekController player;
      setUp(() {
        video = _PausedVideo();
        player = _SeekController();
      });
      tearDown(() async {
        player.dispose();
        await video.dispose();
      });

      Future<void> show(WidgetTester tester, _PausedVideo native) =>
          tester.pumpWidget(MaterialApp(
            home: Center(
              child: SizedBox(
                width: 200,
                height: 40,
                child: cupertino
                    ? BetterPlayerCupertinoVideoProgressBar(native, player)
                    : BetterPlayerMaterialVideoProgressBar(native, player),
              ),
            ),
          ));

      testWidgets('one bounded seek per drag update including both edges',
          (tester) async {
        await show(tester, video);
        final bar = find.byType(GestureDetector);
        final center = tester.getCenter(bar);
        final gesture = await tester.startGesture(center);
        await gesture.moveBy(const Offset(25, 0));
        await tester.pump();
        player.seeks.clear();
        await gesture.moveTo(center + const Offset(150, 0));
        await tester.pump();
        await gesture.moveTo(center - const Offset(150, 0));
        await gesture.up();
        await tester.pump();
        expect(player.seeks, [const Duration(seconds: 20), Duration.zero]);
        expect(player.plays, 0);
      });

      testWidgets('a late seek never resumes a cancelled drag twice',
          (tester) async {
        final pending = Completer<void>();
        player.pending = pending.future;
        video.value = video.value.copyWith(isPlaying: true);
        await show(tester, video);
        final center = tester.getCenter(find.byType(GestureDetector));
        final gesture = await tester.startGesture(center);
        await gesture.moveBy(const Offset(25, 0));
        await gesture.moveBy(const Offset(20, 0));
        await tester.pump();
        expect(video.value.isPlaying, isFalse);
        expect(player.seeks, isNotEmpty);
        await gesture.cancel();
        expect(player.plays, 1);
        pending.complete();
        await tester.pump();
        expect(player.plays, 1);
      });

      testWidgets('no seeks while the duration is zero', (tester) async {
        video.value = video.value.copyWith(duration: Duration.zero);
        await show(tester, video);
        await tester.tapAt(tester.getCenter(find.byType(GestureDetector)));
        await tester.pump();
        expect(player.seeks, isEmpty);
      });

      testWidgets('replacing the video transfers the progress listener',
          (tester) async {
        final next = _PausedVideo();
        addTearDown(next.dispose);
        await show(tester, video);
        expect(video.subscribed, isTrue);
        await show(tester, next);
        expect(video.subscribed, isFalse);
        expect(next.subscribed, isTrue);
        await tester.pumpWidget(const SizedBox());
        expect(next.subscribed, isFalse);
      });

      testWidgets('quick taps do not leave delayed updates after disposal',
          (tester) async {
        await show(tester, video);
        final bar = find.byType(GestureDetector);
        await tester.tap(bar);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tapAt(tester.getCenter(bar) + const Offset(50, 0));
        await tester.pumpWidget(const SizedBox());
        expect(player.seeks,
            [const Duration(seconds: 10), const Duration(seconds: 15)]);
      });
    });
  }

  testWidgets('display changes reshape a paused texture inside the same player',
      (tester) async {
    _viewport(tester, const Size(800, 600));
    final controller = _Controller();
    final native = _PausedVideo();
    controller.videoPlayerController = native;

    Future<void> show(BoxFit fit, {double? ratio}) {
      return tester.pumpWidget(MaterialApp(
        home: Center(
          child: SizedBox(
            width: 500,
            height: 250,
            child: BetterPlayerControllerProvider(
              controller: controller,
              child: BetterPlayerWithControls(
                controller: controller,
                fit: fit,
                videoAspectRatio: ratio,
              ),
            ),
          ),
        ),
      ));
    }

    await show(BoxFit.contain);
    final video = find.byType(VideoPlayer);
    final textureState = tester.state(video);
    final overlay = tester.getRect(find.byKey(const ValueKey('overlay')));
    expect(overlay.size, const Size(500, 250));

    void expectFrame(double width, double height) {
      final rect = tester.getRect(video);
      expect(rect.width, closeTo(width, 0.01));
      expect(rect.height, closeTo(height, 0.01));
      expect(rect.center, overlay.center);
      expect(tester.getRect(find.byKey(const ValueKey('overlay'))), overlay);
      expect(tester.state(video), same(textureState));
    }

    expectFrame(1000 / 3, 250);
    await show(BoxFit.cover);
    expectFrame(500, 375);
    expect(
        tester.getRect(find.ancestor(
          of: video,
          matching: find.byType(ClipRect),
        )),
        overlay);
    await show(BoxFit.fill);
    expectFrame(500, 250);
    await show(BoxFit.contain, ratio: 3 / 2);
    expectFrame(375, 250);
    await show(BoxFit.contain);
    native.value = native.value.copyWith(size: const Size(160, 90));
    await tester.pump();
    expectFrame(4000 / 9, 250);
    expect(native.value.isPlaying, isFalse);
    expect(native.value.position, const Duration(seconds: 5));

    await tester.pumpWidget(const SizedBox());
    controller.videoPlayerController = null;
    controller.dispose();
    await native.dispose();
  });

  testWidgets('the surface builder transforms only the clipped video texture', (
    tester,
  ) async {
    _viewport(tester, const Size(800, 600));
    final visibility = VisibilityDetectorController.instance;
    final updateInterval = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    addTearDown(() => visibility.updateInterval = updateInterval);

    final controller = _Controller();
    final native = _PausedVideo();
    controller.videoPlayerController = native;
    const overlayKey = ValueKey('overlay');
    const transformKey = ValueKey('video-surface-transform');
    (Size, BoxFit)? surface;

    Future<void> show(BoxFit fit, double scale, {double? ratio}) {
      return tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 500,
              height: 250,
              child: BetterPlayer(
                controller: controller,
                fit: fit,
                videoAspectRatio: ratio,
                videoSurfaceBuilder: (fittedVideo, sourceSize, fit) {
                  surface = (sourceSize, fit);
                  return Transform.scale(
                    key: transformKey,
                    scale: scale,
                    child: fittedVideo,
                  );
                },
              ),
            ),
          ),
        ),
      );
    }

    await show(BoxFit.contain, 1);
    final video = find.byType(VideoPlayer);
    final overlay = tester.getRect(find.byKey(overlayKey));
    final textureState = tester.state(video);
    expect(surface, (const Size(400, 300), BoxFit.contain));

    await show(BoxFit.cover, 2, ratio: 3 / 2);
    final frame = tester.getRect(video);
    expect(surface, (const Size(450, 300), BoxFit.cover));
    expect(frame.width, closeTo(1000, 0.01));
    expect(frame.height, closeTo(2000 / 3, 0.01));
    expect(frame.center, overlay.center);
    expect(tester.getRect(find.byKey(overlayKey)), overlay);
    expect(tester.state(video), same(textureState));

    final clip = find.ancestor(
      of: find.byKey(transformKey),
      matching: find.byType(ClipRect),
    );
    expect(tester.widget<ClipRect>(clip).clipBehavior, Clip.hardEdge);
    expect(tester.getRect(clip), overlay);

    await tester.pumpWidget(const SizedBox());
    controller.videoPlayerController = null;
    controller.dispose();
    await native.dispose();
  });
}
