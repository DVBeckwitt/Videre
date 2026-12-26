import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' as app_main;
import 'package:clipious/player/states/player.dart';
import 'package:clipious/player/views/tv/screens/tv_player_view.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/playlists/views/tv/screens/playlist.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/views/tv/components/video_item.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test_app_cubit.dart';
import '../test_player_cubit.dart';
import '../test_settings_cubit.dart';

const _choice =
    Server(id: 'backup', name: 'Saved backup', url: 'https://backup.example');

class _Player extends TestPlayerCubit {
  _Player(super.initialState, super.settings);

  final pickerEntries = <String?>[];

  @override
  bool canPlayVideoOnInstance(Video video) => video.canRoutePublicly;

  @override
  Future<List<Server>> playbackInstanceChoicesForVideo(Video video) async {
    pickerEntries.add(video.queueEntryId);
    return [_choice];
  }
}

class _PendingServer extends Fake implements IDbClient {
  final IDbClient owner;
  _PendingServer(this.owner);
  final selected = Completer<Server>();

  @override
  String get profileId => owner.profileId;

  @override
  IDbClient forProfile(String id) =>
      id == profileId ? this : owner.forProfile(id);

  @override
  SettingsValue? getSettings(String name) => owner.getSettings(name);

  @override
  double getVideoProgress(String videoId) => owner.getVideoProgress(videoId);

  @override
  Server? getAccount(String accountId) => owner.getAccount(accountId);

  @override
  Future<void> upsertServer(Server server) async => owner.upsertServer(server);

  @override
  Future<Server> getCurrentlySelectedServer() => selected.future;
}

class _RouteRecorder extends AppRouter {
  _RouteRecorder() : super(hasServer: true);

  final pushes = <PageRouteInfo>[];

  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    pushes.add(route);
    return null;
  }
}

class _Navigator extends Navigator {
  const _Navigator({super.key, required super.onGenerateRoute});

  @override
  NavigatorState createState() => _NavigatorState();
}

// Observe the selected TV route without starting a platform media decoder.
class _NavigatorState extends NavigatorState {
  final playerRoutes = <Route<dynamic>>[];

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (route.settings.name == TvPlayerRoute.name) {
      playerRoutes.add(route);
      return Future<T?>.value();
    }
    return super.push(route);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestAppCubit app;
  late TestSettingsCubit settings;
  late _Player player;
  setUp(() async {
    app_main.darkColorScheme = const ColorScheme.dark();
    db = await SembastSqfDb.createInMemory();
    app = TestAppCubit(AppState(0, null, HomeLayout()));
    await app.initState();
    app.intentDataStreamSubscription =
        const Stream<void>.empty().listen((_) {});
    settings = TestSettingsCubit(SettingsState.init(), app);
    player = _Player(PlayerState.init(null), settings);
  });
  tearDown(() async {
    await player.close();
    await settings.close();
    await app.close();
    await db.close();
  });
  testWidgets('TV playlist metadata fits 720 by 360', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, 360);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const TvPlaylistScreen(
          canDeleteVideos: true,
          playlist: Playlist(
            title: 'Test playlist',
            playlistId: 'local:review',
            author: '',
            videoCount: 1,
            videos: [
              Video(videoId: 'example', title: 'Example', lengthSeconds: 60)
            ],
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final details in [false, true]) {
    final action = details ? 'details' : 'playback';
    testWidgets(
        'TV playlist $action waits for a visible route before navigating',
        (tester) async {
      final original = db;
      await tester.runAsync(() async => original.upsertServer(_choice));
      final pending = _PendingServer(original.forProfile(original.profileId));
      db = pending;
      addTearDown(() => db = original);
      final router = _RouteRecorder();
      const row = Video(
          videoId: 'example',
          title: 'Example',
          queueEntryId: 'selected',
          isListed: true);
      const playlist = Playlist(
          title: 'Test playlist',
          playlistId: 'local:review',
          author: '',
          videoCount: 1,
          videos: [row]);
      await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider<AppCubit>.value(value: app),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<PlayerCubit>.value(value: player),
        ],
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Navigator(
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => StackRouterScope(
                        controller: router,
                        stateHash: 0,
                        child: const TvPlaylistScreen(
                            playlist: playlist, canDeleteVideos: false))))),
      ));
      await tester.pump();

      final card = find.byType(TvVideoItem);
      final detailsLabel =
          AppLocalizations.of(tester.element(card))!.playlistViewDetails;
      final control = details
          ? find.text(detailsLabel)
          : find
              .descendant(of: card, matching: find.byType(GestureDetector))
              .first;
      Future<void> select() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
      }

      Focus.of(tester.element(control)).requestFocus();
      await tester.pump();
      await select();
      expect(router.pushes, isEmpty);
      unawaited(showDialog<void>(
          context: tester.element(control),
          builder: (_) => const AlertDialog(title: Text('Newer dialog'))));
      await tester.pump();
      pending.selected.complete(_choice);
      await tester.pumpAndSettle();
      expect(find.text('Newer dialog').hitTestable(), findsOneWidget);
      expect(router.pushes, isEmpty);

      Navigator.pop(tester.element(find.text('Newer dialog')));
      await tester.pumpAndSettle();
      await select();
      final route = router.pushes.single;
      if (details) {
        expect(route.routeName, TvVideoRoute.name);
        expect((route.args as TvVideoRouteArgs).videoId, row.videoId);
      } else {
        expect(route.routeName, TvPlayerRoute.name);
        final args = route.args as TvPlayerRouteArgs;
        expect(args.skipUnavailableOnStart, isFalse);
        expect(args.videos[args.startIndex].queueEntryId, row.queueEntryId);
        expect(args.playlistReference?.playlistId, playlist.playlistId);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('TV held Select opens an instance for the exact playlist row',
      (tester) async {
    const first = Video(
        videoId: 'repeated001',
        queueEntryId: 'first',
        title: 'First occurrence',
        isListed: true);
    const second = Video(
        videoId: 'repeated001',
        queueEntryId: 'second',
        title: 'Second occurrence',
        isListed: true);
    const playlist = Playlist(
        title: 'Saved TV playlist',
        playlistId: 'local:tv-instance',
        author: '',
        videoCount: 2,
        videos: [first, second]);
    final navigator = GlobalKey<_NavigatorState>();
    await tester.pumpWidget(MultiBlocProvider(
      providers: [
        BlocProvider<AppCubit>.value(value: app),
        BlocProvider<SettingsCubit>.value(value: settings),
        BlocProvider<PlayerCubit>.value(value: player),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: _Navigator(
          key: navigator,
          onGenerateRoute: (settings) => MaterialPageRoute<void>(
            settings: settings,
            builder: (_) => const TvPlaylistScreen(
                playlist: playlist, canDeleteVideos: false),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final card = find.byWidgetPredicate((widget) =>
        widget is TvVideoItem && widget.video.queueEntryId == 'second');
    final rowContext = tester.element(find
        .descendant(of: card, matching: find.byType(GestureDetector))
        .first);
    Focus.of(rowContext).requestFocus();
    await tester.pumpAndSettle();
    expect(find.text('Hold Select for playback options'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(kLongPressTimeout);
    expect(player.pickerEntries, isEmpty);
    expect(navigator.currentState!.playerRoutes, isEmpty);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(player.pickerEntries, ['second']);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(navigator.currentState!.playerRoutes, isEmpty);

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    final route =
        navigator.currentState!.playerRoutes.single as MaterialPageRoute<void>;
    expect(route.settings.name, TvPlayerRoute.name);
    final screen = route.builder(rowContext) as TvPlayerScreen;
    expect(screen.playlistReference?.kind, PlaylistSourceKind.local);
    expect(screen.playlistReference?.playlistId, playlist.playlistId);
    expect(screen.playlistLoader?.reference, screen.playlistReference);
    expect(screen.videos.map((row) => row.queueEntryId), ['first', 'second']);
    expect(screen.startIndex, 1);
    expect(screen.skipUnavailableOnStart, isFalse);
    route.dispose();
    await tester.pumpWidget(const SizedBox());
  });
}
