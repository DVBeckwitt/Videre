import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../globals.dart' show service;
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../player/models/music_startup_priority.dart';
import '../../../recommendations/recommendation_service.dart';
import '../../../service.dart' show PreparedMusicMetadata;
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../models/music_track.dart';
import '../../services/music_catalog_service.dart';
import '../../services/music_discovery_sources.dart';
import '../../services/music_genre_recording.dart';
import '../../services/music_recommendation_playability.dart';
import '../../services/music_visibility.dart';
import 'music_recommendation_collection.dart';

/// Loads the full collection only while the selected genre is on screen.
class MusicGenreCollection extends StatefulWidget {
  const MusicGenreCollection({
    super.key,
    required this.genre,
    required this.title,
    required this.collectionId,
    required this.tracks,
    required this.playability,
    required this.eligible,
    required this.isCurrent,
    required this.changes,
    this.snooze,
    this.retryAt,
    this.serverUrl,
    this.chart,
    required this.visiblePlaylistTracks,
  });

  final String genre;
  final String title;
  final String collectionId;
  final List<MusicTrack> tracks;
  final MusicRecommendationPlayability playability;
  final List<MusicTrack> Function(Iterable<MusicTrack>) eligible;
  final bool Function() isCurrent;
  final Listenable changes;
  final MusicVisibility? snooze;
  final DateTime? retryAt;
  final String? serverUrl;

  /// The chart supplies candidates in publisher order. Each recording must
  /// pass the current Music connection's opening check before it counts.
  final ({String id, Future<void> Function() invalidate})? chart;
  final List<MusicTrack> Function(Iterable<MusicTrack>) visiblePlaylistTracks;

  static List<MusicTrack> visibleSongs(
      RecommendationService recommendations, Iterable<MusicTrack> songs) {
    final rows = songs.toList(growable: false);
    return recommendations.eligibleMusic(rows, limit: rows.length);
  }

  @override
  State<MusicGenreCollection> createState() => _MusicGenreCollectionState();
}

enum _GenreLoad { pending, loading, finished, failed, rateLimited, incomplete }

// Retain the first playable copy, but remember any release evidence from a
// matching copy. An unlabelled video cannot bridge two different albums.
class _GenreSlot {
  final MusicTrack first;
  String? release;
  String album;

  _GenreSlot(this.first, this.album) : release = first.albumPlaylistId;

  bool accepts(MusicTrack track, String name) {
    final id = track.albumPlaylistId;
    if (release != null && id != null && release != id ||
        album.isNotEmpty && name.isNotEmpty && album != name) {
      return false;
    }
    if (!sameDiscoveryRecording(first.toVideo(), track.toVideo(),
        verifiedPublishers: {
          if (first.verifiedRecordingPublisher) first.videoId,
          if (track.verifiedRecordingPublisher) track.videoId,
        })) {
      return false;
    }
    release ??= id;
    if (album.isEmpty) album = name;
    return true;
  }
}

class _MusicGenreCollectionState extends State<MusicGenreCollection>
    with WidgetsBindingObserver {
  late List<MusicTrack> _tracks = widget.tracks;
  List<MusicTrack>? _ranked;
  List<MusicTrack>? _editorial;
  // Retain raw metadata for retries, separate from verified collection rows.
  final _confirmed = <String>{};
  Set<String> _warm = const {};
  List<MusicTrack>? _partial;
  ({int count, int route})? _completed;
  late final _continuation = MusicGenreContinuation(
    onReset: () {
      if (mounted) setState(() => _tracks = const []);
    },
    isAdmissionCurrent: (song) =>
        widget.playability.isKnownPlayable(song.toVideo()),
    visiblePreview: (id) => widget.tracks
        .where((song) =>
            song.videoId == id &&
            widget.visiblePlaylistTracks([song]).isNotEmpty)
        .firstOrNull,
  );
  var _load = _GenreLoad.pending;
  int _request = 0;
  late bool _foreground;
  Timer? _cooldown;
  Timer? _resume;
  ({int route, Set<String>? ids})? _retry;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _waitForRetry(widget.retryAt?.difference(DateTime.now()));
    WidgetsBinding.instance.addObserver(this);
    widget.changes.addListener(_refill);
  }

  @override
  void didUpdateWidget(MusicGenreCollection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      oldWidget.changes.removeListener(_refill);
      widget.changes.addListener(_refill);
    }
  }

  void _refill() {
    final count = _completed?.count ?? 0;
    if (!mounted || count == 0 || _load != _GenreLoad.finished) {
      return;
    }
    // A decoder failure, a hidden row or expiring evidence can free a slot.
    // Recheck on return from a covered route, never on a retired connection.
    if (widget.isCurrent() && _eligible(_tracks).length < count) {
      setState(() {
        _resume?.cancel();
        if (_retry?.route == widget.playability.routeFailureRevision) {
          _retry = null;
        }
        _load = _GenreLoad.pending;
      });
    }
  }

  void _waitForRetry(Duration? delay) {
    if (delay == null || delay <= Duration.zero) return;
    _cooldown?.cancel();
    _cooldown = Timer(delay, () {
      if (mounted) setState(() => _cooldown = null);
    });
  }

  void _recover(Object error) {
    final instance = error is InvidiousServiceError ? error : null;
    final delay = instance?.localRetryAfterFor(widget.serverUrl);
    _waitForRetry(delay);
    if (_retry != null || isMusicGatewayAccessFailure(error)) return;
    if (instance != null &&
        (instance.isGatewayResponse ||
            instance.retryAfterIsInvalid ||
            instance.errorCode == 'Invalid scope' ||
            instance.message == 'Invalid scope')) {
      return;
    }
    final timed = delay != null && delay > Duration.zero;
    final retryAfter = timed &&
        (instance?.isRateLimited == true ||
            instance?.statusCode == 500 ||
            error is MusicDiscoveryBackoff);
    if (!retryAfter && !isMusicBrowseConnectionFailure(error)) return;
    // A connection loss still permits an immediate manual Retry. A server
    // delay also locks that button until the instance allows another request.
    _resumeAfter(timed ? delay : const Duration(seconds: 10));
  }

  void _resumeAfter(Duration delay, {Set<String>? ids}) {
    final request = _request;
    _retry = (route: widget.playability.routeFailureRevision, ids: ids);
    _resume?.cancel();
    _resume = Timer(delay, () {
      // A covered route can become eligible for retry, but only build()
      // may start the request once the genre is visible again.
      if (!mounted || request != _request) return;
      setState(() => _load = _GenreLoad.pending);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground != foreground) {
      setState(() {
        _foreground = foreground;
        if (!foreground) _suspend();
      });
    }
  }

  void _suspend() {
    if (_load != _GenreLoad.loading) return;
    _request++;
    _load = _GenreLoad.pending;
  }

  @override
  void dispose() {
    _resume?.cancel();
    _cooldown?.cancel();
    widget.changes.removeListener(_refill);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool get _visible =>
      mounted &&
      _foreground &&
      widget.isCurrent() &&
      TickerMode.of(context) &&
      ModalRoute.isCurrentOf(context) != false;

  final _recordings = Expando<DiscoveryRecordingIdentity>();

  // The playback policy compares audio copies. A verified video may also
  // carry a short intro. Compare only matching credits and titles, after
  // eligibility, so a rejected copy cannot displace a playable alternative.
  List<MusicTrack> _distinct(Iterable<MusicTrack> playable) {
    final slots = <MusicTrack>[];
    final groups = <(String, String, String), List<_GenreSlot>>{};
    for (final track in playable) {
      if (track.isArtTrack || track.verifiedRecordingPublisher) {
        final identity =
            _recordings[track] ??= discoveryRecordingIdentity(track.toVideo());
        if (identity != null) {
          final key = (identity.channel, identity.artist, identity.title);
          final versions = groups.putIfAbsent(key, () => []);
          if (versions.any((slot) => slot.accepts(track, identity.album))) {
            continue;
          }
          versions.add(_GenreSlot(track, identity.album));
        }
      }
      slots.add(track);
      if (slots.length == musicGenreCollectionLimit) break;
    }
    return slots;
  }

  List<MusicTrack> _eligible(Iterable<MusicTrack> tracks,
      {Set<String> warm = const {}, bool priorityOnly = false}) {
    final singles = widget.playability.individualGenreSongs;
    // Each visibility filter reads the profile's recommendation snapshot.
    final candidates = singles(tracks);
    final approved =
        candidates.isEmpty ? candidates : widget.eligible(candidates);
    if (_confirmed.isEmpty && warm.isEmpty) {
      return _distinct(approved);
    }
    Iterable<MusicTrack> checked(List<MusicTrack>? source) {
      if (source == null) return const [];
      final rows = singles(source.where((track) =>
          _confirmed.contains(track.videoId) || warm.contains(track.videoId)));
      // Admission already checked visibility. Only the cache hint can
      // reuse it. Display and the 50-song limit use current filters.
      return priorityOnly || rows.isEmpty
          ? rows
          : widget.visiblePlaylistTracks(rows);
    }

    final seen = <String>{};
    final ordered = checked(_ranked)
        .followedBy(approved)
        .followedBy(checked(_editorial ?? _partial))
        .where((song) => seen.add(song.videoId));
    return _distinct(widget.playability.knownPlayable(ordered,
        toVideo: (song) => song.toVideo(), preferEquivalentVersions: true));
  }

  Future<List<MusicTrack>?> _optionalPlaylist(
      Future<List<MusicTrack>> Function() read) async {
    try {
      return await read();
    } on InvidiousServiceError catch (error) {
      if (!isMissingMusicPlaylist(error)) rethrow;
      return null;
    } on MusicCatalogUnsupported {
      return null;
    }
  }

  Future<void> _fetch(int request) async {
    bool current() =>
        request == _request && _load == _GenreLoad.loading && _visible;
    if (!current()) return;
    // Keep verified previews and earlier partial results usable on a retry.
    List<MusicTrack> merged(Iterable<MusicTrack> found) {
      final ids = <String>{};
      return [
        for (final song in found.followedBy(_tracks))
          if (ids.add(song.videoId)) song,
      ];
    }

    void publish(List<MusicTrack> found) {
      if (!current()) return;
      setState(() => _tracks = merged(found));
    }

    final proof = widget.playability;
    final route =
        _retry?.route ?? _completed?.route ?? proof.routeFailureRevision;
    bool sameRoute() => proof.routeFailureRevision == route;
    bool catalogCurrent() => current() && sameRoute();
    InvidiousServiceError routeFailure() => proof.routeFailureTransient
        ? MusicDiscoveryBackoff(MusicRecommendationPlayability.unknownLifetime)
        : InvidiousServiceError(
            'The Music connection could not verify an opening.',
            retryAfter: proof.routeFailureRetryAfter);

    try {
      void checkRoute() {
        if (!sameRoute()) throw routeFailure();
      }

      checkRoute();
      final stalled = <String>{};
      var retryDelay = Duration.zero;
      Future<List<MusicTrack>> verify(List<MusicTrack> batch,
              {VoidCallback? onMetadataServerError}) =>
          MusicStartupPriority.runBackground(
            checkCurrent: () async {
              if (!current()) throw const HttpRequestCancelled();
              checkRoute();
            },
            read: () async {
              final allowed = _retry?.ids;
              if (allowed != null &&
                  batch.length == 1 &&
                  !allowed.contains(batch.single.videoId)) {
                return proof.isKnownPlayable(batch.single.toVideo())
                    ? batch
                    : MusicGenreAdmissionInconclusive();
              }
              final cancellation = HttpRequestCancellation.current;
              var failed = false;
              final playable = await proof.filter(batch,
                  discovery: true,
                  onMetadataServerError: () => failed = true,
                  toVideo: (song) => song.toVideo(),
                  isCurrent: () =>
                      catalogCurrent() && cancellation?.isCancelled != true);
              // A preempted filter can return an empty result on cancellation.
              cancellation?.throwIfCancelled();
              checkRoute();
              if (failed) onMetadataServerError?.call();
              if (_retry == null && playable.isEmpty && batch.length == 1) {
                final song = batch.single;
                // A shared metadata deadline leaves no cached observation.
                final delay = proof.remainingMetadataBackoff(song.toVideo()) ??
                    (failed
                        ? MusicRecommendationPlayability.unknownLifetime
                        : null);
                if (delay != null) {
                  stalled.add(song.videoId);
                  if (delay > retryDelay) retryDelay = delay;
                }
              }
              return playable;
            },
          );

      final inspected = <String>{};
      int countSlots(Iterable<MusicTrack> tracks, {bool priorityOnly = false}) {
        final slots = _eligible(tracks, priorityOnly: priorityOnly);
        if (current()) {
          service.prioritizePreparedMusic(slots.map((song) => song.videoId));
        }
        return slots.length;
      }

      final metadataFailures = MusicMetadataFailures();
      void checkMetadataFailures() {
        if (metadataFailures.exhausted) {
          throw MusicDiscoveryBackoff(
              MusicRecommendationPlayability.unknownLifetime);
        }
      }

      // Visibility and equivalent-copy checks can only reduce this bound.
      // Recount live rows once the previews, confirmed IDs and pending
      // openings could fill the collection.
      bool full([int pending = 0]) =>
          _tracks.length + _confirmed.length + pending >=
              musicGenreCollectionLimit &&
          _eligible(_tracks).length + pending >= musicGenreCollectionLimit;

      Future<void> admit(List<MusicTrack>? source) async {
        if (source == null || source.isEmpty || !current()) return;
        final visible = widget.visiblePlaylistTracks(source);
        // Show fresh proof behind slow openings immediately. Only the workers
        // advance the publisher order and count rows towards the final 50.
        final warm = proof.knownPlayable(
            visible
                .where((song) => !inspected.contains(song.videoId))
                .take(musicGenreCollectionLimit),
            toVideo: (song) => song.toVideo());
        if (warm.isNotEmpty || _warm.isNotEmpty) {
          setState(() => _warm = {
                for (final song in warm)
                  if (isGenreRecording(song.toVideo(), trustedGenreList: true))
                    song.videoId,
              });
        }
        final inFlight = <String>{};
        final candidates = visible.where((song) =>
            !inspected.contains(song.videoId) &&
            !inFlight.contains(song.videoId) &&
            isGenreRecording(song.toVideo(), trustedGenreList: true));
        final pending = candidates.iterator;
        // Reserve one slot per check, and refill each lane independently.
        // _eligible reads confirmed IDs in publisher order.
        Future<void> worker() async {
          while (current() && !metadataFailures.exhausted) {
            checkRoute();
            if (full(inFlight.length) || !pending.moveNext()) {
              return;
            }
            final song = pending.current;
            final video = song.toVideo();
            var failed = false;
            var playable = proof.isKnownPlayable(video);
            if (!playable) {
              inFlight.add(song.videoId);
              playable = (await verify([song],
                      onMetadataServerError: () => failed = true))
                  .isNotEmpty;
              inFlight.remove(song.videoId);
            }
            if (!current()) return;
            inspected.add(song.videoId);
            metadataFailures.record(failed);
            if (proof.isCollectionUpload(video)) {
              if (_confirmed.contains(song.videoId)) {
                setState(() => _confirmed.remove(song.videoId));
              }
            } else if (playable) {
              setState(() => _confirmed.add(song.videoId));
            }
            if (inspected.length %
                    MusicRecommendationPlayability.maximumBatchProbes ==
                0) {
              countSlots(_tracks, priorityOnly: true);
            }
          }
        }

        final width = MusicRecommendationPlayability.verificationConcurrency(
            widget.serverUrl);
        await Future.wait([for (var i = 0; i < width; i++) worker()],
            eagerError: true);
        if (current() && _warm.isNotEmpty) setState(() => _warm = const {});
        // Let the other lane report any access refusal before scheduling
        // a retry for inconclusive errors on this collection alone.
        checkMetadataFailures();
      }

      if (widget.chart case final chart? when _ranked == null) {
        try {
          final rows = await _optionalPlaylist(() => musicCatalogService
              .getChartSongs(chart.id, isCurrent: catalogCurrent));
          if (!current()) return;
          _ranked = rows ?? const [];
        } on MusicChartIncomplete catch (error) {
          if (!current()) return;
          _ranked = error.tracks;
        } on MusicPlaylistAccessChanged {
          await chart.invalidate();
          rethrow;
        }
      }
      if (!current()) return;
      await admit(_ranked);
      if (!current()) return;
      if (!full()) {
        if (_editorial == null) {
          // Only reuse pages from this request if a later search endpoint
          // is missing. Never promote stale rows left by a cancelled load.
          List<MusicTrack> received = const [];
          try {
            final rows = await _optionalPlaylist(() => musicCatalogService
                    .getEditorialGenreSongs(widget.genre,
                        isCurrent: catalogCurrent, retainPageSpares: true,
                        hasEnoughRecordings: (snapshot) async {
                  if (!current()) throw const HttpRequestCancelled();
                  _partial = received = snapshot;
                  await admit(snapshot);
                  if (!current()) throw const HttpRequestCancelled();
                  return full();
                }));
            if (!current()) return;
            _editorial = rows ?? received;
            _partial = null;
          } on MusicPlaylistAccessChanged {
            if (current()) setState(() => _partial = null);
            rethrow;
          }
        }
        await admit(_editorial);
        if (!current()) return;
      }
      if (full()) {
        setState(() {
          _completed = (count: musicGenreCollectionLimit, route: route);
          _load = _GenreLoad.finished;
        });
        return;
      }
      final tracks = await musicCatalogService.getGenreCollection(
        widget.genre,
        isCurrent: catalogCurrent,
        continuation: _continuation,
        filterBatch: (batch) async {
          checkMetadataFailures();
          final visible = widget.visiblePlaylistTracks(batch);
          if (visible.isEmpty) return const <MusicTrack>[];
          var failed = false;
          final playable =
              await verify(visible, onMetadataServerError: () => failed = true);
          metadataFailures.record(failed && playable.isEmpty);
          checkMetadataFailures();
          if (playable.isEmpty &&
              visible.length == 1 &&
              (failed ||
                  proof.hasInconclusiveEvidence(visible.single.toVideo()))) {
            return MusicGenreAdmissionInconclusive();
          }
          return playable;
        },
        countSlots: (candidates) => countSlots(merged(candidates)),
        onPartialResults: publish,
      );
      if (!current()) return;
      publish(tracks);
      final visible = _eligible(_tracks);
      if (stalled.isNotEmpty && visible.length < musicGenreCollectionLimit) {
        checkRoute();
        // Previously visible openings can expire while the route is covered.
        stalled.addAll(visible.map((song) => song.videoId));
        _resumeAfter(retryDelay, ids: stalled);
      }
      setState(() {
        _completed = (count: visible.length, route: route);
        _load = _GenreLoad.finished;
      });
    } catch (error) {
      if (!current()) return;
      final rateLimited = isMusicRateLimit(error) ||
          !sameRoute() && proof.routeFailureRateLimited;
      // A cancelled page may hide a sibling's refusal and Retry-After delay.
      _recover(error is MusicCatalogException && !sameRoute()
          ? routeFailure()
          : error);
      setState(() => _load = rateLimited
          ? _GenreLoad.rateLimited
          : error is MusicDiscoveryIncomplete
              ? _GenreLoad.incomplete
              : _GenreLoad.failed);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppCubit?>();
    final locals = AppLocalizations.of(context)!;
    if (!_visible) {
      _suspend();
    } else if (_load == _GenreLoad.pending && _cooldown == null) {
      _load = _GenreLoad.loading;
      final request = ++_request;
      WidgetsBinding.instance.addPostFrameCallback((_) => _fetch(request));
    }
    final message = switch (_load) {
      _GenreLoad.rateLimited => locals.instanceRateLimitedHelp,
      _GenreLoad.incomplete => locals.musicDiscoverIncomplete,
      _GenreLoad.failed => locals.musicLoadError,
      _ => null,
    };
    final Widget? status;
    if (!widget.isCurrent()) {
      status = Text(locals.musicSourceUnavailable);
    } else if (message != null || _cooldown != null) {
      status = Column(children: [
        Text(message ?? locals.musicLoadError),
        TextButton(
            key: const ValueKey('music-genre-collection-retry'),
            onPressed: _cooldown != null
                ? null
                : () => setState(() {
                      _resume?.cancel();
                      _retry = null;
                      _completed = null;
                      _load = _GenreLoad.pending;
                    }),
            child: Text(locals.retry)),
      ]);
    } else if (_load != _GenreLoad.finished) {
      status = Text(locals.musicDiscoverLoading,
          key: const ValueKey('music-genre-collection-loading'));
    } else {
      status = null;
    }
    return MusicRecommendationCollection(
      title: widget.title,
      collectionId: widget.collectionId,
      tracks: _tracks,
      eligible: (tracks) => _eligible(tracks, warm: _warm),
      isCurrent: widget.isCurrent,
      changes: widget.changes,
      snooze: widget.snooze,
      status: status,
      selectionSource: widget.genre,
    );
  }
}
