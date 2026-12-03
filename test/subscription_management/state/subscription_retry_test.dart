import 'dart:async';

import 'package:clipious/channels/models/channel.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/subscription_management/models/subscription.dart';
import 'package:clipious/subscription_management/services/subscription_account.dart';
import 'package:clipious/subscription_management/states/manage_subscriptions.dart';
import 'package:clipious/subscription_management/states/subscribe_button.dart';
import 'package:clipious/subscription_management/view/components/subscribe_button.dart';
import 'package:clipious/subscription_management/view/screens/manage_subscriptions.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _RetryDetectingService extends Service {
  int subscribeCalls = 0;
  int unsubscribeCalls = 0;
  bool subscribed = false;
  bool loggedIn = false;
  bool failStatus = false;
  Completer<bool>? login;
  Completer<bool>? subscription;
  Completer<Channel>? channel;
  int channelReads = 0;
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
    return true;
  }

  @override
  Future<bool> unSubscribe(String channelId) async {
    unsubscribeCalls++;
    if (unsubscribeCalls > 1) throw StateError('unsubscribe retried');
    return unsubscribeAccepted;
  }

  @override
  Future<bool> isSubscribedToChannel(String channelId) {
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

  testWidgets('an open subscribe chooser cannot cross account credentials',
      (tester) async {
    fakeService.loggedIn = true;
    fakeService.login = Completer<bool>();
    fakeService.channel = Completer<Channel>();
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: BlocProvider(
        lazy: false,
        create: (_) => SubscribeButtonCubit(SubscribeButtonState.init('UC123')),
        child: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () =>
                          SubscribeButton.showSubscriptionSheet(context),
                      child: const Text('Open subscription options')),
                )),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open subscription options'));
    await tester.pump();
    expect(fakeService.channelReads, 0);
    fakeService.login!.complete(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open subscription options'));
    await tester.pumpAndSettle();
    SubscriptionAccount.revision.value++;
    await tester.pumpAndSettle();
    fakeService.subscribed = true;
    await tester.tap(find.text('Invidious account'));
    await tester.pumpAndSettle();
    expect(fakeService.subscribeCalls, 0);
    await tester.tap(find.text('Open subscription options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invidious account'));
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

    fakeService.failStatus = false;
    fakeService.subscribed = true;
    await cubit.setAccountSubscription(true);
    expect(cubit.state.isAccountSubscribed, isTrue);
    expect(cubit.state.loading, isFalse);
  });

  test('account subscription can finish after leaving the screen', () async {
    final cubit = _ManualSubscribeButton();
    fakeService.subscription = Completer<bool>();
    final changing = cubit.setAccountSubscription(true);
    await cubit.close();
    fakeService.subscription!.complete(true);
    await expectLater(changing, completes);
  });

  test('offline subscription can finish after leaving the screen', () async {
    final cubit = _ManualSubscribeButton();
    fakeService.channel = Completer<Channel>();
    final changing = cubit.setOfflineSubscription(true);
    await cubit.close();
    fakeService.channel!.complete(Channel('Channel', 'UC123', '', null, [], 0,
        null, null, false, null, '', null, null));
    await expectLater(changing, completes);
    expect(await db.isOfflineSubscribed('UC123'), isTrue);
  });

  test('a pending offline follow keeps its original profile', () async {
    final cubit = _ManualSubscribeButton();
    addTearDown(cubit.close);
    final original = db.forProfile(db.profileId);
    final next = await db.createProfile('Another person');
    fakeService.channel = Completer<Channel>();
    final changing = cubit.setOfflineSubscription(true);
    await db.useProfile(next.id);
    fakeService.channel!.complete(Channel('Channel', 'UC123', '', null, [], 0,
        null, null, false, null, '', null, null));

    await changing;

    expect(await original.isOfflineSubscribed('UC123'), isTrue);
    expect(await db.isOfflineSubscribed('UC123'), isFalse);
    expect(cubit.state.isOfflineSubscribed, isFalse);
    expect(cubit.state.loading, isFalse);
  });

  test('account and offline unsubscribe share the original profile', () async {
    final cubit = _ManualSubscribeButton(const SubscribeButtonState(
        channelId: 'UC123',
        isLoggedIn: true,
        isAccountSubscribed: true,
        isOfflineSubscribed: true));
    addTearDown(cubit.close);
    final original = db.forProfile(db.profileId);
    final next = await db.createProfile('Another person');
    const follow =
        OfflineSubscription(channelId: 'UC123', channelName: 'Channel');
    await original.addOfflineSubscription(follow);
    await db.forProfile(next.id).addOfflineSubscription(follow);
    fakeService.subscription = Completer<bool>();
    final changing = cubit.unsubscribe();
    await db.useProfile(next.id);
    fakeService.subscription!.complete(false);

    await changing;

    expect(await original.isOfflineSubscribed('UC123'), isFalse);
    expect(await db.isOfflineSubscribed('UC123'), isTrue);
  });

  test('failed offline subscription stops loading and allows retry', () async {
    final cubit = _ManualSubscribeButton();
    await expectLater(cubit.setOfflineSubscription(true), throwsStateError);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.isOfflineSubscribed, isFalse);
    await cubit.close();
  });
}
