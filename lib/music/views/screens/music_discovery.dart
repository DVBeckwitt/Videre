import 'dart:async';
import 'dart:math' as math;

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/content_filter/community_filter_widgets.dart';
import 'package:clipious/downloads/states/download_manager.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_chart_preferences.dart';
import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_genre_preferences.dart';
import 'package:clipious/music/models/music_layout.dart';
import 'package:clipious/music/models/music_library_entry.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/music/services/music_chart_providers.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_discovery_checks.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_recording_matcher.dart'
    show musicRecordingIdentity, musicRecordingLabel;
import 'package:clipious/music/services/music_starter_artists.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/views/components/music_catalog_cards.dart';
import 'package:clipious/music/views/components/music_browse_preload.dart';
import 'package:clipious/music/views/components/music_card_playback.dart';
import 'package:clipious/music/views/components/music_chart_picker.dart';
import 'package:clipious/music/views/components/music_discovery_grid.dart';
import 'package:clipious/music/views/components/music_discovery_snooze.dart';
import 'package:clipious/music/views/components/music_dismissal_notice.dart';
import 'package:clipious/music/views/components/music_discovery_offline.dart';
import 'package:clipious/music/views/components/music_discovery_song_selection.dart';
import 'package:clipious/music/views/components/music_home_warm_host.dart';
import 'package:clipious/music/views/components/music_library_actions.dart';
import 'package:clipious/music/views/components/music_song_selection_bar.dart';
import 'package:clipious/music/views/components/music_offline_recovery.dart';
import 'package:clipious/music/views/components/music_playback_backup_button.dart';
import 'package:clipious/music/views/components/music_list_scroll_physics.dart';
import 'package:clipious/music/views/components/music_ranked_chart.dart';
import 'package:clipious/music/views/components/music_genre_collection.dart';
import 'package:clipious/music/views/components/music_recommendation_impression.dart';
import 'package:clipious/music/views/components/music_recommendation_shelves.dart';
import 'package:clipious/music/views/components/music_starter_artists.dart';
import 'package:clipious/music/views/components/music_tab_header.dart';
import 'package:clipious/music/views/components/music_top_chart.dart';
import 'package:clipious/music/views/components/music_track_results.dart';
import 'package:clipious/music/views/screens/music_automatic_collections.dart';
import 'package:clipious/music/views/screens/music.dart';
import 'package:clipious/music/views/screens/music_library.dart';
import 'package:clipious/music/views/screens/music_genre_editor.dart';
import 'package:clipious/music/views/components/music_home_playlists.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/states/player.dart' show PlayerCubit;
import 'package:clipious/podcasts/views/routed_podcast_episodes.dart';
import 'package:clipious/recommendations/recommendation_refresh.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/views/recommendation_interests_editor.dart';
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
import 'package:clipious/videos/models/db/progress.dart'
    show musicHistoryPrivacyRevision;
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
  final MusicChartProviders? chartProviders;

  final MusicSectionTabs? sectionTabs;
  final MusicHomeFilter? phoneFilter;
  final ValueChanged<MusicHomeFilter>? onBrowse;

  const MusicHomePage({
    super.key,
    required this.onSearch,
    required this.onLibrary,
    this.sectionTabs,
    this.phoneFilter,
    this.onBrowse,
    this.showSearchShortcut = true,
    this.headerActions,
    this.showHeaderBack = false,
    this.chartProviders,
  });

  @override
  State<MusicHomePage> createState() => MusicHomePageState();
}

/// Local bookmarks and a bounded, category-checked Invidious selection. The
/// upstream trending endpoint no longer provides a Music category.
enum MusicHomeFilter { forYou, genres, charts }

class MusicHomePageState extends State<MusicHomePage> {
  final _scroll = ScrollController();
  final _chartScroll = ScrollController(keepScrollOffset: false);
  final _songs = GlobalKey<_DiscoverySongsState>();
  final _discovery = GlobalKey();
  final _genres = GlobalKey<_MusicExploreState>();
  final _filterFocus = {
    if (isTv)
      for (final filter in MusicHomeFilter.values) filter: FocusNode(),
  };
  final _podcasts = GlobalKey();
  MusicHomeFilter _localFilter = MusicHomeFilter.forYou;
  MusicHomeFilter get _filter => widget.phoneFilter ?? _localFilter;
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

  void revisitCharts() {
    final chart = _songs.currentState?._freshSelection.currentState;
    if (chart?._reopenSpotifyChart() != true) return;
    if (_chartScroll.hasClients) _chartScroll.jumpTo(0);
  }

  void _showDiscovery([MusicHomeFilter? filter]) {
    if (filter != null && widget.onBrowse != null) {
      widget.onBrowse!(filter);
      return;
    }
    final shortcut = isTv ? FocusManager.instance.primaryFocus : null;
    void reveal() {
      if (!mounted || filter != null && filter != _filter) return;
      final songs = _songs.currentState;
      if (shortcut != null &&
          (!shortcut.hasPrimaryFocus || songs?._homeVisible != true)) {
        return;
      }
      final chart = filter == MusicHomeFilter.charts
          ? songs?._freshSelection.currentState
          : null;
      final target = chart?._header.currentContext ?? _discovery.currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(target);
      if (shortcut != null) {
        (chart?._selectedSourceFocus ?? _filterFocus[_filter])?.requestFocus();
      }
    }

    if (filter != null && filter != _filter) {
      setState(() => _localFilter = filter);
      WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
    } else {
      reveal();
    }
  }

  @override
  void dispose() {
    InstanceActivityPreferences.revision.removeListener(_instanceChanged);
    for (final node in _filterFocus.values) {
      node.dispose();
    }
    _scroll.dispose();
    _chartScroll.dispose();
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
    final phone = widget.phoneFilter != null;
    final forYou = _filter == MusicHomeFilter.forYou;
    final ordered =
        phone ? layout.phoneHomeSections : layout.orderedHomeSections;
    final firstSection =
        ordered.where(layout.homeSections.contains).firstOrNull;
    final visible = phone
        ? ordered.where((section) => switch (section.kind) {
              MusicHomeSectionKind.listenNow => false,
              MusicHomeSectionKind.discover ||
              MusicHomeSectionKind.genres ||
              MusicHomeSectionKind.charts ||
              MusicHomeSectionKind.releases =>
                true,
              _ => forYou,
            })
        : ordered;
    final headerActions = widget.headerActions;
    bool showSectionHeading(MusicHomeSection section) =>
        headerActions == null || section != firstSection;
    final hasListenNow =
        layout.homeSections.contains(const MusicHomeSection.listenNow());
    final hasDiscover =
        layout.homeSections.contains(const MusicHomeSection.discover());
    Widget content(BuildContext context, Widget familiar, Widget picks,
            Set<String> displayedIds, List<MusicTrack> familiarTracks) =>
        _DiscoverySongs(
          key: _songs,
          phone: phone,
          displayedIds: displayedIds,
          familiarTracks: familiarTracks,
          listenNowVisible: hasListenNow,
          chartProviders: widget.chartProviders,
          filter: hasDiscover ? _filter : null,
          refreshGenres: () =>
              _genres.currentState?.refresh() ?? Future.value(),
          builder: (fresh, songs, preloadGenres) => _DiscoveryScroll(
            storageKey:
                phone && !forYou ? 'music-home-${_filter.name}' : 'music-home',
            controller: phone && _filter == MusicHomeFilter.charts
                ? _chartScroll
                : _scroll,
            chartSliver: _filter == MusicHomeFilter.charts ? fresh : null,
            children: [
              for (final section in visible)
                if (phone && section == const MusicHomeSection.discover()) ...[
                  if (source == null && !forYou && !session.globalLoading)
                    const Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: BrowseOfflineMusicButton()),
                  if (forYou) const _SnoozedSongs(),
                ] else if (section.kind == MusicHomeSectionKind.podcasts)
                  _MusicHomePodcasts(key: _podcasts)
                else if (section.kind == MusicHomeSectionKind.pins) ...[
                  if (hasListenNow)
                    MusicHomePinnedPlaylists(key: ValueKey(section)),
                ] else if (section.kind == MusicHomeSectionKind.shortcuts) ...[
                  if (hasListenNow)
                    _MusicHomeShortcuts(
                      key: ValueKey(section),
                      onSearch:
                          widget.showSearchShortcut ? widget.onSearch : null,
                      onLibrary: widget.onLibrary,
                      onDiscover: hasDiscover ? _showDiscovery : null,
                      onCharts: hasDiscover
                          ? () => _showDiscovery(MusicHomeFilter.charts)
                          : null,
                    ),
                ] else if (section.kind == MusicHomeSectionKind.familiar) ...[
                  if (hasListenNow)
                    KeyedSubtree(key: ValueKey(section), child: familiar),
                ] else if (section.kind == MusicHomeSectionKind.quickPicks) ...[
                  if (hasDiscover && _filter == MusicHomeFilter.forYou)
                    KeyedSubtree(key: ValueKey(section), child: picks),
                ] else if (section.kind == MusicHomeSectionKind.forYou) ...[
                  if (hasDiscover && _filter == MusicHomeFilter.forYou)
                    KeyedSubtree(
                        key: phone ? _discovery : ValueKey(section),
                        child: songs),
                ] else if (section.kind == MusicHomeSectionKind.genres) ...[
                  if (hasDiscover)
                    _MusicExplore(
                      key: _genres,
                      selected: _filter == MusicHomeFilter.genres,
                      preload: preloadGenres,
                    ),
                ] else if (section.kind == MusicHomeSectionKind.releases) ...[
                  if (fresh != null && _filter != MusicHomeFilter.charts)
                    KeyedSubtree(key: ValueKey(section), child: fresh),
                ] else if (section.kind == MusicHomeSectionKind.charts) ...[
                  if (fresh != null && _filter == MusicHomeFilter.charts) fresh,
                ] else if (section.playlistRef case final reference?)
                  MusicHomePlaylistSection(
                      key: ValueKey(section), reference: reference)
                else if (section == const MusicHomeSection.listenNow())
                  KeyedSubtree(
                    key: ValueKey(section),
                    child: showSectionHeading(section)
                        ? _SectionHeading(title: locals.musicHomeListenNow)
                        : const SizedBox.shrink(),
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
                              (MusicHomeFilter.forYou, locals.musicHomeForYou),
                              (MusicHomeFilter.genres, locals.musicHomeGenres),
                              (MusicHomeFilter.charts, locals.musicHomeCharts),
                            ])
                              ChoiceChip(
                                key: ValueKey(
                                    'music-home-filter-${filter.name}'),
                                focusNode: _filterFocus[filter],
                                label: Text(label),
                                selected: _filter == filter,
                                onSelected: (_) {
                                  if (filter == MusicHomeFilter.charts &&
                                      !isTv &&
                                      layout.homeContentOrder.isNotEmpty) {
                                    _showDiscovery(filter);
                                  } else {
                                    setState(() => _localFilter = filter);
                                  }
                                },
                              ),
                            if (_filter == MusicHomeFilter.forYou)
                              ActionChip(
                                key:
                                    const ValueKey('music-home-edit-interests'),
                                avatar: const Icon(Icons.tune, size: 18),
                                label: Text(locals.recommendationInterests),
                                onPressed: () =>
                                    showRecommendationInterestsEditor(context,
                                        service:
                                            RecommendationService.forProfile(
                                                db, session.profileId),
                                        domain: RecommendationDomain.music),
                              ),
                          ],
                        ),
                        if (source == null &&
                            _filter != MusicHomeFilter.forYou &&
                            !session.globalLoading)
                          const Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: BrowseOfflineMusicButton(),
                          ),
                        if (_filter == MusicHomeFilter.forYou) ...[
                          const MusicStarterArtistsSection(),
                          const _SnoozedSongs(),
                        ],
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
                phone: phone,
                listenNowVisible: hasListenNow && (!phone || forYou),
                discoverVisible: hasDiscover && forYou,
                builder: content,
              )
            : content(context, const SizedBox.shrink(), const SizedBox.shrink(),
                const {}, const []),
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
        title: phone ? locals.music : title,
        actions: headerActions,
        sectionTabs: widget.sectionTabs,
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

Future<void> _openCharts(BuildContext context, {MusicChart? chart}) async {
  final app = context.read<AppCubit>();
  final session = _DiscoverySession(app.state);
  final route = ModalRoute.of(context);
  if (!session.eligible) return;

  final playlistId = chart?.playlistId ??
      await showMusicChartPicker(context, browsingCountry: session.country);
  if (playlistId == null || !context.mounted || route?.isCurrent == false) {
    return;
  }
  final current = _DiscoverySession(app.state);
  if (current.eligible && session.matches(current)) {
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
    super.key,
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
        filters = MusicDiscoverCache.filterFingerprint(db);

  late final MusicDiscoverCache? cache = musicServer == null
      ? null
      : MusicDiscoverCache.forProfile(database, app.profileId,
          source: musicServer!,
          country: country,
          filters: filters,
          proxy: proxy);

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

  MusicRecommendationPlayability get playability =>
      MusicRecommendationPlayability.forProfile(database, app.profileId);

  List<MusicTrack> previewTracks(Iterable<MusicTrack> songs,
      {List<MusicTrack> familiar = const []}) {
    final server = musicServer;
    if (server == null) return const [];
    return playability.discoveryCandidates(songs,
        previewOn: server,
        toVideo: (song) => song.toVideo(),
        familiar: familiar);
  }

  late final _genreVisibility =
      MusicVisibility.forProfile(database, app.profileId);
  late final genreRecommendations =
      RecommendationService.forProfile(database, app.profileId);
  late final genreChanges = Listenable.merge([
    communityFilters.changes,
    genreRecommendations.changes,
    musicHistoryPrivacyRevision,
    playability.changes,
    _genreVisibility,
  ]);

  /// Only the selected Music instance supplies recordings here. External
  /// chart metadata is never used as a proxy for a verified recording.
  void openGenre(
      BuildContext context, String genre, bool Function() isCurrent) {
    if (!musicExploreGenres.contains(genre) || !isCurrent()) return;
    final collection = genreCollection(context, genre, isCurrent);
    Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => collection));
  }

  MusicGenreCollection genreCollection(
    BuildContext context,
    String genre,
    bool Function() isCurrent, {
    Key? key,
    int limit = musicGenreCollectionLimit,
    bool readChart = true,
    bool Function(MusicTrack)? include,
    Widget Function(BuildContext, List<MusicTrack>, Widget? status)? builder,
  }) {
    final index = musicExploreGenres.indexOf(genre);
    final token = genreRecommendations.generation(RecommendationDomain.music);
    final title = musicExploreGenreLabel(genre, AppLocalizations.of(context)!);
    final previews = context
        .findAncestorStateOfType<MusicHomePageState>()
        ?._genres
        .currentState;
    final preview = previews?._session?.matches(this) == true ? previews : null;
    final retryAt = preview?._retryAt;
    final tracks = preview?._recordings[genre] ?? const <MusicTrack>[];
    final chartId = readChart
        ? musicCatalogService.genreChartsForMarket(country)[genre]
        : null;
    final access = chartId == null ? null : cache?.chartAccess(chartId);
    final revision = access?.value;
    final recentKey = (genre, token, chartId, revision);
    final recent = preview?._recentGenres[genre];
    final canRemember = preview != null && builder == null;
    List<MusicTrack> visible(Iterable<MusicTrack> songs) =>
        MusicGenreCollection.visibleSongs(
            genreRecommendations,
            songs.where((track) =>
                !_genreVisibility.isSnoozed(track.videoId) &&
                (include == null || include(track))));
    return MusicGenreCollection(
        key: key,
        limit: limit,
        builder: builder,
        recent: !canRemember
            ? const []
            : recent?.key == recentKey
                ? recent!.songs
                : (chartId == null ? null : cache?.readChart(chartId)) ??
                    const [],
        onLoaded: !canRemember
            ? null
            : (songs) {
                if (isCurrent() &&
                    preview.mounted &&
                    preview._session?.matches(this) == true) {
                  preview._rememberGenre(genre, recentKey, songs);
                }
              },
        title: title,
        genre: genre,
        playability: playability,
        retryAt: retryAt,
        serverUrl: musicServer?.url,
        collectionId: 'explore:$index',
        tracks: tracks,
        chart: chartId == null
            ? null
            : (
                id: chartId,
                invalidate: () async {
                  await cache?.invalidateChart(chartId,
                      isCurrent: () =>
                          isCurrent() && access?.value == revision);
                },
              ),
        visiblePlaylistTracks: (songs) => visible(previewTracks(songs).where(
            (track) =>
                cache?.availability.recentlyMissing(track.videoId) != true)),
        isCurrent: () =>
            isCurrent() &&
            access?.value == revision &&
            token ==
                genreRecommendations.generation(RecommendationDomain.music),
        eligible: (tracks) => playability.knownPlayable(visible(tracks),
            toVideo: (track) => track.toVideo(),
            preferEquivalentVersions: true),
        changes: Listenable.merge([genreChanges, access]));
  }
}

typedef _DiscoveryBatch = ({
  List<MusicTrack> songs,
  bool hasCooldown,
  Map<String, String> reasons
});

// Freeze the order only through the page the listener has seen. Later pages
// remain free to benefit from ranking. Rebuild each row from the current
// eligible tracks so a hidden, expired or superseded song cannot reappear.
class _DiscoveryDisplay {
  final _presented = <String>{};
  final _unavailable = <String>{};
  void reject(String id) {
    if (_presented.contains(id)) _unavailable.add(id);
  }

  int page = 0;
  int get visibleSlots => (page + 1) * musicDiscoveryPageSize;

  List<T> ordered<T>(Iterable<T> rows, String Function(T) id) {
    final remaining = {for (final row in rows) id(row): row};
    // Fill a failed opening's slot with an unseen recording when possible.
    final spares =
        remaining.keys.where((key) => !_presented.contains(key)).iterator;
    final slots = [
      for (final key in _presented)
        if (_unavailable.contains(key) &&
            !remaining.containsKey(key) &&
            spares.moveNext())
          spares.current
        else
          key,
    ];
    return [
      for (final key in slots)
        if (remaining.remove(key) case final row?) row,
      ...remaining.values,
    ];
  }

  void replaceSlots(List<MusicTrack> songs) {
    final count = math.max(_presented.length, visibleSlots);
    _presented
      ..clear()
      ..addAll(songs.take(count).map((song) => song.videoId));
    _unavailable.clear();
  }

  void record(List<MusicTrackResult> songs) {
    if (_unavailable.isNotEmpty) {
      final previous = _presented.length;
      _presented
        ..clear()
        ..addAll(songs.take(previous).map((row) => row.$1.videoId));
      _unavailable.clear();
    }
    _presented.addAll(songs.take(visibleSlots).map((row) => row.$1.videoId));
  }
}

class _DiscoveryHistory {
  final ids = <String>{};
  final _recordings = <(String, String)>{};
  int? nextRefreshPage;

  (String, String)? _identity(MusicTrack track) {
    final (title, artist) =
        musicRecordingIdentity(track.title, track.artists.join(', '));
    final key = (musicRecordingLabel(title), musicRecordingLabel(artist));
    return key.$1.isEmpty || key.$2.isEmpty ? null : key;
  }

  void remember(Iterable<MusicTrack> songs) {
    for (final song in songs) {
      ids.add(song.videoId);
      if (_identity(song) case final key?) _recordings.add(key);
    }
  }

  List<MusicTrack> unseen(List<MusicTrack> songs) => ids.isEmpty
      ? songs
      : [
          for (final song in songs)
            if (!ids.contains(song.videoId) &&
                !_recordings.contains(_identity(song)))
              song,
        ];
}

class _InterestPageCursor {
  int requested = 1;
  int next = 1;
  final admittedIdsByPage = <int, Set<String>>{};
}

// Catalog pages and grid pages have different sizes. Retain the unused
// recordings from each response and prepare one screen ahead of the swipe.
class _DiscoveryPages {
  _DiscoveryPages({this.interest, this.next = 2});

  final String? interest;
  int next;
  int target = 2 * musicDiscoveryPageSize;
  int restoredCount = 0;
  static const emptyPageLimit = 2;
  int emptyPages = 0;
  final seen = <String>{};
  Object? failure;

  bool get canLoad =>
      next > 1 &&
      next <= MusicDiscoverCache.maximumSearchPages &&
      emptyPages < emptyPageLimit &&
      failure == null;

  static int targetFor(int page) =>
      math.min(page + 2, musicDiscoveryPageCount) * musicDiscoveryPageSize;

  void visit(int page) => target = math.max(target, targetFor(page));
}

class _DiscoverySongs extends StatefulWidget {
  final bool phone;
  final MusicHomeFilter? filter;
  final Set<String> displayedIds;
  final List<MusicTrack> familiarTracks;
  final bool listenNowVisible;
  final MusicChartProviders? chartProviders;
  final Future<void> Function() refreshGenres;
  final Widget Function(Widget? fresh, Widget songs, bool preloadGenres)
      builder;
  const _DiscoverySongs({
    super.key,
    required this.phone,
    required this.filter,
    required this.displayedIds,
    required this.familiarTracks,
    required this.listenNowVisible,
    this.chartProviders,
    required this.refreshGenres,
    required this.builder,
  });

  @override
  State<_DiscoverySongs> createState() => _DiscoverySongsState();
}

class _DiscoverySongsState extends State<_DiscoverySongs>
    with WidgetsBindingObserver {
  static const _songShelfLimit =
      musicDiscoveryPageSize * musicDiscoveryPageCount;
  final _freshSelection = GlobalKey<_FreshSelectionState>();
  _DiscoverySession? _session;
  MusicHomeSeed? _seed;
  MusicRecommendationPlayability? _observedPlayability;
  final _batches = <String?, _DiscoveryBatch>{};
  final _pages = <String?, _DiscoveryPages>{};
  final _history = <String?, _DiscoveryHistory>{};
  final _unchanged = <String?>{};
  final _displays = <String?, _DiscoveryDisplay>{};
  Object? _loadingMore;
  final _updatedAt = <String?, DateTime>{};
  final _failures = <String?, Object>{};
  final _requestedExclusions = <String?, Set<String>>{};
  final _refreshForLayout = <String?>{};
  final _checkedCache = <String?>{};
  final _refreshExisting = <String?>{};
  MusicDiscoveryChecks? _checks;
  String? _checkingArtist;
  final _portableIds = <String>{};
  String? _artist;
  int _artistSelectionRevision = 0;
  UndoMusicDismissal? _visibleUndo;
  String? _loadingArtist;
  bool _replacingSelection = false;
  int _generation = 0;
  bool _loading = false;
  Future<void>? _request;
  Future<void>? _homeRefresh;
  GlobalKey? _homeRetry;
  InvidiousServiceError? _pauseFailure;
  bool _resumedBackoff = false;
  VoidCallback? _resumeWhenReady;
  bool get _paused => _pauseFailure != null;
  bool get _incomplete => _pauseFailure is MusicDiscoveryIncomplete;
  Timer? _cooldown;
  bool _visible = false;
  VoidCallback? _releaseDiscoveryPlayer;
  bool _allowGenrePreload = false;
  late bool _foreground;
  bool _showCommunityHidden = false;
  (int, int)? _interestScope;
  MusicDiscoveryVariety? _variety;
  final _rerankForVariety = <String?>{};
  List<String> _interestQueries = const [];
  int _nextInterest = 0;
  final _interestPages = <String, _InterestPageCursor>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _seed = MusicHomeWarmHost.maybeOf(context);
  }

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    NetworkProxy.instance.addBeforeApply(_beforeProxyChange);
    MusicStartupPriority.active.addListener(_startupChanged);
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
    _cancelHomeRefresh();
    MusicStartupPriority.active.removeListener(_startupChanged);
    _releaseDiscoveryPlayer?.call();
    _stopChecks();
    _cooldown?.cancel();
    _observedPlayability?.changes.removeListener(_playabilityChanged);
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.removeBeforeApply(_beforeProxyChange);
    super.dispose();
  }

  void _stopChecks() {
    _checks?.cancel();
    _checks = null;
  }

  void _startupChanged() {
    // A selection can start during build. Release the probes immediately
    // without rebuilding the grid until the player gives the instance back.
    if (MusicStartupPriority.active.value) {
      if (_observedPlayability?.waitingForSelectedPlayback == true) {
        _stopChecks();
      }
      return;
    }
    if (mounted && _visible) setState(() {});
  }

  void _playabilityChanged() {
    // Playback, a route change or expiry may invalidate previous evidence.
    if (!mounted || !_visible) return;
    _stopChecks();
    setState(() {});
  }

  void _checkOpenings(_DiscoverySession session, String? artist,
      Iterable<MusicTrackResult> rows, _DiscoveryDisplay display) {
    final proof = session.playability;
    if (!_visible ||
        _paused ||
        (_loading && _loadingArtist == artist && _replacingSelection) ||
        proof.waitingForSelectedPlayback) {
      _stopChecks();
      return;
    }
    if (_checkingArtist != artist) _stopChecks();
    _checkingArtist = artist;
    bool current() => _artist == artist && _current(session, artist);
    _checks ??= MusicDiscoveryChecks(proof, current, (song) {
      if (!current()) return;
      setState(() {
        if (_checks?.incompleteMetadata == true) {
          _pause(MusicDiscoveryIncomplete(), artist);
          return;
        }
        if (!proof.isKnownUnplayable(song) &&
            !proof.excludedFromDiscovery(song)) {
          return;
        }
        final batch = _batches[artist];
        if (batch == null) return;
        _displays[artist]?.reject(song.videoId);
        final kept =
            batch.songs.where((s) => s.videoId != song.videoId).toList();
        if (kept.length == batch.songs.length) return;
        _batches[artist] = (
          songs: kept,
          hasCooldown: batch.hasCooldown,
          reasons: batch.reasons
        );
        final pages = _pages[artist];
        pages?.seen.add(song.videoId);
        final updated = _updatedAt[artist];
        if (updated != null &&
            pages != null &&
            !_loading &&
            _loadingMore == null) {
          _saveGrid(session, artist, pages, kept, updated, current);
        }
        if (kept.isEmpty &&
            !_loading &&
            _loadingMore == null &&
            pages?.canLoad == false &&
            pages?.failure == null &&
            _updatedAt.remove(artist) != null) {
          _refreshExisting.add(artist);
        }
      });
    });
    final start = display.page * musicDiscoveryPageSize;
    final nextEnd =
        math.min(_songShelfLimit, start + 2 * musicDiscoveryPageSize);
    // Going back reprioritizes the current and next grids. Keep the remaining
    // checks from earlier swipes without probing the entire cache on reopen.
    final target = math.max(nextEnd, _pages[artist]?.target ?? 0);
    final ordered = rows.take(target).toList(growable: false);
    _checks!.update([
      for (final row in ordered.skip(start).take(2 * musicDiscoveryPageSize))
        row.$1.toVideo(),
      for (final row in ordered.take(start)) row.$1.toVideo(),
      for (final row in ordered.skip(nextEnd)) row.$1.toVideo(),
    ], catalogBusy: _loading || _loadingMore != null);
  }

  void _saveGrid(
      _DiscoverySession session,
      String? artist,
      _DiscoveryPages pages,
      List<MusicTrack> tracks,
      DateTime updated,
      bool Function() current) {
    final cache = session.cache;
    if (cache == null ||
        !current() ||
        (pages.interest != null &&
            session.database.musicHistoryRecordingPaused)) {
      return;
    }
    final selection = _displayOrder(artist, tracks)
        .where((song) => !session.playability.isKnownUnplayable(song.toVideo()))
        .toList();
    unawaited(cache.writeSongs(artist, selection,
        interest: pages.interest,
        updatedAt: updated,
        rotation: cache.songRotation(artist, interest: pages.interest),
        nextPage: pages.next,
        isCurrent: current));
  }

  void _reset() {
    _cancelHomeRefresh();
    _releaseDiscoveryPlayer?.call();
    _releaseDiscoveryPlayer = null;
    _generation++;
    _artist = null;
    _batches.clear();
    _pages.clear();
    _history.clear();
    _unchanged.clear();
    _displays.clear();
    _resumeWhenReady = null;
    _resumedBackoff = false;
    _loadingMore = null;
    _updatedAt.clear();
    _failures.clear();
    _requestedExclusions.clear();
    _refreshForLayout.clear();
    _checkedCache.clear();
    _refreshExisting.clear();
    _stopChecks();
    _portableIds.clear();
    _allowGenrePreload = false;
    _loading = false;
    _showCommunityHidden = false;
    _interestScope = null;
    _variety = null;
    _rerankForVariety.clear();
    _interestQueries = const [];
    _nextInterest = 0;
    _interestPages.clear();
  }

  void _cancelLoading() {
    _cancelHomeRefresh();
    _releaseDiscoveryPlayer?.call();
    _releaseDiscoveryPlayer = null;
    _stopChecks();
    _resumeWhenReady = null;
    _loadingMore = null;
    if (!_loading) return;
    _generation++;
    _loading = false;
  }

  void _clearPause() {
    _cooldown?.cancel();
    _cooldown = null;
    _pauseFailure = null;
    _resumeWhenReady = null;
    _resumedBackoff = false;
  }

  void _pause(InvidiousServiceError error, String? artist) {
    if (identical(_pauseFailure, error)) return;
    _stopChecks();
    _pauseFailure = error;
    _resumeWhenReady = null;
    final session = _session!;
    final delay = error.localRetryAfterFor(session.musicServer?.url);
    if (delay == null || delay <= Duration.zero) return;
    if (error is MusicDiscoveryBackoff &&
        !_resumedBackoff &&
        artist == _artist) {
      // Only a local timeout gets one automatic recovery attempt. Wait for
      // the active request to commit any playable songs and its page cursor.
      _resumeWhenReady = () {
        if (_cooldown != null || _loading || _loadingMore != null) return;
        _resumeWhenReady = null;
        if (artist != _artist || !_current(session, artist)) return;
        _clearPause();
        _resumedBackoff = true;
        final pages = _pages[artist];
        if (_failures.remove(artist) != null || pages == null) {
          _refreshExisting.add(artist);
        } else {
          pages.failure = null;
          if (_gridSongs(session, artist, _batches[artist]?.songs ?? const [])
              .isEmpty) {
            _pages.remove(artist);
            _refreshExisting.add(artist);
          }
        }
      };
    }
    _cooldown?.cancel();
    _cooldown = Timer(delay, () {
      if (!mounted) return;
      setState(() {
        _cooldown = null;
        _resumeWhenReady?.call();
      });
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

  bool get _homeVisible =>
      mounted &&
      _foreground &&
      TickerMode.of(context) &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  bool get _pageVisible =>
      _homeVisible && widget.filter == MusicHomeFilter.forYou;

  bool _current(_DiscoverySession session, String? artist) =>
      _pageVisible &&
      _sameConnection(session) &&
      (artist == null ||
          _savedArtistNames(MusicLibraryService.forProfile(
                  session.database, session.app.profileId))
              .contains(artist));

  Iterable<MusicTrack> _availableHere(_DiscoverySession session,
      MusicVisibility visibility, Iterable<MusicTrack> songs) {
    final remaining =
        songs.where((song) => !widget.displayedIds.contains(song.videoId));
    return session
        .previewTracks(remaining, familiar: widget.familiarTracks)
        .where((song) =>
            session.cache?.availability.recentlyMissing(song.videoId) != true &&
            !visibility.isSnoozed(song.videoId) &&
            (song.isListed != null ||
                song.watchSource == null ||
                session.cache?.discoveryChartDenied != true));
  }

  List<MusicTrack> _gridSongs(
      _DiscoverySession session, String? artist, Iterable<MusicTrack> tracks) {
    final profileId = session.app.profileId;
    final recommendations =
        RecommendationService.forProfile(session.database, profileId);
    final visibility = MusicVisibility.forProfile(session.database, profileId);
    final library = artist == null
        ? null
        : MusicLibraryService.forProfile(session.database, profileId);
    final eligible = recommendations.eligibleMusic(
        _availableHere(session, visibility, tracks).where((song) =>
            library?.contains(MusicLibraryKind.song, song.videoId) != true),
        includeCommunityHidden: _showCommunityHidden);
    return session.playability
        .preferKnownCopies(eligible, toVideo: (track) => track.toVideo())
        .take(_songShelfLimit)
        .toList(growable: false);
  }

  Future<void> _load(_DiscoverySession session, String? artist,
      {bool refresh = false}) {
    if (!_current(session, artist)) return Future.value();
    if (_loading) return _request!;
    if (_paused) return Future.value();
    _loadingMore = null;
    return _request = _loadDiscovery(session, artist, refresh: refresh);
  }

  List<MusicTrack> _displayOrder(String? artist, List<MusicTrack> songs) =>
      _displays[artist]?.ordered(songs, (song) => song.videoId) ?? songs;

  // Only catalog-confirmed music reaches this callback. Opening audio is
  // independent of both metadata publication and pagination.
  Future<List<MusicTrack>> _loadPreviews(
      _DiscoverySession session,
      RecommendationService recommendations,
      bool Function() current,
      Future<List<MusicTrack>> Function(void Function(List<MusicTrack>)) fetch,
      void Function(List<MusicTrack>) onReady,
      {required _DiscoveryHistory history}) async {
    var loading = true;
    try {
      final tracks = history.unseen(await fetch((snapshot) {
        if (!loading || !current()) return;
        final ready = recommendations.eligibleMusic(
            session.previewTracks(history.unseen(snapshot),
                familiar: widget.familiarTracks),
            includeCommunityHidden: true);
        if (ready.isEmpty) return;
        _portableIds.removeAll(ready.map((row) => row.videoId));
        onReady(ready);
      }));
      if (current() && tracks.isNotEmpty) {
        _portableIds.removeAll(tracks.map((song) => song.videoId));
        // Only a successful new catalog response can rearm a stopped route.
        if (_checks?.routeFailed == true && !_paused) _stopChecks();
      }
      return tracks;
    } finally {
      loading = false;
    }
  }

  Future<void> _loadMore(_DiscoverySession session, String? artist,
      _DiscoveryPages pages, RecommendationService recommendations) async {
    final previous = _batches[artist];
    if (previous == null ||
        _loadingMore != null ||
        _loading ||
        _paused ||
        _artist != artist ||
        !identical(_pages[artist], pages) ||
        !pages.canLoad ||
        !_current(session, artist)) {
      return;
    }
    final token = Object();
    final scope = _interestScope;
    final catalog = musicCatalogService;
    final history = _history[artist] ?? _DiscoveryHistory();
    final excluded = {
      ...widget.displayedIds,
      ...history.ids,
      ...pages.seen,
      for (final track in previous.songs) track.videoId,
    };
    bool current() =>
        identical(_loadingMore, token) &&
        identical(_pages[artist], pages) &&
        identical(catalog, musicCatalogService) &&
        _artist == artist &&
        _current(session, artist) &&
        _scopeFor(recommendations) == scope;
    final before = _gridSongs(session, artist, previous.songs).length;
    // A swipe during inspection can use the rest of this search response
    // instead of dropping those candidates and starting a new search.
    int target() => math.max(pages.target, pages.restoredCount);
    if (before >= target()) return;
    setState(() => _loadingMore = token);

    _DiscoveryBatch append(List<MusicTrack> incoming,
        [_DiscoveryBatch? ranked]) {
      final ids = <String>{};
      return (
        songs: [
          for (final song in previous.songs.followedBy(incoming))
            if (ids.add(song.videoId) &&
                !session.playability.isKnownUnplayable(song.toVideo()))
              song,
        ],
        hasCooldown: previous.hasCooldown || ranked?.hasCooldown == true,
        reasons: {...previous.reasons, ...?ranked?.reasons},
      );
    }

    try {
      final page = pages.next;
      var next = 1;
      final tracks = await _loadPreviews(
          session,
          recommendations,
          current,
          (progress) => catalog.getMoreDiscoverySongs(
              artist: artist,
              interest: pages.interest,
              page: page,
              gridSlotsNeeded: (tracks) =>
                  target() -
                  _gridSongs(session, artist,
                          previous.songs.followedBy(history.unseen(tracks)))
                      .length,
              excludeVideoIds: excluded,
              isCurrent: current,
              onNextPage: (value) => next = value,
              onInstanceFailure: (error) {
                if (current()) _pause(error, artist);
              },
              onPartialResults: progress), (ready) {
        if (!previous.hasCooldown) {
          setState(() => _batches[artist] = append(ready));
        }
      }, history: history);
      if (!current()) return;
      final ranked = await _rank(session, recommendations, tracks);
      if (!current()) return;
      final batch = append(ranked.songs, ranked);
      final count = _gridSongs(session, artist, batch.songs).length;
      _batches[artist] = batch;
      if (_incomplete) {
        pages.failure = _pauseFailure;
        return;
      }
      // A local timeout is not evidence of an exhausted page. Retry the
      // same candidates without spending a continuation or skipping IDs.
      if (_pauseFailure is MusicDiscoveryBackoff && count <= before) return;
      pages.seen.addAll(tracks.map((song) => song.videoId));
      pages.next = next > page ? next : 1;
      pages.emptyPages = count > before ? 0 : pages.emptyPages + 1;
      if (pages.interest case final interest?) {
        final cursor = _interestPages[interest]!;
        cursor.admittedIdsByPage[page] =
            ranked.songs.map((song) => song.videoId).toSet();
        cursor.next = pages.next;
      }
      if (count > before && !_paused) {
        // Swiping extends this selection without renewing its refresh age.
        final updated = _updatedAt[artist] ??= DateTime.now();
        _saveGrid(session, artist, pages, batch.songs, updated, current);
      }
    } on MusicCatalogUnsupported {
      pages.next = 1;
    } catch (error) {
      if (current()) {
        pages.failure = error;
        if (error is InvidiousServiceError && musicDiscoveryMustStop(error)) {
          _pause(error, artist);
        }
      }
    } finally {
      if (mounted && identical(_loadingMore, token)) {
        setState(() {
          _loadingMore = null;
          _resumeWhenReady?.call();
        });
      }
    }
  }

  _InterestPageCursor _interestCursor(
          String interest, MusicDiscoverCache? cache) =>
      _interestPages.putIfAbsent(interest, () {
        final cursor = _InterestPageCursor();
        if (cache?.songsUpdatedAt(null, interest: interest) == null) {
          return cursor;
        }
        cursor.next = cache!.songsNextPage(null, interest: interest);
        if (cursor.next > 1) {
          cursor.admittedIdsByPage[cursor.next - 1] = {
            for (final song in cache.readOwnSongs(null, interest: interest) ??
                const <MusicTrack>[])
              song.videoId,
          };
        }
        return cursor;
      });

  Future<void> _loadDiscovery(_DiscoverySession session, String? artist,
      {required bool refresh}) async {
    final generation = _generation;
    final recommendations = RecommendationService.forProfile(
        session.database, session.app.profileId);
    final scope = _interestScope;
    if (scope != _scopeFor(recommendations)) return;
    bool current() =>
        generation == _generation &&
        _current(session, artist) &&
        scope == _scopeFor(recommendations);
    final interestQueries = _interestQueries;
    final previous = _batches[artist];
    final history = _history.putIfAbsent(artist, _DiscoveryHistory.new);
    if (refresh && previous != null) {
      history.remember(_gridSongs(session, artist, previous.songs));
    }
    final exclusions = {...widget.displayedIds, ...history.ids};
    final restored =
        previous != null && !_requestedExclusions.containsKey(artist);
    final updatedAt = _updatedAt[artist];
    final passive = !refresh &&
        !_refreshForLayout.contains(artist) &&
        !_failures.containsKey(artist);
    final due = recommendationsDue(updatedAt, DateTime.now());
    final rotate = !refresh && due && updatedAt != null;
    final priorInterest = _pages[artist]?.interest;
    final cache = session.cache;
    final rotation =
        rotate ? cache?.songRotation(artist, interest: priorInterest) ?? 0 : 0;
    setState(() {
      _loadingArtist = artist;
      _replacingSelection = false;
      _loading = true;
      _failures.remove(artist);
      _requestedExclusions[artist] = widget.displayedIds;
      _unchanged.remove(artist);
      _refreshForLayout.remove(artist);
    });
    try {
      void onInstanceFailure(InvidiousServiceError error) {
        if (current()) _pause(error, artist);
      }

      Future<List<MusicTrack>> loadWithPreviews(
          Future<List<MusicTrack>> Function(void Function(List<MusicTrack>))
              fetch,
          {bool persist = false}) async {
        final retained = _batches[artist];
        final kept = retained == null
            ? const <MusicTrack>[]
            : _gridSongs(session, artist, retained.songs);
        final keepSelection = kept.isNotEmpty && (refresh || updatedAt != null);
        _replacingSelection = keepSelection;
        if ((refresh || keepSelection) && artist == _artist) _stopChecks();
        final tracks = await _loadPreviews(
            session, recommendations, current, fetch, (ready) {
          if (keepSelection) return;
          final ids = <String>{};
          final preview = [
            for (final song in kept
                .where((row) => !_portableIds.contains(row.videoId))
                .followedBy(ready))
              if (ids.add(song.videoId)) song,
          ];
          setState(() {
            _batches[artist] =
                (songs: preview, hasCooldown: false, reasons: const {});
            _refreshExisting.add(artist);
          });
          if (persist) {
            unawaited(session.cache?.writePartialSongs(
                artist, _displayOrder(artist, preview),
                publicCandidates: ready, isCurrent: current));
          }
        }, history: history);
        if (keepSelection && _incomplete) throw _pauseFailure!;
        return tracks;
      }

      if (previous != null &&
          (interestQueries.isEmpty ||
              artist != null ||
              passive && updatedAt != null)) {
        final candidates = recommendations.eligibleMusic(
            session.playability.discoveryCandidates(previous.songs,
                previewOn: null,
                toVideo: (song) => song.toVideo(),
                familiar: widget.familiarTracks),
            includeCommunityHidden: true);
        if (passive && !due) {
          if (_gridSongs(session, artist, candidates).isNotEmpty) {
            // Restore local recommendation reasons without disturbing the
            // saved order or making another catalog request.
            final reorder = _rerankForVariety.contains(artist);
            if (restored || reorder) {
              final ranked = await recommendations.rankMusic(candidates,
                  surface: 'discover');
              if (current() &&
                  identical(_batches[artist], previous) &&
                  ranked.available) {
                if (reorder) _displays.remove(artist);
                _batches[artist] = (
                  songs: reorder
                      ? _rankedSelection(recommendations, candidates, ranked)
                      : _admittedSongs(recommendations, previous.songs, ranked),
                  hasCooldown: musicHasArtistCooldown(ranked),
                  reasons: {
                    for (final entry in ranked.items)
                      entry.item.videoId: entry.reason,
                  }
                );
              }
            }
            return;
          }
        }
      }

      int gridSlotsNeeded(List<MusicTrack> tracks) {
        // Only a live preview can expand this request. A retained selection
        // may be on a later page while its replacement starts at page one.
        final page = !refresh && updatedAt == null && artist == _artist
            ? _displays[artist]?.page ?? 0
            : 0;
        return _DiscoveryPages.targetFor(page) -
            _gridSongs(session, artist, history.unseen(tracks)).length;
      }

      Future<_DiscoveryBatch> rankSongs(List<MusicTrack> songs) async {
        final ranked = await recommendations.rankMusic(songs,
            surface: 'discover', recentIds: history.ids);
        final retained = _batches[artist];
        if (rotate &&
            retained != null &&
            musicHasArtistCooldown(ranked) &&
            current()) {
          // A retained recording may now be on cooldown, even when the
          // incoming page is empty or has no artists in common with it.
          _batches[artist] = (
            songs: _admittedSongs(recommendations, retained.songs, ranked),
            hasCooldown: true,
            reasons: retained.reasons,
          );
        }
        return _rankedBatch(session, recommendations, songs, ranked);
      }

      var retainedCount = 0;
      List<MusicTrack> cacheRows(List<MusicTrack> tracks) =>
          retainedCount > 0 && tracks.length > _songShelfLimit
              ? tracks.take(_songShelfLimit).toList(growable: false)
              : tracks;

      _DiscoveryBatch selection(_DiscoveryBatch batch) {
        final previous = _batches[artist];
        if (refresh && previous != null && batch.songs.isNotEmpty) {
          _displays.remove(artist);
        }
        if (!rotate || previous == null || batch.songs.isEmpty) return batch;
        final kept =
            _gridSongs(session, artist, _displayOrder(artist, previous.songs));
        final incoming = _gridSongs(session, artist, batch.songs);
        final visible = stableRecommendations(
            previous: kept,
            incoming: incoming,
            id: (track) => track.videoId,
            limit: math.max(kept.length, incoming.length),
            generations: cache?.songAges(artist, interest: priorInterest),
            rotate: true);
        _displays[artist]?.replaceSlots(visible);
        retainedCount = visible.length;
        final shown = visible.map((track) => track.videoId).toSet();
        final considered = {
          ...shown,
          for (final track in incoming) track.videoId
        };
        return (
          songs: [
            ...visible,
            for (final track in batch.songs)
              if (!considered.contains(track.videoId)) track,
          ],
          hasCooldown: batch.hasCooldown,
          reasons: {
            for (final id in shown)
              if (previous.reasons[id] case final reason?) id: reason,
            ...batch.reasons,
          },
        );
      }

      if (artist == null && interestQueries.isNotEmpty) {
        // Automatic rotation stays within the selected interest. An explicit
        // refresh advances to the next term and starts a separate selection.
        final retainedInterest = rotate &&
                previous != null &&
                _gridSongs(session, artist, previous.songs).isNotEmpty
            ? priorInterest
            : null;
        final attempts = retainedInterest == null ? 2 : 1;
        for (var attempt = 0;
            attempt < attempts && attempt < interestQueries.length;
            attempt++) {
          final interest = retainedInterest ??
              interestQueries[_nextInterest % interestQueries.length];
          final cursor = _interestCursor(interest, cache);
          final page = refresh ? cursor.next : cursor.requested;
          // Passive rechecks and retries use the requested page. Only a
          // completed search on this session advances the next explicit pull.
          cursor.requested = page;
          var nextPage = page;
          final excluded = {
            ...exclusions,
            for (final earlier in cursor.admittedIdsByPage.entries)
              if (earlier.key < page) ...earlier.value,
          };
          final songs = await loadWithPreviews((progress) =>
              musicCatalogService.getInterestSongs(interest,
                  page: page,
                  gridSlotsNeeded: gridSlotsNeeded,
                  onNextPage: (next) => nextPage = next,
                  onPartialResults: progress,
                  excludeVideoIds: excluded,
                  includePlaybackWindow: true,
                  isCurrent: current,
                  onInstanceFailure: onInstanceFailure));
          if (!current()) return;
          final batch = await rankSongs(songs);
          if (!current()) return;
          final playable = _gridSongs(session, artist, batch.songs).isNotEmpty;
          final previous = _batches[artist];
          final admitted = playable ||
              previous == null ||
              (batch.songs.isNotEmpty &&
                  _gridSongs(session, artist, previous.songs).isEmpty);
          if (admitted) _batches[artist] = selection(batch);
          if (_paused &&
              (_pauseFailure is! MusicDiscoveryBackoff || !playable)) {
            return;
          }
          if (retainedInterest != null) {
            nextPage = math.max(nextPage, cursor.next);
          }
          if (playable) {
            _updatedAt[artist] = DateTime.now();
            _pages[artist] = _DiscoveryPages(interest: interest, next: nextPage)
              ..restoredCount = retainedCount
              ..seen.addAll(excluded)
              ..seen.addAll(songs.map((track) => track.videoId));
            if (!_paused) {
              _saveGrid(
                  session,
                  artist,
                  _pages[artist]!,
                  cacheRows(_batches[artist]!.songs),
                  _updatedAt[artist]!,
                  current);
            }
          }
          // A completed first page starts a new cycle after the catalog wraps.
          if (page == 1 && cursor.next == 1) cursor.admittedIdsByPage.clear();
          if (admitted && batch.songs.isNotEmpty) {
            cursor.admittedIdsByPage
                .putIfAbsent(page, () => <String>{})
                .addAll(batch.songs.map((track) => track.videoId));
          }
          cursor.next = nextPage;
          if (retainedInterest == null) _nextInterest++;
          if (playable) return;
        }
        if (refresh && history.ids.isNotEmpty) _unchanged.add(artist);
        return;
      }

      var songs = await loadWithPreviews((progress) async {
        if (artist == null && passive) {
          List<MusicTrack> unseen(List<MusicTrack> rows) => rows
              .where((track) => !exclusions.contains(track.videoId))
              .toList();
          final warming = _seed?.takeDiscovery(
              isCurrent: current,
              onPartialResults: (snapshot) => progress(unseen(snapshot)));
          final warm = warming == null ? null : await warming;
          if (!current()) return const <MusicTrack>[];
          if (warm != null) {
            if (warm.isEmpty) return warm;
            final ready = unseen(warm);
            if (ready.isNotEmpty) {
              progress(ready);
              return ready;
            }
          }
        }
        return musicCatalogService.getDiscoverySongs(
            artist: artist,
            // Offscreen artist chips only need the catalog's small preview.
            gridSlotsNeeded:
                artist == null || artist == _artist ? gridSlotsNeeded : null,
            excludeVideoIds: exclusions,
            includePlaybackWindow: true,
            isCurrent: current,
            onPartialResults: progress,
            onInstanceFailure: onInstanceFailure);
      }, persist: true);
      if (!current()) return;
      var nextPage = 2;
      var ranked = await rankSongs(songs);
      if (!current()) return;
      if (refresh && history.ids.isNotEmpty) {
        bool hasNewSongs() =>
            _gridSongs(session, artist, ranked.songs).isNotEmpty;
        final oldNext = history.nextRefreshPage ?? _pages[artist]?.next ?? 2;
        var page = oldNext > MusicDiscoverCache.maximumSearchPages
            ? 2
            : math.max(2, oldNext);
        for (var attempt = 0;
            !hasNewSongs() &&
                !_paused &&
                attempt < _DiscoveryPages.emptyPageLimit;
            attempt++) {
          nextPage = 1;
          try {
            songs = await loadWithPreviews((progress) =>
                musicCatalogService.getMoreDiscoverySongs(
                    artist: artist,
                    page: page,
                    gridSlotsNeeded: gridSlotsNeeded,
                    excludeVideoIds: exclusions,
                    isCurrent: current,
                    onNextPage: (value) => nextPage = value,
                    onPartialResults: progress,
                    onInstanceFailure: onInstanceFailure));
          } on MusicCatalogUnsupported {
            break;
          }
          if (!current()) return;
          ranked = await rankSongs(songs);
          if (!current()) return;
          if (_paused) break;
          if (nextPage <= page ||
              nextPage > MusicDiscoverCache.maximumSearchPages) {
            history.nextRefreshPage = 2;
            break;
          }
          history.nextRefreshPage = nextPage;
          page = nextPage;
        }
        if (!hasNewSongs()) {
          if (!_paused) _unchanged.add(artist);
          return;
        }
      }
      final batch = selection(ranked);
      if (retainedCount > 0) {
        nextPage = math.max(nextPage, _pages[artist]?.next ?? 1);
      }
      if (batch.songs.isNotEmpty ||
          _batches[artist]?.songs.isNotEmpty != true) {
        _batches[artist] = batch;
        history.nextRefreshPage = null;
        _pages[artist] = _DiscoveryPages(next: nextPage)
          ..restoredCount = retainedCount
          ..seen.addAll(songs.map((song) => song.videoId));
      }
      if (batch.songs.isNotEmpty && !_paused) {
        final now = _updatedAt[artist] = DateTime.now();
        unawaited(cache?.writeSongs(
            artist, cacheRows(_displayOrder(artist, batch.songs)),
            updatedAt: now,
            nextPage: nextPage,
            rotation: rotate ? rotation + 1 : 0,
            publicCandidates: songs,
            isCurrent: current));
      }
    } catch (error) {
      if (current()) {
        _failures[artist] = error;
        if (error is InvidiousServiceError && musicDiscoveryMustStop(error)) {
          _pause(error, artist);
        }
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          if (!_sameConnection(session)) {
            _reset();
          } else if (current()) {
            _refreshExisting.remove(artist);
            _rerankForVariety.remove(artist);
            _resumeWhenReady?.call();
          }
        });
      }
    }
  }

  void _cancelHomeRefresh() {
    _homeRefresh = null;
    final action = _homeRetry;
    if (action == null) return;
    _homeRetry = null;
    // The messenger spans routes. Only dismiss this Home's visible action.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (action.currentContext case final context?) {
        ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
      }
    });
  }

  Future<void> _refreshHome(_DiscoverySession session) async {
    if (widget.filter == MusicHomeFilter.genres) return widget.refreshGenres();
    if (widget.filter == MusicHomeFilter.charts) {
      await _freshSelection.currentState?.refreshShelves();
      return;
    }
    // The active Home tab can also be tapped while a pull awaits releases.
    if (_homeRefresh case final pending?) return pending;
    _cancelHomeRefresh();
    final refresh = _homeRefresh = _refreshForYou(session);
    try {
      await refresh;
    } finally {
      if (identical(_homeRefresh, refresh)) _homeRefresh = null;
    }
  }

  Future<void> _refreshForYou(_DiscoverySession session) async {
    final generation = _generation;
    bool current() =>
        generation == _generation && _pageVisible && _sameConnection(session);
    if (!current()) return;
    if (_paused) {
      if (_cooldown != null) return;
      setState(_clearPause);
    }
    final fresh = _freshSelection.currentState;
    final releaseGeneration = fresh?._generation;
    final selection = _artistSelectionRevision;
    final previous = fresh?._request;
    final freshWasLoading = fresh?._loading == true;
    final artist = _artist;
    final primingAnotherSeed = _loading && _loadingArtist != artist;

    await _load(session, artist, refresh: true);
    if (primingAnotherSeed && current() && !_paused && _artist == artist) {
      await _load(session, artist, refresh: true);
    }
    if (!current() ||
        fresh == null ||
        !identical(fresh, _freshSelection.currentState)) {
      return;
    }
    // A release request can finish while discovery is still loading.
    // Reuse work started before or during this pull instead of requesting it twice.
    var releases = fresh._request;
    if (!freshWasLoading && identical(previous, releases)) {
      if (_paused) return;
      releases = fresh._loadReleases(refresh: true);
    }
    final failure = _failures[artist];
    await releases;
    bool canRetry() =>
        current() &&
        !_paused &&
        selection == _artistSelectionRevision &&
        artist == _artist &&
        failure != null &&
        identical(failure, _failures[artist]) &&
        identical(fresh, _freshSelection.currentState) &&
        releaseGeneration == fresh._generation &&
        identical(releases, fresh._request) &&
        fresh._allReleasesFailed;
    if (!mounted || !canRetry()) return;
    final locals = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final action = _homeRetry = GlobalKey();
    messenger.showSnackBar(SnackBar(
      onVisible: () {
        if (action != _homeRetry || !canRetry()) {
          messenger.hideCurrentSnackBar();
        }
      },
      content: Text(_batches[artist]?.songs.isNotEmpty == true
          ? locals.musicDiscoverRefreshFailed
          : locals.musicLoadError),
      action: SnackBarAction(
        key: action,
        label: locals.retry,
        onPressed: () {
          if (action == _homeRetry && canRetry()) {
            unawaited(_refreshHome(session));
          }
        },
      ),
    ));
  }

  Future<_DiscoveryBatch> _rank(_DiscoverySession session,
      RecommendationService recommendations, List<MusicTrack> songs) async {
    final ranked = await recommendations.rankMusic(songs, surface: 'discover');
    return _rankedBatch(session, recommendations, songs, ranked);
  }

  _DiscoveryBatch _rankedBatch(
      _DiscoverySession session,
      RecommendationService recommendations,
      List<MusicTrack> songs,
      RecommendationResult<MusicTrack> ranked) {
    final admitted = session.previewTracks(
        _rankedSelection(recommendations, songs, ranked),
        familiar: widget.familiarTracks);
    final reasons = {
      if (ranked.available)
        for (final entry in ranked.items) entry.item.videoId: entry.reason,
    };
    return (
      songs: admitted,
      hasCooldown: musicHasArtistCooldown(ranked),
      reasons: reasons
    );
  }

  List<MusicTrack> _admittedSongs(RecommendationService recommendations,
      List<MusicTrack> songs, RecommendationResult<MusicTrack> ranked) {
    // Keep loaded metadata for temporary community-filter reveal.
    // Such hidden entries do not enter the ranker or get an invented reason.
    // Personal exclusions and manual filters still remove them permanently.
    // With more than six slots, an artist deferred to the tail of a ranked
    // batch could otherwise be promoted into the first grid.
    final hidden = ranked.summary['hiddenArtists'];
    return recommendations.eligibleMusic(songs,
        includeCommunityHidden: true,
        hiddenArtists: hidden is List ? hidden.whereType<String>() : const []);
  }

  List<MusicTrack> _rankedSelection(RecommendationService recommendations,
      List<MusicTrack> songs, RecommendationResult<MusicTrack> ranked) {
    final admitted = _admittedSongs(recommendations, songs, ranked);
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
      final ranked = await _rank(session, recommendations, batch.songs);
      if (current()) {
        setState(() {
          _displays.remove(artist);
          _batches[artist] = ranked;
        });
      }
    } catch (_) {
      if (mounted && current()) {
        showMusicRecommendationError(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SettingsCubit?>();
    final snapshot = _DiscoverySession(context.watch<AppCubit>().state);
    if (_session?.matches(snapshot) != true) {
      if (_session?.musicServer != snapshot.musicServer ||
          !identical(_session?.proxy, snapshot.proxy) ||
          _session?.app.profileId != snapshot.app.profileId) {
        _clearPause();
      }
      _reset();
      _session = snapshot;
    }
    final session = _session!;
    final playability = session.eligible ? session.playability : null;
    if (!identical(_observedPlayability, playability)) {
      _observedPlayability?.changes.removeListener(_playabilityChanged);
      _observedPlayability = playability;
      playability?.changes.addListener(_playabilityChanged);
    }
    final visible = _pageVisible;
    if (_visible && !visible) _cancelLoading();
    if (visible && !_visible && session.eligible) {
      _releaseDiscoveryPlayer ??=
          _seed?.takeDiscoveryPlayer(context.read<PlayerCubit?>());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_visible ||
            !_pageVisible ||
            !identical(_session, session)) {
          return;
        }
        _releaseDiscoveryPlayer ??=
            context.read<PlayerCubit?>()?.prepareDiscoveryPlayer();
      });
      final now = DateTime.now();
      _refreshExisting.addAll(_updatedAt.entries
          .where((entry) => recommendationsDue(entry.value, now))
          .map((entry) => entry.key));
    }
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
          if (session.eligible) session.playability.changes,
          if (session.eligible) session.cache?.discoveryChartAccess,
        ]),
        builder: (context, _) =>
            library == null || recommendations == null || visibility == null
                ? widget.builder(null, _offlineSelection(session), false)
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

  (int, int) _scopeFor(RecommendationService recommendations) => (
        recommendations.generation(RecommendationDomain.music),
        recommendations.interestsRevision(RecommendationDomain.music),
      );

  Widget _buildSelection(
      BuildContext context,
      _DiscoverySession session,
      MusicLibraryService library,
      RecommendationService recommendations,
      MusicVisibility visibility,
      List<MusicStarterArtistPick> starterArtists) {
    if (_visible) _seed?.visit();
    final scope = _scopeFor(recommendations);
    if (_interestScope != scope) {
      final variety = recommendations.musicDiscoveryVariety;
      final personal =
          recommendations.explicitInterests(RecommendationDomain.music);
      final imported =
          recommendations.subscriptionInterests(RecommendationDomain.music);
      final queries = <String>[
        if (recommendations.canDiscoverInterests(RecommendationDomain.music))
          for (int i = 0; i < personal.length || i < imported.length; i++) ...[
            if (i < personal.length) personal[i],
            if (i < imported.length) imported[i],
          ],
      ];
      final seen = <String>{};
      final distinct = queries.where((q) => seen.add(q.toLowerCase())).toList();
      if (_variety != null &&
          variety != _variety &&
          listEquals(distinct, _interestQueries)) {
        // Reapply the user's choice locally, even on a fresh general shelf.
        _cancelLoading();
        _rerankForVariety.addAll(_batches.keys);
        _refreshExisting.addAll(_batches.keys);
      } else if (_interestScope != null &&
          (_interestQueries.isNotEmpty || queries.isNotEmpty)) {
        _cancelLoading();
        _artist = null;
        _batches.remove(null);
        _pages.remove(null);
        _history.remove(null);
        _unchanged.remove(null);
        _displays.remove(null);
        _updatedAt.remove(null);
        _failures.remove(null);
        _checkedCache.remove(null);
        _refreshExisting.remove(null);
        _interestPages.clear();
        _portableIds.clear();
      }
      _interestScope = scope;
      _variety = variety;
      _interestQueries = distinct;
      _nextInterest = 0;
    }
    final seeds = <String?>[null, ..._savedArtistNames(library)];
    Iterable<MusicTrack> ordered(String? seed, Iterable<MusicTrack> tracks) {
      // Keep an explicit variety choice in the ranker's order. Otherwise a
      // starter artist could displace every new artist after ranking.
      if (seed != null ||
          starterArtists.isEmpty ||
          _batches[seed]?.hasCooldown == true ||
          _variety != MusicDiscoveryVariety.balanced) {
        return tracks;
      }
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
    _pages.removeWhere((seed, _) => !seeds.contains(seed));
    _displays.removeWhere((seed, _) => !seeds.contains(seed));
    _updatedAt.removeWhere((seed, _) => !seeds.contains(seed));
    _failures.removeWhere((seed, _) => !seeds.contains(seed));
    _history.removeWhere((seed, _) => !seeds.contains(seed));
    _unchanged.removeWhere((seed) => !seeds.contains(seed));
    _requestedExclusions.removeWhere((seed, _) => !seeds.contains(seed));
    _refreshForLayout.retainAll(seeds);
    _checkedCache.retainAll(seeds);
    _refreshExisting.retainAll(seeds);
    _rerankForVariety.retainAll(seeds);
    if (_visible) {
      final cache = session.cache;
      for (final seed in seeds.where(_checkedCache.add)) {
        final interest = seed == null && _interestQueries.isNotEmpty
            ? cache?.latestInterest(_interestQueries) ?? _interestQueries.first
            : null;
        if (interest != null && session.database.musicHistoryRecordingPaused) {
          continue;
        }
        final own = cache?.readOwnSongs(seed, interest: interest);
        final stored =
            own ?? (interest == null ? cache?.readSongs(seed) : null);
        if (stored case final songs? when songs.isNotEmpty) {
          if (own == null) {
            _portableIds.addAll(songs.map((song) => song.videoId));
          }
          _batches.putIfAbsent(seed,
              () => (songs: songs, hasCooldown: false, reasons: const {}));
          if (cache?.songsUpdatedAt(seed, interest: interest)
              case final updated?) {
            _updatedAt[seed] = updated;
            final next = cache!.songsNextPage(seed, interest: interest);
            final ids = songs.map((track) => track.videoId).toSet();
            if (interest != null) {
              final cursor =
                  _interestPages.putIfAbsent(interest, _InterestPageCursor.new);
              cursor.next = next;
              if (next > 1) cursor.admittedIdsByPage[next - 1] = ids;
              _nextInterest = _interestQueries.indexOf(interest) + 1;
            }
            _pages[seed] = _DiscoveryPages(interest: interest, next: next)
              ..restoredCount = songs.length
              ..seen.addAll(ids);
          }
          _refreshExisting.add(seed);
        }
      }
    }
    if (_loading && !seeds.contains(_loadingArtist)) _cancelLoading();
    bool needsLoad(String? seed) =>
        !_failures.containsKey(seed) &&
        (!_batches.containsKey(seed) ||
            _refreshExisting.contains(seed) ||
            _refreshForLayout.contains(seed));
    final pending = seeds.where(needsLoad);
    final choices = {
      for (final seed in seeds)
        if (_batches[seed] case final batch?)
          seed: musicTrackResults(
              recommendations.eligibleMusic(
                  _availableHere(
                      session,
                      visibility,
                      seed == null
                          ? ordered(seed, batch.songs)
                          : batch.songs.where(
                              (song) => !savedSongs.contains(song.videoId))),
                  includeCommunityHidden: true),
              showHidden: _showCommunityHidden),
    };
    final ready = choices.keys
        .where((seed) => choices[seed]!.visible.isNotEmpty)
        .toList();
    final personalized = _interestQueries.isNotEmpty;
    if (!ready.contains(_artist) && (_artist != null || !personalized)) {
      _artist = ready.firstOrNull;
    }
    final artist = _artist;
    final batch = _batches[artist];
    final pages = _pages[artist];
    final results = choices[artist];
    final display = _displays.putIfAbsent(artist, _DiscoveryDisplay.new);
    pages?.visit(display.page);
    final candidates = session.playability.preferKnownCopies(
        results?.visible ?? const <MusicTrackResult>[],
        toVideo: (result) => result.$1.toVideo());
    final orderedRows = display.ordered(candidates, (row) => row.$1.videoId);
    final limit = pages == null
        ? _songShelfLimit
        : math.max(pages.target, pages.restoredCount);
    _checkOpenings(session, artist, orderedRows, display);
    final songs = orderedRows
        .where((row) =>
            !_portableIds.contains(row.$1.videoId) ||
            session.playability.isKnownPlayable(row.$1.toVideo()))
        .take(limit)
        .toList(growable: false);
    if (_visible) display.record(songs);
    final needsMore = pages != null &&
        pages.canLoad &&
        !_paused &&
        !_failures.containsKey(artist) &&
        songs.length < limit;
    if (_visible && !_loading && !_paused && _loadingMore == null) {
      // A sparse first screen takes priority over priming other artist chips.
      if (needsMore &&
          !needsLoad(artist) &&
          (songs.length < display.visibleSlots || pending.isEmpty)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loadMore(session, artist, pages, recommendations);
        });
      } else if (pending.isNotEmpty) {
        final next = needsLoad(artist) ? artist : pending.first;
        final generation = _generation;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (generation == _generation && needsLoad(next)) {
            _load(session, next);
          }
        });
      }
    }
    final hidden = choices.values.fold(0, (sum, result) => sum + result.hidden);
    final locals = AppLocalizations.of(context)!;
    final failed = _failures.containsKey(artist) || pages?.failure != null;
    final missing = _failures.keys
        .where((seed) => _batches[seed]?.songs.isNotEmpty != true)
        .toList();
    final connectionFailed =
        isMusicBrowseConnectionFailure(_failures[artist]) ||
            isMusicBrowseConnectionFailure(pages?.failure) ||
            isMusicBrowseConnectionFailure(_pauseFailure) ||
            missing
                .any((seed) => isMusicBrowseConnectionFailure(_failures[seed]));
    List<MusicTrack> playable(String? seed, Iterable<MusicTrack> tracks) =>
        _gridSongs(session, seed, ordered(seed, tracks));
    bool readyNow(String? seed) {
      final saved = _batches[seed];
      return saved != null &&
          _current(session, seed) &&
          playable(seed, saved.songs).isNotEmpty;
    }

    // A partial grid is still competing for the instance. Yield as soon as
    // the visible page fills, runs out of candidates or fails. Explicit
    // navigation to Charts and Genres never waits for this background work.
    final fillingPage = widget.filter == MusicHomeFilter.forYou &&
        songs.length < display.visibleSlots &&
        !failed &&
        (needsMore ||
            needsLoad(artist) ||
            _loading && _loadingArtist == artist);
    final checkingVisible = songs
        .skip(display.page * musicDiscoveryPageSize)
        .take(musicDiscoveryPageSize)
        .any((row) => _checks?.checking(row.$1.videoId) == true);
    final preload = !_paused &&
        !session.playability.waitingForSelectedPlayback &&
        !fillingPage &&
        !checkingVisible;
    final discovery = Column(
      key: const ValueKey('music-discovery'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_paused)
          Row(children: [
            Expanded(
              child: widget.phone
                  ? Text(locals.musicHomeDiscover,
                      style: Theme.of(context).textTheme.titleLarge)
                  : Text(locals.musicDiscoverHint,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
            ),
            IconButton.filledTonal(
              key: const ValueKey('music-discovery-refresh'),
              tooltip: locals.recommendationsRefreshShelf(
                  artist ?? locals.musicDiscoverAllMusic),
              onPressed: _loading && _loadingArtist == artist
                  ? null
                  : () {
                      if (_artist != artist ||
                          _loading && _loadingArtist == artist) {
                        return;
                      }
                      if (_loading) _cancelLoading();
                      _load(session, artist, refresh: true);
                    },
              icon: _loading && _loadingArtist == artist
                  ? const Icon(Icons.hourglass_top_rounded)
                  : const Icon(Icons.refresh_rounded),
            ),
          ]),
        if (_unchanged.contains(artist) &&
            songs.isNotEmpty &&
            !failed &&
            !_paused)
          Text(locals.musicDiscoverNoNewSongs,
              key: const ValueKey('music-discovery-unchanged')),
        if (ready.any((seed) => seed != null)) ...[
          Text(locals.musicDiscoverByArtist),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final seed in seeds)
                  if (ready.contains(seed) || (personalized && seed == null))
                    ChoiceChip(
                      label: Text(seed ?? locals.musicDiscoverAllMusic,
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      selected: seed == artist,
                      onSelected: (selected) {
                        final available = personalized && seed == null
                            ? _current(session, seed) &&
                                scope == _scopeFor(recommendations)
                            : readyNow(seed);
                        if (selected && seed != artist && available) {
                          _cancelHomeRefresh();
                          setState(() {
                            _loadingMore = null;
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
            (ready.isEmpty ||
                (personalized && artist == null && songs.isEmpty)) &&
            hidden == 0 &&
            !_paused &&
            missing.isEmpty &&
            (pending.isNotEmpty || _loading || needsMore))
          const _DiscoveryShelfPlaceholder(
              key: ValueKey('music-discovery-loading')),
        if (missing.isNotEmpty || failed || _paused)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              _incomplete
                  ? locals.musicDiscoverIncomplete
                  : failed && songs.isNotEmpty
                      ? locals.musicDiscoverRefreshFailed
                      : locals.musicLoadError,
              key: const ValueKey('music-discovery-failure'),
            ),
          ),
        if (hidden > 0)
          CommunityHiddenNotice(
            count: hidden,
            showing: _showCommunityHidden,
            onToggle: () =>
                setState(() => _showCommunityHidden = !_showCommunityHidden),
          ),
        if (batch != null && songs.isNotEmpty)
          MusicDiscoverySongSelection(
            key: const ValueKey('music-discovery-selection'),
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
            builder: (context, selection) => MusicDiscoveryGrid(
              key: const ValueKey('music-discovery-songs'),
              source: (session, artist, display),
              initialPage: display.page,
              loading: (_loading && _loadingArtist == artist) || needsMore,
              onPageChanged: (page) {
                if (!identical(_displays[artist], display) ||
                    artist != _artist ||
                    !_current(session, artist)) {
                  return;
                }
                setState(() {
                  display.page = page;
                  _pages[artist]?.visit(page);
                });
              },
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
                bool currentCard() =>
                    _artist == artist &&
                    identical(_batches[artist]?.songs, batch.songs) &&
                    _current(session, artist);
                bool currentSong() =>
                    _artist == artist &&
                    _current(session, artist) &&
                    _batches[artist]
                            ?.songs
                            .any((row) => row.videoId == song.videoId) ==
                        true &&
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
                        : (feedback) =>
                            _feedback(session, artist, batch, song, feedback));
                final selected = selection.selected(index);
                final select = selection.toggle(index);
                final actions = MusicLibraryActions(
                  videos: [song.toVideo()],
                  onPlay: open,
                  recommendation: recommendation,
                  onSelectSong: select,
                );
                final card = MusicCatalogCard(
                  key: ValueKey('music-discovery-${song.videoId}'),
                  compact: true,
                  title: song.title,
                  subtitle: song.musicMetadata.artist,
                  canOpenArtists: widget.phone ? currentSong : null,
                  song: song,
                  showPlayIndicator: true,
                  cardOrigin: cardOrigin,
                  badge: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (matches.isNotEmpty)
                      Flexible(
                          child: CommunityMatchLabels(
                              matches: matches, compact: true)),
                    if (selected == null)
                      actions
                    else
                      MusicSongSelectButton(
                          selected: selected, onPressed: select),
                  ]),
                  selected: selected,
                  onSelect: select,
                  onLongPress: selected == null
                      ? () => actions.openSongMenu(context)
                      : null,
                  onOpen: open,
                );
                return MusicBrowsePreload(
                    song: song.toVideo(),
                    index: index,
                    likelySearchResult:
                        index == display.page * musicDiscoveryPageSize,
                    occurrence: musicCardOccurrence(cardOrigin, song.title),
                    isCurrent: () => selected == null && currentSong(),
                    child: MusicRecommendationImpression(
                        track: song,
                        isCurrent: () => selected == null && currentCard(),
                        child: card));
              },
            ),
          )
        else if (pending.isEmpty &&
            !_incomplete &&
            !_loading &&
            !needsMore &&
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
                    return playable(artist, songs.map((row) => row.$1))
                        .map((track) => track.toVideo())
                        .toList(growable: false);
                  }
                : null),
        if (missing.isNotEmpty ||
            _paused ||
            connectionFailed ||
            pages?.failure != null)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonalIcon(
                key: const ValueKey('music-discovery-retry'),
                onPressed: _loading ||
                        _cooldown != null ||
                        (_incomplete && _loadingMore != null)
                    ? null
                    : () {
                        if (!_sameConnection(session) || !_pageVisible) {
                          return;
                        }
                        if (pages?.failure != null) {
                          setState(() {
                            _clearPause();
                            pages!.failure = null;
                          });
                          return;
                        }
                        final refreshPartial = (_paused || connectionFailed) &&
                            (pending.isEmpty || _incomplete) &&
                            missing.isEmpty;
                        final refresh = _incomplete;
                        setState(() {
                          _clearPause();
                          for (final seed in missing) {
                            _failures.remove(seed);
                            _batches.remove(seed);
                          }
                        });
                        if (refreshPartial) {
                          _load(session, artist, refresh: refresh);
                        }
                      },
                icon: const Icon(Icons.refresh),
                label: Text(locals.retry),
              ),
              if (_incomplete) const MusicInstanceSettingsButton(),
              if (connectionFailed)
                const BrowseOfflineMusicButton(
                    key: ValueKey('music-discovery-browse-offline')),
            ],
          ),
      ],
    );
    return _FreshSelection(
        key: _freshSelection,
        phone: widget.phone,
        session: session,
        filter: widget.filter,
        preload: preload,
        chartProviders: widget.chartProviders,
        onChartSettled: (canContinue) {
          if (mounted &&
              identical(_session, session) &&
              _allowGenrePreload != canContinue) {
            setState(() => _allowGenrePreload = canContinue);
          }
        },
        artists: [
          for (final entry in library.entries
              .where((entry) => entry.kind == MusicLibraryKind.artist)
              .take(3))
            entry.id,
        ],
        builder: (fresh) =>
            widget.builder(fresh, discovery, preload && _allowGenrePreload));
  }
}

class _MusicExplore extends StatefulWidget {
  final bool selected;
  final bool preload;

  const _MusicExplore(
      {super.key, required this.selected, required this.preload});

  @override
  State<_MusicExplore> createState() => _MusicExploreState();
}

class _MusicExploreState extends State<_MusicExplore>
    with WidgetsBindingObserver {
  final _recordings = <String, List<MusicTrack>>{};
  final _recentGenres = <String, ({Object key, List<MusicTrack> songs})>{};

  void _rememberGenre(String genre, Object key, List<MusicTrack> songs) {
    _recentGenres.remove(genre);
    if (songs.isEmpty) return;
    _recentGenres[genre] = (key: key, songs: List.unmodifiable(songs));
    if (_recentGenres.length > _previewLimit) {
      _recentGenres.remove(_recentGenres.keys.first);
    }
  }

  final _portableGenres = <String>{};
  final _failedGenres = <String>{};
  final _refreshGenres = <String>{};
  final _deferredProof = <String>{};
  // Warm a small preview on Home. A genre tap requests its full collection.
  static const _previewLimit = 4;
  final _checkedCache = <String>{};
  List<String> _previewGenres = const [];
  DateTime? _retryAt;
  _DiscoverySession? _session;
  MusicRecommendationPlayability? _observedPlayability;
  Timer? _cooldown;
  late bool _foreground;
  bool _active = false;
  int? _preparingVisit;
  Completer<void>? _pull;
  int _visit = 0;

  bool get _preparing => _preparingVisit == _visit;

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
    _cooldown?.cancel();
    _observedPlayability?.changes.removeListener(_playabilityChanged);
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.removeBeforeApply(_proxyChanging);
    _finishPull();
    super.dispose();
  }

  bool _refreshUnverified(_DiscoverySession session) {
    final stale = _recordings.entries.where((entry) => entry.value
        .any((song) => !session.playability.isKnownPlayable(song.toVideo())));
    final previous = _refreshGenres.length;
    _refreshGenres.addAll(stale.map((entry) => entry.key));
    return previous != _refreshGenres.length;
  }

  void _playabilityChanged() {
    final session = _session;
    if (session != null &&
        _active &&
        _same(session) &&
        (_refreshUnverified(session) ||
            (_deferredProof.isNotEmpty &&
                !session.playability.waitingForSelectedPlayback))) {
      setState(() {});
    }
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

  Future<void> refresh({bool failedOnly = false}) {
    if (!_active || _cooldown != null) {
      return Future.value();
    }
    final pull = _pull;
    if (pull != null) return pull.future;
    final next = _pull = Completer<void>();
    setState(() {
      if (!failedOnly) _recentGenres.clear();
      if (!_preparing) {
        _refreshGenres.addAll(failedOnly ? _failedGenres : _previewGenres);
      }
    });
    return next.future;
  }

  void _finishPull() {
    _pull?.complete();
    _pull = null;
  }

  bool _needsGenre(String genre) =>
      _refreshGenres.contains(genre) ||
      (_deferredProof.contains(genre) &&
          _session?.playability.waitingForSelectedPlayback == false) ||
      (!_recordings.containsKey(genre) && !_failedGenres.contains(genre));

  void _prepare(_DiscoverySession session) {
    if (!_active || _cooldown != null) {
      _finishPull();
      return;
    }
    if (_preparing || (!widget.selected && !widget.preload)) return;
    final genre = _previewGenres.where(_needsGenre).firstOrNull;
    if (genre == null) {
      _finishPull();
      return;
    }
    final visit = _visit;
    bool current() => visit == _visit && _same(session) && _visible;
    var stopped = false;
    void stopBatch(InvidiousServiceError error) {
      if (!current() || !musicDiscoveryMustStop(error)) return;
      stopped = true;
      if (error.localRetryAfterFor(session.musicServer?.url) case final delay?
          when delay > Duration.zero) {
        _cooldown?.cancel();
        _retryAt = DateTime.now().add(delay);
        _cooldown = Timer(delay, () {
          if (mounted) {
            setState(() {
              _cooldown = null;
              _retryAt = null;
            });
          }
        });
      }
      _failedGenres.addAll(_previewGenres.where(_needsGenre));
      _refreshGenres.clear();
    }

    _preparingVisit = visit;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!current()) return;
        _deferredProof.remove(genre);
        // A cached genre is a portable metadata preview. It can render during
        // a slower catalog refresh once its exact current route is verified.
        if (_recordings[genre] case final cached? when cached.isNotEmpty) {
          final verified = await session.playability.filter(cached,
              toVideo: (track) => track.toVideo(), isCurrent: current);
          if (!current()) return;
          if (verified.isNotEmpty) setState(() {});
        }
        final songs = await musicCatalogService.getGenreSongs(genre,
            isCurrent: current, onInstanceFailure: stopBatch);
        final verified = await session.playability.filter(songs,
            toVideo: (track) => track.toVideo(), isCurrent: current);
        if (!current()) return;
        final playable = session.playability.individualGenreSongs(verified);
        if (songs.isNotEmpty &&
            playable.isEmpty &&
            session.playability.waitingForSelectedPlayback) {
          _deferredProof.add(genre);
        }
        if (!stopped || playable.isNotEmpty) {
          _failedGenres.remove(genre);
          final wasPortable = _portableGenres.remove(genre);
          if (wasPortable ||
              playable.isNotEmpty ||
              _recordings[genre]?.isNotEmpty != true) {
            _recordings[genre] = playable;
          }
          final cache = session.cache;
          if (cache != null) {
            if (playable.isNotEmpty) {
              unawaited(cache.writeGenre(genre, playable, isCurrent: current));
            } else if (wasPortable) {
              unawaited(cache.clearGenre(genre, isCurrent: current));
            }
          }
        }
      } catch (error) {
        if (!current()) return;
        _failedGenres.add(genre);
        if (error is InvidiousServiceError) stopBatch(error);
      } finally {
        if (current()) _refreshGenres.remove(genre);
        if (mounted && _preparingVisit == visit) {
          setState(() => _preparingVisit = null);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SettingsCubit?>();
    final snapshot = _DiscoverySession(context.watch<AppCubit>().state);
    if (_session?.matches(snapshot) != true) {
      _visit++;
      if (_session?.sameConnection(snapshot) != true) {
        _cooldown?.cancel();
        _cooldown = null;
        _retryAt = null;
      }
      _session = snapshot;
      _recordings.clear();
      _recentGenres.clear();
      _portableGenres.clear();
      _failedGenres.clear();
      _refreshGenres.clear();
      _deferredProof.clear();
      _checkedCache.clear();
    }
    final session = _session!;
    final playability = session.eligible ? session.playability : null;
    if (!identical(_observedPlayability, playability)) {
      _observedPlayability?.changes.removeListener(_playabilityChanged);
      _observedPlayability = playability;
      playability?.changes.addListener(_playabilityChanged);
    }
    final active = session.eligible &&
        _visible &&
        (widget.selected || widget.preload || _preparing);
    if (active != _active) {
      _visit++;
      _active = active;
      if (active && _cooldown == null) {
        _failedGenres.removeWhere((genre) => !_recordings.containsKey(genre));
        _refreshUnverified(session);
      }
    }
    if (!session.eligible) {
      _finishPull();
      return const SizedBox.shrink();
    }
    final owner = session.database.forProfile(session.app.profileId);
    final preferences = MusicGenrePreferences.read(owner, musicExploreGenres);
    // The published list is one request on selection. Speculative searches
    // for those genres can exhaust the instance budget before a tap.
    _previewGenres = preferences.visible
        .take(_previewLimit)
        .where((genre) =>
            !musicCatalogService.hasGenreList(session.country, genre))
        .toList();
    if (active) {
      final cache = session.cache;
      for (final genre in _previewGenres.where(_checkedCache.add)) {
        final own = cache?.readOwnGenre(genre);
        final songs = own ?? cache?.readGenre(genre);
        if (songs == null) continue;
        if (own == null && songs.isNotEmpty) _portableGenres.add(genre);
        _recordings[genre] = session.playability.individualGenreSongs(songs);
        _refreshGenres.add(genre);
      }
    }
    _prepare(session);
    if (!widget.selected) return const SizedBox.shrink();
    final recommendations = session.genreRecommendations;
    return ListenableBuilder(
        listenable: session.genreChanges,
        builder: (context, _) {
          if (preferences.hasCustomOrder ||
              !recommendations.canPrioritizeMusicGenres) {
            return _tiles(context, session, recommendations, const []);
          }
          return FutureBuilder<List<String>>(
              key: ValueKey(recommendations),
              future: recommendations.preferredMusicGenres(),
              builder: (context, result) => _tiles(
                  context,
                  session,
                  recommendations,
                  result.connectionState == ConnectionState.done
                      ? result.data ?? const []
                      : const []));
        });
  }

  Widget _tiles(BuildContext context, _DiscoverySession session,
      RecommendationService recommendations, List<String> preferredGenres) {
    final locals = AppLocalizations.of(context)!;
    final owner = session.database.forProfile(session.app.profileId);
    final preferences = MusicGenrePreferences.read(
        owner,
        {
          ...preferredGenres.where(musicExploreGenres.contains),
          ...musicExploreGenres
        }.toList());
    final token = recommendations.generation(RecommendationDomain.music);
    bool current() =>
        _same(session) &&
        widget.selected &&
        token == recommendations.generation(RecommendationDomain.music);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: ActionChip(
            key: const ValueKey('music-explore-manage'),
            avatar: const Icon(Icons.tune, size: 18),
            label: Text(locals.musicManageGenres),
            onPressed: () {
              if (!current() || !_visible) return;
              MusicGenreEditor.open(context,
                  preferences: preferences,
                  label: (genre) => musicExploreGenreLabel(genre, locals),
                  onSave: (edited) async {
                    if (!current()) return;
                    await edited.save(owner);
                    if (current()) setState(() {});
                  });
            },
          ),
        ),
        if (_failedGenres.any(_previewGenres.contains))
          TextButton(
            key: const ValueKey('music-explore-retry'),
            onPressed: !_active || _preparing || _cooldown != null
                ? null
                : () => unawaited(refresh(failedOnly: true)),
            child: Text(locals.retry),
          ),
        LayoutBuilder(builder: (context, constraints) {
          final columns = constraints.maxWidth >= 760 ? 4 : 2;
          const gap = 12.0;
          final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final genre in preferences.visible)
                Builder(
                    key: ValueKey(genre),
                    builder: (tileContext) {
                      final index = musicExploreGenres.indexOf(genre);
                      final title = musicExploreGenreLabel(genre, locals);
                      return SizedBox(
                        width: width,
                        child: Material(
                          color: theme.colorScheme.surfaceContainerHigh,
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
                              if (!current() || !_visible) return;
                              session.openGenre(context, genre, current);
                            },
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 48),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(title,
                                      style: theme.textTheme.titleSmall),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }),
            ],
          );
        }),
      ],
    );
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
  final Widget? chartSliver;
  final List<Widget> children;

  const _DiscoveryScroll(
      {required this.storageKey,
      required this.controller,
      required this.chartSliver,
      required this.children});

  @override
  Widget build(BuildContext context) {
    final horizontal =
        musicDiscoveryHorizontalPadding(MediaQuery.sizeOf(context).width);
    final padding = EdgeInsets.fromLTRB(horizontal, 8, horizontal, 32);
    final key = PageStorageKey(storageKey);
    const physics =
        MusicListScrollPhysics(parent: AlwaysScrollableScrollPhysics());
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1440),
        child: chartSliver == null && !isTv
            ? SingleChildScrollView(
                key: key,
                controller: controller,
                primary: false,
                physics: physics,
                padding: padding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              )
            : CustomScrollView(
                key: key,
                controller: controller,
                primary: false,
                physics: physics,
                slivers: [
                  SliverPadding(
                    padding: padding,
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        for (final child in children)
                          if (identical(child, chartSliver))
                            child
                          else
                            SliverToBoxAdapter(child: child),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _MusicHomePodcasts extends StatefulWidget {
  const _MusicHomePodcasts({super.key});

  @override
  State<_MusicHomePodcasts> createState() => _MusicHomePodcastsState();
}

class _MusicHomePodcastsState extends State<_MusicHomePodcasts> {
  static const _pageSize = 5;
  int _visibleCount = _pageSize;

  @override
  Widget build(BuildContext context) => RoutedPodcastEpisodes(
        video: false,
        builder: (context, entries) {
          if (entries.isEmpty) return const SizedBox.shrink();
          final locals = AppLocalizations.of(context)!;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SectionHeading(title: locals.podcasts),
              for (final entry in entries.take(_visibleCount))
                PodcastFeedEpisodeTile(
                    key: ValueKey((entry.feed.id, entry.episode.id)),
                    entry: entry),
              if (entries.length > _visibleCount)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => setState(() => _visibleCount += _pageSize),
                    child: Text(locals.loadMore),
                  ),
                ),
            ],
          );
        },
      );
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
  final bool phone;
  final MusicHomeFilter? filter;
  final _DiscoverySession session;
  final List<String> artists;
  final bool preload;
  final ValueChanged<bool> onChartSettled;
  final Widget Function(Widget? fresh) builder;
  final MusicChartProviders? chartProviders;

  const _FreshSelection(
      {super.key,
      required this.phone,
      required this.session,
      required this.artists,
      required this.filter,
      required this.preload,
      this.chartProviders,
      required this.builder,
      required this.onChartSettled});

  @override
  State<_FreshSelection> createState() => _FreshSelectionState();
}

class _FreshSelectionState extends State<_FreshSelection>
    with WidgetsBindingObserver {
  static const _shelfSize = 6;
  final _chartSelection = MusicChartSelection();
  final _header = GlobalKey();
  final _sourceFocus = {
    if (isTv)
      for (final source in MusicChartProvider.values) source: FocusNode(),
  };
  FocusNode? get _selectedSourceFocus => _sourceFocus[_chartProvider];
  final _defaultChartProviders = MusicChartProviders();
  MusicChartProviders get _chartProviders =>
      widget.chartProviders ?? _defaultChartProviders;
  final _releases = <String, List<MusicCollection>>{};
  final _checkedReleaseCache = <String>{};
  final _loadedReleases = <String>{};
  List<MusicTrack>? _chartSnapshot;
  List<MusicTrack> get _chartTracks => _chartSnapshot ?? const [];
  bool _partialChartTracks = false;
  List<MusicChartEntry> _providerChart = const [];
  MusicChartGenreIndex? _genreIndex;
  MusicChartGenreIndex? _storeIndex;
  bool _storePrepared = false;
  bool _storeLoading = false;
  bool _refreshStore = false;
  final _supplementRevision = ValueNotifier(0);
  bool Function()? _fullChartVisible;
  List<MusicChartEntry>? _classifiedChart;
  late MusicChartPreferences _chartPreferences;
  Future<void> _preferencesWrite = Future.value();
  int _preferencesRevision = 0;
  int _genreRevision = 0;
  bool _genreLoading = false;
  bool _genreFailed = false;
  bool _scheduled = false;
  bool _loading = false;
  Future<void>? _request;
  bool _prepared = false;
  bool _allReleasesFailed = false;
  bool _chartPrepared = false;
  bool _retryChartOnVisit = false;
  bool _checkedChartCache = false;
  ValueListenable<int>? _chartAccess;
  bool _chartScheduled = false;
  Future<void>? _chartRequest;
  int _chartGeneration = 0;
  Object? _chartFailure;
  Timer? _chartCooldown;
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
    _chartPreferences = _chartDefaults(MusicChartPreferences.read(_chartOwner));
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(_FreshSelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.session.matches(oldWidget.session)) {
      _cancel();
      _cancelChart();
      _chartProviders.clearCache();
      _releases.clear();
      _checkedReleaseCache.clear();
      _loadedReleases.clear();
      _chartSnapshot = null;
      _providerChart = const [];
      _resetGenreClassification();
      if (!identical(widget.session.database, oldWidget.session.database) ||
          widget.session.app.profileId != oldWidget.session.app.profileId) {
        _preferencesRevision++;
        _chartPreferences =
            _chartDefaults(MusicChartPreferences.read(_chartOwner));
      }
      _chartPrepared = false;
      _retryChartOnVisit = false;
      _checkedChartCache = false;
      _chartAccess?.removeListener(_chartAccessChanged);
      _chartAccess = null;
      _chartFailure = null;
      _failure = null;
      if (!widget.session.sameConnection(oldWidget.session)) {
        _cooldown?.cancel();
        _cooldown = null;
        _chartCooldown?.cancel();
        _chartCooldown = null;
      }
    } else if (widget.filter != oldWidget.filter ||
        !listEquals(widget.artists, oldWidget.artists)) {
      if (oldWidget.filter != widget.filter) {
        if (widget.filter != MusicHomeFilter.charts) _endChartVisit();
        if (oldWidget.filter == MusicHomeFilter.charts &&
            _chartFailure != null) {
          _retryChartOnVisit = true;
        }
        final chartError = _chartFailure;
        final failedPreload = chartError != null &&
            _chartTracks.isEmpty &&
            _chartCooldown == null &&
            !musicDiscoveryMustStop(chartError) &&
            isMusicBrowseConnectionFailure(chartError);
        if (widget.filter == MusicHomeFilter.charts &&
            (_retryChartOnVisit || failedPreload)) {
          _retryChartOnVisit = false;
          _chartPrepared = false;
        }
      }
      _cancel();
      _releases.removeWhere((id, _) => !widget.artists.contains(id));
      _checkedReleaseCache.retainAll(widget.artists);
      _loadedReleases.retainAll(widget.artists);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    setState(() {
      _foreground = foreground;
      if (!foreground) {
        if (_loading) _cancel();
        if (_chartScheduled || _chartRequest != null) _cancelChart();
        _suspendGenreRequests();
      }
    });
    if (_fullChartVisible != null) _supplementRevision.value++;
  }

  @override
  void dispose() {
    for (final node in _sourceFocus.values) {
      node.dispose();
    }
    _cooldown?.cancel();
    _chartCooldown?.cancel();
    _chartProviders.clearCache();
    _chartAccess?.removeListener(_chartAccessChanged);
    _preferencesRevision++;
    _genreRevision++;
    _supplementRevision.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _cancel() {
    _generation++;
    _scheduled = false;
    _loading = false;
    _prepared = false;
  }

  bool _current(_DiscoverySession session) => _visible && _sameScope(session);

  bool _sameScope(_DiscoverySession session) =>
      mounted &&
      session.eligible &&
      session.matches(_DiscoverySession(context.read<AppCubit>().state));

  void _chooseChartTracks(List<MusicTrack> tracks, {bool partial = false}) {
    final unique = <String, MusicTrack>{};
    for (final track in tracks) {
      unique.putIfAbsent(track.videoId, () => track);
    }
    _chartSnapshot = unique.values.toList();
    _partialChartTracks = partial;
    _classifyChart();
  }

  void _classifyChart() {
    final genre = _chartPreferences.genres[_chartProvider];
    _classifiedChart = genre == null
        ? null
        : _genreIndex?.matchingRows(_rankedChart, genre,
            matchingIdentity: _chartProvider == MusicChartProvider.youtubeMusic
                ? stockChartRecordingIdentity
                : null);
  }

  Map<String, String> get _catalogGenres =>
      musicCatalogService.genreChartsForMarket(widget.session.country);

  MusicChart get _chart {
    if (_chartProvider == MusicChartProvider.youtubeMusic) {
      final preferred = _chartPreferences.genres[_chartProvider];
      final id = _catalogGenres[preferred];
      if (id != null) {
        return (
          countryCode: widget.session.country,
          playlistId: id,
          type: MusicChartType.musicVideos,
        );
      }
    }
    return musicCharts
            .where((chart) => chart.countryCode == widget.session.country)
            .firstOrNull ??
        musicCharts.first;
  }

  IDbClient get _chartOwner =>
      widget.session.database.forProfile(widget.session.app.profileId);

  MusicChartProvider get _chartProvider => _chartPreferences.provider;

  RankedMusicChartProvider? get _provider =>
      _chartProviders.forProvider(_chartProvider);

  String? get _chartMarket {
    if (_chartProvider == MusicChartProvider.youtubeMusic) {
      return _chart.countryCode ?? MusicChartPreferences.globalMarket;
    }
    final source = _provider;
    return source == null
        ? null
        : _chartPreferences.marketFor(source, widget.session.country);
  }

  bool get _chartCoolingDown =>
      _chartProvider == MusicChartProvider.youtubeMusic &&
      _chartCooldown != null;

  bool get _wantsChart =>
      _visible &&
      (widget.filter == MusicHomeFilter.charts ||
          _chartProvider == MusicChartProvider.youtubeMusic &&
              widget.filter != null &&
              (widget.preload || _chartRequest != null));

  int _stockChartRank(int index, MusicTrack track) {
    final order = track.playlistIndex;
    return (order != null && order >= 0 ? order : index) + 1;
  }

  List<MusicChartEntry> get _rankedChart =>
      _chartProvider == MusicChartProvider.youtubeMusic
          ? [
              for (final (index, track) in _chartTracks.indexed)
                MusicChartEntry(
                    id: track.videoId,
                    title: track.title,
                    artist: track.artists.join(', '),
                    rank: _stockChartRank(index, track),
                    durationSeconds: track.durationSeconds,
                    album: track.albumTitle),
            ]
          : _providerChart;

  // YouTube publishes genres as separate playlists, never as row tags.
  Iterable<String> get _nativeGenres =>
      _chartProvider == MusicChartProvider.youtubeMusic
          ? const []
          : _providerChart.expand((entry) => entry.genres);

  Iterable<String> get _publishedGenres {
    if (_chartProvider == MusicChartProvider.youtubeMusic) {
      return _catalogGenres.keys;
    }
    final source = _provider;
    final market = _chartMarket;
    return source is RankedMusicChartGenreProvider && market != null
        ? source.genresForMarket(market)
        : const {};
  }

  bool _isPublishedGenre(String? genre) => _publishedGenres.contains(genre);

  // A complete snapshot can already exclude sets, including its final row.
  bool _needsPublishedSupplement(int songs) =>
      _chartProvider == MusicChartProvider.youtubeMusic &&
      _chartPrepared &&
      _chartSnapshot != null &&
      !_partialChartTracks &&
      _chartFailure == null &&
      songs < musicChartMaximumLimit;

  bool get _emptyExternalChart =>
      _chartProvider != MusicChartProvider.youtubeMusic &&
      _providerChart.isEmpty &&
      _chartPrepared &&
      _chartRequest == null &&
      _chartFailure == null;

  String? get _appleGenreMarket {
    final market = _chartMarket;
    if (_chartProvider == MusicChartProvider.appleMusic ||
        _nativeGenres.isNotEmpty ||
        market == null) {
      return null;
    }
    return _chartProviders.appleGenreMarket(market,
        preferredMarket: widget.session.country);
  }

  // Only the picker needs a sorted list. Row callbacks can stop at a match.
  Iterable<String> get _availableGenres sync* {
    yield* _publishedGenres;
    yield* _nativeGenres;
    if (_appleGenreMarket != null) {
      yield* MusicChartProviders.appleGenreCategories;
    }
  }

  List<String> get _chartGenres {
    return _availableGenres.toSet().toList()
      ..sort((left, right) {
        if (left == 'pop') return -1;
        if (right == 'pop') return 1;
        return left.compareTo(right);
      });
  }

  String? get _chartGenre {
    final preferred = _chartPreferences.genres[_chartProvider];
    if (preferred == null || !_availableGenres.contains(preferred)) return null;
    return preferred;
  }

  bool _reopenSpotifyChart() {
    if (!widget.phone ||
        widget.filter != MusicHomeFilter.charts ||
        _chartProvider != MusicChartProvider.spotify) {
      return false;
    }
    setState(_endChartVisit);
    return true;
  }

  void _endChartVisit() {
    if (_chartProvider != MusicChartProvider.youtubeMusic) {
      _cancelChart();
      // Keep the preview, but let the registry check its expiry and
      // connection on the next visible visit.
      _chartPrepared = false;
    }
    if (_temporarySpotifyGenre(_chartPreferences)) {
      _chartPreferences = _chartPreferences.chooseGenre(null);
      _resetGenreClassification();
    } else {
      _suspendGenreRequests();
    }
    _storePrepared = false;
  }

  void _suspendGenreRequests() {
    if (_genreLoading) {
      _resetGenreClassification();
    } else if (_storeLoading) {
      // Retire the pending sales refresh without discarding this same chart's
      // last successful rows when the user returns to it.
      _genreRevision++;
      _storeLoading = false;
    }
  }

  void _resetGenreClassification() {
    _genreRevision++;
    _genreIndex = null;
    _storeIndex = null;
    _storePrepared = false;
    _storeLoading = false;
    _refreshStore = false;
    _classifiedChart = null;
    _genreLoading = false;
    _genreFailed = false;
  }

  // Spotify publishes one Top 50 per market. Phone genre filters apply
  // only while the listener is browsing that edition.
  bool _temporarySpotifyGenre(MusicChartPreferences preferences) =>
      widget.phone &&
      preferences.provider == MusicChartProvider.spotify &&
      preferences.genres.containsKey(MusicChartProvider.spotify);

  MusicChartPreferences _chartDefaults(MusicChartPreferences preferences) =>
      _temporarySpotifyGenre(preferences)
          ? preferences.chooseGenre(null)
          : preferences;

  void _setChartPreferences(MusicChartPreferences preferences,
      {required bool reload}) {
    if (!_current(widget.session) || widget.filter != MusicHomeFilter.charts) {
      return;
    }
    final owner = _chartOwner;
    final session = widget.session;
    final revision = ++_preferencesRevision;
    final saved = _chartDefaults(preferences);
    setState(() {
      _chartPreferences = reload ? saved : preferences;
      if (reload) {
        _cancelChart();
        _resetGenreClassification();
        _chartSnapshot = null;
        _providerChart = const [];
        _chartPrepared = false;
        _retryChartOnVisit = false;
        _checkedChartCache = false;
        _chartAccess?.removeListener(_chartAccessChanged);
        _chartAccess = null;
        _chartFailure = null;
      }
    });
    _preferencesWrite = _preferencesWrite.then((_) async {
      if (revision != _preferencesRevision || !_sameScope(session)) return;
      try {
        await saved.save(owner);
      } catch (_) {
        if (mounted && revision == _preferencesRevision && _current(session)) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(AppLocalizations.of(context)!.error)));
        }
      }
    });
  }

  Future<void> _chooseExternalMarket() async {
    final session = widget.session;
    final provider = _provider;
    final market = _chartMarket;
    if (provider == null || market == null || !_current(session)) return;
    final next = await showExternalChartMarketPicker(context,
        source: provider, current: market, browsingCountry: session.country);
    if (next == null ||
        next == market ||
        !_current(session) ||
        _chartProvider != provider.provider) {
      return;
    }
    _setChartPreferences(
        _chartPreferences.choose(provider.provider, market: next),
        reload: true);
  }

  void _chooseGenre(String? genre) {
    if (genre != null && !_availableGenres.contains(genre)) return;
    final previous = _chartGenre;
    if (genre == previous) return;
    final reload = _isPublishedGenre(previous) || _isPublishedGenre(genre);
    if (!reload) _resetGenreClassification();
    _setChartPreferences(_chartPreferences.chooseGenre(genre), reload: reload);
    if (!reload && genre != null) unawaited(_loadAppleGenres());
  }

  Future<void> _loadAppleGenres(
      {bool refresh = false, bool revisit = false}) async {
    final session = widget.session;
    final market = _appleGenreMarket;
    final genre = _chartGenre;
    final published = _isPublishedGenre(genre);
    final supplementOnly = published || _emptyExternalChart;
    if (market == null ||
        genre == null ||
        (published
            ? !_needsPublishedSupplement(session.playability
                .genreSingles(
                    session.genreRecommendations.eligibleMusic(_chartTracks))
                .length)
            : !supplementOnly && _rankedChart.isEmpty) ||
        !_sameScope(session) ||
        !_supplementVisible ||
        widget.filter != MusicHomeFilter.charts ||
        !refresh &&
            (_genreLoading ||
                _genreFailed ||
                !revisit && _genreIndex != null)) {
      return;
    }
    final revision = ++_genreRevision;
    // A picker can temporarily cover Top Charts. Let the request already
    // started for that chart finish while the picker is open.
    bool current() =>
        revision == _genreRevision &&
        widget.filter == MusicHomeFilter.charts &&
        _sameScope(session);
    setState(() {
      _genreLoading = true;
      _genreFailed = false;
    });
    if (_fullChartVisible != null) _supplementRevision.value++;
    try {
      await _chartProviders.loadAppleGenres(market,
          genre: genre,
          includeOverall: !supplementOnly,
          refresh: refresh,
          isCurrent: current, onResults: (index) {
        if (!current()) return;
        setState(() {
          _genreIndex = index;
          _classifyChart();
        });
        _supplementRevision.value++;
      });
    } catch (_) {
      if (current()) _genreFailed = true;
    } finally {
      if (current()) {
        setState(() => _genreLoading = false);
        _supplementRevision.value++;
      }
    }
  }

  void _cancelChart() {
    _chartGeneration++;
    _chartScheduled = false;
    _chartRequest = null;
  }

  void _chartAccessChanged() {
    if (!_sameScope(widget.session)) return;
    setState(() {
      _cancelChart();
      _chartPrepared = true;
      _chartSnapshot = null;
      _resetGenreClassification();
      _chartFailure = const MusicPlaylistAccessChanged();
    });
    if (widget.filter != null) widget.onChartSettled(true);
  }

  Future<void> refreshShelves() => widget.filter == MusicHomeFilter.charts
      ? _loadChart(refresh: true)
      : _loadReleases(refresh: true);

  Future<void> _loadChart({bool refresh = false}) {
    if (!_wantsChart || !_current(widget.session) || _chartCoolingDown) {
      return Future.value();
    }
    return _chartRequest ??= _fetchChart(_chart, refresh: refresh);
  }

  Future<void> _fetchChart(MusicChart chart, {required bool refresh}) async {
    final session = widget.session;
    final provider = _chartProvider;
    final external = provider != MusicChartProvider.youtubeMusic;
    final revisit = !refresh &&
        external &&
        (_providerChart.isNotEmpty || _genreIndex != null);
    final market = _chartMarket;
    final genre = _chartGenre;
    final deferGenreRefresh =
        external ? _providerChart.isEmpty : _isPublishedGenre(genre);
    final generation = _chartGeneration;
    final access = _chartAccess;
    final accessRevision = access?.value;
    bool current() =>
        generation == _chartGeneration && _wantsChart && _current(session);
    var published = false;
    var finished = false;
    void publishPartial(List<MusicTrack> tracks) {
      if (finished || !current()) return;
      // Keep a complete preview. Once this read supplies the preview, later
      // pages can also revoke ranks, including the last remaining song.
      if (!_partialChartTracks && _chartTracks.isNotEmpty) return;
      if (!published &&
          (tracks.isEmpty || tracks.length < _chartTracks.length)) {
        return;
      }
      published = true;
      setState(() => _chooseChartTracks(tracks, partial: true));
    }

    setState(() {
      if (!external) _chartFailure = null;
    });
    if (refresh) {
      if (_storeLoading) _genreRevision++;
      _storePrepared = false;
      _storeLoading = false;
      _refreshStore = true;
      if (!deferGenreRefresh) unawaited(_loadAppleGenres(refresh: true));
    }

    try {
      if (external) {
        final source = _provider;
        final entries = await Future.sync(() {
          if (source == null || market == null) {
            throw const MusicCatalogUnsupported();
          }
          return _chartProviders.fetchChart(provider, market,
              genre: _isPublishedGenre(genre) ? genre : null,
              refresh: refresh,
              isCurrent: current);
        });
        if (!current()) return;
        _chartFailure = null;
        final ranks = <int>{};
        _providerChart = [
          for (final entry
              in (entries.toList()
                ..sort((first, second) => first.rank.compareTo(second.rank))))
            if (entry.rank > 0 &&
                entry.title.trim().isNotEmpty &&
                entry.artist.trim().isNotEmpty &&
                ranks.add(entry.rank))
              entry,
        ].take(musicChartMaximumLimit).toList();
        _retryChartOnVisit = _providerChart.isEmpty;
        _classifyChart();
        return;
      }
      final tracks = await Future.sync(() => musicCatalogService.getChartSongs(
          chart.playlistId,
          isCurrent: current,
          onPartialResults: publishPartial));
      if (!current()) return;
      _chooseChartTracks(tracks);
      // Keep a successful empty result until the next explicit Charts visit.
      _retryChartOnVisit = _chartTracks.isEmpty;
      final cache = session.cache;
      if (cache != null) {
        unawaited(
            cache.writeChart(chart.playlistId, tracks, isCurrent: current));
      }
    } on MusicCatalogUnsupported catch (error) {
      // Older catalog implementations can still supply genre results.
      if (current() && provider != MusicChartProvider.youtubeMusic) {
        _chartFailure = error;
      }
    } on MusicPlaylistAccessChanged {
      await session.cache?.invalidateChart(chart.playlistId,
          isCurrent: () =>
              access?.value == accessRevision && _sameScope(session));
    } catch (error) {
      if (!current()) return;
      if (error is MusicChartIncomplete) publishPartial(error.tracks);
      if (external &&
          error is MusicChartUnavailable &&
          error.partial.length > _providerChart.length) {
        _providerChart = error.partial;
        _classifyChart();
      }
      _chartFailure = error;
      if (error is InvidiousServiceError && musicDiscoveryMustStop(error)) {
        final delay = error.localRetryAfterFor(session.musicServer?.url);
        if (delay != null && delay > Duration.zero) {
          _chartCooldown?.cancel();
          _chartCooldown = Timer(delay, () {
            if (mounted) setState(() => _chartCooldown = null);
          });
        }
      }
    } finally {
      finished = true;
      if (mounted && generation == _chartGeneration) {
        final settled = current();
        setState(() {
          _chartRequest = null;
          _chartPrepared = settled;
        });
        if (settled) {
          final error = _chartFailure;
          widget.onChartSettled(provider != MusicChartProvider.youtubeMusic ||
              error == null ||
              (!musicDiscoveryMustStop(error) &&
                  !isMusicBrowseConnectionFailure(error)));
          // Opted-in classification has its own cached publisher feeds.
          unawaited(_loadAppleGenres(
              refresh: deferGenreRefresh && refresh,
              revisit: revisit && error == null));
        }
      }
    }
  }

  Future<void> _loadReleases({bool refresh = false}) {
    if (!_current(widget.session)) return Future.value();
    if (_loading) return _request!;
    if (_cooldown != null) return Future.value();
    return _request = _fetchReleases(refresh: refresh);
  }

  // Null means unavailable, while a confirmed empty shelf retires cached albums.
  Future<List<MusicCollection>?> _releasePreview(
      String id, bool Function() current) async {
    final cursors = <String>{};
    String? cursor;
    var complete = true;
    // Match the artist view's three-page automatic search limit.
    while (current()) {
      final page = await musicCatalogService.getArtistReleases(id,
          continuation: cursor, isCurrent: current);
      if (page.releases.isNotEmpty) {
        return page.releases.take(_shelfSize).toList();
      }
      complete = complete && page.sourceSignature != null;
      cursor = page.continuation;
      if (cursor == null) {
        if (complete) return const [];
        if (cursors.isEmpty) return null;
        break;
      }
      if (cursors.length >= 2 || !cursors.add(cursor)) break;
    }
    if (!current()) return null;
    throw const MusicCatalogException('Incomplete artist releases.');
  }

  Future<void> _fetchReleases({required bool refresh}) async {
    final session = widget.session;
    final generation = _generation;
    final artists = widget.artists;
    var failures = 0;
    bool current() => generation == _generation && _current(session);
    setState(() {
      _loading = true;
      _failure = null;
      _allReleasesFailed = false;
    });

    try {
      for (final id in artists) {
        if (!current()) return;
        if (!refresh && _loadedReleases.contains(id)) continue;
        try {
          final releases = await _releasePreview(id, current);
          if (!current()) return;
          _loadedReleases.add(id);
          if (releases == null) continue;
          setState(() => _releases[id] = releases);
          final cache = session.cache;
          if (cache != null) {
            unawaited(releases.isEmpty
                ? cache.clearReleases(id, isCurrent: current)
                : cache.writeReleases(id, releases, isCurrent: current));
          }
        } on MusicCatalogUnsupported {
          continue;
        } catch (error) {
          if (!current()) return;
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
            return;
          }
          failures++;
        }
      }
      _allReleasesFailed = artists.isNotEmpty && failures == artists.length;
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
    final visible = _visible;
    final filter = widget.filter;
    if (!visible || filter == null) {
      if (_loading) _cancel();
      if (_chartScheduled || _chartRequest != null) _cancelChart();
    }
    if (filter == null) return widget.builder(null);
    if (_wantsChart) _prepareChart(session);
    if (filter == MusicHomeFilter.charts) {
      return widget.builder(_chartProvider != MusicChartProvider.youtubeMusic
          ? _buildChart(context, session)
          : ListenableBuilder(
              listenable: session.playability.changes,
              builder: (context, _) => _buildChart(context, session)));
    }
    return widget.builder(filter == MusicHomeFilter.forYou
        ? _buildReleases(context, session, visible)
        : null);
  }

  Widget _buildReleases(
      BuildContext context, _DiscoverySession session, bool visible) {
    if (visible) {
      final cache = session.cache;
      for (final id in widget.artists.where(_checkedReleaseCache.add)) {
        if (cache?.readReleases(id) case final releases?) {
          _releases.putIfAbsent(id, () => releases);
        }
      }
    }
    if (visible &&
        widget.preload &&
        !_prepared &&
        !_scheduled &&
        !_loading &&
        _cooldown == null) {
      _scheduled = true;
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation) return;
        _scheduled = false;
        _loadReleases();
      });
    }
    final releaseIds = <String>{};
    final releases = [
      for (var index = 0; index < _shelfSize; index++)
        for (final id in widget.artists)
          if (_releases[id]?.elementAtOrNull(index) case final release?
              when releaseIds.add(release.id))
            release,
    ].take(_shelfSize).toList();
    final locals = AppLocalizations.of(context)!;
    final refreshSelection =
        _loading || _cooldown != null ? null : refreshShelves;
    final loadingReleases = visible &&
        !_prepared &&
        (_scheduled || _loading) &&
        widget.artists.any((id) => !_releases.containsKey(id));
    if (releases.isEmpty && !loadingReleases) {
      if (_failure == null) {
        return const SizedBox.shrink();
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
              title: locals.musicSavedArtistReleases, action: refresh),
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
        if (_failure != null && !_loading)
          Text(locals.musicDiscoverRefreshFailed),
      ],
    );
  }

  void _prepareChart(_DiscoverySession session) {
    if (!_checkedChartCache &&
        _chartProvider == MusicChartProvider.youtubeMusic) {
      _checkedChartCache = true;
      final cache = session.cache;
      final chartId = _chart.playlistId;
      _chartAccess = cache?.chartAccess(chartId);
      _chartAccess?.addListener(_chartAccessChanged);
      if (cache?.readChart(chartId) case final tracks?) {
        _chooseChartTracks(tracks);
      }
    }
    if (_chartPrepared ||
        _chartScheduled ||
        _chartRequest != null ||
        _chartCoolingDown) {
      return;
    }
    _chartScheduled = true;
    final generation = _chartGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _chartGeneration) return;
      _chartScheduled = false;
      _loadChart();
    });
  }

  bool get _supplementVisible =>
      _foreground && (_visible || _fullChartVisible?.call() == true);

  Widget _buildChart(BuildContext context, _DiscoverySession session,
      {MusicChartSelection? fullSelection}) {
    final chart = _chart;
    final provider = _chartProvider;
    final market = _chartMarket;
    final genre = _chartGenre;
    final stock = provider == MusicChartProvider.youtubeMusic;
    final edition = market == null ? null : _provider?.editionLabel(market);
    final ranked = !stock || genre != null;
    final rankedRows = ranked ? _rankedChart : const <MusicChartEntry>[];
    final publishedGenre = _isPublishedGenre(genre);
    final recommendations = session.genreRecommendations;
    late final tracks = recommendations.eligibleMusic(
        session.playability.genreSingles(_chartTracks),
        limit: musicChartMaximumLimit);
    late final stockRanks = {
      for (final (index, track) in _chartTracks.indexed)
        track.videoId: _stockChartRank(index, track),
    };
    late final eligible = recommendations.eligibleMusic(_chartTracks);
    late final eligibleIds = eligible.map((track) => track.videoId).toSet();
    late final admittedById = {
      for (final track in session.playability.genreSingles(eligible))
        track.videoId: track,
    };
    final publishedGap = stock &&
        publishedGenre &&
        _needsPublishedSupplement(admittedById.length);
    final appleGenreMarket = genre == null || publishedGenre && !publishedGap
        ? null
        : _appleGenreMarket;
    final locals = AppLocalizations.of(context)!;
    final entries = (appleGenreMarket != null && !publishedGenre
            ? _classifiedChart ?? const <MusicChartEntry>[]
            : rankedRows)
        .where((entry) =>
            (genre == null || isGenreChartRecording(entry)) &&
            (!stock || admittedById.containsKey(entry.id)) &&
            (genre == null ||
                publishedGenre ||
                appleGenreMarket != null ||
                entry.genres.contains(genre)))
        .take(musicChartMaximumLimit)
        .toList(growable: false);
    final loading = _chartScheduled || _chartRequest != null;
    final refresh = loading || _chartCoolingDown ? null : refreshShelves;
    final failure = _chartFailure;
    final partialNotice = provider == MusicChartProvider.spotify &&
            genre == null &&
            failure != null &&
            entries.isNotEmpty &&
            entries.length < musicChartMaximumLimit
        ? locals.musicChartPartialSpotify
        : null;
    final sourceName = musicChartProviderLabel(provider);
    final marketName = musicChartCountryLabel(locals, market);
    final chartId = stock
        ? chart.playlistId
        : '${provider.name}:$market${publishedGenre ? ':$genre' : ''}';
    final chartTitle = switch ((stock, genre)) {
      (_, final String filter) => locals.musicChartFilteredTitle(
          musicChartGenreLabel(filter), sourceName),
      (false, _) => sourceName,
      _ => chart.countryCode == null
          ? locals.musicWorldwideChart
          : locals.musicRegionalChart,
    };
    final accessRevision = _chartAccess?.value;
    final generation = _chartGeneration;
    final genreRevision = _genreRevision;
    final preferencesRevision = _preferencesRevision;
    bool sameEdition() =>
        mounted &&
        widget.filter == MusicHomeFilter.charts &&
        generation == _chartGeneration &&
        preferencesRevision == _preferencesRevision &&
        _chartProvider == provider &&
        _chartMarket == market &&
        _chartGenre == genre &&
        _chartAccess?.value == accessRevision &&
        _sameScope(session);
    bool sameSource() =>
        _foreground && genreRevision == _genreRevision && sameEdition();
    bool current() => sameSource() && _visible;
    // Hidden preloads skip genre matching, and leaving Charts cancels it.
    // Resume only when this chart is visible and still needs a classification.
    final canSupplement =
        rankedRows.isNotEmpty || publishedGap || _emptyExternalChart;
    final resumeGenre = appleGenreMarket != null &&
        (!publishedGenre || !loading) &&
        _classifiedChart == null &&
        !_genreLoading &&
        !_genreFailed &&
        canSupplement &&
        _supplementVisible;
    if (resumeGenre) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (sameSource() && _supplementVisible) unawaited(_loadAppleGenres());
      });
    }
    late final recordings = {
      if (stock)
        for (final entry in entries)
          if (admittedById[entry.id] case final track?)
            track.videoId: track.toVideo(),
    };
    // Personal exclusions apply to matching Apple recordings. A tracklist
    // belongs to the specific YouTube upload that supplied it.
    final hidden = stock
        ? rankedRows.where((row) => !eligibleIds.contains(row.id))
        : const <MusicChartEntry>[];
    final additional = genre == null || appleGenreMarket == null
        ? const <MusicChartEntry>[]
        : _genreIndex?.additionalGenreRows(entries, genre,
                hidden: hidden,
                matchingIdentity: stock ? stockChartRecordingIdentity : null) ??
            const <MusicChartEntry>[];
    final apple = _chartProviders.forProvider(MusicChartProvider.appleMusic);
    final primaryApple =
        provider == MusicChartProvider.appleMusic && publishedGenre;
    final storefront = primaryApple ? market : appleGenreMarket;
    final storeSource = storefront != null && genre != null
        ? _chartProviders.appleStore?.storeFeed(storefront, genre)
        : null;
    final needsStore = genre != null &&
        storefront != null &&
        storeSource != null &&
        (primaryApple || _genreIndex?.hasPublishedGenre == true) &&
        (entries.isNotEmpty || additional.isNotEmpty) &&
        entries.length + additional.length < musicChartMaximumLimit;
    final startStore = needsStore &&
        !loading &&
        !_genreLoading &&
        failure == null &&
        !_genreFailed &&
        (!stock || !_partialChartTracks) &&
        !_storePrepared &&
        !_storeLoading &&
        widget.filter == MusicHomeFilter.charts &&
        _supplementVisible;
    if (startStore) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        bool storeCurrent() => sameSource() && _supplementVisible;
        if (!storeCurrent() ||
            _storeLoading ||
            _storePrepared ||
            _chartRequest != null ||
            _genreLoading) {
          return;
        }
        setState(() => _storeLoading = true);
        List<MusicChartEntry>? songs;
        try {
          songs = await _chartProviders.fetchChart(
              MusicChartProvider.appleMusic, storefront,
              genre: genre,
              storeSongs: true,
              refresh: _refreshStore,
              isCurrent: storeCurrent);
        } on MusicChartUnavailable {
          // A separate sales chart is optional. Keep all published songs.
        } on HttpRequestCancelled {
          return;
        } finally {
          if (mounted && sameSource()) {
            setState(() {
              _storeLoading = false;
              if (storeCurrent()) {
                _storePrepared = true;
                _refreshStore = false;
                if (songs != null) {
                  _storeIndex = MusicChartGenreIndex(const [], songs);
                }
              }
            });
            _supplementRevision.value++;
          }
        }
      });
    }
    final storeRows = needsStore
        ? _storeIndex?.storeAdditions(primaryApple ? const [] : entries,
                primaryApple ? entries : additional, genre,
                publishedIds: primaryApple
                    ? _providerChart.map((row) => row.id).nonNulls
                    : _genreIndex!.publishedIds,
                hidden: hidden,
                matchingIdentity: stock ? stockChartRecordingIdentity : null) ??
            const <MusicChartEntry>[]
        : const <MusicChartEntry>[];
    final selection = fullSelection ?? _chartSelection;
    final isCurrent = fullSelection == null ? current : sameSource;
    final rows = MusicRankedChartRows(
      key: ValueKey((chartId, genre, generation)),
      entries: entries,
      database: session.database,
      profileId: session.app.profileId,
      chartId: chartId,
      title: chartTitle,
      selection: selection,
      isCurrent: isCurrent,
      canDisplay: sameEdition,
      catalogRecordings: recordings,
      sliver: true,
    );
    MusicRankedChartRows supplement(
            String id, String title, List<MusicChartEntry> songs) =>
        MusicRankedChartRows(
          key: ValueKey((id, generation)),
          entries: songs,
          database: session.database,
          profileId: session.app.profileId,
          chartId: id,
          title: title,
          selection: selection,
          isCurrent: isCurrent,
          canDisplay: sameEdition,
          sliver: true,
        );
    final appleRows = additional.isEmpty
        ? null
        : supplement(
            '${MusicChartProvider.appleMusic.name}:$appleGenreMarket:$genre',
            musicChartProviderLabel(MusicChartProvider.appleMusic),
            additional);
    final storeSongs = storeRows.isEmpty
        ? null
        : supplement('itunes:$storefront:$genre', 'iTunes Store', storeRows);

    Widget catalogSongs(List<MusicTrack> tracks, String collectionId,
            {Map<String, int>? ranks,
            required bool Function(MusicTrack) available}) =>
        MusicDiscoverySongSelection(
          sliver: true,
          source: (
            session.database,
            session.app.profileId,
            session.app.sessionRevision,
            session.proxy,
            collectionId
          ),
          songs: [for (final track in tracks) track.toVideo()],
          isCurrent: isCurrent,
          builder: (context, selection) => SliverList.builder(
            key: ValueKey(
                ranks == null ? 'music-chart-discovery' : 'music-home-chart'),
            itemCount: tracks.length,
            itemBuilder: (context, index) {
              final track = tracks[index];
              final MusicCardOrigin cardOrigin = (
                surface: MusicCardSurface.chart,
                collectionId: collectionId,
                entryId: track.videoId,
              );
              Future<void> open() async {
                if (!isCurrent() ||
                    !available(track) ||
                    session.playability.isCollectionUpload(track.toVideo()) ||
                    recommendations.eligibleMusic([track]).isEmpty) {
                  return;
                }
                await _openSong(context, track.toVideo(), chartTitle,
                    cardOrigin: cardOrigin);
              }

              final selected = selection.selected(index);
              final select = selection.toggle(index);
              final actions = MusicLibraryActions(
                videos: [track.toVideo()],
                onPlay: open,
                onSelectSong: select,
              );
              final row = MusicTopChartTrack(
                key: ValueKey((collectionId, index, track.videoId)),
                track: track,
                rank: ranks?[track.videoId],
                canOpenArtists: widget.phone ? isCurrent : null,
                cardOrigin: cardOrigin,
                selected: selected,
                onSelect: select,
                onHold: selected == null
                    ? () => actions.openSongMenu(context)
                    : null,
                trailing: selected == null
                    ? actions
                    : MusicSongSelectButton(
                        selected: selected, onPressed: select),
                onOpen: open,
              );
              return MusicBrowsePreload(
                  song: track.toVideo(),
                  index: index,
                  occurrence: musicCardOccurrence(cardOrigin, track.title),
                  isCurrent: () => selected == null && isCurrent(),
                  child: row);
            },
          ),
        );

    final remaining = musicChartMaximumLimit -
        entries.length -
        additional.length -
        storeRows.length;
    final canFill = genre != null &&
        remaining > 0 &&
        musicExploreGenres.contains(genre) &&
        !loading &&
        !_genreLoading &&
        !resumeGenre &&
        !_storeLoading &&
        (!needsStore || _storePrepared || _genreFailed) &&
        failure == null &&
        !_chartCoolingDown &&
        (!stock || !_partialChartTracks) &&
        session.eligible;
    Widget? discovery;
    if (canFill) {
      final existingIds = <String>{
        if (stock) ..._chartTracks.map((track) => track.videoId)
      };
      final existingTitles = {
        for (final row in entries
            .followedBy(additional)
            .followedBy(storeRows)
            .followedBy(hidden))
          musicRecordingLabel(musicRecordingIdentity(row.title, row.artist).$1),
      };
      bool include(MusicTrack track) =>
          !existingIds.contains(track.videoId) &&
          !existingTitles.contains(musicRecordingLabel(
              musicRecordingIdentity(track.title, track.artists.join(', '))
                  .$1));
      final collectionId = '$chartId:discover:$genre';
      discovery = session.genreCollection(context, genre, sameSource,
          key: ValueKey(
              (collectionId, generation, genreRevision, accessRevision)),
          readChart: !stock || !publishedGenre,
          include: include,
          limit: remaining,
          builder: (context, songs, status) => SliverMainAxisGroup(slivers: [
                if (songs.isNotEmpty) ...[
                  SliverToBoxAdapter(
                      child: Padding(
                          padding:
                              const EdgeInsetsDirectional.fromSTEB(8, 14, 8, 6),
                          child: Semantics(
                              header: true,
                              child: Text(locals.musicHomeDiscover,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleSmall)))),
                  catalogSongs(songs, collectionId,
                      available: (track) =>
                          include(track) &&
                          MusicGenreCollection.canList(
                              track, session.playability)),
                ],
                if (status != null)
                  SliverToBoxAdapter(child: status)
                else if (songs.isEmpty && remaining == musicChartMaximumLimit)
                  SliverToBoxAdapter(child: Text(locals.musicNoResults)),
              ]));
    }
    if (fullSelection != null) {
      return MusicRankedChartPage(
        attribution: edition == null ? sourceName : '$sourceName · $edition',
        market: marketName,
        genre: genre,
        partialNotice: partialNotice,
        appleGenreMarket: appleGenreMarket == null
            ? null
            : musicChartCountryLabel(locals, appleGenreMarket),
        sourcePage: switch ((_provider, market, genre)) {
          (
            final RankedMusicChartGenreProvider source,
            final String market,
            final String genre
          )
              when publishedGenre =>
            source.genreSourcePage(market, genre),
          (final source?, final String market, _) => source.sourcePage(market),
          _ => null,
        },
        rows: rows,
        discovery: discovery,
        storeRows: storeSongs,
        storeSourcePage: storeSource,
        appleRows: appleRows,
        appleSourcePage: apple is RankedMusicChartGenreProvider &&
                appleGenreMarket != null &&
                genre != null
            ? apple.genreSourcePage(appleGenreMarket, genre)
            : null,
      );
    }
    Future<void> openRankedChart() async {
      if (!current()) return;
      final selection = MusicChartSelection();
      final route = MaterialPageRoute<void>(
          builder: (context) => ListenableBuilder(
              listenable: Listenable.merge(
                  [_supplementRevision, if (stock) session.genreChanges]),
              builder: (context, _) => sameEdition()
                  ? _buildChart(context, session, fullSelection: selection)
                  : Scaffold(
                      appBar: AppBar(title: Text(locals.musicTopCharts)))));
      bool visible() => route.isCurrent && sameEdition();
      _fullChartVisible = visible;
      try {
        await Navigator.of(context).push(route);
      } finally {
        if (identical(_fullChartVisible, visible)) _fullChartVisible = null;
      }
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
            child: MusicTopChartHeader(
          key: _header,
          compact: widget.phone,
          chart: stock ? chart : null,
          provider: provider,
          sourceFocusNodes: _sourceFocus,
          market: marketName,
          edition: edition,
          genre: genre,
          genres: _chartGenres,
          genreLoading: _genreLoading || _storeLoading,
          onChooseProvider: (source) => _setChartPreferences(
              _chartPreferences.choose(source),
              reload: true),
          onChooseChart:
              stock ? () => _openCharts(context) : _chooseExternalMarket,
          onChooseGenre: _chooseGenre,
          onOpenChart: ranked
              ? (entries.isEmpty && additional.isEmpty || loading
                  ? null
                  : openRankedChart)
              : () => _openCharts(context, chart: chart),
          onRefresh: refresh,
        )),
        if (_genreFailed && canSupplement && !loading)
          SliverToBoxAdapter(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(locals.musicChartGenreUnavailable),
                TextButton(
                  key: const ValueKey('music-chart-genre-retry'),
                  onPressed: () => _loadAppleGenres(refresh: true),
                  child: Text(locals.retry),
                ),
              ],
            ),
          ),
        if (ranked && entries.isNotEmpty) rows,
        for (final section in [appleRows, storeSongs].nonNulls) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(8, 14, 8, 6),
              child: Semantics(
                header: true,
                child: Text(
                    [
                      section.title,
                      if (storefront != null && storefront != market)
                        musicChartCountryLabel(locals, storefront),
                    ].join(' · '),
                    style: Theme.of(context).textTheme.titleSmall),
              ),
            ),
          ),
          section,
        ],
        if (!ranked && tracks.isNotEmpty)
          catalogSongs(tracks, chart.playlistId,
              ranks: stockRanks,
              available: (track) =>
                  _chartTracks.any((row) => row.videoId == track.videoId)),
        if (discovery != null) discovery,
        SliverToBoxAdapter(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (discovery == null &&
                entries.isEmpty &&
                additional.isEmpty &&
                storeRows.isEmpty &&
                (ranked || tracks.isEmpty))
              if (loading || _genreLoading || resumeGenre || _storeLoading)
                const _DiscoveryPlaceholder(
                  key: ValueKey('music-home-chart-loading'),
                  child: MusicTopChartLoading(),
                )
              else if (failure != null) ...[
                Text(locals.musicLoadError),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TextButton(
                      key: const ValueKey('music-home-fresh-retry'),
                      onPressed: refresh,
                      child: Text(locals.retry),
                    ),
                    if (isMusicBrowseConnectionFailure(failure))
                      const BrowseOfflineMusicButton(
                          key: ValueKey('music-home-fresh-browse-offline')),
                  ],
                ),
              ] else if (!_genreFailed || !canSupplement)
                Text(locals.musicNoResults),
            if (partialNotice != null)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(partialNotice),
                  TextButton(
                    key: const ValueKey('music-chart-retry-partial'),
                    onPressed: refresh,
                    child: Text(locals.retry),
                  ),
                ],
              )
            else if ((additional.isNotEmpty ||
                    (ranked ? entries.isNotEmpty : tracks.isNotEmpty)) &&
                failure != null &&
                !loading)
              Text(locals.musicDiscoverRefreshFailed),
          ],
        )),
      ],
    );
  }
}
