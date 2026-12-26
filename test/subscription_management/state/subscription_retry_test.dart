import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/router.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/subscription_management/states/manage_subscriptions.dart';
import 'package:clipious/subscription_management/states/subscribe_button.dart';
import 'package:clipious/subscription_management/view/components/subscribe_button.dart';
import 'package:clipious/subscription_management/view/screens/manage_subscriptions.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RetryDetectingService extends Service {
  int subscribeCalls = 0;
  int unsubscribeCalls = 0;
  bool subscribed = false;
  bool loggedIn = false;
  bool failStatus = false;
  bool accountRouteAvailable = true;
  Completer<bool>? login;
  Completer<bool>? subscribeWrite;
  Completer<bool>? subscription;
  Completer<Channel>? channel;
  int channelReads = 0;
  int statusReads = 0;
  bool failSubscriptions = false;
  bool unsubscribeAccepted = true;
  List<Subscription> accountRows = [];

  @override
  Future<List<Subscription>> getSubscriptions() {
    if (failSubscriptions) {
      return Future.error(StateError('Instance unavailable'));
    }
    return Future.value(accountRows);
  }

  @override
  Future<bool> isLoggedIn() => login?.future ?? Future.value(loggedIn);

  @override
  Future<bool> hasSubscriptionAccount() => isLoggedIn();

  @override
  Future<bool> subscribe(String channelId) async {
    subscribeCalls++;
    if (subscribeCalls > 1) throw StateError('subscribe retried');
    return subscribeWrite?.future ?? Future.value(true);
  }

  @override
  Future<bool> unSubscribe(String channelId) async {
    unsubscribeCalls++;
    if (unsubscribeCalls > 1) throw StateError('unsubscribe retried');
    return unsubscribeAccepted;
  }

  @override
  Future<bool> isSubscribedToChannel(String channelId) {
    statusReads++;
    if (!accountRouteAvailable) {
      return Future.error(StateError('The subscription account changed.'));
    }
    if (failStatus) return Future.error(StateError('Instance unavailable'));
    return subscription?.future ?? Future.value(subscribed);
  }

  @override
  Future<Channel> getChannel(String channelId,
      {bool saveLastSeen = true, Server? serverOverride}) {
    channelReads++;
    return channel?.future ?? Future.error(StateError('Channel unavailable'));
  }
}

class _SubscriptionWriteGate extends IDbClient {
  _SubscriptionWriteGate(this._database, this._beforeWrite);

  final IDbClient _database;
  final Future<void> Function() _beforeWrite;

  @override
  String get profileId => _database.profileId;

  @override
  SettingsValue? getSettings(String name) => _database.getSettings(name);

  @override
  IDbClient forProfile(String id) =>
      _SubscriptionWriteGate(_database.forProfile(id), _beforeWrite);

  @override
  Future<void> close() async => await _database.close();

  @override
  Future<bool> isOfflineSubscribed(String channelId) =>
      _database.isOfflineSubscribed(channelId);

  @override
  Future<void> addOfflineSubscription(OfflineSubscription subscription) async {
    await _beforeWrite();
    await _database.addOfflineSubscription(subscription);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ManualSubscribeButton extends SubscribeButtonCubit {
  _ManualSubscribeButton([SubscribeButtonState? initial])
      : super(initial ?? SubscribeButtonState.init('UC123'));

  @override
  Future<void> onReady() async {}

  Future<void> load() => super.onReady();
}

class _ManualSubscriptionManager extends ManageSubscriptionCubit {
  _ManualSubscriptionManager() : super(const ManageSubscriptionsState());

  @override
  void onReady() {}
}

void main() {
  late _RetryDetectingService fakeService;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    fakeService = _RetryDetectingService();
    service = fakeService;
  });

  tearDown(() async {
    service = Service();
    await db.close();
  });

  test('subscribe button reports a state mismatch without retrying', () async {
    fakeService.loggedIn = true;
    final cubit = SubscribeButtonCubit(SubscribeButtonState.init('UC123'));
    if (cubit.state.loading) {
      await cubit.stream.firstWhere((state) => !state.loading);
    }

    await expectLater(
      cubit.setAccountSubscription(true),
      throwsA(isA<InvidiousServiceError>()),
    );

    expect(fakeService.subscribeCalls, 1);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.accountStatus, SubscriptionStatus.unavailable);
    await cubit.close();
  });

  test('subscription manager reports a stale state without retrying', () async {
    fakeService.subscribed = true;
    final cubit = ManageSubscriptionCubit(const ManageSubscriptionsState());
    if (cubit.state.loading) {
      await cubit.stream.firstWhere((state) => !state.loading);
    }

    await expectLater(
      cubit.unsubscribe('UC123'),
      throwsA(isA<InvidiousServiceError>()),
    );

    expect(fakeService.unsubscribeCalls, 1);
    expect(cubit.state.loading, isFalse);
    await cubit.close();
  });

  test('manager reports a rejected unsubscribe without reading another route',
      () async {
    fakeService.unsubscribeAccepted = false;
    fakeService.failStatus = true;
    final cubit = _ManualSubscriptionManager();
    addTearDown(cubit.close);

    await expectLater(
        cubit.unsubscribe('UC123'), throwsA(isA<InvidiousServiceError>()));
    expect(fakeService.unsubscribeCalls, 1);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.hasError, isTrue);
  });

  test('subscription status can finish after leaving the screen', () async {
    fakeService.login = Completer<bool>();
    final cubit = _ManualSubscribeButton();
    final loading = cubit.load();
    await cubit.close();
    fakeService.login!.complete(false);
    await expectLater(loading, completes);
  });

  for (final fails in [false, true]) {
    test(
        'manager refresh ${fails ? 'failure' : 'success'} after closing is safe',
        () async {
      fakeService.login = Completer<bool>();
      final cubit = _ManualSubscriptionManager();
      final loading = cubit.refreshSubs();
      await Future<void>.delayed(Duration.zero);
      await cubit.close();
      if (fails) {
        fakeService.login!.completeError(StateError('Login unavailable'));
      } else {
        fakeService.login!.complete(false);
      }
      await expectLater(loading, completes);
    });
  }

  test('manager keeps local subscriptions when the account is unavailable',
      () async {
    fakeService.loggedIn = true;
    fakeService.failSubscriptions = true;
    await db.addOfflineSubscription(
        const OfflineSubscription(channelId: 'UC123', channelName: 'Channel'));
    final cubit = _ManualSubscriptionManager();
    addTearDown(cubit.close);

    await expectLater(cubit.refreshSubs(), completes);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.isLoggedIn, isTrue);
    expect(cubit.state.offlineSubs.single.channelId, 'UC123');
    expect(cubit.state.hasError, isTrue);

    fakeService.failSubscriptions = false;
    await cubit.refreshSubs();
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.hasError, isFalse);
  });

  testWidgets(
      'manager shows local subscriptions and retry after account failure',
      (tester) async {
    fakeService.loggedIn = true;
    fakeService.failSubscriptions = true;
    await tester.runAsync(() => db.addOfflineSubscription(
        const OfflineSubscription(
            channelId: 'UC123', channelName: 'Local channel')));
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale('en'),
      home: ManageSubscriptionsScreen(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Could not fetch data'), findsOneWidget);
    await tester.tap(find.text('On device'));
    await tester.pumpAndSettle();
    expect(find.text('Local channel'), findsOneWidget);

    fakeService.failSubscriptions = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Could not fetch data'), findsNothing);
    expect(find.text('Local channel'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final onDevice in [false, true]) {
    final tab = onDevice ? 'On device' : 'Invidious account';
    testWidgets('$tab opens its channel and refreshes on return',
        (tester) async {
      fakeService.loggedIn = true;
      fakeService.accountRows = [Subscription('Account channel', 'remote')];
      await tester.runAsync(() => db.addOfflineSubscription(
          const OfflineSubscription(
              channelId: 'local', channelName: 'Local channel')));
      final router = RootStackRouter.build(routes: [
        AutoRoute(page: ManageSubscriptionsRoute.page, path: '/'),
        AutoRoute(
          path: '/channel/:channelId',
          page: PageInfo(ChannelRoute.name, builder: (data) {
            final id = data.argsAs<ChannelRouteArgs>().channelId;
            return Scaffold(appBar: AppBar(), body: Text('Opened $id'));
          }),
        ),
      ]);
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(
        routerConfig: router.config(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      final oldName = onDevice ? 'Local channel' : 'Account channel';
      await tester.tap(find.text(oldName));
      await tester.pumpAndSettle();
      expect(find.text(onDevice ? 'Opened local' : 'Opened remote'),
          findsOneWidget);

      if (onDevice) {
        await tester.runAsync(() => db.addOfflineSubscription(
            const OfflineSubscription(
                channelId: 'local', channelName: 'Renamed')));
      } else {
        fakeService.accountRows = [Subscription('Renamed', 'remote')];
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Renamed'), findsOneWidget);
      expect(find.text(oldName), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('choosing a subscription account keeps the playback selection',
      (tester) async {
    const playback = Server(url: 'https://playback.example');
    const subscriptions = Server(
        url: 'https://subscriptions.example',
        name: 'Follows',
        authToken: 'test-token');
    await tester.runAsync(() async {
      await db.upsertServer(playback);
      await db.upsertServer(subscriptions);
      await db.useServer(playback);
    });
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale('en'),
      home: ManageSubscriptionsScreen(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Use the selected instance'), findsOneWidget);
    await tester.tap(find.text('Subscription account'));
    await tester.pumpAndSettle();
    expect(find.text('https://playback.example'), findsNothing);
    await tester.tap(find.text('Follows · https://subscriptions.example'));
    await tester.pumpAndSettle();

    expect(await SubscriptionAccount.preference(db), subscriptions.accountId);
    expect(
        (await db.getCurrentlySelectedServer()).accountId, playback.accountId);
    expect(
        find.text('Follows · https://subscriptions.example'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a pending unsubscribe confirmation cannot cross account credentials',
      (tester) async {
    fakeService.loggedIn = true;
    fakeService.accountRows = [Subscription('Followed channel', 'channel')];
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ManageSubscriptionsScreen(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    SubscriptionAccount.revision.value++;
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(fakeService.unsubscribeCalls, 0);
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(fakeService.unsubscribeCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'an open device unsubscribe cannot remove another profile\'s follow',
      (tester) async {
    const channel =
        OfflineSubscription(channelId: 'same', channelName: 'Channel');
    final original = db.forProfile(db.profileId);
    final next = (await tester.runAsync(() => db.createProfile('Second')))!;
    await tester.runAsync(() async {
      await original.addOfflineSubscription(channel);
      await db.forProfile(next.id).addOfflineSubscription(channel);
    });
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ManageSubscriptionsScreen(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.clear));
    await tester.pumpAndSettle();
    await tester.runAsync(() => db.useProfile(next.id));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      expect(await original.isOfflineSubscribed('same'), isTrue);
      expect(await db.isOfflineSubscribed('same'), isTrue);
    });
  });

  testWidgets('long channel names leave both unsubscribe buttons reachable',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final longName = 'Wide Channel Name ' * 3;
    fakeService.loggedIn = true;
    fakeService.accountRows = [Subscription(longName, 'same')];
    await tester.runAsync(() => db.addOfflineSubscription(
        OfflineSubscription(channelId: 'same', channelName: longName)));
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ManageSubscriptionsScreen(),
    ));
    await tester.pumpAndSettle();
    for (final tab in ['Invidious account', 'On device']) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(Icons.clear));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('an open subscribe chooser cannot cross account credentials',
      (tester) async {
    fakeService.loggedIn = true;
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale('en'),
      home: Scaffold(
        body: Center(
          child: SubscriptionControl(
            channelId: 'UC123',
            channelName: 'Channel',
            subCount: '',
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe'));
    await tester.pumpAndSettle();
    final accountAction =
        find.widgetWithText(TextButton, 'Subscribe in account');
    final stale = tester.widget<TextButton>(accountAction).onPressed!;
    SubscriptionAccount.revision.value++;
    await tester.pumpAndSettle();
    stale();
    expect(accountAction, findsNothing);
    expect(find.text('Subscribe on this device'), findsOneWidget);
    expect(fakeService.subscribeCalls, 0);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe'));
    await tester.pumpAndSettle();
    fakeService.subscribed = true;
    await tester.tap(accountAction);
    await tester.pumpAndSettle();
    expect(fakeService.subscribeCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('offline unsubscribe waits for the visible subscription list to refresh',
      () async {
    await db.addOfflineSubscription(
        const OfflineSubscription(channelId: 'UC123', channelName: 'Channel'));
    final cubit = _ManualSubscriptionManager();
    addTearDown(cubit.close);
    await cubit.refreshSubs();
    fakeService.login = Completer<bool>();

    var completed = false;
    final removing = cubit.unsubscribeOffline('UC123').then((_) {
      completed = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);
    fakeService.login!.complete(false);
    await removing;
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.offlineSubs, isEmpty);
  });

  test('manager unsubscribe failure after closing preserves the original error',
      () async {
    fakeService.subscription = Completer<bool>();
    final cubit = _ManualSubscriptionManager();
    final removing = cubit.unsubscribe('UC123');
    await cubit.close();
    fakeService.subscription!.complete(true);

    await expectLater(removing, throwsA(isA<InvidiousServiceError>()));
  });

  test('initial status failure keeps local subscriptions and permits retry',
      () async {
    fakeService.loggedIn = true;
    fakeService.failStatus = true;
    await db.addOfflineSubscription(
        const OfflineSubscription(channelId: 'UC123', channelName: 'Channel'));
    final cubit = SubscribeButtonCubit(SubscribeButtonState.init('UC123'));
    addTearDown(cubit.close);
    await cubit.stream
        .firstWhere((state) => !state.loading)
        .timeout(const Duration(seconds: 1));
    expect(cubit.state.isOfflineSubscribed, isTrue);
    expect(cubit.state.isLoggedIn, isTrue);
    expect(cubit.state.isAccountSubscribed, isFalse);
    expect(cubit.state.accountStatus, SubscriptionStatus.unavailable);
    expect(cubit.state.canChangeAccount, isFalse);

    fakeService.failStatus = false;
    await cubit.retryAccountStatus();
    expect(cubit.state.accountStatus, SubscriptionStatus.ready);
    expect(cubit.state.isAccountSubscribed, isFalse);
    fakeService.subscribed = true;
    await cubit.setAccountSubscription(true);
    expect(cubit.state.isAccountSubscribed, isTrue);
    expect(cubit.state.loading, isFalse);
  });

  test('account subscription can finish after leaving the screen', () async {
    final cubit = _ManualSubscribeButton();
    fakeService.loggedIn = true;
    await cubit.load();
    fakeService.subscription = Completer<bool>();
    final changing = cubit.setAccountSubscription(true);
    await Future<void>.delayed(Duration.zero);
    expect(fakeService.statusReads, 2);
    await cubit.close();
    fakeService.subscription!.complete(true);
    await expectLater(changing, completes);
  });

  test('offline subscription can finish after leaving the screen', () async {
    final cubit = _ManualSubscribeButton();
    await cubit.load();
    final changing = cubit.setOfflineSubscription(true);
    await cubit.close();
    await expectLater(changing, completes);
    expect(await db.isOfflineSubscribed('UC123'), isTrue);
    expect((await db.getOfflineSubscriptions()).single.channelName, 'UC123');
  });

  test('a pending offline follow keeps its original profile', () async {
    final database = db;
    final original = database.forProfile(database.profileId);
    final next = await database.createProfile('Another person');
    final write = Completer<void>();
    db = _SubscriptionWriteGate(database, () => write.future);
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    await cubit.load();
    final changing = cubit.setOfflineSubscription(true);
    await database.useProfile(next.id);
    write.complete();

    await changing;

    expect(await original.isOfflineSubscribed('UC123'), isTrue);
    expect(await database.isOfflineSubscribed('UC123'), isFalse);
    expect(cubit.state.isOfflineSubscribed, isFalse);
  });

  test('account and offline unsubscribe share the original profile', () async {
    final original = db.forProfile(db.profileId);
    final next = await db.createProfile('Another person');
    const follow =
        OfflineSubscription(channelId: 'UC123', channelName: 'Channel');
    await original.addOfflineSubscription(follow);
    await db.forProfile(next.id).addOfflineSubscription(follow);
    fakeService.loggedIn = true;
    fakeService.subscribed = true;
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    await cubit.load();
    fakeService.subscription = Completer<bool>();
    final changing = cubit.unsubscribe();
    await db.useProfile(next.id);
    fakeService.subscription!.complete(false);

    await changing;

    expect(await original.isOfflineSubscribed('UC123'), isFalse);
    expect(await db.isOfflineSubscribed('UC123'), isTrue);
  });

  test('failed offline subscription stops loading and allows retry', () async {
    var fail = true;
    db = _SubscriptionWriteGate(db, () async {
      if (fail) throw StateError('Write failed');
    });
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    await cubit.load();
    await expectLater(cubit.setOfflineSubscription(true), throwsStateError);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.isOfflineSubscribed, isFalse);
    fail = false;
    await cubit.setOfflineSubscription(true);
    expect(cubit.state.isOfflineSubscribed, isTrue);
  });

  test('local follows update both controls while account status is pending',
      () async {
    fakeService.loggedIn = true;
    fakeService.subscription = Completer<bool>();
    final first = _ManualSubscribeButton(
        SubscribeButtonState.init('UC123', channelName: '  Channel name  '));
    final second = _ManualSubscribeButton();
    addTearDown(first.close);
    addTearDown(second.close);
    final loading = Future.wait([first.load(), second.load()]);
    await Future.wait([
      first.stream.firstWhere((state) => state.canChangeOffline),
      second.stream.firstWhere((state) => state.canChangeOffline),
    ]);
    expect(first.state.accountStatus, SubscriptionStatus.checking);
    expect(fakeService.statusReads, 2);

    final secondFollowed =
        second.stream.firstWhere((state) => state.isOfflineSubscribed);
    await first.setOfflineSubscription(true);
    await secondFollowed;
    expect(first.state.isSubscribed, isTrue);
    expect(second.state.isSubscribed, isTrue);
    expect((await db.getOfflineSubscriptions()).single.channelName,
        'Channel name');

    final firstUnfollowed =
        first.stream.firstWhere((state) => !state.isOfflineSubscribed);
    await second.setOfflineSubscription(false);
    await firstUnfollowed;
    expect(first.state.isSubscribed, isFalse);
    expect(second.state.isSubscribed, isFalse);
    expect(fakeService.channelReads, 0);
    expect(fakeService.statusReads, 2);

    fakeService.subscription!.complete(true);
    await loading;
    expect(first.state.isAccountSubscribed, isTrue);
    expect(second.state.isAccountSubscribed, isTrue);
  });

  test('duplicate writes are ignored while each destination is busy', () async {
    final write = Completer<void>();
    var deviceWrites = 0;
    db = _SubscriptionWriteGate(db, () async {
      deviceWrites++;
      await write.future;
    });
    fakeService.loggedIn = true;
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    await cubit.load();
    fakeService.subscribeWrite = Completer<bool>();

    final account = cubit.setAccountSubscription(true);
    final offline = cubit.setOfflineSubscription(true);
    expect(cubit.state.accountBusy, isTrue);
    expect(cubit.state.localBusy, isTrue);
    await cubit.setAccountSubscription(true);
    await cubit.setOfflineSubscription(true);
    expect(fakeService.subscribeCalls, 1);
    expect(deviceWrites, 1);

    write.complete();
    await offline;
    expect(cubit.state.isOfflineSubscribed, isTrue);
    expect(cubit.state.localBusy, isFalse);
    expect(cubit.state.accountBusy, isTrue);

    fakeService.subscribed = true;
    fakeService.subscribeWrite!.complete(true);
    await account;
    expect(cubit.state.isAccountSubscribed, isTrue);
    expect(cubit.state.accountBusy, isFalse);
  });

  test('an old account write does not update the current account status',
      () async {
    fakeService.loggedIn = true;
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    await cubit.load();
    fakeService.subscribeWrite = Completer<bool>();
    final following = cubit.setAccountSubscription(true);
    final newStatus = cubit.stream
        .firstWhere((state) => state.accountStatus == SubscriptionStatus.ready);
    SubscriptionAccount.revision.value++;
    await newStatus;
    expect(cubit.state.isAccountSubscribed, isFalse);
    final statusReads = fakeService.statusReads;

    fakeService.subscribeWrite!.complete(true);
    await following;
    expect(cubit.state.isAccountSubscribed, isFalse);
    expect(fakeService.statusReads, statusReads);
  });

  test('remote changes refresh the matching channel controls', () async {
    fakeService.loggedIn = true;
    final matching = _ManualSubscribeButton();
    final other = _ManualSubscribeButton(SubscribeButtonState.init('UC456'));
    addTearDown(matching.close);
    addTearDown(other.close);
    await Future.wait([matching.load(), other.load()]);
    final selection = SubscriptionAccount.currentSelection;
    final membership = SubscriptionAccount.membershipChanged;
    final change = (membership.value?.change ?? 0) + 1;

    membership.value = (
      profile: selection.profile,
      session: selection.session,
      revision: selection.revision - 1,
      preference: selection.preference,
      accountId: 'account',
      channelId: 'UC123',
      change: change,
    );
    await Future<void>.delayed(Duration.zero);
    expect(fakeService.statusReads, 2);

    fakeService.subscribed = true;
    final updated = matching.stream.firstWhere((s) => s.isAccountSubscribed);
    membership.value = (
      profile: selection.profile,
      session: selection.session,
      revision: selection.revision,
      preference: selection.preference,
      accountId: 'account',
      channelId: 'UC123',
      change: change + 1,
    );
    await updated;
    expect(fakeService.statusReads, 3);
    expect(other.state.isAccountSubscribed, isFalse);
  });

  test('missing account cannot verify an unsubscribe', () async {
    fakeService.loggedIn = true;
    fakeService.subscribed = true;
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    await cubit.load();

    fakeService.accountRouteAvailable = false;
    await expectLater(cubit.setAccountSubscription(false), throwsStateError);
    expect(cubit.state.accountStatus, SubscriptionStatus.unavailable);
  });
}
