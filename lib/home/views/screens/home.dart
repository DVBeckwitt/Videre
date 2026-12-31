import 'dart:async';

import 'package:clipious/utils/motion.dart';
import 'package:auto_route/auto_route.dart';
import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/desktop/desktop_navigation.dart';
import 'package:clipious/desktop/platform.dart';
import 'package:clipious/downloads/views/components/download_app_bar_button.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/settings/views/components/app_updates.dart';
import 'package:clipious/settings/views/components/profile_picker.dart';
import 'package:clipious/utils.dart';
import 'package:clipious/utils/views/components/app_icon.dart';
import 'package:logging/logging.dart';

import '../../../notifications/notifications.dart';
import '../../../player/views/components/mini_player_aware.dart';
import '../../models/phone_navigation.dart';
import '../../../music/views/components/music_home_warm_host.dart';
import '../../../music/views/screens/music_mode.dart';
import '../components/active_tab_refresh.dart';

enum _HomeUtility { profiles, subscriptions }

var log = Logger('Home Screen');

@RoutePage()
class MainContentScreen extends StatefulWidget {
  const MainContentScreen({super.key});

  @override
  State<MainContentScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainContentScreen> {
  final _musicTabRefresh = MusicTabRefreshController();
  ActiveTabRefreshController _activeTabRefresh = ActiveTabRefreshController();
  TabsRouter? _initializedTabsRouter;
  HomeDataSource? _activePage;
  bool? _musicSelected;
  Object? _sessionKey;
  bool _musicVisited = false;
  bool _videoVisited = false;
  PageStorageBucket _videoStorage = PageStorageBucket();
  MiniPlayerDockController? _musicDock;
  bool _musicDockRequested = false;

  void _updateMusicDock(BuildContext context, bool active) {
    final dock = MiniPlayerDock.maybeOf(context)?.controller;
    if (_musicDock == dock && _musicDockRequested == active) return;
    final previousDock = _musicDock;
    _musicDock = dock;
    _musicDockRequested = active;
    // The selected tab is resolved inside the pager. Move the sibling player
    // and its reserved space together after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (previousDock != dock) previousDock?.setActive(this, false);
      if (mounted && _musicDock == dock && _musicDockRequested == active) {
        dock?.setActive(this, active);
      }
    });
  }

  void _openItem(BuildContext context, PhoneNavigationItem item) {
    final router = AutoRouter.of(context);
    switch (item) {
      case PhoneNavigationItem.search:
        router.push(SearchRoute());
      case PhoneNavigationItem.downloads:
        router.push(const DownloadManagerRoute());
      case PhoneNavigationItem.queue:
        router.push(const VideoQueueRoute());
      case PhoneNavigationItem.music:
        MusicHomeWarmHost.prepareForNavigation(context);
        Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (context) => const MusicModeScreen(showSearchShortcut: true),
        ));
      case PhoneNavigationItem.playlist:
        router.push(const PlaylistLibraryRoute());
      default:
        router.push(NavigationSectionRoute(source: item.source!));
    }
  }

  List<Widget> _topActions(BuildContext context, PhoneNavigation navigation,
      HomeDataSource selectedPage) {
    final locals = AppLocalizations.of(context)!;
    final maxVisible = MediaQuery.textScalerOf(context).scale(14) > 23 ? 0 : 1;
    final visible = navigation.top.take(maxVisible);
    final hidden = navigation.top.skip(maxVisible);
    return [
      for (final item in visible)
        item == PhoneNavigationItem.downloads
            ? const AppBarDownloadButton()
            : IconButton(
                tooltip: item.label(locals),
                icon: Icon(item.icon),
                onPressed: () => _openItem(context, item)),
      PopupMenuButton<Object>(
        tooltip: locals.phoneNavigationMore,
        onSelected: (item) {
          if (item is PhoneNavigationItem) {
            _openItem(context, item);
          } else if (item == _HomeUtility.profiles) {
            showProfilePicker(context);
          } else if (item == _HomeUtility.subscriptions) {
            openSubscriptionManagement(context);
          }
        },
        itemBuilder: (_) => [
          for (final item in hidden)
            PopupMenuItem(
                value: item,
                child: Row(children: [
                  Icon(item.icon),
                  const SizedBox(width: 12),
                  Expanded(child: Text(item.label(locals)))
                ])),
          if (hidden.isNotEmpty) const PopupMenuDivider(),
          PopupMenuItem(
              value: _HomeUtility.profiles, child: Text(locals.profiles)),
          if (selectedPage == HomeDataSource.subscription)
            PopupMenuItem(
                value: _HomeUtility.subscriptions,
                child: Text(locals.manageSubscriptions)),
        ],
      ),
    ];
  }

  void _initializeStartupTab(TabsRouter router, int index) {
    if (identical(_initializedTabsRouter, router)) return;
    _initializedTabsRouter = router;
    // homeIndex controls Back navigation, not the initially selected tab.
    // Keep an explicit incoming tab route ahead of the saved startup choice.
    if (index == 0 || router.activeIndex != 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          identical(_initializedTabsRouter, router) &&
          router.activeIndex == 0 &&
          index < router.pageCount) {
        router.setActiveIndex(index);
      }
    });
  }

  void _setVideoRouterActive(TabsRouter router, bool active) {
    final parent = router.parent<RoutingController>();
    if (parent == null) return;
    final attached = parent.childControllers.contains(router);
    // TabsRouter handles Back by selecting homeIndex before consulting the
    // enclosing route's PopScopes. Let Music's detail pages handle Back first,
    // while retaining the pager and all tab controllers for swiping back out.
    if (active && !attached) {
      parent.attachChildController(router);
    } else if (!active && attached) {
      parent.removeChildController(router);
    }
  }

  void openSettings(BuildContext context) {
    AutoRouter.of(context).push(const SettingsRoute());
  }

  void openSubscriptionManagement(BuildContext context) {
    AutoRouter.of(context).push(const ManageSubscriptionsRoute());
  }

  PhoneNavigationItem _itemFor(HomeDataSource page) =>
      PhoneNavigationItem.values.firstWhere((item) => item.source == page);

  Widget _phoneBar(BuildContext context, PhoneNavigation navigation,
      PhoneNavigationItem selected, ValueChanged<PhoneNavigationItem> onSelect,
      {bool compact = false}) {
    final locals = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    return NavigationBar(
      height: phoneNavigationHeight(context, compact: compact),
      labelBehavior:
          compact ? NavigationDestinationLabelBehavior.alwaysHide : null,
      indicatorColor: colors.surfaceContainerHighest,
      surfaceTintColor: Colors.transparent,
      animationDuration:
          AppMotion.duration(context, const Duration(milliseconds: 500)),
      onDestinationSelected: (index) => onSelect(navigation.bottom[index]),
      selectedIndex: navigation.bottom.indexOf(selected),
      destinations: [
        for (final item in navigation.bottom)
          NavigationDestination(
              key: ValueKey('main-navigation-${item.name}'),
              icon: Icon(item.icon),
              label: item.label(locals)),
      ],
    );
  }

  bool _keepMusicPageInteractive(ScrollUpdateNotification update, int index) {
    final metrics = update.metrics;
    final source = update.context;
    if (update.depth == 0 &&
        metrics is PageMetrics &&
        source != null &&
        metrics.page != null &&
        (metrics.page! - index).abs() < 1) {
      // The pager normally ignores hits on its children while dragging and
      // settling. A new swipe on a visible Music shelf must reach that shelf.
      Scrollable.of(source).position.context.setIgnorePointer(false);
    }
    return false;
  }

  Widget _tabletRail(
      BuildContext context,
      List<PhoneNavigationItem> items,
      PhoneNavigationItem selected,
      ValueChanged<PhoneNavigationItem> onSelect) {
    final locals = AppLocalizations.of(context)!;
    return OrientationBuilder(
      builder: (context, orientation) => NavigationRail(
        extended: orientation == Orientation.landscape,
        selectedIndex: items.indexOf(selected),
        onDestinationSelected: (index) => onSelect(items[index]),
        destinations: [
          for (final item in items)
            NavigationRailDestination(
                icon: Icon(item.icon), label: Text(item.label(locals))),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();

    if (isLinuxDesktop) return;
    notificationChannelsReady.addListener(_listenWhenNotificationsReady);
    _listenWhenNotificationsReady();
  }

  void _listenWhenNotificationsReady() {
    if (!notificationChannelsReady.value) return;
    notificationChannelsReady.removeListener(_listenWhenNotificationsReady);
    unawaited(_listenForNotificationActions());
  }

  Future<void> _listenForNotificationActions() async {
    try {
      final notifications = AwesomeNotifications();
      await notifications.setListeners(
          onActionReceivedMethod: NotificationController.onActionReceivedMethod,
          onNotificationCreatedMethod:
              NotificationController.onNotificationCreatedMethod,
          onNotificationDisplayedMethod:
              NotificationController.onNotificationDisplayedMethod,
          onDismissActionReceivedMethod:
              NotificationController.onDismissActionReceivedMethod);
      if (!mounted) return;
      final initial = await notifications.getInitialNotificationAction();
      if (mounted && initial != null) {
        await NotificationController.onActionReceivedMethod(initial);
      }
    } catch (error) {
      log.warning(
          'Could not handle notification actions (${error.runtimeType})');
    }
  }

  @override
  void dispose() {
    notificationChannelsReady.removeListener(_listenWhenNotificationsReady);
    if (_musicDock case final dock?) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => dock.setActive(this, false));
    }
    super.dispose();
  }

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    ColorScheme colorScheme = Theme.of(context).colorScheme;
    var locals = AppLocalizations.of(context)!;

    return BlocBuilder<AppCubit, AppState>(buildWhen: (previous, current) {
      return previous.server != current.server ||
          previous.profileId != current.profileId ||
          previous.sessionRevision != current.sessionRevision;
    }, builder: (context, appState) {
      context.select((SettingsCubit cubit) => (
            cubit.state.settings[appLayoutSettingName]?.value,
            cubit.state.settings[tvAppLayoutSettingName]?.value,
            cubit.state.settings[phoneNavigationSettingName]?.value,
            cubit.state.useSearchHistory,
            cubit.state.refreshOnActiveTabTap,
          ));
      final settings = context.read<SettingsCubit>().state;

      final deviceType = getDeviceType();
      final phone = deviceType == DeviceType.phone;
      final tablet = deviceType == DeviceType.tablet;
      final sessionKey = (appState.profileId, appState.routeRevision);
      if (_sessionKey != sessionKey) {
        _sessionKey = sessionKey;
        _activePage = null;
        _initializedTabsRouter = null;
        _musicSelected = null;
        _musicVisited = false;
        _videoVisited = false;
        _videoStorage = PageStorageBucket();
        _activeTabRefresh = ActiveTabRefreshController();
      }
      late final layout = settings.appLayout;
      if (isLinuxDesktop) {
        final sections = desktopSections(settings);
        final routes = [
          for (final section in sections) section.route!,
          const MainMusicRoute(),
        ];
        final first = sections.indexOf(
            layout.elementAtOrNull(appState.firstIndex) ?? HomeDataSource.home);
        final startup = first < 0 ? 0 : first;
        return AutoTabsRouter(
          key: ValueKey((
            sessionKey,
            appState.sessionRevision,
            appState.server?.url,
            sections.join(',')
          )),
          routes: routes,
          homeIndex: startup,
          duration: Duration.zero,
          builder: (context, child) {
            final tabs = AutoTabsRouter.of(context, watch: true);
            _initializeStartupTab(tabs, startup);
            final source = sections.elementAtOrNull(tabs.activeIndex);
            return Scaffold(
              backgroundColor: colorScheme.surface,
              appBar: source == null
                  ? null
                  : AppBar(
                      centerTitle: false,
                      automaticallyImplyLeading: false,
                      title: Text(source.getLabel(locals)),
                      actions: [
                        if (source == HomeDataSource.subscription)
                          IconButton(
                            tooltip: locals.manageSubscriptions,
                            onPressed: () =>
                                openSubscriptionManagement(context),
                            icon: const Icon(Icons.checklist),
                          ),
                        const AppBarDownloadButton(),
                      ],
                    ),
              body: ActiveTabRefreshScope(
                controller: _activeTabRefresh,
                child: child,
              ),
            );
          },
        );
      }
      late final phoneNavigation = (settings.savedPhoneNavigation ??
              PhoneNavigation.fromLegacy(layout, appState.firstIndex))
          .available(searchHistory: settings.useSearchHistory);
      final initialPage = phone
          ? phoneNavigation.startup.source
          : layout.elementAtOrNull(appState.firstIndex);
      final tabItems = phone
          ? phoneNavigation.bottom.where((item) => item.isTab).toList()
          : [
              for (final page in layout)
                if (page.isPermitted(context) && page.route != null)
                  _itemFor(page)
            ];
      late final tabletItems = [...tabItems, PhoneNavigationItem.music];

      final hasMusicTab = phone
          ? phoneNavigation.bottom.contains(PhoneNavigationItem.music)
          : tablet && tabItems.isNotEmpty;
      if (!hasMusicTab) _musicSelected = false;
      _musicSelected ??=
          phone && phoneNavigation.startup == PhoneNavigationItem.music;
      final phoneMusicTab = phone && hasMusicTab;
      if (!phoneMusicTab) _updateMusicDock(context, false);
      final musicTabSelected =
          hasMusicTab && !phoneMusicTab && _musicSelected == true;
      final music = musicTabSelected;
      if (music) {
        _musicVisited = true;
      } else {
        _videoVisited = true;
      }

      final selectedItem = phoneMusicTab && _musicSelected == true
          ? PhoneNavigationItem.music
          : _itemFor(_activePage ?? initialPage ?? HomeDataSource.home);
      var selectedIndex = tabItems.indexOf(selectedItem);
      if (selectedIndex < 0) {
        selectedIndex = 0;
      }

      void selectTab(TabsRouter tabs, int index, {required bool wasVisible}) {
        if (index != tabs.activeIndex) {
          tabs.setActiveIndex(index);
        } else if (wasVisible && settings.refreshOnActiveTabTap) {
          final route = tabs.current.name;
          if (route == MainMusicRoute.name) {
            MainMusicTab.refreshActiveDestination(tabs);
          } else {
            unawaited(_activeTabRefresh.refresh(route));
          }
        }
      }

      void select(BuildContext context, PhoneNavigationItem item) {
        if (phone) {
          final tabs = _initializedTabsRouter;
          if (item == PhoneNavigationItem.search &&
              tabs != null &&
              tabs.current.name == MainMusicRoute.name) {
            MainMusicTab.openSearch(tabs);
            return;
          }
          final index = tabItems.indexOf(item);
          if (index < 0) {
            _openItem(context, item);
          } else if (tabs != null) {
            if (item == PhoneNavigationItem.music &&
                index != tabs.activeIndex) {
              MusicHomeWarmHost.prepareForNavigation(context);
            }
            selectTab(tabs, index, wasVisible: true);
          }
          return;
        }
        if (item == PhoneNavigationItem.music) {
          if (!musicTabSelected) {
            MusicHomeWarmHost.prepareForNavigation(context);
            setState(() => _musicSelected = true);
          } else if (settings.refreshOnActiveTabTap) {
            _musicTabRefresh.refreshActiveDestination();
          }
          return;
        }
        final index = tabItems.indexOf(item);
        if (index < 0) {
          _openItem(context, item);
          return;
        }
        if (musicTabSelected) {
          setState(() {
            _activePage = item.source;
            _musicSelected = false;
          });
        }
        final router = _initializedTabsRouter;
        if (router != null && index < router.pageCount) {
          selectTab(router, index, wasVisible: !musicTabSelected);
        }
      }

      final video = !_videoVisited
          ? const SizedBox.shrink()
          : tabItems.isEmpty
              ? Scaffold(
                  appBar: AppBar(
                    title: Text(locals.videos),
                    actions: [
                      if (tablet)
                        IconButton(
                          tooltip: locals.music,
                          onPressed: () =>
                              _openItem(context, PhoneNavigationItem.music),
                          icon: const Icon(Icons.music_note),
                        ),
                      IconButton(
                        tooltip: locals.settings,
                        onPressed: () => openSettings(context),
                        icon: const SettingsUpdateIcon(),
                      ),
                    ],
                  ),
                  body: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const Center(child: AppIcon(width: 150, height: 150)),
                      FilledButton.tonalIcon(
                          onPressed: () => openSettings(context),
                          icon: const SettingsUpdateIcon(),
                          label: Text(locals.settings))
                    ],
                  ),
                )
              : AutoTabsRouter.tabBar(
                  animatePageTransition: AppMotion.allowsMovement(context),
                  key: ValueKey((
                    sessionKey,
                    appState.sessionRevision,
                    appState.server?.url,
                    deviceType,
                    tabItems.map((item) => item.name).join(',')
                  )),
                  homeIndex: selectedIndex,
                  routes: tabItems
                      .map((item) => item == PhoneNavigationItem.music
                          ? const MainMusicRoute()
                          : item.source!.route!)
                      .toList(),
                  physics: phone
                      ? const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics())
                      : const NeverScrollableScrollPhysics(),
                  builder: (context, child, controller) {
                    final tabsRouter = AutoTabsRouter.of(context);
                    _initializeStartupTab(tabsRouter, selectedIndex);
                    final selectedItem = tabItems[tabsRouter.activeIndex];
                    final embeddedPhoneMusic =
                        phone && selectedItem == PhoneNavigationItem.music;
                    _updateMusicDock(
                        context,
                        embeddedPhoneMusic &&
                            ModalRoute.isCurrentOf(context) != false);
                    final hideBars = embeddedPhoneMusic &&
                        MediaQuery.viewInsetsOf(context).bottom > 0;
                    _setVideoRouterActive(tabsRouter,
                        !music && selectedItem != PhoneNavigationItem.music);
                    final selectedPage = selectedItem.source;
                    if (selectedPage != null) _activePage = selectedPage;
                    if (phone) {
                      _musicSelected =
                          selectedItem == PhoneNavigationItem.music;
                    }
                    return Scaffold(
                      backgroundColor: colorScheme.surface,
                      bottomNavigationBar: phone && !hideBars
                          ? _phoneBar(context, phoneNavigation, selectedItem,
                              (item) => select(context, item),
                              compact: embeddedPhoneMusic &&
                                  usesCompactMusicNavigation(context))
                          : null,
                      appBar: selectedItem == PhoneNavigationItem.music
                          ? null
                          : AppBar(
                              title: Text(selectedPage!.getLabel(locals),
                                  overflow: TextOverflow.ellipsis),
                              actions: [
                                if (!phone)
                                  IconButton(
                                    tooltip: locals.profiles,
                                    onPressed: () => showProfilePicker(context),
                                    icon: const Icon(
                                        Icons.account_circle_outlined),
                                  ),
                                if (selectedPage ==
                                        HomeDataSource.subscription &&
                                    !phone)
                                  IconButton(
                                    tooltip: locals.manageSubscriptions,
                                    onPressed: () =>
                                        openSubscriptionManagement(context),
                                    icon: const Icon(Icons.checklist),
                                  ),
                                if (phone)
                                  ..._topActions(
                                      context, phoneNavigation, selectedPage)
                                else ...[
                                  const AppBarDownloadButton(),
                                  IconButton(
                                    tooltip: locals.search,
                                    onPressed: () => _openItem(
                                        context, PhoneNavigationItem.search),
                                    icon: const Icon(Icons.search),
                                  ),
                                ],
                                IconButton(
                                  tooltip: locals.settings,
                                  onPressed: () => openSettings(context),
                                  icon: const SettingsUpdateIcon(),
                                ),
                              ],
                            ),
                      body: Row(
                        children: [
                          if (tablet && tabletItems.length >= 2)
                            _tabletRail(context, tabletItems, selectedItem,
                                (item) => select(context, item)),
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal:
                                      selectedPage == HomeDataSource.home ||
                                              selectedItem ==
                                                  PhoneNavigationItem.music
                                          ? 0
                                          : innerHorizontalPadding),
                              child: ActiveTabRefreshScope(
                                controller: _activeTabRefresh,
                                child: phoneMusicTab
                                    ? NotificationListener<
                                        ScrollUpdateNotification>(
                                        onNotification: (update) =>
                                            _keepMusicPageInteractive(
                                                update,
                                                tabItems.indexOf(
                                                    PhoneNavigationItem.music)),
                                        child: child,
                                      )
                                    : child,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  });

      return IndexedStack(index: music ? 1 : 0, children: [
        TickerMode(
            enabled: !music,
            child: ExcludeFocus(
                excluding: music,
                child: PageStorage(bucket: _videoStorage, child: video))),
        TickerMode(
            enabled: music,
            child: ExcludeFocus(
                excluding: !music,
                child: _musicVisited && !phoneMusicTab
                    ? MusicModeScreen(
                        key: ValueKey(sessionKey),
                        refreshController: _musicTabRefresh,
                        showSearchShortcut: !hasMusicTab,
                        mainNavigationRail: hasMusicTab && tablet
                            ? _tabletRail(
                                context,
                                tabletItems,
                                PhoneNavigationItem.music,
                                (item) => select(context, item))
                            : null,
                      )
                    : const SizedBox.shrink())),
      ]);
    });
  }
}
