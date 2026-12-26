import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/player_controls.dart';
import 'package:clipious/player/views/components/flow_video_gestures.dart';
import 'package:clipious/player/views/components/flow_watch_transport.dart';
import 'package:clipious/player/views/components/seek_preview.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Player extends Fake implements PlayerCubit {
  @override
  PlayerState state =
      PlayerState.init(null).copyWith(position: const Duration(seconds: 5));
  @override
  Duration get duration => const Duration(minutes: 2);
  @override
  int playbackPositionGeneration = 1;
  @override
  MediaState get playbackStatus => MediaState.pause;
  final seeks = <Duration>[];
  @override
  void seek(Duration position) => seeks.add(position);
}

Widget _host(Widget child) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets(
      'restored and paused playheads update without waiting for progress',
      (tester) async {
    final player = _Player();
    final cubit = PlayerControlsCubit(const PlayerControlsState(), player);
    expect(cubit.state.position, player.state.position);
    player.state = player.state.copyWith(position: const Duration(seconds: 29));
    cubit.onStreamEvent(const MediaEvent(
        state: MediaState.pause,
        type: MediaEventType.seek,
        value: Duration(seconds: 29)));
    expect(cubit.state.position, const Duration(seconds: 29));
    await cubit.close();
  });

  testWidgets(
      'timeline cancel drops the seek and restores latest playback position',
      (tester) async {
    final player = _Player();
    final cubit = PlayerControlsCubit(const PlayerControlsState(), player);
    await tester.pumpWidget(_host(FlowWatchTransport(
      position: player.state.position,
      duration: player.duration,
      buffer: Duration.zero,
      sponsorIntervals: const [],
      showActions: true,
      showTime: true,
      isLive: false,
      muted: false,
      onToggleMute: () {},
      onFullscreen: () {},
      onInteract: () {},
      onScrubStart: cubit.onScrubStart,
      onScrubCancel: cubit.cancelScrub,
      onScrub: cubit.onScrubDrag,
      onScrubFinished: cubit.onScrubEnd,
    )));
    final gesture =
        await tester.startGesture(tester.getCenter(find.byType(Slider)));
    await gesture.moveBy(const Offset(66, 0));
    expect(cubit.state.draggingPositionSlider, isTrue);
    expect(player.seeks, isEmpty);
    await gesture.cancel();
    expect(player.seeks, isEmpty);
    expect(cubit.state.draggingPositionSlider, isFalse);
    expect(cubit.state.position, player.state.position);
    await cubit.close();
  });

  testWidgets(
      'a replaced occurrence rejects late drag updates and release; a new scrub commits once',
      (tester) async {
    final player = _Player();
    final cubit = PlayerControlsCubit(const PlayerControlsState(), player);
    cubit.onScrubStart(50000);
    player.playbackPositionGeneration++;
    cubit.onScrubDrag(55000);
    cubit.onScrubEnd(60000);
    expect(player.seeks, isEmpty);
    expect(cubit.state.position, player.state.position);
    cubit.onScrubStart(65000);
    cubit.setDuration(const Duration(milliseconds: 60001));
    expect(cubit.state.position, const Duration(milliseconds: 60001));
    cubit.onScrubEnd(65000);
    cubit.onScrubEnd(65000);
    cubit.onScrubStart(500);
    cubit.onScrubEnd(456.75);
    expect(player.seeks,
        const [Duration(milliseconds: 60001), Duration(milliseconds: 457)]);
    await cubit.close();
  });

  testWidgets(
      'held surface preview and release follow a shortened decoder duration',
      (tester) async {
    final seeks = <Duration>[];
    var duration = const Duration(minutes: 2);
    Widget surface() => _host(FlowVideoGestures(
          video: null,
          duration: duration,
          readPosition: () => const Duration(seconds: 50),
          canSeek: true,
          toggleControls: () {},
          togglePlayback: () {},
          rewind: () {},
          fastForward: () {},
          seek: seeks.add,
          child: const SizedBox.expand(),
        ));
    await tester.pumpWidget(surface());
    final gesture = await tester.startGesture(const Offset(320, 240));
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    expect(tester.widget<SeekPreview>(find.byType(SeekPreview)).position,
        greaterThan(const Duration(seconds: 50)));
    duration = const Duration(seconds: 30);
    await tester.pumpWidget(surface());
    expect(tester.widget<SeekPreview>(find.byType(SeekPreview)).position,
        duration);
    expect(seeks, isEmpty);
    await gesture.up();
    expect(seeks, [duration]);
  });
  testWidgets(
      'lifting during a horizontal seek selects finer positions without jumps',
      (tester) async {
    final seeks = <Duration>[];
    await tester.pumpWidget(_host(FlowVideoGestures(
      video: null,
      chapters: const [
        VideoChapter(title: 'Opening', start: Duration.zero),
        VideoChapter(title: 'Details', start: Duration(hours: 1, seconds: 10)),
      ],
      duration: const Duration(hours: 3),
      readPosition: () => const Duration(hours: 1),
      canSeek: true,
      toggleControls: () {},
      togglePlayback: () {},
      rewind: () {},
      fastForward: () {},
      seek: seeks.add,
      child: const SizedBox.expand(),
    )));
    final gesture = await tester.startGesture(const Offset(320, 240));
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    Duration preview() =>
        tester.widget<SeekPreview>(find.byType(SeekPreview)).position;
    final normal = preview();
    expect(find.text('Opening'), findsOneWidget);
    expect(find.text('¼×'), findsNothing);
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(preview(), normal);
    expect(find.text('¼×'), findsOneWidget);
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    final fine = preview();
    expect(find.text('Details'), findsOneWidget);
    expect(fine - normal, const Duration(milliseconds: 2250));
    await gesture.moveBy(const Offset(0, 80));
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(find.text('¼×'), findsNothing);
    expect(find.text('Opening'), findsOneWidget);
    expect(fine - preview(), const Duration(seconds: 9));
    expect(seeks, isEmpty);
    final selected = preview();
    await gesture.up();
    expect(seeks, [selected]);
  });
  testWidgets(
      'cancel and a replaced occurrence dismiss a held chapter preview without seeking',
      (tester) async {
    final seeks = <Duration>[];
    Widget surface(int occurrence) => _host(FlowVideoGestures(
          key: ValueKey(('same-video', occurrence)),
          video: null,
          chapters: const [
            VideoChapter(title: 'Chapter', start: Duration.zero)
          ],
          duration: const Duration(minutes: 2),
          readPosition: () => const Duration(seconds: 10),
          canSeek: true,
          toggleControls: () {},
          togglePlayback: () {},
          rewind: () {},
          fastForward: () {},
          seek: seeks.add,
          child: const SizedBox.expand(),
        ));
    await tester.pumpWidget(surface(1));
    for (final replace in [false, true]) {
      final gesture = await tester.startGesture(const Offset(320, 240));
      await gesture.moveBy(const Offset(40, 0));
      await gesture.moveBy(const Offset(80, -80));
      await tester.pump();
      expect(find.text('Chapter'), findsOneWidget);
      expect(find.text('¼×'), findsOneWidget);
      if (replace) {
        await tester.pumpWidget(surface(2));
        await gesture.up();
      } else {
        await gesture.cancel();
      }
      await tester.pump();
      expect(find.byType(SeekPreview), findsNothing);
      expect(find.text('¼×'), findsNothing);
      expect(seeks, isEmpty);
    }
  });
}
