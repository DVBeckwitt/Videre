import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_globals;
import 'package:clipious/music/models/replay_gain.dart';
import 'package:clipious/music/models/song_transition.dart';
import 'package:clipious/music/services/music_community_cover_preferences.dart';
import 'package:clipious/music/services/music_lyrics_preferences.dart';
import 'package:clipious/music/views/components/music_replay_gain_controls.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/dislike_server_dialog.dart';
import 'package:clipious/settings/views/screens/appearance.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/settings/views/screens/notifications.dart';
import 'package:clipious/settings/views/screens/dearrow.dart';
import 'package:clipious/settings/views/screens/instances.dart';
import 'package:clipious/settings/views/screens/search_history_settings.dart';
import 'package:clipious/settings/views/screens/video_player.dart';
import 'package:clipious/settings/views/tv/screens/settings.dart'
    show AdjustmentSettingTile;
import 'package:clipious/utils/backup.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_app_cubit.dart';
import '../../test_player_cubit.dart';
import '../../test_settings_cubit.dart';

class _NotificationSettings extends TestSettingsCubit {
  _NotificationSettings(super.initialState, super.appCubit);
  final writes = <int>[];

  @override
  Future<void> setBackgroundCheckFrequency(int hours) async {
    writes.add(hours);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const query = 'volume normalization';
  const artworkSwipe = 'Swipe artwork to change songs';
  final entry = find.byKey(const ValueKey('open-settings-search'));
  final input = find.byKey(const ValueKey('settings-search-input'));
  final musicEntry = find.byKey(const ValueKey('open-music-settings'));
  Finder musicGroup(String name) =>
      find.byKey(ValueKey('music-settings-group-$name'));
  final playbackGroup = musicGroup('playbackAndSound');
  final appearanceGroup = musicGroup('playerAppearance');
  final libraryGroup = musicGroup('libraryAndPrivacy');
  final downloadsGroup = musicGroup('downloadsAndStorage');
  const qualityId = 'music-streaming-quality-setting';
  final qualitySetting = find.byKey(const ValueKey(qualityId));
  const durationId = 'music-transition-duration-setting';
  final durationSetting = find.byKey(const ValueKey(durationId));
  const downloadFormatId = 'music-download-format-setting';
  final downloadFormatSetting = find.byKey(const ValueKey(downloadFormatId));
  const musicInstanceId = 'music-instance-setting';
  const downloadsInstanceId = 'music-downloads-instance-setting';
  final musicInstance = find.byKey(const ValueKey(musicInstanceId));
  final downloadsInstance = find.byKey(const ValueKey(downloadsInstanceId));
  Finder searchResult(String settingId) =>
      find.byKey(ValueKey('settings-search-result-$settingId'));
  final result = find
      .byKey(const ValueKey('settings-search-result-music-replaygain-setting'));
  final artworkSwipeResult = find.byKey(
      const ValueKey('settings-search-result-music-artwork-swipe-setting'));
  final offChip = find.byKey(const ValueKey('music-replaygain-off'));
  final trackChip = find.byKey(const ValueKey('music-replaygain-track'));
  final musicSponsorBlock =
      find.byKey(const ValueKey('music-sponsorblock-settings'));
  final videoSponsorBlock =
      find.byKey(const ValueKey('video-sponsorblock-settings'));
  final sponsorBlockResult = find
      .byKey(const ValueKey('settings-search-result-sponsorblock-settings'));
  final instances = find.byKey(const ValueKey('open-instances-settings'));
  final instancesResult =
      find.byKey(const ValueKey('settings-search-result-instances'));
  const sponsorPreference = 'sponsor-block-sponsor';
  final sponsorCategory = find.byKey(const ValueKey(sponsorPreference));
  final sponsorService = find.byKey(const ValueKey(useSponsorBlockSettingName));

  late bool previousTv;
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late TestPlayerCubit player;

  setUp(() async {
    previousTv = app_globals.isTv;
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
  });

  tearDown(() async {
    await settings.close();
    await app.close();
    await db.close();
    app_globals.isTv = previousTv;
  });

  Future<void> mountSettings(
    WidgetTester tester, {
    bool television = false,
    Locale locale = const Locale('en'),
    Size? size,
    TextScaler textScaler = TextScaler.noScaling,
  }) async {
    app_globals.isTv = television;
    player = (await tester.runAsync(
      () async => TestPlayerCubit(PlayerState.init(null), settings),
    ))!;
    addTearDown(player.close);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize =
        size ?? (television ? const Size(1280, 720) : const Size(390, 844));
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final router = RootStackRouter.build(routes: [
      AutoRoute(
        page: television ? TVSettingsRoute.page : SettingsRoute.page,
        path: '/',
      ),
      AutoRoute(page: TvTextFieldRoute.page),
      AutoRoute(page: BrowsingSettingsRoute.page),
      AutoRoute(page: VideoPlayerSettingsRoute.page),
      AutoRoute(page: SponsorBlockSettingsRoute.page),
      AutoRoute(page: TvSponsorBlockSettingsRoute.page),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp.router(
        routerConfig: router.config(),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  bool hasPrimaryFocus(WidgetTester tester, Finder target) {
    final element = tester.element(target);
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == element) return true;
    var inside = false;
    context?.visitAncestorElements((ancestor) {
      inside = ancestor == element;
      return !inside;
    });
    return inside;
  }

  Finder switchFor(Finder row) =>
      find.descendant(of: row, matching: find.byType(Switch));

  Record switchLayout(WidgetTester tester, Finder row, IconData icon,
      Finder title, Finder subtitle) {
    final rtl = Directionality.of(tester.element(row)) == TextDirection.rtl;
    double start(Finder text) =>
        rtl ? tester.getTopRight(text).dx : tester.getTopLeft(text).dx;
    return (
      icon: tester.getCenter(find.byIcon(icon)).dx,
      title: start(title),
      subtitle: start(subtitle),
      titleSize: DefaultTextStyle.of(tester.element(title)).style.fontSize,
      subtitleSize:
          DefaultTextStyle.of(tester.element(subtitle)).style.fontSize,
      toggle: tester.getCenter(switchFor(row)).dx,
    );
  }

  Future<void> submitTvQuery(WidgetTester tester, String text) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  Future<void> scrollTo(WidgetTester tester, Finder target,
      {double delta = 400}) async {
    await tester.scrollUntilVisible(target, delta,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }

  Future<void> settleInstances(WidgetTester tester) async {
    // Let the database finish loading before checking the activity rows.
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final television in [false, true]) {
    testWidgets('settings voice search filters and clears (TV $television)',
        (tester) async {
      const channel = MethodChannel('videre/music_voice_search');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isAvailable') return true;
        expect(call.method, 'recognize');
        return query;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await mountSettings(tester, television: television);
      if (television) {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(entry);
      }
      await tester.pumpAndSettle();
      final mic = find.byTooltip('Search by voice');
      Future<void> select() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
      }

      if (television) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(hasPrimaryFocus(tester, mic), isTrue);
        await select();
        final cancel = find.widgetWithText(TextButton, 'Cancel');
        expect(hasPrimaryFocus(tester, cancel), isTrue);
        await select();
        expect(cancel, findsNothing);
        expect(hasPrimaryFocus(tester, mic), isTrue);
        expect(find.byType(TextField), findsNothing);
        await select();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        final start = find.widgetWithText(FilledButton, 'Use microphone');
        expect(hasPrimaryFocus(tester, start), isTrue);
        await select();
        expect(find.byType(TextField), findsNothing);
      } else {
        await tester.tap(mic);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Use microphone'));
      }
      await tester.pumpAndSettle();
      expect(result, findsOneWidget);
      expect(find.text(query), findsOneWidget);
      await tester.tap(find.byIcon(Icons.clear));
      await tester.pumpAndSettle();
      expect(result, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (size, scale) in [
    (const Size(360, 640), 1.0),
    (const Size(640, 320), 1.6)
  ]) {
    testWidgets(
        'notification settings reach both saved tabs by touch ($size, $scale)',
        (tester) async {
      final temp = (await tester
          .runAsync(() => Directory.systemTemp.createTemp('videre-notif24-')))!;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(paths, null);
        await temp.delete(recursive: true);
      });
      await tester.runAsync(() async {
        for (var i = 0; i < 12; i++) {
          await fileDb.upsertChannelNotification(
              ChannelNotification('id$i', 'Channel $i', '', 0));
        }
        await fileDb.upsertPlaylistNotification(
            PlaylistNotification('favorite', 1, 0, 'Saved playlist'));
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final interval = size.width > size.height ? '48' : '1';
      final notifications = _NotificationSettings(
          settings.state.copyWith(settings: {
            backgroundNotificationsSettingName:
                SettingsValue(backgroundNotificationsSettingName, 'true'),
            backgroundCheckFrequency:
                SettingsValue(backgroundCheckFrequency, interval),
          }),
          app);
      addTearDown(notifications.close);
      await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
        value: notifications,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: const NotificationSettingsScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final locals = AppLocalizations.of(
          tester.element(find.byType(NotificationSettingsScreen)))!;
      final playlistTab = find.text(locals.playlists);
      final channelsTab = find.text(locals.channels);
      final slider = find.byType(Slider);
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      expect(find.text(locals.notificationFrequencySliderLabel(interval)),
          findsOneWidget);
      final bounds = tester.getRect(slider);
      final touch =
          await tester.startGesture(bounds.centerLeft + const Offset(40, 0));
      for (final fraction in [.35, .5, .65, .8]) {
        await touch
            .moveTo(bounds.centerLeft + Offset(bounds.width * fraction, 0));
        await tester.pump();
      }
      await touch.up();
      await tester.pumpAndSettle();
      expect(notifications.writes, hasLength(1));
      expect(notifications.writes.single, inInclusiveRange(15, 24));
      expect(tester.widget<Slider>(slider).value, notifications.writes.single);
      // Pull the settings header above the viewport to reveal the tab lists.
      for (var i = 0; i < 4; i++) {
        await tester.dragFrom(
            Offset(36, size.height - 20), const Offset(0, -180));
        await tester.pumpAndSettle();
      }
      expect(playlistTab.hitTestable(), findsOneWidget);
      await tester.tap(playlistTab);
      await tester.pumpAndSettle();
      Future<void> waitForRow(String text) async {
        for (var i = 0;
            i < 60 && find.text(text).hitTestable().evaluate().isEmpty;
            i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        expect(find.text(text).hitTestable(), findsOneWidget);
      }

      await waitForRow('Saved playlist');
      await tester.tap(channelsTab);
      await tester.pumpAndSettle();
      await waitForRow('Channel 0');
      for (var i = 0;
          i < 6 && find.text('Channel 11').hitTestable().evaluate().isEmpty;
          i++) {
        await tester.dragFrom(
            Offset(60, size.height - 45), const Offset(0, -180));
        await tester.pumpAndSettle();
      }
      expect(find.text('Channel 11').hitTestable(), findsOneWidget);
      await tester.drag(find.byType(TabBarView), Offset(-size.width, 0));
      await tester.pumpAndSettle();
      await waitForRow('Saved playlist');
      await tester.tap(channelsTab);
      await tester.pumpAndSettle();
      expect(find.text('Channel 11').hitTestable(), findsOneWidget);
      await tester.runAsync(() => notifications.saveSetting(
          SettingsValue(backgroundNotificationsSettingName, 'false')));
      await tester.pumpAndSettle();
      for (var i = 0; i < 14 && slider.hitTestable().evaluate().isEmpty; i++) {
        await tester.dragFrom(
            Offset(36, size.height - 72), const Offset(0, 140));
        await tester.pumpAndSettle();
      }
      expect(slider.hitTestable(), findsOneWidget);
      expect(tester.widget<Slider>(slider).onChanged, isNull);
      expect(tester.widget<Slider>(slider).onChangeEnd, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'phone theme brightness groups the saved mode and accepts arrow keys',
      (tester) async {
    await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
      value: settings,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AppearanceSettingsScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(AppearanceSettingsScreen));
    final locals = AppLocalizations.of(context)!;
    await tester.tap(find.text(locals.themeBrightness));
    await tester.pumpAndSettle();
    final group = find.byType(RadioGroup<ThemeMode>);
    expect(tester.widget<RadioGroup<ThemeMode>>(group).groupValue,
        ThemeMode.system);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.byType(SimpleDialog), findsNothing);
    expect(settings.state.themeMode, ThemeMode.light);
    expect(find.text(locals.themeLight), findsOneWidget);
  });

  testWidgets(
      'phone browsing settings confirm DeArrow before enabling thumbnails',
      (tester) async {
    await tester.runAsync(() async => await settings.setDearrow(false));
    await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
      value: settings,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: DeArrowSettingsScreen(),
      ),
    ));
    await tester.pumpAndSettle();
    final locals = AppLocalizations.of(
        tester.element(find.byType(DeArrowSettingsScreen)))!;
    await tester.tap(find.text('DeArrow'));
    await tester.pumpAndSettle();
    expect(find.text(locals.deArrowWarning), findsOneWidget);
    await tester.tap(find.text(locals.cancel));
    await tester.pumpAndSettle();
    expect(settings.state.dearrow, isFalse);
    await tester.tap(find.text('DeArrow'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(locals.ok));
    await tester.pumpAndSettle();
    await settleInstances(tester);
    expect(settings.state.dearrow, isTrue);
  });

  for (final tv in [false, true]) {
    testWidgets(
        'dislike server validates the URL and saves a base path (TV: $tv)',
        (tester) async {
      await mountSettings(tester, television: tv);
      final context = tester.element(entry);
      final locals = AppLocalizations.of(context)!;
      void open() => showDislikeServerDialog(context, television: tv);
      Future<void> save() async {
        final button = find.text(tv ? locals.save : locals.add).last;
        if (tv) {
          Focus.of(tester.element(button)).requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(button);
        }
        await tester.pumpAndSettle();
      }

      open();
      await tester.pumpAndSettle();
      final field = find.byType(TextField).last;
      for (final value in [
        'server',
        'https://',
        'https://bad host',
        'https://server.example/?x=y'
      ]) {
        await tester.enterText(field, value);
        await save();
        expect(find.text(locals.returnYoutubeUrlValidation), findsOneWidget);
        expect(settings.state.returnYoutubeDislikeUrl, isEmpty);
      }
      await tester.enterText(field, '  https://server.example/prefix  ');
      await save();
      await settleInstances(tester);
      expect(settings.state.returnYoutubeDislikeUrl,
          'https://server.example/prefix/');
      open();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text,
          'https://server.example/prefix/');
      await tester.enterText(field, ' ');
      await save();
      await settleInstances(tester);
      expect(settings.state.returnYoutubeDislikeUrl, isEmpty);
    });
  }

  testWidgets(
      'active tab refresh can be disabled from Browsing settings search',
      (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'refresh active tab');
    await tester.pumpAndSettle();
    await tester.tap(searchResult('refresh-on-active-tab-tap'));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey('refresh-on-active-tab-tap'));
    expect(find.text('Browsing'), findsOneWidget);
    expect(tester.widget<Switch>(switchFor(toggle)).value, isTrue);
    expect(hasPrimaryFocus(tester, toggle), isTrue);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => !state.refreshOnActiveTabTap);
      await tester.tap(toggle);
      await saved.timeout(const Duration(seconds: 1));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(switchFor(toggle)).value, isFalse);
    expect(SettingsState.init().refreshOnActiveTabTap, isFalse);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Browsing'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(switchFor(toggle)).value, isFalse);
  });

  testWidgets('subscription groups can be shown again from settings search',
      (tester) async {
    await mountSettings(tester);
    await tester.runAsync(() => settings.setShowSubscriptionGroups(false));
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'subscription groups');
    await tester.pumpAndSettle();
    await tester.tap(searchResult('show-subscription-groups'));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey('show-subscription-groups'));
    expect(find.text('Browsing'), findsOneWidget);
    expect(toggle.hitTestable(), findsOneWidget);
    expect(hasPrimaryFocus(tester, toggle), isTrue);
    expect(tester.widget<Switch>(switchFor(toggle)).value, isFalse);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => state.showSubscriptionGroups);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await saved.timeout(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(switchFor(toggle)).value, isTrue);
    expect(SettingsState.init().showSubscriptionGroups, isTrue);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => !state.showSubscriptionGroups);
      await tester.tap(toggle);
      await saved.timeout(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(switchFor(toggle)).value, isFalse);
    expect(SettingsState.init().showSubscriptionGroups, isFalse);
  });

  testWidgets(
      'RSS routing can be restored to Podcasts only from settings search',
      (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'RSS');
    await tester.pumpAndSettle();
    const id = 'route-rss-by-media-type';
    await tester.tap(searchResult(id));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey(id));
    expect(hasPrimaryFocus(tester, toggle), isTrue);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.runAsync(() async {
      final changed = settings.stream.firstWhere((s) => !s.routeRssByMediaType);
      await tester.tap(toggle);
      await changed.timeout(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(SettingsState.init().routeRssByMediaType, isFalse);
  });

  testWidgets('rewind search opens the left-side hold options', (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'rewind');
    await tester.pumpAndSettle();

    final rewind = searchResult('video-left-hold');
    expect(rewind, findsOneWidget);
    await tester.tap(rewind);
    await tester.pumpAndSettle();
    final defaultOption =
        find.byKey(const ValueKey('video-left-hold-rewind2x'));
    expect(defaultOption, findsOneWidget);
    expect(tester.widget<ListTile>(defaultOption).selected, isTrue);
    expect(hasPrimaryFocus(tester, defaultOption), isTrue);
  });

  testWidgets('settings search can turn off audio while rewinding',
      (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'audio while rewinding');
    await tester.pumpAndSettle();
    await tester.tap(searchResult('video-rewind-audio'));
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey('video-rewind-audio'));
    expect(toggle.hitTestable(), findsOneWidget);
    expect(hasPrimaryFocus(tester, toggle), isTrue);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => !state.videoRewindAudio);
      await tester.tap(toggle);
      await saved.timeout(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(SettingsState.init().videoRewindAudio, isFalse);
  });

  testWidgets('phone opens Instances from Settings and from the backup alias',
      (tester) async {
    await mountSettings(tester);
    await scrollTo(tester, instances);
    await tester.tap(instances);
    await settleInstances(tester);
    expect(
        tester.widget<InstancesScreen>(find.byType(InstancesScreen)).television,
        isFalse);
    expect(find.text('Video playback'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'backup');
    await tester.pumpAndSettle();
    expect(instancesResult, findsOneWidget);
    await tester.tap(instancesResult);
    await settleInstances(tester);
    expect(find.byType(InstancesScreen), findsOneWidget);
    expect(find.text('Video playback'), findsOneWidget);
  });

  testWidgets('search opens Playback recovery for alternate backend attempts',
      (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'alternate backend');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(
        const ValueKey('settings-search-result-instances-playback-recovery')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('playback-backend-retries-setting')),
        findsOneWidget);
  });

  testWidgets('TV finds Instances under Manage servers and restores focus',
      (tester) async {
    await mountSettings(tester, television: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await submitTvQuery(tester, 'Manage servers');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, instancesResult), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await settleInstances(tester);
    expect(
        tester.widget<InstancesScreen>(find.byType(InstancesScreen)).television,
        isTrue);
    expect(find.text('Video playback'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, instancesResult), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  Future<void> tapAndSettle(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final tv in [false, true]) {
    testWidgets('Watch suggestion search changes only suggestions (TV $tv)',
        (tester) async {
      await mountSettings(tester, television: tv);
      expect(settings.state.showSuggestedVideos, isTrue);
      await tester.runAsync(() => settings.setPlayRecommendedNext(true));
      const query = 'hide recommended videos';
      final result = searchResult(hideSuggestedVideosSettingName);
      if (tv) {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        await submitTvQuery(tester, query);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(hasPrimaryFocus(tester, result), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
      } else {
        await tapAndSettle(tester, entry);
        await tester.enterText(input, query);
        await tester.pumpAndSettle();
        await tapAndSettle(tester, result);
      }
      final toggle = find.byKey(const ValueKey(hideSuggestedVideosSettingName));
      expect(hasPrimaryFocus(tester, toggle), isTrue);
      await tester.runAsync(() async {
        final saved =
            settings.stream.firstWhere((state) => state.hideSuggestedVideos);
        if (tv) {
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(toggle);
        }
        await saved.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      final saved = SettingsState.init();
      expect(saved.showSuggestedVideos, isFalse);
      expect(saved.distractionFreeMode, isFalse);
      expect(saved.hideCommentsByDefault, isFalse);
      expect(saved.playRecommendedNext, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('Browsing explains when distraction free mode hides suggestions',
      (tester) async {
    await mountSettings(tester,
        size: const Size(360, 640), textScaler: TextScaler.linear(1.6));
    await tester.runAsync(() => settings.setDistractionFreeMode(true));
    await tapAndSettle(tester, find.text('Browsing'));
    final row = find.byKey(const ValueKey(hideSuggestedVideosSettingName));
    final toggle = find.descendant(of: row, matching: find.byType(Switch));
    await scrollTo(tester, toggle);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    expect(
        find.textContaining('Turn off Distraction free mode'), findsOneWidget);
    expect(settings.state.hideSuggestedVideos, isFalse);
    await tester.runAsync(() => settings.setDistractionFreeMode(false));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await scrollTo(tester, toggle);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => state.hideSuggestedVideos);
      await tester.tap(toggle);
      await saved.timeout(const Duration(seconds: 5));
      await settings.setDistractionFreeMode(true);
      await settings.setDistractionFreeMode(false);
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(SettingsState.init().hideSuggestedVideos, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> remote(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  testWidgets('TV can unlock and hide suggestions without losing focus',
      (tester) async {
    await mountSettings(tester, television: true);
    await tester.runAsync(() => settings.setDistractionFreeMode(true));
    await remote(tester, LogicalKeyboardKey.select);
    await submitTvQuery(tester, 'hide suggestions');
    await remote(tester, LogicalKeyboardKey.arrowDown);
    expect(
        hasPrimaryFocus(tester, searchResult(hideSuggestedVideosSettingName)),
        isTrue);
    await remote(tester, LogicalKeyboardKey.select);
    final master = find.widgetWithText(SwitchListTile, 'Distraction free mode');
    expect(hasPrimaryFocus(tester, master), isTrue);
    await tester.runAsync(() async {
      final saved = settings.stream.firstWhere((s) => !s.distractionFreeMode);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, master), isTrue);
    await remote(tester, LogicalKeyboardKey.arrowDown);
    final toggle = find.byKey(const ValueKey(hideSuggestedVideosSettingName));
    expect(hasPrimaryFocus(tester, toggle), isTrue);
    await tester.runAsync(() async {
      final saved = settings.stream.firstWhere((s) => s.hideSuggestedVideos);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(settings.state.showSuggestedVideos, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  Future<void> moveFocusTo(
    WidgetTester tester,
    Finder target, {
    LogicalKeyboardKey direction = LogicalKeyboardKey.arrowDown,
  }) async {
    for (var step = 0; step < 60; step++) {
      if (target.evaluate().isNotEmpty && hasPrimaryFocus(tester, target)) {
        return;
      }
      await remote(tester, direction);
    }
    expect(target, findsOneWidget);
    expect(hasPrimaryFocus(tester, target), isTrue);
  }

  testWidgets('TV settings select changes suggestions once and keeps focus',
      (tester) async {
    await mountSettings(tester, television: true);
    final row = find.byKey(const ValueKey(hideSuggestedVideosSettingName));
    await moveFocusTo(tester, row);
    await remote(tester, LogicalKeyboardKey.arrowRight);
    expect(hasPrimaryFocus(tester, row), isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(settings.state.hideSuggestedVideos, isFalse);
    await tester.runAsync(() async {
      final saved = settings.stream.firstWhere((s) => s.hideSuggestedVideos);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(settings.state.hideSuggestedVideos, isTrue);
    expect(hasPrimaryFocus(tester, row), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'phone settings expose only available size, skip and history steps',
      (tester) async {
    app_globals.isTv = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() async {
      await settings.setSubtitleSize(200);
      await settings.setSkipStep(5);
      await settings.setUseSearchHistory(false);
    });
    Future<void> show(Widget page) async {
      await tester.pumpWidget(BlocProvider<SettingsCubit>.value(
          value: settings,
          child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: page)));
      await tester.pumpAndSettle();
    }

    Future<void> check(String text, bool decrease, bool increase) async {
      final target = find.text(text);
      await scrollTo(tester, target, delta: 260);
      await Scrollable.ensureVisible(tester.element(target), alignment: .5);
      await tester.pumpAndSettle();
      final row = find.ancestor(of: target, matching: find.byType(Row)).first;
      final buttons =
          find.descendant(of: row, matching: find.byType(IconButton));
      expect(buttons, findsNWidgets(2));
      expect(
          tester.widget<IconButton>(buttons.first).onPressed != null, decrease);
      expect(
          tester.widget<IconButton>(buttons.last).onPressed != null, increase);
      if (decrease || increase) {
        await tester.tap(decrease ? buttons.first : buttons.last);
        await settleInstances(tester);
      }
    }

    await show(const VideoPlayerSettingsScreen());
    await check('5', false, true);
    expect(settings.state.skipStep, 10);
    await check('200', true, false);
    expect(settings.state.subtitleSize, 199);
    await show(const SearchHistorySettingsScreen());
    await check('12', false, false);
    await tester.runAsync(() async {
      await settings.setUseSearchHistory(true);
      await settings.setHistoryLimit(30);
    });
    await tester.pumpAndSettle();
    await check('30', true, false);
    expect(settings.state.searchHistoryLimit, 29);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV skip and subtitle rows keep focus during adjustments',
      (tester) async {
    await mountSettings(tester, television: true);
    final locals = AppLocalizations.of(tester.element(entry))!;
    for (final (title, before, after) in [
      (locals.skipStep, 10, 15),
      (locals.subtitleFontSize, 14, 15),
    ]) {
      final row = find.widgetWithText(AdjustmentSettingTile, title);
      await moveFocusTo(tester, row);
      for (final (key, value) in [
        (LogicalKeyboardKey.arrowRight, after),
        (LogicalKeyboardKey.arrowLeft, before),
      ]) {
        await remote(tester, key);
        await settleInstances(tester);
        expect(hasPrimaryFocus(tester, row), isTrue);
        expect(find.descendant(of: row, matching: find.text('$value')),
            findsOneWidget);
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('TV subscription groups setting toggles with Select',
      (tester) async {
    await mountSettings(tester, television: true);
    final row = find.byKey(const ValueKey('show-subscription-groups'));
    final toggle = find.descendant(of: row, matching: find.byType(Switch));
    await moveFocusTo(tester, row);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => !state.showSubscriptionGroups);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await saved.timeout(const Duration(seconds: 2));
    });
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, row), isTrue);
    expect(tester.widget<Switch>(toggle).value, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  Future<void> openMusic(WidgetTester tester) async {
    await scrollTo(tester, musicEntry);
    await tapAndSettle(tester, musicEntry);
  }

  testWidgets('phone Music and search share the saved streaming quality',
      (tester) async {
    final otherDb = await tester.runAsync(() async {
      final other = db.forProfile((await db.createProfile('Other person')).id);
      await other.saveSetting(SettingsValue(musicStreamingQualitySettingName,
          MusicStreamingQuality.highest.name));
      return other;
    });
    await mountSettings(tester);
    expect(qualitySetting, findsNothing);
    await openMusic(tester);
    await moveFocusTo(tester, playbackGroup, direction: LogicalKeyboardKey.tab);
    await remote(tester, LogicalKeyboardKey.enter);
    final locals = AppLocalizations.of(tester.element(qualitySetting))!;
    final auto = find.descendant(
        of: qualitySetting, matching: find.text(locals.musicAudioQualityAuto));
    expect(auto, findsOneWidget);
    expect(playbackGroup, findsNothing);

    await tapAndSettle(tester, qualitySetting);
    await tapAndSettle(tester,
        find.byKey(const ValueKey('music-streaming-quality-dataSaver')));
    for (var turn = 0;
        turn < 100 &&
            settings.state.musicStreamingQuality !=
                MusicStreamingQuality.dataSaver;
        turn++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(
        db.getSettings(musicStreamingQualitySettingName)?.value, 'dataSaver');
    expect(otherDb!.getSettings(musicStreamingQualitySettingName)?.value,
        'highest');

    await back(tester);
    expect(playbackGroup.hitTestable(), findsOneWidget);
    await back(tester);
    await scrollTo(tester, entry, delta: -400);
    await tapAndSettle(tester, entry);
    final qualityQuery =
        '${locals.ytMusicSettings} ${locals.musicStreamingQualitySetting}';
    await tester.enterText(input, qualityQuery);
    await tester.pumpAndSettle();
    final qualityResult = searchResult(qualityId);
    await tapAndSettle(tester, qualityResult);
    expect(hasPrimaryFocus(tester, qualitySetting), isTrue);
    expect(qualitySetting.hitTestable(), findsOneWidget);
    expect(
        find.descendant(
            of: qualitySetting,
            matching: find.text(locals.musicAudioQualityDataSaver)),
        findsOneWidget);
    await back(tester);
    expect(qualityResult.hitTestable(), findsOneWidget);
    expect(hasPrimaryFocus(tester, qualityResult), isTrue);
    expect(find.text(qualityQuery), findsOneWidget);
  });

  testWidgets('search includes transition duration only when it is available',
      (tester) async {
    await mountSettings(tester);
    final locals = AppLocalizations.of(tester.element(entry))!;
    await tapAndSettle(tester, entry);
    await tester.enterText(input, locals.musicTransitionDuration);
    await tester.pumpAndSettle();
    final durationResult = searchResult(durationId);
    expect(durationResult, findsNothing);

    await tester.runAsync(
        () => settings.setSongTransitionMode(SongTransitionMode.crossfade));
    await tester.pumpAndSettle();
    await tapAndSettle(tester, durationResult);
    expect(durationSetting.hitTestable(), findsOneWidget);
    expect(hasPrimaryFocus(tester, durationSetting), isTrue);
    await back(tester);

    await tester.runAsync(
        () => settings.setSongTransitionMode(SongTransitionMode.seamless));
    await tester.pumpAndSettle();
    expect(durationResult, findsNothing);
  });

  testWidgets(
      'manual crossfade search focuses both choices with automatic transitions off',
      (tester) async {
    await mountSettings(tester);
    await tapAndSettle(tester, entry);
    await tester.enterText(input, 'manual crossfade');
    await tester.pumpAndSettle();
    for (final kind in ['ready', 'loading']) {
      final id = 'music-manual-$kind-crossfade-setting';
      final result = searchResult(id);
      await tapAndSettle(tester, result);
      final tile = find.byKey(ValueKey(id));
      expect(tile.hitTestable(), findsOneWidget);
      expect(hasPrimaryFocus(tester, tile), isTrue);
      expect(find.descendant(of: tile, matching: find.text('Off')),
          findsOneWidget);
      await back(tester);
      expect(hasPrimaryFocus(tester, result), isTrue);
    }
  });

  testWidgets('tablet keeps both panes visible at large text size in RTL',
      (tester) async {
    final consentBefore = (
      isLrclibEnabled(),
      lrclibPreferenceRevision.value,
      isCommunityCoverArtEnabled(),
      communityCoverArtPreferenceRevision.value,
    );
    await mountSettings(
      tester,
      locale: const Locale('ar'),
      size: const Size(1000, 900),
      textScaler: const TextScaler.linear(2),
    );
    await openMusic(tester);
    expect(playbackGroup.hitTestable(), findsOneWidget);
    await tapAndSettle(tester, playbackGroup);
    expect(qualitySetting.hitTestable(), findsOneWidget);
    expect(
        Directionality.of(tester.element(qualitySetting)), TextDirection.rtl);
    expect(tester.getCenter(playbackGroup).dx,
        greaterThan(tester.getCenter(qualitySetting).dx));
    final locals = AppLocalizations.of(tester.element(qualitySetting))!;
    final semantics = tester.ensureSemantics();
    try {
      await tester.pump();
      expect(
          find.bySemanticsLabel(
              RegExp(RegExp.escape(locals.musicStreamingQualitySetting))),
          findsWidgets);
    } finally {
      semantics.dispose();
    }

    await scrollTo(tester, libraryGroup);
    await tapAndSettle(tester, libraryGroup);
    expect(libraryGroup.hitTestable(), findsOneWidget);
    expect(find.text(locals.musicLrclibSetting), findsOneWidget);
    expect(find.text(locals.musicCommunityCoverSetting), findsOneWidget);
    expect((
      isLrclibEnabled(),
      lrclibPreferenceRevision.value,
      isCommunityCoverArtEnabled(),
      communityCoverArtPreferenceRevision.value,
    ), consentBefore);
    expect(tester.takeException(), isNull);
  });

  Future<void> checkEditor(WidgetTester tester, InstanceActivity activity,
      {required bool television}) async {
    await settleInstances(tester);
    final screen = tester.widget<InstancesScreen>(find.byType(InstancesScreen));
    expect(screen.activity, activity);
    expect(screen.television, television);
    final firstChoice = find.widgetWithText(ListTile, 'First choice');
    expect(firstChoice.hitTestable(), findsOneWidget);
    if (television) expect(hasPrimaryFocus(tester, firstChoice), isTrue);
  }

  testWidgets('TV keeps the Music download format in Settings and search',
      (tester) async {
    await mountSettings(tester, television: true);
    final locals = AppLocalizations.of(tester.element(entry))!;
    expect(downloadFormatSetting, findsNothing);
    await moveFocusTo(tester, musicEntry);
    await remote(tester, LogicalKeyboardKey.select);
    await moveFocusTo(tester, appearanceGroup);
    await remote(tester, LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('music-player-background-setting')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-artwork-swipe-setting')),
        findsNothing);
    await back(tester);
    expect(hasPrimaryFocus(tester, appearanceGroup), isTrue);

    await moveFocusTo(tester, downloadsGroup);
    await remote(tester, LogicalKeyboardKey.select);
    expect(downloadFormatSetting.hitTestable(), findsOneWidget);
    await moveFocusTo(tester, downloadsInstance);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await checkEditor(tester, InstanceActivity.downloads, television: true);
    await back(tester);
    expect(hasPrimaryFocus(tester, downloadsInstance), isTrue);
    await back(tester);
    expect(hasPrimaryFocus(tester, downloadsGroup), isTrue);
    await back(tester);
    expect(hasPrimaryFocus(tester, musicEntry), isTrue);
    await moveFocusTo(tester, entry, direction: LogicalKeyboardKey.arrowUp);
    await remote(tester, LogicalKeyboardKey.select);
    await submitTvQuery(tester, locals.musicSettingsDownloadsInstance);
    final downloadsResult = searchResult(downloadsInstanceId);
    await moveFocusTo(tester, downloadsResult);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await checkEditor(tester, InstanceActivity.downloads, television: true);
    await back(tester);
    expect(hasPrimaryFocus(tester, downloadsResult), isTrue);
    await moveFocusTo(tester, input, direction: LogicalKeyboardKey.arrowUp);
    await submitTvQuery(tester, locals.musicDownloadFormatSetting);

    final formatResult = searchResult(downloadFormatId);
    await moveFocusTo(tester, formatResult);
    await remote(tester, LogicalKeyboardKey.select);
    expect(hasPrimaryFocus(tester, downloadFormatSetting), isTrue);
    await remote(tester, LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('music-download-format-mp3')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-download-format-opus')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('music-download-format-m4a')),
        findsOneWidget);
    await back(tester);
    await back(tester);
    expect(hasPrimaryFocus(tester, formatResult), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Music settings and search open the canonical activity editors',
      (tester) async {
    await mountSettings(tester);
    await openMusic(tester);
    final locals = AppLocalizations.of(tester.element(playbackGroup))!;
    for (final (group, link, activity) in [
      (playbackGroup, musicInstance, InstanceActivity.music),
      (downloadsGroup, downloadsInstance, InstanceActivity.downloads),
    ]) {
      await tapAndSettle(tester, group);
      await tester.ensureVisible(link);
      await tester.tap(link);
      await checkEditor(tester, activity, television: false);
      await back(tester);
      expect(link.hitTestable(), findsOneWidget);
      await back(tester);
    }
    await back(tester);
    await scrollTo(tester, entry, delta: -400);
    await tapAndSettle(tester, entry);
    for (final (query, id, activity) in [
      (locals.musicSettingsInstance, musicInstanceId, InstanceActivity.music),
      (
        locals.musicSettingsDownloadsInstance,
        downloadsInstanceId,
        InstanceActivity.downloads
      ),
    ]) {
      await tester.enterText(input, query);
      await tester.pumpAndSettle();
      final result = searchResult(id);
      await tester.tap(result);
      await checkEditor(tester, activity, television: false);
      await back(tester);
      expect(hasPrimaryFocus(tester, result), isTrue);
    }
  });

  testWidgets('YT Music and Video player edit the same SponsorBlock category',
      (tester) async {
    await mountSettings(tester);
    await openMusic(tester);
    await tapAndSettle(tester, playbackGroup);
    await scrollTo(tester, musicSponsorBlock);
    await tester.tap(musicSponsorBlock);
    await tester.pumpAndSettle();

    final locals = AppLocalizations.of(tester.element(sponsorCategory))!;
    expect(find.text(locals.sponsorBlockSharedCategories), findsOneWidget);
    final toggle =
        find.descendant(of: sponsorCategory, matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => state.useSponsorBlock);
      await tester.tap(sponsorService);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isTrue);

    Future<void> toggleAndCheckSaved(bool enabled) async {
      await tester.runAsync(() async {
        final saved = settings.stream.firstWhere(
            (state) => state.settings[sponsorPreference]?.value == '$enabled');
        await tester.tap(toggle);
        await saved.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(db.getSettings(sponsorPreference)?.value, '$enabled');
      expect(tester.widget<Switch>(toggle).value, enabled);
    }

    await toggleAndCheckSaved(false);
    await back(tester);
    await back(tester);
    await back(tester);
    final videoPlayer = find.text(locals.videoPlayer);
    await scrollTo(tester, videoPlayer, delta: -400);
    await tester.tap(videoPlayer);
    await tester.pumpAndSettle();
    await scrollTo(tester, videoSponsorBlock);
    await tester.tap(videoSponsorBlock);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(toggle).value, isFalse);
    await toggleAndCheckSaved(true);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a localized category name finds SponsorBlock on a phone',
      (tester) async {
    await mountSettings(tester, locale: const Locale('es'));
    final locals = AppLocalizations.of(tester.element(entry))!;
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, locals.sponsorBlockCategoryMusicOffTopic);
    await tester.pumpAndSettle();
    await tester.tap(sponsorBlockResult);
    await tester.pumpAndSettle();
    expect(sponsorCategory.hitTestable(), findsOneWidget);
    expect(find.text(locals.sponsorBlockSharedCategories), findsOneWidget);
  });

  testWidgets('TV search focuses SponsorBlock consent and Back restores focus',
      (tester) async {
    await mountSettings(tester, television: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await submitTvQuery(tester, 'SponsorBlock');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, sponsorBlockResult), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, sponsorService), isTrue);
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => state.useSponsorBlock);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(db.getSettings(useSponsorBlockSettingName)?.value, 'true');
    await remote(tester, LogicalKeyboardKey.arrowDown);
    expect(hasPrimaryFocus(tester, sponsorCategory), isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, sponsorBlockResult), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('both TV settings sections open SponsorBlock with Select',
      (tester) async {
    await mountSettings(tester, television: true);
    await moveFocusTo(tester, videoSponsorBlock);
    await remote(tester, LogicalKeyboardKey.select);
    expect(hasPrimaryFocus(tester, sponsorService), isTrue);
    await back(tester);
    expect(hasPrimaryFocus(tester, videoSponsorBlock), isTrue);

    await moveFocusTo(tester, musicEntry,
        direction: LogicalKeyboardKey.arrowUp);
    await remote(tester, LogicalKeyboardKey.select);
    await moveFocusTo(tester, playbackGroup);
    await remote(tester, LogicalKeyboardKey.select);
    await moveFocusTo(tester, musicSponsorBlock);
    await remote(tester, LogicalKeyboardKey.select);
    expect(hasPrimaryFocus(tester, sponsorService), isTrue);
    await back(tester);
    expect(hasPrimaryFocus(tester, musicSponsorBlock), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('phone finds and opens the actual ReplayGain preference',
      (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, artworkSwipe);
    await tester.pumpAndSettle();
    expect(artworkSwipeResult, findsOneWidget);

    await tester.enterText(input, query);
    await tester.pumpAndSettle();
    await tester.tap(result);
    await tester.pumpAndSettle();
    expect(offChip.hitTestable(), findsOneWidget);
    expect(tester.widget<ChoiceChip>(offChip).selected, isTrue);
    expect(hasPrimaryFocus(tester, offChip), isTrue);

    final controls = tester
        .widget<MusicReplayGainControls>(find.byType(MusicReplayGainControls));
    expect(controls.isCurrent(), isTrue);
    expect(trackChip.hitTestable(), findsOneWidget);
    final sound = player.musicSound;
    await tester.runAsync(() async {
      await tester.tap(trackChip);
      final timeout = Stopwatch()..start();
      while (sound.replayGainMode != ReplayGainMode.track &&
          timeout.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pumpAndSettle();
    expect(sound.replayGainMode, ReplayGainMode.track);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        query);
    expect(result, findsOneWidget);

    await tester.tap(result);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(trackChip).selected, isTrue);
    expect(hasPrimaryFocus(tester, trackChip), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('phone finds and changes the Music queue restart preference',
      (tester) async {
    const settingId = 'music-remember-queue-after-restart-setting';
    final restoreResult =
        find.byKey(const ValueKey('settings-search-result-$settingId'));
    final restoreSwitch = find.byKey(const ValueKey(settingId));

    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, 'restore queue');
    await tester.pumpAndSettle();
    await tester.tap(restoreResult);
    await tester.pumpAndSettle();
    expect(restoreSwitch.hitTestable(), findsOneWidget);
    expect(hasPrimaryFocus(tester, restoreSwitch), isTrue);
    expect(tester.widget<SwitchListTile>(restoreSwitch).value, isTrue);

    await tester.runAsync(() async {
      final saved = settings.stream
          .firstWhere((state) => !state.musicRememberQueueAfterRestart);
      await tester.tap(restoreSwitch);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(restoreSwitch).value, isFalse);
  });

  test('paused player consent defaults off and stays with the active profile',
      () async {
    final other = await db.createProfile('Another viewer');
    expect(settings.state.preloadPausedMusic, isFalse);
    expect(settings.state.preloadPausedVideo, isFalse);
    await settings.setPreloadPausedMusic(true);
    expect(settings.state.preloadPausedVideo, isFalse);
    await settings.setPreloadPausedVideo(true);
    final saved = SettingsState.init();
    expect(saved.preloadPausedMusic, isTrue);
    expect(saved.preloadPausedVideo, isTrue);
    for (final name in [
      preloadPausedMusicSettingName,
      preloadPausedVideoSettingName
    ]) {
      expect(db.forProfile(other.id).getSettings(name), isNull);
      expect(UserBackup.validSetting(SettingsValue(name, 'true')), isFalse);
    }
  });

  for (final (locale, size, scale) in [
    (const Locale('en'), const Size(424, 844), 1.0),
    (const Locale('ar'), const Size(360, 640), 2.0),
  ]) {
    testWidgets('Browsing switches align at $size, $locale, $scale',
        (tester) async {
      await mountSettings(tester,
          size: size, locale: locale, textScaler: TextScaler.linear(scale));
      final locals = AppLocalizations.of(tester.element(entry))!;
      final browsing = find.text(locals.browsing);
      await scrollTo(tester, browsing);
      await tapAndSettle(tester, browsing);
      final standard = find.text(locals.hideWatchedSubscriptions);
      final reference = switchLayout(
          tester,
          find.ancestor(of: standard, matching: find.byType(Row)).first,
          Icons.visibility_off_outlined,
          standard,
          find.text(locals.hideWatchedSubscriptionsDescription));
      for (final (key, icon, title, subtitle) in [
        (
          refreshOnActiveTabTapSettingName,
          Icons.refresh,
          locals.refreshOnActiveTabTap,
          locals.refreshOnActiveTabTapDescription
        ),
        (
          showSubscriptionGroupsSettingName,
          Icons.folder_outlined,
          locals.showSubscriptionGroups,
          locals.showSubscriptionGroupsDescription
        ),
      ]) {
        final row = find.byKey(ValueKey(key));
        expect(
            switchLayout(
                tester, row, icon, find.text(title), find.text(subtitle)),
            reference,
            reason: key);
        final toggle = switchFor(row);
        await scrollTo(tester, toggle);
        expect(toggle.hitTestable(), findsOneWidget);
        final label = tester.getSemantics(toggle).label;
        expect(label, contains(title));
        expect(label, contains(subtitle));
        final value = !tester.widget<Switch>(toggle).value;
        await tester.runAsync(() async {
          final saved = settings.stream.firstWhere(
              (state) => state.settings[key]?.value == value.toString());
          await tester.tap(toggle);
          await saved.timeout(const Duration(seconds: 2));
        });
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(toggle).value, value);
      }
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Video preload aligns with autoplay at $size, $locale, $scale',
        (tester) async {
      await mountSettings(tester,
          size: size, locale: locale, textScaler: TextScaler.linear(scale));
      final locals = AppLocalizations.of(tester.element(entry))!;
      final playerSettings = find.text(locals.videoPlayer);
      await scrollTo(tester, playerSettings);
      await tapAndSettle(tester, playerSettings);

      final preload =
          find.byKey(const ValueKey('video-paused-preload-setting'));
      final autoplay = find.text(locals.autoplayVideoOnLoad);
      final row = find.ancestor(of: autoplay, matching: find.byType(Row)).first;
      final title = find.text(locals.preloadPausedVideoSetting);
      final disclosure = find.text(
          '${locals.preloadPausedVideoHelp} ${locals.preloadPausedVideoPrerequisites}');
      final rtl =
          Directionality.of(tester.element(preload)) == TextDirection.rtl;
      expect(rtl, locale.languageCode == 'ar');
      expect(
          switchLayout(
              tester, preload, Icons.pause_circle_outline, title, disclosure),
          switchLayout(tester, row, Icons.play_arrow, autoplay,
              find.text(locals.autoplayVideoOnLoadDescription)));
      final renderedDisclosure =
          find.descendant(of: disclosure, matching: find.byType(RichText));
      expect(tester.widget<RichText>(renderedDisclosure).maxLines, isNull);
      expect(tester.takeException(), isNull);

      for (final (target, value) in [
        (title, true),
        (switchFor(preload), false)
      ]) {
        await scrollTo(tester, target);
        final label = tester.getSemantics(target).label;
        expect(label, contains(locals.preloadPausedVideoSetting));
        expect(label, contains(locals.preloadPausedVideoHelp));
        expect(label, contains(locals.preloadPausedVideoPrerequisites));
        await tester.runAsync(() async {
          final saved = settings.stream
              .firstWhere((state) => state.preloadPausedVideo == value);
          await tester.tap(target);
          await saved.timeout(const Duration(seconds: 5));
        });
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(switchFor(preload)).value, value);
        expect(SettingsState.init().preloadPausedVideo, value);
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('phone shows and opens the Watch player preload consent',
      (tester) async {
    const id = 'video-paused-preload-setting';
    final tile = find.byKey(const ValueKey(id));
    await mountSettings(tester);
    final locals = AppLocalizations.of(tester.element(entry))!;
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, locals.preloadPausedVideoSetting);
    await tester.pumpAndSettle();
    await tester.tap(searchResult(id));
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, tile), isTrue);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    final disclosure =
        '${locals.preloadPausedVideoHelp} ${locals.preloadPausedVideoPrerequisites}';
    expect(find.descendant(of: tile, matching: find.text(disclosure)),
        findsOneWidget);
    final label = tester.getSemantics(tile).label;
    expect(label, contains(locals.preloadPausedVideoSetting));
    expect(label, contains(disclosure));
    await tester.runAsync(() async {
      final saved =
          settings.stream.firstWhere((state) => state.preloadPausedVideo);
      await tester.tap(tile);
      await saved.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(settings.state.preloadPausedMusic, isFalse);

    await back(tester);
    await back(tester);
    final videoPlayer = find.text(locals.videoPlayer);
    await scrollTo(tester, videoPlayer, delta: -400);
    await tester.tap(videoPlayer);
    await tester.pumpAndSettle();
    final toggle = find.descendant(of: tile, matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).value, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final (query, id, optedIn) in [
    (
      'preload song playback',
      'music-paused-preload-setting',
      (SettingsState state) => state.preloadPausedMusic,
    ),
    (
      'preload song details',
      'music-browse-preload-setting',
      (SettingsState state) => state.preloadMusicWhileBrowsing,
    ),
    (
      'preload song openings',
      'music-browse-openings-preload-setting',
      (SettingsState state) => state.preloadMusicOpeningsWhileBrowsing,
    ),
    (
      'preload from approved media hosts',
      'music-browse-companion-openings-preload-setting',
      (SettingsState state) => state.preloadMusicCompanionOpeningsWhileBrowsing,
    ),
  ]) {
    testWidgets('TV can find and toggle browse preload for $query',
        (tester) async {
      await mountSettings(tester, television: true);
      await remote(tester, LogicalKeyboardKey.select);
      await submitTvQuery(tester, query);
      final hit = find.byKey(ValueKey('settings-search-result-$id'));
      final tile = find.byKey(ValueKey(id));
      await remote(tester, LogicalKeyboardKey.arrowDown);
      expect(hasPrimaryFocus(tester, hit), isTrue);
      await remote(tester, LogicalKeyboardKey.select);
      expect(hasPrimaryFocus(tester, tile), isTrue);
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      await tester.runAsync(() async {
        final saved = settings.stream.firstWhere(optedIn);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await saved.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('TV search omits the phone Watch preload setting',
      (tester) async {
    await mountSettings(tester, television: true);
    await remote(tester, LogicalKeyboardKey.select);
    await submitTvQuery(tester, 'preload video playback');
    expect(searchResult('video-paused-preload-setting'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('TV selects ReplayGain and Back restores result focus',
      (tester) async {
    await mountSettings(tester, television: true);
    expect(hasPrimaryFocus(tester, entry), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, input), isTrue);

    await submitTvQuery(tester, artworkSwipe);
    expect(artworkSwipeResult, findsNothing);
    await submitTvQuery(tester, query);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(hasPrimaryFocus(tester, result), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(offChip.hitTestable(), findsOneWidget);
    expect(hasPrimaryFocus(tester, offChip), isTrue);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(query), findsOneWidget);
    expect(hasPrimaryFocus(tester, result), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android Music preferences are excluded on iOS', (tester) async {
    await mountSettings(tester);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.enterText(input, query);
    await tester.pumpAndSettle();
    expect(result, findsNothing);
    expect(find.text('No matching settings'), findsOneWidget);

    await tester.enterText(input, 'preload from approved media hosts');
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey(
            'settings-search-result-music-browse-companion-openings-preload-setting')),
        findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a Spanish behavior query matches without its accent',
      (tester) async {
    await mountSettings(tester, locale: const Locale('es'));
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text('Buscar ajustes'), findsWidgets);
    await tester.enterText(input, 'normalizacion de volumen');
    await tester.pumpAndSettle();
    expect(result, findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
