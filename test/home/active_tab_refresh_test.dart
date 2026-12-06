import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/home/views/components/active_tab_refresh.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('refreshes only visible content and coalesces retaps',
      (tester) async {
    final refresh = ActiveTabRefreshController();
    final router = RootStackRouter.build(routes: []);
    final scroll = ScrollController();
    addTearDown(router.dispose);
    addTearDown(scroll.dispose);

    RouteData<void> route(String name) => RouteData(
          route: RouteMatch(
            config: AutoRoute(page: PageInfo.emptyShell(name)),
            segments: [name],
            stringMatch: name,
            key: ValueKey(name),
          ),
          router: router,
          type: const RouteType.material(),
          stackKey: ValueKey(name),
          pendingChildren: [],
        );

    final home = route('HomeRoute');
    final subscriptions = route('SubscriptionRoute');
    final response = Completer<void>();
    var homeRefreshes = 0;
    var hiddenRefreshes = 0;
    var subscriptionRefreshes = 0;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ActiveTabRefreshScope(
          controller: refresh,
          child: Stack(children: [
            RouteDataScope(
              routeData: home,
              child: ActiveTabRefresh(
                scrollController: scroll,
                onRefresh: () {
                  homeRefreshes++;
                  return response.future;
                },
                child: ListView(
                  controller: scroll,
                  children: const [SizedBox(height: 2000)],
                ),
              ),
            ),
            RouteDataScope(
              routeData: home,
              child: TickerMode(
                enabled: false,
                child: ActiveTabRefresh(
                  onRefresh: () => hiddenRefreshes++,
                  child: const SizedBox.shrink(),
                ),
              ),
            ),
            RouteDataScope(
              routeData: subscriptions,
              child: ActiveTabRefresh(
                onRefresh: () => subscriptionRefreshes++,
                child: const SizedBox.shrink(),
              ),
            ),
          ]),
        ),
      ),
    ));

    scroll.jumpTo(300);
    final pending = refresh.refresh(home.name);
    expect(scroll.offset, scroll.position.minScrollExtent);
    expect(homeRefreshes, 1);
    expect(hiddenRefreshes, 0);
    expect(subscriptionRefreshes, 0);

    scroll.jumpTo(200);
    await refresh.refresh(home.name);
    expect(scroll.offset, scroll.position.minScrollExtent);
    expect(homeRefreshes, 1);

    await refresh.refresh(subscriptions.name);
    expect(subscriptionRefreshes, 1);
    response.complete();
    await pending;
    await refresh.refresh(home.name);
    expect(homeRefreshes, 2);
    expect(hiddenRefreshes, 0);
    expect(subscriptionRefreshes, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await refresh.refresh(home.name);
    expect(homeRefreshes, 2);
  });
}
