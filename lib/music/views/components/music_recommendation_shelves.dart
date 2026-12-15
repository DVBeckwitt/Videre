import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:auto_route/auto_route.dart';
import 'package:clipious/app/states/app.dart';
import 'package:clipious/content_filter/community_filter.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/main.dart' show isTv;
import 'package:clipious/music/models/music_card_origin.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_library_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_starter_artists.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/recommendations/candidate_sources.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/subscription_recommendations.dart';
import 'package:clipious/recommendations/subscription_revision.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/states/settings.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/views/components/thumbnail.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'music_card_playback.dart';
import 'music_browse_preload.dart';
import 'community_music_artwork.dart';
import 'music_discovery_snooze.dart';
import 'music_discovery_song_selection.dart';
import 'music_dismissal_notice.dart';
import 'music_library_actions.dart';
import 'music_recommendation_collection.dart';
import 'music_selection_row.dart';
import 'music_song_hold.dart';
import 'music_song_selection_bar.dart';
import '../screens/music.dart';

typedef _DailyMix = ({String label, List<String> seeds});
typedef _MixScope = ({DateTime day, int generation, Object proxy});
typedef MusicHomeSong = ({MusicTrack track, String? reason});
typedef MusicHomeTracks = ({
  List<MusicHomeSong> listenNow,
  List<MusicHomeSong> discover
});
typedef MusicHomeRecommendationsBuilder = Widget Function(
    BuildContext context,
    Widget listenNow,
    Widget discover,
    Set<String> displayedIds,
    List<MusicTrack> familiarTracks);

/// Merge history, repeats and ranked local songs in recording order. The remote
/// candidate pool can contain the same recording as a saved song or a playlist.
MusicHomeTracks musicHomeTracks({
  required List<MusicTrack> recent,
  required List<MusicTrack> onRepeat,
  required List<MusicTrack> local,
  required List<RecommendedItem<MusicTrack>> ranked,
  Iterable<MusicTrack> Function(Iterable<MusicTrack>)? preferFamiliar,
}) {
  final known = {
    for (final track in [...onRepeat, ...recent, ...local]) track.videoId: track
  };
  final reasons = {for (final pick in ranked) pick.item.videoId: pick.reason};
  final used = <String>{};
  final familiar = <MusicTrack>[];
  void add(MusicTrack track) {
    if (used.add(track.videoId)) {
      familiar.add(track);
    }
  }

  for (var i = 0; i < math.max(recent.length, onRepeat.length); i++) {
    if (i < recent.length) add(recent[i]);
    if (i < onRepeat.length) add(onRepeat[i]);
  }
  for (final pick in ranked) {
    if (known[pick.item.videoId] case final track?) add(track);
  }
  for (final track in local) {
    add(track);
  }
  final listenNow = [
    for (final track
        in (preferFamiliar?.call(familiar) ?? familiar).take(_maxQuickPicks))
      (track: track, reason: reasons[track.videoId]),
  ];
  final discover = <MusicHomeSong>[
    for (final pick in ranked)
      if (!known.containsKey(pick.item.videoId) && used.add(pick.item.videoId))
        (track: pick.item, reason: pick.reason),
  ].take(_maxQuickPicks).toList();
  return (listenNow: listenNow, discover: discover);
}

final _recordingId = RegExp(r'^[A-Za-z0-9_-]{11}$');
const _maxQuickPicks = 12;

List<String> _trackIds(Object? value, int limit) => value is List
    ? value
        .take(limit)
        .whereType<String>()
        .where(_recordingId.hasMatch)
        .toSet()
        .toList(growable: false)
    : const [];

Iterable<_DailyMix> _mixSeeds(Object? value) sync* {
  if (value is! List) return;
  for (final candidate in value.take(3).whereType<Map<Object?, Object?>>()) {
    final label = candidate['label'];
    final seeds = _trackIds(candidate['seedTrackIds'], 4);
    if (label is! String || label.trim().isEmpty || seeds.length < 2) continue;
    yield (
      label: String.fromCharCodes(label.trim().runes.take(80)),
      seeds: seeds
    );
  }
}

/// Shares one profile's ranking and recommendation requests across both Home sections.
class MusicRecommendationShelves extends StatelessWidget {
  final MusicHomeRecommendationsBuilder builder;
  final bool listenNowVisible;
  final bool discoverVisible;

  const MusicRecommendationShelves({
    super.key,
    required this.builder,
    this.listenNowVisible = true,
    this.discoverVisible = true,
  });

  @override
  Widget build(BuildContext context) {
    final session = context.watch<AppCubit>().state;
    context.watch<SettingsCubit?>();
    if (session.globalLoading ||
        session.sessionRecoveryRequired ||
        session.profileId != db.profileId) {
      return builder(context, const SizedBox.shrink(), const SizedBox.shrink(),
          const {}, const []);
    }
    final filters = jsonEncode([
      for (final filter in db.getAllFilters()) [filter.uuid, filter.toJson()]
    ]);
    return _ProfileMusicShelves(
      key: ValueKey((
        db,
        session.profileId,
        session.sessionRevision,
        session.server,
        filters
      )),
      database: db,
      session: session,
      options: this,
    );
  }
}

class _ProfileMusicShelves extends StatefulWidget {
  final IDbClient database;
  final AppState session;
  final MusicRecommendationShelves options;

  const _ProfileMusicShelves(
      {super.key,
      required this.database,
      required this.session,
      required this.options});

  @override
  State<_ProfileMusicShelves> createState() => _ProfileMusicShelvesState();
}

class _ProfileMusicShelvesState extends State<_ProfileMusicShelves>
    with WidgetsBindingObserver {
  late final RecommendationService _recommendations;
  late final MusicRecommendationPlayability _playability;
  late final MusicVisibility _visibility;
  late final MusicLibraryService _library;
  late final RecommendationCandidates _candidates;
  late final MusicStarterArtists _starterArtists;
  late final SubscriptionRecommendationSource _subscriptionSource;
  Map<String, String> _subscriptionChannels = const {};
  List<MusicTrack> _subscribedMusic = const [];
  bool _active = false;
  bool _pageVisible = false;
  int _subscriptionLoad = 0;
  late int _tasteGeneration;
  late int _dismissalRevision;
  UndoMusicDismissal? _visibleUndo;
  List<RecommendedItem<MusicTrack>> _picks = const [];
  List<MusicTrack> _localTracks = const [];
  MusicHomeTracks _tracks(bool showRecent) {
    final visible = _eligible(_picks.map((pick) => pick.item))
        .map((track) => track.videoId)
        .toSet();
    return musicHomeTracks(
      recent: showRecent
          ? _eligible(_history, requirePlayability: false)
          : const [],
      onRepeat: _eligible(_onRepeat, requirePlayability: false),
      local: _eligible(_localTracks, requirePlayability: false),
      ranked:
          _picks.where((pick) => visible.contains(pick.item.videoId)).toList(),
      preferFamiliar: (tracks) => _playability.knownPlayable(tracks,
          toVideo: (track) => track.toVideo(), preferEquivalentVersions: true),
    );
  }

  List<MusicTrack> _history = const [];
  List<MusicTrack> _onRepeat = const [];
  List<MusicTrack> _rotation = const [];
  List<MusicTrack> _rediscover = const [];
  List<_DailyMix> _dailyMixes = const [];
  Map<String, MusicTrack> _mixCovers = const {};
  Set<String> _hiddenArtists = const {};
  String? _timeBucket;
  // An empty list is a completed search below the display minimum. A null
  // entry is a failed request that can be retried on a later visit.
  final _preparedMixes = <String, List<MusicTrack>?>{};
  _MixScope? _mixScope;
  DateTime? _mixRetryAfter;
  int _mixVisit = 0;
  bool _preparingMix = false;
  int _generation = 0;
  Future<void> _ranking = Future.value();
  final _pickFocus = <(bool, int), FocusNode>{};
  final _random = math.Random();

  bool get _current {
    if (!mounted || !identical(widget.database, db)) return false;
    final app = context.read<AppCubit>();
    if (app.isClosed) return false;
    final current = app.state;
    return !current.globalLoading &&
        !current.sessionRecoveryRequired &&
        current.profileId == widget.session.profileId &&
        db.profileId == widget.session.profileId &&
        current.sessionRevision == widget.session.sessionRevision &&
        current.server == widget.session.server &&
        !NetworkProxy.instance.isChanging;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NetworkProxy.instance.addBeforeApply(_proxyChanging);
    _recommendations = RecommendationService.forProfile(
        widget.database, widget.session.profileId);
    _playability = MusicRecommendationPlayability.forProfile(
        widget.database, widget.session.profileId);
    _visibility =
        MusicVisibility.forProfile(widget.database, widget.session.profileId);
    _library = MusicLibraryService.forProfile(
        widget.database, widget.session.profileId);
    _candidates =
        RecommendationCandidates(widget.database, isCurrent: () => _current);
    _starterArtists =
        MusicStarterArtists(widget.database, widget.session.profileId);
    _subscriptionSource = SubscriptionRecommendationSource(widget.database);
    _tasteGeneration = _recommendations.generation(RecommendationDomain.music);
    _dismissalRevision = _recommendations.musicDismissalRevision;
    _recommendations.changes.addListener(_recommendationsChanged);
    _playability.changes.addListener(_playabilityChanged);
    recommendationSubscriptionRevision.addListener(_subscriptionsChanged);
    _library.changes.addListener(_refresh);
    _starterArtists.changes.addListener(_starterArtistsChanged);
    communityFilters.changes.addListener(_refresh);
    playbackHistoryRevision.addListener(_historyChanged);
  }

  @override
  void didUpdateWidget(_ProfileMusicShelves oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_active &&
        oldWidget.options.listenNowVisible != widget.options.listenNowVisible) {
      unawaited(_refresh());
    }
    if (oldWidget.options.discoverVisible == widget.options.discoverVisible) {
      return;
    }
    _mixVisit++;
    _subscriptionLoad++;
    if (_active && widget.options.discoverVisible) {
      unawaited(_refresh());
      unawaited(_warmSubscriptions());
      unawaited(_prepareNextMix());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageVisible =
        TickerMode.of(context) && (ModalRoute.isCurrentOf(context) ?? true);
    _updateActivity(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _updateActivity(state);

  void _updateActivity(AppLifecycleState? lifecycle) {
    final active = _pageVisible &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    if (active == _active) return;
    _active = active;
    _mixVisit++;
    if (active) {
      _dropUnverifiedMixes();
      unawaited(_refresh());
      if (_mixRetryAfter?.isAfter(DateTime.now()) != true) {
        _preparedMixes.removeWhere((_, tracks) => tracks == null);
      }
      unawaited(_prepareNextMix());
      unawaited(_warmSubscriptions());
    } else {
      _subscriptionLoad++;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NetworkProxy.instance.removeBeforeApply(_proxyChanging);
    _generation++;
    _subscriptionLoad++;
    _recommendations.changes.removeListener(_recommendationsChanged);
    _playability.changes.removeListener(_playabilityChanged);
    recommendationSubscriptionRevision.removeListener(_subscriptionsChanged);
    _library.changes.removeListener(_refresh);
    _starterArtists.changes.removeListener(_starterArtistsChanged);
    communityFilters.changes.removeListener(_refresh);
    playbackHistoryRevision.removeListener(_historyChanged);
    for (final node in _pickFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _playabilityChanged() {
    if (!_active || !_current) return;
    _dropUnverifiedMixes();
    unawaited(_refresh(keepPickOrder: true));
  }

  void _dropUnverifiedMixes() {
    _preparedMixes.removeWhere((_, songs) =>
        songs != null &&
        songs.isNotEmpty &&
        songs.any((song) => !_playability.isKnownPlayable(song.toVideo())));
  }

  void _recommendationsChanged() {
    final generation = _recommendations.generation(RecommendationDomain.music);
    final dismissalRevision = _recommendations.musicDismissalRevision;
    final keepPickOrder = generation == _tasteGeneration &&
        dismissalRevision != _dismissalRevision;
    _dismissalRevision = dismissalRevision;
    if (generation != _tasteGeneration) {
      _tasteGeneration = generation;
      _visibleUndo = null;
      _dailyMixes = const [];
      _preparedMixes.clear();
      _subscriptionLoad++;
      _subscriptionChannels = const {};
      _subscribedMusic = const [];
      if (_active) unawaited(_warmSubscriptions());
    }
    unawaited(_refresh(keepPickOrder: keepPickOrder));
  }

  void _subscriptionsChanged() {
    _subscriptionLoad++;
    _subscriptionChannels = const {};
    _subscribedMusic = const [];
    unawaited(_refresh());
    if (_active) {
      unawaited(_warmSubscriptions(forceRefresh: true));
    }
  }

  Future<void> _warmSubscriptions({bool forceRefresh = false}) async {
    if (!widget.options.discoverVisible) return;
    final load = ++_subscriptionLoad;
    bool current() =>
        _active &&
        _current &&
        load == _subscriptionLoad &&
        _recommendations.learningEnabled(RecommendationDomain.music);
    if (!current()) return;
    try {
      await for (final batch in _subscriptionSource.warm(
          server: widget.session.server,
          isCurrent: current,
          music: true,
          forceRefresh: forceRefresh,
          localMusic:
              _recommendations.eligibleMusic(_candidates.localMusic()))) {
        if (!current()) return;
        _subscriptionChannels = batch.channels;
        if (batch.music.isNotEmpty) _subscribedMusic = batch.music;
        await _refresh();
      }
    } on Exception {
      // A follow source can be unavailable while the local shelf works.
    }
  }

  void _historyChanged() {
    if (!_current) return;
    final current =
        _recommendations.eligibleMusic(_candidates.listeningHistory(limit: 12));
    // Progress ticks often update history without changing the displayed pool.
    // Do not rerank eighty candidates on every position notification.
    Record identity(MusicTrack t) =>
        (t.videoId, t.title, t.artists.join(', '), t.isListed, t.watchSource);
    if (listEquals(
        current.map(identity).toList(), _history.map(identity).toList())) {
      return;
    }
    _refresh();
  }

  void _starterArtistsChanged() {
    if (_current) setState(() {});
  }

  Future<void> _refresh({bool keepPickOrder = false}) => _ranking =
      _refreshShelves(keepPickOrder: keepPickOrder || _visibleUndo != null);

  Future<void> _refreshShelves({required bool keepPickOrder}) async {
    final generation = ++_generation;
    if (!_current) return;
    bool current() => _active && _current && generation == _generation;
    final history =
        _recommendations.eligibleMusic(_candidates.listeningHistory(limit: 12));
    final localTracks = _candidates.localMusic();
    final candidates = [..._subscribedMusic, ...localTracks];
    // Keep dismissed slots while Undo is visible, even if other signals rerank.
    final candidateIds =
        keepPickOrder ? candidates.map((track) => track.videoId).toSet() : null;
    setState(() {
      _history = history;
      _localTracks = localTracks;
      _picks = candidateIds == null
          ? const []
          : _picks
              .where((pick) => candidateIds.contains(pick.item.videoId))
              .toList();
    });
    // Keep recently played and saved songs responsive even when the
    // optional native ranker has not finished evaluating other candidates.
    void showReady(List<MusicTrack> _) {
      if (current()) setState(() {});
    }

    final familiarProof = current() && widget.options.listenNowVisible
        ? _playability.filter(
            _recommendations
                .eligibleMusic([...history, ...localTracks])
                .where((track) => !_visibility.isSnoozed(track.videoId))
                .take(4),
            toVideo: (track) => track.toVideo(),
            isCurrent: current,
            onProgress: showReady)
        : Future.value(const <MusicTrack>[]);
    final ranked = await _recommendations.rankMusic(candidates,
        subscriptionChannels: _subscriptionChannels);
    if (!_current || generation != _generation) {
      await familiarProof;
      return;
    }
    final summary =
        ranked.available ? ranked.summary : const <String, dynamic>{};
    final onRepeat = _trackIds(summary['onRepeat'], 16);
    final rotation = _trackIds(summary['timeOfDay'], 12);
    final rediscover = _trackIds(summary['rediscover'], 12);
    final dailyMixes = _mixSeeds(summary['dailyMixes']).toList();
    final ids = {
      ...onRepeat,
      ...rotation,
      ...rediscover,
      for (final mix in dailyMixes) ...mix.seeds,
    };
    final hidden = summary['hiddenArtists'];
    final hiddenArtists = hidden is List
        ? hidden.take(2000).whereType<String>().toSet()
        : const <String>{};
    final tracks = {
      for (final track
          in _recommendations.eligibleMusic(_candidates.localMusic(ids: ids)))
        if (!hiddenArtists
            .contains(RecommendationCandidate.music(track).creatorKey))
          track.videoId: track,
    };
    final repeatIds = onRepeat.toSet();
    // Flow MusicViewModel.refreshLocalShelves omits repeat tracks from time
    // rotation and rediscovery and hides shelves below their useful minimum.
    List<MusicTrack> resolve(Iterable<String> ordered) => [
          for (final id in ordered)
            if (tracks[id] case final track?) track,
        ];
    setState(() {
      // An unavailable native ranker is not replaced with an invented score.
      if (!keepPickOrder || _picks.isEmpty) {
        _picks = ranked.available ? ranked.items : const [];
      }
      _onRepeat = resolve(onRepeat);
      _rotation = resolve(rotation.where((id) => !repeatIds.contains(id)));
      _rediscover = resolve(rediscover.where((id) => !repeatIds.contains(id)));
      _timeBucket = summary['timeBucket'] is String
          ? summary['timeBucket'] as String
          : null;
      _hiddenArtists = hiddenArtists;
      _mixCovers = tracks;
      _dailyMixes = dailyMixes
          .map((mix) => (
                label: mix.label,
                seeds: mix.seeds.where(tracks.containsKey).take(3).toList()
              ))
          .where((mix) => mix.seeds.length >= 2)
          .toList();
      final keys = _dailyMixes.map(_mixKey).toSet();
      _preparedMixes.removeWhere((key, _) => !keys.contains(key));
    });
    if (_active &&
        (widget.options.listenNowVisible || widget.options.discoverVisible)) {
      final familiar = <String, MusicTrack>{
        for (final track in [
          ...history,
          for (final id in onRepeat)
            if (tracks[id] case final track?) track,
          ...tracks.values,
          ..._recommendations.eligibleMusic(localTracks),
        ])
          if (!_visibility.isSnoozed(track.videoId)) track.videoId: track,
      };
      final recent = widget.options.listenNowVisible
          ? familiar.values.toList()
          : const <MusicTrack>[];
      final fresh = [
        if (widget.options.discoverVisible)
          for (final pick in ranked.items)
            if (!familiar.containsKey(pick.item.videoId) &&
                !_visibility.isSnoozed(pick.item.videoId))
              pick.item,
      ];
      final priority = [
        for (var i = 0; i < math.max(recent.length, fresh.length); i++) ...[
          if (i < recent.length) recent[i],
          if (i < fresh.length) fresh[i],
        ],
      ];
      await _playability.filter(priority,
          toVideo: (track) => track.toVideo(),
          isCurrent: current,
          onProgress: showReady);
      if (!_current || generation != _generation) return;
    }
    await familiarProof;
    if (!current()) return;
    unawaited(_prepareNextMix());
  }

  Future<void> _open(
      MusicTrack track, Iterable<MusicTrack> tracks, String queueTitle,
      {MusicCardOrigin? cardOrigin}) async {
    if (!_current) return;
    final selected = _eligible(tracks)
        .where((song) => song.videoId == track.videoId)
        .firstOrNull;
    if (selected == null) return;
    final queue = [selected.toVideo()];
    if (cardOrigin != null) {
      return MusicScreen.openSongFromRow(context,
          queue: queue,
          queueTitle: queueTitle,
          startIndex: 0,
          cardOrigin: cardOrigin,
          occurrence: musicCardOccurrence(cardOrigin, selected.title));
    }
    await context.router.push(MusicRoute(
        videoId: selected.videoId,
        artistCredits: selected.artistCredits,
        queue: queue,
        queueTitle: queueTitle));
  }

  Future<void> _openPick(MusicTrack track, {required bool familiar}) async {
    if (!_current) return;
    List<MusicHomeSong> visiblePicks() {
      final showRecent = context
              .read<SettingsCubit?>()
              ?.state
              .musicLayout
              .showRecentActivity ??
          true;
      final tracks = _tracks(showRecent);
      return familiar ? tracks.listenNow : tracks.discover;
    }

    final picks = visiblePicks();
    final tracks = picks.map((pick) => pick.track);
    final locals = AppLocalizations.of(context)!;
    final title =
        familiar ? locals.musicHomeListenNow : locals.musicHomeDiscover;
    final cardOrigin = _pickOrigin(track, familiar);
    if (!isTv) return _open(track, tracks, title, cardOrigin: cardOrigin);
    final origin = ModalRoute.of(context);
    final slot =
        picks.indexWhere((pick) => pick.track.videoId == track.videoId);
    if (slot < 0) return;
    await _open(track, tracks, title, cardOrigin: cardOrigin);
    await WidgetsBinding.instance.endOfFrame;
    final restoredFocus = FocusManager.instance.primaryFocus;
    bool canRestore() =>
        _current &&
        _active &&
        origin?.isCurrent == true &&
        FocusManager.instance.primaryFocus == restoredFocus;
    Future<void> ranking;
    do {
      if (!canRestore()) return;
      ranking = _ranking;
      await ranking;
      await WidgetsBinding.instance.endOfFrame;
    } while (!identical(ranking, _ranking));
    if (!canRestore()) return;
    final visible = visiblePicks();
    if (visible.isEmpty) return;
    final i = visible.indexWhere((pick) => pick.track.videoId == track.videoId);
    _pickFocus[(familiar, i >= 0 ? i : math.min(slot, visible.length - 1))]
        ?.requestFocus();
  }

  List<MusicTrack> _eligible(Iterable<MusicTrack> tracks,
          {bool applySnooze = true, bool requirePlayability = true}) =>
      _current
          ? _recommendations
              .eligibleMusic(tracks)
              .where((track) =>
                  !_hiddenArtists.contains(
                      RecommendationCandidate.music(track).creatorKey) &&
                  (!requirePlayability ||
                      _playability.isKnownPlayable(track.toVideo())) &&
                  (!applySnooze || !_visibility.isSnoozed(track.videoId)))
              .toList()
          : const [];

  bool _openingRandomPick = false;

  Future<void> _randomPick() async {
    if (!_active || !_current || _openingRandomPick) return;
    final tracks = _eligible(_candidates.localMusic());
    if (tracks.isEmpty) return;
    _openingRandomPick = true;
    try {
      await _open(tracks[_random.nextInt(tracks.length)], tracks,
          AppLocalizations.of(context)!.musicRandomPick);
    } finally {
      _openingRandomPick = false;
    }
  }

  String? _rotationLabel(AppLocalizations locals) => switch (_timeBucket) {
        'WeekdayMorning' || 'WeekendMorning' => locals.musicRotationMorning,
        'WeekdayAfternoon' ||
        'WeekendAfternoon' =>
          locals.musicRotationAfternoon,
        'WeekdayEvening' || 'WeekendEvening' => locals.musicRotationEvening,
        'WeekdayNight' || 'WeekendNight' => locals.musicRotationNight,
        _ => null,
      };

  void _openShelf(String title, List<MusicTrack> tracks,
      {required String collectionId}) {
    if (!_current) return;
    final proxy = NetworkProxy.instance.config;
    final token = _recommendations.generation(RecommendationDomain.music);
    bool current() =>
        _current &&
        identical(proxy, NetworkProxy.instance.config) &&
        token == _recommendations.generation(RecommendationDomain.music);
    Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => MusicRecommendationCollection(
              title: title,
              collectionId: collectionId,
              tracks: tracks,
              isCurrent: current,
              eligible: _eligible,
              snooze: _visibility,
              changes: Listenable.merge([
                _recommendations.changes,
                _playability.changes,
                communityFilters.changes,
                _visibility,
              ]),
            )));
  }

  _MixScope get _currentMixScope => (
        day: DateUtils.dateOnly(DateTime.now()),
        generation: _recommendations.generation(RecommendationDomain.music),
        proxy: NetworkProxy.instance.config,
      );

  String _mixKey(_DailyMix mix) => (mix.seeds.toList()..sort()).join(',');

  Future<void> _proxyChanging() async {
    if (!mounted) return;
    setState(() {
      _generation++;
      _mixVisit++;
      _preparedMixes.clear();
      _mixScope = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_prepareNextMix());
    });
  }

  Future<void> _prepareNextMix() async {
    if (!_active ||
        !widget.options.discoverVisible ||
        !_current ||
        _preparingMix ||
        widget.session.server == null) {
      return;
    }
    final scope = _currentMixScope;
    if (scope != _mixScope) {
      _preparedMixes.clear();
      _mixScope = scope;
      _mixRetryAfter = null;
    }
    if (_mixRetryAfter?.isAfter(DateTime.now()) == true) return;
    final mix = _dailyMixes
        .where((mix) => !_preparedMixes.containsKey(_mixKey(mix)))
        .firstOrNull;
    if (mix == null) return;
    final key = _mixKey(mix);
    final visit = _mixVisit;
    bool current() =>
        _current &&
        _active &&
        visit == _mixVisit &&
        scope == _currentMixScope &&
        _dailyMixes.any((mix) => _mixKey(mix) == key);

    // Prepare one group at a time, even if history changes during a request.
    // The selected instance verifies the recordings before they enter a mix.
    _preparingMix = true;
    try {
      final related = await musicCatalogService.getRelatedToSongs(
          [for (final id in mix.seeds) _mixCovers[id]!.toVideo()],
          includePlaybackWindow: true, isCurrent: current);
      if (!current()) return;
      final ranked =
          await _recommendations.rankMusic(related, surface: 'discover');
      if (!current()) return;
      if (!ranked.available) {
        _preparedMixes[key] = null;
        return;
      }
      final used = _preparedMixes.values.nonNulls
          .expand((tracks) => tracks)
          .map((track) => track.videoId)
          .toSet();
      final candidates = _eligible(ranked.items.map((item) => item.item),
              applySnooze: false, requirePlayability: false)
          .where((track) => !used.contains(track.videoId))
          .toList();
      void showMix(List<MusicTrack> playable) {
        if (!current()) return;
        final tracks = _eligible(playable, applySnooze: false)
            .where((track) => !used.contains(track.videoId))
            .take(14)
            .toList();
        if (tracks.length >= 4) setState(() => _preparedMixes[key] = tracks);
      }

      var playable = await _playability.filter(candidates,
          toVideo: (track) => track.toVideo(),
          isCurrent: current,
          preferEquivalentVersions: true,
          onProgress: showMix);
      if (current() &&
          playable.length < 14 &&
          playable.length < candidates.length &&
          !_playability.waitingForSelectedPlayback) {
        playable = await _playability.filter(candidates,
            toVideo: (track) => track.toVideo(),
            isCurrent: current,
            preferEquivalentVersions: true,
            onProgress: showMix);
      }
      if (!current()) return;
      final tracks = _eligible(playable, applySnooze: false)
          .where((track) => used.add(track.videoId))
          .take(14)
          .toList();
      setState(
          () => _preparedMixes[key] = tracks.length >= 4 ? tracks : const []);
    } catch (error) {
      if (!current()) return;
      _preparedMixes[key] = null;
      // An instance-wide rejection applies to the remaining groups as well.
      if (error is InvidiousServiceError &&
          (error.isRateLimited ||
              error.retryAfterIsInvalid ||
              (error.retryAfter ?? Duration.zero) > Duration.zero ||
              error.isAuthenticationFailure ||
              error.isGatewayAccessFailure)) {
        if (error.localRetryAfterFor(widget.session.server?.url)
            case final delay? when delay > Duration.zero) {
          _mixRetryAfter = DateTime.now().add(delay);
        }
        for (final pending in _dailyMixes) {
          _preparedMixes.putIfAbsent(_mixKey(pending), () => null);
        }
      }
    } finally {
      _preparingMix = false;
      if (mounted) unawaited(_prepareNextMix());
    }
  }

  Future<void> _feedback(
      MusicTrack track, RecommendationFeedback feedback) async {
    if (!_current) return;
    try {
      if (feedback == RecommendationFeedback.like) {
        await _recommendations.feedback(
            track.toVideo(), RecommendationDomain.music, feedback);
      } else {
        final undo =
            await _recommendations.dismissMusicRecommendation(track, feedback);
        bool canUndo() =>
            _current && (ModalRoute.of(context)?.isCurrent ?? true);
        if (undo != null && mounted && canUndo()) {
          _visibleUndo = undo;
          await showMusicDismissalNotice(context,
                  feedback: feedback, undo: undo, isCurrent: canUndo)
              .whenComplete(() {
            if (identical(_visibleUndo, undo)) _visibleUndo = null;
          });
        }
      }
    } catch (_) {
      if (mounted && _current) showMusicRecommendationError(context);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_visibility, _playability.changes]),
        builder: (context, _) => _buildShelves(context),
      );

  Widget _songRows(List<MusicHomeSong> picks, {required bool familiar}) {
    if (picks.isEmpty) return const SizedBox.shrink();
    return MusicDiscoverySongSelection(
      source: familiar ? 'listen-now' : 'quick-picks',
      songs: [for (final pick in picks) pick.track.toVideo()],
      isCurrent: () => _current,
      builder: (context, selection) => _QuickPickRows(
        familiar: familiar,
        picks: picks,
        selection: selection,
        focusForSlot: isTv
            ? (slot) => _pickFocus.putIfAbsent((familiar, slot), FocusNode.new)
            : null,
        onOpen: (track) => _openPick(track, familiar: familiar),
        onFeedback: _feedback,
        onSnooze: (track) => showMusicDiscoverySnooze(
            context, _visibility, track, () => _current),
        isCurrent: () => _current,
      ),
    );
  }

  Widget _buildShelves(BuildContext context) {
    final locals = AppLocalizations.of(context)!;
    final showRecent = context.select((SettingsCubit? settings) =>
        settings?.state.musicLayout.showRecentActivity ?? true);
    final tracks = _tracks(showRecent);
    final seeds = _starterArtists.picks ?? const [];
    final collections = <({String id, String title, List<MusicTrack> tracks})>[
      if (seeds.isNotEmpty)
        (
          id: 'starter-artist-matches',
          title: locals.musicStarterArtistMatches,
          tracks: _eligible(_localTracks
                  .where((track) => MusicStarterArtists.matches(track, seeds)))
              .take(_maxQuickPicks)
              .toList()
        ),
      if (_eligible(_onRepeat).length >= 2)
        (id: 'on-repeat', title: locals.musicOnRepeat, tracks: _onRepeat),
      if (_rotationLabel(locals) case final title?
          when _eligible(_rotation).length >= 3)
        (id: 'rotation', title: title, tracks: _rotation),
      if (_eligible(_rediscover).length >= 3)
        (id: 'rediscover', title: locals.musicRediscover, tracks: _rediscover),
    ];
    final listenNow = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _songRows(tracks.listenNow, familiar: true),
        Wrap(children: [
          if (tracks.listenNow.isNotEmpty)
            TextButton.icon(
              key: const ValueKey('music-random-pick'),
              onPressed: _randomPick,
              icon: const Icon(Icons.casino_outlined),
              label: Text(locals.musicRandomPick),
            ),
          for (final shelf in collections)
            if (shelf.tracks.isNotEmpty)
              TextButton(
                key: ValueKey('music-${shelf.id}-view'),
                onPressed: () => _openShelf(shelf.title, shelf.tracks,
                    collectionId: 'shelf:${shelf.id}'),
                child: Text(shelf.title),
              ),
        ]),
      ],
    );
    final discover = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _songRows(tracks.discover, familiar: false),
        if (_mixScope == _currentMixScope)
          Wrap(children: [
            for (final (index, mix) in _dailyMixes.indexed)
              if (_preparedMixes[_mixKey(mix)] case final prepared?
                  when _eligible(prepared).length >= 4)
                TextButton.icon(
                  key: ValueKey('music-daily-mix-$index'),
                  onPressed: () => _openShelf(
                      locals.musicDailyMixTitle(mix.label), prepared,
                      collectionId: 'mix:${_mixKey(mix)}'),
                  icon: const Icon(Icons.queue_music),
                  label: Text(locals.musicDailyMixTitle(mix.label)),
                ),
          ]),
      ],
    );
    return widget.options.builder(
        context,
        widget.options.listenNowVisible ? listenNow : const SizedBox.shrink(),
        widget.options.discoverVisible ? discover : const SizedBox.shrink(), {
      if (widget.options.listenNowVisible)
        for (final song in tracks.listenNow) song.track.videoId,
      if (widget.options.discoverVisible)
        for (final song in tracks.discover) song.track.videoId,
    }, [
      if (widget.options.listenNowVisible)
        for (final song in tracks.listenNow) song.track,
    ]);
  }
}

const _quickPickGap = 12.0;

double _quickPickStride(double viewport) =>
    math.min(420.0, viewport * 0.9) + _quickPickGap;

/// The scrollable keeps its full width so multiple columns can be visible on
/// tablets. Each page of a swipe is one column, including the gap after it.
class _QuickPickScrollPhysics extends PageScrollPhysics {
  final int Function() dragColumn;

  const _QuickPickScrollPhysics(this.dragColumn, {super.parent});

  @override
  _QuickPickScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _QuickPickScrollPhysics(dragColumn, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    final delta = super.applyPhysicsToUserOffset(position, offset);
    final step = _quickPickStride(position.viewportDimension);
    final origin = dragColumn();
    final next = (position.pixels - delta)
        .clamp((origin - 1) * step, (origin + 1) * step);
    return position.pixels - next;
  }

  @override
  Simulation? createBallisticSimulation(
      ScrollMetrics position, double velocity) {
    final step = _quickPickStride(position.viewportDimension);
    final column = position.pixels / step;
    // A long drag can reach the next anchor before release. Discard its
    // remaining fling velocity there so it cannot advance a second column.
    final onAnchor = (position.pixels - column.round() * step).abs() < 0.001;
    return super.createBallisticSimulation(
        position.copyWith(viewportDimension: step), onAnchor ? 0 : velocity);
  }

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    if (!isScrolling &&
        oldPosition.viewportDimension != newPosition.viewportDimension) {
      final column =
          (oldPosition.pixels / _quickPickStride(oldPosition.viewportDimension))
              .round();
      return (column * _quickPickStride(newPosition.viewportDimension))
          .clamp(newPosition.minScrollExtent, newPosition.maxScrollExtent);
    }
    return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity);
  }

  @override
  bool get allowImplicitScrolling => true;
}

class _QuickPickRows extends StatefulWidget {
  final List<MusicHomeSong> picks;
  final bool familiar;
  final MusicDiscoverySelectionRows selection;
  final FocusNode Function(int)? focusForSlot;
  final Future<void> Function(MusicTrack) onOpen;
  final void Function(MusicTrack, RecommendationFeedback) onFeedback;
  final Future<void> Function(MusicTrack) onSnooze;
  final bool Function() isCurrent;

  const _QuickPickRows(
      {required this.picks,
      required this.familiar,
      required this.selection,
      required this.focusForSlot,
      required this.onOpen,
      required this.onFeedback,
      required this.onSnooze,
      required this.isCurrent});

  @override
  State<_QuickPickRows> createState() => _QuickPickRowsState();
}

class _QuickPickRowsState extends State<_QuickPickRows> {
  int _dragColumn = 0;

  @override
  Widget build(BuildContext context) {
    final (compact, titleLines) = context.select((SettingsCubit? settings) {
      final layout = settings?.state.musicLayout;
      return (layout?.compactRows ?? false, layout?.titleLines(1) ?? 1);
    });
    final textTheme = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final title = textTheme.titleSmall!;
    final subtitle = textTheme.bodyMedium!;
    final rowHeight = math.max(
        compact ? 52.0 : 64.0,
        (compact ? 16 : 20) +
            titleLines * scaler.scale(title.fontSize!) * (title.height ?? 1.4) +
            scaler.scale(subtitle.fontSize!) * (subtitle.height ?? 1.4));
    final picks = widget.picks;
    final rows = math.min(4, picks.length);
    final columns = (picks.length / rows).ceil();
    return LayoutBuilder(builder: (context, bounds) {
      final width = bounds.maxWidth;
      final step = _quickPickStride(width);
      final visibleColumns =
          ((width + _quickPickGap) / step).floor().clamp(1, columns);
      // Align the last column on phones, or the last group of columns on
      // larger screens, to the same leading edge as the first.
      final endPadding = columns > visibleColumns
          ? math.max(0.0, width - (visibleColumns * step - _quickPickGap))
          : 0.0;
      return NotificationListener<ScrollStartNotification>(
          onNotification: (notice) {
            if (notice.depth == 0 && notice.dragDetails != null) {
              _dragColumn = (notice.metrics.pixels / step).round();
            }
            return false;
          },
          child: SizedBox(
            height: rows * rowHeight,
            child: ListView.separated(
              key: ValueKey(widget.familiar
                  ? 'music-listen-now-tracks'
                  : 'music-quick-picks'),
              primary: false,
              scrollDirection: Axis.horizontal,
              padding: EdgeInsetsDirectional.only(end: endPadding),
              // All three TV lanes can receive returning remote focus,
              // including a song that moved outside the viewport.
              cacheExtent: widget.focusForSlot == null ? null : columns * step,
              // Keep shelf gestures local even when all picks fit.
              physics: _QuickPickScrollPhysics(() => _dragColumn,
                  parent: const AlwaysScrollableScrollPhysics()),
              itemCount: columns,
              separatorBuilder: (_, __) => const SizedBox(width: _quickPickGap),
              itemBuilder: (context, lane) => SizedBox(
                width:
                    columns > 1 ? step - _quickPickGap : math.min(420.0, width),
                child: Column(children: [
                  for (final (slot, pick)
                      in picks.indexed.skip(lane * rows).take(rows))
                    SizedBox(
                        height: rowHeight,
                        child: _QuickPickRow(
                          key: ValueKey(widget.familiar
                              ? 'music-listen-now-${pick.track.videoId}'
                              : 'music-quick-pick-${pick.track.videoId}'),
                          familiar: widget.familiar,
                          pick: pick,
                          slot: slot,
                          compact: compact,
                          titleLines: titleLines,
                          focusNode: widget.focusForSlot?.call(slot),
                          selected: widget.selection.selected(slot),
                          onSelect: widget.selection.toggle(slot),
                          onOpen: () => widget.onOpen(pick.track),
                          onFeedback: (feedback) =>
                              widget.onFeedback(pick.track, feedback),
                          onSnooze: () => widget.onSnooze(pick.track),
                          isCurrent: widget.isCurrent,
                        )),
                ]),
              ),
            ),
          ));
    });
  }
}

MusicCardOrigin _pickOrigin(MusicTrack track, bool familiar) => (
      surface:
          familiar ? MusicCardSurface.speedDial : MusicCardSurface.quickPicks,
      collectionId: null,
      entryId: track.videoId,
    );

class _QuickPickRow extends StatelessWidget {
  final MusicHomeSong pick;
  final int slot;
  final bool familiar;
  final bool compact;
  final int titleLines;
  final FocusNode? focusNode;
  final bool? selected;
  final VoidCallback onSelect;
  final Future<void> Function() onOpen;
  final ValueChanged<RecommendationFeedback> onFeedback;
  final Future<void> Function() onSnooze;
  final bool Function() isCurrent;
  const _QuickPickRow(
      {super.key,
      required this.pick,
      required this.slot,
      required this.familiar,
      required this.compact,
      required this.titleLines,
      required this.focusNode,
      required this.selected,
      required this.onSelect,
      required this.onOpen,
      required this.onFeedback,
      required this.onSnooze,
      required this.isCurrent});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = pick.track;
    final images = track.displayThumbnails;
    final recommendation = MusicSongRecommendation(
        reason: pick.reason,
        onFeedback: pick.reason == null ? null : onFeedback,
        onSnooze: onSnooze,
        isCurrent: isCurrent);
    final origin = _pickOrigin(track, familiar);
    final playing = watchMusicCardPlaying(context, origin);
    final playbackIcon = musicCardPlaybackIcon(playing);
    void activate() => activateMusicCard(context, origin, onOpen);
    final video = track.toVideo();
    final actions = MusicLibraryActions(
      videos: [video],
      onPlay: onOpen,
      recommendation: recommendation,
      onSelectSong: onSelect,
    );
    final hold = selected == null ? () => actions.openSongMenu(context) : null;
    final row = Semantics(
      onTapHint:
          selected == null ? musicCardPlaybackHint(context, playing) : null,
      child: ListTile(
        selected: selected == true,
        selectedTileColor: theme.colorScheme.secondaryContainer,
        focusNode: focusNode,
        contentPadding: const EdgeInsetsDirectional.only(start: 2, end: 4),
        horizontalTitleGap: 12,
        minLeadingWidth: 0,
        visualDensity: VisualDensity.compact,
        onTap: selected == null ? activate : onSelect,
        onLongPress: hold,
        onFocusChange: (focused) {
          if (focused) Scrollable.ensureVisible(context, alignment: 0.5);
        },
        leading: SizedBox.square(
            dimension: compact ? 40 : 48,
            child: MusicSelectionRowIndicator(
                occurrence: musicCardOccurrence(origin, track.title),
                child: CommunityMusicArtwork(
                    videoId: track.videoId,
                    music: track.musicMetadata,
                    durationSeconds: track.durationSeconds,
                    fallback: images.isEmpty
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(6)),
                            child: const Icon(Icons.music_note_rounded),
                          )
                        : Thumbnail(
                            musicArtwork: true,
                            images: images,
                            decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6)))))),
        title: Text(pick.track.title,
            maxLines: titleLines,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w700)),
        subtitle: Text(pick.track.artists.join(', '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (selected == null) ...[
            if (playbackIcon != null) playbackIcon,
            actions,
          ] else
            MusicSongSelectButton(selected: selected, onPressed: onSelect),
        ]),
      ),
    );
    return MusicSongHold(
        onHold: hold,
        child: MusicBrowsePreload(
            song: video,
            index: slot,
            occurrence: musicCardOccurrence(origin, track.title),
            isCurrent: () => selected == null && isCurrent(),
            child: row));
  }
}
