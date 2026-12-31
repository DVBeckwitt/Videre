import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../home/models/phone_navigation.dart';
import '../../../desktop/platform.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../player/states/player.dart';
import '../../../player/views/components/mini_player_aware.dart';
import '../../../router.dart';
import '../../../settings/states/settings.dart';
import '../../../utils.dart';
import '../../../utils/motion.dart';
import '../../models/music_layout.dart';
import '../components/music_home_warm_host.dart';
import '../components/music_screen_privacy.dart';
import '../components/music_tab_header.dart';
import '../../services/local_music_library.dart';
import '../components/local_music_locations.dart';
import '../components/suspended_music_controls.dart';
import 'music.dart';
import 'music_discovery.dart';
import 'music_layout_editor.dart';
import 'music_library.dart';

@RoutePage()
class MainMusicTab extends StatelessWidget {
  const MainMusicTab({super.key});

  static Future<void> openSearch(TabsRouter tabs) async {
    final key = GlobalObjectKey<_MusicModeScreenState>(tabs);
    // A second tap can arrive before the newly selected tab has mounted.
    if (key.currentState == null) await WidgetsBinding.instance.endOfFrame;
    if (tabs.current.name == MainMusicRoute.name) {
      key.currentState?._openSearch();
    }
  }

  static void refreshActiveDestination(TabsRouter tabs) {
    if (tabs.current.name == MainMusicRoute.name) {
      GlobalObjectKey<_MusicModeScreenState>(tabs)
          .currentState
          ?._refreshActiveDestination();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabs = AutoTabsRouter.of(context, watch: true);
    final active = tabs.current.name == MainMusicRoute.name;
    // Retained tab pages remain mounted. Only the visible Music page may
    // handle Back, request focus, or refresh discovery recommendations.
    return TickerMode(
      enabled: active,
      child: ExcludeFocus(
        excluding: !active,
        child: MusicModeScreen(
            key: GlobalObjectKey<_MusicModeScreenState>(tabs),
            showSearchShortcut: context.select((SettingsCubit cubit) => cubit
                .state.phoneNavigation.top
                .contains(PhoneNavigationItem.search)),
            inMainPager: true),
      ),
    );
  }
}

@RoutePage()
class MusicShortcutScreen extends StatefulWidget {
  const MusicShortcutScreen(
      {super.key, required this.destination, this.canStartShuffle});

  final MusicDestination destination;
  final bool Function()? canStartShuffle;

  @override
  State<MusicShortcutScreen> createState() => _MusicShortcutScreenState();
}

class _MusicShortcutScreenState extends State<MusicShortcutScreen> {
  @override
  void initState() {
    super.initState();
    if (widget.canStartShuffle != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => unawaited(_shuffleLocalMusic()));
    }
  }

  Future<void> _shuffleLocalMusic() async {
    if (!mounted) return;
    final canStartShuffle = widget.canStartShuffle;
    if (canStartShuffle == null || !canStartShuffle()) return;
    final route = ModalRoute.of(context);
    final library = LocalMusicLibrary.instance;
    await library.loadForShuffle();
    if (!mounted || !canStartShuffle() || route?.isCurrent == false) return;
    final locals = AppLocalizations.of(context)!;
    final tracks = library.visibleTracks;
    if (tracks.isEmpty) {
      final message = localMusicSourceStatus(library, locals) ??
          (library.enabled
              ? locals.localMusicNoVisibleFiles
              : locals.localMusicChooseFolder);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      return;
    }
    final selection = library.selectionId;
    await context.read<PlayerCubit>().shuffleLocalMusic(tracks,
        queueTitle: locals.onDevice,
        isCurrent: () =>
            mounted &&
            canStartShuffle() &&
            route?.isCurrent != false &&
            library.acceptsSessionSelection(selection));
  }

  @override
  Widget build(BuildContext context) =>
      MusicModeScreen(initialDestination: widget.destination);
}

class MusicTabRefreshController {
  _MusicModeScreenState? _screen;

  void refreshActiveDestination() => _screen?._refreshActiveDestination();
}

class MusicModeScreen extends StatefulWidget {
  final bool showSearchShortcut;
  final Widget? mainNavigationRail;
  final bool inMainPager;
  final MusicDestination initialDestination;
  final MusicTabRefreshController? refreshController;

  const MusicModeScreen({
    super.key,
    this.showSearchShortcut = false,
    this.mainNavigationRail,
    this.inMainPager = false,
    this.initialDestination = MusicDestination.home,
    this.refreshController,
  });

  @override
  State<MusicModeScreen> createState() => _MusicModeScreenState();
}

class _MusicModeScreenState extends State<MusicModeScreen> {
  late List<MusicDestination> _order;
  late final PageController _pages;
  final _storage = PageStorageBucket();
  final _home = GlobalKey<MusicHomePageState>();
  final _library = GlobalKey<MusicLibraryPageState>();
  final _search = GlobalKey<MusicScreenState>();
  final _retained = {
    for (final destination in MusicDestination.values)
      destination: GlobalKey<_RetainedMusicPageState>(),
  };
  late MusicDestination _page;
  MusicHomeFilter _filter = MusicHomeFilter.forYou;
  Object? _pendingSearchFocus;
  Object? _searchTransition;

  @override
  void initState() {
    super.initState();
    widget.refreshController?._screen = this;
    _page = widget.initialDestination;
    _order = context.read<SettingsCubit>().state.musicLayout.destinations;
    _pages =
        PageController(initialPage: _order.indexOf(_page), keepPage: false);
    if (_page == MusicDestination.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pages.positions.length == 1) _openSearch();
      });
    }
  }

  void _applyOrder(List<MusicDestination> order) {
    _pendingSearchFocus = null;
    setState(() => _order = order);
    _pages.jumpToPage(order.indexOf(_page));
  }

  void _openSearch({MusicSearchSource? source}) =>
      _show(MusicDestination.search, focusSearch: true, searchSource: source);

  void _browse(MusicHomeFilter filter) {
    if (_page == MusicDestination.home && _filter == filter) {
      _select(MusicDestination.home);
      return;
    }
    if (filter == MusicHomeFilter.charts && _filter == filter) {
      _home.currentState?.revisitCharts();
    }
    setState(() => _filter = filter);
    if (_page != MusicDestination.home ||
        _pages.position.isScrollingNotifier.value) {
      _show(MusicDestination.home);
    }
  }

  void _select(MusicDestination page) {
    if (_pages.positions.length != 1) return;
    if (page == _page && !_pages.position.isScrollingNotifier.value) {
      if (page == MusicDestination.search &&
          !context.read<SettingsCubit>().state.refreshOnActiveTabTap) {
        _openSearch();
      } else {
        _refreshActiveDestination();
      }
      return;
    }
    if (page == MusicDestination.search) {
      _openSearch();
    } else {
      _show(page);
    }
  }

  void _refreshActiveDestination() {
    if (!context.read<SettingsCubit>().state.refreshOnActiveTabTap ||
        _pages.positions.length != 1 ||
        _pages.position.isScrollingNotifier.value ||
        !TickerMode.of(context) ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final player = context.read<PlayerCubit?>()?.state;
    if (player != null &&
        (player.isPip || !player.isHidden && !player.isMini)) {
      return;
    }
    _retained[_page]?.currentState?.scrollToTop();
    final refresh = switch (_page) {
      MusicDestination.home => _home.currentState?.refresh(),
      MusicDestination.library => _library.currentState?.refresh(),
      MusicDestination.search => _search.currentState?.refreshSearch(),
    };
    if (refresh != null) unawaited(refresh);
  }

  Future<void> _show(MusicDestination page,
      {bool focusSearch = false, MusicSearchSource? searchSource}) async {
    if (focusSearch && _pendingSearchFocus != null) return;
    final request = focusSearch ? Object() : null;
    _pendingSearchFocus = request;
    final from = _page;
    if (page != from || _pages.position.isScrollingNotifier.value) {
      if (page == MusicDestination.home) {
        MusicHomeWarmHost.prepareForNavigation(context);
      }
      final index = _order.indexOf(page);
      if (!(widget.inMainPager && getDeviceType() == DeviceType.phone) &&
          AppMotion.allowsMovement(context)) {
        if (request != null) setState(() => _searchTransition = request);
        try {
          await _pages.animateToPage(index,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut);
        } finally {
          if (mounted &&
              request != null &&
              identical(_searchTransition, request)) {
            setState(() => _searchTransition = null);
          }
        }
      } else {
        _pages.jumpToPage(index);
      }
    }
    if (request == null) return;
    // The retained search field can take focus after the page has been laid out.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _pendingSearchFocus != request) return;
    _pendingSearchFocus = null;
    // The pager can finish animating while Settings is opening over Music.
    if (_page == MusicDestination.search &&
        TickerMode.of(context) &&
        ModalRoute.isCurrentOf(context) != false) {
      _search.currentState?.focusSearch(
          source: searchSource,
          onBack: from == MusicDestination.search ? null : () => _show(from));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // An offstage page's animation may finish only after returning to Music.
    if (!TickerMode.of(context)) {
      _pendingSearchFocus = null;
    } else if (_page == MusicDestination.home &&
        ModalRoute.isCurrentOf(context) != false) {
      // A swipe or startup directly on Music has no destination tap.
      MusicHomeWarmHost.prepareForNavigation(context);
    }
  }

  @override
  void didUpdateWidget(MusicModeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshController != widget.refreshController) {
      if (identical(oldWidget.refreshController?._screen, this)) {
        oldWidget.refreshController?._screen = null;
      }
      widget.refreshController?._screen = this;
    }
  }

  @override
  void dispose() {
    if (identical(widget.refreshController?._screen, this)) {
      widget.refreshController?._screen = null;
    }
    _pages.dispose();
    super.dispose();
  }

  Widget _navigationBar(BuildContext context, {required bool compact}) {
    final locals = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    return NavigationBar(
      height: phoneNavigationHeight(context, compact: compact),
      backgroundColor: colors.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      indicatorColor: colors.surfaceContainerHighest,
      labelBehavior:
          compact ? NavigationDestinationLabelBehavior.alwaysHide : null,
      selectedIndex: _order.indexOf(_page),
      onDestinationSelected: (index) => _select(_order[index]),
      destinations: [
        for (final destination in _order)
          NavigationDestination(
              icon: Icon(destination.icon), label: destination.label(locals)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      MusicScreenPrivacySurface(child: _buildMusicMode(context));

  Widget _buildMusicMode(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final phone = getDeviceType() == DeviceType.phone;
    final embedded = widget.inMainPager || widget.mainNavigationRail != null;
    final embeddedPhone = phone && widget.inMainPager;
    final dock = embeddedPhone ? MiniPlayerDock.maybeOf(context) : null;
    final keyboardVisible =
        dock?.keyboardVisible ?? MediaQuery.viewInsetsOf(context).bottom > 0;
    final showSuspended =
        !keyboardVisible && !context.select(hasVisibleMusicPlayer);
    final slimNavigation = context.select(
        (SettingsCubit cubit) => cubit.state.musicLayout.slimNavigation);
    final phoneBar = phone && !embeddedPhone
        ? _navigationBar(context, compact: slimNavigation)
        : null;
    final discover = context.select((SettingsCubit cubit) => cubit
        .state.musicLayout.homeSections
        .contains(const MusicHomeSection.discover()));
    final homeFilter = discover ? _filter : MusicHomeFilter.forYou;
    MusicSectionTabs? phoneSections(MusicDestination destination) {
      if (!embeddedPhone || keyboardVisible) return null;
      return MusicSectionTabs(
          count: discover ? MusicHomeFilter.values.length + 1 : 2,
          below: showSuspended && destination == _page
              ? const SuspendedMusicControls()
              : null,
          bar: _MusicPhoneSections(
            destination: destination,
            filter: homeFilter,
            discover: discover,
            libraryFirst: _order.indexOf(MusicDestination.library) <
                _order.indexOf(MusicDestination.home),
            compact: slimNavigation || usesCompactMusicNavigation(context),
            onBrowse: _browse,
            onSelect: _select,
          ));
    }

    List<Widget> headerActions(MusicDestination destination) => [
          if (_page == destination) ...[
            if (embeddedPhone ||
                widget.showSearchShortcut ||
                destination == MusicDestination.library)
              IconButton(
                key: embeddedPhone
                    ? const ValueKey('music-section-search')
                    : null,
                tooltip: destination == MusicDestination.library
                    ? locals.musicSearchLibraryHint
                    : locals.search,
                onPressed: () => _openSearch(
                    source: destination == MusicDestination.library
                        ? MusicSearchSource.library
                        : MusicSearchSource.online),
                icon: const Icon(Icons.search),
              ),
            if (destination == MusicDestination.home)
              const MusicHomeEditButton(),
            const MusicSettingsButton(),
          ],
        ];
    return BlocListener<SettingsCubit, SettingsState>(
      listenWhen: (before, after) => !listEquals(
          before.musicLayout.destinations, after.musicLayout.destinations),
      listener: (_, state) => _applyOrder(state.musicLayout.destinations),
      child: Scaffold(
        bottomNavigationBar: phoneBar,
        body: SafeArea(
            left: false,
            right: false,
            bottom: false,
            child: Row(children: [
              if (widget.mainNavigationRail != null)
                widget.mainNavigationRail!
              else if (!phone && !widget.inMainPager)
                NavigationRail(
                  selectedIndex: _order.indexOf(_page),
                  onDestinationSelected: (index) => _select(_order[index]),
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (final destination in _order)
                      NavigationRailDestination(
                          icon: Icon(destination.icon),
                          label: Text(destination.label(locals))),
                  ],
                ),
              Expanded(
                child: Column(children: [
                  if (embedded && !embeddedPhone)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: EdgeInsets.symmetric(
                            horizontal: isLinuxDesktop ? 20 : 12,
                            vertical: isLinuxDesktop ? 14 : 0),
                        child: Row(children: [
                          if (isLinuxDesktop)
                            Padding(
                              padding:
                                  const EdgeInsetsDirectional.only(end: 24),
                              child: Text(locals.music,
                                  style:
                                      Theme.of(context).textTheme.titleLarge),
                            ),
                          for (final destination in _order)
                            Padding(
                              key: ValueKey(destination),
                              padding: const EdgeInsetsDirectional.only(end: 8),
                              child: ChoiceChip(
                                key: ValueKey(
                                    'music-section-${destination.name}'),
                                label: Text(destination.label(locals)),
                                selected: destination == _page,
                                onSelected: (_) => _select(destination),
                              ),
                            ),
                        ]),
                      ),
                    ),
                  if (showSuspended && !embeddedPhone)
                    const SuspendedMusicControls(),
                  Expanded(
                    child: _musicBody(
                        dock: dock,
                        child: PageStorage(
                            bucket: _storage,
                            child: PageView(
                              key: const PageStorageKey('music-mode-pages'),
                              controller: _pages,
                              // In the primary phone pager, horizontal page gestures
                              // follow the configured app tabs. The Music row selects
                              // Music sections, and their own horizontal lists scroll.
                              physics: widget.inMainPager
                                  ? const NeverScrollableScrollPhysics()
                                  : null,
                              onPageChanged: (index) {
                                final page = _order[index];
                                if (page != MusicDestination.search) {
                                  _search.currentState?.leaveSearch();
                                }
                                setState(() => _page = page);
                              },
                              children: [
                                for (final destination in _order)
                                  _RetainedMusicPage(
                                    key: _retained[destination],
                                    active: destination == _page,
                                    child: switch (destination) {
                                      MusicDestination.home => MusicHomePage(
                                          key: _home,
                                          sectionTabs:
                                              phoneSections(destination),
                                          phoneFilter:
                                              embeddedPhone ? homeFilter : null,
                                          onBrowse:
                                              embeddedPhone ? _browse : null,
                                          headerActions:
                                              headerActions(destination),
                                          showHeaderBack: !widget.inMainPager,
                                          showSearchShortcut: false,
                                          onSearch: () =>
                                              _show(MusicDestination.search),
                                          onLibrary: () =>
                                              _show(MusicDestination.library)),
                                      MusicDestination.search =>
                                        Column(children: [
                                          if (phoneSections(destination)
                                              case final tabs?)
                                            tabs,
                                          Expanded(
                                              child: MusicScreen(
                                                  key: _search, embedded: true))
                                        ]),
                                      MusicDestination.library =>
                                        MusicLibraryPage(
                                          key: _library,
                                          sectionTabs:
                                              phoneSections(destination),
                                          headerActions:
                                              headerActions(destination),
                                          showHeaderBack: !widget.inMainPager,
                                        ),
                                    },
                                  ),
                              ],
                            ))),
                  ),
                ]),
              ),
            ])),
      ),
    );
  }

  Widget _musicBody({required MiniPlayerDock? dock, required Widget child}) {
    final searchMoving = _searchTransition != null;
    final pane = dock == null
        ? child
        : MiniPlayerInset(
            enabled: dock.active && !dock.miniSuppressed, child: child);
    return Stack(fit: StackFit.expand, children: [
      MusicSettingsPlacement(inPage: !searchMoving, child: pane),
      // Programmatic page scrolling temporarily ignores pointer events inside
      // the pager. Keep Settings reachable while the Search shortcut moves.
      if (searchMoving)
        PositionedDirectional(
          top: 0,
          end: 4,
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            shape: const CircleBorder(),
            child: const MusicSettingsButton(),
          ),
        ),
    ]);
  }
}

class _MusicPhoneSections extends StatelessWidget {
  final MusicDestination destination;
  final MusicHomeFilter filter;
  final bool discover;
  final bool libraryFirst;
  final bool compact;
  final ValueChanged<MusicHomeFilter> onBrowse;
  final ValueChanged<MusicDestination> onSelect;

  const _MusicPhoneSections({
    required this.destination,
    required this.filter,
    required this.discover,
    required this.libraryFirst,
    required this.compact,
    required this.onBrowse,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final locals = AppLocalizations.of(context)!;
    final browsing = destination == MusicDestination.home;
    final singleLine =
        compact && MediaQuery.orientationOf(context) == Orientation.landscape;
    final refresh = context
        .select((SettingsCubit cubit) => cubit.state.refreshOnActiveTabTap);
    Widget tab(String key, String label, bool selected, VoidCallback select) =>
        Expanded(
            child: Semantics(
          key: ValueKey(key),
          selected: selected,
          button: true,
          child: InkWell(
            onTap: select,
            child: Container(
              constraints: BoxConstraints(
                  minHeight: compact ? kMinInteractiveDimension : 52),
              padding: const EdgeInsets.fromLTRB(2, 3, 2, 2),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  border: Border(
                      bottom: BorderSide(
                width: 3,
                color: selected ? colors.primary : Colors.transparent,
              ))),
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: singleLine ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: selected ? colors.primary : colors.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.bold : null,
                ),
              ),
            ),
          ),
        ));
    final library = tab(
        'music-section-library',
        locals.musicLibrary,
        destination == MusicDestination.library,
        () => onSelect(MusicDestination.library));
    return Material(
      key: const ValueKey('music-destination-bar'),
      color: colors.surface,
      child: Row(children: [
        if (libraryFirst) library,
        tab(
            'music-section-home',
            discover ? locals.musicHomeForYou : locals.home,
            browsing && filter == MusicHomeFilter.forYou,
            () => onBrowse(MusicHomeFilter.forYou)),
        if (discover) ...[
          tab(
              'music-home-filter-charts',
              locals.musicHomeCharts,
              browsing && filter == MusicHomeFilter.charts,
              () => onBrowse(MusicHomeFilter.charts)),
          tab(
              'music-home-filter-genres',
              locals.musicHomeGenres,
              browsing && filter == MusicHomeFilter.genres,
              () => onBrowse(MusicHomeFilter.genres)),
        ],
        if (!libraryFirst) library,
        if (destination == MusicDestination.search)
          IconButton(
              key: const ValueKey('music-section-search'),
              tooltip: refresh ? locals.refresh : locals.search,
              icon: Icon(refresh ? Icons.refresh : Icons.search),
              onPressed: () => onSelect(MusicDestination.search)),
      ]),
    );
  }
}

class _RetainedMusicPage extends StatefulWidget {
  final bool active;
  final Widget child;

  const _RetainedMusicPage(
      {super.key, required this.active, required this.child});

  @override
  State<_RetainedMusicPage> createState() => _RetainedMusicPageState();
}

class _RetainedMusicPageState extends State<_RetainedMusicPage>
    with AutomaticKeepAliveClientMixin {
  final _verticalPanes = <ScrollableState>{};

  @override
  bool get wantKeepAlive => true;

  bool _rememberScroll(ScrollMetrics metrics, int depth, BuildContext? source) {
    if (depth == 0 &&
        metrics.axis == Axis.vertical &&
        source?.mounted == true) {
      _verticalPanes.removeWhere((pane) => !pane.mounted);
      final pane = Scrollable.maybeOf(source!, axis: Axis.vertical);
      if (pane != null) _verticalPanes.add(pane);
    }
    return false;
  }

  void scrollToTop() {
    if (!widget.active) return;
    _verticalPanes.removeWhere((pane) => !pane.mounted);
    final duration = AppMotion.duration(context);
    // Compact Search can have independent scrollable controls and results.
    // Each page records its own top-level panes, apart from nested shelves.
    for (final pane in _verticalPanes.toList()) {
      final position = pane.position;
      if (position.context.notificationContext?.mounted != true ||
          !TickerMode.of(pane.context) ||
          !position.hasPixels ||
          !position.hasContentDimensions ||
          !position.hasViewportDimension ||
          position.viewportDimension <= 0 ||
          position.pixels <= position.minScrollExtent) {
        continue;
      }
      if (duration == Duration.zero) {
        position.jumpTo(position.minScrollExtent);
      } else {
        unawaited(position.animateTo(position.minScrollExtent,
            duration: duration, curve: Curves.easeInOutQuad));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return TickerMode(
      enabled: widget.active,
      child: ExcludeFocus(
        excluding: !widget.active,
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) => _rememberScroll(
              notification.metrics, notification.depth, notification.context),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) => _rememberScroll(
                notification.metrics, notification.depth, notification.context),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
