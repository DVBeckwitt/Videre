import 'dart:async';
import 'dart:io';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main show isTv;
import 'package:clipious/music/models/replay_gain.dart';
import 'package:clipious/music/services/music_replay_gain_preferences.dart';
import 'package:clipious/music/services/music_output_presets.dart';
import 'package:clipious/music/services/music_sound_controller.dart';
import 'package:clipious/music/views/components/music_sound_sheet.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _Equalizer implements MusicEqualizerBackend {
  final changes = StreamController<int?>.broadcast(sync: true);
  final writes = <({int session, int band, double gain})>[];
  final levels = <int, double>{0: 0, 1: 0, 2: 0};
  List<double> frequencies = const [60, 1000, 8000];
  double minimum = -12;
  double maximum = 12;
  int currentSession = 7;
  bool enabled = false;
  bool failRead = false;
  bool failDisable = false;
  int? failBand;
  Future<void>? pendingGain;

  @override
  int get sessionId => currentSession;
  @override
  Stream<int?> get sessions => changes.stream;

  void _check(int session) {
    if (session != currentSession) throw StateError('Stale session');
  }

  @override
  Future<MusicEqualizerParameters> read(int session) async {
    _check(session);
    if (failRead) throw UnsupportedError('Device has no equalizer');
    return MusicEqualizerParameters(minimum, maximum, [
      for (final (index, frequency) in frequencies.indexed)
        MusicEqualizerBand(index, frequency, levels[index]!),
    ]);
  }

  @override
  Future<void> setEnabled(bool value, int session) async {
    _check(session);
    if (!value && failDisable) throw StateError('Could not disable');
    enabled = value;
  }

  @override
  Future<void> setGain(int band, double gain, int session) async {
    if (pendingGain case final pending?) await pending;
    _check(session);
    if (band == failBand) throw StateError('Band change rejected');
    if (gain < minimum || gain > maximum) throw RangeError.value(gain);
    writes.add((session: session, band: band, gain: gain));
    levels[band] = gain;
  }

  void replaceSession() {
    currentSession++;
    levels.updateAll((_, __) => 0);
    changes.add(currentSession);
  }
}

class _Player extends TestPlayerCubit {
  double? requestedSpeed;
  int? requestedPitch;

  _Player(super.initialState, super.settings);

  @override
  void setSpeed(double value) => requestedSpeed = value;
  @override
  void setPitchSemitones(int value) => requestedPitch = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _Player player;
  late _Equalizer backend;
  late StreamController<MusicOutput?> outputs;
  late MusicSoundController controller;
  const song = Video(
      videoId: 'sound-song',
      title: 'Song',
      lengthSeconds: 180,
      musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));

  setUp(() async {
    db = await createPlayerTestDatabase();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _Player(
        PlayerState.init([song]).copyWith(
            currentlyPlaying: song,
            isAudio: true,
            isHidden: false,
            isMini: false),
        settings);
    backend = _Equalizer();
    outputs = StreamController<MusicOutput?>.broadcast(sync: true);
    controller = player.musicSound;
    controller.attachBackend(backend,
        owner: backend, profileId: db.profileId, outputs: outputs.stream);
  });

  tearDown(() async {
    await player.close();
    await outputs.close();
    await backend.changes.close();
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> show(WidgetTester tester,
      {bool fullSheet = false,
      bool modal = false,
      String? fontFamily,
      Locale? locale,
      double scale = 1,
      double width = 390,
      double height = 900}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      theme: fontFamily == null ? null : ThemeData(fontFamily: fontFamily),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: modal
          ? const Scaffold()
          : Scaffold(
              body: fullSheet
                  ? MusicSoundSheet(player: player)
                  : SingleChildScrollView(
                      child: MusicEqualizerControls(
                          controller: controller, isCurrent: () => true))),
    ));
    if (modal) {
      unawaited(
          showMusicSoundSheet(tester.element(find.byType(Scaffold)), player));
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final (size, scale) in [
    (const Size(360, 672), 1.0),
    (const Size(672, 320), 1.0),
    (const Size(672, 320), 2.5),
    (const Size(320, 640), 2.5),
    (const Size(1024, 768), 1.0),
  ]) {
    testWidgets('Sound shortcuts stay accessible at $size, text $scale',
        (tester) async {
      await show(tester,
          modal: true, width: size.width, height: size.height, scale: scale);
      final scroll = find.byKey(const ValueKey('music-sound-scroll'));
      final scrollbar =
          find.ancestor(of: scroll, matching: find.byType(RawScrollbar));
      expect(scrollbar, findsOneWidget);
      final thumb = tester.widget<RawScrollbar>(scrollbar);
      expect(thumb.thumbVisibility, isTrue);
      expect(thumb.interactive, isTrue);
      final position = thumb.controller!.position;
      expect(position.maxScrollExtent, greaterThan(0));
      final shortcuts = [
        'Music volume',
        'Playback speed',
        'Pitch',
        'Skip silence',
        'ReplayGain',
        'Equalizer',
      ];
      void expectShortcuts() {
        for (final label in shortcuts) {
          final shortcut = find.byTooltip(label);
          expect(shortcut.hitTestable(), findsOneWidget, reason: label);
          expect(tester.getSize(shortcut).shortestSide,
              greaterThanOrEqualTo(kMinInteractiveDimension),
              reason: label);
        }
      }

      Future<void> jump(String label, String target) async {
        expectShortcuts();
        final shortcut = find.byTooltip(label);
        await tester.tap(shortcut);
        await tester.pumpAndSettle();
        final button =
            find.descendant(of: shortcut, matching: find.byType(IconButton));
        expect(tester.widget<IconButton>(button).isSelected, isTrue);
        final control = find.byKey(ValueKey(target));
        expect(control.hitTestable(), findsOneWidget,
            reason:
                '$label ${tester.getRect(control)} in ${tester.getRect(scroll)}');
      }

      await jump('Equalizer', 'music-equalizer-enabled');
      final offset = position.pixels;
      await tester.tap(find.byKey(const ValueKey('music-equalizer-enabled')));
      await tester.pumpAndSettle();
      expect(backend.enabled, isTrue);
      expect(position.pixels, offset);
      await jump('ReplayGain', 'music-replaygain-off');
      await jump('Skip silence', 'music-skip-silence');
      await jump('Pitch', 'playback-pitch-increase');
      await tester.tap(find.byKey(const ValueKey('playback-pitch-increase')));
      await tester.pumpAndSettle();
      expect(player.requestedPitch, 1);
      await jump('Playback speed', 'playback-speed-increase');
      await jump('Music volume', 'music-playback-volume');
      expect(position.pixels, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Equalizer jump reveals all five phone bands and output controls',
      (tester) async {
    const family = 'SoundTestRoboto';
    await tester.runAsync(() async {
      final font = FontLoader(family)
        ..addFont(File('submodules/flutter/engine/src/flutter/txt/third_party/'
                'fonts/Roboto-Regular.ttf')
            .readAsBytes()
            .then(ByteData.sublistView));
      await font.load();
    });
    backend.frequencies = const [60, 230, 910, 3600, 14000];
    backend.levels.addAll({3: 0, 4: 0});
    outputs.add(const MusicOutput('speaker', 'Device speaker'));
    await show(tester,
        modal: true, width: 360, height: 672, fontFamily: family);
    await tester.tap(find.byTooltip('Equalizer'));
    await tester.pumpAndSettle();
    final bands = find.descendant(
        of: find.byType(MusicEqualizerControls), matching: find.byType(Slider));
    void expectBandsVisible() {
      final viewport =
          tester.getRect(find.byKey(const ValueKey('music-sound-scroll')));
      expect(bands.hitTestable(), findsNWidgets(5),
          reason: 'Last slider ${tester.getRect(bands.last)} in $viewport');
      for (var i = 0; i < 5; i++) {
        final row = tester.getRect(bands.at(i));
        expect(row.height, greaterThanOrEqualTo(kMinInteractiveDimension));
        expect(row.bottom, lessThanOrEqualTo(viewport.bottom));
      }
    }

    expectBandsVisible();
    for (final key in [
      'music-equalizer-enabled',
      'music-output-preset-save',
      'music-equalizer-bass',
      'music-equalizer-treble',
      'music-equalizer-reset',
    ]) {
      expect(find.byKey(ValueKey(key)).hitTestable(), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('music-equalizer-bass')));
    await tester.pumpAndSettle();
    expect(backend.levels.values, [4, 4, 0, 0, 0]);
    expectBandsVisible();
    tester.view.physicalSize = const Size(672, 320);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Equalizer'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(360, 672);
    await tester.pumpAndSettle();
    expectBandsVisible();
    expect(backend.levels.values, [4, 4, 0, 0, 0]);
    await tester.drag(bands.last, const Offset(36, 0));
    await tester.pumpAndSettle();
    expect(backend.levels[4], greaterThan(0));
    await tester.runAsync(controller.saveOutputPreset);
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('music-output-preset-forget')).hitTestable(),
        findsOneWidget);
    expectBandsVisible();
  });

  testWidgets(
      'Sound leaves manual scrolling and covered panels alone on resize',
      (tester) async {
    await show(tester, modal: true, width: 672, height: 360);
    final panel = find.byKey(const ValueKey('music-sound-scroll'));
    final bar = find.ancestor(of: panel, matching: find.byType(RawScrollbar));
    final position = tester.widget<RawScrollbar>(bar).controller!.position;
    await tester.tap(find.byTooltip('ReplayGain'));
    await tester.pumpAndSettle();
    final selected = position.pixels;
    final navigator = Navigator.of(tester.element(panel));
    unawaited(navigator
        .push<void>(MaterialPageRoute(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(672, 320);
    await tester.pumpAndSettle();
    expect(position.pixels, selected);
    navigator.pop();
    await tester.pumpAndSettle();

    await tester.drag(panel, const Offset(0, 120));
    await tester.pumpAndSettle();
    final manual = position.pixels;
    expect(manual, lessThan(selected));
    tester.view.physicalSize = const Size(672, 360);
    await tester.pumpAndSettle();
    expect(position.pixels, manual);
  });

  testWidgets('revealing a focused control supersedes the last Sound shortcut',
      (tester) async {
    await show(tester, modal: true, width: 360, height: 672);
    await tester.tap(find.byTooltip('Equalizer'));
    await tester.pumpAndSettle();
    final pitch = find.byKey(const ValueKey('playback-pitch-increase'));
    await tester.ensureVisible(pitch);
    await tester.pumpAndSettle();
    await tester.tap(pitch);
    await tester.pumpAndSettle();
    expect(player.requestedPitch, 1);
    expect(pitch.hitTestable(), findsOneWidget);
    expect(
        tester
            .widget<IconButton>(find.descendant(
                of: find.byTooltip('Equalizer'),
                matching: find.byType(IconButton)))
            .isSelected,
        isFalse);
  });

  testWidgets('Equalizer stays visible when the audio session arrives late',
      (tester) async {
    backend.currentSession = 0;
    backend.changes.add(0);
    await show(tester, modal: true, width: 360, height: 672);
    expect(controller.waiting, isTrue);
    await tester.tap(find.byTooltip('Equalizer'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      backend.replaceSession();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(controller.waiting, isFalse);
    expect(find.byKey(const ValueKey('music-equalizer-bass')).hitTestable(),
        findsOneWidget);
    expect(find.byType(Slider).last.hitTestable(), findsOneWidget);
  });

  testWidgets('an active equalizer drag survives the compact layout change',
      (tester) async {
    await controller.open();
    await controller.setEnabled(true);
    await show(tester, width: 360);
    final slider = find.byType(Slider).first;
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(50, 0));
    await tester.pump();
    tester.view.physicalSize = const Size(250, 900);
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(backend.levels[0], greaterThan(0));
    expect(tester.widget<Slider>(slider).value, backend.levels[0]);
  });

  testWidgets('disabling the equalizer during a drag discards unsaved gain',
      (tester) async {
    await controller.open();
    await controller.setEnabled(true);
    await show(tester);
    final slider = find.byType(Slider).first;
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, greaterThan(0));
    await tester.tap(find.byKey(const ValueKey('music-equalizer-enabled')));
    await tester.pumpAndSettle();
    expect(backend.enabled, isFalse);
    await drag.up();
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);
    expect(backend.levels[0], 0);
    expect(tester.widget<Slider>(slider).value, 0);
  });

  testWidgets('retired Sound shortcuts cannot act after dismissal',
      (tester) async {
    await show(tester, modal: true);
    final button = find.descendant(
        of: find.byTooltip('ReplayGain'), matching: find.byType(IconButton));
    final jump = tester.widget<IconButton>(button).onPressed!;
    Navigator.of(tester.element(button)).pop();
    await tester.pumpAndSettle();
    jump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Equalizer announces band gain and each adjustment in decibels',
      (tester) async {
    await controller.open();
    await controller.setEnabled(true);
    await show(tester);
    final band =
        tester.getSemantics(find.byType(Slider).first).getSemanticsData();
    expect(band.value, '+0 dB');
    expect(band.label, contains('60 Hz'));
    expect(band.decreasedValue, '-1 dB');
    expect(band.increasedValue, '+1 dB');
  });

  testWidgets('RTL places frequency and gain to the right of the slider',
      (tester) async {
    await controller.open();
    await show(tester, locale: const Locale('ar'), width: 360);
    final label = find.textContaining('Hz').first;
    final slider = find.byType(Slider).first;
    expect(Directionality.of(tester.element(label)), TextDirection.rtl);
    expect(tester.getRect(label).left,
        greaterThanOrEqualTo(tester.getRect(slider).right));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sound preset changes keep controls and scrolling stable',
      (tester) async {
    await show(tester, modal: true, width: 360, height: 672);
    final scroll = find.byKey(const ValueKey('music-sound-scroll'));
    final bass = find.byKey(const ValueKey('music-equalizer-bass'));
    final treble = find.byKey(const ValueKey('music-equalizer-treble'));
    await tester.tap(find.byTooltip('Equalizer'));
    await tester.pumpAndSettle();
    expect(bass.hitTestable(), findsOneWidget);
    expect(treble.hitTestable(), findsOneWidget);

    final write = Completer<void>();
    backend.pendingGain = write.future;
    final initial = tester.getRect(treble);
    await tester.tap(bass);
    await tester.pump();
    final applying = tester.getRect(treble);
    expect(
        find.byKey(const ValueKey('music-equalizer-loading')), findsOneWidget);
    write.complete();
    await tester.pumpAndSettle();
    expect(backend.levels[0], 4);
    expect(applying, initial);
    expect(tester.getRect(treble), initial);
    await tester.tap(treble);
    await tester.pumpAndSettle();
    expect(backend.levels[2], 4);

    await tester.drag(scroll, const Offset(0, -360));
    await tester.pumpAndSettle();
    final high = find.byType(Slider).last;
    expect(high.hitTestable(), findsOneWidget);
    await tester.drag(high, const Offset(-40, 0));
    await tester.pumpAndSettle();
    expect(backend.levels[2], lessThan(4));
    await tester.tap(find.byTooltip('Playback speed'));
    await tester.pumpAndSettle();
    final faster = find.byKey(const ValueKey('playback-speed-preset-1.5'));
    expect(faster.hitTestable(), findsOneWidget);
    await tester.tap(faster);
    await tester.pumpAndSettle();
    expect(player.requestedSpeed, 1.5);
    expect(faster.hitTestable(), findsOneWidget);
  });

  testWidgets('TV Sound D-pad moves between sliders without adjusting them',
      (tester) async {
    final previous = app_main.isTv;
    app_main.isTv = true;
    addTearDown(() => app_main.isTv = previous);
    await show(tester, modal: true, width: 960, height: 540);
    expect(find.byTooltip('Equalizer'), findsNothing);
    expect(find.textContaining('60 Hz ·'), findsOneWidget);
    FocusNode focusOf(Finder slider) => tester
        .widget<FocusableActionDetector>(find.descendant(
            of: slider, matching: find.byType(FocusableActionDetector)))
        .focusNode!;

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    final enabled = find.byKey(const ValueKey('music-equalizer-enabled'));
    final bands = find.descendant(
        of: find.byType(MusicEqualizerControls), matching: find.byType(Slider));
    final remaining = FocusManager.instance.rootScope.descendants.toSet();
    for (final target in [
      find.byKey(const ValueKey('music-playback-volume')),
      find.byKey(const ValueKey('playback-speed-slider')),
      find.byKey(const ValueKey('playback-pitch-slider')),
      enabled,
      bands.first,
      bands.at(1),
      bands.last,
    ]) {
      final focus = target == enabled
          ? Focus.of(tester.element(find.text('Equalizer')))
          : focusOf(target);
      while (!focus.hasFocus) {
        expect(remaining.remove(FocusManager.instance.primaryFocus), isTrue,
            reason: 'D-pad focus stopped before $target');
        await press(LogicalKeyboardKey.arrowDown);
      }
      expect(target.hitTestable(), findsOneWidget);
      if (target == enabled) {
        await press(LogicalKeyboardKey.select);
        expect(backend.enabled, isTrue);
      }
    }
    expect(settings.state.musicPlaybackVolume, 1);
    expect(player.requestedSpeed, isNull);
    expect(player.requestedPitch, isNull);
    expect(backend.levels, {0: 0, 1: 0, 2: 0});
    await press(LogicalKeyboardKey.arrowRight);
    expect(backend.levels[2], 1);
    await press(LogicalKeyboardKey.arrowUp);
    expect(focusOf(bands.at(1)).hasFocus, isTrue);
    expect(backend.levels[2], 1);
    await press(LogicalKeyboardKey.arrowLeft);
    expect(backend.levels[1], -1);
    await tap(tester, 'music-equalizer-bass');
    expect(backend.levels[0], 4);
  });

  testWidgets('Bass, Treble and Reset apply actual backend band values',
      (tester) async {
    await controller.open();
    await show(tester);
    await tap(tester, 'music-equalizer-bass');
    expect(backend.levels, {0: 4, 1: 0, 2: 0});
    expect(backend.enabled, isTrue);
    await tap(tester, 'music-equalizer-treble');
    expect(backend.levels, {0: 0, 1: 0, 2: 4});
    await tap(tester, 'music-equalizer-reset');
    expect(backend.levels, {0: 0, 1: 0, 2: 0});
    expect(backend.enabled, isFalse);
    expect(controller.failed, isFalse);
  });

  testWidgets('output presets restore EQ, ReplayGain and preamp together',
      (tester) async {
    const headphones = MusicOutput('headphones', 'Headphones');
    const saveKey = 'music-output-preset-save';
    const forgetKey = 'music-output-preset-forget';
    final defaults = MusicReplayGainPreferences(db.forProfile(db.profileId));
    await tester.runAsync(() => defaults.setMode(ReplayGainMode.track));
    await show(tester, fullSheet: true);
    expect(find.byKey(const ValueKey(saveKey)), findsNothing);

    Future<void> selectOutput(MusicOutput? output) async {
      await tester.runAsync(() async {
        outputs.add(output);
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
    }

    Future<void> tapStorage(String key) async {
      final target = find.byKey(ValueKey(key));
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(target);
        final timeout = Stopwatch()..start();
        while (controller.savingOutputPreset &&
            timeout.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });
      await tester.pumpAndSettle();
    }

    await selectOutput(headphones);
    expect(find.text('Audio output: Headphones'), findsOneWidget);
    await tap(tester, 'music-replaygain-album');
    await tap(tester, 'music-tagged-preamp-increase');
    await tap(tester, 'music-untagged-preamp-decrease');
    await tap(tester, 'music-equalizer-bass');
    await tapStorage(saveKey);
    expect(find.text('A preset is saved for this output.'), findsOneWidget);
    expect(defaults.mode, ReplayGainMode.track);
    expect(defaults.taggedPreampDb, 0);
    expect(defaults.untaggedPreampDb, 0);

    await selectOutput(null);
    expect(find.byKey(const ValueKey(saveKey)), findsNothing);
    expect(controller.replayGainMode, ReplayGainMode.track);
    expect(controller.musicTaggedPreampDb, 0);
    expect(controller.musicUntaggedPreampDb, 0);
    expect(backend.enabled, isFalse);

    await selectOutput(headphones);
    expect(controller.replayGainMode, ReplayGainMode.album);
    expect(controller.musicTaggedPreampDb, 1);
    expect(controller.musicUntaggedPreampDb, -1);
    expect(backend.levels, {0: 4, 1: 0, 2: 0});
    expect(backend.enabled, isTrue);
    await tapStorage(forgetKey);
    expect(find.byKey(const ValueKey(forgetKey)), findsNothing);
    expect(controller.replayGainMode, ReplayGainMode.album);
    expect(backend.enabled, isTrue);

    await selectOutput(null);
    await selectOutput(headphones);
    expect(controller.replayGainMode, ReplayGainMode.track);
    expect(controller.musicTaggedPreampDb, 0);
    expect(controller.musicUntaggedPreampDb, 0);
    expect(backend.enabled, isFalse);
  });

  testWidgets('native EQ failure keeps shared speed and pitch controls working',
      (tester) async {
    backend.failRead = true;
    await show(tester, fullSheet: true);
    expect(
        find.byKey(const ValueKey('music-equalizer-failure')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('playback-speed-increase')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('playback-pitch-increase')), findsOneWidget);
    await tap(tester, 'playback-speed-increase');
    expect(player.requestedSpeed, 1.05);
    await tap(tester, 'playback-pitch-increase');
    expect(player.requestedPitch, 1);
    expect(
        find.byKey(const ValueKey('music-equalizer-failure')), findsOneWidget);
  });

  testWidgets('Skip silence defaults off and saves changes in Music Sound',
      (tester) async {
    await show(tester, fullSheet: true);
    final toggle = find.byKey(const ValueKey('music-skip-silence'));
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(db.getSettings(musicSkipSilenceSettingName), isNull);
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();

    for (final enabled in [true, false]) {
      await tester.runAsync(() async {
        final saved = settings.stream
            .firstWhere((state) => state.musicSkipSilence == enabled);
        await tester.tap(toggle);
        await saved.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, enabled);
      expect(db.getSettings(musicSkipSilenceSettingName)?.value,
          enabled.toString());
    }
  });

  testWidgets('waiting for an audio session does not hide speed and pitch',
      (tester) async {
    backend.currentSession = 0;
    backend.changes.add(0);
    await show(tester, fullSheet: true);
    expect(controller.waiting, isTrue);
    await tap(tester, 'playback-speed-increase');
    await tap(tester, 'playback-pitch-increase');
    expect(player.requestedSpeed, 1.05);
    expect(player.requestedPitch, 1);
    final equalizer = find.byKey(const ValueKey('music-equalizer-enabled'));
    expect(tester.widget<SwitchListTile>(equalizer).onChanged, isNull);
  });

  test(
    'ReplayGain preferences are profile scoped and sanitize stored values',
    () async {
      final firstId = db.profileId;
      final first = MusicReplayGainPreferences(db.forProfile(firstId));
      final second = await db.createProfile('Other listener');
      final secondDb = db.forProfile(second.id);
      final secondPreferences = MusicReplayGainPreferences(secondDb);
      await db.useProfile(second.id);
      try {
        await first.setMode(ReplayGainMode.album);
        await first.setTaggedPreampDb(-80);
        await first.setUntaggedPreampDb(80);
        await secondDb.saveSetting(
          SettingsValue(musicReplayGainModeSettingName, 'unknown'),
        );
        await secondDb.saveSetting(
          SettingsValue(musicPreampSettingName, 'NaN'),
        );
        expect(first.mode, ReplayGainMode.album);
        expect(first.taggedPreampDb, minimumMusicPreampDb);
        expect(first.untaggedPreampDb, maximumMusicPreampDb);
        expect(secondPreferences.mode, ReplayGainMode.off);
        expect(secondPreferences.taggedPreampDb, 0);
        expect(secondPreferences.untaggedPreampDb, 0);
      } finally {
        await db.useProfile(firstId);
      }
    },
  );

  testWidgets(
    'Both preamps inherit the old level and can be edited from Sound',
    (tester) async {
      backend.failRead = true;
      final profile = db.forProfile(db.profileId);
      final preferences = MusicReplayGainPreferences(profile);
      await tester.runAsync(() => profile.saveSetting(
            SettingsValue(musicPreampSettingName, '-4'),
          ));
      await show(tester, fullSheet: true, width: 320, scale: 2.5);
      final off = find.byKey(const ValueKey('music-replaygain-off'));
      final album = find.byKey(const ValueKey('music-replaygain-album'));
      expect(tester.widget<ChoiceChip>(off).selected, isTrue);
      expect(preferences.taggedPreampDb, -4);
      expect(preferences.untaggedPreampDb, -4);
      expect(find.text('-4 dB'), findsNWidgets(2));

      Future<void> save(String key, bool Function() saved) async {
        final control = find.byKey(ValueKey(key));
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(control);
          final timeout = Stopwatch()..start();
          while (!saved() && timeout.elapsed < const Duration(seconds: 2)) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          expect(saved(), isTrue);
        });
        await tester.pumpAndSettle();
      }

      await save('music-replaygain-album',
          () => preferences.mode == ReplayGainMode.album);
      expect(tester.widget<ChoiceChip>(album).selected, isTrue);

      await save('music-replaygain-contextual',
          () => preferences.mode == ReplayGainMode.contextual);
      expect(
          tester
              .widget<ChoiceChip>(
                  find.byKey(const ValueKey('music-replaygain-contextual')))
              .selected,
          isTrue);
      await save('music-tagged-preamp-increase',
          () => preferences.taggedPreampDb == -3);
      expect(preferences.untaggedPreampDb, -4);
      expect(find.text('-3 dB'), findsOneWidget);
      expect(find.text('-4 dB'), findsOneWidget);

      await save('music-untagged-preamp-decrease',
          () => preferences.untaggedPreampDb == -5);
      final reloaded = MusicReplayGainPreferences(db.forProfile(db.profileId));
      expect(reloaded.taggedPreampDb, -3);
      expect(reloaded.untaggedPreampDb, -5);
      expect(profile.getSettings(musicPreampSettingName)?.value, '-4');
      expect(find.text('-5 dB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Music volume is adjustable and saved with the profile',
      (tester) async {
    await show(tester, fullSheet: true);
    final slider = find.byKey(const ValueKey('music-playback-volume'));
    expect(tester.widget<Slider>(slider).value, 1);
    await tester.runAsync(() async {
      final saved = settings.stream
          .firstWhere((state) => state.musicPlaybackVolume == 0.35)
          .timeout(const Duration(seconds: 5));
      tester.widget<Slider>(slider).onChanged!(0.35);
      await saved;
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).value, 0.35);
    expect(SettingsState.init().musicPlaybackVolume, 0.35);
  });

  testWidgets('held band drag cannot change a replacement audio session',
      (tester) async {
    await controller.open();
    await controller.setEnabled(true);
    await show(tester);
    final slider = find.byType(Slider).first;
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(70, 0));
    await tester.pump();
    await tester.runAsync(() async {
      backend.replaceSession();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    backend.writes.clear();
    await drag.up();
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);
    expect(backend.levels, {0: 0, 1: 0, 2: 0});
  });

  testWidgets('partial preset failure keeps Disable and Reset available',
      (tester) async {
    await controller.open();
    await controller.bass();
    await show(tester);
    backend
      ..failBand = 1
      ..failDisable = true;
    await tap(tester, 'music-equalizer-treble');
    expect(controller.failed, isTrue);
    expect(backend.enabled, isTrue);
    final toggle = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('music-equalizer-enabled')));
    expect(toggle.onChanged, isNotNull);
    final reset = tester.widget<TextButton>(
        find.byKey(const ValueKey('music-equalizer-reset')));
    expect(reset.onPressed, isNotNull);
    backend
      ..failBand = null
      ..failDisable = false;
    await tap(tester, 'music-equalizer-enabled');
    expect(backend.enabled, isFalse);
    await tap(tester, 'music-equalizer-reset');
    expect(backend.levels, {0: 0, 1: 0, 2: 0});
    expect(controller.failed, isFalse);
  });

  testWidgets('fractional device gain ranges remain operable', (tester) async {
    backend
      ..minimum = -0.1
      ..maximum = 0.1;
    await controller.open();
    await show(tester);
    await tap(tester, 'music-equalizer-bass');
    expect(backend.levels[0], 0.1);
    expect(tester.takeException(), isNull);
    for (final slider in tester.widgetList<Slider>(find.byType(Slider))) {
      expect(slider.divisions, greaterThan(0));
    }
    await tap(tester, 'music-equalizer-reset');
    expect(backend.levels.values, everyElement(0));
  });

  testWidgets('narrow large-text sound controls remain reachable',
      (tester) async {
    await controller.open();
    await show(tester, width: 320, scale: 2.5);
    expect(find.textContaining('60 Hz ·'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tap(tester, 'music-equalizer-treble');
    await tester.ensureVisible(find.byType(Slider).last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(backend.levels[2], 4);
    await tap(tester, 'music-equalizer-reset');
    expect(backend.enabled, isFalse);
  });
}
