import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/states/app.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../network/http_request_cancellation.dart';
import '../../../player/models/music_startup_priority.dart';
import '../../../settings/models/errors/invidious_service_error.dart';
import '../../models/music_track.dart';
import '../../services/music_catalog_service.dart';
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

  @override
  State<MusicGenreCollection> createState() => _MusicGenreCollectionState();
}

enum _GenreLoad { pending, loading, finished, failed }

class _MusicGenreCollectionState extends State<MusicGenreCollection>
    with WidgetsBindingObserver {
  late List<MusicTrack> _tracks = widget.tracks;
  late final _continuation = MusicGenreContinuation(
    onReset: () {
      if (mounted) setState(() => _tracks = const []);
    },
    isAdmissionCurrent: (song) =>
        widget.playability.isKnownPlayable(song.toVideo()),
  );
  var _load = _GenreLoad.pending;
  int _request = 0;
  late bool _foreground;
  Timer? _cooldown;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _waitForRetry(widget.retryAt?.difference(DateTime.now()));
    WidgetsBinding.instance.addObserver(this);
  }

  void _waitForRetry(Duration? delay) {
    if (delay == null || delay <= Duration.zero) return;
    _cooldown?.cancel();
    _cooldown = Timer(delay, () {
      if (mounted) setState(() => _cooldown = null);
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
    _cooldown?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool get _visible =>
      mounted &&
      _foreground &&
      widget.isCurrent() &&
      TickerMode.of(context) &&
      ModalRoute.isCurrentOf(context) != false;

  List<MusicTrack> _eligible(Iterable<MusicTrack> tracks) =>
      widget.eligible(tracks).take(musicGenreCollectionLimit).toList();

  Future<void> _fetch(int request) async {
    bool current() => request == _request && _visible;
    if (!current()) return;
    // Keep verified previews and earlier partial results usable on a retry.
    void publish(List<MusicTrack> found) {
      if (!current()) return;
      final ids = <String>{};
      final candidates = [
        for (final song in found.followedBy(_tracks))
          if (ids.add(song.videoId)) song,
      ];
      setState(() => _tracks = candidates);
    }

    try {
      final tracks = await musicCatalogService.getGenreCollection(
        widget.genre,
        isCurrent: current,
        continuation: _continuation,
        filterBatch: (batch) => MusicStartupPriority.runBackground(
          checkCurrent: () async {
            if (!current()) throw const HttpRequestCancelled();
          },
          read: () async {
            final cancellation = HttpRequestCancellation.current;
            final playable = await widget.playability.filter(batch,
                toVideo: (song) => song.toVideo(),
                isCurrent: () =>
                    current() && cancellation?.isCancelled != true);
            // A preempted filter can return an empty result on cancellation.
            cancellation?.throwIfCancelled();
            return playable;
          },
        ),
        countSlots: (candidates) => widget.eligible(candidates).length,
        onPartialResults: publish,
      );
      if (!current()) return;
      publish(tracks);
      setState(() => _load = _GenreLoad.finished);
    } catch (error) {
      if (!current()) return;
      if (error is InvidiousServiceError) {
        _waitForRetry(error.localRetryAfterFor(widget.serverUrl));
      }
      setState(() => _load = _GenreLoad.failed);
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
    final Widget? status;
    if (!widget.isCurrent()) {
      status = Text(locals.musicSourceUnavailable);
    } else if (_load == _GenreLoad.failed || _cooldown != null) {
      status = Column(children: [
        Text(locals.musicLoadError),
        TextButton(
            key: const ValueKey('music-genre-collection-retry'),
            onPressed: _cooldown != null
                ? null
                : () => setState(() => _load = _GenreLoad.pending),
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
      eligible: _eligible,
      isCurrent: widget.isCurrent,
      changes: widget.changes,
      snooze: widget.snooze,
      status: status,
      selectionSource: widget.genre,
    );
  }
}
