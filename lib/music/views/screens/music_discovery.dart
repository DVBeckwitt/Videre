import 'dart:async';
import 'dart:convert';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/content_filter/community_filter_widgets.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_starter_artists.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_card_playback.dart';
import 'package:clipious/music/views/components/music_chart_picker.dart';
import 'package:clipious/music/views/components/music_discovery_snooze.dart';
import 'package:clipious/music/views/components/music_dismissal_notice.dart';
import 'package:clipious/music/views/components/music_discovery_offline.dart';
import 'package:clipious/music/views/components/music_discovery_song_selection.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_song_selection_bar.dart';
import 'package:clipious/music/views/components/music_offline_recovery.dart';
import 'package:clipious/music/views/components/music_recommendation_collection.dart';
import 'package:clipious/music/views/components/music_recommendation_shelves.dart';
import 'package:clipious/music/views/components/music_starter_artists.dart';
import 'package:clipious/music/views/components/music_tab_header.dart';
import 'package:clipious/music/views/components/music_track_results.dart';
import 'package:clipious/music/views/screens/music_automatic_collections.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/music/views/screens/music_library.dart';
import 'package:clipious/music/views/components/music_home_playlists.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/player/states/player.dart' show PlayerCubit;
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/views/recommendation_settings.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/instance_activity_preferences.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/motion.dart';
import 'package:clipious/utils/views/components/placeholders.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

class MusicHomePage extends StatefulWidget {
  final VoidCallback onSearch;
  final VoidCallback onLibrary;
  final bool showSearchShortcut;
  final List<Widget>? headerActions;
  final bool showHeaderBack;

  const MusicHomePage({
    super.key,
    required this.onSearch,
    required this.onLibrary,
    this.showSearchShortcut = true,
    this.headerActions,
    this.showHeaderBack = false,
  });

  @override
  State<MusicHomePage> createState() => MusicHomePageState();
}

/// Local bookmarks and a bounded, category-checked Invidious selection. The
/// upstream trending endpoint no longer provides a Music category.
enum _DiscoverFilter { forYou, genres, charts }

class MusicHomePageState extends State<MusicHomePage> {
  final _scroll = ScrollController();
  final _songs = GlobalKey<_DiscoverySongsState>();
  final _discovery = GlobalKey();
  final _genres = GlobalKey<_MusicExploreState>();
  _DiscoverFilter _filter = _DiscoverFilter.forYou;
  final _loading = _DiscoveryLoading();
  final _songSelection = MusicDiscoverySelectionOwner();

  @override
  void initState() {
    super.initState();
    InstanceActivityPreferences.revision.addListener(_instanceChanged);
  }

  void _instanceChanged() => setState(() {});

  Future<void>? refresh() => _songs.currentState
      ?._refreshHome(_DiscoverySession(context.read<AppCubit>().state));

  void _showDiscovery([_DiscoverFilter? filter]) {
    if (filter != null && filter != _filter) setState(() => _filter = filter);
    final target = _discovery.currentContext;
    if (target != null) Scrollable.ensureVisible(target);
  }

  @override
  void dispose() {
    InstanceActivityPreferences.revision.removeListener(_instanceChanged);
    _scroll.dispose();
    _loading.dispose();
    _songSelection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The expanded phone player sits above the Navigator. Home can still be
    // the current route while the player covers its recommendation shelves.
    final covered = context.select((PlayerCubit? player) {
      final state = player?.state;
      return state != null &&
          (state.isPip || (!state.isHidden && !state.isMini));
    });
    final session = context.watch<AppCubit>().state;
    final source = ActivityInstanceRoute.primaryFor(
        db, InstanceActivity.music, session.server);
    final locals = AppLocalizations.of(context)!;
    final layout = context.select((SettingsCubit? settings) =>
        settings?.state.musicLayout ?? const MusicLayout.defaults());
    final firstSection = layout.homeSections.firstOrNull;
    final headerActions = widget.headerActions;
    bool showSectionHeading(MusicHomeSection section) =>
        headerActions == null || section != firstSection;
    final hasListenNow =
        layout.homeSections.contains(const MusicHomeSection.listenNow());
    final hasDiscover =
        layout.homeSections.contains(const MusicHomeSection.discover());
    Widget content(BuildContext context, Widget familiar, Widget picks,
            Set<String> displayedIds) =>
        _DiscoverySongs(
          key: _songs,
          displayedIds: displayedIds,
          listenNowVisible: hasListenNow,
          filter: hasDiscover ? _filter : null,
          refreshGenres: () =>
              _genres.currentState?.refresh() ?? Future.value(),
          builder: (fresh, songs) => _DiscoveryScroll(
            storageKey: 'music-home',
            controller: _scroll,
            children: [
              for (final section in layout.homeSections)
                if (section.playlistRef case final reference?)
                  MusicHomePlaylistSection(
                      key: ValueKey(section), reference: reference)
                else if (section == const MusicHomeSection.listenNow())
                  Column(
                    key: ValueKey(section),
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (showSectionHeading(section))
                        _SectionHeading(title: locals.musicHomeListenNow),
                      const MusicHomePinnedPlaylists(),
                      _MusicHomeShortcuts(
                        onSearch:
                            widget.showSearchShortcut ? widget.onSearch : null,
                        onLibrary: widget.onLibrary,
                        onDiscover: hasDiscover ? _showDiscovery : null,
                        onCharts: hasDiscover
                            ? () => _showDiscovery(_DiscoverFilter.charts)
                            : null,
                      ),
                      familiar,
                    ],
                  )
                else
                  KeyedSubtree(
                    key: ValueKey(section),
                    child: Column(
                      key: _discovery,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (showSectionHeading(section))
                          _SectionHeading(title: locals.musicHomeDiscover),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final (filter, label) in [
                              (_DiscoverFilter.forYou, locals.musicHomeForYou),
                              (_DiscoverFilter.genres, locals.musicHomeGenres),
                              (_DiscoverFilter.charts, locals.musicHomeCharts),
                            ])
                              ChoiceChip(
                                key: ValueKey(
                                    'music-home-filter-${filter.name}'),
                                label: Text(label),
                                selected: _filter == filter,
                                onSelected: (_) =>
                                    setState(() => _filter = filter),
                              ),
                          ],
                        ),
                        if (source == null &&
                            _filter != _DiscoverFilter.forYou &&
                            !session.globalLoading)
                          const Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: BrowseOfflineMusicButton(),
                          ),
                        if (_filter == _DiscoverFilter.charts && source != null)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              key: const ValueKey('music-home-choose-chart'),
                              icon: const Icon(Icons.public),
                              label: Text(locals.musicTopCharts),
                              onPressed: () => _openCharts(context),
                            ),
                          ),
                        if (_filter == _DiscoverFilter.forYou) ...[
                          const MusicStarterArtistsSection(),
                          const _SnoozedSongs(),
                          picks,
                          songs,
                        ],
                        Offstage(
                          offstage: _filter != _DiscoverFilter.genres,
                          child: TickerMode(
                            enabled: _filter == _DiscoverFilter.genres,
                            child: _MusicExplore(key: _genres),
                          ),
                        ),
                        fresh,
                      ],
                    ),
                  ),
            ],
          ),
        );
    final home = TickerMode(
      enabled: !covered,
      child: MusicDiscoverySelectionScope(
        owner: _songSelection,
        child: hasListenNow || hasDiscover
            ? MusicRecommendationShelves(
                key: ValueKey(('recommendations', source?.hashCode)),
                listenNowVisible: hasListenNow,
                discoverVisible:
                    hasDiscover && _filter == _DiscoverFilter.forYou,
                builder: content,
              )
            : content(context, const SizedBox.shrink(), const SizedBox.shrink(),
                const {}),
      ),
    );
    final contentWithStatus = _DiscoveryLoadingScope(
      loading: _loading,
      child: ValueListenableBuilder<bool>(
        valueListenable: _loading,
        builder: (context, loading, child) => Semantics(
          container: true,
          explicitChildNodes: true,
          liveRegion: loading,
          label: loading
              ? AppLocalizations.of(context)!.musicDiscoverLoading
              : null,
          child: child,
        ),
        child: home,
      ),
    );
    if (headerActions == null) return contentWithStatus;
    final title = switch (firstSection?.kind) {
      MusicHomeSectionKind.listenNow => locals.musicHomeListenNow,
      MusicHomeSectionKind.discover => locals.musicHomeDiscover,
      _ => locals.home,
    };
    return Column(children: [
      MusicTabHeader(
        title: title,
        actions: headerActions,
        showBack: widget.showHeaderBack,
      ),
      Expanded(child: contentWithStatus),
    ]);
  }
}

/// Keeps a single live region active while any initial section is loading.
class _DiscoveryLoading extends ValueNotifier<bool> {
  _DiscoveryLoading() : super(false);

  int _sections = 0;
  bool _scheduled = false;
  bool _disposed = false;

  void updateSections(int delta) {
    _sections += delta;
    if (_scheduled || _disposed) return;
    _scheduled = true;
    // Coalesce shelves that appear and resolve in the same frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_disposed) value = _sections > 0;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class _DiscoveryLoadingScope extends InheritedWidget {
  final _DiscoveryLoading loading;

  const _DiscoveryLoadingScope({required this.loading, required super.child});

  @override
  bool updateShouldNotify(_DiscoveryLoadingScope oldWidget) =>
      loading != oldWidget.loading;
}

class _DiscoveryPlaceholder extends StatefulWidget {
  final Widget child;

  const _DiscoveryPlaceholder({super.key, required this.child});

  @override
  State<_DiscoveryPlaceholder> createState() => _DiscoveryPlaceholderState();
}

class _DiscoveryPlaceholderState extends State<_DiscoveryPlaceholder> {
  _DiscoveryLoading? _loading;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final loading = context
        .dependOnInheritedWidgetOfExactType<_DiscoveryLoadingScope>()!
        .loading;
    if (_loading == loading) return;
    _loading?.updateSections(-1);
    _loading = loading;
    loading.updateSections(1);
  }

  @override
  void dispose() {
    _loading?.updateSections(-1);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: ExcludeFocus(
          child: IgnorePointer(
            child: AppMotion.allowsMovement(context)
                ? TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0.6, end: 1),
                    duration: AppMotion.duration(context),
                    child: widget.child,
                    builder: (_, opacity, child) =>
                        Opacity(opacity: opacity, child: child),
                  )
                : widget.child,
          ),
        ),
      );
}

class _DiscoveryShelfPlaceholder extends StatelessWidget {
  final String? title;

  const _DiscoveryShelfPlaceholder({super.key, this.title});

  @override
  Widget build(BuildContext context) => _DiscoveryPlaceholder(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title case final title?) _SectionHeading(title: title),
            MusicCatalogShelf(
              itemCount: 10,
              itemBuilder: (context, _) => const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AspectRatio(
                      aspectRatio: 1, child: _DiscoveryPlaceholderBlock()),
                  SizedBox(height: 6),
                  FractionallySizedBox(
                      widthFactor: 0.8, child: TextPlaceHolder()),
                  SizedBox(height: 6),
                  FractionallySizedBox(
                    widthFactor: 0.55,
                    child: TextPlaceHolder(small: true),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
}

class _DiscoveryPlaceholderBlock extends StatelessWidget {
  const _DiscoveryPlaceholderBlock();

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.secondaryContainer,
          borderRadius: BorderRadius.circular(6),
        ),
      );
}

class _SnoozedSongs extends StatelessWidget {
  const _SnoozedSongs();

  @override
  Widget build(BuildContext context) {
    final profileId = context.select((AppCubit app) => app.state.profileId);
    if (profileId != db.profileId) return const SizedBox.shrink();
    final visibility = MusicVisibility.forProfile(db, profileId);
    return ListenableBuilder(
      listenable: visibility,
      builder: (context, _) => visibility.activeSnoozes.isEmpty
          ? const SizedBox.shrink()
          : Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () => showMusicDiscoverySnoozes(context, visibility),
                icon: const Icon(Icons.snooze),
                label: Text(
                    AppLocalizations.of(context)!.musicDiscoverySnoozedSongs),
              ),
            ),
    );
  }
}

Future<void> _openCharts(BuildContext context) async {
  final app = context.read<AppCubit>();
  final session = app.state;
  final database = db;
  final route = ModalRoute.of(context);
  if (session.server == null || !_sameSession(session, session)) return;

  final playlistId = await showMusicChartPicker(context,
      browsingCountry: database.getSettings(browsingCountry)?.value ?? 'US');
  if (playlistId != null &&
      context.mounted &&
      identical(database, db) &&
      (route?.isCurrent ?? true) &&
      _sameSession(session, app.state)) {
    context.router
        .push(MusicRoute(playlistId: playlistId, publicPlaylist: true));
  }
}

class _MusicHomeShortcuts extends StatelessWidget {
  final VoidCallback? onSearch;
  final VoidCallback onLibrary;
  final VoidCallback? onDiscover;
  final VoidCallback? onCharts;

  const _MusicHomeShortcuts({
    required this.onSearch,
    required this.onLibrary,
    required this.onDiscover,
    required this.onCharts,
  });

  @override
  Widget build(BuildContext context) {
    final layout = context.select((SettingsCubit? settings) =>
        settings?.state.musicLayout ?? const MusicLayout.defaults());

    final colors = Theme.of(context).colorScheme;
    final locals = AppLocalizations.of(context)!;
    final actions = <MusicShortcut, VoidCallback>{
      if (onSearch case final search?) MusicShortcut.search: search,
      MusicShortcut.library: onLibrary,
      MusicShortcut.likedSongs: () =>
          MusicAutomaticCollectionsPage.open(context, showLikes: true),
      MusicShortcut.charts: onCharts ?? () => _openCharts(context),
      if (onDiscover case final discover?) MusicShortcut.discover: discover,
      MusicShortcut.recommendations: () => showRecommendationSettings(context),
    };
    final shortcuts = layout.showHomeShortcuts
        ? layout.shortcuts.where(actions.containsKey)
        : const <MusicShortcut>[];
    final style = TextButton.styleFrom(
      backgroundColor: colors.surfaceContainerHigh,
      foregroundColor: colors.onSurfaceVariant,
      minimumSize: const Size(0, 32),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      shape: const StadiumBorder(),
    );
    return SingleChildScrollView(
      key: const ValueKey('music-home-shortcuts'),
      scrollDirection: Axis.horizontal,
      physics: const AlwaysScrollableScrollPhysics(),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: TextButton.icon(
              key: const ValueKey('music-home-saved-library'),
              onPressed: () => MusicLibraryPage.openSavedSongs(context),
              style: style,
              icon: const Icon(Icons.library_music_outlined, size: 18),
              label: Text(locals.musicSavedSongs),
            ),
          ),
          for (final shortcut in shortcuts)
            Padding(
              key: ValueKey(shortcut),
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Builder(
                builder: (buttonContext) => TextButton(
                  key: ValueKey('music-home-${shortcut.name}'),
                  onPressed: actions[shortcut],
                  onFocusChange: (focused) {
                    if (focused) Scrollable.ensureVisible(buttonContext);
                  },
                  style: style,
                  child: Text(shortcut.label(locals)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

List<String> _savedArtistNames(MusicLibraryService library) {
  final artists = <String>[];
  final seen = <String>{};
  for (final entry in library.entries) {
    final artist = switch (entry.kind) {
      MusicLibraryKind.song => entry.subtitle.trim(),
      MusicLibraryKind.artist => entry.title.trim(),
      _ => '',
    };
    if (artist.isNotEmpty && seen.add(artist.toLowerCase())) {
      artists.add(artist);
      if (artists.length == 3) break;
    }
  }
  return artists;
}

/// Admission snapshot for a page-local selection. The song cache contains only
/// display metadata, never playback responses.
class _DiscoverySession {
  final AppState app;
  final IDbClient database;
  final SocksProxyConfig proxy;
  final Server? musicServer;
  final String country;
  final String filters;

  _DiscoverySession(this.app)
      : database = db,
        proxy = NetworkProxy.instance.config,
        musicServer = ActivityInstanceRoute.primaryFor(
            db, InstanceActivity.music, app.server),
        country = db.getSettings(browsingCountry)?.value ?? 'US',
        filters = jsonEncode([
          for (final filter in db.getAllFilters())
            [filter.uuid, filter.toJson()],
        ]);

  bool sameConnection(_DiscoverySession other) =>
      identical(database, other.database) &&
      !_sessionChanged(app, other.app) &&
      musicServer == other.musicServer &&
      identical(proxy, other.proxy);

  bool matches(_DiscoverySession other) =>
      sameConnection(other) &&
      country == other.country &&
      filters == other.filters;

  bool get eligible =>
      musicServer != null &&
      _sameSession(app, app) &&
      !NetworkProxy.instance.isChanging;
}

typedef _DiscoveryBatch = ({
  List<MusicTrack> songs,
  Map<String, String> reasons
});

class _DiscoverySongs extends StatefulWidget {
  final _DiscoverFilter? filter;
  final Set<String> displayedIds;
  final bool listenNowVisible;
  final Future<void> Function() refreshGenres;
  final Widget Function(Widget fresh, Widget songs) builder;
  const _DiscoverySongs({
    super.key,
    required this.filter,
    required this.displayedIds,
    required this.listenNowVisible,
    required this.refreshGenres,
    required this.builder,
  });

  @override
  State<_DiscoverySongs> createState() => _DiscoverySongsState();
}

class _DiscoverySongsState extends State<_DiscoverySongs>
    with WidgetsBindingObserver {
  final _freshSelection = GlobalKey<_FreshSelectionState>();
  _DiscoverySession? _session;
  final _batches = <String?, _DiscoveryBatch>{};
  final _failures = <String?, Object>{};
  final _requestedExclusions = <String?, Set<String>>{};
  final _refreshForLayout = <String?>{};
  String? _artist;
  int _artistSelectionRevision = 0;
  UndoMusicDismissal? _visibleUndo;
  String? _loadingArtist;
  int _generation = 0;
  bool _loading = false;
  Future<void>? _request;
  InvidiousServiceError? _pauseFailure;
  bool get _paused => _pauseFailure != null;
  Timer? _cooldown;
  bool _visible = false;
  late bool _foreground;
  bool _showCommunityHidden = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    NetworkProxy.instance.addBeforeApply(_beforeProxyChange);
  }

  @override
  void didUpdateWidget(covariant _DiscoverySongs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenNowVisible == widget.listenNowVisible) return;
    if (widget.listenNowVisible) {
      _refreshForLayout.clear();
      return;
    }
    // Only an explicit section change can reopen completed lookups.
    for (final entry in _requestedExclusions.entries) {
      if (entry.value.any((id) => !widget.displayedIds.contains(id))) {
        _refreshForLayout.add(entry.key);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    setState(() {
      _foreground = foreground;
      if (!foreground) _cancelLoading();
    });
  }

  @override
  void dispose() {
    _generation++;
    _cooldown?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.removeBeforeApply(_beforeProxyChange);
    super.dispose();
  }

  void _reset() {
    _generation++;
    _artist = null;
    _batches.clear();
    _failures.clear();
    _requestedExclusions.clear();
    _refreshForLayout.clear();
    _loading = false;
    _showCommunityHidden = false;
  }

  void _cancelLoading() {
    if (!_loading) return;
    _generation++;
    _loading = false;
  }

  void _clearPause() {
    _cooldown?.cancel();
    _cooldown = null;
    _pauseFailure = null;
  }

  void _pause(InvidiousServiceError error) {
    _pauseFailure = error;
    final delay = error.localRetryAfterFor(_session?.musicServer?.url);
    if (delay == null || delay <= Duration.zero) return;
    _cooldown?.cancel();
    _cooldown = Timer(delay, () {
      if (mounted) setState(() => _cooldown = null);
    });
  }

  Future<void> _beforeProxyChange() async {
    if (!mounted) return;
    setState(() {
      _clearPause();
      _reset();
      _session = null;
    });
  }

  bool _sameConnection(_DiscoverySession session) =>
      mounted &&
      session.eligible &&
      session.matches(_DiscoverySession(context.read<AppCubit>().state));

  bool get _pageVisible =>
      mounted &&
      widget.filter == _DiscoverFilter.forYou &&
      _foreground &&
      TickerMode.of(context) &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  bool _current(_DiscoverySession session, String? artist) =>
      _pageVisible &&
      _sameConnection(session) &&
      (artist == null ||
          _savedArtistNames(MusicLibraryService.forProfile(
                  session.database, session.app.profileId))
              .contains(artist));

  Future<void> _load(_DiscoverySession session, String? artist) {
    if (!_current(session, artist)) return Future.value();
    if (_loading) return _request!;
    if (_paused) return Future.value();
    return _request = _loadDiscovery(session, artist);
  }

  Future<void> _loadDiscovery(_DiscoverySession session, String? artist) async {
    final generation = _generation;
    bool current() => generation == _generation && _current(session, artist);
    final exclusions = widget.displayedIds;
    setState(() {
      _loadingArtist = artist;
      _loading = true;
      _failures.remove(artist);
      _requestedExclusions[artist] = exclusions;
      _refreshForLayout.remove(artist);
    });
    try {
      final songs = await musicCatalogService.getDiscoverySongs(
          artist: artist,
          excludeVideoIds: exclusions,
          isCurrent: current,
          onInstanceFailure: (error) {
            if (current()) _pause(error);
          });
      if (!current()) return;
      final recommendations = RecommendationService.forProfile(
          session.database, session.app.profileId);
      final batch = await _rank(recommendations, songs);
      if (current() &&
          (batch.songs.isNotEmpty ||
              _batches[artist]?.songs.isNotEmpty != true)) {
        _batches[artist] = batch;
      }
    } catch (error) {
      if (current()) {
        _failures[artist] = error;
        if (error is InvidiousServiceError && musicDiscoveryMustStop(error)) {
          _pause(error);
        }
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          if (!_sameConnection(session)) {
            _reset();
          }
        });
      }
    }
  }

  Future<void> _refreshHome(_DiscoverySession session) async {
    if (widget.filter == _DiscoverFilter.genres) return widget.refreshGenres();
    if (widget.filter == _DiscoverFilter.charts) {
      await _freshSelection.currentState?.refreshShelves();
      return;
    }
    final generation = _generation;
    bool current() =>
        generation == _generation && _pageVisible && _sameConnection(session);
    if (!current()) return;
    final fresh = _freshSelection.currentState;
    final previous = fresh?._request;
    final freshWasLoading = fresh?._loading == true;
    final artist = _artist;
    final primingAnotherSeed = _loading && _loadingArtist != artist;

    await _load(session, artist);
    if (primingAnotherSeed && current() && !_paused && _artist == artist) {
      await _load(session, artist);
    }
    if (!current() ||
        fresh == null ||
        !identical(fresh, _freshSelection.currentState)) {
      return;
    }
    // A chart or release request can finish while discovery is still loading.
    // Reuse work started before or during this pull instead of requesting it twice.
    final freshRequest = fresh._request;
    if (freshWasLoading || !identical(previous, freshRequest)) {
      await freshRequest;
    } else if (!_paused) {
      await fresh.refreshShelves();
    }
  }

  Future<_DiscoveryBatch> _rank(
      RecommendationService recommendations, List<MusicTrack> songs) async {
    final ranked = await recommendations.rankMusic(songs, surface: 'discover');
    return (
      songs: _rankedSelection(recommendations, songs, ranked),
      reasons: {
        if (ranked.available)
          for (final entry in ranked.items) entry.item.videoId: entry.reason,
      }
    );
  }

  List<MusicTrack> _rankedSelection(RecommendationService recommendations,
      List<MusicTrack> songs, RecommendationResult<MusicTrack> ranked) {
    // Keep loaded metadata for temporary community-filter reveal.
    // Such hidden entries do not enter the ranker or get an invented reason.
    // Personal exclusions and manual filters still remove them permanently.
    final admitted =
        recommendations.eligibleMusic(songs, includeCommunityHidden: true);
    if (!ranked.available) return admitted;
    final admittedIds = admitted.map((track) => track.videoId).toSet();
    final rankedIds = ranked.items.map((entry) => entry.item.videoId).toSet();
    return [
      ...ranked.items
          .map((entry) => entry.item)
          .where((track) => admittedIds.contains(track.videoId)),
      ...admitted.where((track) => !rankedIds.contains(track.videoId)),
    ];
  }

  Future<void> _feedback(
      _DiscoverySession session,
      String? artist,
      _DiscoveryBatch batch,
      MusicTrack song,
      RecommendationFeedback feedback) async {
    bool current() =>
        _current(session, artist) &&
        _artist == artist &&
        identical(_batches[artist]?.songs, batch.songs);
    if (!current()) return;
    final recommendations = RecommendationService.forProfile(
        session.database, session.app.profileId);
    try {
      if (feedback != RecommendationFeedback.like) {
        final selection = _artistSelectionRevision;
        final undo =
            await recommendations.dismissMusicRecommendation(song, feedback);
        bool sessionCurrent() => _pageVisible && _sameConnection(session);
        if (undo == null || !mounted || !sessionCurrent()) return;
        _visibleUndo = undo;
        await showMusicDismissalNotice(context,
            feedback: feedback,
            undo: undo,
            isCurrent: sessionCurrent, onRestored: () {
          if (selection == _artistSelectionRevision &&
              identical(_batches[artist], batch)) {
            setState(() => _artist = artist);
          }
        }).whenComplete(() {
          if (identical(_visibleUndo, undo)) _visibleUndo = null;
        });
        return;
      }
      await recommendations.feedback(
          song.toVideo(), RecommendationDomain.music, feedback);
      if (!current() || _visibleUndo != null) return;
      final ranked = await _rank(recommendations, batch.songs);
      if (current()) setState(() => _batches[artist] = ranked);
    } catch (_) {
      if (mounted && current()) {
        showMusicRecommendationError(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SettingsCubit?>();
    final session = _DiscoverySession(context.watch<AppCubit>().state);
    if (_session?.matches(session) != true) {
      if (_session?.musicServer != session.musicServer ||
          !identical(_session?.proxy, session.proxy) ||
          _session?.app.profileId != session.app.profileId) {
        _clearPause();
      }
      _reset();
      _session = session;
    }
    final visible = _pageVisible;
    if (_visible && !visible) _cancelLoading();
    _visible = visible;
    final library = session.eligible
        ? MusicLibraryService.forProfile(
            session.database, session.app.profileId)
        : null;
    final recommendations = session.eligible
        ? RecommendationService.forProfile(
            session.database, session.app.profileId)
        : null;
    final starterArtists = session.eligible
        ? MusicStarterArtists(session.database, session.app.profileId)
        : null;
    final visibility = session.eligible
        ? MusicVisibility.forProfile(session.database, session.app.profileId)
        : null;
    return RefreshIndicator(
      key: const ValueKey('music-home-pull-refresh'),
      notificationPredicate: (notification) =>
          notification.depth == 0 && notification.metrics.axis == Axis.vertical,
      onRefresh: () => _refreshHome(session),
      child: ListenableBuilder(
        listenable: Listenable.merge([
          communityFilters.changes,
          library?.changes,
          recommendations?.changes,
          starterArtists?.changes,
          visibility,
        ]),
        builder: (context, _) =>
            library == null || recommendations == null || visibility == null
                ? widget.builder(
                    const SizedBox.shrink(), _offlineSelection(session))
                : _buildSelection(context, session, library, recommendations,
                    visibility, starterArtists?.picks ?? const []),
      ),
    );
  }

  Widget _offlineSelection(_DiscoverySession session,
      {List<Video> Function()? selectedSongs}) {
    if (isTv) return const SizedBox.shrink();
    bool current() =>
        mounted &&
        identical(session.database, db) &&
        _sameSession(session.app, context.read<AppCubit>().state);
    final manager = context.read<DownloadManagerCubit?>();
    if (manager == null || !current()) return const SizedBox.shrink();
    return MusicDiscoveryOffline(
      key: ValueKey((session.database, session.app.profileId, manager)),
      manager: manager,
      profileId: session.app.profileId,
      isCurrent: current,
      selectedSongs: selectedSongs,
    );
  }

  Widget _buildSelection(
      BuildContext context,
      _DiscoverySession session,
      MusicLibraryService library,
      RecommendationService recommendations,
      MusicVisibility visibility,
      List<MusicStarterArtistPick> starterArtists) {
    final seeds = <String?>[null, ..._savedArtistNames(library)];
    Iterable<MusicTrack> ordered(String? seed, Iterable<MusicTrack> tracks) {
      if (seed != null || starterArtists.isEmpty) return tracks;
      final matching = <MusicTrack>[];
      final remaining = <MusicTrack>[];
      for (final track in tracks) {
        if (MusicStarterArtists.matches(track, starterArtists)) {
          matching.add(track);
        } else {
          remaining.add(track);
        }
      }
      return [...matching, ...remaining];
    }

    final savedSongs = {
      for (final entry in library.entries)
        if (entry.kind == MusicLibraryKind.song) entry.id,
    };
    _batches.removeWhere((seed, _) => !seeds.contains(seed));
    _failures.removeWhere((seed, _) => !seeds.contains(seed));
    _requestedExclusions.removeWhere((seed, _) => !seeds.contains(seed));
    _refreshForLayout.retainAll(seeds);
    if (_loading && !seeds.contains(_loadingArtist)) _cancelLoading();
    bool needsLoad(String? seed) =>
        !_failures.containsKey(seed) &&
        (!_batches.containsKey(seed) || _refreshForLayout.contains(seed));
    final pending = seeds.where(needsLoad);
    if (_visible && !_loading && !_paused && pending.isNotEmpty) {
      final next = pending.first;
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (generation == _generation && needsLoad(next)) {
          _load(session, next);
        }
      });
    }
    bool availableHere(MusicTrack song) =>
        !widget.displayedIds.contains(song.videoId) &&
        !visibility.isSnoozed(song.videoId);
    final choices = {
      for (final seed in seeds)
        if (_batches[seed] case final batch?)
          seed: musicTrackResults(
              recommendations.eligibleMusic(
                  (seed == null
                          ? ordered(seed, batch.songs)
                          : batch.songs.where(
                              (song) => !savedSongs.contains(song.videoId)))
                      .where(availableHere),
                  includeCommunityHidden: true),
              showHidden: _showCommunityHidden),
    };
    final ready = choices.keys
        .where((seed) => choices[seed]!.visible.isNotEmpty)
        .toList();
    if (!ready.contains(_artist)) _artist = ready.firstOrNull;
    final artist = _artist;
    final batch = _batches[artist];
    final results = choices[artist];
    final songs = results?.visible ?? const <MusicTrackResult>[];
    final hidden = choices.values.fold(0, (sum, result) => sum + result.hidden);
    final locals = AppLocalizations.of(context)!;
    final failed = _failures.containsKey(artist);
    final missing = _failures.keys
        .where((seed) => _batches[seed]?.songs.isNotEmpty != true)
        .toList();
    final connectionFailed =
        isMusicBrowseConnectionFailure(_failures[artist]) ||
            isMusicBrowseConnectionFailure(_pauseFailure) ||
            missing
                .any((seed) => isMusicBrowseConnectionFailure(_failures[seed]));
    List<MusicTrack> playable(String? seed, Iterable<MusicTrack> tracks) =>
        recommendations.eligibleMusic(
            (seed == null
                    ? ordered(seed, tracks)
                    : tracks.where((song) =>
                        !library.contains(MusicLibraryKind.song, song.videoId)))
                .where(availableHere),
            includeCommunityHidden: _showCommunityHidden);
    bool readyNow(String? seed) {
      final saved = _batches[seed];
      return saved != null &&
          _current(session, seed) &&
          playable(seed, saved.songs).isNotEmpty;
    }

    return widget.builder(
        _FreshSelection(
          key: _freshSelection,
          session: session,
          filter: widget.filter,
          artists: [
            for (final entry in library.entries
                .where((entry) => entry.kind == MusicLibraryKind.artist)
                .take(3))
              entry.id,
          ],
        ),
        Column(
          key: const ValueKey('music-discovery'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Expanded(
                child: Text(locals.musicDiscoverHint,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
              if (songs.isNotEmpty ||
                  (batch != null && missing.isEmpty && !_paused))
                IconButton(
                  key: const ValueKey('music-discovery-refresh'),
                  tooltip: locals.refresh,
                  onPressed:
                      _loading || _paused ? null : () => _load(session, artist),
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ]),
            if (ready.any((seed) => seed != null)) ...[
              Text(locals.musicDiscoverByArtist),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final seed in ready)
                      ChoiceChip(
                        label: Text(seed ?? locals.musicDiscoverAllMusic,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                        selected: seed == artist,
                        onSelected: (selected) {
                          if (selected && seed != artist && readyNow(seed)) {
                            setState(() {
                              _artist = seed;
                              _artistSelectionRevision++;
                            });
                          }
                        },
                      ),
                  ],
                ),
              ),
            ],
            if (_visible &&
                ready.isEmpty &&
                hidden == 0 &&
                !_paused &&
                missing.isEmpty &&
                (pending.isNotEmpty || _loading))
              const _DiscoveryShelfPlaceholder(
                  key: ValueKey('music-discovery-loading')),
            if (missing.isNotEmpty || failed || _paused)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  failed && songs.isNotEmpty
                      ? locals.musicDiscoverRefreshFailed
                      : locals.musicLoadError,
                  key: const ValueKey('music-discovery-failure'),
                ),
              ),
            if (hidden > 0)
              CommunityHiddenNotice(
                count: hidden,
                showing: _showCommunityHidden,
                onToggle: () => setState(
                    () => _showCommunityHidden = !_showCommunityHidden),
              ),
            if (batch != null && songs.isNotEmpty)
              MusicDiscoverySongSelection(
                source: (
                  session.database,
                  session.app.profileId,
                  session.app.sessionRevision,
                  session.proxy,
                  session.country,
                  session.filters,
                  _artistSelectionRevision,
                  artist
                ),
                songs: [for (final (song, _) in songs) song.toVideo()],
                isCurrent: () => _artist == artist && _sameConnection(session),
                builder: (context, selection) => MusicCatalogShelf(
                  key: const ValueKey('music-discovery-songs'),
                  itemCount: songs.length,
                  itemBuilder: (context, index) {
                    final (song, matches) = songs[index];
                    final MusicCardOrigin cardOrigin = (
                      surface: MusicCardSurface.discovery,
                      collectionId: artist,
                      entryId: song.videoId,
                    );
                    final reason = batch.reasons[song.videoId];
                    // Opening a menu can cancel a pending refresh. Its actions still
                    // belong to this displayed list until the selection changes.
                    bool currentSong() =>
                        _artist == artist &&
                        identical(_batches[artist]?.songs, batch.songs) &&
                        _current(session, artist) &&
                        playable(artist, [song]).isNotEmpty;
                    Future<void> open() async {
                      if (context.mounted && currentSong()) {
                        await _openSong(
                            context, song.toVideo(), locals.musicDiscover,
                            cardOrigin: cardOrigin);
                      }
                    }

                    final recommendation = MusicSongRecommendation(
                        reason: reason,
                        isCurrent: currentSong,
                        onSnooze: () => showMusicDiscoverySnooze(
                            context, visibility, song, currentSong),
                        onFeedback: reason == null
                            ? null
                            : (feedback) => _feedback(
                                session, artist, batch, song, feedback));
                    final selected = selection.selected(index);
                    final select = selection.toggle(index);
                    return MusicCatalogCard(
                      key: ValueKey('music-discovery-${song.videoId}'),
                      title: song.title,
                      subtitle: song.artists.join(', '),
                      song: song,
                      showPlayIndicator: true,
                      cardOrigin: cardOrigin,
                      badge: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (matches.isNotEmpty)
                          Flexible(
                              child: CommunityMatchLabels(
                                  matches: matches, compact: true)),
                        if (selected == null)
                          MusicLibraryActions(
                            videos: [song.toVideo()],
                            onPlay: open,
                            recommendation: recommendation,
                            onSelectSong: select,
                          )
                        else
                          MusicSongSelectButton(
                              selected: selected, onPressed: select),
                      ]),
                      selected: selected,
                      onSelect: select,
                      onOpen: open,
                    );
                  },
                ),
              )
            else if (pending.isEmpty &&
                !_loading &&
                missing.isEmpty &&
                hidden == 0)
              Text(locals.musicDiscoverEmpty,
                  key: const ValueKey('music-discovery-empty')),
            _offlineSelection(session,
                selectedSongs: batch != null && songs.isNotEmpty
                    ? () {
                        if (_artist != artist ||
                            !identical(_batches[artist]?.songs, batch.songs) ||
                            !_current(session, artist)) {
                          return const [];
                        }
                        return playable(artist, batch.songs)
                            .map((track) => track.toVideo())
                            .toList(growable: false);
                      }
                    : null),
            if (missing.isNotEmpty || _paused || connectionFailed)
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('music-discovery-retry'),
                    onPressed: _loading || _cooldown != null
                        ? null
                        : () {
                            if (!_sameConnection(session) || !_pageVisible) {
                              return;
                            }
                            final refreshPartial =
                                (_paused || connectionFailed) &&
                                    pending.isEmpty &&
                                    missing.isEmpty;
                            setState(() {
                              _clearPause();
                              for (final seed in missing) {
                                _failures.remove(seed);
                                _batches.remove(seed);
                              }
                            });
                            if (refreshPartial) _load(session, artist);
                          },
                    icon: const Icon(Icons.refresh),
                    label: Text(locals.retry),
                  ),
                  if (connectionFailed)
                    const BrowseOfflineMusicButton(
                        key: ValueKey('music-discovery-browse-offline')),
                ],
              ),
          ],
        ));
  }
}

class _MusicExplore extends StatefulWidget {
  const _MusicExplore({super.key});

  @override
  State<_MusicExplore> createState() => _MusicExploreState();
}

class _MusicExploreState extends State<_MusicExplore>
    with WidgetsBindingObserver {
  // A null result can be retried on a later visit. An empty verified selection
  // stays hidden without repeating the same search.
  final _recordings = <String, List<MusicTrack>?>{};
  _DiscoverySession? _session;
  DateTime? _retryAfter;
  late bool _foreground;
  bool _active = false;
  bool _preparing = false;
  Completer<void>? _pull;
  int _visit = 0;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    NetworkProxy.instance.addBeforeApply(_proxyChanging);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    setState(() {
      _foreground = foreground;
      _visit++;
    });
  }

  Future<void> _proxyChanging() async {
    if (mounted) setState(() => _session = null);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.removeBeforeApply(_proxyChanging);
    _finishPull();
    super.dispose();
  }

  bool get _visible =>
      mounted &&
      _foreground &&
      TickerMode.of(context) &&
      (ModalRoute.isCurrentOf(context) ?? true);

  bool _same(_DiscoverySession session) =>
      mounted &&
      identical(session, _session) &&
      session.eligible &&
      session.matches(_DiscoverySession(context.read<AppCubit>().state));

  Future<void> refresh() {
    if (!_active || _retryAfter?.isAfter(DateTime.now()) == true) {
      return Future.value();
    }
    final pull = _pull;
    if (pull != null) return pull.future;
    final next = _pull = Completer<void>();
    setState(() {
      if (!_preparing) _recordings.clear();
    });
    return next.future;
  }

  void _finishPull() {
    _pull?.complete();
    _pull = null;
  }

  void _prepare(_DiscoverySession session) {
    if (!_active || _retryAfter?.isAfter(DateTime.now()) == true) {
      _finishPull();
      return;
    }
    if (_preparing) return;
    final genre = musicExploreGenres
        .where((genre) => !_recordings.containsKey(genre))
        .firstOrNull;
    if (genre == null) {
      _finishPull();
      return;
    }
    final visit = _visit;
    bool current() => visit == _visit && _same(session) && _visible;
    void stopBatch(InvidiousServiceError error) {
      if (!current() || !musicDiscoveryMustStop(error)) return;
      if (error.localRetryAfterFor(session.musicServer?.url) case final delay?
          when delay > Duration.zero) {
        _retryAfter = DateTime.now().add(delay);
      }
      for (final remaining in musicExploreGenres) {
        _recordings.putIfAbsent(remaining, () => null);
      }
    }

    _preparing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!current()) return;
        final songs = await musicCatalogService.getGenreSongs(genre,
            isCurrent: current, onInstanceFailure: stopBatch);
        if (current()) _recordings[genre] = songs;
      } catch (error) {
        if (!current()) return;
        _recordings[genre] = null;
        if (error is InvidiousServiceError) stopBatch(error);
      } finally {
        _preparing = false;
        if (mounted) setState(() {});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SettingsCubit?>();
    final snapshot = _DiscoverySession(context.watch<AppCubit>().state);
    if (_session?.matches(snapshot) != true) {
      _visit++;
      _session = snapshot;
      _recordings.clear();
      _retryAfter = null;
    }
    final session = _session!;
    final active = session.eligible && _visible;
    if (active != _active) {
      _visit++;
      _active = active;
      if (active && _retryAfter?.isAfter(DateTime.now()) != true) {
        _recordings.removeWhere((_, tracks) => tracks == null);
      }
    }
    if (!session.eligible) {
      _finishPull();
      return const SizedBox.shrink();
    }
    _prepare(session);
    final recommendations = RecommendationService.forProfile(
        session.database, session.app.profileId);
    return ListenableBuilder(
        listenable: Listenable.merge(
            [communityFilters.changes, recommendations.changes]),
        builder: (context, _) => _tiles(context, session, recommendations));
  }

  Widget _tiles(BuildContext context, _DiscoverySession session,
      RecommendationService recommendations) {
    final locals = AppLocalizations.of(context)!;
    final labels = [
      locals.musicGenrePop,
      locals.musicGenreJazz,
      locals.musicGenreClassical,
      locals.musicGenreElectronic,
    ];
    final ready = [
      for (final (index, genre) in musicExploreGenres.indexed)
        if (_recordings[genre] case final recordings?)
          if (recommendations.eligibleMusic(recordings) case final tracks
              when tracks.isNotEmpty)
            (index: index, tracks: tracks),
    ];
    final loading = ready.isEmpty &&
        _active &&
        musicExploreGenres.any((genre) => !_recordings.containsKey(genre));
    if (ready.isEmpty && !loading) return Text(locals.musicNoResults);
    final token = recommendations.generation(RecommendationDomain.music);
    bool current() =>
        _same(session) &&
        token == recommendations.generation(RecommendationDomain.music);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final tiles = LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 760 ? 4 : 2;
      const gap = 12.0;
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          if (loading)
            for (final _ in musicExploreGenres)
              SizedBox(
                width: width,
                height: 48,
                child: const _DiscoveryPlaceholderBlock(),
              ),
          for (final (:index, :tracks) in ready)
            Builder(
                builder: (tileContext) => SizedBox(
                      width: width,
                      child: Material(
                        color: colors.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(6),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: ValueKey('music-explore-$index'),
                          onFocusChange: (focused) {
                            if (focused) {
                              Scrollable.ensureVisible(tileContext,
                                  alignment: 0.5);
                            }
                          },
                          onTap: () {
                            if (!current() ||
                                !_visible ||
                                recommendations.eligibleMusic(tracks).isEmpty) {
                              return;
                            }
                            Navigator.of(context).push<void>(MaterialPageRoute(
                                builder: (_) => MusicRecommendationCollection(
                                    title: labels[index],
                                    collectionId: 'explore:$index',
                                    tracks: tracks,
                                    isCurrent: current,
                                    eligible: recommendations.eligibleMusic,
                                    changes: Listenable.merge([
                                      communityFilters.changes,
                                      recommendations.changes,
                                    ]))));
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: Text(labels[index],
                                    style: theme.textTheme.titleSmall),
                              ),
                            ),
                          ),
                        ),
                      ),
                    )),
        ],
      );
    });
    return loading
        ? _DiscoveryPlaceholder(
            key: const ValueKey('music-explore-loading'), child: tiles)
        : tiles;
  }
}

Future<void> _openSong(BuildContext context, Video song, String queueTitle,
    {required MusicCardOrigin cardOrigin}) async {
  await MusicScreen.openSongFromRow(context,
      queue: [song],
      queueTitle: queueTitle,
      cardOrigin: cardOrigin,
      occurrence: musicCardOccurrence(
          cardOrigin, song.musicMetadata?.title ?? song.title ?? song.videoId),
      startIndex: 0);
}

class _DiscoveryScroll extends StatelessWidget {
  final String storageKey;
  final ScrollController controller;
  final List<Widget> children;

  const _DiscoveryScroll(
      {required this.storageKey,
      required this.controller,
      required this.children});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1440),
        child: SingleChildScrollView(
          key: PageStorageKey(storageKey),
          controller: controller,
          primary: false,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
              MediaQuery.sizeOf(context).width < 600 ? 12 : 24,
              8,
              MediaQuery.sizeOf(context).width < 600 ? 12 : 24,
              32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  final String title;
  final Widget? action;
  const _SectionHeading({required this.title, this.action});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 12),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(title,
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700)),
              ),
            ),
            if (action != null) action!,
          ],
        ),
      );
}

bool _sessionChanged(AppState before, AppState after) =>
    before.profileId != after.profileId ||
    before.sessionRevision != after.sessionRevision ||
    before.server != after.server ||
    before.globalLoading != after.globalLoading ||
    before.sessionRecoveryRequired != after.sessionRecoveryRequired;

bool _sameSession(AppState initial, AppState current) =>
    !current.globalLoading &&
    !current.sessionRecoveryRequired &&
    initial.profileId == db.profileId &&
    initial.profileId == current.profileId &&
    initial.sessionRevision == current.sessionRevision &&
    initial.server == current.server;

class _FreshSelection extends StatefulWidget {
  final _DiscoverFilter? filter;
  final _DiscoverySession session;
  final List<String> artists;

  const _FreshSelection(
      {super.key,
      required this.session,
      required this.artists,
      required this.filter});

  @override
  State<_FreshSelection> createState() => _FreshSelectionState();
}

class _FreshSelectionState extends State<_FreshSelection>
    with WidgetsBindingObserver {
  static const _shelfSize = 6;
  final _releases = <String, List<MusicCollection>>{};
  final _recentTracks = <String>{};
  List<MusicTrack> _chartTracks = const [];
  bool _scheduled = false;
  bool _loading = false;
  Future<void>? _request;
  bool _prepared = false;
  bool _chartPrepared = false;
  Object? _failure;
  int _generation = 0;
  Timer? _cooldown;
  late bool _foreground;

  bool get _visible =>
      mounted &&
      _foreground &&
      TickerMode.of(context) &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(_FreshSelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.session.matches(oldWidget.session)) {
      _cancel();
      _releases.clear();
      _recentTracks.clear();
      _chartTracks = const [];
      _chartPrepared = false;
      _failure = null;
      if (!widget.session.sameConnection(oldWidget.session)) {
        _cooldown?.cancel();
        _cooldown = null;
      }
    } else if (widget.filter != oldWidget.filter ||
        !listEquals(widget.artists, oldWidget.artists)) {
      _cancel();
      _releases.removeWhere((id, _) => !widget.artists.contains(id));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    setState(() {
      _foreground = foreground;
      if (!foreground && _loading) _cancel();
    });
  }

  @override
  void dispose() {
    _cooldown?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _cancel() {
    _generation++;
    _scheduled = false;
    _loading = false;
    _prepared = false;
  }

  bool _current(_DiscoverySession session) =>
      _visible &&
      session.eligible &&
      session.matches(_DiscoverySession(context.read<AppCubit>().state));

  void _chooseChartTracks(List<MusicTrack> tracks) {
    final unique = <String, MusicTrack>{};
    for (final track in tracks) {
      unique.putIfAbsent(track.videoId, () => track);
    }
    _chartTracks = [
      ...unique.keys.where((id) => !_recentTracks.contains(id)),
      ..._recentTracks.where(unique.containsKey),
    ].map((id) => unique[id]!).toList();
  }

  void _rememberChartTracks(List<MusicTrack> tracks) {
    for (final track in tracks) {
      _recentTracks
        ..remove(track.videoId)
        ..add(track.videoId);
    }
    while (_recentTracks.length > _shelfSize * 3) {
      _recentTracks.remove(_recentTracks.first);
    }
  }

  MusicChart get _chart =>
      musicCharts
          .where((chart) => chart.countryCode == widget.session.country)
          .firstOrNull ??
      musicCharts.first;

  Future<void> refreshShelves() => _load(_chart, refresh: true);

  Future<void> _load(MusicChart chart, {bool refresh = false}) {
    if (!_current(widget.session)) return Future.value();
    if (_loading) return _request!;
    if (_cooldown != null) return Future.value();
    return _request = _loadSelection(chart, refresh: refresh);
  }

  Future<void> _loadSelection(MusicChart chart, {required bool refresh}) async {
    final session = widget.session;
    final generation = _generation;
    final artists = widget.filter == _DiscoverFilter.forYou
        ? widget.artists
        : const <String>[];
    bool current() => generation == _generation && _current(session);
    setState(() {
      _loading = true;
      _failure = null;
    });

    Future<bool> tryLoad(Future<void> Function() load) async {
      try {
        await load();
      } on MusicCatalogUnsupported {
        return current();
      } catch (error) {
        if (!current()) return false;
        if (_failure == null || isMusicBrowseConnectionFailure(error)) {
          _failure = error;
        }
        if (error is InvidiousServiceError && musicDiscoveryMustStop(error)) {
          final delay = error.localRetryAfterFor(session.musicServer?.url);
          if (delay != null && delay > Duration.zero) {
            _cooldown?.cancel();
            _cooldown = Timer(delay, () {
              if (mounted) setState(() => _cooldown = null);
            });
          }
          return false;
        }
      }
      return current();
    }

    try {
      if (widget.filter == _DiscoverFilter.charts &&
          (refresh || !_chartPrepared)) {
        final proceed = await tryLoad(() async {
          final tracks = await musicCatalogService
              .getChartSongs(chart.playlistId, isCurrent: current);
          if (current()) {
            setState(() {
              _chooseChartTracks(tracks);
              _chartPrepared = true;
            });
          }
        });
        if (!proceed) return;
      }
      for (final id in artists) {
        if (!refresh && _releases.containsKey(id)) continue;
        final proceed = await tryLoad(() async {
          final page = await musicCatalogService.getArtistReleases(id,
              isCurrent: current);
          if (current()) {
            setState(
                () => _releases[id] = page.releases.take(_shelfSize).toList());
          }
        });
        if (!proceed) return;
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          // A hidden Home can retry incomplete work when it becomes visible.
          _prepared = current();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final chart = _chart;
    final visible = _visible;
    if (widget.filter == null || widget.filter == _DiscoverFilter.genres) {
      return const SizedBox.shrink();
    }
    if (!visible && _loading) _cancel();
    if (visible &&
        !_prepared &&
        !_scheduled &&
        !_loading &&
        _cooldown == null) {
      _scheduled = true;
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation) return;
        _scheduled = false;
        _load(chart);
      });
    }
    final releaseIds = <String>{};
    final releases = [
      for (var index = 0; index < _shelfSize; index++)
        for (final id in widget.artists)
          if (_releases[id]?.elementAtOrNull(index) case final release?
              when releaseIds.add(release.id))
            release,
    ].take(widget.filter == _DiscoverFilter.forYou ? _shelfSize : 0).toList();
    final recommendations = RecommendationService.forProfile(
        session.database, session.app.profileId);
    // Refill the shelf from its fetched rows when filtering changes.
    final tracks = widget.filter == _DiscoverFilter.charts
        ? recommendations.eligibleMusic(_chartTracks).take(_shelfSize).toList()
        : const <MusicTrack>[];
    if (visible) _rememberChartTracks(tracks);
    final locals = AppLocalizations.of(context)!;
    final refreshSelection =
        _loading || _cooldown != null ? null : refreshShelves;
    final initialLoad = visible && !_prepared && (_scheduled || _loading);
    final loadingReleases = widget.filter == _DiscoverFilter.forYou &&
        initialLoad &&
        widget.artists.any((id) => !_releases.containsKey(id));
    final loadingChart = widget.filter == _DiscoverFilter.charts &&
        initialLoad &&
        !_chartPrepared;
    if (releases.isEmpty &&
        tracks.isEmpty &&
        !loadingReleases &&
        !loadingChart) {
      if (_failure == null) {
        return widget.filter == _DiscoverFilter.charts
            ? Text(locals.musicNoResults)
            : const SizedBox.shrink();
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(locals.musicLoadError),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                key: const ValueKey('music-home-fresh-retry'),
                onPressed: refreshSelection,
                child: Text(locals.retry),
              ),
              if (isMusicBrowseConnectionFailure(_failure))
                const BrowseOfflineMusicButton(
                    key: ValueKey('music-home-fresh-browse-offline')),
            ],
          ),
        ],
      );
    }

    bool current() => _current(session);
    final chartTitle = chart.countryCode == null
        ? locals.musicWorldwideChart
        : locals.musicRegionalChart;
    final refresh = IconButton(
      key: const ValueKey('music-home-fresh-refresh'),
      tooltip: locals.refresh,
      onPressed: refreshSelection,
      icon: const Icon(Icons.refresh_rounded),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (releases.isNotEmpty) ...[
          _SectionHeading(
              title: locals.musicSavedArtistReleases,
              action: tracks.isEmpty ? refresh : null),
          MusicCatalogShelf(
            key: const ValueKey('music-home-releases'),
            itemCount: releases.length,
            itemBuilder: (context, index) {
              final release = releases[index];
              return MusicCatalogCard(
                title: release.title,
                subtitle: release.artists.join(', '),
                thumbnails: release.thumbnails,
                onOpen: () {
                  if (current() &&
                      _releases.values
                          .any((items) => items.contains(release))) {
                    context.router.push(MusicRoute(
                        playlistId: release.id, publicPlaylist: true));
                  }
                },
              );
            },
          ),
        ] else if (loadingReleases)
          _DiscoveryShelfPlaceholder(
            key: const ValueKey('music-home-releases-loading'),
            title: locals.musicSavedArtistReleases,
          ),
        if (tracks.isNotEmpty) ...[
          _SectionHeading(title: chartTitle, action: refresh),
          MusicDiscoverySongSelection(
            source: (
              session.database,
              session.app.profileId,
              session.app.sessionRevision,
              session.proxy,
              chart.playlistId
            ),
            songs: [for (final track in tracks) track.toVideo()],
            isCurrent: () =>
                mounted &&
                _chart.playlistId == chart.playlistId &&
                session.eligible &&
                session
                    .matches(_DiscoverySession(context.read<AppCubit>().state)),
            builder: (context, selection) => MusicCatalogShelf(
              key: const ValueKey('music-home-chart'),
              itemCount: tracks.length,
              itemBuilder: (context, index) {
                final track = tracks[index];
                final MusicCardOrigin cardOrigin = (
                  surface: MusicCardSurface.chart,
                  collectionId: chart.playlistId,
                  entryId: track.videoId,
                );
                Future<void> open() async {
                  if (!current() ||
                      recommendations.eligibleMusic([track]).isEmpty) {
                    return;
                  }
                  await _openSong(context, track.toVideo(), chartTitle,
                      cardOrigin: cardOrigin);
                }

                final selected = selection.selected(index);
                final select = selection.toggle(index);
                return MusicCatalogCard(
                  title: track.title,
                  subtitle: track.artists.join(', '),
                  song: track,
                  showPlayIndicator: true,
                  cardOrigin: cardOrigin,
                  selected: selected,
                  onSelect: select,
                  badge: selected == null
                      ? MusicLibraryActions(
                          videos: [track.toVideo()],
                          onPlay: open,
                          onSelectSong: select,
                        )
                      : MusicSongSelectButton(
                          selected: selected, onPressed: select),
                  onOpen: open,
                );
              },
            ),
          ),
        ] else if (loadingChart)
          _DiscoveryShelfPlaceholder(
            key: const ValueKey('music-home-chart-loading'),
            title: chartTitle,
          ),
        if (_failure != null && !_loading)
          Text(locals.musicDiscoverRefreshFailed),
      ],
    );
  }
}
