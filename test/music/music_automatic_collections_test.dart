import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/music/models/on_device_music_entry.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/screens/music_automatic_collections.dart';
import 'package:clipious/player/states/player.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  void initState() {}

  @override
  void onReady() {}
}

class _HeldCollectionPlayer extends TestPlayerCubit {
  _HeldCollectionPlayer(super.initialState, super.settings);

  @override
  bool get ownsAudioDecoder => true;

  final release = Completer<void>();
  List<String>? requested;
  String? admitted;

  Future<void> _hold(List<String> ids, int index, bool songTap,
      String? queueTitle, bool Function()? isCurrent) async {
    expect(songTap, isFalse);
    expect(queueTitle, 'Liked songs');
    requested = ids;
    await release.future;
    if (ownsOriginatingMusicSelection && isCurrent?.call() != false) {
      admitted = ids[index];
    }
  }

  @override
  Future<void> playVideo(List<Video> videos,
          {bool? audio,
          Duration? startAt,
          bool? playing,
          int? startIndex,
          String? queueTitle,
          PlaylistReference? recommendationSource,
          bool fromMusic = false,
          bool songTap = false,
          bool collectionDetail = false}) =>
      _hold([for (final row in videos) row.videoId], startIndex ?? 0, songTap,
          queueTitle, null);

  @override
  Future<void> playOnDeviceMusic(List<OnDeviceMusicEntry> tracks,
          {int startIndex = 0,
          String? queueTitle,
          bool songTap = false,
          bool collectionDetail = false,
          bool retainQueueOrder = false,
          bool Function()? isCurrent}) =>
      _hold([for (final row in tracks) row.id], startIndex, songTap, queueTitle,
          isCurrent);
}

void main() {
  for (final device in [false, true]) {
    testWidgets(
        'TV Back preserves a picked ${device ? 'device' : 'online'} recording and its Liked Songs queue',
        (tester) async {
      final previousTv = app_main.isTv;
      app_main.isTv = true;
      addTearDown(() => app_main.isTv = previousTv);
      final previousService = service;
      service = Service();
      addTearDown(() => service = previousService);
      db = (await tester.runAsync(createPlayerTestDatabase))!;
      addTearDown(db.close);
      final app = _App();
      addTearDown(app.close);
      final settings = TestSettingsCubit(SettingsState.init(), app);
      addTearDown(settings.close);
      final player = _HeldCollectionPlayer(PlayerState.init(null), settings);
      addTearDown(player.close);
      final session = MusicLibrarySession(app);
      var songs = const [
        MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'firstsong01',
            title: 'First song'),
        MusicLibraryEntry(
            kind: MusicLibraryKind.song,
            id: 'secondsong2',
            title: 'Second song'),
      ];
      if (device) {
        const channel =
            MethodChannel('com.github.dvbeckwitt.videre/local_music');
        const tree =
            'content://com.android.externalstorage.documents/tree/primary%3AMusic';
        final messenger = tester.binding.defaultBinaryMessenger;
        Map<String, String>? folder;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'getFolder':
              return folder;
            case 'pickFolder':
              return folder = {'uri': tree, 'name': 'Music'};
            case 'checkFolderAccess':
              return folder != null && call.arguments['treeUri'] == tree;
            case 'listTracks':
              return [
                for (final title in ['Intro', 'Finale'])
                  {
                    'uri': '$tree/document/primary%3AMusic%2F$title.ogg',
                    'title': title,
                    'durationMs': 180000,
                  }
              ];
            default:
              return null;
          }
        });
        final library = LocalMusicLibrary.instance;
        addTearDown(() async {
          await library.disable();
          messenger.setMockMethodCallHandler(channel, null);
        });
        await tester.runAsync(() async {
          await library.initialize();
          expect(await library.chooseFolder(), isTrue);
        });
        songs =
            library.visibleTracks.map(MusicLibraryEntry.deviceSong).toList();
        expect(songs, hasLength(2));
      }
      await tester.runAsync(() async {
        for (final song in songs) {
          await session.library.setSongLiked(song, liked: true);
        }
      });
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
              builder: (context) => Scaffold(
                      body: TextButton(
                    onPressed: () => MusicAutomaticCollectionsPage.open(context,
                        showLikes: true),
                    child: const Text('Browse collections'),
                  ))),
        ),
      ));
      await tester.tap(find.text('Browse collections'));
      await tester.pumpAndSettle();
      final row =
          find.byKey(ValueKey('music-automatic-track-${songs.first.id}'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pump();
      expect(player.requested, [songs.last.id, songs.first.id]);
      expect(player.admitted, isNull);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(row.hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Browse collections').hitTestable(), findsOneWidget);
      player.release.complete();
      await tester.pumpAndSettle();
      expect(player.admitted, songs.first.id);
      expect(find.text('Browse collections').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('Liked Songs removes only confirmed, selected likes',
      (tester) async {
    const first = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: 'firstsong01', title: 'First song');
    const second = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: 'secondsong2', title: 'Second song');
    const third = MusicLibraryEntry(
        kind: MusicLibraryKind.song, id: 'thirdsong03', title: 'Third song');
    final previousService = service;
    service = Service();
    addTearDown(() => service = previousService);
    final app = _App();
    addTearDown(app.close);
    final session = (await tester.runAsync(() async {
      db = await SembastSqfDb.createInMemory();
      addTearDown(db.close);
      final session = MusicLibrarySession(app);
      for (final song in [first, second, third]) {
        await session.library.save(song);
        await session.library.setSongLiked(song, liked: true);
      }
      return session;
    }))!;

    await tester.pumpWidget(BlocProvider<AppCubit>.value(
      value: app,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MusicAutomaticCollectionsPage(session: session, showLikes: true),
      ),
    ));
    await tester.pumpAndSettle();

    Finder row(MusicLibraryEntry song) =>
        find.byKey(ValueKey('music-automatic-track-${song.id}'));
    await tester.longPress(row(first));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
    await tester.tap(find.text('Select song'));
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(row(first)).selected, isTrue);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(row(third));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(tester.widget<ListTile>(row(second)).selected, isFalse);

    Future<void> requestRemoval() async {
      await tester
          .tap(find.byKey(const ValueKey('music-playlist-selection-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from Liked Songs'));
      await tester.pumpAndSettle();
      expect(
          find.text('Remove these 2 songs from Liked Songs?'), findsOneWidget);
    }

    await requestRemoval();
    await tester.runAsync(() async {
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });
    await tester.pumpAndSettle();
    expect(session.library.likedSongs.length, 3);
    expect(find.text('2 selected'), findsOneWidget);

    await requestRemoval();
    final didRemove = Completer<void>();
    void onChange() => didRemove.complete();
    session.library.changes.addListener(onChange);
    try {
      await tester.runAsync(() async {
        await tester
            .tap(find.widgetWithText(TextButton, 'Remove from Liked Songs'));
        await tester.pumpAndSettle();
        await didRemove.future.timeout(const Duration(seconds: 5));
      });
    } finally {
      session.library.changes.removeListener(onChange);
    }
    await tester.pumpAndSettle();
    expect(session.library.likedSongs.map((song) => song.id), [second.id]);
    expect(session.library.entries.length, 3);
    expect(row(first), findsNothing);
    expect(row(second), findsOneWidget);
    expect(row(third), findsNothing);
    expect(find.text('2 selected'), findsNothing);
  });
}
