import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/subscription_management/states/subscribe_button.dart';
import 'package:clipious/subscription_management/view/components/subscribe_button.dart';
import 'package:clipious/subscription_management/view/tv/tv_subscribe_button.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

class _SubscriptionStore extends Fake implements IDbClient {
  final subscriptions = <String, OfflineSubscription>{};
  bool failWrite = false;

  @override
  String get profileId => 'default';

  @override
  IDbClient forProfile(String id) => this;

  @override
  Future<void> upsertServer(Server server) =>
      throw UnsupportedError('This fixture uses a fixed account');

  @override
  Future<void> insertLogs(AppLog log) =>
      throw UnsupportedError('This fixture has no log store');

  @override
  SettingsValue? getSettings(String name) => null;

  @override
  Future<bool> isOfflineSubscribed(String channelId) async =>
      subscriptions.containsKey(channelId);

  @override
  Future<List<OfflineSubscription>> getOfflineSubscriptions() async =>
      subscriptions.values.toList();

  @override
  Future<void> addOfflineSubscription(OfflineSubscription subscription) async {
    if (failWrite) throw StateError('Write failed');
    subscriptions[subscription.channelId] = subscription;
  }

  @override
  Future<void> deleteOfflineSubscription(String channelId) async {
    subscriptions.remove(channelId);
  }
}

class _SubscriptionService extends Service {
  bool signedIn = false;
  bool confirmWrite = true;
  Completer<bool>? pendingRead;
  Completer<void>? pendingWrite;
  final subscriptions = <String>{};
  final subscribeCalls = <String>[];
  final unsubscribeCalls = <String>[];

  @override
  Future<bool> hasSubscriptionAccount() async => signedIn;

  @override
  Future<bool> isSubscribedToChannel(String channelId) async =>
      pendingRead == null
          ? subscriptions.contains(channelId)
          : await pendingRead!.future;

  @override
  Future<bool> subscribe(String channelId) async {
    subscribeCalls.add(channelId);
    await pendingWrite?.future;
    if (confirmWrite) subscriptions.add(channelId);
    return true;
  }

  @override
  Future<bool> unSubscribe(String channelId) async {
    unsubscribeCalls.add(channelId);
    subscriptions.remove(channelId);
    return true;
  }
}

Widget _app(Widget control) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(body: Center(child: control)),
    );

const _control = SubscriptionControl(
  channelId: 'UCfirst',
  channelName: 'First creator',
  subCount: '',
);

void main() {
  late _SubscriptionService api;
  late _SubscriptionStore store;
  setUp(() {
    store = _SubscriptionStore();
    db = store;
    api = _SubscriptionService();
    service = api;
  });
  tearDown(() {
    service = Service();
  });

  testWidgets('a guest press changes only the rendered on-device membership',
      (tester) async {
    await tester.pumpWidget(_app(_control));
    await tester.pumpAndSettle();
    final button = find.byType(FilledButton);
    final cubit = tester.element(button).read<SubscribeButtonCubit>();
    expect(find.text('Subscribe'), findsOneWidget);

    final press = tester.widget<FilledButton>(button).onPressed!;
    press();
    expect(cubit.state.localBusy, isTrue);
    await tester.idle();
    // A second activation of the original rendered Subscribe must not remove
    // a subscription that the first activation already completed.
    expect(cubit.state.isOfflineSubscribed, isTrue);
    press();
    await tester.pumpAndSettle();

    expect(find.text('Subscribed · Device'), findsOneWidget);
    final saved = await db.getOfflineSubscriptions();
    expect(saved.single.channelName, 'First creator');
    expect(api.subscribeCalls, isEmpty);
    expect(find.text('Manage Subscriptions'), findsNothing);

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(await db.isOfflineSubscribed('UCfirst'), isFalse);
  });

  testWidgets('a guest can retry a failed device write', (tester) async {
    store.failWrite = true;
    await tester.pumpWidget(_app(_control));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe'));
    await tester.pumpAndSettle();
    expect(find.text('Could not update the on-device subscription. Try again.'),
        findsOneWidget);
    expect(await db.isOfflineSubscribed('UCfirst'), isFalse);

    store.failWrite = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Subscribed · Device'), findsOneWidget);
    expect(await db.isOfflineSubscribed('UCfirst'), isTrue);
  });

  testWidgets('pending account status still lets the user follow on device',
      (tester) async {
    api.signedIn = true;
    api.pendingRead = Completer<bool>();
    await tester.pumpWidget(_app(_control));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Subscription options'));
    await tester.pumpAndSettle();
    expect(find.text('Invidious account'), findsOneWidget);
    expect(find.text('Checking subscription…'), findsOneWidget);
    expect(find.text('Subscribe in account'), findsNothing);

    await tester.tap(find.text('Subscribe on this device'));
    await tester.pumpAndSettle();
    expect(find.text('Unsubscribe on this device'), findsOneWidget);
    expect(await db.isOfflineSubscribed('UCfirst'), isTrue);
    expect(api.subscribeCalls, isEmpty);

    api.pendingRead!.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('Subscribe in account'), findsOneWidget);
    expect(find.text('Subscribe to both'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Subscribed · Device'), findsOneWidget);
  });

  testWidgets('Both keeps independent results and account failure can retry',
      (tester) async {
    api.signedIn = true;
    api.confirmWrite = false;
    await tester.pumpWidget(_app(_control));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe to both'));
    await tester.pumpAndSettle();

    expect(await db.isOfflineSubscribed('UCfirst'), isTrue);
    expect(api.subscribeCalls, ['UCfirst']);
    expect(find.text('Unsubscribe on this device'), findsOneWidget);
    expect(find.text('Unsubscribe in account'), findsNothing);
    expect(
        find.text(
            'Could not confirm the account change. Retry to check its status.'),
        findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(api.subscribeCalls, ['UCfirst']);
    api.confirmWrite = true;
    await tester.tap(find.text('Subscribe in account'));
    await tester.pumpAndSettle();
    expect(api.subscribeCalls, ['UCfirst', 'UCfirst']);
    expect(find.text('Unsubscribe in account'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Subscribed · Both'), findsOneWidget);

    await tester.tap(find.text('Subscribed · Both'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unsubscribe on this device'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Subscribed · Account'), findsOneWidget);
    expect(await db.isOfflineSubscribed('UCfirst'), isFalse);
    expect(api.unsubscribeCalls, isEmpty);
  });

  testWidgets(
      'channel replacement cannot reuse membership or a captured action',
      (tester) async {
    await db.addOfflineSubscription(const OfflineSubscription(
        channelId: 'UCfirst', channelName: 'First creator'));
    await tester.pumpWidget(_app(_control));
    await tester.pumpAndSettle();
    expect(find.text('Subscribed · Device'), findsOneWidget);
    final stalePress =
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed!;

    await tester.pumpWidget(_app(const SubscriptionControl(
        channelId: 'UCsecond', channelName: 'Second creator', subCount: '5K')));
    await tester.pumpAndSettle();
    expect(find.text('Subscribe · 5K'), findsOneWidget);
    stalePress();
    await tester.tap(find.text('Subscribe · 5K'));
    await tester.pumpAndSettle();

    expect(await db.isOfflineSubscribed('UCfirst'), isTrue);
    expect(await db.isOfflineSubscribed('UCsecond'), isTrue);
    expect(find.text('Subscribed · Device · 5K'), findsOneWidget);
  });

  testWidgets('TV selection retains account focus during an in-flight write',
      (tester) async {
    api.signedIn = true;
    api.pendingWrite = Completer<void>();
    var mainFocused = false;
    await tester.pumpWidget(_app(TvSubscribeButton(
      channelId: 'UCfirst',
      channelName: 'First creator',
      subCount: '',
      autoFocus: true,
      onFocusChanged: (focused) => mainFocused = focused,
    )));
    await tester.pumpAndSettle();
    expect(mainFocused, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Subscribe'), findsOneWidget);
    expect(find.text('Subscribe ·'), findsNothing);

    final localAction =
        find.widgetWithText(TextButton, 'Subscribe on this device');
    expect(tester.widget<TextButton>(localAction).focusNode!.hasFocus, isTrue);
    final accountAction =
        find.widgetWithText(TextButton, 'Subscribe in account');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
        tester.widget<TextButton>(accountAction).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(find.text('Updating subscription…'), findsOneWidget);
    expect(
        tester.widget<TextButton>(accountAction).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(api.subscribeCalls, ['UCfirst']);

    api.pendingWrite!.complete();
    await tester.pumpAndSettle();
    final confirmedAction =
        find.widgetWithText(TextButton, 'Unsubscribe in account');
    expect(
        tester.widget<TextButton>(confirmedAction).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(mainFocused, isTrue);
    expect(find.text('Subscribed · Account'), findsOneWidget);
  });

  testWidgets('an open chooser survives a channel display-name refresh',
      (tester) async {
    api.signedIn = true;
    final name = ValueNotifier('First creator');
    addTearDown(name.dispose);
    await tester.pumpWidget(_app(ValueListenableBuilder(
      valueListenable: name,
      builder: (context, channelName, _) => SubscriptionControl(
        channelId: 'UCfirst',
        channelName: channelName,
        subCount: '',
      ),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe'));
    await tester.pumpAndSettle();

    name.value = 'Updated creator';
    await tester.pumpAndSettle();
    await tester.tap(find.text('Subscribe on this device'));
    await tester.pumpAndSettle();
    expect(find.text('Unsubscribe on this device'), findsOneWidget);
    final saved = await db.getOfflineSubscriptions();
    expect(saved.single.channelName, 'Updated creator');

    await tester.tap(find.text('Subscribe in account'));
    await tester.pumpAndSettle();
    expect(find.text('Unsubscribe in account'), findsOneWidget);
    expect(api.subscribeCalls, ['UCfirst']);
  });
}
