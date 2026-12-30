import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/home/models/home_tabs_layout.dart';
import 'package:clipious/home/models/phone_navigation.dart';
import 'package:clipious/home/views/components/home_feed_warm_host.dart';
import 'package:clipious/main.dart' as app;
import 'package:clipious/music/views/components/music_home_warm_host.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/utils/states/item_list.dart';
import 'package:clipious/videos/models/user_feed.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _App extends Cubit<AppState> implements AppCubit {
  _App(Server server) : super(AppState(0, server, HomeLayout()));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends Cubit<SettingsState> implements SettingsCubit {
  _Settings() : super(SettingsState.init());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Feeds extends Service {
  final accountReads = <bool>[];
  final popularReads = <bool>[];
  final trendingReads = <bool>[];
  Future<UserFeed>? heldPage;
  Future<List<Video>>? heldPopular;
  bool unavailable = false;

  @override
  Future<bool> isLoggedIn() async => true;

  @override
  Future<UserFeed> getUserFeed(
      {int? maxResults,
      int? page,
      bool saveLastSeen = true,
      bool enrichResults = true,
      Server? serverOverride,
      Future<void> Function(Server)? beforeRequest}) async {
    accountReads.add(saveLastSeen);
    if (unavailable) throw StateError('Subscription server is offline');
    if (heldPage case final response?) return response;
    return upload();
  }

  UserFeed upload() =>
      UserFeed([], const [Video(videoId: 'upload', title: 'Ready upload')]);

  @override
  Future<List<Video>> getPopular({bool enrichResults = true}) async {
    popularReads.add(enrichResults);
    return await heldPopular ?? <Video>[];
  }

  @override
  Future<List<Video>> getTrending(
      {String? type, bool enrichResults = true}) async {
    trendingReads.add(enrichResults);
    return [];
  }
}

void main() {
  for (final device in ['phone', 'tablet', 'TV']) {
    testWidgets(
        '$device warms configured metadata before opening Subscriptions',
        (tester) async {
      final previousService = service;
      final previousTv = app.isTv;
      final previousLifecycle = tester.binding.lifecycleState;
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pathProvider,
          (_) async => throw PlatformException(code: 'unavailable'));
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(
          previousLifecycle ?? AppLifecycleState.resumed));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      app.isTv = device == 'TV';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize =
          device == 'phone' ? const Size(390, 844) : const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final subscription = Completer<UserFeed>();
      final popular = Completer<List<Video>>();
      final feeds = _Feeds()
        ..heldPage = subscription.future
        ..heldPopular = popular.future;
      service = feeds;
      const server = Server(
          url: 'https://example.test', inUse: true, authToken: 'test-token');
      await tester.runAsync(() async {
        db = await SembastSqfDb.createInMemory();
        await db.upsertServer(server);
        await db.saveSetting(SettingsValue(homeTabsLayoutSettingName,
            HomeTabsLayout(enabledOrder: const []).encode()));
        await db.saveSetting(SettingsValue(
            phoneNavigationSettingName,
            PhoneNavigation(const [
              PhoneNavigationItem.history,
              PhoneNavigationItem.music,
              PhoneNavigationItem.search
            ], const [
              PhoneNavigationItem.subscription,
              PhoneNavigationItem.popular
            ]).encode()));
        await db.saveSetting(SettingsValue(
            device == 'TV' ? tvAppLayoutSettingName : appLayoutSettingName,
            'history,subscription,popular'));
      });
      final owner = _App(server);
      final settings = _Settings();
      addTearDown(() async {
        service = previousService;
        app.isTv = previousTv;
        await settings.close();
        await owner.close();
        await db.close();
      });

      await tester.pumpWidget(MultiBlocProvider(
          providers: [
            BlocProvider<AppCubit>.value(value: owner),
            BlocProvider<SettingsCubit>.value(value: settings),
          ],
          child: MaterialApp(
            builder: (context, child) => HomeFeedWarmHost(child: child!),
            home: Builder(
                builder: (context) => ElevatedButton(
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => HomeSubscriptionView(
                            builder: (list) => BlocProvider(
                                create: (_) => ItemListCubit<Video>(
                                    ItemListState(itemList: list)),
                                child: BlocBuilder<ItemListCubit<Video>,
                                        ItemListState<Video>>(
                                    builder: (_, state) => Text(
                                        state.items.firstOrNull?.title ??
                                            'Waiting')))),
                      )),
                      child: const Text('Open Subscriptions'),
                    )),
          )));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(find.byType(HomeSubscriptionView), findsNothing);
      expect(feeds.accountReads, isEmpty);
      expect(feeds.popularReads, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(feeds.popularReads, [false]);
      expect(feeds.accountReads, [false]);
      expect(feeds.trendingReads, isEmpty);
      final music =
          tester.widget<MusicHomeWarmHost>(find.byType(MusicHomeWarmHost));
      expect(music.enabled, device != 'TV');
      final tasks = music.initialFeeds!;
      expect(tasks.length, greaterThanOrEqualTo(2));
      bool ready = false;
      unawaited(Future.wait(tasks).then((_) => ready = true));
      if (device == 'phone') {
        popular.completeError(StateError('Unavailable popular feed'));
        await tester.pump();
        expect(ready, isFalse);
        subscription.complete(feeds.upload());
      } else {
        subscription.complete(feeds.upload());
        await tester.pump();
        expect(ready, isFalse);
        popular.complete([]);
      }
      feeds.heldPage = null;
      feeds.heldPopular = null;
      await tester.pumpAndSettle();
      expect(ready, isTrue);

      await tester.tap(find.text('Open Subscriptions'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.text('Ready upload'), findsOneWidget,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((w) => w.data)
              .toString());
      expect(feeds.accountReads, [false]);
      if (device == 'phone') {
        final cubit = tester
            .element(find.text('Ready upload'))
            .read<ItemListCubit<Video>>();
        final held = Completer<UserFeed>();
        feeds.heldPage = held.future;
        final refresh = cubit.refreshItems();
        await tester.pump();
        expect(feeds.accountReads, [false, false]);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        held.completeError(StateError('Subscription server is offline'));
        await refresh;
        await tester.pump();
        feeds.unavailable = true;
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
        expect(find.text('Ready upload'), findsOneWidget);
        expect(cubit.state.error, ItemListErrors.couldNotFetchItems);
        expect(feeds.accountReads, [false, false]);

        // A profile using the same playback server may pin a different account
        // for subscriptions. The previous account's cards must disappear.
        const other = Server(
            id: 'other', url: 'https://other.test', authToken: 'test-token-2');
        await tester.runAsync(() async {
          await db.upsertServer(other);
          await SubscriptionAccount.save(db, other.accountId);
        });
        await tester.pumpAndSettle();
        expect(find.text('Ready upload'), findsNothing);
        expect(find.text('Waiting'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
