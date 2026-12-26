import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/channels/models/channel_playlists.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/models/saved_playlist.dart';
import 'package:clipious/playlists/services/playlist_library_service.dart';
import 'package:clipious/playlists/states/playlist_list.dart';
import 'package:clipious/playlists/views/components/playlist_bookmark_button.dart';
import 'package:clipious/playlists/views/components/playlist_in_list.dart';
import 'package:clipious/playlists/views/components/playlist_list.dart';
import 'package:clipious/playlists/views/components/playlist_thumbnail.dart';
import 'package:clipious/playlists/views/tv/screens/playlist_grid.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/paginated_list.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _App extends AppCubit {
  _App() : super(AppState(0, null, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  onReady() {}

  @override
  initState() {}
}

class _FailingWrite implements IDbClient {
  final IDbClient database;
  _FailingWrite(this.database);

  @override
  String get profileId => database.profileId;

  @override
  IDbClient forProfile(String id) => this;

  @override
  SettingsValue? getSettings(String name) => database.getSettings(name);

  @override
  Future<void> saveSetting(SettingsValue setting) async =>
      throw StateError('Disk unavailable');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PendingWrite implements IDbClient {
  final IDbClient database;
  final pending = Completer<void>();
  var writes = 0;

  _PendingWrite(this.database);

  @override
  String get profileId => database.profileId;

  @override
  IDbClient forProfile(String id) => this;

  @override
  SettingsValue? getSettings(String name) => database.getSettings(name);

  @override
  Future<void> saveSetting(SettingsValue setting) async {
    writes++;
    await pending.future;
    await database.saveSetting(setting);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Router extends AppRouter {
  PageRouteInfo? pushed;
  final returned = Completer<void>();

  _Router() : super(hasServer: true);

  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) {
    pushed = route;
    return returned.future.then<T?>((_) => null);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late _App app;
  const source = Playlist(
      playlistId: 'PLsaved',
      title: 'A saved playlist',
      author: 'Creator',
      videoCount: 0);
  const reference = PlaylistReference(
      kind: PlaylistSourceKind.public,
      playlistId: 'PLsaved',
      profileId: 'default');

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    db = database;
    app = _App();
  });

  tearDown(() async {
    await app.close();
    await database.close();
  });

  Widget host(Widget child) => BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: child),
        ),
      );

  testWidgets('save button updates immediately and removes the same bookmark',
      (tester) async {
    await tester.pumpWidget(host(
        const PlaylistBookmarkButton(playlist: source, reference: reference)));
    expect(find.text('Save playlist'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('playlist-bookmark')));
    await tester.pumpAndSettle();
    final library =
        PlaylistLibraryService.forProfile(database, database.profileId);
    expect(library.contains(reference), isTrue);
    expect(find.text('Saved'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('playlist-bookmark')));
    await tester.pumpAndSettle();
    expect(library.contains(reference), isFalse);
    expect(find.text('Save playlist'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed save stays unsaved and displays retry guidance',
      (tester) async {
    db = _FailingWrite(database);
    await tester.pumpWidget(host(
        const PlaylistBookmarkButton(playlist: source, reference: reference)));
    await tester.tap(find.byKey(const ValueKey('playlist-bookmark')));
    await tester.pumpAndSettle();
    expect(find.text('Save playlist'), findsOneWidget);
    expect(find.text('Could not update saved playlists. Try again.'),
        findsOneWidget);
    expect(
        PlaylistLibraryService.forProfile(database, database.profileId).entries,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pending save disables repeated taps until persisted',
      (tester) async {
    final pending = _PendingWrite(database);
    db = pending;
    await tester.pumpWidget(host(
        const PlaylistBookmarkButton(playlist: source, reference: reference)));
    await tester.tap(find.byKey(const ValueKey('playlist-bookmark')));
    await tester.pump();
    expect(pending.writes, 1);
    expect(
        tester
            .widget<OutlinedButton>(
                find.byKey(const ValueKey('playlist-bookmark')))
            .onPressed,
        isNull);
    pending.pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);
    expect(pending.writes, 1);
  });

  testWidgets('library retains saved cards while remote listing is unavailable',
      (tester) async {
    final library =
        PlaylistLibraryService.forProfile(database, database.profileId);
    await tester.runAsync(
        () => library.save(SavedPlaylist.fromPlaylist(source, reference)));
    await tester.pumpWidget(host(PlaylistList(
        paginatedList:
            SingleEndpointList(() async => throw StateError('Offline')),
        includeSavedPlaylists: true,
        canDeleteVideos: true)));
    await tester.pumpAndSettle();
    expect(find.text(source.title), findsOneWidget);
    expect(find.textContaining('Saved on this device'), findsOneWidget);
    final card = tester.widget<PlaylistInList>(find.byType(PlaylistInList));
    expect(card.reference, reference);
    expect(card.canDeleteVideos, isFalse);
    await tester.runAsync(() => library.remove(reference));
    await tester.pumpAndSettle();
    expect(find.text(source.title), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search and channel playlist lists do not include saved library',
      (tester) async {
    final library =
        PlaylistLibraryService.forProfile(database, database.profileId);
    await tester.runAsync(
        () => library.save(SavedPlaylist.fromPlaylist(source, reference)));
    await tester.pumpWidget(host(PlaylistList(
        paginatedList: FixedItemList<Playlist>([]), canDeleteVideos: false)));
    await tester.pumpAndSettle();
    expect(find.text(source.title), findsNothing);
    expect(find.byType(PlaylistInList), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('updated playlist metadata replaces the previous card artwork',
      (tester) async {
    const first = Video(videoId: 'first');
    const second = Video(videoId: 'second');
    final playlist = ValueNotifier(source.copyWith(
      playlistId: 'local:artwork',
      videoCount: 2,
      videos: [first, second],
    ));
    addTearDown(playlist.dispose);
    await tester.pumpWidget(host(ValueListenableBuilder(
      valueListenable: playlist,
      builder: (context, current, _) =>
          PlaylistInList(playlist: current, canDeleteVideos: true),
    )));
    await tester.pumpAndSettle();

    List<Video> artwork() => tester
        .widget<PlaylistThumbnails>(find.byType(PlaylistThumbnails))
        .videos;
    expect(artwork(), [first, second]);
    playlist.value = playlist.value.copyWith(videoCount: 1, videos: [second]);
    await tester.pumpAndSettle();
    expect(artwork(), [second]);
    playlist.value = playlist.value.copyWith(videoCount: 0, videos: []);
    await tester.pumpAndSettle();
    expect(artwork(), isEmpty);
  });

  for (final tv in [false, true]) {
    testWidgets('${tv ? 'TV' : 'phone'} retries the failed playlist page',
        (tester) async {
      tester.view.physicalSize =
          tv ? const Size(960, 540) : const Size(400, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final requests = <String?>[];
      final second =
          source.copyWith(playlistId: 'PLsecond', title: 'Second page');
      final pages = ContinuationList<Playlist>((cursor) async {
        requests.add(cursor);
        if (requests.length.isOdd) throw StateError('Offline');
        return cursor == null
            ? ChannelPlaylists([source], 'next')
            : ChannelPlaylists([second], null);
      });
      await tester.pumpWidget(host(tv
          ? TvPlaylistGridScreen(playlistList: pages)
          : PlaylistList(paginatedList: pages, canDeleteVideos: false)));
      await tester.pumpAndSettle();

      Future<void> press(String label) async {
        final action = find.text(label);
        if (tv) {
          Focus.of(tester.element(action)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
        } else {
          await tester.tap(action);
        }
        await tester.pumpAndSettle();
      }

      await press('Retry');
      expect(find.text(source.title), findsOneWidget);
      await press('Load more');
      expect(find.text(source.title), findsOneWidget);
      await press('Retry');
      expect(find.text(source.title), findsOneWidget);
      expect(find.text(second.title), findsOneWidget);
      expect(find.text('Load more'), findsNothing);
      expect(requests, [null, null, 'next', 'next']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('returning from a read-only playlist preserves the loaded pages',
      (tester) async {
    tester.view.physicalSize = const Size(400, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = _Router();
    addTearDown(router.dispose);
    final requests = <String?>[];
    final second =
        source.copyWith(playlistId: 'PLsecond', title: 'Second page');
    final pages = ContinuationList<Playlist>((cursor) async {
      requests.add(cursor);
      return cursor == null
          ? ChannelPlaylists([source], 'next')
          : ChannelPlaylists([second], null);
    });
    await tester.pumpWidget(host(StackRouterScope(
      controller: router,
      stateHash: 0,
      child: PlaylistList(paginatedList: pages, canDeleteVideos: false),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(second.title));
    expect(router.pushed?.routeName, PlaylistViewRoute.name);
    router.returned.complete();
    await tester.pumpAndSettle();
    expect(find.text(second.title), findsOneWidget);
    expect(requests, [null, 'next']);
  });

  testWidgets('opening a saved library card preserves its source reference',
      (tester) async {
    final router = _Router();
    addTearDown(router.dispose);
    final library =
        PlaylistLibraryService.forProfile(database, database.profileId);
    await tester.runAsync(
        () => library.save(SavedPlaylist.fromPlaylist(source, reference)));
    await tester.pumpWidget(host(StackRouterScope(
      controller: router,
      stateHash: 0,
      child: PlaylistList(
          paginatedList: FixedItemList<Playlist>([]),
          includeSavedPlaylists: true,
          canDeleteVideos: true),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text(source.title));
    expect(router.pushed?.routeName, PlaylistViewRoute.name);
    final args = router.pushed!.args as PlaylistViewRouteArgs;
    expect(args.reference, reference);
    expect(args.canDeleteVideos, isFalse);
    expect(args.bookmarkOwner, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'server bookmark card keeps delete ownership and read-only videos',
      (tester) async {
    const server = Server(url: 'https://instance.example', id: 'owner');
    app.setServer(server);
    final router = _Router();
    addTearDown(router.dispose);
    await tester.pumpWidget(host(StackRouterScope(
      controller: router,
      stateHash: 0,
      child: PlaylistList(
          paginatedList: FixedItemList<Playlist>([
            source.copyWith(type: invidiousPlaylist),
          ]),
          includeSavedPlaylists: true,
          canDeleteVideos: true),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text(source.title));
    final args = router.pushed!.args as PlaylistViewRouteArgs;
    expect(args.reference, reference);
    expect(args.canDeleteVideos, isFalse);
    expect(args.bookmarkOwner?.accountId, server.accountId);
    expect(args.bookmarkOwner?.origin, server.url);
    expect(tester.takeException(), isNull);
  });

  for (final tv in [false, true]) {
    testWidgets(
        '${tv ? 'TV' : 'phone'} library drops stale account rows and keeps local and saved playlists',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const guest =
          Server(url: 'https://instance.example', id: 'owner', inUse: true);
      final signedIn = guest.copyWith(authToken: 'fixture');
      app.setServer(guest);
      final library =
          PlaylistLibraryService.forProfile(database, database.profileId);
      await tester.runAsync(
          () => library.save(SavedPlaylist.fromPlaylist(source, reference)));
      final local = source.copyWith(playlistId: 'local:device', title: 'Local');
      final owned = source.copyWith(
          playlistId: 'IVPowned', title: 'Owned', type: invidiousPlaylist);
      final pending = Completer<List<Playlist>>();
      var calls = 0;
      final endpoint = SingleEndpointList<Playlist>(() async {
        switch (++calls) {
          case 2:
            return [local, owned];
          case 3:
            return pending.future;
          default:
            return [local];
        }
      });
      await tester.pumpWidget(host(tv
          ? TvPlaylistGridScreen(
              playlistList: endpoint, includeSavedPlaylists: true)
          : PlaylistList(
              paginatedList: endpoint,
              includeSavedPlaylists: true,
              canDeleteVideos: true)));
      await tester.pumpAndSettle();
      expect(find.text('Owned'), findsNothing);
      PlaylistLibraryService.credentialsChanged(database, guest, signedIn);
      await tester.pumpAndSettle();
      expect(find.text('Owned'), findsOneWidget);
      final renewed = signedIn.copyWith(authToken: 'renewed-fixture');
      PlaylistLibraryService.credentialsChanged(database, signedIn, renewed);
      await tester.pump();
      await tester.pump();
      expect(find.text('Local'), findsOneWidget);
      expect(find.text(source.title), findsOneWidget);
      expect(find.text('Owned'), findsNothing);
      PlaylistLibraryService.credentialsChanged(database, renewed, guest);
      await tester.pumpAndSettle();
      pending.complete([local, owned]);
      await tester.pumpAndSettle();
      expect(calls, 4);
      expect(find.text('Owned'), findsNothing);
      expect(find.text('Local'), findsOneWidget);
      expect(find.text(source.title), findsOneWidget);
    });

    testWidgets('${tv ? 'TV' : 'phone'} library refreshes after detail returns',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      app.setServer(const Server(url: 'https://instance.example', id: 'owner'));
      final router = _Router();
      addTearDown(router.dispose);
      var remote = [source.copyWith(type: invidiousPlaylist)];
      var requests = 0;
      final endpoint = SingleEndpointList<Playlist>(() async {
        requests++;
        return remote;
      });
      await tester.pumpWidget(host(StackRouterScope(
        controller: router,
        stateHash: 0,
        child: tv
            ? TvPlaylistGridScreen(
                playlistList: endpoint, includeSavedPlaylists: true)
            : PlaylistList(
                paginatedList: endpoint,
                includeSavedPlaylists: true,
                canDeleteVideos: true),
      )));
      await tester.pumpAndSettle();
      if (tv) {
        Focus.of(tester.element(find.text(source.title))).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
      } else {
        await tester.tap(find.text(source.title));
      }
      expect(router.pushed?.routeName,
          tv ? TvPlaylistRoute.name : PlaylistViewRoute.name);
      if (tv) {
        final args = router.pushed!.args as TvPlaylistRouteArgs;
        expect(args.canDeleteVideos, isFalse);
        expect(args.bookmarkOwner?.accountId, 'owner');
      }
      remote = [];
      router.returned.complete();
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(find.byType(PlaylistInList), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('long TV playlist grids construct cards on demand',
      (tester) async {
    var response = Completer<List<Playlist>>();
    await tester.pumpWidget(host(TvPlaylistGridScreen(
      playlistList: SingleEndpointList(() => response.future),
    )));
    GridView grid() => tester.widget<GridView>(find.byType(GridView));
    expect(grid().childrenDelegate.estimatedChildCount, 10);

    final rows = List.generate(
        2000, (i) => source.copyWith(playlistId: 'PL$i', title: 'Playlist $i'));
    response.complete(rows);
    await tester.pumpAndSettle();
    final delegate = grid().childrenDelegate;
    expect(delegate, isA<SliverChildBuilderDelegate>());
    expect(delegate.estimatedChildCount, rows.length);
    expect(find.text('Playlist 0'), findsOneWidget);
    expect(find.text('Playlist 1999'), findsNothing);

    response = Completer<List<Playlist>>();
    final cubit =
        tester.element(find.byType(GridView)).read<PlaylistListCubit>();
    final refresh = cubit.refreshPlaylists();
    await tester.pump();
    await tester.pump();
    expect(grid().childrenDelegate.estimatedChildCount, rows.length + 10);
    expect(find.text('Playlist 0'), findsOneWidget);
    response.complete(rows);
    await refresh;
    await tester.pumpAndSettle();
    expect(grid().childrenDelegate.estimatedChildCount, rows.length);
    final controller = grid().controller!;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('Playlist 1999'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV library refresh preserves focused bookmark through reorder',
      (tester) async {
    const server = Server(url: 'https://instance.example', id: 'owner');
    app.setServer(server);
    final router = _Router();
    addTearDown(router.dispose);
    final bookmark = source.copyWith(type: invidiousPlaylist);
    final other =
        source.copyWith(playlistId: 'PLother', title: 'Another playlist');
    var rows = [bookmark, other];
    await tester.pumpWidget(host(StackRouterScope(
      controller: router,
      stateHash: 0,
      child: TvPlaylistGridScreen(
          includeSavedPlaylists: true,
          playlistList: SingleEndpointList(() async => rows)),
    )));
    await tester.pumpAndSettle();
    final title = find.text(source.title);
    final focus = Focus.of(tester.element(title));
    focus.requestFocus();
    await tester.pumpAndSettle();
    final previous = tester.getCenter(title);
    rows = [other, bookmark];
    final cubit = tester.element(title).read<PlaylistListCubit>();
    await cubit.refreshPlaylists();
    await tester.pumpAndSettle();
    expect(tester.getCenter(title).dx, greaterThan(previous.dx));
    expect(Focus.of(tester.element(title)), same(focus));
    expect(focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    final args = router.pushed!.args as TvPlaylistRouteArgs;
    expect(args.reference, reference);
    expect(args.bookmarkOwner?.accountId, server.accountId);
    expect(args.canDeleteVideos, isFalse);
    router.returned.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow TV grid shows and opens the empty Watch Later card',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 540);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = _Router();
    addTearDown(router.dispose);
    const watchLater = Playlist(
      playlistId: localWatchLaterId,
      title: 'Watch later',
      author: '',
      videoCount: 0,
    );
    await tester.pumpWidget(host(StackRouterScope(
      controller: router,
      stateHash: 0,
      child: TvPlaylistGridScreen(
        playlistList: FixedItemList([watchLater]),
        includeSavedPlaylists: true,
      ),
    )));
    await tester.pumpAndSettle();

    final title = find.text('Watch Later');
    Focus.of(tester.element(title)).requestFocus();
    await tester.pumpAndSettle();
    final bounds = tester.getRect(find.byType(PlaylistInList));
    final titleBounds = tester.getRect(title);
    final details = tester.getRect(find.text('On this device · No videos'));
    expect(titleBounds.height, greaterThan(0));
    expect(details.bottom, lessThanOrEqualTo(bounds.bottom));
    expect(tester.takeException(), isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(router.pushed?.routeName, TvPlaylistRoute.name);
    final args = router.pushed!.args as TvPlaylistRouteArgs;
    expect(args.playlist.playlistId, localWatchLaterId);
    router.returned.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('TV search cards open without a playlist library provider',
      (tester) async {
    final router = _Router();
    addTearDown(router.dispose);
    await tester.pumpWidget(host(StackRouterScope(
      controller: router,
      stateHash: 0,
      child: const SizedBox(
        width: 380,
        height: 320,
        child: PlaylistInList(
            playlist: source, canDeleteVideos: false, isTv: true),
      ),
    )));
    await tester.pumpAndSettle();
    Focus.of(tester.element(find.text(source.title))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(router.pushed?.routeName, TvPlaylistRoute.name);
    router.returned.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
