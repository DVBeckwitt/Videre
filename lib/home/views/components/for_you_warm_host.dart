part of 'flow_video_home.dart';

/// Prepares only the first local page. The visible Home route owns discovery,
/// topic preparation, impressions and subsequent ranking changes.
class ForYouWarmHost extends StatefulWidget {
  const ForYouWarmHost({super.key, required this.child, this.enabled = true});

  final bool enabled;

  static Future<void>? initialPageOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_ForYouWarmScope>()
      ?.seed
      ?._initialPage
      .future;
  final Widget child;

  @override
  State<ForYouWarmHost> createState() => _ForYouWarmHostState();
}

class _ForYouWarmHostState extends State<ForYouWarmHost>
    with WidgetsBindingObserver {
  Object? _scope;
  Object? _connection;
  var _published = _PublishedForYou();
  int _epoch = 0;
  int _followRevision = recommendationSubscriptionRevision.value;
  _ForYouSeed? _seed;

  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    playbackHistoryRevision.entries.addListener(_sourcesChanged);
    communityFilters.changes.addListener(_sourcesChanged);
    NetworkProxy.instance.changes.addListener(_changed);
    recommendationSubscriptionRevision.addListener(_changed);
    SubscriptionAccount.revision.addListener(_changed);
  }

  void _changed() => setState(() => _epoch++);

  void _sourcesChanged() {
    final seed = _seed;
    if (seed != null && seed.current()) unawaited(seed.prepare());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _changed();

  @override
  void dispose() {
    _scope = null;
    _seed?.engine.changes.removeListener(_sourcesChanged);
    _seed = null;
    playbackHistoryRevision.entries.removeListener(_sourcesChanged);
    communityFilters.changes.removeListener(_sourcesChanged);
    NetworkProxy.instance.changes.removeListener(_changed);
    recommendationSubscriptionRevision.removeListener(_changed);
    SubscriptionAccount.revision.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppCubit>();
    final settings = context.watch<SettingsCubit>();
    final owner = db;
    final profile = owner.profileId;
    final api = service;
    final session = app.state.sessionRevision;
    final server = app.state.server;
    final region = settings.state.country.code;
    final account = SubscriptionAccount.currentSelection;
    final follows = recommendationSubscriptionRevision.value;
    final epoch = _epoch;
    final proxy = NetworkProxy.instance.changes.value;
    bool enabled() =>
        widget.enabled &&
        (settings.state.homeTabsLayout.enabledOrder
                ?.contains(HomeTabsLayout.forYou) ??
            true);
    bool admitted() =>
        mounted &&
        epoch == _epoch &&
        _foreground &&
        enabled() &&
        !app.isClosed &&
        !app.state.globalLoading &&
        !app.state.sessionRecoveryRequired &&
        identical(owner, db) &&
        owner.profileId == profile &&
        app.state.profileId == profile &&
        app.state.sessionRevision == session &&
        app.state.server == server &&
        identical(api, service) &&
        SubscriptionAccount.currentSelection == account &&
        settings.state.country.code == region &&
        recommendationSubscriptionRevision.value == follows &&
        !NetworkProxy.instance.isChanging &&
        NetworkProxy.instance.changes.value == proxy;
    final connection = (
      owner,
      profile,
      api,
      session,
      server,
      region,
      account,
      follows,
      proxy,
      enabled() &&
          !app.state.globalLoading &&
          !app.state.sessionRecoveryRequired
    );
    if (_connection != connection) {
      _connection = connection;
      _published = _PublishedForYou();
    }
    final (player, covered) = context
        .select((PlayerCubit? player) => (player, _playerCoversHome(player)));
    final scope = (epoch, connection, admitted(), player);
    if (scope != _scope) {
      _scope = scope;
      _seed?.engine.changes.removeListener(_sourcesChanged);
      _seed = null;
      if (admitted()) {
        final seed = _ForYouSeed(
            owner, server, () => _scope == scope && admitted(),
            player: player,
            published: _published,
            forceInitialMembership: _followRevision != follows);
        _followRevision = follows;
        _seed = seed;
        seed.engine.changes.addListener(_sourcesChanged);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (seed.current()) unawaited(seed.prepareFirstPage());
        });
      }
    } else if (!covered && _seed?._again == true) {
      // Keep the roster and page. Resume just one pending preparation.
      final seed = _seed!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (seed.current() && seed._again) unawaited(seed.prepare());
      });
    }
    return _ForYouWarmScope(seed: _seed, child: widget.child);
  }
}

class _ForYouWarmScope extends InheritedWidget {
  const _ForYouWarmScope({required this.seed, required super.child});
  final _ForYouSeed? seed;

  @override
  bool updateShouldNotify(_ForYouWarmScope oldWidget) => seed != oldWidget.seed;
}

/// The visible route owns discovery. A new route can reuse its last published
/// order, but must resolve local IDs and subscription membership again.
class _PublishedForYou {
  ({
    int generation,
    int feedback,
    DateTime refreshed,
    int nextQuery,
    Map<String, int> pages,
    String? lastSeed,
    List<String> order,
    List<Video> discovered,
    Map<String, VideoDiscoverySubject> subjects,
    Map<String, String> reasons,
    Map<String, _PreparedTab?> topics,
  })? page;
}

class _ForYouSeed {
  _ForYouSeed(this.owner, this.server, this.current,
      {required this.player,
      required this.forceInitialMembership,
      required this.published})
      : engine = RecommendationService.forProfile(owner, owner.profileId),
        admission = _ForYouAdmission(owner.forProfile(owner.profileId));

  final IDbClient owner;
  final PlayerCubit? player;
  final Server? server;
  final bool Function() current;
  final RecommendationService engine;
  final _PublishedForYou published;
  // Preserve the subject cursors on a remount so a pull still asks for the
  // next page. Each visible route supplies its own admission callback.
  late final discovery = RecommendationCandidates(owner, isCurrent: current);
  final _ForYouAdmission admission;
  Future<RecommendationMembership>? _membership;
  bool Function()? _canReuse;
  final bool forceInitialMembership;
  bool _preparing = false;
  bool _again = false;
  Object? _rankScope;
  List<Map<String, Object?>> _inputs = const [];
  Map<String, String> _roster = const {};
  Future<RecommendationResult<Video>>? _rank;
  DateTime? _rankedAt;

  Future<RecommendationMembership> membership({bool force = false}) {
    final existing = _membership;
    if (!force && existing != null && (_canReuse?.call() ?? true)) {
      return existing;
    }
    _canReuse = null;
    final request = _membership =
        _readMembership(force || (existing == null && forceInitialMembership));
    unawaited(request.then<void>((result) {
      if (!identical(request, _membership)) return;
      _canReuse = result.reusable;
      if (!result.reusable()) {
        _membership = null;
        _rank = null;
        _roster = const {};
        _inputs = const [];
      }
    }, onError: (Object _, StackTrace __) {
      if (identical(request, _membership)) _canReuse = () => false;
    }));
    return request;
  }

  Future<RecommendationMembership> _readMembership(bool force) async {
    await for (final batch in SubscriptionRecommendationSource(owner).warm(
        server: server,
        isCurrent: current,
        includeUploads: false,
        forceRefresh: force)) {
      return batch.membership;
    }
    return (
      channels: const <String, String>{},
      complete: false,
      reusable: () => false
    );
  }

  // A mounted Home route may follow its local first page with a live
  // discovery request. Hidden or disabled routes never hold up other tabs.
  final _initialPage = Completer<void>();
  final _waiting = <Object>{};
  bool _localReady = false;

  Future<void> prepareFirstPage() async {
    await prepare();
    _localReady = true;
    _checkReady();
  }

  void waitingForPage(Object view, bool waiting) {
    if (_initialPage.isCompleted) return;
    if (waiting) {
      _waiting.add(view);
    } else {
      _waiting.remove(view);
      _checkReady();
    }
  }

  void _checkReady() {
    if (_localReady && _waiting.isEmpty && !_initialPage.isCompleted) {
      _initialPage.complete();
    }
  }

  Future<void> prepare() async {
    // Retry a degraded or non-reusable signed-in read on visible intent.
    // History notifications alone should not keep probing an unhealthy server.
    if (_canReuse?.call() == false) return;
    _again = true;
    if (_preparing) return;
    _preparing = true;
    try {
      while (_again &&
          !_playerCoversHome(player) &&
          current() &&
          engine.learningEnabled(RecommendationDomain.video)) {
        _again = false;
        final generation = engine.generation(RecommendationDomain.video);
        final request = membership();
        final membershipResult = await request;
        // The player can expand before the host's next build.
        if (_playerCoversHome(player)) {
          _again = true;
          return;
        }
        final channels = membershipResult.channels;
        if (!current() ||
            !identical(request, _membership) ||
            engine.generation(RecommendationDomain.video) != generation ||
            !engine.learningEnabled(RecommendationDomain.video)) {
          continue;
        }
        final local = discovery.localVideos(
            admit: (video) => admission.allows(video, channels,
                membershipReady: membershipResult.complete));
        await rank(local, channels);
      }
    } on Object {
      // The route retries ordinary failures using its usual error handling.
    } finally {
      _preparing = false;
    }
  }

  Future<RecommendationResult<Video>> rank(
      List<Video> candidates, Map<String, String> roster) async {
    if (_canReuse?.call() == false) {
      return engine.rankVideos(candidates, subscriptionChannels: roster);
    }
    final scope = (
      engine.generation(RecommendationDomain.video),
      engine.videoRankingRevision,
      communityFilters.revision
    );
    final inputs = [
      for (final video in candidates) RecommendationCandidate.video(video).data
    ];
    if (_rank != null &&
        !recommendationsDue(_rankedAt, DateTime.now()) &&
        _rankScope == scope &&
        const DeepCollectionEquality().equals(inputs, _inputs) &&
        mapEquals(roster, _roster)) {
      // Local artwork and account bindings may change without changing any
      // rank input. Always render the current source's card metadata.
      final ranked = await _rank!;
      if (!ranked.available) return ranked;
      final byId = {for (final video in candidates) video.videoId: video};
      return RecommendationResult(
          available: true,
          summary: ranked.summary,
          items: [
            for (final row in ranked.items)
              if (byId[row.item.videoId] case final latest?)
                RecommendedItem(latest, score: row.score, reason: row.reason),
          ]);
    }
    _inputs = inputs;
    _roster = roster;
    _rankScope = scope;
    _rankedAt = DateTime.now();
    return _rank = engine.rankVideos(candidates, subscriptionChannels: roster);
  }
}

/// A followed creator can appear beyond the native ranking sample. Check the
/// complete roster and the same watch membership for preview and ranked cards.
class _ForYouAdmission {
  _ForYouAdmission(this.owner) : watch = WatchRepository.forDatabase(owner);
  final IDbClient owner;
  final WatchRepository? watch;

  bool allows(Video video, Map<String, String> channels,
      {bool membershipReady = true}) {
    final channel = normalizeChannelId(video.authorId) ??
        channelIdFromAuthorUrl(video.authorUrl);
    if ((!membershipReady && channel != null) ||
        channels.containsKey(channel)) {
      return false;
    }
    // The recommendation shelf admits only unstarted videos. The watch badge
    // and history synchronization continue to use their own completion rule.
    final progress = owner.getVideoPlaybackProgress(video.videoId);
    return !progress.hasStarted &&
        watch?.isWatched(video.videoId, progress: progress.progress) != true;
  }
}
