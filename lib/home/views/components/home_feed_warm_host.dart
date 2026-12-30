import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart';
import '../../../main.dart' show isTv;
import '../../../music/views/components/music_home_warm_host.dart';
import '../../../network/network_proxy.dart';
import '../../../player/states/player.dart';
import '../../../recommendations/subscription_revision.dart';
import '../../../settings/states/settings.dart';
import '../../../subscription_management/services/subscription_account.dart';
import '../../../utils/models/paginated_list.dart';
import '../../models/db/home_layout.dart';
import '../../models/home_tabs_layout.dart';
import '../../models/phone_navigation.dart';
import 'flow_video_home.dart';

/// Lives above the navigators so a TV grid, Home shelf and overflow route
/// share initial reads without sharing scroll positions or pagination.
class HomeFeedWarmHost extends StatefulWidget {
  const HomeFeedWarmHost({super.key, required this.child});
  final Widget child;

  @override
  State<HomeFeedWarmHost> createState() => _HomeFeedWarmHostState();
}

class _HomeFeedWarmHostState extends State<HomeFeedWarmHost>
    with WidgetsBindingObserver {
  Object? _session;
  final _scheduled = <HomeDataSource, Completer<void>>{};
  SubscriptionVideoList? _subscriptions;

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NetworkProxy.instance.changes.addListener(_changed);
    SubscriptionAccount.revision.addListener(_changed);
    recommendationSubscriptionRevision.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _scheduled.clear();
    _changed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.changes.removeListener(_changed);
    SubscriptionAccount.revision.removeListener(_changed);
    recommendationSubscriptionRevision.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppCubit>();
    final state = app.state;
    final settings = context.watch<SettingsCubit>().state;
    final phone = !isTv && MediaQuery.sizeOf(context).shortestSide < 600;
    final navigation = settings.phoneNavigation;
    final sources = phone
        ? {...navigation.bottom, ...navigation.top}
            .map((item) => item.source)
            .nonNulls
            .toSet()
        : settings.appLayout.toSet();
    final tabs = settings.homeTabsLayout;
    final hasHome = sources.contains(HomeDataSource.home);
    final forYou = (isTv || hasHome) &&
        (tabs.enabledOrder?.contains(HomeTabsLayout.forYou) ?? true);
    if (!isTv &&
        hasHome &&
        (tabs.enabledOrder?.contains(HomeTabsLayout.yourFeeds) ?? true)) {
      sources.addAll(state.homeLayout.smallSources);
      if (state.homeLayout.showBigSource) {
        sources.add(state.homeLayout.bigSource);
      }
    }
    final proxy = NetworkProxy.instance;
    final owner = db;
    final api = service;
    final apiRevision = api.sessionRevision;
    final follows = recommendationSubscriptionRevision.value;
    final subscriptionAccount = SubscriptionAccount.revision.value;
    final proxyRevision = proxy.changes.value;
    final ready = !state.globalLoading &&
        !state.sessionRecoveryRequired &&
        state.server != null &&
        owner.profileId == state.profileId &&
        !proxy.isChanging;
    final admitted = _foreground && ready;
    final session = (
      owner,
      api,
      apiRevision,
      state.profileId,
      state.sessionRevision,
      state.server,
      proxyRevision,
      follows,
      subscriptionAccount,
      settings.country.code,
      ready
    );
    if (session != _session) {
      _session = session;
      _scheduled.clear();
      _subscriptions = null;
    }
    bool current() =>
        mounted &&
        ready &&
        _foreground &&
        _session == session &&
        identical(db, owner) &&
        identical(service, api) &&
        api.sessionRevision == apiRevision &&
        db.profileId == state.profileId &&
        !app.isClosed &&
        app.state.sessionRevision == state.sessionRevision &&
        app.state.server == state.server &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        !proxy.isChanging &&
        proxyRevision == proxy.changes.value &&
        subscriptionAccount == SubscriptionAccount.revision.value &&
        follows == recommendationSubscriptionRevision.value;
    final candidates = sources.intersection({
      HomeDataSource.subscription,
      HomeDataSource.trending,
      HomeDataSource.popular
    });
    _scheduled.removeWhere((source, _) => !candidates.contains(source));
    if (admitted) {
      if (candidates.contains(HomeDataSource.subscription)) {
        if (_subscriptions == null) {
          late final SubscriptionVideoList seed;
          seed = SubscriptionVideoList(
              isCurrent: () => identical(seed, _subscriptions) && current());
          _subscriptions = seed;
        }
      } else {
        _subscriptions = null;
      }
      for (final source in candidates) {
        if (_scheduled.containsKey(source)) continue;
        final settled = _scheduled[source] = Completer<void>();
        final subscriptions = _subscriptions;
        // Start after the visible route has had its first frame. Only prepare
        // display metadata; the consumer owns rendering, progress and reads.
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          try {
            if (!current() || _scheduled[source] != settled) return;
            switch (source) {
              case HomeDataSource.subscription:
                await subscriptions?.prewarm();
              case HomeDataSource.popular:
                await api.getPopular(enrichResults: false);
              case HomeDataSource.trending:
                await api.getTrending(enrichResults: false);
              default:
                break;
            }
          } on Object {
            // Opening or refreshing the actual feed can retry a failed warm-up.
          } finally {
            settled.complete();
          }
        });
      }
    }
    return _HomeFeedScope(
      seed: _subscriptions,
      admitted: admitted,
      child: ForYouWarmHost(
        enabled: forYou,
        child: Builder(
            builder: (context) => MusicHomeWarmHost(
                  enabled: !isTv &&
                      (!phone ||
                          navigation.bottom
                              .contains(PhoneNavigationItem.music)),
                  foreground: _foreground,
                  initialFeeds: [
                    for (final page in _scheduled.values) page.future,
                    if (ForYouWarmHost.initialPageOf(context) case final page?)
                      page,
                  ],
                  child: widget.child,
                )),
      ),
    );
  }
}

class _HomeFeedScope extends InheritedWidget {
  const _HomeFeedScope(
      {required this.seed, required this.admitted, required super.child});
  final SubscriptionVideoList? seed;
  final bool admitted;

  @override
  bool updateShouldNotify(_HomeFeedScope oldWidget) =>
      seed != oldWidget.seed || admitted != oldWidget.admitted;
}

/// Gives each display its own cursor and acknowledges a prepared page only
/// while this route/tab is visible. A warmed page alone is never a view.
class HomeSubscriptionView extends StatefulWidget {
  const HomeSubscriptionView(
      {super.key,
      required this.builder,
      this.channelFilter,
      this.namedGroupChannelIds,
      this.groupIsCurrent});
  final Widget Function(SubscriptionVideoList list) builder;
  final ValueNotifier<SubscriptionChannelFilter?>? channelFilter;
  final Set<String>? namedGroupChannelIds;
  final bool Function()? groupIsCurrent;

  @override
  State<HomeSubscriptionView> createState() => _HomeSubscriptionViewState();
}

class _HomeSubscriptionViewState extends State<HomeSubscriptionView> {
  late final _fallback = SubscriptionVideoList();
  SubscriptionVideoList? _seed;
  SubscriptionVideoList? _list;
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<_HomeFeedScope>();
    final route = context.dependOnInheritedWidgetOfExactType<RouteDataScope>();
    final tabs = TabsRouterScope.of(context, watch: true)?.controller;
    final covered = context.select((PlayerCubit? player) =>
        player != null &&
        (player.state.isPip ||
            (!player.state.isHidden && !player.state.isMini)));
    final visible = (scope?.admitted ?? true) &&
        !covered &&
        TickerMode.of(context) &&
        (ModalRoute.isCurrentOf(context) ?? true) &&
        (tabs == null ||
            route == null ||
            tabs.current.name == route.routeData.name);
    final seed = widget.namedGroupChannelIds == null
        ? scope?.seed ?? _fallback
        : _fallback;
    final showing = !_visible && visible;
    _visible = visible;
    if (seed != _seed) {
      _seed = seed;
      _list = null;
    }
    if (_list == null && !visible) return const SizedBox.shrink();
    _list ??= widget.namedGroupChannelIds == null
        ? seed.fork(
            channelFilter: widget.channelFilter,
            isVisible: () => mounted && _visible)
        : SubscriptionVideoList(
            namedGroupChannelIds: widget.namedGroupChannelIds,
            isCurrent: () => mounted && (widget.groupIsCurrent?.call() ?? true),
            isVisible: () => mounted && _visible);
    final list = _list!;
    if (showing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _visible && identical(list, _list)) {
          unawaited(list.becameVisible());
        }
      });
    }
    return KeyedSubtree(key: ObjectKey(list), child: widget.builder(list));
  }
}
