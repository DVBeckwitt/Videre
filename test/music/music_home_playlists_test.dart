import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/views/components/music_home_playlists.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/models/saved_playlist.dart';
import 'package:clipious/playlists/services/playlist_library_service.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _App extends Cubit<AppState> implements AppCubit {
  _App() : super(AppState(0, null, HomeLayout(), profileId: db.profileId));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends SettingsCubit {
  _Settings(AppCubit app) : super(SettingsState.init(), app);
  @override
  void onReady() {}
}

class _CountingService extends Service {
  int localReads = 0;

  @override
  List<Playlist> getLocalPlaylists({IDbClient? database}) {
    localReads++;
    return super.getLocalPlaylists(database: database);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

  test(
      'playlist choices keep same-ID account bookmarks distinct and drop a removed owner',
      () async {
    final bookmarks = PlaylistLibraryService.forProfile(db, db.profileId);
    const one = Server(url: 'https://example.test', id: 'one');
    const two = Server(url: 'https://example.test', id: 'two');
    for (final account in [one, two]) {
      await db.upsertServer(account);
      final ref = PlaylistReference(
          kind: PlaylistSourceKind.account,
          profileId: db.profileId,
          accountId: account.accountId,
          origin: account.url,
          playlistId: 'IVP_shared');
      await bookmarks.save(SavedPlaylist(
          reference: ref, title: account.accountId, videoCount: 0));
    }
    expect(musicHomePlaylistChoices(db).map((r) => r.accountId),
        unorderedEquals(['one', 'two']));
    await db.deleteServerById(one);
    expect(musicHomePlaylistChoices(db).map((r) => r.accountId), ['two']);
  });

  test('catalog playlist pins follow the source of the opened collection',
      () async {
    const one = Server(url: 'https://example.test', id: 'one');
    const two = Server(url: 'https://example.test', id: 'two');
    await db.upsertServer(one);
    await db.upsertServer(two);
    const id = 'PL_home_catalog';
    final savedSource = WatchVideoAccount.fromServer(one);
    final currentSource = WatchVideoAccount.fromServer(two);
    await MusicLibraryService.forProfile(db, db.profileId).save(
        MusicLibraryEntry.collection(
            MusicCollection(
                id: id, title: 'Unverified', catalogAccount: savedSource),
            album: false));

    final public = musicHomeCatalogReference(
        MusicCollection(
            id: id,
            title: 'Public',
            catalogAccount: currentSource,
            isListed: true),
        db);
    expect(public?.kind, PlaylistSourceKind.public);
    expect(public?.displayTitle, 'Public');
    expect(
        musicHomeCatalogReference(
            MusicCollection(
                id: id,
                title: 'From another account',
                catalogAccount: currentSource),
            db),
        isNull);
    expect(
        musicHomeCatalogReference(
                MusicCollection(
                    id: id, title: 'Unverified', catalogAccount: savedSource),
                db)
            ?.accountId,
        one.accountId);
  });

  testWidgets('pinned chips share local reads and public pins need none',
      (tester) async {
    final previous = service;
    final counting = _CountingService();
    service = counting;
    addTearDown(() => service = previous);

    const public = PlaylistReference(
        kind: PlaylistSourceKind.public,
        playlistId: 'PL_public',
        profileId: 'default',
        displayTitle: 'Public pin');
    final pins = await tester.runAsync(() async {
      final local = <PlaylistReference>[];
      for (final name in ['First', 'Second']) {
        final id = await service.createLocalPlaylistWithEntries(name, []);
        local.add(PlaylistReference(
            kind: PlaylistSourceKind.local,
            profileId: db.profileId,
            playlistId: id!));
      }
      return [local.first, public, local.last];
    });
    await tester.runAsync(() => settings
        .updateMusicLayout((layout) => layout.copyWith(homePins: pins!)));
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
        ],
        child: const MaterialApp(
            home: Scaffold(body: MusicHomePinnedPlaylists()))));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Public pin'), findsOneWidget);

    final library = MusicLibraryService.forProfile(db, db.profileId);
    counting.localReads = 0;
    library.notifyChanged();
    await tester.pump();
    expect(counting.localReads, 1);

    await tester.runAsync(() => settings
        .updateMusicLayout((layout) => layout.copyWith(homePins: [public])));
    counting.localReads = 0;
    await tester.pumpAndSettle();
    expect(find.text('Public pin'), findsOneWidget);
    expect(find.text('First'), findsNothing);
    expect(counting.localReads, 0);
  });

  testWidgets(
      'a pinned playlist and song row follow local rename, visibility, and deletion',
      (tester) async {
    const song = Video(
        videoId: 'aaaaaaaaaaa',
        title: 'Song',
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));
    const hidden = Video(
        videoId: 'bbbbbbbbbbb',
        title: 'Hidden',
        musicMetadata: MusicMetadata(title: 'Hidden', artist: 'Artist'));
    final id = await tester.runAsync(() =>
        service.createLocalPlaylistWithEntries('Original', [song, hidden]));
    final ref = PlaylistReference(
        kind: PlaylistSourceKind.local,
        profileId: db.profileId,
        playlistId: id!);
    await tester.runAsync(() async {
      await settings.updateMusicLayout(
          (layout) => addMusicHomePin(layout.copyWith(homeSections: []), ref));
      await MusicVisibility.forProfile(db, db.profileId)
          .setHiddenInPlaylist(ref, hidden.videoId, true);
    });
    expect(settings.state.musicLayout.homeSections,
        [const MusicHomeSection.listenNow()]);
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
        ],
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
                body: Column(children: [
              const MusicHomePinnedPlaylists(),
              MusicHomePlaylistSection(reference: ref)
            ])))));
    await tester.pumpAndSettle();
    expect(find.text('Original'), findsNWidgets(2));
    expect(find.text('Song'), findsOneWidget);
    expect(find.text('Hidden'), findsNothing);
    final library = MusicLibraryService.forProfile(db, db.profileId);
    await tester.runAsync(() async {
      await service.renameLocalPlaylist(ref, 'Renamed', isCurrent: () => true);
      library.notifyChanged();
    });
    await tester.pumpAndSettle();
    expect(find.text('Renamed'), findsNWidgets(2));
    await tester.runAsync(() async {
      await service.deleteMusicPlaylist(ref.playlistId, isCurrent: () => true);
      library.notifyChanged();
    });
    await tester.pumpAndSettle();
    expect(find.text('Renamed'), findsNothing);
    expect(find.text('Song'), findsNothing);
  });
}
