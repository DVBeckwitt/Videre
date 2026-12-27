import 'dart:collection';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/video_queue.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/components/compact_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _QueuePlayer extends Cubit<PlayerState> implements PlayerCubit {
  _QueuePlayer(super.initialState);

  final removed = <String>[];
  final moved = <String>[];
  String? before;

  void update(PlayerState next) => emit(next);

  @override
  final playlistLoadingRevision = ValueNotifier(0);

  @override
  int get playlistGeneration => 0;

  @override
  Object? get playlistLoadingError => null;

  @override
  bool get isPlaylistLoading => false;

  @override
  bool get canChangePlaybackInstance => false;

  void advanceTo(Video video) => emit(state.copyWith(
        currentlyPlaying: video,
        playedVideos: [state.currentQueueId!],
        playQueue:
            ListQueue.of(state.playQueue.where((id) => id != video.videoId)),
      ));

  @override
  void removeVideoFromQueue(String queueId) => removed.add(queueId);

  @override
  void moveQueueOccurrence(String movedId, {String? beforeId}) {
    before = beforeId;
    moved.add(movedId);
  }

  @override
  Future<void> close() {
    playlistLoadingRevision.dispose();
    return super.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _showQueue(WidgetTester tester, _QueuePlayer player,
    {VoidCallback? onDismiss}) async {
  addTearDown(player.close);
  await tester.pumpWidget(BlocProvider<PlayerCubit>.value(
    value: player,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body:
            ServerScope(server: null, child: VideoQueue(onDismiss: onDismiss)),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => db = await SembastSqfDb.createInMemory());
  tearDown(() => db.close());

  for (final replace in [false, true]) {
    testWidgets(
        'Watch reveals the playing occurrence when ${replace ? "replacing" : "opening"} a long queue',
        (tester) async {
      const first = Video(videoId: 'shared', title: 'First');
      final repeat = first.copyWith(queueEntryId: 'repeat', title: 'Current');
      final past = List.generate(120, (i) => Video(videoId: 'past-$i'));
      final long = PlayerState.init([
        first,
        repeat,
        ...past,
        const Video(videoId: 'a'),
        const Video(videoId: 'b'),
      ]).copyWith(
        currentlyPlaying: repeat,
        playedVideos: [first.videoId, ...past.map((video) => video.videoId)],
        playQueue: ListQueue.of(['b', 'a']),
      );
      final player = _QueuePlayer(replace
          ? PlayerState.init([first]).copyWith(currentlyPlaying: first)
          : long);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(380, 840);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _showQueue(tester, player);
      if (replace) {
        player.update(long);
        await tester.pumpAndSettle();
      }

      final list = find.byType(Scrollable);
      final active = find.byKey(const ValueKey('repeat'));
      void expectCurrentVisible() {
        expect(active, findsOneWidget);
        expect(tester.getRect(list).contains(tester.getCenter(active)), isTrue);
      }

      expectCurrentVisible();
      tester.view.physicalSize = const Size(840, 380);
      await tester.pumpAndSettle();
      expectCurrentVisible();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expectCurrentVisible();

      final position = tester.state<ScrollableState>(list).position;
      position.jumpTo(0);
      player.update(long.copyWith(playQueue: ListQueue.of(['a', 'b'])));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('queue ignores progress, but invalidates a drag on reorder',
      (tester) async {
    const videos = [
      Video(videoId: 'past'),
      Video(videoId: 'now'),
      Video(videoId: 'a'),
      Video(videoId: 'b'),
    ];
    final player = _QueuePlayer(PlayerState.init(videos).copyWith(
      currentlyPlaying: videos[1],
      playedVideos: ['past'],
      playQueue: ListQueue.of(['a', 'b']),
    ));
    await _showQueue(tester, player);
    ReorderableListView queue() =>
        tester.widget<ReorderableListView>(find.byType(ReorderableListView));
    final original = queue();
    original.onReorderStart!(3);
    player.update(player.state.copyWith(position: const Duration(seconds: 1)));
    await tester.pump();
    expect(queue(), same(original));
    player.update(player.state.copyWith(playQueue: ListQueue.of(['b', 'a'])));
    await tester.pumpAndSettle();
    expect(queue(), isNot(same(original)));
    queue().onReorder(3, 0);
    expect(player.moved, isEmpty);
    queue().onReorderStart!(3);
    queue().onReorder(3, 0);
    expect(player.moved, ['a']);
    expect(player.before, 'b');
  });

  testWidgets('queue flick preserves horizontal drags, scrolling and reorder',
      (tester) async {
    final videos = [
      for (var index = 0; index < 20; index++)
        Video(videoId: 'video-$index', title: 'Video $index'),
    ];
    final player = _QueuePlayer(PlayerState.init(videos).copyWith(
      currentlyPlaying: videos.first,
      playQueue: ListQueue.of(videos.skip(1).map((video) => video.videoId)),
    ));
    var dismissals = 0;
    await _showQueue(tester, player, onDismiss: () => dismissals++);

    final list = find.byType(Scrollable);
    final position = tester.state<ScrollableState>(list).position;
    final start = tester.getTopLeft(list) + const Offset(18, 70);
    await tester.flingFrom(start, const Offset(90, 24), 1150);
    await tester.pumpAndSettle();
    expect(dismissals, 0);

    final nextRow = find.byKey(ValueKey(videos[1].videoId));
    final handle = find.descendant(
      of: nextRow,
      matching: find.byType(ReorderableDragStartListener),
    );
    await tester.fling(
        handle, Offset(0, tester.getSize(nextRow).height * 1.2), 1150);
    await tester.pumpAndSettle();
    expect(player.moved, [videos[1].videoId]);
    expect(dismissals, 0);

    await tester.dragFrom(start, const Offset(0, -110));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(position.minScrollExtent));
    await tester.flingFrom(start, const Offset(0, 190), 1150);
    await tester.pumpAndSettle();
    expect(position.pixels, position.minScrollExtent);
    expect(dismissals, 0);

    await tester.flingFrom(start, const Offset(0, 62), 1150);
    await tester.pumpAndSettle();
    expect(dismissals, 1);
  });

  for (final advance in [false, true]) {
    testWidgets(
        'queue removal requires a hold and confirmation; advance=$advance',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const first = Video(videoId: 'first', title: 'First');
      const next = Video(videoId: 'next', title: 'Next');
      const last = Video(videoId: 'last', title: 'Last');
      final player =
          _QueuePlayer(PlayerState.init([first, next, last]).copyWith(
        currentlyPlaying: first,
        playQueue: ListQueue.of(['next', 'last']),
      ));
      await _showQueue(tester, player);

      final nextRow = find.byKey(const ValueKey('next'));
      final originalHeight = tester.getSize(nextRow).height;
      await tester.drag(nextRow, const Offset(-340, 0));
      await tester.pumpAndSettle();
      await tester.drag(nextRow, const Offset(340, 0));
      await tester.pumpAndSettle();
      expect(player.removed, isEmpty);
      expect(tester.getSize(nextRow).height, originalHeight);

      await tester.longPress(nextRow);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(player.removed, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(player.removed, isEmpty);

      await tester.longPress(nextRow);
      await tester.pumpAndSettle();
      if (advance) player.advanceTo(next);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(player.removed, advance ? isEmpty : ['next']);
      expect(tester.getSize(nextRow).height, originalHeight);
      expect(
        tester
            .widget<CompactVideo>(find.descendant(
                of: nextRow, matching: find.byType(CompactVideo)))
            .highlighted,
        advance,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
