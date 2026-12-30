import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show HttpExceptionWithStatus;
import 'package:freezed_annotation/freezed_annotation.dart'
    show DeepCollectionEquality;

import '../../../app/states/app.dart';
import '../../../content_filter/community_filter.dart';
import '../../../globals.dart';
import '../../../network/activity_instance_route.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../network/network_proxy.dart';
import '../../../player/models/media_event.dart';
import '../../../player/models/music_startup_budget.dart';
import '../../../player/models/music_startup_priority.dart';
import '../../../player/states/player.dart' show PlayerCubit;
import '../../../recommendations/candidate_sources.dart';
import '../../../recommendations/recommendation_refresh.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../recommendations/recommendation_snapshot.dart';
import '../../../settings/models/db/server.dart';
import '../../../settings/models/db/settings.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../../settings/models/instance_activity_preferences.dart';
import '../../../settings/states/settings.dart';
import '../../../utils/interfaces/db.dart';
import '../../../utils/invidious_image.dart';
import '../../../utils/models/image_object.dart';
import '../../../videos/models/db/progress.dart';
import '../../models/music_layout.dart';
import '../../models/music_track.dart';
import '../../services/music_artwork_cache.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_discover_cache.dart';
import '../../services/music_prefetch_network_policy.dart';
import '../../services/music_recommendation_playability.dart';
import 'music_discovery_grid.dart';

/// Idle work prepares only the initial Music shelf. Explicit Music navigation
/// can also start the empty Android player before Discover lays out.
class MusicHomeWarmHost extends StatefulWidget {
  const MusicHomeWarmHost(
      {super.key,
      required this.enabled,
      required this.foreground,
      this.initialFeeds,
      required this.child});
  final bool enabled;
  final bool foreground;
  final List<Future<void>>? initialFeeds;
  final Widget child;

  static MusicHomeSeed? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MusicHomeScope>()?.seed;

  /// Start the existing first-page lookup before the Music destination lays
  /// out. This only advances an eligible warm-up, never a refresh.
  static void prepareForNavigation(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_MusicHomeScope>()?.prepare?.call();

  @override
  State<MusicHomeWarmHost> createState() => _MusicHomeWarmHostState();
}

class _MusicHomeScope extends InheritedWidget {
  const _MusicHomeScope(
      {required this.seed, this.prepare, required super.child});
  final MusicHomeSeed? seed;
  final VoidCallback? prepare;

  @override
  bool updateShouldNotify(_MusicHomeScope oldWidget) => seed != oldWidget.seed;
}

class _MusicHomeWarmHostState extends State<MusicHomeWarmHost> {
  Object? _scope;
  MusicHomeSeed? _seed;
  bool _feedsReady = false;

  @override
  void initState() {
    super.initState();
    _watchFeeds();
  }

  @override
  void didUpdateWidget(MusicHomeWarmHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(widget.initialFeeds, oldWidget.initialFeeds)) _watchFeeds();
  }

  void _watchFeeds() {
    final feeds = widget.initialFeeds;
    _feedsReady = feeds == null || feeds.isEmpty;
    if (feeds == null || feeds.isEmpty) return;
    Future.wait(feeds).then((_) {
      if (mounted && listEquals(widget.initialFeeds, feeds)) {
        setState(() => _feedsReady = true);
      }
    });
  }

  bool _idle(PlayerCubit? player) =>
      player == null ||
      (!player.isClosed &&
          !player.state.isPip &&
          (player.state.isMini || player.state.isHidden) &&
          !player.state.recoveringPlayback &&
          !player.state.isClosing &&
          !player.isMusicPlaybackLoading &&
          player.state.mediaEvent.state != MediaState.loading);

  @override
  void dispose() {
    _seed?._stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppCubit>();
    final player = context.read<PlayerCubit?>();
    final network = player?.musicPrefetchNetworkPolicy ??
        MusicPrefetchNetworkPolicy.instance;
    final idle = context.select(_idle);
    final sections =
        context.watch<SettingsCubit>().state.musicLayout.homeSections;
    final discover = sections.contains(const MusicHomeSection.discover());
    final enabled = widget.enabled &&
        (discover || sections.contains(const MusicHomeSection.listenNow()));
    return ListenableBuilder(
        listenable: Listenable.merge([
          network,
          MusicStartupPriority.active,
          InstanceActivityPreferences.revision,
          musicHistoryPrivacyRevision,
          NetworkProxy.instance.changes
        ]),
        builder: (context, child) {
          final owner = db;
          final api = service;
          final revision = api.sessionRevision;
          final state = app.state;
          final profile = state.profileId;
          final proxy = NetworkProxy.instance;
          final route = proxy.changes.value;
          final privacy = musicHistoryPrivacyRevision.value;
          if (!enabled ||
              state.globalLoading ||
              state.sessionRecoveryRequired ||
              owner.profileId != profile ||
              owner.musicHistoryRecordingPaused ||
              proxy.isChanging) {
            _seed?._stop();
            _seed = null;
            _scope = null;
            return _MusicHomeScope(seed: null, child: child!);
          }
          final primary = ActivityInstanceRoute.primaryFor(
              owner, InstanceActivity.music, state.server);
          final country = owner.getSettings(browsingCountry)?.value ?? 'US';
          final filters = MusicDiscoverCache.filterFingerprint(owner);
          final scope = (
            owner,
            profile,
            api,
            revision,
            state.sessionRevision,
            state.server,
            primary,
            country,
            filters,
            route,
            privacy,
            discover
          );
          bool current() =>
              mounted &&
              _scope == scope &&
              identical(db, owner) &&
              owner.profileId == profile &&
              identical(service, api) &&
              api.sessionRevision == revision &&
              !app.isClosed &&
              !app.state.globalLoading &&
              !app.state.sessionRecoveryRequired &&
              app.state.profileId == profile &&
              app.state.server == state.server &&
              app.state.sessionRevision == state.sessionRevision &&
              !proxy.isChanging &&
              proxy.changes.value == route &&
              musicHistoryPrivacyRevision.value == privacy &&
              !owner.musicHistoryRecordingPaused &&
              ActivityInstanceRoute.primaryFor(
                      owner, InstanceActivity.music, state.server) ==
                  primary;
          if (_scope != scope) {
            _seed?._stop();
            _scope = scope;
            _seed = MusicHomeSeed._(
                owner, current, discover ? primary : null, country, filters);
          }
          final seed = _seed!;
          seed._artwork =
              context.read<MusicArtworkCache?>() ?? musicArtworkCache;
          seed._imageSize = musicDiscoveryArtworkSize(
              MediaQuery.maybeSizeOf(context)?.width ?? 0,
              MediaQuery.maybeDevicePixelRatioOf(context) ?? 1);
          bool permitted() =>
              mounted &&
              widget.foreground &&
              _idle(player) &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed &&
              !MusicStartupPriority.active.value &&
              network.value == MusicPrefetchAdmission.allowed;
          if (!widget.foreground ||
              !idle ||
              MusicStartupPriority.active.value) {
            seed._stop();
          } else if (_feedsReady) {
            seed._schedule(permitted, network.wifiAvailable,
                afterFeeds: widget.initialFeeds != null);
          } else {
            seed._cancelIdle();
          }
          return _MusicHomeScope(
              seed: seed,
              prepare: () {
                seed._startDiscovery(permitted, network.wifiAvailable,
                    navigating: true);
                if (player != null && permitted()) {
                  seed._preparePlayer(player);
                }
              },
              child: child!);
        },
        child: widget.child);
  }
}

/// A single session's first page and most recent local ranking. A visible
/// consumer can join a pending request; a failed warm-up never owns the page.
class MusicHomeSeed {
  MusicHomeSeed._(
      this._owner, this._current, this._server, this._country, this._filters)
      : _engine = RecommendationService.forProfile(_owner, _owner.profileId);

  final IDbClient _owner;
  final bool Function() _current;
  final Server? _server;
  final String _country;
  final String _filters;
  final RecommendationService _engine;
  Timer? _timer;
  ({PlayerCubit owner, VoidCallback release, Timer expiry})? _navigationPlayer;
  bool _visited = false;
  bool _preparedLocal = false;
  // The pre-visit privacy allowance is shared by partial replies and retries.
  final _openingIds = <String>{};
  final _pictureIds = <String>{};
  late MusicArtworkCache _artwork;
  late double _imageSize;
  static const _mobileOpeningLimit = 2;
  HttpRequestCancellation? _request;
  Future<List<MusicTrack>?>? _discovery;
  List<MusicTrack>? _partial;
  void Function(List<MusicTrack>)? _showPartial;
  bool Function()? _handoffCurrent;
  Stopwatch? _refusalAge;
  DateTime? _started;
  Object? _rankScope;
  DateTime? _rankedAt;
  Future<RecommendationResult<MusicTrack>>? _rank;
  static const _music = RecommendationDomain.music;

  // Only explicit navigation can own the empty player. A cancelled transition
  // or a different destination may never mount the Discover shelf.
  void _preparePlayer(PlayerCubit player) {
    if (_visited ||
        _server == null ||
        _navigationPlayer != null ||
        !_current()) {
      return;
    }
    final release = player.prepareDiscoveryPlayer();
    if (release == null) return;
    _navigationPlayer = (
      owner: player,
      release: release,
      expiry: Timer(const Duration(seconds: 1), _releaseUnclaimed)
    );
  }

  VoidCallback? takeDiscoveryPlayer(PlayerCubit? player) {
    final pending = _navigationPlayer;
    if (pending == null) return null;
    if (!identical(pending.owner, player) || !_current()) {
      _releaseUnclaimed();
      return null;
    }
    _navigationPlayer = null;
    pending.expiry.cancel();
    return pending.release;
  }

  void _releaseUnclaimed() {
    final pending = _navigationPlayer;
    _navigationPlayer = null;
    pending?.expiry.cancel();
    pending?.release();
  }

  void _cancelIdle() {
    _timer?.cancel();
    _timer = null;
  }

  void visit() {
    _visited = true;
    _cancelIdle();
  }

  void _stop() {
    _releaseUnclaimed();
    _cancelIdle();
    _interrupt();
  }

  void _interrupt() {
    final request = _request;
    if (request == null) return;
    // A deliberate interruption can be retried on the next idle window.
    // Completed work and genuine server refusals stay available to the page.
    _request = null;
    _discovery = null;
    _partial = null;
    _showPartial = null;
    _handoffCurrent = null;
    request.cancel();
  }

  void _schedule(bool Function() permitted, ValueListenable<bool> wifi,
      {required bool afterFeeds}) {
    if (!permitted()) {
      _releaseUnclaimed();
      _interrupt();
    }
    if (_visited ||
        _timer != null ||
        _discovery != null ||
        (_preparedLocal && (!permitted() || _server == null))) {
      return;
    }
    // Standalone Music hosts lack the Home feed completion signals.
    _timer = Timer(afterFeeds ? Duration.zero : const Duration(seconds: 2), () {
      _timer = null;
      if (_visited || !_current() || MusicStartupPriority.active.value) return;
      if (!_preparedLocal && _engine.learningEnabled(_music)) {
        final local =
            RecommendationCandidates(_owner, isCurrent: _current).localMusic();
        if (local.isNotEmpty) rank(local, const {}).ignore();
      }
      _preparedLocal = true;
      _startDiscovery(permitted, wifi);
    });
  }

  void _startDiscovery(bool Function() permitted, ValueListenable<bool> wifi,
      {bool navigating = false}) {
    final server = _server;
    if (_visited ||
        _discovery != null ||
        !_current() ||
        !permitted() ||
        server == null ||
        service.musicSpeculationCooldown(server) != null ||
        _hasInterests) {
      return;
    }
    _timer?.cancel();
    _timer = null;
    final cache = MusicDiscoverCache.forProfile(_owner, _owner.profileId,
        source: server,
        country: _country,
        filters: _filters,
        proxy: NetworkProxy.instance.config);
    final fresh =
        !recommendationsDue(cache.songsUpdatedAt(null), DateTime.now());
    // The visible grid restores its own cache and owns its audio checks.
    if (navigating && fresh) return;
    final cached = fresh ? cache.readSongs(null) : null;
    _started = DateTime.now();
    _refusalAge = null;
    final cancel = _request = HttpRequestCancellation();
    final catalog = musicCatalogService;
    final generation = _engine.generation(_music);
    final interests = _engine.interestsRevision(_music);
    bool current() =>
        !cancel.isCancelled &&
        _current() &&
        _handoffCurrent?.call() != false &&
        permitted() &&
        identical(catalog, musicCatalogService) &&
        generation == _engine.generation(_music) &&
        interests == _engine.interestsRevision(_music);
    // A connection can leave Wi-Fi without changing the general network
    // policy. Cancel only the extra samples in that case. The catalog and
    // initial pair still follow the user's download network preference.
    final extra = HttpRequestCancellation();
    void requireWifi() {
      if (!wifi.value) extra.cancel();
    }

    requireWifi();
    wifi.addListener(requireWifi);
    cancel.onCancel(() {
      wifi.removeListener(requireWifi);
      extra.cancel();
    });
    // Handoff can finish as soon as the metadata is complete. Keep the
    // cancellation scope until any shared audio checks have also settled.
    final ready = Completer<List<MusicTrack>>();
    final work = cancel.run(() => MusicStartupBudget.speculate(
        () => _prepare(catalog, cached, current, ready, extra)));
    const window = Duration(seconds: 15);
    final request = work.timeout(window, onTimeout: () {
      // Allow one more window for a visible reader or a Wi-Fi grid
      // already making progress. A stalled lookup still expires promptly.
      final warmingGrid = !extra.isCancelled &&
          (cached != null || ready.isCompleted || (_partial?.length ?? 0) > 1);
      if (!current() || (_showPartial == null && !warmingGrid)) return null;
      return work.timeout(window, onTimeout: () => null);
    }).whenComplete(() {
      cancel.cancel();
      if (identical(_request, cancel)) {
        _request = null;
        _partial = null;
        _showPartial = null;
        _handoffCurrent = null;
      }
    });
    _discovery = Future.any<List<MusicTrack>?>([ready.future, request])
      ..ignore();
  }

  bool get _hasInterests =>
      _engine.canDiscoverInterests(_music) &&
      (_engine.explicitInterests(_music).isNotEmpty ||
          _engine.subscriptionInterests(_music).isNotEmpty);

  Future<List<MusicTrack>?> _prepare(
      MusicCatalogService catalog,
      List<MusicTrack>? cached,
      bool Function() current,
      Completer<List<MusicTrack>> ready,
      HttpRequestCancellation extra) async {
    try {
      InvidiousServiceError? refusal;
      final proof =
          MusicRecommendationPlayability.forProfile(_owner, _owner.profileId);
      final route = proof.routeFailureRevision;
      final checks = <Future<void>>[];
      final queue = <MusicTrack>[];
      final queued = <String>{};
      final incompleteMetadata = MusicMetadataFailures();
      var next = 0;
      var running = 0;
      var pictureIndex = 0;
      var loadingPictures = false;
      var picturesFailed = false;

      bool canStart() =>
          current() &&
          refusal == null &&
          !incompleteMetadata.exhausted &&
          _showPartial == null &&
          route == proof.routeFailureRevision &&
          service.musicSpeculationCooldown(_server!) == null;
      bool canVerify() =>
          _openingIds.length <
              (extra.isCancelled
                  ? _mobileOpeningLimit
                  : musicDiscoveryPageSize) &&
          canStart();

      bool canLoadPictures() =>
          !_visited &&
          !picturesFailed &&
          !extra.isCancelled &&
          _imageSize > 0 &&
          _pictureIds.length < musicDiscoveryPageSize &&
          canStart();

      Future<void> loadPictures() async {
        try {
          final server = _server!;
          while (pictureIndex < queue.length && canLoadPictures()) {
            final song = queue[pictureIndex++];
            if (proof.isKnownUnplayable(song.toVideo())) continue;
            final image = ImageObject.getThumbnailUrlsForSize(
                    song.displayThumbnails,
                    width: _imageSize,
                    height: _imageSize)
                .firstOrNull;
            if (image == null) continue;
            final url = invidiousImageUrl(image, server);
            if (url == null ||
                !isInvidiousThumbnailUrl(url) ||
                Uri.parse(url).origin != Uri.parse(server.url).origin ||
                !_pictureIds.add(song.videoId)) {
              continue;
            }
            try {
              final key = invidiousImageCacheKey(url, server);
              await _artwork
                  .catalogManager(_owner.profileId)
                  .getFileStream(url,
                      key: 'music-artwork:$key',
                      headers: invidiousImageHeaders(url, server))
                  .drain<void>();
            } on HttpExceptionWithStatus catch (error) {
              if (error.statusCode != 404 && error.statusCode != 410) rethrow;
            }
          }
        } on Object {
          // Stop this batch on a network or cache failure. The visible grid
          // still owns normal retries and alternate renditions.
          picturesFailed = true;
        } finally {
          loadingPictures = false;
        }
      }

      // Give each opening its own verification deadline after a slot is
      // available. A single batch is capped at eight and can time out while
      // waiting for its first songs to finish.
      Future<void> drain() async {
        try {
          while (next < queue.length && canVerify()) {
            final song = queue[next++];
            final video = song.toVideo();
            if (proof.isKnownPlayable(video) ||
                proof.isKnownUnplayable(video) ||
                !_openingIds.add(song.videoId)) {
              continue;
            }
            Future<List<MusicTrack>> verify() => proof.filter([song],
                toVideo: (song) => song.toVideo(),
                onMetadataResult: incompleteMetadata.record,
                isCurrent: () => current() && refusal == null);
            if (_openingIds.length <= _mobileOpeningLimit) {
              await verify();
            } else {
              await extra.run(verify);
            }
          }
        } finally {
          running--;
        }
      }

      void prepareOpenings(List<MusicTrack> rows) {
        if (!canStart()) return;
        queue.addAll(_engine
            .eligibleMusic(rows)
            .where((song) => song.isListed == true && song.watchSource == null)
            .take(musicDiscoveryPageSize)
            .where((song) => queued.add(song.videoId)));
        if (!loadingPictures &&
            pictureIndex < queue.length &&
            canLoadPictures()) {
          loadingPictures = true;
          checks.add(Future<void>.microtask(loadPictures)..ignore());
        }
        // A visible-page handoff in this frame gets first choice. Checks
        // already running can still be joined by the page's filter.
        while (next < queue.length &&
            canVerify() &&
            running < MusicRecommendationPlayability.maximumConcurrent) {
          running++;
          checks.add(Future<void>.microtask(drain)..ignore());
        }
      }

      final songs = cached ??
          await catalog.getDiscoverySongs(
              includePlaybackWindow: true,
              gridSlotsNeeded: (tracks) =>
                  musicDiscoveryPageSize -
                  _engine
                      .eligibleMusic(tracks)
                      .where((song) => !proof.isKnownUnplayable(song.toVideo()))
                      .length,
              isCurrent: current,
              onPartialResults: (snapshot) {
                if (!current() || refusal != null) return;
                _partial = snapshot;
                _showPartial?.call(snapshot);
                prepareOpenings(snapshot);
              },
              onInstanceFailure: (error) => refusal = error);
      if (!current()) return null;
      if (refusal case final error?) throw error;
      if (cached == null) {
        _partial = songs;
        ready.complete(songs);
      }
      prepareOpenings(songs);
      await Future.wait(checks);
      // The page reads existing cache rows itself and owns their original
      // timestamp. Checking a stream never renews the recommendation list.
      return null;
    } on Object catch (error) {
      if (current() &&
          (musicDiscoveryMustStop(error) ||
              isMusicGatewayAccessFailure(error))) {
        _refusalAge = WidgetsBinding.instance.samplingClock.stopwatch()
          ..start();
        if (error is MusicDiscoveryIncomplete &&
            _showPartial == null &&
            _partial != null) {
          throw MusicDiscoveryIncomplete(previews: _partial!);
        }
        rethrow;
      }
      return null;
    }
  }

  Future<List<MusicTrack>?>? takeDiscovery(
      {bool Function()? isCurrent,
      void Function(List<MusicTrack>)? onPartialResults}) {
    visit();
    final pending = _discovery;
    _discovery = null;
    if (pending == null ||
        !_current() ||
        isCurrent?.call() == false ||
        _hasInterests ||
        recommendationsDue(_started, DateTime.now())) {
      return null;
    }
    if (onPartialResults != null && _request != null) {
      // Keep visible work in the page's zone, outside the speculative
      // cancellation token and budget. Replay any already received rows.
      _handoffCurrent =
          isCurrent == null ? null : Zone.current.bindCallback(isCurrent);
      _showPartial = Zone.current.bindUnaryCallback(onPartialResults);
      if (_partial case final rows?) onPartialResults(rows);
    }
    return _join(
        pending, isCurrent, _request == null ? onPartialResults : null);
  }

  Future<List<MusicTrack>?> _join(
      Future<List<MusicTrack>?> pending,
      bool Function()? isCurrent,
      void Function(List<MusicTrack>)? replay) async {
    try {
      return await pending;
    } on Object catch (error) {
      // Retry-After starts at the response, even if Music opens much later.
      // Without a retry window only coalesce refusals from the same attempt.
      final elapsed = _refusalAge?.elapsed ?? Duration.zero;
      final delay = error is InvidiousServiceError
          ? error.localRetryAfterFor(_server?.url)
          : null;
      if (delay == null || delay <= Duration.zero) {
        if (elapsed >= const Duration(seconds: 15)) return null;
        if (error is MusicDiscoveryIncomplete &&
            error.previews.isNotEmpty &&
            _current() &&
            isCurrent?.call() != false) {
          replay?.call(error.previews);
        }
        rethrow;
      }
      if (elapsed >= delay) return null;
      if (error is MusicDiscoveryBackoff) {
        throw MusicDiscoveryBackoff(delay - elapsed);
      }
      if (error is RecordingRetryCooldown) {
        throw RecordingRetryCooldown(delay - elapsed);
      }
      if (error is InvidiousServiceError) {
        throw InvidiousServiceError(error.message,
            statusCode: error.statusCode,
            responseWasHtml: error.responseWasHtml,
            retryAfter: delay - elapsed,
            retryAfterIsInvalid: error.retryAfterIsInvalid,
            errorCode: error.errorCode,
            isGatewayResponse: error.isGatewayResponse);
      }
      rethrow;
    }
  }

  Future<RecommendationResult<MusicTrack>> rank(
      List<MusicTrack> tracks, Map<String, String> channels) async {
    if (!_current()) return const RecommendationResult.cancelled();
    final scope = (
      _engine.generation(_music),
      _engine.musicDismissalRevision,
      _engine.interestsRevision(_music),
      communityFilters.revision,
      _owner.getSettings(recommendationSettingName(_music))?.value,
    );
    final inputs = [
      for (final row in tracks) RecommendationCandidate.music(row).data
    ];
    final key = [scope, inputs, Map.of(channels)];
    var work = _rank;
    if (work == null ||
        recommendationsDue(_rankedAt, DateTime.now()) ||
        !const DeepCollectionEquality().equals(_rankScope, key)) {
      _rankScope = key;
      _rankedAt = DateTime.now();
      work = _rank = _engine.rankMusic(tracks, subscriptionChannels: channels);
    }
    final result = await work;
    if (!result.available && identical(work, _rank)) _rank = null;
    if (!_current()) return const RecommendationResult.cancelled();
    if (!result.available) return result;
    final latest = {
      for (final track in _engine.eligibleMusic(tracks)) track.videoId: track
    };
    return RecommendationResult(
        available: true,
        summary: result.summary,
        items: [
          for (final row in result.items)
            if (latest[row.item.videoId] case final track?)
              RecommendedItem(track, score: row.score, reason: row.reason)
        ]);
  }
}
