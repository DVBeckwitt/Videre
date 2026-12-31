import 'dart:collection';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/desktop/desktop_frame.dart';
import 'package:clipious/desktop/desktop_queue.dart';
import 'package:clipious/desktop/desktop_transport.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/music/views/components/music_player.dart';
import 'package:clipious/player/models/media_event.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/components/video_queue.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/views/components/selected_server.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _Player extends TestPlayerCubit {
  _Player(super.initialState, super.settings);

  final commands = <Object>[];

  @override
  void toggleFromControls() => commands.add('toggle');

  @override
  void playPrevious() => commands.add('previous');

  @override
  void playNext({bool userInitiated = true}) => commands.add('next');

  @override
  void seek(Duration position) => commands.add(position);

  @override
  Future<void> selectQueueOccurrence(String id) async => commands.add(id);

  Future<void> update(PlayerState value) async {
    await TestWidgetsFlutterBinding.instance.runAsync(() async => emit(value));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _Player player;

  const song = Video(
    videoId: 'catalog-song',
    title: 'Raw upload',
    author: 'Channel',
    musicMetadata: MusicMetadata(title: 'Song title', artist: 'Song artist'),
    lengthSeconds: 180,
  );
  const next = Video(
    videoId: 'second-video',
    title: 'Next video',
    lengthSeconds: 150,
  );

  setUp(() async {
    db = await createPlayerTestDatabase();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _Player(
        PlayerState.init([song, next]).copyWith(
          currentlyPlaying: song,
          playQueue: ListQueue.of([next.videoId]),
          isAudio: true,
          isHidden: false,
          position: const Duration(seconds: 30),
          mediaEvent: const MediaEvent(state: MediaState.ready),
        ),
        settings);
  });

  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> show(WidgetTester tester,
      {double width = 1120, bool queue = false, Widget? child}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ServerScope(
            server: null,
            child: child ??
                (queue
                    ? DesktopQueue(onClose: () => player.commands.add('close'))
                    : Align(
                        alignment: Alignment.bottomCenter,
                        child: ValueListenableBuilder<double>(
                          valueListenable: player.desktopVolume,
                          builder: (_, volume, __) => DesktopTransport(
                            onExpand: () => player.commands.add('expand'),
                            onToggleQueue: () => player.commands.add('queue'),
                            queueOpen: false,
                            volume: volume,
                            onVolumeChanged: player.setDesktopVolume,
                          ),
                        ),
                      )),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('Desktop keeps one Music queue and preserves the mounted player',
      (tester) async {
    app_main.darkColorScheme = ColorScheme.fromSeed(
        seedColor: Colors.blue, brightness: Brightness.dark);
    await player.update(player.state.copyWith(isMini: false));
    final open = ValueNotifier(false);
    addTearDown(open.dispose);
    void toggle() => open.value = !open.value;
    await show(tester,
        width: 1500,
        child: ValueListenableBuilder<bool>(
          valueListenable: open,
          builder: (_, visible, __) => DesktopFrame(
            sidebar: (_, __) => const SizedBox.shrink(),
            content: const MusicPlayer(),
            transport: const SizedBox(height: DesktopTransport.height),
            queue: visible ? DesktopQueue(onClose: toggle) : null,
            fullscreen: false,
            onCloseQueue: toggle,
          ),
        ));
    final mounted = tester.state(find.byType(MusicPlayer));
    expect(find.byType(MusicQueue), findsNothing);
    toggle();
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsOneWidget);
    expect(tester.state(find.byType(MusicPlayer)), same(mounted));
    toggle();
    await tester.pumpAndSettle();
    expect(find.byType(MusicQueue), findsNothing);
    expect(tester.state(find.byType(MusicPlayer)), same(mounted));
  });

  for (final width in [480.0, 700.0, 1120.0]) {
    testWidgets(
        'Music transport delegates to the active player at width $width',
        (tester) async {
      await show(tester, width: width);
      expect(tester.getSize(find.byType(DesktopTransport)).height,
          DesktopTransport.height);
      expect(find.text('Song artist'), findsOneWidget);
      expect(find.text('00:30'), findsOneWidget);
      expect(find.text('03:00'), findsOneWidget);
      await tester.tap(find.text('Song title'));
      await tester.tap(find.byTooltip('Previous'));
      await tester.tap(find.byTooltip('Play  Space'));
      await tester.tap(find.byTooltip('Next'));
      await tester.tap(find.byTooltip('Show or hide queue  Ctrl+J'));
      expect(
          player.commands, ['expand', 'previous', 'toggle', 'next', 'queue']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Video seeking commits once and ignores a superseded drag',
      (tester) async {
    await player.update(player.state.copyWith(isAudio: false));
    await show(tester);
    expect(find.text('Raw upload'), findsOneWidget);
    expect(find.text('Channel'), findsOneWidget);
    final seek = find.byWidgetPredicate((w) => w is Slider && w.max > 1);
    final slider = tester.widget<Slider>(seek);
    await tester.tapAt(tester.getCenter(seek));
    await tester.pumpAndSettle();
    expect(player.commands, [const Duration(seconds: 90)]);
    await player.update(player.state.copyWith(currentlyPlaying: next));
    slider.onChangeEnd!(10000);
    await tester.pumpAndSettle();
    expect(player.commands, hasLength(1));
    expect(find.text('Next video'), findsOneWidget);
  });

  testWidgets('Live streams and closed sessions cannot be scrubbed',
      (tester) async {
    await player.update(player.state.copyWith(
        isAudio: false, currentlyPlaying: next.copyWith(liveNow: true)));
    await show(tester);
    expect(find.text('Live'), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider).first).onChanged, isNull);
    await player.update(player.state.copyWith(isHidden: true));
    await tester.pumpAndSettle();
    expect(find.text('Nothing playing'), findsOneWidget);
    expect(find.text('Next video'), findsNothing);
    await tester.tap(find.byTooltip('Play  Space'));
    expect(player.commands, isEmpty);
  });

  testWidgets(
      'App volume is normalized, survives source changes and restores after mute',
      (tester) async {
    player.setDesktopVolume(-1);
    expect(player.desktopVolume.value, 0);
    player.setDesktopVolume(1.5);
    expect(player.desktopVolume.value, 1);
    player.setDesktopVolume(double.nan);
    expect(player.desktopVolume.value, 1);
    await show(tester);
    final volume = find.byWidgetPredicate((w) => w is Slider && w.max == 1);
    await tester.tapAt(tester.getCenter(volume));
    await tester.pumpAndSettle();
    expect(player.desktopVolume.value, closeTo(.5, .01));
    await tester.tap(find.byTooltip('Mute'));
    await tester.pumpAndSettle();
    expect(player.desktopVolume.value, 0);
    await player
        .update(player.state.copyWith(isAudio: false, currentlyPlaying: next));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Unmute'));
    await tester.pumpAndSettle();
    expect(player.desktopVolume.value, closeTo(.5, .01));
    expect(player.sleepTimerGain.value, 1);
    expect(settings.state.musicPlaybackVolume, 1);
  });

  testWidgets('Minimum-width queue follows Music, video and empty sessions',
      (tester) async {
    await show(tester, width: 320, queue: true);
    expect(find.byType(MusicQueue), findsOneWidget);
    final duplicate =
        song.copyWith(queueEntryId: 'repeat-id', title: 'Repeated video');
    await player.update(player.state.copyWith(
      isAudio: false,
      videos: [song, duplicate],
      playQueue: ListQueue.of(['repeat-id']),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(VideoQueue), findsOneWidget);
    await tester.tap(find.text('Repeated video'));
    await tester.pumpAndSettle();
    expect(player.commands, ['repeat-id']);
    await player.update(PlayerState.init(null));
    await tester.pumpAndSettle();
    expect(find.text('Your queue is empty'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close_rounded));
    expect(player.commands, ['repeat-id', 'close']);
  });
}
