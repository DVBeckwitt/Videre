import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:clipious/app/states/app.dart';
import 'package:clipious/comments/models/video_comments.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/player/models/media_command.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/states/player_controls.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/video_chapter.dart';
import 'package:clipious/videos/states/video.dart';
import 'package:clipious/videos/views/components/flow_watch_body.dart';
import 'package:clipious/videos/views/components/watch_chapter_list.dart';
import 'package:clipious/videos/views/screens/info_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class _WatchApp extends TestAppCubit {
  _WatchApp(super.initialState);

  void reviseSession() =>
      emit(state.copyWith(sessionRevision: state.sessionRevision + 1));
}

class _WatchService extends Service {
  int requests = 0;

  @override
  Future<VideoComments> getComments(String videoId,
      {String? continuation, String? sortBy, String? source}) async {
    requests++;
    return VideoComments(0, videoId, null, []);
  }

  @override
  Future<List<Playlist>> getUserPlaylists({bool postProcessing = true}) async =>
      [];
}

class _Preview extends Fake implements VideoCubit {
  _Preview(Video video)
      : state = VideoState(
            videoId: video.videoId,
            video: video,
            isLoggedIn: false,
            loadingVideo: false);

  @override
  final VideoState state;
  @override
  Stream<VideoState> get stream => const Stream.empty();
  @override
  bool get isClosed => false;

  final starts = <Duration?>[];
  @override
  Future<void> playOrRestartVideo(bool? audio, {Duration? startAt}) async {
    expect(audio, isFalse);
    starts.add(startAt);
  }
}

class _WatchPlayer extends TestPlayerCubit {
  _WatchPlayer(super.initialState, super.settings);

  void loadForWatch(Video video) => emit(
        state.copyWith(
          currentlyPlaying: video,
          isHidden: false,
          isMini: false,
          position: const Duration(seconds: 15),
          mediaEvent: const MediaEvent(state: MediaState.pause),
        ),
      );

  void advanceToRepeat() {
    emit(
      state.copyWith(
        currentlyPlaying: state.currentlyPlaying!.copyWith(
          queueEntryId: 'repeated-video',
        ),
        position: Duration.zero,
        mediaCommand: null,
      ),
    );
  }
}

void main() {
  late _WatchApp app;
  late TestSettingsCubit settings;
  late _WatchPlayer player;
  late Service originalService;

  const video = Video(
    videoId: 'watch-video',
    title: 'Video with chapters',
    lengthSeconds: 120,
    description: '0:00 Introduction\n0:30 Demonstration\n1:00 Conclusion',
  );
  final launcher = find.byKey(const ValueKey('watch-open-chapters'));
  final chapterList = find.byKey(const ValueKey('watch-chapter-list'));
  final currentChapter = find.byKey(const ValueKey('watch-current-chapter'));
  final rail = find.byKey(const ValueKey('watch-chapter-rail'));
  final search = find.byKey(const ValueKey('watch-chapter-search'));
  Finder jump(int index) => find.byKey(ValueKey(('watch-chapter-jump', index)));
  final longVideo = video.copyWith(lengthSeconds: 600, chapters: [
    for (var i = 0; i < 20; i++)
      VideoChapter(title: 'Part $i', start: Duration(seconds: i * 30))
  ]);

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    app = _WatchApp(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription = const Stream<void>.empty().listen(
      (_) {},
    );
    settings = TestSettingsCubit(SettingsState.init(), app);
    await settings.setDistractionFreeMode(true);
    await settings.setUseReturnYoutubeDislike(false);
    originalService = service;
    service = _WatchService();
    player = _WatchPlayer(PlayerState.init(null), settings);
  });

  tearDown(() async {
    service = originalService;
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> pumpWatch(
    WidgetTester tester,
    Video video, {
    Size size = const Size(390, 844),
    _Preview? preview,
    bool infoTab = false,
    Widget Function(Widget)? watchLayout,
    bool resizeForKeyboard = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Initialize session writes in the same clock as player teardown.
    if (preview == null) {
      await tester.runAsync(() async => player.loadForWatch(video));
    }
    final watch = FlowWatchBody(
      video: video,
      inPlayer: preview == null,
      onStartAt: preview == null
          ? null
          : (position) => preview.playOrRestartVideo(false, startAt: position),
      showRelated: false,
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<PlayerCubit>.value(value: player),
          BlocProvider<SettingsCubit>.value(value: settings),
          if (preview != null) BlocProvider<VideoCubit>.value(value: preview),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            resizeToAvoidBottomInset: resizeForKeyboard,
            body: infoTab
                ? VideoInfoTab(video: video)
                : watchLayout?.call(watch) ??
                    SingleChildScrollView(child: watch),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder chapter(String title) => find.descendant(
        of: chapterList,
        matching: find.widgetWithText(ListTile, title),
      );

  bool selected(WidgetTester tester, String title) =>
      tester.widget<ListTile>(chapter(title)).selected;

  Future<void> openChapters(WidgetTester tester) async {
    await tester.ensureVisible(launcher);
    await tester.tap(launcher);
    await tester.pumpAndSettle();
    expect(chapterList, findsOneWidget);
  }

  testWidgets(
    'choosing a chapter seeks while paused and scrub updates the row',
    (tester) async {
      await pumpWatch(tester, video);
      expect(chapterList, findsNothing);
      expect(tester.widget<Text>(currentChapter).data, '00:00 · Introduction');
      await openChapters(tester);
      expect(selected(tester, 'Introduction'), isTrue);
      expect(selected(tester, 'Demonstration'), isFalse);
      expect(find.descendant(of: chapterList, matching: find.text('00:30')),
          findsOneWidget);

      await tester.ensureVisible(chapter('Demonstration'));
      await tester.tap(chapter('Demonstration'));
      await tester.pumpAndSettle();
      expect(player.state.mediaCommand?.type, MediaCommandType.seek);
      expect(player.state.mediaCommand?.value, const Duration(seconds: 30));
      expect(player.state.position, const Duration(seconds: 30));
      expect(player.state.isPlaying, isFalse);
      expect(player.state.mediaEvent.state, MediaState.pause);
      expect(selected(tester, 'Introduction'), isFalse);
      expect(selected(tester, 'Demonstration'), isTrue);

      final controls = PlayerControlsCubit(const PlayerControlsState(), player);
      try {
        controls.onScrubbed(59999);
        await tester.pump();
        expect(selected(tester, 'Demonstration'), isTrue);
        expect(selected(tester, 'Conclusion'), isFalse);

        controls.onScrubbed(60000);
        await tester.pump();
        expect(selected(tester, 'Demonstration'), isFalse);
        expect(selected(tester, 'Conclusion'), isTrue);
        expect(tester.widget<Text>(currentChapter).data, '01:00 · Conclusion');
        expect(player.state.isPlaying, isFalse);
      } finally {
        await controls.close();
      }
      final heading =
          find.descendant(of: launcher, matching: find.text('Chapters'));
      await tester.ensureVisible(heading);
      await tester.tap(heading);
      await tester.pumpAndSettle();
      expect(chapterList, findsNothing);
      expect(tester.widget<Text>(currentChapter).data, '01:00 · Conclusion');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('rail jumps while paused above hidden or empty comments',
      (tester) async {
    await pumpWatch(tester, video);
    expect(rail, findsOneWidget);
    expect((service as _WatchService).requests, 0);
    await tester.ensureVisible(rail);
    await tester.pumpAndSettle();
    final first = tester.getSemantics(jump(0)).getSemanticsData();
    expect(first.flagsCollection.isSelected, isTrue);
    expect(first.flagsCollection.isButton, isTrue);
    expect(first.hasAction(SemanticsAction.tap), isTrue);
    expect(first.label, contains('Introduction'));
    expect(first.label, contains('00:00'));
    await tester.tap(jump(1));
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 30));
    expect(player.state.isPlaying, isFalse);
    expect(tester.getSemantics(jump(1)).flagsCollection.isSelected, isTrue);
    expect(chapterList, findsNothing);

    await tester.runAsync(() async {
      await settings.setHideCommentsByDefault(true);
      await settings.setDistractionFreeMode(false);
    });
    await tester.pumpAndSettle();
    final comments = find.byKey(const ValueKey('watch-open-comments'));
    expect((service as _WatchService).requests, 1);
    expect(tester.getBottomLeft(rail).dy,
        lessThan(tester.getTopLeft(comments).dy));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final info in [false, true]) {
    testWidgets('chapter preview starts at the timestamp (tablet info=$info)',
        (tester) async {
      final preview = _Preview(video);
      await pumpWatch(tester, video,
          preview: preview,
          infoTab: info,
          size: info ? const Size(1024, 768) : const Size(390, 844));
      expect(rail, findsOneWidget);
      expect(currentChapter, findsNothing);
      await tester.ensureVisible(jump(1));
      await tester.tap(jump(1));
      await tester.pumpAndSettle();
      await openChapters(tester);
      await tester.ensureVisible(chapter('Conclusion'));
      await tester.tap(chapter('Conclusion'));
      expect(preview.starts,
          [const Duration(seconds: 30), const Duration(minutes: 1)]);
      expect(player.state.mediaCommand, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('rail appears when the decoder supplies missing duration',
      (tester) async {
    await pumpWatch(tester, video.copyWith(lengthSeconds: null));
    expect(rail, findsNothing);
    player.reportVideoDecoderDuration(player.state.currentQueueId!,
        player.playbackPositionGeneration, const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(rail, findsOneWidget);
    await tester.tap(jump(1));
    expect(player.state.position, const Duration(seconds: 30));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final resize in [true, false]) {
    testWidgets(
        'opening compact inline chapters reveals rows and preserves scrolling (resize=$resize)',
        (tester) async {
      await pumpWatch(
        tester,
        longVideo,
        size: const Size(360, 720),
        resizeForKeyboard: resize,
        watchLayout: (watch) => Column(children: [
          const SizedBox(height: 180),
          Expanded(
              child: SingleChildScrollView(
                  child:
                      Column(children: [const SizedBox(height: 660), watch])))
        ]),
      );
      final outer = Scrollable.of(tester.element(launcher)).position;
      await Scrollable.ensureVisible(tester.element(launcher), alignment: .92);
      await tester.pumpAndSettle();
      await tester.tap(launcher);
      await tester.pumpAndSettle();
      expect(chapter('Part 0').hitTestable(), findsOneWidget);
      final manual =
          (outer.pixels - 80).clamp(0.0, outer.maxScrollExtent).toDouble();
      outer.jumpTo(manual);
      player.seek(const Duration(seconds: 90));
      await tester.pumpAndSettle();
      expect(outer.pixels, manual);
      await tester.tap(search);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(tester.view.resetViewInsets);
      await tester.enterText(search, 'Part 17');
      await tester.pumpAndSettle();
      expect(chapter('Part 17').hitTestable(), findsOneWidget);
      expect(
          tester.getBottomLeft(chapter('Part 17')).dy, lessThanOrEqualTo(440));
      await tester.enterText(search, 'missing');
      await tester.pumpAndSettle();
      final empty = find
          .text(AppLocalizations.of(tester.element(search))!.musicNoResults);
      expect(tester.getTopLeft(empty).dy, greaterThanOrEqualTo(180));
      expect(tester.getBottomLeft(empty).dy, lessThanOrEqualTo(440));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('long chapters follow a scrub and filter by title or timestamp',
      (tester) async {
    await pumpWatch(tester, longVideo);
    expect(jump(19), findsNothing);
    player.seek(const Duration(seconds: 575));
    await tester.pumpAndSettle();
    expect(jump(19).hitTestable(), findsOneWidget);
    await openChapters(tester);
    expect(search, findsOneWidget);
    expect(selected(tester, 'Part 19'), isTrue);
    expect(chapter('Part 0'), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.enterText(search, 'pArt 19');
    await tester.pumpAndSettle();
    expect(selected(tester, 'Part 19'), isTrue);
    expect(chapter('Part 2'), findsNothing);
    await tester.enterText(search, '03:30');
    await tester.pumpAndSettle();
    expect(chapter('Part 19'), findsNothing);
    await tester.tap(chapter('Part 7'));
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 210));
    expect(selected(tester, 'Part 7'), isTrue);
    await tester.tap(find.byTooltip('Clear text'));
    await tester.pumpAndSettle();
    expect(chapter('Part 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('clearing an empty chapter search reveals the first chapter',
      (tester) async {
    await pumpWatch(tester, longVideo);
    player.seek(const Duration(seconds: 575));
    await tester.pumpAndSettle();
    await openChapters(tester);
    expect(selected(tester, 'Part 19'), isTrue);
    await tester.enterText(search, 'missing');
    await tester.pumpAndSettle();
    expect(
        find.text(AppLocalizations.of(tester.element(search))!.musicNoResults),
        findsOneWidget);
    await tester.tap(find.byTooltip('Clear text'));
    await tester.pumpAndSettle();
    expect(chapter('Part 0').hitTestable(), findsOneWidget);
    expect(player.state.position, const Duration(seconds: 575));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a title refresh leaves the current chapter sheet usable',
      (tester) async {
    await pumpWatch(tester, video);
    unawaited(WatchChapterList.showCurrent(tester.element(launcher)));
    await tester.pumpAndSettle();
    player.loadForWatch(video.copyWith(title: 'Updated title'));
    await tester.pumpAndSettle();
    final row = chapter('Demonstration');
    expect(tester.widget<ListTile>(row).enabled, isTrue);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 30));
    expect(chapterList, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an unchanged chapter list keeps its inline search on refresh',
      (tester) async {
    await pumpWatch(tester, longVideo);
    await openChapters(tester);
    await tester.enterText(search, 'Part 17');
    await tester.pumpAndSettle();
    player.loadForWatch(longVideo.copyWith(lengthSeconds: 601));
    await tester.pumpAndSettle();
    expect(chapter('Part 0'), findsNothing);
    final row = chapter('Part 17');
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 510));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('chapter search recognizes equivalent and localized clocks',
      (tester) async {
    const mixedTitle = 'الفصل \u2066A\u2069';
    final source = longVideo.copyWith(lengthSeconds: 3900, chapters: [
      ...longVideo.chapters,
      const VideoChapter(title: 'After an hour', start: Duration(hours: 1)),
      const VideoChapter(title: mixedTitle, start: Duration(minutes: 61)),
    ]);
    await pumpWatch(tester, source);
    await openChapters(tester);
    for (final query in [
      '60:00',
      '６０：００',
      '١:٠٠:٠٠',
      '۰۱:۰۰:۰۰',
      '\u200f٦٠:٠٠\u200f',
      '\u2067١:０0:۰٠\u2069',
    ]) {
      await tester.enterText(search, query);
      await tester.pumpAndSettle();
      expect(chapter('After an hour'), findsOneWidget, reason: query);
      expect(chapter('Part 0'), findsNothing);
    }
    await tester.enterText(search, '０３：３');
    await tester.pumpAndSettle();
    expect(chapter('Part 7'), findsOneWidget);
    for (final query in [mixedTitle, 'الفصل A']) {
      await tester.enterText(search, query);
      await tester.pumpAndSettle();
      expect(chapter(mixedTitle), findsOneWidget, reason: query);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('current chapter sheet and rail reject replaced metadata',
      (tester) async {
    await pumpWatch(tester, video);
    final oldJump = tester.widget<InkWell>(jump(1)).onTap!;
    unawaited(WatchChapterList.showCurrent(tester.element(launcher)));
    await tester.pumpAndSettle();
    await tester.tap(chapter('Conclusion'));
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(minutes: 1));
    expect(chapterList, findsNothing);
    unawaited(WatchChapterList.showCurrent(tester.element(launcher)));
    await tester.pumpAndSettle();
    final oldRow = tester.widget<ListTile>(chapter('Demonstration')).onTap!;
    player
        .loadForWatch(video.copyWith(description: '0:00 Start\n0:12 Replaced'));
    oldRow();
    oldJump();
    expect(player.state.position, const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(chapter('Demonstration')).enabled, isFalse);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Replaced'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'phone opens at the current chapter without following the next tick',
      (tester) async {
    const title =
        'An unusually long title that should be fully accessible even if the row is clipped';
    final source = longVideo.copyWith(chapters: [
      for (final (index, entry) in longVideo.chapters.indexed)
        if (index == 15)
          VideoChapter(start: entry.start, title: title)
        else
          entry,
    ]);
    await pumpWatch(tester, source);
    player.seek(const Duration(seconds: 475));
    await tester.pumpAndSettle();
    unawaited(WatchChapterList.showCurrent(tester.element(launcher)));
    await tester.pumpAndSettle();
    expect(chapter(title).hitTestable(), findsOneWidget);
    expect(find.byTooltip(title), findsOneWidget);
    expect(selected(tester, title), isTrue);
    final top = tester.getTopLeft(chapter(title));
    player.seek(const Duration(seconds: 40));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(chapter(title)), top);
    expect(selected(tester, title), isFalse);
    await tester.tap(chapter(title));
    await tester.pumpAndSettle();
    expect(chapterList, findsNothing);
    expect(player.state.position, const Duration(seconds: 450));
    expect(player.state.mediaCommand?.canExecute?.call(), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV focuses a late active chapter without starting a search',
      (tester) async {
    await pumpWatch(tester, longVideo, size: const Size(1280, 720));
    player.seek(const Duration(seconds: 475));
    await tester.pumpAndSettle();
    unawaited(WatchChapterList.showCurrent(tester.element(launcher), tv: true));
    await tester.pumpAndSettle();
    Finder title(String name) =>
        find.descendant(of: chapterList, matching: find.text(name));
    expect(Focus.of(tester.element(title('Part 15'))).hasPrimaryFocus, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(title('Part 16'))).hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(chapterList, findsNothing);
    expect(player.state.position, const Duration(minutes: 8));
    expect(player.state.isPlaying, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('TV keyboard leaves an active chapter result selectable',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final source = longVideo.copyWith(chapters: [
      const VideoChapter(
          title: 'A longer introduction to the program and its speakers',
          start: Duration.zero),
      ...longVideo.chapters.skip(1),
    ]);
    await pumpWatch(tester, source, size: const Size(720, 400));
    unawaited(WatchChapterList.showCurrent(tester.element(launcher), tv: true));
    await tester.pumpAndSettle();
    await tester.enterText(search, 'Part 19');
    tester.view.viewInsets = const FakeViewPadding(bottom: 208);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final result = chapter('Part 19');
    expect(result.hitTestable(), findsOneWidget);
    await tester.tap(result);
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 570));
    expect(chapterList, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (size, keyboard) in [
    (const Size(320, 568), 290.0),
    (const Size(740, 380), 190.0),
    (const Size(1024, 768), 320.0),
  ]) {
    testWidgets('chapter search keeps matches above the keyboard at $size',
        (tester) async {
      await pumpWatch(tester, longVideo, size: size);
      unawaited(WatchChapterList.showCurrent(tester.element(launcher)));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.enterText(search, '04:30');
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      final match = chapter('Part 9');
      expect(tester.getBottomLeft(match).dy,
          lessThanOrEqualTo(size.height - keyboard));
      await tester.tap(match);
      await tester.pumpAndSettle();
      expect(player.state.position, const Duration(seconds: 270));
      expect(tester.testTextInput.isVisible, isFalse);
      expect(chapterList, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'large landscape chapter search recovers from no matches above the keyboard',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpWatch(tester, longVideo, size: const Size(740, 360));
    await tester.ensureVisible(rail);
    await tester.scrollUntilVisible(jump(7), 400,
        scrollable:
            find.descendant(of: rail, matching: find.byType(Scrollable)));
    await tester.tap(jump(7));
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 210));
    unawaited(WatchChapterList.showCurrent(tester.element(launcher)));
    await tester.pumpAndSettle();

    await tester.enterText(search, 'Missing chapter');
    tester.view.viewInsets = const FakeViewPadding(bottom: 208);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final noResults =
        AppLocalizations.of(tester.element(search))!.musicNoResults;
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.text(noResults).hitTestable(), findsOneWidget);

    await tester.enterText(search, 'Part 19');
    await tester.pumpAndSettle();
    final match = chapter('Part 19');
    expect(match.hitTestable(), findsOneWidget);
    await tester.tap(match);
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 570));
    expect(tester.testTextInput.isVisible, isFalse);
    expect(chapterList, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('narrow RTL rail and inline search stay usable at large text',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = const [Locale('ar')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpWatch(tester, longVideo, size: const Size(320, 568));
    expect(Directionality.of(tester.element(rail)), TextDirection.rtl);
    await tester.ensureVisible(rail);
    await tester.pumpAndSettle();
    expect(jump(0).hitTestable(), findsOneWidget);
    await openChapters(tester);
    await tester.ensureVisible(search);
    await tester.enterText(search, 'Part 17');
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final match = chapter('Part 17');
    expect(match.hitTestable(), findsOneWidget);
    await tester.tap(match);
    await tester.pumpAndSettle();
    expect(player.state.position, const Duration(seconds: 510));
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a session change dismisses only the stale chapter picker',
      (tester) async {
    await pumpWatch(tester, video);
    final context = tester.element(launcher);
    final navigator = Navigator.of(context);
    unawaited(WatchChapterList.showCurrent(context));
    await tester.pumpAndSettle();
    final old = tester.widget<ListTile>(chapter('Conclusion')).onTap!;
    final newer = showDialog<int>(
        context: context,
        builder: (_) => const AlertDialog(title: Text('New dialog')));
    await tester.pumpAndSettle();
    app.reviseSession();
    old();
    await tester.pumpAndSettle();
    expect(player.state.mediaCommand, isNull);
    expect(find.text('New dialog'), findsOneWidget);
    navigator.pop(42);
    await tester.pumpAndSettle();
    expect(await newer, 42);
    expect(chapterList, findsNothing);
    expect(rail, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('malformed and out-of-range times have no chapter section', (
    tester,
  ) async {
    await pumpWatch(
      tester,
      video.copyWith(description: '0:70 Invalid\n2:00 At end\n3:00 Past end'),
    );
    expect(launcher, findsNothing);
    expect(chapterList, findsNothing);
  });

  testWidgets('open rows and queued seeks belong to their queue occurrence', (
    tester,
  ) async {
    await pumpWatch(tester, video);
    await openChapters(tester);
    final seekFromOldRow =
        tester.widget<ListTile>(chapter('Demonstration')).onTap!;
    seekFromOldRow();
    final oldCommand = player.state.mediaCommand!;
    expect(oldCommand.canExecute?.call(), isTrue);

    player.advanceToRepeat();
    expect(oldCommand.canExecute?.call(), isFalse);
    seekFromOldRow();
    expect(player.state.mediaCommand, isNull);
    expect(player.state.position, Duration.zero);

    await tester.pumpAndSettle();
    expect(chapterList, findsNothing);
    await openChapters(tester);
    expect(selected(tester, 'Introduction'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('chapters rebind when the mounted Watch changes app session', (
    tester,
  ) async {
    await pumpWatch(tester, video);
    await openChapters(tester);
    final oldRow = tester.widget<ListTile>(chapter('Demonstration')).onTap!;

    app.reviseSession();
    oldRow();
    expect(player.state.mediaCommand, isNull);
    expect(player.state.position, const Duration(seconds: 15));

    await tester.pumpAndSettle();
    expect(launcher, findsOneWidget);
    expect(chapterList, findsNothing);
    await openChapters(tester);
    await tester.ensureVisible(chapter('Demonstration'));
    await tester.tap(chapter('Demonstration'));
    await tester.pumpAndSettle();
    expect(player.state.mediaCommand?.type, MediaCommandType.seek);
    expect(player.state.position, const Duration(seconds: 30));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
