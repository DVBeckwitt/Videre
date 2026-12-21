import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/views/screens/music_layout_editor.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _App extends Cubit<AppState> implements AppCubit {
  _App() : super(AppState(0, null, HomeLayout(), profileId: db.profileId));

  void switchSession() => emit(state.copyWith(
      profileId: db.profileId, sessionRevision: state.sessionRevision + 1));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends SettingsCubit {
  _Settings(AppCubit app) : super(SettingsState.init(), app);

  @override
  void onReady() {}
}

void main() {
  late _App app;
  late _Settings settings;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    app = _App();
    settings = _Settings(app);
  });

  tearDown(() async {
    await settings.close();
    await app.close();
    await db.close();
  });

  Future<void> mount(WidgetTester tester,
      {bool tv = false, double textScale = 1, bool home = false}) async {
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: MusicLayoutEditor(includeSearchShortcut: tv, homeOnly: home),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder control(String key) => find.byKey(ValueKey(key));

  Future<void> tap(WidgetTester tester, Finder control) async {
    if (control.evaluate().isEmpty) {
      final editorList = find
          .descendant(
              of: find.byType(MusicLayoutEditor),
              matching: find.byWidgetPredicate((widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down))
          .first;
      // A moved section can be above the lazy list's current viewport.
      // Start from the beginning before searching the newly ordered rows.
      final position = tester.state<ScrollableState>(editorList).position;
      position.jumpTo(position.minScrollExtent);
      await tester.pumpAndSettle();
      if (control.evaluate().isEmpty) {
        await tester.scrollUntilVisible(control, 240, scrollable: editorList);
      }
    }
    await tester.ensureVisible(control);
    await tester.pump();
    await tester.tap(control);
    await tester.pumpAndSettle();
  }

  Future<void> settleSave(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
  }

  testWidgets(
      'move Search, change shortcut order and visibility, reopen and reset',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(450, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester, textScale: 2);
    expect(control('music-shortcut-search-toggle'), findsNothing);
    await tap(tester, control('music-destination-search-move'));
    await tap(tester, find.text('Move later'));
    await settleSave(tester);
    expect(settings.state.musicLayout.destinations, [
      MusicDestination.home,
      MusicDestination.library,
      MusicDestination.search,
    ]);

    await tap(tester, control('music-shortcut-likedSongs-move'));
    await tap(tester, find.text('Move earlier'));
    await settleSave(tester);
    final updated = settings.state.musicLayout.shortcuts;
    expect(updated.indexOf(MusicShortcut.likedSongs),
        lessThan(updated.indexOf(MusicShortcut.library)));
    await tap(tester, control('music-shortcut-library-toggle'));
    await settleSave(tester);
    expect(settings.state.musicLayout.shortcuts,
        isNot(contains(MusicShortcut.library)));
    expect(
        settings.state.musicLayout.shortcuts, contains(MusicShortcut.search));

    await tap(tester, control('music-layout-grid-size'));
    await tap(tester, find.text('Small').last);
    await tap(tester, control('music-layout-title-lines'));
    await tap(tester, find.text('Two lines').last);
    await tap(tester, control('music-layout-compact-rows'));
    await tap(tester, control('music-layout-slim-navigation'));
    await tap(tester, control('music-layout-show-home-shortcuts'));
    await tap(tester, control('music-layout-show-recent-activity'));
    await settleSave(tester);
    expect(
        settings.state.musicLayout,
        const MusicLayout.defaults().copyWith(
          destinations: settings.state.musicLayout.destinations,
          shortcuts: settings.state.musicLayout.shortcuts,
          gridSize: MusicGridSize.small,
          songTitleLines: MusicSongTitleLines.two,
          compactRows: true,
          slimNavigation: true,
          showHomeShortcuts: false,
          showRecentActivity: false,
        ));

    final saved = settings.state.musicLayout.encode();
    await tester.pumpWidget(const SizedBox.shrink());
    await settings.close();
    settings = _Settings(app);
    await mount(tester, tv: true);
    expect(settings.state.musicLayout.encode(), saved);
    expect(control('music-shortcut-search-toggle'), findsOneWidget);
    final toggle = control('music-shortcut-library-toggle');
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tap(tester, toggle);
    await settleSave(tester);
    expect(
        settings.state.musicLayout.shortcuts, contains(MusicShortcut.library));
    await tap(tester, control('music-layout-reset'));
    await settleSave(tester);
    expect(settings.state.musicLayout.encode(),
        const MusicLayout.defaults().encode());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Edit Home reorders sections, hides both, and restores either section',
      (tester) async {
    const listen = MusicHomeSection.listenNow();
    const discover = MusicHomeSection.discover();
    await mount(tester);
    await tap(tester, find.text('Edit Home'));
    final steps =
        settings.state.musicLayout.orderedHomeSections.indexOf(discover);
    for (var step = 0; step < steps; step++) {
      await tap(tester, control('music-home-section-discover-move'));
      await tap(tester, find.text('Move earlier'));
      await settleSave(tester);
    }
    expect(settings.state.musicLayout.homeSections, [discover, listen]);
    await tap(tester, control('music-home-section-discover-toggle'));
    await tap(tester, control('music-home-section-listenNow-toggle'));
    await settleSave(tester);
    expect(settings.state.musicLayout.homeSections, isEmpty);
    await tap(tester, control('music-home-add-section'));
    await tap(tester, find.text('Discover'));
    await settleSave(tester);
    expect(settings.state.musicLayout.homeSections, [discover]);
  });

  testWidgets('drag Podcasts ahead of the shortcuts section', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester, home: true);
    final podcasts = control('music-home-section-podcasts');
    final shortcuts = control('music-home-section-shortcuts');
    final handle = find.descendant(
        of: podcasts, matching: find.byType(ReorderableDragStartListener));
    expect(handle.hitTestable(), findsOneWidget);
    // Align the dragged row's top edge within the first half of the previous
    // row. Flutter chooses the insertion index from the proxy's edges, not
    // the pointer's position. Advance in multiple events so the drag and gap
    // animations have frames to update before releasing the pointer.
    final start = tester.getCenter(handle);
    final dragOffset = start.dy - tester.getTopLeft(podcasts).dy;
    final destination =
        Offset(start.dx, tester.getTopLeft(shortcuts).dy + dragOffset + 6);
    final gesture = await tester.startGesture(start);
    await tester.pump();
    for (var step = 1; step <= 8; step++) {
      await gesture.moveTo(Offset.lerp(start, destination, step / 8)!);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await settleSave(tester);
    final order = settings.state.musicLayout.orderedHomeSections;
    expect(order.indexOf(const MusicHomeSection.podcasts()),
        lessThan(order.indexOf(const MusicHomeSection.shortcuts())));
  });

  testWidgets('reorder Podcasts and Top charts and restore order on reopen',
      (tester) async {
    const podcasts = MusicHomeSection.podcasts();
    const charts = MusicHomeSection.charts();
    await mount(tester, home: true);
    final expected = [...settings.state.musicLayout.orderedHomeSections];
    void moveEarlier(MusicHomeSection section) {
      final index = expected.indexOf(section);
      expected
        ..removeAt(index)
        ..insert(index - 1, section);
    }

    await tap(tester, control('music-home-section-podcasts-move'));
    await tap(tester, find.text('Move earlier'));
    moveEarlier(podcasts);
    await settleSave(tester);
    await tap(tester, control('music-home-section-charts-move'));
    await tap(tester, find.text('Move earlier'));
    moveEarlier(charts);
    await settleSave(tester);
    expect(settings.state.musicLayout.orderedHomeSections, expected);
    await tester.pumpWidget(const SizedBox.shrink());
    await settings.close();
    settings = _Settings(app);
    await mount(tester, home: true);
    expect(settings.state.musicLayout.orderedHomeSections, expected);
    expect(db.getSettings(musicLayoutSettingName)?.value,
        settings.state.musicLayout.encode());
    final originalProfile = db.profileId;
    await tester.pumpWidget(const SizedBox.shrink());
    await settings.close();
    final other =
        await tester.runAsync(() => db.createProfile('Other listener'));
    await tester.runAsync(() => db.useProfile(other!.id));
    app.switchSession();
    settings = _Settings(app);
    await mount(tester, home: true);
    expect(settings.state.musicLayout.orderedHomeSections,
        const MusicLayout.defaults().orderedHomeSections);
    await tester.pumpWidget(const SizedBox.shrink());
    await settings.close();
    await tester.runAsync(() => db.useProfile(originalProfile));
    app.switchSession();
    settings = _Settings(app);
    await mount(tester, home: true);
    expect(settings.state.musicLayout.orderedHomeSections, expected);
  });

  testWidgets(
      'add a playlist shortcut and a separate playlist section, reopen and remove the shortcut',
      (tester) async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.playlist,
        id: 'PLworkout123',
        title: 'Workout')));
    await mount(tester, home: true);
    await tap(tester, control('music-home-section-listenNow-toggle'));
    await tap(tester, control('music-home-add-shortcut'));
    await tap(tester, find.text('Workout'));
    await settleSave(tester);
    final pin = settings.state.musicLayout.homePins.single;
    expect(pin.playlistId, 'PLworkout123');
    expect(settings.state.musicLayout.homeSections.last,
        const MusicHomeSection.listenNow());
    await tap(tester, control('music-home-add-section'));
    await tap(tester, find.text('Playlist'));
    await tap(tester, control('music-home-choice-${pin.key}'));
    await settleSave(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await settings.close();
    settings = _Settings(app);
    await mount(tester, home: true);
    expect(settings.state.musicLayout.homePins, [pin]);
    expect(settings.state.musicLayout.homeSections.last,
        MusicHomeSection.playlist(pin));
    await tap(tester, control('music-home-pin-${pin.key}-toggle'));
    await settleSave(tester);
    expect(settings.state.musicLayout.homePins, isEmpty);
    expect(settings.state.musicLayout.homeSections.last,
        MusicHomeSection.playlist(pin));
  });

  testWidgets(
      'switching profiles closes access to the previous playlist picker',
      (tester) async {
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() => library.save(const MusicLibraryEntry(
        kind: MusicLibraryKind.playlist, id: 'PLprivate', title: 'Evening')));
    await mount(tester, home: true);
    await tap(tester, control('music-home-add-shortcut'));
    expect(find.text('Evening'), findsOneWidget);
    await tester.runAsync(() async {
      final other = await db.createProfile('Other listener');
      await db.useProfile(other.id);
      app.switchSession();
    });
    await tester.pumpAndSettle();
    expect(find.text('Evening'), findsNothing);
    expect(db.getSettings(musicLayoutSettingName), isNull);
  });

  testWidgets(
      'a Music editor opened for another session cannot change this profile',
      (tester) async {
    await mount(tester);
    final original = db.forProfile(db.profileId);
    await tester.runAsync(() async {
      final other = await db.createProfile('Other');
      await db.useProfile(other.id);
      app.switchSession();
    });
    await tester.pumpAndSettle();
    final toggle = control('music-shortcut-library-toggle');
    await tester.ensureVisible(toggle);
    expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
    expect(db.getSettings(musicLayoutSettingName), isNull);
    expect(original.getSettings(musicLayoutSettingName), isNull);
  });
}
