import 'dart:async';
import 'dart:collection';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/playback_queue.dart';
import 'package:clipious/player/models/sleep_timer.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _QueuePlayer extends TestPlayerCubit {
  _QueuePlayer(super.initialState, super.settings);

  void seedProgress(int? lengthSeconds, Duration position,
      {String? occurrence, bool live = false, String? descriptionHtml}) {
    final video = Video(
        videoId: 'progress',
        descriptionHtml: descriptionHtml,
        queueEntryId: occurrence,
        lengthSeconds: lengthSeconds,
        liveNow: live);
    emit(state.copyWith(
        videos: [video],
        currentlyPlaying: video,
        isPlaying: true,
        position: position));
  }

  void seedQueue({bool offline = false, List<Video> unscheduled = const []}) {
    final videos = [
      const Video(videoId: 'a'),
      const Video(videoId: 'b'),
      const Video(videoId: 'c'),
      ...unscheduled,
    ];
    final downloads = videos
        .map((video) => DownloadedVideo(
            videoId: video.videoId,
            title: video.videoId,
            lengthSeconds: 60,
            quality: '720p'))
        .toList();
    emit(state.copyWith(
      videos: offline ? [] : videos,
      offlineVideos: offline ? downloads : [],
      currentlyPlaying: offline ? null : videos[1],
      offlineCurrentlyPlaying: offline ? downloads[1] : null,
      playedVideos: ['a'],
      playQueue: ListQueue.of(['c']),
    ));
  }

  void seedDuplicateQueue() {
    final videos = assignPlaybackQueueIds(const [
      Video(videoId: 'a'),
      Video(videoId: 'b'),
      Video(videoId: 'a'),
    ]);
    emit(state.copyWith(
        videos: videos,
        currentlyPlaying: videos[2],
        playedVideos: videos.take(2).map(playbackQueueId).toList(),
        playQueue: ListQueue<String>()));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _QueuePlayer player;

  setUp(() async {
    db = await createPlayerTestDatabase();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _QueuePlayer(PlayerState.init(null), settings);
  });

  tearDown(() async {
    if (!player.isClosed) await player.close();
    await settings.close();
    await db.close();
  });

  for (final offline in [false, true]) {
    for (final (oldIndex, newIndex, order, played, next) in [
      (0, 3, ['b', 'c', 'a'], <String>[], ['c', 'a']),
      (0, 2, ['b', 'a', 'c'], <String>[], ['a', 'c']),
      (2, 0, ['c', 'a', 'b'], ['c', 'a'], <String>[]),
      (1, 3, ['a', 'c', 'b'], ['a', 'c'], <String>[]),
    ]) {
      test(
          'reorder $oldIndex to $newIndex keeps queue order (offline=$offline)',
          () {
        player.seedQueue(offline: offline);
        player.onQueueReorder(oldIndex, newIndex);

        final videos =
            offline ? player.state.offlineVideos : player.state.videos;
        expect(videos.map((video) => video.videoId), order);
        expect(player.state.playedVideos, played);
        expect(player.state.playQueue, next);
        expect(
            player.state.currentlyPlaying?.videoId ??
                player.state.offlineCurrentlyPlaying?.videoId,
            'b');
      });
    }
  }

  test('reordering shuffled videos preserves actual playback history',
      () async {
    await settings.setShuffle(true);
    player.seedQueue();
    player.onQueueReorder(0, 3);
    expect(player.state.videos.map((video) => video.videoId), ['b', 'c', 'a']);
    expect(player.state.playedVideos, ['a']);
    expect(player.state.playQueue, ['c']);
  });

  test('reorder retains the selected occurrence of a repeated song', () {
    player.seedDuplicateQueue();
    final selected = player.state.currentQueueId;
    final first = playbackQueueId(player.state.videos[0]);
    player.onQueueReorder(2, 0);
    expect(player.state.currentQueueId, selected);
    expect(player.currentIndex, 0);
    expect(player.state.playedVideos, isEmpty);
    expect(player.state.playQueue, [first, 'b']);
  });

  for (final offline in [false, true]) {
    test('Music order moves previous and upcoming across current ($offline)',
        () {
      player.seedQueue(offline: offline);
      final active = player.state.currentlyPlaying;
      final activeDownload = player.state.offlineCurrentlyPlaying;
      Iterable<String> sourceIds() =>
          (offline ? player.state.offlineVideos : player.state.videos)
              .map(playbackQueueId);

      player.moveMusicQueueOccurrence('a', beforeId: 'c');
      expect(sourceIds(), ['b', 'a', 'c']);
      expect(player.state.playedVideos, isEmpty);
      expect(player.state.playQueue, ['a', 'c']);

      player.moveMusicQueueOccurrence('c', beforeId: 'b');
      expect(sourceIds(), ['c', 'b', 'a']);
      expect(player.state.playedVideos, ['c']);
      expect(player.state.playQueue, ['a']);
      expect(player.state.currentlyPlaying, same(active));
      expect(player.state.offlineCurrentlyPlaying, same(activeDownload));
    });
  }

  test('shuffled Music reorder preserves the mounted repeat and source order',
      () async {
    await settings.setShuffle(true);
    await settings.setRepeatMode(PlayerRepeat.repeatAll);
    player.seedDuplicateQueue();
    final source = player.state.videos;
    final active = player.state.currentlyPlaying;
    final first = playbackQueueId(source.first);
    final repeated = playbackQueueId(source.last);

    player.moveMusicQueueOccurrence(first);
    expect(player.state.playedVideos, ['b']);
    expect(player.state.playQueue, [first]);

    player.moveMusicQueueOccurrence(first, beforeId: 'b');
    expect(player.state.playedVideos, [first, 'b']);
    expect(player.state.playQueue, isEmpty);
    expect(player.state.currentQueueId, repeated);
    expect(player.state.currentlyPlaying, same(active));
    expect(player.state.videos, source);
  });

  test('Music reorder respects visible songs missing from a saved next queue',
      () {
    player.seedQueue(unscheduled: const [
      Video(videoId: 'd'),
      Video(videoId: 'e'),
      Video(videoId: 'f'),
    ]);
    final active = player.state.currentlyPlaying;
    player.moveMusicQueueOccurrence('a', beforeId: 'e');
    expect(player.state.playedVideos, isEmpty);
    expect(player.state.playQueue, ['c', 'd', 'a']);
    expect(player.state.videos.map(playbackQueueId),
        ['b', 'c', 'd', 'a', 'e', 'f']);

    player.moveMusicQueueOccurrence('c');
    expect(player.state.playQueue, ['d', 'a', 'e', 'f', 'c']);
    expect(player.state.currentlyPlaying, same(active));
  });

  test('moving the current Music song only schedules the rows it crosses', () {
    player.seedQueue(unscheduled: const [
      Video(videoId: 'd'),
      Video(videoId: 'e'),
    ]);
    final active = player.state.currentlyPlaying;
    player.moveMusicQueueOccurrence('b', beforeId: 'e');
    expect(player.state.videos.map(playbackQueueId), ['a', 'c', 'd', 'b', 'e']);
    expect(player.state.playedVideos, ['a', 'c', 'd']);
    expect(player.state.playQueue, isEmpty);

    player.moveMusicQueueOccurrence('b', beforeId: 'c');
    expect(player.state.videos.map(playbackQueueId), ['a', 'b', 'c', 'd', 'e']);
    expect(player.state.playedVideos, ['a']);
    expect(player.state.playQueue, ['c', 'd']);
    expect(player.state.currentlyPlaying, same(active));
  });

  test('a new Music selection retires a move of the still-mounted song',
      () async {
    player.seedQueue();
    final release = Completer<void>();
    final selection = player.selectMusicOccurrence(
        player.musicQueueSelectionOccurrence(player.state.videos.last),
        (_) => release.future);
    final before = player.state;
    expect(player.canMoveMusicQueueOccurrence('b'), isFalse);
    player.moveMusicQueueOccurrence('b');
    expect(player.state, same(before));
    release.complete();
    await selection;
    expect(player.canMoveMusicQueueOccurrence('b'), isTrue);
  });

  test('removing one repeated song leaves the current occurrence intact', () {
    player.seedDuplicateQueue();
    final selected = player.state.currentQueueId;
    player.removeVideoFromQueue(playbackQueueId(player.state.videos[0]));
    expect(player.state.videos.map((video) => video.videoId), ['b', 'a']);
    expect(player.state.currentQueueId, selected);
    expect(player.currentIndex, 1);
    expect(player.state.playedVideos, ['b']);
    expect(player.state.isClosing, isFalse);
  });

  test('dropping an item in its existing slot leaves playback untouched', () {
    player.seedQueue();
    final before = player.state;
    player.onQueueReorder(0, 1);
    expect(player.state, same(before));
  });

  test('adding overlapping video batches keeps one entry per video', () {
    player.seedQueue();
    player.queueVideos(const [
      Video(videoId: 'c'),
      Video(videoId: 'd'),
      Video(videoId: 'd'),
      Video(videoId: 'e'),
    ]);

    expect(player.state.videos.map((video) => video.videoId),
        ['a', 'b', 'c', 'd', 'e']);
    expect(player.state.playQueue, ['c', 'd', 'e']);
  });

  test('repeated play-next requests move an existing video without duplicates',
      () {
    player.seedQueue();
    player.playVideoNext(const Video(videoId: 'd'));
    player.playVideoNext(const Video(videoId: 'c'));
    player.playVideoNext(const Video(videoId: 'c'));

    expect(player.state.videos.map((video) => video.videoId),
        ['a', 'b', 'c', 'd']);
    expect(player.state.playQueue, ['c', 'd']);
    expect(player.state.currentlyPlaying?.videoId, 'b');
  });

  test('adding no videos preserves audio mode and the current queue', () {
    player.seedQueue();
    player.setAudio(true);
    final before = player.state;

    player.queueVideos([]);

    expect(player.state, same(before));
  });

  test('playback progress is finite and bounded for unknown or stale duration',
      () {
    for (final (length, seconds, expected) in [
      (0, 0, 0.0),
      (0, 10, 0.0),
      (-1, 10, 0.0),
      (100, -1, 0.0),
      (100, 25, 0.25),
      (100, 105, 1.0),
    ]) {
      player.seedProgress(length, Duration(seconds: seconds));
      expect(player.progress, expected);
    }
  });

  testWidgets('closing a player cancels sleep, seek and drag callbacks',
      (tester) async {
    player.sleep(const SleepTimer(duration: Duration(seconds: 2)));
    player.fastForward();
    player.rewind();
    player.videoDragStarted(DragStartDetails());
    player.videoDraggedEnd(DragEndDetails());
    await tester.runAsync(player.close);

    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  test('rewind clamps a fractional underflow to the beginning of the song', () {
    final step = Duration(seconds: player.state.rewindStep);
    player.seedProgress(180, step - const Duration(milliseconds: 200));
    player.rewind();
    expect(player.state.position, Duration.zero);
    expect(player.state.mediaCommand?.type, MediaCommandType.seek);
    expect(player.state.mediaCommand?.value, Duration.zero);
  });

  test('seek keeps subsecond precision and clamps a fractional overflow', () {
    player.seedProgress(60, Duration.zero);
    const inside = Duration(milliseconds: 59750);
    player.seek(inside);
    expect(player.state.mediaCommand?.value, inside);
    player.seek(const Duration(milliseconds: 60250));
    expect(player.state.position, const Duration(minutes: 1));
    expect(player.state.mediaCommand?.value, const Duration(minutes: 1));
  });

  for (final length in <int?>[0, null]) {
    test('forward seek with catalog length $length never rewinds playback', () {
      const position = Duration(seconds: 42);
      player.seedProgress(length, position);

      player.fastForward();

      expect(player.duration, Duration.zero);
      expect(player.state.position, position);
      expect(player.state.mediaCommand, isNull);
    });
  }

  test(
      'forward seek uses the current decoder duration when the catalog omits it',
      () {
    const start = Duration(seconds: 42);
    const end = Duration(milliseconds: 62450);
    player.seedProgress(null, start);
    final step = Duration(seconds: player.state.forwardStep);
    player.reportVideoDecoderDuration(
        player.state.currentQueueId!, player.playbackPositionGeneration, end);

    expect(player.duration, end);
    player.fastForward();
    expect(player.state.position, start + step);
    expect(player.state.mediaCommand?.value, start + step);

    player.seek(end - const Duration(milliseconds: 100));
    player.fastForward();
    expect(player.state.position, end);
    expect(player.state.mediaCommand?.value, end);
  });

  test(
      'Watch chapters follow the current decoder timeline and HTML-only description',
      () {
    const html =
        '<p><a>0:00</a> Start &amp; setup<br>0:20 Tools<br>0:51 Notes</p>';
    player.seedProgress(null, Duration.zero,
        occurrence: 'one', descriptionHtml: html);
    final generation = player.playbackPositionGeneration;
    expect(player.watchChapters, isEmpty);
    player.reportVideoDecoderDuration(
        'one', generation, const Duration(minutes: 1));
    final chapters = player.watchChapters;
    expect(chapters.map((c) => c.title), ['Start & setup', 'Tools', 'Notes']);
    expect(player.watchChapters, same(chapters));
    player.reportVideoDecoderDuration(
        'one', generation, const Duration(seconds: 51));
    expect(
        player.watchChapters.map((c) => c.title), ['Start & setup', 'Tools']);
    player.seedProgress(null, Duration.zero,
        occurrence: 'two', descriptionHtml: html);
    player.reportVideoDecoderDuration(
        'one', generation, const Duration(minutes: 1));
    expect(player.watchChapters, isEmpty);
    player.reportVideoDecoderDuration(
        'two', player.playbackPositionGeneration, const Duration(minutes: 1));
    expect(player.watchChapters, hasLength(3));
  });

  test('known catalog duration still limits forward seeks', () {
    player.seedProgress(45, const Duration(seconds: 44));
    player.reportVideoDecoderDuration(player.state.currentQueueId!,
        player.playbackPositionGeneration, const Duration(minutes: 2));

    player.fastForward();

    expect(player.duration, const Duration(seconds: 45));
    expect(player.state.mediaCommand?.value, const Duration(seconds: 45));
  });

  test(
      'a decoder without a finite timeline retains the catalog duration and disables seek',
      () {
    const position = Duration(seconds: 42);
    player.seedProgress(60, position);
    final occurrence = player.state.currentQueueId!;
    final generation = player.playbackPositionGeneration;
    player.reportVideoDecoderDuration(occurrence, generation, null);
    expect(player.canSeekCurrentMedia, isTrue);

    for (final end in [Duration.zero, const Duration(milliseconds: -1)]) {
      player.reportVideoDecoderDuration(occurrence, generation, end);
      expect(player.duration, const Duration(minutes: 1));
      expect(player.canSeekCurrentMedia, isFalse);
      player.fastForward();
      expect(player.state.position, position);
      expect(player.state.mediaCommand, isNull);
    }
  });

  test(
      'Watch ignores stale decoder callbacks and scopes duration to the occurrence',
      () {
    const end = Duration(minutes: 2);
    player.seedProgress(0, Duration.zero, occurrence: 'first');
    final generation = player.playbackPositionGeneration;
    player.reportVideoDecoderDuration('first', generation, end);
    expect(player.duration, end);

    player.seedProgress(0, Duration.zero, occurrence: 'repeat');
    expect(player.duration, Duration.zero);
    player.reportVideoDecoderDuration('first', generation, end);
    player.reportVideoDecoderDuration('repeat', generation - 1, end);
    expect(player.duration, Duration.zero);
  });

  test('live video and audio playback ignore the Watch decoder duration', () {
    const end = Duration(minutes: 2);
    player.seedProgress(0, Duration.zero, live: true);
    final occurrence = player.state.currentQueueId!;
    final generation = player.playbackPositionGeneration;
    player.reportVideoDecoderDuration(occurrence, generation, end);
    expect(player.duration, Duration.zero);

    const position = Duration(seconds: 42);
    player.seedProgress(60, position, live: true);
    player.reportVideoDecoderDuration(occurrence, generation, Duration.zero);
    player.fastForward();
    expect(player.canSeekCurrentMedia, isFalse);
    expect(player.state.position, position);
    expect(player.state.mediaCommand, isNull);

    player.seedProgress(0, Duration.zero);
    player.reportVideoDecoderDuration(occurrence, generation, end);
    expect(player.duration, end);
    player.setAudio(true);
    expect(player.duration, Duration.zero);
  });

  testWidgets('players keep independent sleep deadlines', (tester) async {
    final other = _QueuePlayer(PlayerState.init(null), settings);
    addTearDown(() => tester.runAsync(other.close));
    player.sleep(
        const SleepTimer(duration: Duration(seconds: 1), stopVideo: false));
    other.sleep(
        const SleepTimer(duration: Duration(seconds: 2), stopVideo: false));

    await tester.pump(const Duration(seconds: 1));
    expect(player.state.hasTimer, isFalse);
    expect(player.state.mediaCommand?.type, MediaCommandType.pause);
    expect(other.state.hasTimer, isTrue);
    expect(other.state.mediaCommand, isNull);
    await tester.runAsync(player.close);
    await tester.pump(const Duration(seconds: 1));
    expect(other.state.hasTimer, isFalse);
    expect(other.state.mediaCommand?.type, MediaCommandType.pause);
  });

  testWidgets('players keep independent seek reset deadlines', (tester) async {
    final other = _QueuePlayer(PlayerState.init(null), settings);
    addTearDown(() => tester.runAsync(other.close));
    player.fastForward();
    player.rewind();
    await tester.pump(const Duration(milliseconds: 500));
    other.fastForward();
    other.rewind();

    await tester.pump(const Duration(milliseconds: 500));
    expect(player.state.totalFastForward, 0);
    expect(player.state.totalRewind, 0);
    expect(other.state.totalFastForward, greaterThan(0));
    expect(other.state.totalRewind, greaterThan(0));
    await tester.runAsync(player.close);
    await tester.pump(const Duration(milliseconds: 500));
    expect(other.state.totalFastForward, 0);
    expect(other.state.totalRewind, 0);
  });

  testWidgets('cancelling sleep leaves playback unchanged at the old deadline',
      (tester) async {
    player.sleep(const SleepTimer(duration: Duration(seconds: 1)));
    player.cancelSleep();
    await tester.pump(const Duration(seconds: 2));
    expect(player.state.hasTimer, isFalse);
    expect(player.state.mediaCommand, isNull);
    await tester.runAsync(player.close);
  });
}
