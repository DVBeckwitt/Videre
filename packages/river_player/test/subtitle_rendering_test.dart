import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:river_player/river_player.dart';
import 'package:river_player/src/subtitles/better_player_subtitles_drawer.dart';
import 'package:river_player/src/video_player/video_player.dart';

class _PausedController extends ValueNotifier<VideoPlayerValue>
    implements VideoPlayerController {
  _PausedController()
      : super(VideoPlayerValue(
          duration: const Duration(seconds: 20),
          position: const Duration(seconds: 1),
          isPlaying: false,
        ));

  @override
  Future<void> dispose() async => super.dispose();

  bool get observed => hasListeners;

  void release() => super.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('caption ticks reuse a cue and preserve overlapping track order',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final native = _PausedController();
    controller.videoPlayerController = native;
    Future<void> track(String data) =>
        controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
          type: BetterPlayerSubtitlesSourceType.memory,
          content: 'WEBVTT\n\n$data\n\n',
        ));
    Future<void> seek(int ms, String? expected) async {
      native.value =
          native.value.copyWith(position: Duration(milliseconds: ms));
      await tester.pump();
      expect(controller.renderedSubtitle?.texts?.single, expected);
    }

    try {
      await track('00:00:00.000 --> 00:00:00.400\nEarly\n\n'
          '00:00:02.000 --> 00:00:03.000\nShort\n\n'
          '00:00:00.800 --> 00:00:04.000\nLong');
      await tester.pumpWidget(MaterialApp(
        home: BetterPlayerSubtitlesDrawer(
          subtitles: controller.subtitlesLines,
          betterPlayerController: controller,
          playerVisibilityStream: const Stream.empty(),
        ),
      ));
      await tester.pumpAndSettle();
      final caption = find.byType(HtmlWidget).last;
      final initial = tester.widget(caption);
      await seek(1500, 'Long');
      expect(tester.widget(caption), same(initial));
      await seek(2000, 'Short');
      await seek(3000, 'Long');
      await seek(4000, null);
      await seek(500, null);
      await seek(300, 'Early');
      await seek(3500, 'Long');
      await track('00:00:03.000 --> 00:00:04.000\nReplacement');
      await tester.pumpAndSettle();
      expect(controller.renderedSubtitle?.texts, ['Replacement']);
    } finally {
      await tester.pumpWidget(const SizedBox());
      controller.videoPlayerController = null;
      controller.dispose();
      native.release();
    }
  });

  testWidgets('caption drawer follows its replacement visibility stream',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final native = _PausedController();
    controller.videoPlayerController = native;
    final first = StreamController<bool>.broadcast(sync: true);
    final second = StreamController<bool>.broadcast(sync: true);
    Future<void> draw(Stream<bool> stream) => tester.pumpWidget(MaterialApp(
          home: BetterPlayerSubtitlesDrawer(
            subtitles: controller.subtitlesLines,
            betterPlayerController: controller,
            playerVisibilityStream: stream,
          ),
        ));
    try {
      await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.memory,
        content: 'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nVisible cue\n\n',
      ));
      await draw(first.stream);
      final cue = find.byType(HtmlWidget).last;
      final resting = tester.getRect(cue);
      first.add(true);
      await tester.pump();
      expect(tester.getRect(cue).bottom, closeTo(resting.bottom - 30, 0.01));
      await draw(second.stream);
      expect(first.hasListener, isFalse);
      expect(second.hasListener, isTrue);
      expect(tester.getRect(cue), resting);
      second.add(true);
      await tester.pump();
      expect(tester.getRect(cue).bottom, closeTo(resting.bottom - 30, 0.01));
      await tester.pumpWidget(const SizedBox());
      expect(second.hasListener, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox());
      controller.videoPlayerController = null;
      controller.dispose();
      unawaited(first.close());
      unawaited(second.close());
      native.release();
    }
  });

  testWidgets('caption drawer releases the native player it subscribed to',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final first = _PausedController();
    final second = _PausedController();
    final visible = StreamController<bool>();
    Future<void> draw() => tester.pumpWidget(MaterialApp(
          home: BetterPlayerSubtitlesDrawer(
            subtitles: controller.subtitlesLines,
            betterPlayerController: controller,
            playerVisibilityStream: visible.stream,
          ),
        ));
    try {
      controller.videoPlayerController = first;
      await draw();
      expect(first.observed, isTrue);
      controller.videoPlayerController = second;
      await draw();
      expect(first.observed, isFalse);
      expect(second.observed, isTrue);
      controller.videoPlayerController = null;
      await tester.pumpWidget(const SizedBox());
      expect(second.observed, isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      controller.videoPlayerController = second;
      await tester.pumpWidget(const SizedBox());
      controller.videoPlayerController = null;
      controller.dispose();
      unawaited(visible.close());
      first.release();
      second.release();
    }
  });

  testWidgets('a visible caption lets a touch reach the control behind it',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final native = _PausedController();
    controller.videoPlayerController = native;
    final visible = StreamController<bool>();
    var taps = 0;
    await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      content: 'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\n'
          'A visible caption overlaps the button\n\n',
    ));
    try {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 390,
              height: 220,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: IconButton(
                        onPressed: () => taps++,
                        icon: const Icon(Icons.fullscreen),
                      ),
                    ),
                  ),
                  BetterPlayerSubtitlesDrawer(
                    subtitles: controller.subtitlesLines,
                    betterPlayerController: controller,
                    playerVisibilityStream: visible.stream,
                    betterPlayerSubtitlesConfiguration:
                        const BetterPlayerSubtitlesConfiguration(
                            backgroundColor: Colors.black54),
                  ),
                ],
              ),
            ),
          ),
        ),
      ));
      final caption = tester.getRect(find.byType(HtmlWidget).last);
      final control = tester.getRect(find.byType(IconButton));
      final overlap = caption.intersect(control);
      expect(overlap.isEmpty, isFalse);
      await tester.tapAt(overlap.center);
      expect(taps, 1);

      controller
          .setSubtitleControlInsets(const EdgeInsets.fromLTRB(24, 0, 32, 100));
      await tester.pump();
      final raised = tester.getRect(find.byType(HtmlWidget).last);
      expect(raised.bottom, closeTo(caption.bottom - 80, 0.01));
      expect(raised.bottom, lessThan(control.top));

      controller.setSubtitleControlInsets(EdgeInsets.zero);
      await tester.pump();
      expect(tester.getRect(find.byType(HtmlWidget).last), caption);

      controller.setSubtitleFontSize(32);
      controller.setSubtitleControlInsets(const EdgeInsets.only(bottom: 220));
      await tester.pump();
      expect(controller.renderedSubtitle, isNotNull);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      controller.videoPlayerController = null;
      controller.dispose();
      unawaited(visible.close());
      native.release();
    }
  });

  testWidgets('adjacent captions change at their shared boundary',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final native = _PausedController();
    controller.videoPlayerController = native;
    final visible = StreamController<bool>();
    await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      content: 'WEBVTT\n\n'
          '00:00:00.000 --> 00:00:01.000\nFirst line\n\n'
          '00:00:01.000 --> 00:00:02.000\nNext line\n\n',
    ));
    try {
      await tester.pumpWidget(MaterialApp(
        home: BetterPlayerSubtitlesDrawer(
          subtitles: controller.subtitlesLines,
          betterPlayerController: controller,
          playerVisibilityStream: visible.stream,
        ),
      ));
      expect(controller.renderedSubtitle?.texts, ['Next line']);
      native.value =
          native.value.copyWith(position: const Duration(seconds: 2));
      await tester.pump();
      expect(controller.renderedSubtitle, isNull);
      expect(native.value.isPlaying, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox());
      controller.videoPlayerController = null;
      controller.dispose();
      unawaited(visible.close());
      native.release();
    }
  });

  testWidgets('caption timing shifts cues at a fixed position and after a seek',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final native = _PausedController();
    controller.videoPlayerController = native;
    final visible = StreamController<bool>();
    final track = BetterPlayerSubtitlesSource(
      type: BetterPlayerSubtitlesSourceType.memory,
      content: 'WEBVTT\n\n'
          '00:00:00.000 --> 00:00:01.000\nPrevious cue\n\n'
          '00:00:01.000 --> 00:00:01.100\nCurrent cue\n\n'
          '00:00:01.100 --> 00:00:01.200\nUpcoming cue\n\n',
    );
    const earlier = Duration(milliseconds: -100);
    const later = Duration(milliseconds: 100);
    try {
      await controller.setupSubtitleSource(track);
      await tester.pumpWidget(MaterialApp(
        home: BetterPlayerSubtitlesDrawer(
          subtitles: controller.subtitlesLines,
          betterPlayerController: controller,
          playerVisibilityStream: visible.stream,
        ),
      ));

      final unshiftedCue = controller.renderedSubtitle;
      expect(unshiftedCue?.texts, ['Current cue']);
      controller.setSubtitleOffset(earlier);
      await tester.pump();
      expect(controller.renderedSubtitle?.texts, ['Upcoming cue']);
      controller.setSubtitleOffset(later);
      await tester.pump();
      expect(controller.renderedSubtitle?.texts, ['Previous cue']);
      expect(controller.betterPlayerSubtitlesSource, same(track));
      expect(native.value.position, const Duration(seconds: 1));
      expect(native.value.isPlaying, isFalse);

      native.value =
          native.value.copyWith(position: const Duration(milliseconds: 1100));
      await tester.pump();
      expect(controller.renderedSubtitle, same(unshiftedCue));
      controller.setSubtitleOffset(Duration.zero);
      await tester.pump();
      expect(controller.renderedSubtitle?.texts, ['Upcoming cue']);
      expect(native.value.position, const Duration(milliseconds: 1100));
      expect(native.value.isPlaying, isFalse);

      controller.setSubtitleOffset(later);
      await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.memory,
        contentLoader: () async =>
            '1\n00:00:01,000 --> 00:00:01,100\nOther track\n\n',
      ));
      await tester.pump();
      expect(controller.subtitleOffset.value, later);
      expect(controller.renderedSubtitle?.texts, ['Other track']);
    } finally {
      await tester.pumpWidget(const SizedBox());
      controller.videoPlayerController = null;
      controller.dispose();
      unawaited(visible.close());
      native.release();
    }
  });

  testWidgets('remembered captions render after loading while paused',
      (tester) async {
    final controller =
        BetterPlayerController(const BetterPlayerConfiguration());
    final native = _PausedController();
    controller.videoPlayerController = native;
    final visible = StreamController<bool>();
    final pending = Completer<String>();
    final loading = controller.setupSubtitleSource(
      BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.memory,
        contentLoader: () => pending.future,
      ),
      sourceInitialize: true,
    );
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 400,
        height: 240,
        child: BetterPlayerSubtitlesDrawer(
          subtitles: controller.subtitlesLines,
          betterPlayerController: controller,
          playerVisibilityStream: visible.stream,
        ),
      ),
    ));
    expect(controller.renderedSubtitle, isNull);
    pending.complete(
        'WEBVTT\n\n00:00:00.200 --> 00:00:05.000\nWorking captions\n\n');
    await loading;
    await tester.pump();
    expect(controller.renderedSubtitle?.texts, ['Working captions']);
    expect(native.value.isPlaying, isFalse);
    expect(native.value.position, const Duration(seconds: 1));

    List<double?> cueFontSizes() => tester
        .widgetList<HtmlWidget>(find.byType(HtmlWidget))
        .map((cue) => cue.textStyle?.fontSize)
        .toList();

    expect(cueFontSizes(), [14, 14]);
    final cue = controller.renderedSubtitle;
    final track = controller.betterPlayerSubtitlesSource;
    controller.setSubtitleFontSize(24);
    await tester.pump();
    expect(cueFontSizes(), [24, 24]);
    expect(controller.renderedSubtitle, same(cue));
    expect(controller.betterPlayerSubtitlesSource, same(track));
    expect(native.value.isPlaying, isFalse);
    expect(native.value.position, const Duration(seconds: 1));

    await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
        type: BetterPlayerSubtitlesSourceType.none));
    await tester.pump();
    expect(controller.renderedSubtitle, isNull);
    await tester.pumpWidget(const SizedBox());
    controller.videoPlayerController = null;
    controller.dispose();
    unawaited(visible.close());
    native.release();
  });

  testWidgets(
      'caption settings follow a replacement controller and configuration',
      (tester) async {
    final original = BetterPlayerController(const BetterPlayerConfiguration());
    final replacement =
        BetterPlayerController(const BetterPlayerConfiguration());
    final originalNative = _PausedController();
    final replacementNative = _PausedController();
    original.videoPlayerController = originalNative;
    replacement.videoPlayerController = replacementNative;
    final visible = StreamController<bool>();
    final drawerKey = GlobalKey();

    Future<void> show(BetterPlayerController controller, double fontSize) =>
        tester.pumpWidget(MaterialApp(
          home: BetterPlayerSubtitlesDrawer(
            key: drawerKey,
            subtitles: controller.subtitlesLines,
            betterPlayerController: controller,
            betterPlayerSubtitlesConfiguration:
                BetterPlayerSubtitlesConfiguration(fontSize: fontSize),
            playerVisibilityStream: visible.stream,
          ),
        ));

    List<double?> cueFontSizes() => tester
        .widgetList<HtmlWidget>(find.byType(HtmlWidget))
        .map((cue) => cue.textStyle?.fontSize)
        .toList();

    try {
      for (final controller in [original, replacement]) {
        await controller.setupSubtitleSource(BetterPlayerSubtitlesSource(
          type: BetterPlayerSubtitlesSourceType.memory,
          content: 'WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nA caption\n\n',
        ));
      }
      await show(original, 16);
      final drawerState = drawerKey.currentState;
      expect(cueFontSizes(), [16, 16]);

      await show(original, 22);
      expect(drawerKey.currentState, same(drawerState));
      expect(cueFontSizes(), [22, 22]);
      original.setSubtitleFontSize(24);
      await tester.pump();
      expect(cueFontSizes(), [24, 24]);

      await show(replacement, 18);
      await tester.pumpAndSettle();
      expect(drawerKey.currentState, same(drawerState));
      expect(cueFontSizes(), [18, 18]);

      original.setSubtitleFontSize(30);
      original.setSubtitleOffset(const Duration(seconds: 2));
      originalNative.value =
          originalNative.value.copyWith(position: const Duration(seconds: 6));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump();
      expect(cueFontSizes(), [18, 18]);

      replacement.setSubtitleFontSize(26);
      await tester.pump();
      expect(cueFontSizes(), [26, 26]);
      expect(replacement.renderedSubtitle?.texts, ['A caption']);
      expect(replacementNative.value.position, const Duration(seconds: 1));
      expect(replacementNative.value.isPlaying, isFalse);

      replacement.setSubtitleOffset(const Duration(seconds: 2));
      await tester.pump();
      expect(replacement.renderedSubtitle, isNull);

      await tester.pumpWidget(const SizedBox());
      replacement.setSubtitleFontSize(28);
      replacement.setSubtitleOffset(Duration.zero);
      await tester.pump();
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      original.videoPlayerController = null;
      replacement.videoPlayerController = null;
      original.dispose();
      replacement.dispose();
      unawaited(visible.close());
      originalNative.release();
      replacementNative.release();
    }
  });
}
