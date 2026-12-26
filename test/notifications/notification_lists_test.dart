import 'dart:async';
import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/notifications/models/db/channel_notifications.dart';
import 'package:clipious/notifications/models/db/playlist_notifications.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/states/channel_notifications.dart';
import 'package:clipious/settings/views/components/channel_notifications.dart';
import 'package:clipious/settings/views/components/playlist_notifications.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../test_app_cubit.dart';

class _Reads extends Service {
  final requests = <Completer<Playlist>>[];
  final owners = <String?>[];
  final cursorWrites = <bool>[];
  @override
  Future<Playlist> getPublicPlaylists(String playlistId,
      {int? page,
      bool saveLastSeen = true,
      Server? serverOverride,
      bool enrichResults = false}) {
    owners.add(serverOverride?.accountId);
    cursorWrites.add(saveLastSeen);
    final response = Completer<Playlist>();
    requests.add(response);
    return response.future;
  }
}

class _Routes extends AppRouter {
  _Routes() : super(hasServer: true);
  final opened = <PageRouteInfo>[];
  VoidCallback? onPush;
  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    opened.add(route);
    onPush?.call();
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory documents;
  late Future<String> Function() path;
  final title = 'Long notification title ' * 30;
  final channel = ChannelNotification('channel', title, '', 0);
  final playlist = PlaylistNotification('playlist', 0, 0, title);

  Future<void> seed() async {
    await fileDb.upsertChannelNotification(channel);
    await fileDb.upsertPlaylistNotification(playlist);
  }

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('videre-settings-bells-');
    path = () async => documents.path;
    messenger.setMockMethodCallHandler(pathProvider, (_) => path());
    await seed();
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(pathProvider, null);
    await documents.delete(recursive: true);
  });

  const owner = Server(url: 'https://example.test', id: 'original');
  const empty = Playlist(
      playlistId: 'playlist',
      title: 'Empty',
      author: '',
      videoCount: 0,
      isListed: false);
  Future<(_Reads, _Routes)> mountPlaylist(WidgetTester tester) async {
    final previous = service;
    final reads = _Reads();
    service = reads;
    final routes = _Routes();
    late TestAppCubit app;
    await tester.runAsync(() async {
      db = await SembastSqfDb.createInMemory();
      await db.upsertServer(owner);
      app = TestAppCubit(AppState(0, owner, HomeLayout()));
      app.intentDataStreamSubscription =
          const Stream<void>.empty().listen((_) {});
      await app.initState();
    });
    addTearDown(() async {
      service = previous;
      await app.close();
      await db.close();
    });
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: StackRouterScope(
              controller: routes,
              stateHash: 0,
              child: const Scaffold(body: PlaylistNotificationList())),
        )));
    final cubit = tester
        .element(find.byType(ListView))
        .read<PlaylistNotificationListCubit>();
    await tester.runAsync(() => cubit.getNotifications());
    await tester.pump();
    return (reads, routes);
  }

  testWidgets(
      'a playlist bell shares a pending open and can retry offline failure',
      (tester) async {
    final (reads, routes) = await mountPlaylist(tester);
    final row = find.byKey(const ValueKey('playlist'));
    await tester.tap(row);
    await tester.tap(row);
    expect(reads.requests, hasLength(1));
    reads.requests.single.completeError(StateError('fixture offline'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(routes.opened, isEmpty);
    await tester.tap(row);
    reads.requests.last.complete(empty);
    await tester.pump();
    expect(reads.owners, [owner.accountId, owner.accountId]);
    expect(reads.cursorWrites, [true, true]);
    final args = (routes.opened.single as PlaylistViewRoute).args!;
    expect(args.playlist, empty);
    expect(args.canDeleteVideos, isFalse);
  });

  testWidgets(
      'opening an empty playlist acknowledges zero for its selected account',
      (tester) async {
    final (_, routes) = await mountPlaylist(tester);
    final files = fileDb.forAccount(owner);
    var traffic = 0;
    final client = MockClient((request) async {
      traffic++;
      expect(request.url.host, 'example.test');
      return http.Response(
          '{"playlistId":"playlist","title":"Empty","author":"","videoCount":0,"videos":[],"isListed":false}',
          200);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    final tap =
        tester.widget<ListTile>(find.byKey(const ValueKey('playlist'))).onTap!;
    await tester.runAsync(() async {
      await files.upsertPlaylistNotification(
          PlaylistNotification('playlist', 7, 1, 'Playlist'));
      final opened = Completer<void>();
      routes.onPush = opened.complete;
      tap();
      await opened.future.timeout(const Duration(seconds: 3));
      final cursor = await files.getPlaylistNotification('playlist');
      expect(cursor?.lastVideoCount, 0);
      expect(cursor!.timestamp, greaterThan(1));
    });
    final args = (routes.opened.single as PlaylistViewRoute).args!;
    expect(traffic, 1);
    expect(args.playlist.videoCount, 0);
    expect(args.playlist.isListed, isFalse);
    expect(args.canDeleteVideos, isFalse);
  });

  testWidgets(
      'a covered playlist bell or changed account cannot open its earlier response',
      (tester) async {
    final (reads, routes) = await mountPlaylist(tester);
    final row = find.byKey(const ValueKey('playlist'));
    await tester.tap(row);
    final remove = find.descendant(of: row, matching: find.byIcon(Icons.clear));
    await tester.tap(remove);
    await tester.pumpAndSettle();
    reads.requests.single.complete(empty);
    await tester.pump();
    expect(routes.opened, isEmpty);
    final dialog = tester.element(find.byType(AlertDialog));
    await tester.tap(find.text(AppLocalizations.of(dialog)!.cancel));
    await tester.pumpAndSettle();
    await tester.tap(row);
    const other = Server(url: 'https://example.test', id: 'other');
    await tester.runAsync(() async {
      await db.upsertServer(other);
      await db.useServer(other);
    });
    reads.requests.last.complete(empty);
    await tester.pump();
    expect(routes.opened, isEmpty);
  });

  test('older reads cannot restore deleted follows or emit after closing',
      () async {
    final stale = await Directory('${documents.path}/stale').create();
    path = () async => stale.path;
    await seed();
    path = () async => documents.path;

    Future<(bool, Object?)> check<T>(
        NotificationListCubit<T> cubit, T item) async {
      await cubit.stream.firstWhere((items) => items.isNotEmpty);
      final entered = Completer<void>();
      final release = Completer<String>();
      path = () {
        path = () async => documents.path;
        entered.complete();
        return release.future;
      };
      final older = cubit.getNotifications();
      await entered.future;
      final deleted = cubit.stream.firstWhere((items) => items.isEmpty);
      await cubit.deleteNotification(item);
      await deleted;
      release.complete(stale.path);
      await older;
      final keptDeletion = cubit.state.isEmpty;

      final pending = cubit.getNotifications();
      await cubit.close();
      try {
        await pending;
      } catch (error) {
        return (keptDeletion, error);
      }
      return (keptDeletion, null);
    }

    final channels = await check(ChannelNotificationListCubit([]), channel);
    final playlists = await check(PlaylistNotificationListCubit([]), playlist);
    expect([channels, playlists], [(true, null), (true, null)]);
  });

  testWidgets(
      'long channel and playlist names leave their remove buttons reachable',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
            body: SizedBox(
                width: 240,
                child: Column(children: [
                  Expanded(child: ChannelNotificationList()),
                  Expanded(child: PlaylistNotificationList())
                ])))));
    final lists = find.byType(ListView);
    final channels =
        tester.element(lists.first).read<ChannelNotificationListCubit>();
    final playlists =
        tester.element(lists.last).read<PlaylistNotificationListCubit>();
    await tester.runAsync(() async {
      await channels.getNotifications();
      await playlists.getNotifications();
    });
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final id in ['channel', 'playlist']) {
      final row = find.byKey(ValueKey(id));
      final remove =
          find.descendant(of: row, matching: find.byIcon(Icons.clear));
      expect(remove.hitTestable(), findsOneWidget);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      final dialog = tester.element(find.byType(AlertDialog));
      final locals = AppLocalizations.of(dialog)!;
      expect(
          find.text(id == 'channel'
              ? locals.deleteChannelNotificationTitle
              : locals.deletePlaylistNotificationTitle),
          findsOneWidget);
      await tester.tap(find.text(locals.cancel));
      await tester.pumpAndSettle();
    }
  });
}
