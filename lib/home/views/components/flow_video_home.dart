import 'dart:async';
import 'dart:convert';

import 'package:clipious/search/views/components/voice_search_field.dart';
import 'package:auto_route/auto_route.dart';
import 'package:freezed_annotation/freezed_annotation.dart'
    show DeepCollectionEquality;
import 'package:flutter/foundation.dart' show listEquals, mapEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../app/states/app.dart';
import '../../../content_filter/community_filter.dart';
import '../../../downloads/models/downloaded_video.dart';
import '../../../globals.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../music/services/music_library_service.dart';
import '../../../network/connectivity.dart';
import '../../../network/network_proxy.dart';
import '../../../player/states/player.dart' show PlayerCubit;
import '../../../playlists/models/playlist.dart' show localPlaylistsSetting;
import '../../../recommendations/candidate_sources.dart';
import '../../../recommendations/recommendation_refresh.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../recommendations/subscription_recommendations.dart';
import '../../../recommendations/subscription_revision.dart';
import '../../../recommendations/video_for_you_cache.dart';
import '../../../recommendations/views/recommendation_settings.dart';
import '../../../recommendations/views/recommendation_interests_editor.dart';
import '../../../router.dart';
import '../../../settings/models/db/server.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../../settings/states/settings.dart';
import '../../../subscription_management/services/subscription_account.dart';
import '../../../utils/interfaces/db.dart';
import '../../../utils/models/paginated_list.dart';
import '../../../utils/views/tv/components/tv_horizontal_item_list.dart';
import '../../../videos/views/tv/components/video_item.dart';
import '../../../videos/models/community_video_filter.dart';
import '../../../videos/models/db/history_video_cache.dart';
import '../../../videos/models/db/progress.dart';
import '../../../videos/models/dearrow.dart';
import '../../../videos/models/video.dart';
import '../../../videos/services/watch_history.dart';
import '../../../videos/views/components/community_browse.dart';
import '../../../videos/views/components/feed_video_branding.dart';
import '../../../videos/views/components/video_in_list.dart';
import '../../../videos/views/components/video_modal_sheet.dart';
import '../../../videos/views/components/recommendation_actions.dart';
import '../../models/db/home_layout.dart';
import '../../models/home_tabs_layout.dart';
import '../screens/home_tabs_editor.dart';
import 'active_tab_refresh.dart';
import 'offline_video_home_shelf.dart';

part 'for_you_warm_host.dart';

bool _playerCoversHome(PlayerCubit? player) =>
    player != null &&
    (player.state.isPip || (!player.state.isHidden && !player.state.isMini));

/// Flow's HomeScreen/HomeFeedGrid at 565d1f7 is the presentation reference.
/// This Flutter implementation retains Videre's local state and Invidious
/// provider. No upstream URL, extractor, image loader or asset is used.
class FlowVideoHome extends StatefulWidget {
  final bool active;
  final bool television;
  final List<Widget> leadingChips;
  final Widget? editAction;
  final Widget Function(Widget? continueWatching)? configuredFeed;
  final ValueChanged<List<RecommendationInterest>>? onEdit;
  final DateTime Function() clock;

  const FlowVideoHome(
      {super.key,
      this.active = true,
      this.television = false,
      this.leadingChips = const [],
      this.editAction,
      this.configuredFeed,
      this.clock = DateTime.now,
      this.onEdit});

  @override
  State<FlowVideoHome> createState() => _FlowVideoHomeState();
}

/// The compact, scrolling feed filter row used by both Home views.
class FlowHomeChipStrip extends StatelessWidget {
  final List<Widget> chips;
  final Widget? trailing;

  const FlowHomeChipStrip({super.key, required this.chips, this.trailing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        chipTheme: theme.chipTheme.copyWith(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          selectedColor: theme.colorScheme.surfaceContainerHighest,
          showCheckmark: true,
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 4),
            child: Row(children: [
              for (var i = 0; i < chips.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                chips[i],
              ],
            ]),
          ),
        ),
        if (trailing case final action?) action,
      ]),
    );
  }
}

/// Resume suggestions only use cached metadata; opening Home never resolves
/// missing history through a network endpoint.
List<Video> continuingVideos(IDbClient owner, {int limit = 12}) {
  final watched = WatchRepository.forDatabase(owner);
  final filters = owner.getAllFilters();
  return owner
      .getPlaybackHistory(PlaybackHistoryOrigin.video)
      .where((entry) {
        final progress = owner.getVideoPlaybackProgress(entry.videoId);
        return progress.isPartial &&
            watched?.isWatched(entry.videoId, progress: progress.progress) !=
                true &&
            !filters.any((filter) => filter.filterVideo(entry.toVideo()));
      })
      .take(limit)
      .map((entry) => entry.toVideo())
      .toList();
}

typedef _PreparedTab = ({
  List<Video> found,
  List<Video> ranked,
  Map<String, String> reasons,
  bool available,
});

typedef _TabRequest = ({String tab, List<String> queries});

String _requestKey(_TabRequest request) =>
    jsonEncode([request.tab, request.queries]);

class _FlowVideoHomeState extends State<FlowVideoHome>
    with WidgetsBindingObserver {
  late final String _profile = db.profileId;
  late final IDbClient _owner = db.forProfile(_profile);
  late final _forYouAdmission = _ForYouAdmission(_owner);
  _ForYouSeed? get _warmSeed {
    final seed =
        context.getInheritedWidgetOfExactType<_ForYouWarmScope>()?.seed;
    return seed?.current() == true ? seed : null;
  }

  late final RecommendationService _engine =
      RecommendationService.forProfile(db, _profile);
  late final AppCubit _app = context.read<AppCubit>();
  late final SettingsCubit _settings = context.read<SettingsCubit>();
  late HomeTabsLayout _layout = _settings.state.homeTabsLayout;
  late String? _selectedTab = _initialSelection(_layout);
  bool _feedsVisited = false;
  bool _topicLoaded = false;
  String? _manualQuery;
  String? _retryQuery;
  String? _lastRelatedSeedId;
  bool _catalogKnown = false;
  Video? _discoverySeed;
  bool _automaticDiscoveryAttempted = false;
  DateTime? _lastDiscovery;
  int _nextQuery = 0;
  Map<String, int> _pages = const {};
  final _preparedTabs = <String, _PreparedTab?>{};
  Object? _preparation;
  bool _preparationStopped = false;
  DateTime? _retryNotBefore;
  late String _region = _settings.state.country.code;
  late final int _session = _app.state.sessionRevision;
  late final RecommendationCandidates _sources =
      RecommendationCandidates(db, isCurrent: () => _sessionCurrent);
  RecommendationCandidates get _discovery => _warmSeed?.discovery ?? _sources;

  void _clearDiscovery() {
    _pages = const {};
    _sources.clearVideoDiscovery();
    _warmSeed?.discovery.clearVideoDiscovery();
  }

  late final _subscriptionSource = SubscriptionRecommendationSource(db);
  final ScrollController _scroll = ScrollController();
  final ScrollController _resumeScroll = ScrollController();
  final Set<Key> _impressionKeys = {};
  final Map<String, Timer> _visibleDwell = {};
  final Set<String> _seenInViewport = {};
  final Map<String, Video> _impressionBatch = {};
  Timer? _impressionFlush;
  bool _impressionSurface = false;
  bool _discoveryVisible = false;
  bool _tabActivated = false;
  late ({bool enabled, bool thumbnails}) _branding;
  bool _visibilityScheduled = false;
  int _viewportGeneration = 0;
  AppLifecycleState? _lifecycle;
  final Set<String> _historyRemovals = {};
  List<Video> _discovered = const [];
  Map<String, VideoDiscoverySubject> _discoveredSubjects = const {};
  List<Video> _interestVideos = const [];
  RecommendationInterest? _selectedInterest;
  List<RecommendationInterest> _interests = const [];
  List<String> _discoveryQueries = const [];
  late int _tasteGeneration;
  late int _interestsRevision;
  late int _feedbackRevision;
  int _forYouFilterRevision = 0;
  (int, int) _forYouLocalRevision = (0, 0);
  (int, int) get _localRevision =>
      (playbackHistoryRevision.entries.value, _playlistRevision);
  int _playlistRevision = 0;
  late final StreamSubscription<String?> _playlistChanges;
  late final _library = MusicLibraryService.forProfile(_owner, _profile);
  String? _playlistData;
  Set<String> _musicPlaylists = const {};
  Set<String> _forYouAdmittedIds = {};
  List<Video> _videos = [];
  List<Video> _pendingDiscovery = const [];
  final _boundBatches = Expando<((int, int), List<Video>)>();
  int _pendingDiscoveryRevision = -1;
  ({
    List<Video> videos,
    Map<String, String> reasons,
    bool available
  })? _lastForYou;
  Map<String, String> _followedChannels = const {};
  bool _subscriptionMembershipReady = false;
  bool _membershipComplete = false;
  bool Function()? _membershipReusable;
  Map<String, String> _reasons = {};
  bool _loading = false;
  bool _discovering = false;
  bool _available = false;
  bool _failed = false;
  int _revision = 0;
  int _subscriptionRevision = 0;
  bool _subscriptionRankWaiting = false;
  bool _appendForYouCards = false;
  bool _rebuildForYouOrder = false;
  late final StreamSubscription<AppState> _appChanges;
  late final StreamSubscription<SettingsState> _settingsChanges;
  StreamSubscription<bool>? _networkChanges;
  late final _downloadAdmissionChanges =
      Listenable.merge([_engine.changes, communityFilters.changes]);
  late AppState _previousAppState;
  bool? _online;
  bool _connectivityChecked = false;
  _ForYouSeed? _startupSeed;
  bool _refreshOnReconnect = false;
  bool _offlineShelfVisible = false;
  bool _keepOfflineShelf = false;

  bool get _current =>
      _sessionCurrent &&
      _selectedTab != null &&
      _selectedTab != HomeTabsLayout.yourFeeds;

  bool get _sessionCurrent {
    if (!mounted || !widget.active) {
      return false;
    }
    try {
      return db.profileId == _profile &&
          _app.state.profileId == _profile &&
          _app.state.sessionRevision == _session &&
          !_app.state.globalLoading &&
          !_app.state.sessionRecoveryRequired;
    } on Object {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = WidgetsBinding.instance.lifecycleState;
    _scroll.addListener(_scheduleVisibilityUpdate);
    _tasteGeneration = _engine.generation(RecommendationDomain.video);
    _interestsRevision = _engine.videoInterestsRevision;
    _feedbackRevision = _engine.videoFeedbackRevision;
    _engine.changes.addListener(_changed);
    playbackHistoryRevision.entries.addListener(_localChanged);
    _playlistData = _owner.getSettings(localPlaylistsSetting)?.value;
    if (_playlistData != null) _musicPlaylists = _library.localPlaylistIds;
    _playlistChanges = _owner
        .watchSetting(localPlaylistsSetting)
        .map((entry) => entry?.value)
        .listen(_playlistsChanged);
    _library.changes.addListener(_musicPlaylistsChanged);
    communityFilters.changes.addListener(_changed);
    recommendationSubscriptionRevision.addListener(_subscriptionsChanged);
    NetworkProxy.instance.addBeforeApply(_resetForProxy);
    _previousAppState = _app.state;
    _appChanges = _app.stream.listen(_appChanged);
    _settingsChanges = _settings.stream.listen(_layoutChanged);
    unawaited(_watchConnectivity().whenComplete(() {
      _connectivityChecked = true;
      if (mounted && _online == null) _reportInitialPage();
    }));
    _feedsVisited = _selectedTab == HomeTabsLayout.yourFeeds;
    if (_selectedTab == HomeTabsLayout.yourFeeds) {
      unawaited(_resolveTopicCatalog());
    } else {
      unawaited(_load());
    }
    unawaited(_warmSubscriptions());
  }

  Future<void> _watchConnectivity() async {
    final bool? initial;
    try {
      initial = await isNetworkConnected(requirePlugin: true);
    } on MissingPluginException {
      return;
    }
    if (!mounted) return;
    var receivedEvent = false;
    _networkChanges = networkConnectivityChanges.listen((online) {
      receivedEvent = true;
      _connectivityChanged(online);
    }, onError: (Object _) {});
    // Downloads may already be listening to the stream. It does not replay
    // its initial event to a late listener.
    final current = await isNetworkConnected();
    final snapshot = current ?? initial;
    if (!receivedEvent && snapshot != null) _connectivityChanged(snapshot);
  }

  void _connectivityChanged(bool online) {
    if (!mounted || _online == online) return;
    setState(() {
      _refreshOnReconnect = online && _online == false && _sessionCurrent;
      if (_refreshOnReconnect && _offlineShelfVisible) _keepOfflineShelf = true;
      _online = online;
      if (!online && _discovering) {
        _revision++;
        _discovering = false;
        _loading = false;
        _rebuildForYouOrder = false;
      }
    });
  }

  Future<void> _refreshFeed() async {
    if (!_current || _online == false) return;
    final reconnect = _refreshOnReconnect;
    if (reconnect) {
      setState(() {
        _refreshOnReconnect = false;
        _keepOfflineShelf = false;
        _offlineShelfVisible = false;
        if (_discovering) {
          _revision++;
          _loading = false;
          _discovering = false;
        }
      });
    }
    if (_selectedTab == HomeTabsLayout.forYou &&
        (reconnect || _membershipReusable?.call() == false)) {
      // Publish newly admitted local cards before optional discovery starts a
      // revision of its own. Its endpoint may fail after membership recovers.
      final membership = _warmSubscriptions(forceRefresh: true);
      // Switching shelves retires this read, even if For You is selected
      // again before it completes. Never forward a pull to the new shelf.
      final revision = _subscriptionRevision;
      await membership;
      if (!_current ||
          _selectedTab != HomeTabsLayout.forYou ||
          revision != _subscriptionRevision) {
        return;
      }
    }
    await _load(refresh: true);
  }

  bool _includeDownload(DownloadedVideo download) {
    final video = Video(
      videoId: download.videoId,
      title: download.title,
      author: download.author,
      authorId: channelIdFromAuthorUrl(download.authorUrl),
      authorUrl: download.authorUrl,
      lengthSeconds: download.lengthSeconds,
    );
    return _engine.eligibleVideos([video]).isNotEmpty;
  }

  List<String> get _availableTabIds => [
        HomeTabsLayout.forYou,
        if (widget.configuredFeed != null) HomeTabsLayout.yourFeeds,
        for (final interest in _interests) HomeTabsLayout.topicId(interest.id),
      ];

  String? _initialSelection(HomeTabsLayout layout) =>
      (layout.enabledOrder ?? HomeTabsLayout.fixedIds)
          .where((id) =>
              id != HomeTabsLayout.yourFeeds || widget.configuredFeed != null)
          .firstOrNull;

  Future<void> _resolveTopicCatalog() async {
    final order = _layout.enabledOrder;
    if (!_sessionCurrent ||
        order?.isEmpty == true ||
        (order != null && !order.any((id) => id.startsWith('topic:')))) {
      return;
    }
    final revision = _revision;
    final orderSnapshot = _layout.enabledOrder;
    final generation = _engine.generation(RecommendationDomain.video);
    bool valid() =>
        _sessionCurrent &&
        revision == _revision &&
        listEquals(orderSnapshot, _layout.enabledOrder) &&
        generation == _engine.generation(RecommendationDomain.video);
    final local =
        RecommendationCandidates(db, isCurrent: () => _sessionCurrent);
    final candidates = local.localVideos();
    final result = await _engine.rankVideos(candidates);
    if (!valid()) return;
    final previous = _selectedTab;
    final previousInterest = _selectedInterest;
    setState(() {
      _catalogKnown = true;
      _discoveryQueries = _canDiscoverInterests ? result.discoveryQueries : [];
      _discoverySeed = _discoveryQueries.isEmpty
          ? _nextRelatedSeed(candidates, publicOnly: true)
          : null;
      _interests = _canDiscoverInterests ? result.interests : [];
      final enabled = _layout.orderedIds(_availableTabIds);
      if (!enabled.contains(_selectedTab)) _selectedTab = enabled.firstOrNull;
      _feedsVisited |= _selectedTab == HomeTabsLayout.yourFeeds;
      _selectedInterest = _interests
          .where((value) => HomeTabsLayout.topicId(value.id) == _selectedTab)
          .firstOrNull;
    });
    if (previous != _selectedTab ||
        (previousInterest == null && _selectedInterest != null)) {
      _resetSelection();
      await _load();
      unawaited(_warmSubscriptions());
    }
  }

  void _layoutChanged(SettingsState settings) {
    if (_region != settings.country.code) {
      _region = settings.country.code;
      _resetConnection();
      if (_selectedTab == HomeTabsLayout.yourFeeds) {
        unawaited(_resolveTopicCatalog());
      } else {
        unawaited(_load());
        unawaited(_warmSubscriptions());
      }
    }
    final next = settings.homeTabsLayout;
    if (!mounted || next.encode() == _layout.encode()) return;
    final enabled = next.orderedIds([
      ..._availableTabIds,
      ...?next.enabledOrder?.where((id) => id.startsWith('topic:')),
    ]);
    final nextSelected =
        enabled.contains(_selectedTab) ? _selectedTab : enabled.firstOrNull;
    if (nextSelected == _selectedTab) {
      setState(() => _layout = next);
      if (next.enabledOrder?.any((id) =>
              id.startsWith('topic:') &&
              !_interests.any(
                  (interest) => HomeTabsLayout.topicId(interest.id) == id)) ??
          false) {
        unawaited(_resolveTopicCatalog());
      }
      return;
    }
    _clearImpressions();
    _revision++;
    _subscriptionRevision++;
    setState(() {
      _layout = next;
      _selectedTab = nextSelected;
      _selectedInterest = _interests
          .where((value) => HomeTabsLayout.topicId(value.id) == nextSelected)
          .firstOrNull;
      _resetSelection();
      _feedsVisited |= nextSelected == HomeTabsLayout.yourFeeds;
    });
    if (nextSelected == HomeTabsLayout.yourFeeds) {
      unawaited(_resolveTopicCatalog());
    } else {
      unawaited(_load());
      unawaited(_warmSubscriptions());
    }
  }

  void _resetSelection() {
    _offlineShelfVisible = false;
    _keepOfflineShelf = false;
    _appendForYouCards = false;
    _rebuildForYouOrder = false;
    _videos = [];
    _interestVideos = const [];
    _loading = false;
    _discovering = false;
    _failed = false;
    _topicLoaded = false;
  }

  void _retireUnusableMembership() {
    if (_membershipReusable?.call() != false) return;
    // A roster can expire well before a recommendation page. Admission hides
    // unverified channels until the new roster arrives, preserving the order.
    _followedChannels = const {};
    _subscriptionMembershipReady = false;
    _membershipComplete = false;
  }

  void _selectHomeTab(String id, {RecommendationInterest? interest}) {
    if (_selectedTab == id || (interest != null && !_canDiscoverInterests)) {
      return;
    }
    _retireUnusableMembership();
    final request = _tabRequests()[id];
    final prepared = request == null ? null : _readyTab(request);
    final lastForYou =
        id == HomeTabsLayout.forYou && _sessionCurrent ? _lastForYou : null;
    final needsCatalog = !_catalogKnown || _loading;
    _clearImpressions();
    _revision++;
    _subscriptionRevision++;
    setState(() {
      _selectedTab = id;
      _selectedInterest = interest;
      if (id == HomeTabsLayout.forYou) _automaticDiscoveryAttempted = false;
      _resetSelection();
      if (prepared != null) {
        _interestVideos = prepared.found;
        _videos = _stillInFeed(prepared.ranked);
        _reasons = prepared.reasons;
        _available = prepared.available;
        _topicLoaded = true;
      } else if (lastForYou != null) {
        _videos = _waitingForFollows
            ? lastForYou.videos
            : _stillInFeed(lastForYou.videos);
        _reasons = lastForYou.reasons;
        _available = lastForYou.available;
      }
      _feedsVisited |= id == HomeTabsLayout.yourFeeds;
    });
    if (prepared != null) return;
    if (lastForYou != null) {
      _changed(checkForYouFilters: true);
      unawaited(_warmSubscriptions());
    } else if (id == HomeTabsLayout.yourFeeds) {
      if (needsCatalog) unawaited(_resolveTopicCatalog());
    } else {
      unawaited(_load());
      unawaited(_warmSubscriptions());
    }
  }

  // The native catalog supplies at most four learned topics with bounded queries.
  Map<String, _TabRequest> _tabRequests() {
    if (!_catalogKnown || !_canDiscoverInterests) return {};
    final enabled = _layout.orderedIds(_availableTabIds);
    final topics = {
      for (final item in _interests) HomeTabsLayout.topicId(item.id): item
    };
    final requested = <String, _TabRequest>{};
    for (final id in enabled) {
      if (topics[id] case final item?) {
        if (!item.canPrefetch && _layout.enabledOrder?.contains(id) != true) {
          continue;
        }
        requested[id] = (tab: id, queries: item.queries);
      }
    }
    return requested;
  }

  _PreparedTab? _readyTab(_TabRequest request) {
    final batch = _preparedTabs[_requestKey(request)];
    if (batch == null) return null;
    return _engine.eligibleVideos(_boundBatch(batch.ranked), limit: 1).isEmpty
        ? null
        : batch;
  }

  _PreparedTab _snapshot(
      List<Video> found, RecommendationResult<Video> ranked) {
    final originals = {for (final video in found) video.videoId: video};
    return (
      found: found,
      ranked: ranked.available
          ? [
              for (final entry in ranked.items)
                if (originals[entry.item.videoId] case final video?) video,
            ]
          : found,
      reasons: {
        for (final item in ranked.items) item.item.videoId: item.reason
      },
      available: ranked.available,
    );
  }

  bool get _coolingDown => _retryNotBefore?.isAfter(DateTime.now()) == true;

  bool _instanceRejected(Object error) {
    if (error is! InvidiousServiceError || !error.blocksFurtherFeedRequests) {
      return false;
    }
    _preparationStopped = true;
    if (error.localRetryAfterFor(_app.state.server?.url) case final delay?
        when delay > Duration.zero) {
      _retryNotBefore = DateTime.now().add(delay);
    }
    return true;
  }

  // Resolve one advertised batch at a time. Candidate lookup caches overlapping
  // queries for this instance. Empty batches stay absent until an explicit
  // refresh or a new catalog/connection supplies different inputs.
  void _prepareTabs(Map<String, _TabRequest> requests) {
    if (!_catalogKnown) return;
    final keys = requests.values.map(_requestKey).toSet();
    _preparedTabs.removeWhere((key, _) => !keys.contains(key));
    if (!_discoveryVisible ||
        !_sessionCurrent ||
        _app.state.server == null ||
        _online == false ||
        _preparation != null ||
        _preparationStopped ||
        _coolingDown ||
        _loading ||
        _canAutomaticallyDiscover ||
        _selectedTab == null) {
      return;
    }
    final next = requests.values
        .where((request) =>
            request.tab != _selectedTab &&
            !_preparedTabs.containsKey(_requestKey(request)))
        .firstOrNull;
    if (next == null) return;
    final key = _requestKey(next);
    final token = _preparation = Object();
    final generation = _engine.generation(RecommendationDomain.video);
    bool current() =>
        identical(token, _preparation) &&
        _discoveryVisible &&
        _online != false &&
        _sessionCurrent &&
        _selectedTab != next.tab &&
        _engine.generation(RecommendationDomain.video) == generation &&
        _tabRequests().values.any((entry) => _requestKey(entry) == key);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!current()) return;
        final videos = await _discovery.discoverVideos(
            queries: next.queries, isCurrent: current);
        if (!current()) return;
        final found = _engine.eligibleVideos(_boundBatch(videos));
        if (found.isEmpty) {
          _preparedTabs[key] = null;
          return;
        }
        final ranked = await _engine.rankVideos(found,
            surface: 'home_topic', subscriptionChannels: _followedChannels);
        if (current()) {
          _preparedTabs[key] = _snapshot(videos, ranked);
        }
      } catch (error) {
        if (current() && !_instanceRejected(error)) _preparedTabs[key] = null;
      } finally {
        if (mounted && identical(token, _preparation)) {
          setState(() => _preparation = null);
        }
      }
    });
  }

  bool get _rankedViewport =>
      _lifecycle == AppLifecycleState.resumed &&
      _available &&
      _selectedInterest == null &&
      _tasteGeneration == _engine.generation(RecommendationDomain.video) &&
      _current;

  bool get _impressionsActive => _impressionSurface && _rankedViewport;

  void _playlistsChanged(String? data) {
    if (data == _playlistData) return;
    _playlistData = data;
    _musicPlaylists = data == null ? const {} : _library.localPlaylistIds;
    _playlistRevision++;
    _localChanged();
  }

  void _musicPlaylistsChanged() {
    if (_playlistData == null) return;
    final marked = _library.localPlaylistIds;
    if (setEquals(marked, _musicPlaylists)) return;
    _musicPlaylists = marked;
    _playlistRevision++;
    _localChanged();
  }

  void _localChanged() {
    // Progress keeps saving while Watch covers Home. Recheck the latest
    // history on reveal instead of scanning it on every playback tick.
    if (_discoveryVisible && !_playerCoversHome(context.read<PlayerCubit>())) {
      _changed();
    }
  }

  void _setDiscoveryVisible(bool discoveryVisible) {
    if (_discoveryVisible == discoveryVisible) return;
    _discoveryVisible = discoveryVisible;
    if (!discoveryVisible) {
      _automaticDiscoveryAttempted = false;
      _preparation = null;
      if (_discovering) {
        _revision++;
        _discovering = false;
        _loading = false;
        _rebuildForYouOrder = false;
      }
    } else if (!_coolingDown) {
      _preparationStopped = false;
    }
    if (discoveryVisible && _current && (!_tabActivated || _topicTab)) {
      // History can replace a public source without a revision notification.
      // Recheck displayed IDs before any card can request branding.
      _videos = _sources.bindWatchSources(_videos);
      if (_pendingDiscoveryRevision == _revision) {
        _boundBatches[_pendingDiscovery] = null;
      }
    }
    if (discoveryVisible &&
        !_tabActivated &&
        _selectedTab == HomeTabsLayout.forYou &&
        _lastForYou != null) {
      // Returning from a covering route needs a filter check. Tab activation
      // already checked before display in didUpdateWidget.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _discoveryVisible &&
            _selectedTab == HomeTabsLayout.forYou) {
          _changed(checkForYouFilters: true);
        }
      });
    }
    if (_topicTab && discoveryVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _discoveryVisible && _topicTab && !_loading) {
          _changed();
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted || state == _lifecycle) return;
    // Backgrounding can suspend frames before build observes the new state.
    if (state != AppLifecycleState.resumed) _setDiscoveryVisible(false);
    _clearImpressions();
    setState(() => _lifecycle = state);
  }

  void _clearImpressions() {
    _viewportGeneration++;
    _impressionFlush?.cancel();
    _impressionFlush = null;
    for (final dwell in _visibleDwell.values) {
      dwell.cancel();
    }
    _visibleDwell.clear();
    _seenInViewport.clear();
    _impressionBatch.clear();
    for (final key in _impressionKeys) {
      VisibilityDetectorController.instance.forget(key);
    }
    _impressionKeys.clear();
  }

  void _scheduleVisibilityUpdate() {
    if (_visibilityScheduled || !_impressionsActive) return;
    _visibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityScheduled = false;
      if (_impressionsActive) VisibilityDetectorController.instance.notifyNow();
    });
  }

  // A seen card can remain on a restored page without a new ranking reason.
  // Progressive previews have not yet joined the published page.
  bool _publishedCard(Video video) =>
      _videos.any((card) => card.videoId == video.videoId);

  // Flow ImpressionDwell.kt and HomeFeedBody.kt: half the card's height for
  // one uninterrupted second while the ranked Home viewport is active.
  Widget _observeFeedCard(Video video, Widget child) {
    final key = ValueKey((this, video.videoId));
    final observe = _impressionsActive &&
        _publishedCard(video) &&
        !video.filtered &&
        video.videoId.isNotEmpty;
    if (observe) _impressionKeys.add(key);
    return VisibilityDetector(
      key: key,
      onVisibilityChanged: observe
          ? (info) {
              final id = video.videoId;
              final halfVisible = info.size.height > 0 &&
                  info.visibleBounds.width > 0 &&
                  info.visibleBounds.height * 2 >= info.size.height;
              if (!_impressionsActive || !halfVisible) {
                _visibleDwell.remove(id)?.cancel();
                _seenInViewport.remove(id);
                _impressionBatch.remove(id);
                return;
              }
              if (_seenInViewport.contains(id)) return;
              _visibleDwell.putIfAbsent(
                  id,
                  () => Timer(const Duration(seconds: 1), () {
                        _visibleDwell.remove(id);
                        if (!_impressionsActive) return;
                        _seenInViewport.add(id);
                        _impressionBatch[id] = video;
                        _impressionFlush ??= Timer(
                            const Duration(milliseconds: 80),
                            _flushImpressions);
                      }));
            }
          : null,
      child: child,
    );
  }

  Map<String, Video> _mergeCards(
      Iterable<Video> first, Iterable<Video> additions) {
    final byId = {for (final video in first) video.videoId: video};
    for (final video in additions) {
      final current = byId[video.videoId];
      byId[video.videoId] = current == null
          ? video
          : RecommendationCandidates.preferWatchSource(current, video);
    }
    return byId;
  }

  List<Video> _boundBatch(List<Video> rows) {
    if (rows.isEmpty) return rows;
    final revision = _localRevision;
    final cached = _boundBatches[rows];
    if (cached != null && cached.$1 == revision) return cached.$2;
    final bound = _sources.bindWatchSources(rows);
    _boundBatches[rows] = (revision, bound);
    return bound;
  }

  Map<String, Video> _currentFeed({Set<String>? ids, List<Video>? found}) {
    final topic = _selectedInterest != null;
    final rows = found == null
        ? _sources.bindWatchSources(topic ? _interestVideos : _discovered)
        : _boundBatch(found);
    if (topic) return {for (final row in rows) row.videoId: row};
    final waiting = _waitingForFollows;
    return _mergeCards(waiting ? rows : rows.where(_canRecommend),
        _sources.localVideos(ids: ids, admit: waiting ? null : _canRecommend));
  }

  void _showPending(List<Video> rows, int revision) {
    _pendingDiscovery = rows;
    _pendingDiscoveryRevision = revision;
  }

  List<Video> _stillInFeed(List<Video> videos, {Map<String, Video>? current}) {
    if (videos.isEmpty) return videos;
    final byId = current ??
        _currentFeed(ids: videos.map((video) => video.videoId).toSet());
    return [
      for (final video in videos)
        if (byId[video.videoId] case final latest?) latest,
    ];
  }

  Set<String> _admittedIds(Iterable<Video> candidates,
          {bool recheck = false}) =>
      _engine
          .eligibleVideos(
              recheck ? candidates.where(_canRecommend) : candidates,
              limit: candidates.length)
          .map((video) => video.videoId)
          .toSet();

  void _flushImpressions() {
    _impressionFlush = null;
    if (!_impressionsActive) return;
    VisibilityDetectorController.instance.notifyNow();
    final videos =
        _impressionBatch.values.where(_publishedCard).toList(growable: false);
    _impressionBatch.clear();
    if (videos.isEmpty) return;
    final viewport = _viewportGeneration;
    unawaited(_engine.recordVideoImpressions(
      videos,
      expectedGeneration: _engine.generation(RecommendationDomain.video),
      isCurrent: () => _impressionsActive && viewport == _viewportGeneration,
    ));
  }

  void _retireSubscriptions() {
    _lastForYou = null;
    _subscriptionRevision++;
    _subscriptionRankWaiting = false;
    _appendForYouCards = false;
    _followedChannels = const {};
    _subscriptionMembershipReady = false;
    _membershipComplete = false;
    _membershipReusable = null;
  }

  void _subscriptionsChanged() {
    setState(() {
      _revision++;
      _discovering = false;
      _clearDiscovery();
      _retireSubscriptions();
    });
    if (_current) {
      unawaited(_load());
      unawaited(_warmSubscriptions(forceRefresh: true));
    }
  }

  void _appChanged(AppState next) {
    final previous = _previousAppState;
    _previousAppState = next;
    if (!mounted ||
        (previous.profileId == next.profileId &&
            previous.server == next.server &&
            previous.sessionRevision == next.sessionRevision &&
            previous.globalLoading == next.globalLoading &&
            previous.sessionRecoveryRequired == next.sessionRecoveryRequired)) {
      return;
    }
    if (previous.server != next.server ||
        previous.profileId != next.profileId) {
      _preparationStopped = false;
      _retryNotBefore = null;
    }
    _resetConnection();
    if (_selectedTab == HomeTabsLayout.yourFeeds) {
      unawaited(_resolveTopicCatalog());
    }
    if (!_current) return;
    unawaited(_load());
    unawaited(_warmSubscriptions());
  }

  Future<void> _resetForProxy() async {
    if (mounted) _resetConnection();
  }

  void _resetConnection() {
    _clearImpressions();
    setState(() {
      _revision++;
      _offlineShelfVisible = false;
      _keepOfflineShelf = false;
      _refreshOnReconnect = false;
      _loading = false;
      _discovering = false;
      _available = false;
      _rebuildForYouOrder = false;
      _topicLoaded = false;
      _manualQuery = null;
      _retryQuery = null;
      _lastRelatedSeedId = null;
      _failed = false;
      _selectedInterest = null;
      _interests = const [];
      _discoveryQueries = const [];
      _preparedTabs.clear();
      _catalogKnown = false;
      _discoverySeed = null;
      _automaticDiscoveryAttempted = false;
      _lastDiscovery = null;
      _nextQuery = 0;
      _preparation = null;
      _videos = [];
      _reasons = {};
      _discovered = const [];
      _discoveredSubjects = const {};
      _interestVideos = const [];
      _clearDiscovery();
      _retireSubscriptions();
    });
  }

  void _rememberPage() {
    final published = _warmSeed?.published;
    if (published == null) return;
    final refreshed = _lastDiscovery;
    if (refreshed == null || _manualQuery != null || !_canDiscoverInterests) {
      published.page = null;
      return;
    }
    published.page = (
      generation: _tasteGeneration,
      feedback: _feedbackRevision,
      refreshed: refreshed,
      nextQuery: _nextQuery,
      pages: _pages,
      lastSeed: _lastRelatedSeedId,
      order: _videos.map((v) => v.videoId).toList(),
      discovered: _discovered,
      subjects: _discoveredSubjects,
      reasons: _reasons,
      topics: _preparedTabs,
    );
  }

  VideoForYouCache? get _cache {
    final server = _app.state.server;
    final proxy = NetworkProxy.instance;
    if (server == null ||
        !_current ||
        !_membershipComplete ||
        _lifecycle != AppLifecycleState.resumed ||
        proxy.isChanging ||
        !_canDiscoverInterests) {
      return null;
    }
    return VideoForYouCache(_owner, server, _region, proxy.config);
  }

  void _savePublicPage(bool Function() requestCurrent) {
    final cache = _cache;
    if (cache == null || _manualQuery != null) return;
    final remote = {for (final row in _discovered) row.videoId: row};
    final visible = _engine.eligibleVideos(
        _videos.where((v) => v.canRoutePublicly && _canRecommend(v)),
        limit: _videos.length);
    final sourceRevision = _localRevision;
    final feedback = _feedbackRevision;
    unawaited(cache.save((
      refreshed: _lastDiscovery!,
      nextQuery: _nextQuery,
      pages: _pages,
      videos: [
        for (final row in visible)
          if (remote[row.videoId] case final preview?) preview,
      ],
    ),
        isCurrent: () =>
            requestCurrent() &&
            sourceRevision == _localRevision &&
            feedback == _engine.videoFeedbackRevision &&
            _membershipComplete &&
            _canDiscoverInterests));
  }

  void _restorePage() {
    if (_lastForYou != null ||
        _lastDiscovery != null ||
        !_canDiscoverInterests) {
      return;
    }
    final page = _warmSeed?.published.page;
    if (page == null) {
      final stored = _cache?.read(widget.clock());
      if (stored == null) return;
      final ids = stored.videos.map((video) => video.videoId).toSet();
      final current = _currentFeed(ids: ids, found: stored.videos);
      final eligible = _engine.eligibleVideos(current.values);
      if (eligible.isEmpty) return;
      _lastDiscovery = stored.refreshed;
      _nextQuery = stored.nextQuery;
      _pages = stored.pages;
      _discovered = stored.videos;
      _videos = eligible;
      _reasons = {};
      return;
    }
    if (page.generation != _tasteGeneration ||
        page.feedback != _engine.videoFeedbackRevision) {
      return;
    }
    _lastDiscovery = page.refreshed;
    _lastRelatedSeedId = page.lastSeed;
    _nextQuery = page.nextQuery;
    _pages = page.pages;
    _discovered = page.discovered;
    _discoveredSubjects = page.subjects;
    _preparedTabs.addAll(page.topics);
    final byId = _currentFeed(ids: page.order.toSet());
    _videos = _engine.eligibleVideos([
      for (final id in page.order)
        if (byId[id] case final video?) video
    ], limit: page.order.length);
    _reasons = page.reasons;
  }

  Future<void> _warmSubscriptions({bool forceRefresh = false}) async {
    if (!_current || _selectedTab != HomeTabsLayout.forYou) {
      return;
    }
    final revision = ++_subscriptionRevision;
    final generation = _engine.generation(RecommendationDomain.video);
    final server = _app.state.server;
    final proxy = NetworkProxy.instance.config;
    bool requestCurrent() =>
        _current &&
        revision == _subscriptionRevision &&
        generation == _engine.generation(RecommendationDomain.video) &&
        _app.state.server == server &&
        !NetworkProxy.instance.isChanging &&
        identical(proxy, NetworkProxy.instance.config);

    RecommendationMembership? membership;
    try {
      final seed = _warmSeed;
      if (seed != null) {
        membership = await seed.membership(force: forceRefresh);
      } else {
        await for (final batch in _subscriptionSource.warm(
            server: server,
            isCurrent: requestCurrent,
            includeUploads: false,
            forceRefresh: forceRefresh)) {
          membership = batch.membership;
        }
      }
    } catch (_) {
      // Local rows with no channel membership to check can still be shown.
    }
    if (!requestCurrent()) return;
    final channels = membership?.channels ?? const <String, String>{};
    final complete = membership?.complete ?? false;
    final changed = !mapEquals(channels, _followedChannels) ||
        _membershipComplete != complete ||
        !_subscriptionMembershipReady;
    _membershipReusable = membership?.reusable ?? () => false;
    if (!changed) return;
    setState(() {
      _followedChannels = channels;
      _subscriptionMembershipReady = true;
      _membershipComplete = complete;
      if (!forceRefresh) _restorePage();
    });
    _appendForYouCards = true;
    if (_discovering) {
      _subscriptionRankWaiting = true;
    } else {
      await _load();
    }
  }

  void _changed({bool checkForYouFilters = false}) {
    if (!_sessionCurrent) return;
    final generation = _engine.generation(RecommendationDomain.video);
    final generationChanged = generation != _tasteGeneration;
    final tasteChanged = generationChanged ||
        _interestsRevision != _engine.videoInterestsRevision;
    final feedbackChanged = _feedbackRevision != _engine.videoFeedbackRevision;
    if (feedbackChanged) {
      _lastForYou = null;
      _preparedTabs.clear();
      _preparation = null;
      _rebuildForYouOrder = true;
    }
    if (tasteChanged) {
      _clearImpressions();
      _revision++;
      _rebuildForYouOrder = true;
      _tasteGeneration = generation;
      _interestsRevision = _engine.videoInterestsRevision;
      _discovering = false;
      _topicLoaded = false;
      _manualQuery = null;
      _retryQuery = null;
      _lastRelatedSeedId = null;
      _failed = false;
      _selectedInterest = null;
      _interests = const [];
      _discoveryQueries = const [];
      _preparedTabs.clear();
      _catalogKnown = false;
      _discoverySeed = null;
      _automaticDiscoveryAttempted = false;
      _lastDiscovery = null;
      _nextQuery = 0;
      _preparation = null;
      _discovered = const [];
      _discoveredSubjects = const {};
      _interestVideos = const [];
      _clearDiscovery();
      if (generationChanged) {
        setState(() {
          _videos = _stillInFeed(_videos);
          _loading = false;
          _retireSubscriptions();
        });
      }
    }
    if (!_current) {
      // Resume-only and configured feeds still reflect local progress; they
      // do not need recommendation ranking or subscription warming.
      _feedbackRevision = _engine.videoFeedbackRevision;
      setState(() {});
      if (_selectedTab == HomeTabsLayout.yourFeeds &&
          (!_catalogKnown || tasteChanged || feedbackChanged)) {
        unawaited(_resolveTopicCatalog());
      }
      return;
    }
    if (_topicTab && !_discoveryVisible) {
      setState(() {});
      return;
    }
    if (tasteChanged) {
      if (!_subscriptionMembershipReady) unawaited(_warmSubscriptions());
    } else if (_discovering || _waitingForFollows) {
      // Apply immediate exclusions while the requested source is loading.
      setState(() {
        if (checkForYouFilters || _forYouLocalRevision != _localRevision) {
          _videos = _stillInFeed(_videos);
        }
      });
      return;
    } else if (!feedbackChanged &&
        _videos.isNotEmpty &&
        (!_topicTab || _topicLoaded)) {
      var added = false;
      var fillVacancies = false;
      Map<String, Video>? current;
      if (_selectedTab == HomeTabsLayout.forYou &&
          (checkForYouFilters ||
              _forYouFilterRevision != communityFilters.revision ||
              _forYouLocalRevision != _localRevision)) {
        final candidates = _currentFeed();
        final ids = _admittedIds(candidates.values);
        added = !_forYouAdmittedIds.containsAll(ids);
        final displayed = _videos.map((video) => video.videoId).toSet();
        if (ids.containsAll(displayed)) {
          current = candidates;
        } else {
          fillVacancies = ids.difference(displayed).isNotEmpty;
        }
        // Remove hidden IDs now. An added ID belongs to this snapshot only
        // after its rank is published, since leaving Home cancels that rank.
        _forYouAdmittedIds.retainAll(ids);
        _forYouFilterRevision = communityFilters.revision;
        _forYouLocalRevision = _localRevision;
      }
      // Progress, clicks and background sync update history and future ranks.
      // Keep the published order, dropping cards whose source was removed.
      setState(() {
        _videos = _stillInFeed(_videos, current: current);
        if (_selectedTab == HomeTabsLayout.forYou) {
          _lastForYou =
              (videos: _videos, reasons: _reasons, available: _available);
        }
      });
      if (_videos.isNotEmpty && !added && !fillVacancies) return;
      if (added || fillVacancies) _appendForYouCards = true;
    }
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant FlowVideoHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _retireUnusableMembership();
      _clearImpressions();
      _rebuildForYouOrder = false;
      _revision++;
      _loading = false;
      _discovering = false;
      _subscriptionRevision++;
      if (widget.active) {
        _tabActivated = true;
        final generation = _tasteGeneration;
        _changed(checkForYouFilters: true);
        if (generation == _tasteGeneration) unawaited(_warmSubscriptions());
      }
    }
  }

  bool get _topicTab => _selectedTab?.startsWith('topic:') ?? false;

  bool get _waitingForFollows =>
      _current &&
      _selectedTab == HomeTabsLayout.forYou &&
      !_subscriptionMembershipReady;

  bool _canRecommend(Video video) {
    if (_selectedTab != HomeTabsLayout.forYou) return true;
    return _forYouAdmission.allows(video, _followedChannels,
        membershipReady: _membershipComplete);
  }

  Video? _nextRelatedSeed(List<Video> local, {bool publicOnly = false}) {
    final eligible = _engine
        .eligibleVideos(local)
        .where((video) =>
            (!publicOnly || video.canRoutePublicly) &&
            RecommendationCandidates.canUseRelatedVideoSeed(
                video, _app.state.server))
        .toList();
    if (eligible.isEmpty) return null;
    final previous =
        eligible.indexWhere((video) => video.videoId == _lastRelatedSeedId);
    return eligible[(previous + 1) % eligible.length];
  }

  bool get _canDiscoverInterests =>
      _engine.canDiscoverInterests(RecommendationDomain.video);

  bool get _canAutomaticallyDiscover =>
      !_automaticDiscoveryAttempted &&
      recommendationsDue(_lastDiscovery, widget.clock()) &&
      _selectedTab == HomeTabsLayout.forYou &&
      _discoveryVisible &&
      _current &&
      _online == true &&
      !_keepOfflineShelf &&
      _app.state.server != null &&
      _subscriptionMembershipReady &&
      _catalogKnown &&
      (_discoveryQueries.isNotEmpty || _discoverySeed != null) &&
      !_loading &&
      !_failed &&
      !_coolingDown &&
      _canDiscoverInterests;

  void _reportInitialPage() {
    final waitingForSelection = _current &&
        (_loading ||
            _discovering ||
            _waitingForFollows ||
            (_online == null && !_connectivityChecked) ||
            _canAutomaticallyDiscover);
    _startupSeed?.waitingForPage(this,
        _discoveryVisible && (waitingForSelection || _preparation != null));
  }

  void _scheduleAutomaticDiscovery() {
    if (!_canAutomaticallyDiscover) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_canAutomaticallyDiscover) {
        unawaited(_load(refresh: true, automatic: true));
      }
    });
  }

  Future<void> _load(
      {bool refresh = false, bool automatic = false, String? search}) async {
    if (!_current || ((_topicTab || refresh) && !_discoveryVisible)) return;
    if (refresh && !_coolingDown && !_topicTab && !automatic) {
      _preparationStopped = false;
      _preparedTabs.removeWhere((_, batch) => batch == null);
    }
    final selected = _selectedInterest;
    if (selected == null && _topicTab) {
      await _resolveTopicCatalog();
      return;
    }
    final forYou = _selectedTab == HomeTabsLayout.forYou;
    if (forYou && _waitingForFollows) return;
    if (_discovering || (_failed && !refresh && selected != null)) {
      return;
    }
    late final local = _sources.localVideos();
    final allowInterests = _canDiscoverInterests;
    final availableQueries = allowInterests
        ? selected?.queries ?? _discoveryQueries
        : const <String>[];
    final rotate = automatic && _lastDiscovery != null && _videos.isNotEmpty;
    final rotation = _nextQuery;
    // Revisit one learned subject per stale visit. Explicit refresh still
    // requests the complete next page across the selected subjects.
    final queries = rotate && availableQueries.isNotEmpty
        ? [availableQueries[_nextQuery % availableQueries.length]]
        : availableQueries;
    final requestedQuery = search ?? _retryQuery;
    final seed = forYou && refresh && requestedQuery == null && queries.isEmpty
        ? _nextRelatedSeed(local, publicOnly: automatic)
        : null;
    if (automatic && queries.isEmpty && seed == null) {
      setState(() => _discoverySeed = null);
      return;
    }
    // A cold-start search remains useful until the profile supplies its own
    // queries or a related-video seed. Retry still targets the failed request.
    final query = forYou
        ? requestedQuery ??
            (queries.isEmpty && seed == null ? _manualQuery : null)
        : null;
    final recentIds =
        refresh && !automatic && search == null && _retryQuery == null
            ? _videos.map((v) => v.videoId).toSet()
            : const <String>{};
    final prepare = _online != false &&
        _app.state.server != null &&
        (selected != null
            ? allowInterests && (refresh || !_topicLoaded)
            : refresh && (query != null || queries.isNotEmpty || seed != null));
    if (prepare && _coolingDown) {
      setState(() {
        _failed = true;
        if (forYou) _retryQuery = query;
      });
      return;
    }
    if (forYou && refresh && !rotate) _rebuildForYouOrder = true;
    if (forYou &&
        !refresh &&
        _failed &&
        _pendingDiscoveryRevision == _revision) {
      _pendingDiscoveryRevision++;
    }
    final revision = ++_revision;
    final generation = _engine.generation(RecommendationDomain.video);
    bool requestCurrent() =>
        _current &&
        (!prepare || (_discoveryVisible && _online != false)) &&
        revision == _revision &&
        generation == _engine.generation(RecommendationDomain.video);
    setState(() {
      _loading = true;
      _discovering = prepare;
      if (refresh || !forYou) _failed = false;
    });
    try {
      final sourceRevision = _localRevision;
      final pages = {..._pages};
      final pageForYou = forYou && query == null;
      Map<String, VideoDiscoverySubject> freshSubjects = const {};
      final fresh = prepare
          ? await _discovery.discoverVideos(
              query: query,
              queries: queries,
              seed: seed,
              forceRefresh: refresh,
              restoredPage: pageForYou
                  ? (query) => _pages[VideoForYouCache.queryKey(query)]
                  : null,
              onNextPage: pageForYou
                  ? (query, page) {
                      final key = VideoForYouCache.queryKey(query);
                      pages.remove(key);
                      pages[key] = page > 1000 ? 1 : page;
                      if (pages.length > 12) pages.remove(pages.keys.first);
                    }
                  : null,
              admit: forYou ? _canRecommend : null,
              onSubjects:
                  forYou ? (subjects) => freshSubjects = subjects : null,
              retainPendingResults: forYou && _videos.isEmpty,
              onPartialResults: (videos) {
                if (rotate || !requestCurrent()) return;
                setState(() => _showPending(videos, revision));
              },
              isCurrent: requestCurrent)
          : null;
      if (!requestCurrent()) return;
      // An exhausted page leaves the last usable batch in the feed. A new
      // manual search must not present the previous query's results as a match.
      final found = fresh != null &&
              (forYou || _topicLoaded) &&
              (query == null || query == _manualQuery) &&
              _engine
                  .eligibleVideos(_boundBatch(fresh).where(_canRecommend),
                      limit: 1)
                  .isEmpty
          ? null
          : fresh;
      if (forYou && found != null && !rotate) {
        // Display admitted results as soon as the selected source responds.
        // They receive explanations and impressions after their rank arrives.
        setState(() => _showPending(found, revision));
      }
      // Keep the last accepted batch visible even if this fetch or ranking fails.
      // Explicit feedback or subscription changes can supersede a pending rank
      // without requiring a second request to the instance.
      late List<Video> candidates;
      late Set<String> admittedAtStart;
      late int feedbackRevision;
      late (int, int) rankLocalRevision;
      late RecommendationResult<Video> result;
      do {
        candidates = _currentFeed(found: found).values.toList();
        if (forYou) admittedAtStart = _admittedIds(candidates);
        rankLocalRevision = _localRevision;
        feedbackRevision = _engine.videoFeedbackRevision;
        _subscriptionRankWaiting = false;
        // A disk page has no stored explanations. Rank every restored card
        // once, then append without disturbing the original display order.
        final prefix = forYou &&
                _appendForYouCards &&
                !_rebuildForYouOrder &&
                _reasons.isNotEmpty
            ? _stillInFeed(_videos)
            : const <Video>[];
        final seed = forYou && !refresh && _discovered.isEmpty && prefix.isEmpty
            ? _warmSeed
            : null;
        result = await (seed?.rank(candidates, _followedChannels) ??
            _engine.rankVideos(candidates,
                surface: forYou ? 'home' : 'home_topic',
                recentIds: recentIds,
                discoverySubjects: forYou
                    ? (found == null ? _discoveredSubjects : freshSubjects)
                    : const {},
                homePrefix: prefix,
                subscriptionChannels: _followedChannels));
        if (!requestCurrent()) return;
      } while (_subscriptionRankWaiting ||
          feedbackRevision != _engine.videoFeedbackRevision ||
          (forYou &&
              rankLocalRevision != _localRevision &&
              !setEquals(admittedAtStart,
                  _admittedIds(_currentFeed(found: found).values))));
      setState(() {
        final keepPage = rotate && !_rebuildForYouOrder;
        final previous = keepPage
            ? _engine.eligibleVideos(_stillInFeed(_videos),
                limit: _videos.length)
            : const <Video>[];
        if (forYou && prepare) {
          _automaticDiscoveryAttempted = true;
          _lastDiscovery = widget.clock();
          _pages = pages;
          if (rotate) _nextQuery++;
          _manualQuery = query;
          _retryQuery = null;
          if (seed != null) _lastRelatedSeedId = seed.videoId;
        }
        if (found != null && !keepPage) {
          if (forYou) {
            _discoveredSubjects = freshSubjects;
            _discovered = found;
          } else {
            _interestVideos = found;
            _topicLoaded = true;
          }
        }
        _feedbackRevision = feedbackRevision;
        _available = result.available;
        _catalogKnown = true;
        _interests = _canDiscoverInterests ? result.interests : [];
        _discoveryQueries =
            _canDiscoverInterests ? result.discoveryQueries : [];
        if (forYou) {
          _discoverySeed = _discoveryQueries.isEmpty
              ? _nextRelatedSeed(local, publicOnly: true)
              : null;
        }
        var ranked = result.available
            ? result.items.map((entry) => entry.item).toList()
            : _engine.eligibleVideos(candidates);
        if (keepPage) {
          // A card omitted by a later native rank can simply have been seen.
          // Keep eligible cards in place and retain their discovery evidence.
          final incoming = ranked;
          ranked = stableRecommendations(
              previous: previous,
              incoming: incoming,
              id: (v) => v.videoId,
              limit: _videos.length,
              rotation: rotation,
              rotate: true);
          final ids = ranked.map((v) => v.videoId).toSet();
          for (final video in incoming) {
            if (ranked.length >= incoming.length) break;
            if (ids.add(video.videoId)) ranked.add(video);
          }
          final remote = {
            for (final video in [..._discovered, ...?found])
              if (ids.contains(video.videoId)) video.videoId: video,
          };
          _discovered = remote.values.toList();
          _discoveredSubjects = {..._discoveredSubjects, ...freshSubjects}
            ..removeWhere((id, _) => !remote.containsKey(id));
        }
        if (sourceRevision != _localRevision) {
          ranked = _stillInFeed(ranked);
        }
        final append = forYou && _appendForYouCards && !_rebuildForYouOrder;
        if (append && !keepPage) {
          final previous = _stillInFeed(_videos);
          final ids = previous.map((video) => video.videoId).toSet();
          _videos = [...previous, ...ranked.where((v) => ids.add(v.videoId))];
        } else {
          _videos = ranked;
        }
        final previousReasons = _reasons;
        _reasons = {
          if (append || keepPage)
            for (final video in _videos)
              if (previousReasons[video.videoId] case final reason?)
                video.videoId: reason,
          for (final entry in result.items) entry.item.videoId: entry.reason,
        };
        if (forYou) {
          _forYouAdmittedIds = keepPage
              ? _admittedIds(_currentFeed().values)
              : admittedAtStart
                  .intersection(_admittedIds(candidates, recheck: true));
          _forYouFilterRevision = communityFilters.revision;
          _forYouLocalRevision = _localRevision;
          _appendForYouCards = false;
          _rebuildForYouOrder = false;
          _lastForYou =
              (videos: _videos, reasons: _reasons, available: _available);
          _rememberPage();
        } else if (_topicLoaded) {
          _preparedTabs[_requestKey((tab: _selectedTab!, queries: queries))] =
              _interestVideos.isEmpty
                  ? null
                  : _snapshot(_interestVideos, result);
        }
        if (!_failed) {
          _pendingDiscovery = const [];
          _pendingDiscoveryRevision = -1;
        }
        _loading = false;
        _discovering = false;
      });
      if (prepare && pageForYou) _savePublicPage(requestCurrent);
    } catch (error) {
      if (!requestCurrent()) return;
      if (prepare) _instanceRejected(error);
      setState(() {
        if (forYou) {
          if (prepare) {
            _automaticDiscoveryAttempted = true;
            _retryQuery = query;
          }
          _appendForYouCards = false;
          _rebuildForYouOrder = false;
        }
        _failed = true;
        _loading = false;
        _discovering = false;
      });
      if (forYou && _subscriptionRankWaiting) {
        _subscriptionRankWaiting = false;
        await _load();
      }
    }
  }

  Future<void> _searchTopic() async {
    final generation = _engine.generation(RecommendationDomain.video);
    final server = _app.state.server;
    final locals = AppLocalizations.of(context)!;
    var query = '';
    final result = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (context) => AlertDialog(
        title: Text(locals.flowSearchTopic),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(locals.flowDiscoveryHint),
          const SizedBox(height: 16),
          VoiceSearchField(
            mode: VoiceSearchMode.online,
            fieldKey: const ValueKey('video-discovery-query'),
            onChanged: (value) => query = value,
            autofocus: true,
            maxLength: 120,
            decoration: InputDecoration(labelText: locals.flowSearchTopic),
            textInputAction: TextInputAction.search,
            onSubmitted: (value) {
              if (value.trim().isNotEmpty) Navigator.pop(context, value.trim());
            },
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(locals.cancel)),
          TextButton(
              onPressed: () {
                if (query.trim().isNotEmpty) {
                  Navigator.pop(context, query.trim());
                }
              },
              child: Text(locals.search)),
        ],
      ),
    );
    if (result == null) return;
    // Popping the dialog makes Home visible again on the next frame.
    await WidgetsBinding.instance.endOfFrame;
    if (_current &&
        _discoveryVisible &&
        _online != false &&
        _selectedTab == HomeTabsLayout.forYou &&
        _app.state.server == server &&
        generation == _engine.generation(RecommendationDomain.video)) {
      await _load(refresh: true, search: result);
    }
  }

  final _pendingRecommendationDismissals = <String>{};

  Future<void> _feedback(Video video, RecommendationFeedback feedback,
      {required int generation, required Server? source}) async {
    if (!_current ||
        generation != _engine.generation(RecommendationDomain.video) ||
        _app.state.server != source) {
      return;
    }
    final dismissing = feedback == RecommendationFeedback.notInterested;
    if (dismissing) {
      if (!_pendingRecommendationDismissals.add(video.videoId)) return;
      setState(() {});
    }
    try {
      await _engine.feedback(video, RecommendationDomain.video, feedback,
          expectedGeneration: generation);
    } catch (_) {
      if (mounted && _current) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(AppLocalizations.of(context)!.recommendationError)));
      }
    } finally {
      if (dismissing &&
          _pendingRecommendationDismissals.remove(video.videoId) &&
          mounted) {
        setState(() {});
      }
    }
  }

  @override
  void dispose() {
    _startupSeed?.waitingForPage(this, false);
    _impressionSurface = false;
    _clearImpressions();
    WidgetsBinding.instance.removeObserver(this);
    _revision++;
    _subscriptionRevision++;
    unawaited(_appChanges.cancel());
    unawaited(_settingsChanges.cancel());
    unawaited(_networkChanges?.cancel());
    _engine.changes.removeListener(_changed);
    playbackHistoryRevision.entries.removeListener(_localChanged);
    unawaited(_playlistChanges.cancel());
    _library.changes.removeListener(_musicPlaylistsChanged);
    communityFilters.changes.removeListener(_changed);
    recommendationSubscriptionRevision.removeListener(_subscriptionsChanged);
    NetworkProxy.instance.removeBeforeApply(_resetForProxy);
    _scroll.dispose();
    _resumeScroll.dispose();
    super.dispose();
  }

  Widget _status(BuildContext context, List<Video> videos, Widget? notice) {
    final locals = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final failed = _failed ||
        (_selectedTab == HomeTabsLayout.forYou &&
            _subscriptionMembershipReady &&
            !_membershipComplete);
    final showProgress = (_waitingForFollows && videos.isEmpty) ||
        (_loading && (_selectedTab != HomeTabsLayout.forYou || videos.isEmpty));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showProgress) const LinearProgressIndicator(minHeight: 2),
        if (!_available &&
            !_loading &&
            !_waitingForFollows &&
            videos.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(locals.flowRecommendationUnavailable, style: style),
          ),
        if (failed)
          TextButton.icon(
            onPressed: _loading || _online == false ? null : _refreshFeed,
            icon: const Icon(Icons.refresh),
            label: Text(locals.couldntFetchVideos),
          ),
        if (notice != null) notice,
        if (videos.isEmpty && !_loading && !failed && !showProgress)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
                _selectedInterest != null || _manualQuery != null
                    ? locals.nVideos(0)
                    : locals.flowRecommendationHint,
                style: style),
          ),
        if (_discovering)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 8),
            child: Text(locals.flowDiscoveryHint, style: style),
          ),
      ],
    );
  }

  Future<void> _removeFromHistory(String videoId) async {
    if (!_sessionCurrent || !_historyRemovals.add(videoId)) return;
    setState(() {});
    try {
      // Flow ContinueWatchingShelf.kt's close action calls
      // HomeViewModel.removeContinueWatchingEntry to delete local history.
      await _owner.deletePlaybackHistory(PlaybackHistoryOrigin.video, videoId);
      if (db.profileId == _profile) playbackHistoryRevision.value++;
    } catch (_) {
      if (mounted && _sessionCurrent) {
        final locals = AppLocalizations.of(context)!;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text(locals.flowRemoveFromHistoryError)));
      }
    } finally {
      _historyRemovals.remove(videoId);
      if (mounted) setState(() {});
    }
  }

  Widget _continueWatching(List<Video> continuing) {
    final locals = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 4, 0),
            child: Row(
              children: [
                const Icon(Icons.play_circle_fill, size: 23),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(locals.flowContinueWatching,
                      style: theme.textTheme.titleMedium),
                ),
                if (!widget.television)
                  IconButton(
                    tooltip: locals.history,
                    onPressed: () => context.router.push(
                        NavigationSectionRoute(source: HomeDataSource.history)),
                    icon: const Icon(Icons.chevron_right),
                  ),
              ],
            ),
          ),
          if (widget.television)
            TvHorizontalVideoList(
              key: ValueKey(continuing.map((video) => video.videoId).join(',')),
              paginatedVideoList: FixedItemList(continuing),
              autoFocusedIndex: -1,
            )
          else
            LayoutBuilder(builder: (context, constraints) {
              final width =
                  (constraints.maxWidth - 40).clamp(180.0, 350.0).toDouble();
              final scale = MediaQuery.textScalerOf(context);
              return SizedBox(
                height: width * 9 / 16 +
                    (scale.scale(14) * 2.5 + scale.scale(12) * 1.4 + 14)
                        .clamp(58.0, double.infinity),
                child: ListView.separated(
                  key: PageStorageKey('flow-resume-$_profile'),
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: continuing.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 10),
                  itemBuilder: (context, index) {
                    final video = continuing[index];
                    return SizedBox(
                      width: width,
                      child: VideoListItem(
                        key: ValueKey('resume-${video.videoId}'),
                        video: video,
                        layout: VideoCardLayout.continueWatching,
                        showCommunityLabels: true,
                        allowModalSheet: false,
                        resumeAction: IconButton(
                          tooltip: locals.flowRemoveFromHistory,
                          visualDensity: VisualDensity.standard,
                          constraints:
                              const BoxConstraints(minWidth: 48, minHeight: 48),
                          iconSize: 16,
                          color: theme.colorScheme.onSurfaceVariant,
                          onPressed: _historyRemovals.contains(video.videoId)
                              ? null
                              : () => _removeFromHistory(video.videoId),
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    );
                  },
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _withDeArrow(Video video, Widget Function(Video) card) {
    if (!_branding.enabled ||
        !video.canRoutePublicly ||
        video.filtered ||
        video.deArrowed ||
        !_sessionCurrent) {
      return card(video);
    }
    if (_discoveryVisible && _online != false) {
      return FeedVideoBranding(video: video, builder: card);
    }
    // An offline feed can still use previously saved community branding.
    final cached = DeArrow.cachedMetadata(_owner, video.videoId);
    return card(cached == null
        ? video
        : video.copyWith(
            title: cached.title ?? video.title,
            deArrowThumbnailUrl:
                _branding.thumbnails ? cached.url : video.deArrowThumbnailUrl));
  }

  Widget _phoneCard(Video video) => _observeFeedCard(
      video,
      _withDeArrow(
          video,
          (display) => VideoListItem(
                key: ValueKey('flow-video-${video.videoId}'),
                video: display,
                layout: VideoCardLayout.flowFeed,
                showCommunityLabels: true,
                showVideoModalSheet: (context, _) =>
                    _openRecommendationMenu(context, video, display),
              )));

  void _openRecommendationMenu(
      BuildContext context, Video video, Video display) {
    if (!_current) return;
    final generation = _tasteGeneration;
    final source = _app.state.server;
    final tab = _selectedTab;
    final ranked = _available && _reasons.containsKey(video.videoId);
    final reason = _reasons[video.videoId] ?? '';
    VideoModalSheet.showVideoModalSheet(
      context,
      display,
      isCurrent: () =>
          _current &&
          tab == _selectedTab &&
          generation == _tasteGeneration &&
          context.findAncestorWidgetOfExactType<VideoListItem>()?.video ==
              display,
      recommendationActions: (context) => VideoRecommendationActions(
        video: video,
        reason: reason,
        ranked: ranked,
        onFeedback: (feedback) {
          if (feedback == RecommendationFeedback.notInterested ||
              feedback == RecommendationFeedback.block) {
            Navigator.pop(context);
          }
          if (tab == _selectedTab) {
            unawaited(_feedback(video, feedback,
                generation: generation, source: source));
          }
        },
      ),
    );
  }

  Widget _grid(List<Video> videos,
      {required int columns, required double width}) {
    final inset = 12.0;
    final gap = 14.0;
    final cardWidth = (width - 2 * inset - (columns - 1) * gap) / columns;
    final scale = MediaQuery.textScalerOf(context);
    final height = cardWidth * 9 / 16 +
        (widget.television
            ? scale.scale(14) * 8 + 48
            : scale.scale(16) * 2.45 + scale.scale(12) * 1.5 + 32);
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      sliver: SliverGrid.builder(
        itemCount: videos.length,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap,
          mainAxisExtent: height,
        ),
        itemBuilder: (context, index) {
          final video = videos[index];
          if (!widget.television) return _phoneCard(video);
          final generation = _tasteGeneration;
          final source = _app.state.server;
          return _observeFeedCard(
              video,
              Column(
                key: ValueKey('flow-card-${video.videoId}'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _withDeArrow(
                        video,
                        (display) => TvVideoItem(
                              video: display,
                              autoFocus: false,
                              showCommunityLabels: true,
                            )),
                  ),
                  VideoRecommendationActions(
                    video: video,
                    reason: _reasons[video.videoId] ?? '',
                    ranked: _available && _reasons.containsKey(video.videoId),
                    onFeedback: (feedback) => _feedback(video, feedback,
                        generation: generation, source: source),
                  ),
                ],
              ));
        },
      ),
    );
  }

  Widget _phoneFeed(List<Video> videos, List<Video> continuing, double width,
      Widget? offlineShelf) {
    final columns = (width / 360).floor().clamp(1, 4);
    final firstRow = videos.take(columns).toList();
    final remainder = videos.skip(columns).toList();
    return SliverMainAxisGroup(slivers: [
      if (firstRow.isNotEmpty)
        if (columns == 1)
          // List and grid children already get a repaint boundary. Give the
          // standalone card its own layer so its detector sees it leave.
          SliverToBoxAdapter(
              child: RepaintBoundary(child: _phoneCard(firstRow.single)))
        else
          _grid(firstRow, columns: columns, width: width),
      if (continuing.isNotEmpty)
        SliverToBoxAdapter(child: _continueWatching(continuing)),
      if (offlineShelf case final shelf?) SliverToBoxAdapter(child: shelf),
      if (remainder.isNotEmpty)
        if (columns == 1)
          SliverList.builder(
            itemCount: remainder.length,
            itemBuilder: (context, index) => Padding(
              key: ValueKey(remainder[index].videoId),
              padding: const EdgeInsets.only(top: 10),
              child: _phoneCard(remainder[index]),
            ),
          )
        else
          _grid(remainder, columns: columns, width: width),
      const SliverToBoxAdapter(child: SizedBox(height: 24)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final routeVisible = ModalRoute.isCurrentOf(context) != false;
    _branding = context.select((SettingsCubit settings) => (
          enabled: settings.state.dearrow,
          thumbnails: settings.state.dearrowThumbnails,
        ));
    final (playerCoversHome, floatingVideo) =
        context.select((PlayerCubit player) {
      final state = player.state;
      return (_playerCoversHome(player), !state.isHidden && !state.isAudio);
    });
    final homeVisible = widget.active &&
        routeVisible &&
        TickerMode.of(context) &&
        !playerCoversHome;
    final discoveryVisible = homeVisible &&
        (_lifecycle == null || _lifecycle == AppLifecycleState.resumed);
    _setDiscoveryVisible(discoveryVisible);
    _tabActivated = false;
    // A floating video can cover individual cards while Home itself is visible.
    // Read the persisted consent when Home builds. Scroll and per-card
    // visibility callbacks only need to recheck the live session/generation.
    final surface = homeVisible &&
        !floatingVideo &&
        _rankedViewport &&
        _engine.learningEnabled(RecommendationDomain.video);
    if (_impressionSurface != surface) {
      _impressionSurface = surface;
      if (!surface) _clearImpressions();
    }
    _scheduleVisibilityUpdate();
    final locals = AppLocalizations.of(context)!;
    final text = Theme.of(context).textTheme;
    final continuing = _layout.continueWatching
        ? _engine.eligibleVideos(continuingVideos(_owner))
        : const <Video>[];
    final requests = _tabRequests();
    _prepareTabs(requests);
    final ready = {
      for (final request in requests.values)
        if (_readyTab(request) != null) request.tab,
    };
    final pinned = _layout.enabledOrder ?? const <String>[];
    final manualSearch = _selectedTab == HomeTabsLayout.forYou &&
        _catalogKnown &&
        _discoveryQueries.isEmpty &&
        _discoverySeed == null;
    final tabChips = <String, Widget>{
      HomeTabsLayout.forYou: ChoiceChip(
        key: const ValueKey('video-home-for-you'),
        label: Text(locals.flowForYou),
        selected: _selectedTab == HomeTabsLayout.forYou,
        onSelected: (_) => _selectHomeTab(HomeTabsLayout.forYou),
      ),
      if (widget.configuredFeed != null)
        HomeTabsLayout.yourFeeds: ChoiceChip(
          key: const ValueKey('video-home-your-feeds'),
          label: Text(locals.flowYourFeeds),
          selected: _selectedTab == HomeTabsLayout.yourFeeds,
          onSelected: (_) => _selectHomeTab(HomeTabsLayout.yourFeeds),
        ),
      for (final interest in _interests)
        if (_selectedInterest?.id == interest.id ||
            pinned.contains(HomeTabsLayout.topicId(interest.id)) ||
            ready.contains(HomeTabsLayout.topicId(interest.id)))
          HomeTabsLayout.topicId(interest.id): ChoiceChip(
            key: ValueKey('flow-interest-${interest.id}'),
            label: Text(interest.label,
                maxLines: 1, overflow: TextOverflow.ellipsis),
            selected: _selectedTab == HomeTabsLayout.topicId(interest.id),
            onSelected:
                _loading || !ready.contains(HomeTabsLayout.topicId(interest.id))
                    ? null
                    : (_) => _selectHomeTab(HomeTabsLayout.topicId(interest.id),
                        interest: interest),
          ),
    };
    final enabledIds = _layout.orderedIds(tabChips.keys);
    final chips = [
      for (final id in enabledIds) tabChips[id]!,
      if (_selectedTab == HomeTabsLayout.forYou)
        ActionChip(
          key: const ValueKey('video-home-edit-interests'),
          avatar: const Icon(Icons.tune, size: 18),
          label: Text(locals.recommendationInterests),
          onPressed: () => showRecommendationInterestsEditor(context,
              service: _engine, domain: RecommendationDomain.video),
        ),
    ];
    final editAction = widget.editAction ??
        IconButton(
          key: const ValueKey('home-tabs-edit'),
          autofocus: widget.television && enabledIds.isEmpty,
          icon: const Icon(Icons.edit, size: 20),
          tooltip: locals.homeTabs,
          onPressed: () {
            final interests =
                List<RecommendationInterest>.unmodifiable(_interests);
            if (widget.onEdit != null) {
              widget.onEdit!(interests);
            } else {
              Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => HomeTabsEditorScreen(
                      interests: interests,
                      includeYourFeeds: !widget.television)));
            }
          },
        );
    final strip = FlowHomeChipStrip(
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          editAction,
          if (_current &&
              (_refreshOnReconnect ||
                  widget.television ||
                  (_videos.isNotEmpty &&
                      _online != false &&
                      _app.state.server != null)))
            IconButton(
              key: ValueKey(widget.television
                  ? 'video-home-refresh'
                  : _refreshOnReconnect
                      ? 'video-home-refresh-online'
                      : 'video-home-refresh-shelf'),
              tooltip: _refreshOnReconnect
                  ? locals.flowHomeOnlineRefresh
                  : widget.television
                      ? locals.refresh
                      : locals.recommendationsRefreshShelf(
                          _selectedInterest?.label ?? locals.flowForYou),
              icon: const Icon(Icons.refresh),
              // Disabling a focused TV button sends D-pad focus to a neighbor.
              onPressed: _online == false || (_loading && !widget.television)
                  ? null
                  : () {
                      if (!_loading) unawaited(_refreshFeed());
                    },
            ),
        ]),
        chips: [
          ...widget.leadingChips,
          ...chips,
          if (manualSearch)
            ActionChip(
              key: const ValueKey('video-home-search-topic'),
              onPressed:
                  _loading || _online == false || _app.state.server == null
                      ? null
                      : _searchTopic,
              label: Text(locals.flowSearchTopic),
            ),
          if (enabledIds.isNotEmpty && !widget.television)
            IconButton(
              tooltip: locals.localRecommendations,
              onPressed: () => showRecommendationSettings(context),
              icon: const Icon(Icons.tune_rounded, size: 20),
            ),
        ]);
    // A published feed with later uploads can exceed one ranking batch.
    var readyVideos = _videos;
    if (_current && _selectedTab == HomeTabsLayout.forYou) {
      if (_lastForYou == null &&
          (_waitingForFollows || _loading) &&
          _videos.isEmpty) {
        readyVideos = _sources.localVideos(admit: _canRecommend);
      }
    }
    if (_current &&
        (_loading || _failed) &&
        _pendingDiscoveryRevision == _revision) {
      readyVideos = _mergeCards(readyVideos, _boundBatch(_pendingDiscovery))
          .values
          .toList();
    }
    final feedVideos = _engine.eligibleVideos(
        readyVideos.where((video) =>
            _canRecommend(video) &&
            !_pendingRecommendationDismissals.contains(video.videoId)),
        limit: readyVideos.length);
    final seed =
        context.dependOnInheritedWidgetOfExactType<_ForYouWarmScope>()?.seed;
    if (_startupSeed != seed) {
      _startupSeed?.waitingForPage(this, false);
      _startupSeed = seed;
    }
    _reportInitialPage();
    _scheduleAutomaticDiscovery();
    _offlineShelfVisible = _current &&
        (_keepOfflineShelf ||
            (_online == false &&
                feedVideos.isEmpty &&
                (!_loading || _discovering || _offlineShelfVisible)));
    final shelfTab = _selectedTab;
    final offlineShelf = _offlineShelfVisible
        ? OfflineVideoHomeShelf(
            key: ValueKey((shelfTab, _profile, _session)),
            owner: _owner,
            isCurrent: () =>
                _current &&
                _offlineShelfVisible &&
                _selectedTab == shelfTab &&
                !NetworkProxy.instance.isChanging,
            include: _includeDownload,
            admissionChanges: _downloadAdmissionChanges,
            online: _online == true,
            television: widget.television,
          )
        : null;
    final visibleFeed = offlineShelf == null ? feedVideos : const <Video>[];
    final feed = CommunityBrowse<Video>(
      items: visibleFeed,
      match: videoCommunityMatches,
      builder: (context, videos, notice) => RefreshIndicator(
        // On TV the focused chip is part of the scrolling header.
        key: widget.television
            ? null
            : PageStorageKey((_profile, _session, _selectedTab)),
        onRefresh: _refreshFeed,
        child: LayoutBuilder(builder: (context, constraints) {
          // Only viewport width affects the card layout. Sliver constraints
          // also change with the scroll offset.
          final width = constraints.maxWidth;
          return CustomScrollView(
            key: const PageStorageKey('flow-video-home'),
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (widget.television)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(
                            child: Text(locals.flowForYou,
                                style: text.headlineSmall
                                    ?.copyWith(fontWeight: FontWeight.w700)),
                          ),
                          IconButton(
                            autofocus: true,
                            tooltip: locals.settings,
                            onPressed: () =>
                                showRecommendationSettings(context),
                            icon: const Icon(Icons.tune_rounded),
                          ),
                          IconButton(
                            tooltip: locals.search,
                            onPressed: () =>
                                context.router.push(TvSearchRoute()),
                            icon: const Icon(Icons.search_rounded),
                          ),
                        ]),
                        if (chips.isNotEmpty) strip,
                        if (continuing.isNotEmpty)
                          _continueWatching(continuing),
                        if (offlineShelf == null)
                          _status(context, videos, notice),
                      ],
                    ),
                  ),
                )
              else if (offlineShelf == null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _status(context, videos, notice),
                  ),
                ),
              if (widget.television)
                if (offlineShelf != null)
                  SliverToBoxAdapter(child: offlineShelf)
                else
                  _grid(videos,
                      columns: (width / 360).floor().clamp(1, 4), width: width)
              else
                _phoneFeed(videos, continuing, width, offlineShelf),
            ],
          );
        }),
      ),
    );
    final selected = enabledIds.contains(_selectedTab);
    final resumeOnly = continuing.isEmpty
        ? const SizedBox.expand()
        : SingleChildScrollView(
            controller: _resumeScroll, child: _continueWatching(continuing));
    if (widget.television) {
      return selected
          ? feed
          : Column(children: [strip, Expanded(child: resumeOnly)]);
    }
    final showingFeed = selected && _selectedTab != HomeTabsLayout.yourFeeds;
    final home = Column(children: [
      strip,
      Expanded(
        child: IndexedStack(
          index: !selected
              ? 2
              : _selectedTab == HomeTabsLayout.yourFeeds
                  ? 1
                  : 0,
          children: [
            ExcludeFocus(
              excluding: !selected || _selectedTab == HomeTabsLayout.yourFeeds,
              child: TickerMode(
                enabled: selected && _selectedTab != HomeTabsLayout.yourFeeds,
                child: feed,
              ),
            ),
            ExcludeFocus(
              excluding: _selectedTab != HomeTabsLayout.yourFeeds,
              child: TickerMode(
                enabled: _selectedTab == HomeTabsLayout.yourFeeds,
                child: _feedsVisited && widget.configuredFeed != null
                    ? widget.configuredFeed!(continuing.isEmpty
                        ? null
                        : _continueWatching(continuing))
                    : const SizedBox.shrink(),
              ),
            ),
            resumeOnly,
          ],
        ),
      ),
    ]);
    return ActiveTabRefresh(
      scrollController: showingFeed
          ? _scroll
          : selected
              ? null
              : _resumeScroll,
      onRefresh: showingFeed ? _refreshFeed : null,
      child: home,
    );
  }
}
