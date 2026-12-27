import 'package:clipious/app/states/app.dart';
import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/models/playback_recovery.dart';
import 'package:clipious/player/models/playback_session_persistence.dart';
import 'package:clipious/player/models/recording_playback_failure.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/tv_player_controls.dart';
import 'package:clipious/player/views/components/seek_preview.dart';
import 'package:clipious/player/views/components/watch_chapter_markers.dart';
import 'package:clipious/player/views/tv/components/player_controls.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _TvTestPlayer extends TestPlayerCubit {
  _TvTestPlayer(super.initialState, super.settings);

  int? selected;
  bool retainedOwner = false;

  @override
  bool get ownsAudioDecoder => retainedOwner || super.ownsAudioDecoder;

  void setDownload(DownloadedVideo? file) => emit(state.copyWith(
      isAudio: true, currentlyPlaying: null, offlineCurrentlyPlaying: file));

  @override
  Future<void> skipToVideo(int index) async {
    selected = index;
  }

  void setVideo(Video video) => emit(state.copyWith(currentlyPlaying: video));

  void setQueue(List<Video> videos) => emit(state.copyWith(videos: videos));

  void tick(Duration position) => emit(state.copyWith(position: position));
}

void main() {
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _TvTestPlayer player;
  late bool priorIsTv;
  const otherVideo = Video(videoId: 'no-chapters', lengthSeconds: 60);

  // Initialize the shared write queue in the same real-time zone used to close the player.
  setUpAll(() => PlaybackSessionPersistence.pendingWrites);

  setUp(() async {
    priorIsTv = app_main.isTv;
    app_main.isTv = true;
    db = await createPlayerTestDatabase();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);

    const video = Video(
      videoId: 'with-chapters',
      lengthSeconds: 60,
      chapters: [
        VideoChapter(title: 'Intro', start: Duration.zero),
        VideoChapter(title: 'First section', start: Duration(seconds: 15)),
        VideoChapter(title: 'Second section', start: Duration(seconds: 35)),
      ],
    );
    player = _TvTestPlayer(
      PlayerState.init(null).copyWith(
        currentlyPlaying: video,
        isMini: false,
        isHidden: false,
        position: const Duration(seconds: 2),
        forwardStep: 5,
        mediaEvent: const MediaEvent(state: MediaState.ready),
      ),
      settings,
    );
  });

  tearDown(() async {
    await settings.close();
    await app.close();
    await db.close();
    app_main.isTv = priorIsTv;
  });

  test('chapter updates reuse a read-only timeline until metadata changes',
      () async {
    addTearDown(player.close);
    final video = otherVideo.copyWith(
        description: '0:00 Opening\n0:15 Topic\n0:35 Ending');
    player.setVideo(video);
    final chapters = player.watchChapters;
    expect(chapters.map((chapter) => chapter.title),
        ['Opening', 'Topic', 'Ending']);
    for (final (micros, previous, next) in [
      (14999999, 'Opening', 'Topic'),
      (15000000, 'Opening', 'Ending'),
      (18000000, 'Opening', 'Ending'),
      (18000001, 'Topic', 'Ending'),
      (35000000, 'Topic', null),
      (0, 'Opening', 'Topic'),
    ]) {
      player.tick(Duration(microseconds: micros));
      final targets = player.fullscreenChapterTargets;
      expect((targets.previous?.title, targets.next?.title), (previous, next));
    }
    expect(player.watchChapters, same(chapters));
    expect(chapters.clear, throwsUnsupportedError);
    player.setVideo(video.copyWith(lengthSeconds: 30));
    expect(player.watchChapters.map((c) => c.title), ['Opening', 'Topic']);
    player.setVideo(video.copyWith(description: 'No times'));
    expect(player.watchChapters, isEmpty);
    player.setVideo(video.copyWith(chapters: const [
      VideoChapter(title: 'Replacement', start: Duration.zero),
    ]));
    expect(player.watchChapters.single.title, 'Replacement');
    player.setVideo(video.copyWith(lengthSeconds: 0));
    expect(player.watchChapters, isEmpty);
    player.setVideo(video.copyWith(liveNow: true));
    expect(player.watchChapters, isEmpty);
  });

  testWidgets('each TV overlay hides four seconds after its own last input',
      (tester) async {
    final first = TvPlayerControlsCubit(const TvPlayerControlsState(), player);
    final second = TvPlayerControlsCubit(const TvPlayerControlsState(), player);
    try {
      first.showUi();
      await tester.pump(const Duration(seconds: 1));
      second.showUi();
      await tester.pump(const Duration(seconds: 3));
      expect(first.state.controlsOpacity, 0);
      expect(second.state.controlsOpacity, 1);
      second.showUi();
      await tester.pump(const Duration(seconds: 1));
      expect(second.state.controlsOpacity, 1);
      await tester.pump(const Duration(seconds: 3));
      expect(second.state.controlsOpacity, 0);

      // Disposing the overlay before its final deadline must retire its timer.
      second.showUi();
    } finally {
      await first.close();
      await second.close();
      await tester.runAsync(player.close);
    }
  });

  Future<void> showPlayer(WidgetTester tester) async {
    await tester.pumpWidget(
      BlocProvider<PlayerCubit>.value(
        value: player,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          home: const Scaffold(body: TvPlayerControls()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('TV keeps recording actions when the player expands',
      (tester) async {
    try {
      await showPlayer(tester);
      tester.view.physicalSize = const Size(568, 230);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      player.setEvent(const MediaEvent(
          state: MediaState.error,
          value: RecordingPlaybackFailure(
              error: PlaybackFailureReason.separateMediaHost,
              instance: null,
              reason: PlaybackFailureReason.separateMediaHost,
              stage: RecordingFailureStage.video)));
      await tester.pumpAndSettle();
      final retry = find.text('Retry');
      expect(Focus.of(tester.element(retry)).hasPrimaryFocus, isTrue);
      expect(retry.hitTestable(), findsOneWidget);
      expect(find.text('Details'), findsOneWidget);
      player.showBigPlayer();
      await tester.pumpAndSettle();
      expect(find.text('Details'), findsOneWidget);
      player.setEvent(const MediaEvent(state: MediaState.ready));
      await tester.pumpAndSettle();
      expect(find.text('Details'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(player.close);
    }
  });

  testWidgets('TV player surface skips progress but follows source changes',
      (tester) async {
    const download = DownloadedVideo(
        videoId: 'saved', title: 'Saved', lengthSeconds: 60, quality: 'audio');
    app_main.darkColorScheme = ThemeData.dark().colorScheme;
    try {
      player.retainedOwner = true;
      player.setDownload(download);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: TvPlayerScreen.download(
            download: download, fromMusic: true, musicOwner: player),
      ));
      final surface = find.byType(MusicScreen.tvAudio().runtimeType);
      final first = tester.widget(surface);
      for (var second = 3; second <= 5; second++) {
        player.tick(Duration(seconds: second));
        await tester.pump();
        expect(tester.widget(surface), same(first));
      }
      player.setDownload(download.copyWith(videoId: 'next'));
      await tester.pump();
      expect(tester.widget(surface), isNot(same(first)));
      player.setDownload(null);
      await tester.pump();
      expect(surface, findsNothing);
      player.setEvent(const MediaEvent(state: MediaState.error));
      await tester.pump();
      final locals =
          AppLocalizations.of(tester.element(find.byType(Scaffold)))!;
      expect(find.text(locals.couldntLoadVideo), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(player.close);
    }
  });

  testWidgets('TV progress does not scan a hidden video queue', (tester) async {
    final videos = CountingVideoQueue(
        List.generate(1000, (index) => Video(videoId: 'entry-$index')));
    try {
      player.setQueue(videos);
      await showPlayer(tester);
      videos.visits = 0;
      for (var second = 3; second < 9; second++) {
        player.tick(Duration(seconds: second));
        await tester.pump();
      }
      expect(videos.visits, 0);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(player.close);
    }
  });

  testWidgets(
      'TV queue shows replacements and keeps the focused entry on append',
      (tester) async {
    const first = Video(videoId: 'first', title: 'Start');
    const second = Video(videoId: 'two', title: 'Second');
    const replacement =
        Video(videoId: 'first', queueEntryId: 'first#1', title: 'Replacement');
    const hidden = Video(videoId: 'hidden', title: 'Hidden', filterHide: true);
    try {
      player.setQueue([first, second]);
      await showPlayer(tester);
      final overlay = tester
          .element(find.byType(
              BlocBuilder<TvPlayerControlsCubit, TvPlayerControlsState>))
          .read<TvPlayerControlsCubit>();
      overlay.displayQueue();
      await tester.pumpAndSettle();
      expect(find.text('Second'), findsOneWidget);
      player.setQueue([first, replacement]);
      await tester.pumpAndSettle();
      expect(find.text('Replacement'), findsOneWidget);
      expect(find.text('Second'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final focus = Focus.of(tester.element(find.text('Replacement')));
      expect(focus.hasPrimaryFocus, isTrue);
      final queue = CountingVideoQueue([first, hidden, replacement, second]);
      player.setQueue(queue);
      await tester.pumpAndSettle();
      expect(find.text('Second'), findsOneWidget);
      expect(find.text('Hidden'), findsNothing);
      expect(focus.hasPrimaryFocus, isTrue);
      queue.visits = 0;
      player.tick(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(queue.visits, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(player.selected, 2);
      expect(overlay.state.showQueue, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(player.close);
    }
  });

  Future<void> pressRemote(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'TV ticks skip hidden controls and update only the visible timeline',
      (tester) async {
    addTearDown(() => tester.runAsync(player.close));
    await showPlayer(tester);
    await pressRemote(tester, LogicalKeyboardKey.select);
    await tester.pump(controlFadeOut);
    await tester.pumpAndSettle();
    expect(find.byType(WatchChapterMarkers), findsNothing);

    final overlay = tester.element(
        find.byType(BlocBuilder<TvPlayerControlsCubit, TvPlayerControlsState>));
    var builds = 0;
    final previous = debugOnRebuildDirtyWidget;
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    debugOnRebuildDirtyWidget = (element, _) {
      if (element == overlay) builds++;
    };
    for (final seconds in [8, 20, 31, 45]) {
      player.tick(Duration(seconds: seconds));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(builds, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(find.text('00:45 / 01:00'), findsOneWidget);
    expect(find.text('00:35 · Second section'), findsOneWidget);
    final bar = find.descendant(
        of: find.byType(AnimatedFractionallySizedBox),
        matching: find.byType(FractionallySizedBox));
    expect(tester.widget<FractionallySizedBox>(bar).widthFactor, .75);
    await tester.pumpAndSettle();
    final focus = Focus.of(tester.element(find.byIcon(Icons.play_arrow)));
    expect(focus.hasPrimaryFocus, isTrue);
    builds = 0;
    player.tick(const Duration(seconds: 18));
    await tester.pumpAndSettle();
    expect(find.text('00:18 / 01:00'), findsOneWidget);
    expect(find.text('00:15 · First section'), findsOneWidget);
    expect(tester.widget<FractionallySizedBox>(bar).widthFactor, .3);
    player.tick(const Duration(milliseconds: 18750));
    await tester.pumpAndSettle();
    expect(tester.widget<FractionallySizedBox>(bar).widthFactor, .3125);
    expect(focus.hasPrimaryFocus, isTrue);
    expect(builds, 0);
    expect(player.state.isPlaying, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV held seek previews the target chapter on the marked track',
      (tester) async {
    addTearDown(() => tester.runAsync(player.close));
    player.tick(const Duration(seconds: 12));
    await showPlayer(tester);
    const key = LogicalKeyboardKey.arrowRight;
    await tester.sendKeyDownEvent(key);
    await tester.sendKeyRepeatEvent(key);
    await tester.pump();
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
    final preview = tester.widget<SeekPreview>(find.byType(SeekPreview));
    expect(preview.position, const Duration(seconds: 17));
    expect(preview.chapterTitle, 'First section');
    final markers = find.byType(WatchChapterMarkers);
    final band = tester.widget<WatchChapterMarkers>(markers);
    expect(band.chapters, same(player.watchChapters));
    expect(band.duration, const Duration(minutes: 1));
    expect(band.textDirection, TextDirection.ltr);
    expect(tester.getSize(markers).height, 8);
    expect(tester.getRect(markers).right,
        lessThan(tester.getRect(find.text('00:17 / 01:00')).left));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(SeekPreview), findsNothing);
    expect(find.text('00:15 · First section'), findsOneWidget);
    player.tick(const Duration(seconds: 35));
    await tester.pumpAndSettle();
    expect(find.text('00:35 · Second section'), findsOneWidget);
    player.setVideo(otherVideo);
    await tester.pumpAndSettle();
    expect(markers, findsNothing);
    expect(find.textContaining('Second section'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV Up opens chapters from the timeline and restores seeking',
      (tester) async {
    addTearDown(() => tester.runAsync(player.close));
    await showPlayer(tester);
    await pressRemote(tester, LogicalKeyboardKey.arrowRight);
    expect(find.byType(SeekPreview), findsOneWidget);
    await pressRemote(tester, LogicalKeyboardKey.arrowUp);
    final list = find.byKey(const ValueKey('watch-chapter-list'));
    expect(list, findsOneWidget);
    expect(find.byType(SeekPreview), findsNothing);
    await pressRemote(tester, LogicalKeyboardKey.arrowDown);
    await pressRemote(tester, LogicalKeyboardKey.select);
    expect(list, findsNothing);
    expect(player.state.position, const Duration(seconds: 15));
    expect(player.state.isPlaying, isFalse);
    await pressRemote(tester, LogicalKeyboardKey.arrowRight);
    expect(player.state.position, greaterThan(const Duration(seconds: 15)));
    player.setVideo(otherVideo);
    await tester.pump();
    await pressRemote(tester, LogicalKeyboardKey.arrowUp);
    expect(list, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(controlFadeOut);
  });

  testWidgets('TV seek feedback belongs to one occurrence of a repeated video',
      (tester) async {
    addTearDown(() => tester.runAsync(player.close));
    await showPlayer(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.byType(SeekPreview), findsOneWidget);
    player.setVideo(
        player.state.currentlyPlaying!.copyWith(queueEntryId: 'second'));
    player.tick(Duration.zero);
    await tester.pumpAndSettle();
    expect(find.byType(SeekPreview), findsNothing);
    expect(find.text('00:00 · Intro'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(controlFadeOut);
  });

  testWidgets('TV Down reaches online chapters and restores transport focus',
      (tester) async {
    addTearDown(() => tester.runAsync(player.close));
    player.tick(const Duration(seconds: 18));
    await showPlayer(tester);
    bool focused(Finder button) =>
        Focus.of(tester.element(button)).hasPrimaryFocus;

    await pressRemote(tester, LogicalKeyboardKey.select);
    expect(focused(find.byIcon(Icons.play_arrow)), isTrue);
    await pressRemote(tester, LogicalKeyboardKey.arrowDown);
    final chapters = find.text('Chapters');
    expect(focused(chapters), isTrue);
    await pressRemote(tester, LogicalKeyboardKey.select);
    final list = find.byKey(const ValueKey('watch-chapter-list'));
    expect(list, findsOneWidget);
    expect(
        focused(
            find.descendant(of: list, matching: find.text('First section'))),
        isTrue);
    await pressRemote(tester, LogicalKeyboardKey.select);
    expect(list, findsNothing);
    expect(focused(chapters), isTrue);
    expect(player.state.position, const Duration(seconds: 15));
    await pressRemote(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(find.byIcon(Icons.play_arrow)), isTrue);
    await tester.pump(controlFadeOut);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    await pressRemote(tester, LogicalKeyboardKey.arrowUp);
    expect(list, findsOneWidget);
    await pressRemote(tester, LogicalKeyboardKey.select);
    expect(list, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'TV chapter controls leave room for hour timestamps at large text',
      (tester) async {
    tester.view.physicalSize = const Size(720, 400);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => tester.runAsync(player.close));
    player
        .setVideo(player.state.currentlyPlaying!.copyWith(lengthSeconds: 7200));
    player.tick(const Duration(hours: 1));
    await showPlayer(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('1:00:00 / 2:00:00'), findsOneWidget);
    expect(tester.getSize(find.byType(WatchChapterMarkers)).width,
        greaterThan(80));
    expect(tester.getRect(find.text('Chapters')).right,
        lessThan(tester.getRect(find.byType(WatchChapterMarkers)).left));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV D-pad seeks by chapter with the video paused',
      (tester) async {
    tester.view.physicalSize = const Size(720, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await showPlayer(tester);

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    final previous = find.text('Previous chapter');
    final next = find.text('Next chapter');
    final display = find.byKey(const ValueKey('player-video-display-cycle'));
    final modeLabel = find.descendant(of: display, matching: find.text('Fit'));
    bool focused(Finder button) =>
        Focus.of(tester.element(button)).hasPrimaryFocus;

    expect(previous, findsNothing);
    expect(next, findsNothing);
    expect(display, findsNothing);
    await press(LogicalKeyboardKey.arrowRight);
    expect(player.state.position, const Duration(seconds: 7));
    await press(LogicalKeyboardKey.select);
    expect(focused(find.byIcon(Icons.play_arrow)), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    final rewind = find.byIcon(Icons.fast_rewind);
    expect(focused(rewind), isTrue);
    final rewindFocus = Focus.of(tester.element(rewind));
    final current = player.state.currentlyPlaying!;
    for (final queued in [true, false]) {
      player.setQueue([current, if (queued) otherVideo]);
      await tester.pumpAndSettle();
      expect(
          find.byIcon(Icons.skip_previous), queued ? findsOne : findsNothing);
      expect(find.byIcon(Icons.skip_next), queued ? findsOne : findsNothing);
      expect(Focus.of(tester.element(rewind)), same(rewindFocus));
      expect(rewindFocus.hasPrimaryFocus, isTrue);
    }
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(find.byIcon(Icons.play_arrow)), isTrue);
    await press(LogicalKeyboardKey.arrowUp);
    expect(focused(previous), isTrue);
    await press(LogicalKeyboardKey.arrowRight);
    expect(focused(next), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(player.state.position, const Duration(seconds: 15));
    await press(LogicalKeyboardKey.select);
    expect(player.state.position, const Duration(seconds: 35));
    await press(LogicalKeyboardKey.select);
    expect(player.state.position, const Duration(seconds: 35));
    expect(focused(next), isTrue);
    expect(tester.getRect(display).right, lessThanOrEqualTo(720));
    await press(LogicalKeyboardKey.arrowRight);
    expect(focused(modeLabel), isTrue);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(next), isTrue);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(focused(previous), isTrue);
    await press(LogicalKeyboardKey.select);
    expect(player.state.position, const Duration(seconds: 15));
    expect(player.state.isPlaying, isFalse);

    player.setVideo(otherVideo);
    await tester.pumpAndSettle();
    expect(previous, findsNothing);
    expect(next, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(controlFadeOut);
    await tester.runAsync(player.close);
  });
}
