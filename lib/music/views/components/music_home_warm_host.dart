import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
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
import '../../../videos/models/db/progress.dart';
import '../../models/music_layout.dart';
import '../../models/music_track.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_discover_cache.dart';
import '../../services/music_prefetch_network_policy.dart';
import '../../services/music_recommendation_playability.dart';

/// Prepares only the initial Music shelf. No hidden page, artist or interest
/// searches, media player, impression tracking or pagination.
class MusicHomeWarmHost extends StatefulWidget {
  const MusicHomeWarmHost(
      {super.key,
      required this.enabled,
      required this.foreground,
      required this.child});
  final bool enabled;
  final bool foreground;
  final Widget child;

  static MusicHomeSeed? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MusicHomeScope>()?.seed;

  @override
  State<MusicHomeWarmHost> createState() => _MusicHomeWarmHostState();
}

class _MusicHomeScope extends InheritedWidget {
  const _MusicHomeScope({required this.seed, required super.child});
  final MusicHomeSeed? seed;

  @override
  bool updateShouldNotify(_MusicHomeScope oldWidget) => seed != oldWidget.seed;
}

class _MusicHomeWarmHostState extends State<MusicHomeWarmHost> {
  Object? _scope;
  MusicHomeSeed? _seed;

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
          final seed = _seed;
          if (seed != null) {
            bool permitted() =>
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
            } else {
              seed._schedule(permitted);
            }
          }
          return _MusicHomeScope(seed: seed, child: child!);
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
  bool _visited = false;
  bool _preparedLocal = false;
  HttpRequestCancellation? _request;
  Future<List<MusicTrack>?>? _discovery;
  List<MusicTrack>? _partial;
  void Function(List<MusicTrack>)? _showPartial;
  Stopwatch? _refusalAge;
  DateTime? _started;
  Object? _rankScope;
  DateTime? _rankedAt;
  Future<RecommendationResult<MusicTrack>>? _rank;
  static const _music = RecommendationDomain.music;

  void visit() {
    _visited = true;
    _timer?.cancel();
    _timer = null;
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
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
    request.cancel();
  }

  void _schedule(bool Function() permitted) {
    if (!permitted()) _interrupt();
    if (_visited ||
        _timer != null ||
        _discovery != null ||
        (_preparedLocal && (!permitted() || _server == null))) {
      return;
    }
    _timer = Timer(const Duration(seconds: 2), () {
      _timer = null;
      if (_visited || !_current() || MusicStartupPriority.active.value) return;
      if (!_preparedLocal && _engine.learningEnabled(_music)) {
        final local =
            RecommendationCandidates(_owner, isCurrent: _current).localMusic();
        if (local.isNotEmpty) rank(local, const {}).ignore();
      }
      _preparedLocal = true;
      final server = _server;
      if (!permitted() ||
          server == null ||
          service.musicSpeculationCooldown(server) != null ||
          _hasInterests) {
        return;
      }
      final cache = MusicDiscoverCache.forProfile(_owner, _owner.profileId,
          source: server,
          country: _country,
          filters: _filters,
          proxy: NetworkProxy.instance.config);
      final cached =
          recommendationsDue(cache.songsUpdatedAt(null), DateTime.now())
              ? null
              : cache.readSongs(null);
      _started = DateTime.now();
      _refusalAge = null;
      final cancel = _request = HttpRequestCancellation();
      final catalog = musicCatalogService;
      final generation = _engine.generation(_music);
      final interests = _engine.interestsRevision(_music);
      bool current() =>
          !cancel.isCancelled &&
          _current() &&
          permitted() &&
          identical(catalog, musicCatalogService) &&
          generation == _engine.generation(_music) &&
          interests == _engine.interestsRevision(_music);
      final request = _discovery = cancel
          .run(() => MusicStartupBudget.speculate(
              () => _prepare(catalog, cached, current)))
          .timeout(const Duration(seconds: 15), onTimeout: () {
        cancel.cancel();
        return null;
      }).whenComplete(() {
        if (identical(_request, cancel)) {
          _request = null;
          _partial = null;
          _showPartial = null;
        }
      });
      request.ignore();
    });
  }

  bool get _hasInterests =>
      _engine.canDiscoverInterests(_music) &&
      (_engine.explicitInterests(_music).isNotEmpty ||
          _engine.subscriptionInterests(_music).isNotEmpty);

  Future<List<MusicTrack>?> _prepare(MusicCatalogService catalog,
      List<MusicTrack>? cached, bool Function() current) async {
    try {
      InvidiousServiceError? refusal;
      final songs = cached ??
          await catalog.getDiscoverySongs(
              includePlaybackWindow: true,
              isCurrent: current,
              onPartialResults: (snapshot) {
                if (!current() || refusal != null) return;
                _partial = snapshot;
                _showPartial?.call(snapshot);
              },
              onInstanceFailure: (error) => refusal = error);
      if (!current()) return null;
      if (refusal case final error?) throw error;
      // A visible page has its own verification window. Hand it the metadata
      // now, even when the optional background checks haven't started yet.
      if (cached == null) {
        if (_showPartial != null) return songs;
        _partial = songs;
      }
      // Check a small leading set, leaving the visible page to rank and
      // verify its full window against current exclusions.
      final proof =
          MusicRecommendationPlayability.forProfile(_owner, _owner.profileId);
      await proof.filter(
          _engine
              .eligibleMusic(songs)
              .where(
                  (song) => song.isListed == true && song.watchSource == null)
              .take(2),
          toVideo: (song) => song.toVideo(),
          isCurrent: current);
      // The page reads existing cache rows itself and owns their original
      // timestamp. Checking a stream never renews the recommendation list.
      return cached == null && current() ? songs : null;
    } on Object catch (error) {
      if (current() &&
          (musicDiscoveryMustStop(error) ||
              isMusicGatewayAccessFailure(error))) {
        _refusalAge = WidgetsBinding.instance.samplingClock.stopwatch()
          ..start();
        rethrow;
      }
      return null;
    }
  }

  Future<List<MusicTrack>?>? takeDiscovery(
      {void Function(List<MusicTrack>)? onPartialResults}) {
    visit();
    final pending = _discovery;
    _discovery = null;
    if (pending == null ||
        !_current() ||
        _hasInterests ||
        recommendationsDue(_started, DateTime.now())) {
      return null;
    }
    if (onPartialResults != null && _request != null) {
      // Keep visible work in the page's zone, outside the speculative
      // cancellation token and budget. Replay any already received rows.
      _showPartial = Zone.current.bindUnaryCallback(onPartialResults);
      if (_partial case final rows?) onPartialResults(rows);
    }
    return _join(pending);
  }

  Future<List<MusicTrack>?> _join(Future<List<MusicTrack>?> pending) async {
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
        rethrow;
      }
      if (elapsed >= delay) return null;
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
