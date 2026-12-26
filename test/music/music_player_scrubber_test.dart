import 'dart:async';
import 'dart:ui' show GestureSettings;

import 'package:clipious/music/models/music_player_appearance.dart';
import 'package:clipious/music/views/components/music_player_scrubber.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final progress = find.byKey(const ValueKey('music-player-progress'));
  final hint = find.byKey(const ValueKey('music-player-scrub-preview'));
  final cue = find.byKey(const ValueKey('music-player-scrub-lyric'));

  Future<List<double>> mountScrubber(WidgetTester tester,
      {MusicScrubberStyle style = MusicScrubberStyle.gapped,
      bool scrollable = false}) async {
    final commits = <double>[];
    final slider = MusicPlayerScrubber(
      style: style,
      semanticLabel: 'Playback position',
      position: 30000,
      maxPosition: 225000,
      onChangeEnd: commits.add,
      lyricAt: (_) => 'Preview',
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: scrollable
            ? ListView(children: [slider, const SizedBox(height: 800)])
            : Center(child: slider),
      ),
    ));
    return commits;
  }

  testWidgets(
      'vertical swipes on a fitted player never jump to the tap position',
      (tester) async {
    final commits = await mountScrubber(tester);
    await tester.drag(progress, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(commits, isEmpty);
    final drag = await tester.startGesture(tester.getCenter(progress));
    await tester.pump(const Duration(milliseconds: 150));
    expect(hint, findsOneWidget);
    await drag.moveBy(const Offset(6, 40));
    await drag.moveBy(const Offset(90, 60));
    await drag.up();
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
    expect(commits, isEmpty);
    await tester.tap(progress);
    await tester.pumpAndSettle();
    expect(commits, [112500]);
  });

  for (final threshold in [null, 8.0, kTouchSlop]) {
    for (final horizontal in [true, false]) {
      testWidgets(
          'small diagonal motion does not lock a later '
          '${horizontal ? 'seek' : 'scroll'} (touch slop: ${threshold ?? 'device'})',
          (tester) async {
        if (threshold != null) {
          tester.view.gestureSettings = GestureSettings(
              physicalTouchSlop: threshold * tester.view.devicePixelRatio);
          addTearDown(tester.view.resetGestureSettings);
        }
        final commits =
            await mountScrubber(tester, style: MusicScrubberStyle.continuous);
        final slop =
            MediaQuery.gestureSettingsOf(tester.element(progress)).touchSlop ??
                kTouchSlop;
        if (threshold != null) expect(slop, threshold);
        final drag = await tester.startGesture(tester.getCenter(progress));
        await tester.pump(const Duration(milliseconds: 150));
        final drift =
            (horizontal ? const Offset(12, -15) : const Offset(15, -12)) *
                (slop / kTouchSlop);
        expect(drift.distance, greaterThan(slop));
        await drag.moveBy(drift);
        await drag
            .moveBy(horizontal ? const Offset(140, 0) : const Offset(0, -180));
        await drag.up();
        await tester.pumpAndSettle();
        if (horizontal) {
          expect(commits.single, greaterThan(112500));
        } else {
          expect(commits, isEmpty);
        }
      });
    }
  }

  testWidgets(
      'a second quick touch cancels a pending tap but not keyboard seek',
      (tester) async {
    final commits = await mountScrubber(tester, scrollable: true);
    final point = tester.getCenter(progress);
    final first = await tester.startGesture(point);
    final second = await tester.startGesture(point + const Offset(50, 0));
    await second.up();
    await first.up();
    await tester.pumpAndSettle();
    expect(commits, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(commits.single, greaterThan(30000));
  });

  testWidgets('scrolling the player from a held preview does not seek',
      (tester) async {
    final commits = <double>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          const SizedBox(height: 150),
          MusicPlayerScrubber(
            style: MusicScrubberStyle.gapped,
            semanticLabel: 'Playback position',
            position: 10000,
            maxPosition: 750000,
            onChangeEnd: commits.add,
            lyricAt: (_) => 'Preview',
          ),
          const SizedBox(height: 700),
        ]),
      ),
    ));
    final start = tester.getCenter(progress);
    final drag = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 150));
    expect(hint, findsOneWidget);
    await drag.moveBy(const Offset(8, -28));
    await drag.moveBy(const Offset(8, -60));
    await tester.pump();
    expect(tester.getCenter(progress).dy, lessThan(start.dy));
    expect(commits, isEmpty);
    expect(hint, findsNothing);
    await drag.up();
    await tester.pumpAndSettle();
    expect(commits, isEmpty);
    await tester.tap(progress);
    await tester.pumpAndSettle();
    expect(commits, [375000]);
  });

  for (final style in MusicScrubberStyle.values) {
    testWidgets(
        '${style.name} shows precise time and only the current lyric while dragging',
        (tester) async {
      final commits = <double>[];
      var prepares = 0;
      var latest = 0.0;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Center(
        child: SizedBox(
            width: 340,
            child: MusicPlayerScrubber(
              style: style,
              semanticLabel: 'Playback position',
              position: 10000,
              maxPosition: 100000,
              onChanged: (value) => latest = value,
              onChangeEnd: commits.add,
              prepareLyrics: () async {
                prepares++;
              },
              lyricAt: (time) =>
                  time.inSeconds < 60 ? 'The lantern turns' : null,
            )),
      ))));
      final track = tester.getRect(progress);
      expect(prepares, 0);
      final drag = await tester
          .startGesture(track.centerLeft + Offset(track.width * .3, 0));
      await drag.moveBy(const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(hint, findsOneWidget);
      expect(tester.widget<Text>(cue).data, 'The lantern turns');
      final time = Duration(milliseconds: latest.round());
      final expected =
          '00:${time.inSeconds.toString().padLeft(2, '0')}.${(time.inMilliseconds ~/ 100) % 10}';
      expect(
          tester
              .widget<Text>(
                  find.byKey(const ValueKey('music-player-scrub-time')))
              .data,
          expected);
      expect(tester.getRect(progress), track);
      await drag.moveBy(const Offset(130, 0));
      await tester.pumpAndSettle();
      expect(prepares, 1);
      expect(hint, findsOneWidget);
      expect(cue, findsNothing);
      expect(commits, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      expect(commits, [latest]);
      final cancelled = await tester.startGesture(track.center);
      await cancelled.moveBy(const Offset(-22, 0));
      await tester.pumpAndSettle();
      expect(cue, findsOneWidget);
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(commits, hasLength(1));
      expect(hint, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a temporarily blocked release cannot replace the next seek',
      (tester) async {
    var current = true;
    final commits = <double>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MusicPlayerScrubber(
      style: MusicScrubberStyle.continuous,
      semanticLabel: 'Playback position',
      position: 10000,
      maxPosition: 100000,
      isCurrent: () => current,
      onChangeEnd: commits.add,
    ))));
    final drag = await tester.startGesture(tester.getCenter(progress));
    await tester.pump(const Duration(milliseconds: 150));
    await drag.moveBy(const Offset(90, 0));
    await tester.pump();
    current = false;
    await drag.up();
    await tester.pump();
    expect(commits, isEmpty);
    current = true;
    expect(tester.widget<Slider>(progress).value, 10000);
    await tester.tap(progress);
    await tester.pumpAndSettle();
    expect(commits, [50000]);
  });

  testWidgets('an arrow seek keeps the lyric hint readable after release',
      (tester) async {
    final commits = <double>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: MusicPlayerScrubber(
      style: MusicScrubberStyle.continuous,
      semanticLabel: 'Playback position',
      position: 10000,
      maxPosition: 100000,
      onChangeEnd: commits.add,
      lyricAt: (_) => 'Open sky',
    )))));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 150));
    expect(commits, hasLength(1));
    expect(tester.widget<Text>(cue).data, 'Open sky');
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pump();
    expect(hint, findsNothing);
  });

  testWidgets('a held scrub updates when local lyrics finish preparing',
      (tester) async {
    final ready = Completer<void>();
    var hasLyrics = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
      child: MusicPlayerScrubber(
          style: MusicScrubberStyle.gapped,
          semanticLabel: 'Playback position',
          position: 0,
          maxPosition: 120000,
          onChangeEnd: (_) {},
          prepareLyrics: () async {
            await ready.future;
            hasLyrics = true;
          },
          lyricAt: (_) => hasLyrics ? 'The bridge is quiet' : null),
    ))));
    final gesture = await tester.startGesture(tester.getCenter(progress));
    await gesture.moveBy(const Offset(35, 0));
    await tester.pumpAndSettle();
    expect(hint, findsOneWidget);
    expect(cue, findsNothing);
    ready.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(cue).data, 'The bridge is quiet');
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(hint, findsNothing);
  });

  for (final style in MusicScrubberStyle.values) {
    testWidgets('${style.name} supports accessible and release-only seeking', (
      tester,
    ) async {
      final commits = <double>[];
      var position = 20000.0;
      final rtl = style == MusicScrubberStyle.wave;
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 260,
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      return MusicPlayerScrubber(
                        style: style,
                        semanticLabel: 'Playback position',
                        maxPosition: 100000,
                        position: position,
                        onChanged: (value) => setState(() => position = value),
                        onChangeEnd: commits.add,
                        waveformPeaks: style == MusicScrubberStyle.wave
                            ? const [0.1, 0.9]
                            : null,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final node = tester.getSemantics(progress);
      final data = node.getSemanticsData();
      expect(data.label, 'Playback position');
      expect(data.value, '00:20');
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);
      node.owner!.performAction(node.id, SemanticsAction.increase);
      await tester.pumpAndSettle();
      expect(commits.single, greaterThan(20000));

      final afterAccessibilitySeek = commits.removeLast();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(
        rtl ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight,
      );
      await tester.pumpAndSettle();
      expect(commits.single, greaterThan(afterAccessibilitySeek));

      final afterKeyboardSeek = commits.removeLast();
      final center = tester.getCenter(progress);
      final forward = rtl ? -1.0 : 1.0;
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(Offset(30 * forward, 0));
      await gesture.moveBy(Offset(40 * forward, 0));
      await tester.pump();
      expect(position, greaterThan(afterKeyboardSeek));
      expect(commits, isEmpty);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(commits.single, position);

      final dragged = commits.removeLast();
      await tester.tapAt(center + Offset(70 * forward, 0));
      await tester.pumpAndSettle();
      expect(commits.single, closeTo(dragged, 1));

      commits.clear();
      await tester.tapAt(center - Offset(60 * forward, 0));
      await tester.pumpAndSettle();
      expect(commits.single, lessThan(afterKeyboardSeek));
    });
  }

  for (final direction in TextDirection.values) {
    testWidgets(
      'Wave follows the amplitudes and resized track in ${direction.name}',
      (tester) async {
        final commits = <double>[];
        final peaks = List<double>.generate(128, (i) => i < 64 ? 0.05 : 0.85);
        Future<void> mount(double width, List<double>? peaks) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Directionality(
                textDirection: direction,
                child: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: width,
                      height: 48,
                      child: MusicPlayerScrubber(
                        style: MusicScrubberStyle.wave,
                        semanticLabel: 'Playback position',
                        maxPosition: 100000,
                        position: 50000,
                        onChanged: (_) {},
                        onChangeEnd: commits.add,
                        waveformPeaks: peaks,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        List<(double x, double height)> bars() {
          final bars = <(double, double)>[];
          expect(
            progress,
            paints
              ..everything((method, arguments) {
                if (method == #drawLine) {
                  final top = arguments[0] as Offset;
                  final bottom = arguments[1] as Offset;
                  bars.add((top.dx, bottom.dy - top.dy));
                }
                return true;
              }),
          );
          return bars;
        }

        Future<void> seekAtLoudBar(List<(double, double)> bars) async {
          final bar = (bars.length * 0.75).floor();
          final slider = tester.getRect(progress);
          await tester.tapAt(
            Offset(slider.left + bars[bar].$1, slider.center.dy),
          );
          final expected = (bar + 0.5) / bars.length * 100000;
          expect(commits.single, closeTo(expected, 1));
          commits.clear();
        }

        await mount(172, peaks);
        final narrowBars = bars();
        expect(narrowBars.first.$2, lessThan(narrowBars.last.$2 / 3));
        expect(
          narrowBars.first.$1,
          direction == TextDirection.rtl
              ? greaterThan(narrowBars.last.$1)
              : lessThan(narrowBars.last.$1),
        );
        await seekAtLoudBar(narrowBars);

        await mount(322, peaks);
        final wideBars = bars();
        expect(wideBars.length, greaterThan(narrowBars.length));
        expect(wideBars.first.$2, lessThan(wideBars.last.$2 / 3));
        await seekAtLoudBar(wideBars);

        await mount(322, null);
        expect(bars(), isEmpty);
        await seekAtLoudBar(wideBars);
      },
    );
  }

  testWidgets('all appearances preserve a disabled position slider', (
    tester,
  ) async {
    for (final style in MusicScrubberStyle.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MusicPlayerScrubber(
              style: style,
              semanticLabel: 'Playback position',
              maxPosition: 1,
              position: 0,
              onChanged: null,
              onChangeEnd: null,
            ),
          ),
        ),
      );
      final data = tester.getSemantics(progress).getSemanticsData();
      expect(data.hasAction(SemanticsAction.increase), isFalse);
      expect(data.hasAction(SemanticsAction.decrease), isFalse);
    }
  });
}
