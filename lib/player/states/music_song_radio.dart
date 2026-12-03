part of 'player.dart';

/// A radio belongs to the active playback queue, independently of the screen
/// that started it. Keep queried anchors and previously admitted recordings
/// across pages so overlapping results and queue removals cannot cause loops.
class _MusicSongRadio {
  _MusicSongRadio(this.player, this.seed, this.scope, this.catalog)
      : _radioIds = {seed.videoId},
        _seen = {seed.videoId},
        _serviceRevision = service.sessionRevision,
        _proxyRevision = NetworkProxy.instance.revision;

  static const _lowWater = 2;
  static const _maxAnchorsPerRefill = 3;
  final PlayerCubit player;
  final Video seed;
  final Object scope;
  final MusicCatalogService? catalog;
  final _service = service;
  final int _serviceRevision;
  final int _proxyRevision;
  final Set<String> _radioIds;
  final Set<String> _seen;
  final _queried = <String>{};
  bool _installed = false;
  bool _scheduled = false;
  bool loading = false;
  bool _exhausted = false;
  bool get complete => _exhausted || !_ownsScope;
  Object? error;
  String? _occurrence;

  bool get _ownsScope =>
      scope == player._playbackSessionScope &&
      identical(service, _service) &&
      _serviceRevision == service.sessionRevision &&
      _proxyRevision == NetworkProxy.instance.revision;

  bool get _current =>
      identical(player._songRadio, this) &&
      _ownsScope &&
      (PlayerCubit._sessionOwner == null ||
          PlayerCubit._sessionOwner == player) &&
      player.activePodcast == null &&
      !player.state.isClosing &&
      !player.state.isHidden &&
      player.state.isAudio;

  void observe(PlayerState snapshot) {
    if (!_installed) {
      // A cold start binds before the new queue has been published.
      if (snapshot.videos.singleOrNull?.videoId != seed.videoId) return;
      _installed = true;
    }
    _seen.addAll(snapshot.videos.map((video) => video.videoId));
    if (snapshot.currentQueueId != _occurrence) {
      _occurrence = snapshot.currentQueueId;
      // A new radio occurrence can offer an unqueried anchor after an empty
      // page. Failures wait for an explicit retry.
      if (_radioIds.contains(snapshot.currentlyPlaying?.videoId) &&
          !_queried.contains(snapshot.currentlyPlaying?.videoId)) {
        _exhausted = false;
      }
    }
    if (player._waitingForPlaylist && snapshot.playQueue.isNotEmpty) {
      // onChange sees the successor before Cubit installs the new state.
      // An explicit Play next can satisfy EOF while the page is still loading.
      scheduleMicrotask(() {
        if (_current &&
            player._waitingForPlaylist &&
            player._firstPlayableUpcomingId(player.state) != null) {
          player._onQueuePageChanged(complete: complete, error: error);
        }
      });
    }
    if (snapshot.playQueue.length <= _lowWater) schedule();
  }

  void retry() {
    if (error == null || !_current) return;
    error = null;
    schedule();
  }

  void schedule() {
    if (!_installed || _scheduled || loading || complete || error != null) {
      return;
    }
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_current && player.state.playQueue.length <= _lowWater) {
        unawaited(_refill());
      }
    });
  }

  Iterable<Video> _anchors() sync* {
    if (_queried.isEmpty) yield seed;
    final mounted = player.state.currentlyPlaying;
    if (mounted != null) yield mounted;
    // The tail can already contain the next useful anchor if the current song
    // has been queried. Manual additions keep their place in the queue.
    yield* player.state.videos.reversed;
  }

  Future<void> _refill() async {
    if (loading || complete || error != null) return;
    loading = true;
    player.playlistLoadingRevision.value++;
    final recommendations =
        RecommendationService.forProfile(db, player._profileDatabase.profileId);
    final selected = <String>{};
    final candidates = _anchors()
        .where((video) =>
            _radioIds.contains(video.videoId) &&
            !_queried.contains(video.videoId) &&
            selected.add(video.videoId) &&
            canUseOnlineMusicSong(video))
        .take(_maxAnchorsPerRefill)
        .toList();
    var appended = false;
    try {
      for (final anchor in candidates) {
        if (!_current) return;
        _queried.add(anchor.videoId);
        var instanceRejected = false;
        late final List<Video> page;
        try {
          page = await loadMusicSongRadioCandidates(anchor,
              excludeVideoIds: Set.of(_seen),
              isCurrent: () => _current,
              eligible: recommendations.eligibleMusic,
              catalog: catalog,
              onInstanceFailure: () => instanceRejected = true);
        } catch (failure) {
          _queried.remove(anchor.videoId);
          error = failure;
          break;
        }
        if (!_current) return;
        // A manual enqueue or removal can race the network response.
        if (instanceRejected) {
          _queried.remove(anchor.videoId);
          error = const MusicCatalogException(
              'The selected instance declined the radio request.');
        }
        final additions = [
          for (final video in page)
            if (_seen.add(video.videoId)) video,
        ];
        if (additions.isNotEmpty) {
          player._appendRadioSongs(additions);
          _radioIds.addAll(additions.map((video) => video.videoId));
          appended = true;
          break;
        }
        if (instanceRejected) break;
      }
      _exhausted = !appended && error == null;
    } finally {
      loading = false;
      if (identical(player._songRadio, this) && !player.isClosed) {
        if (!_current) {
          _exhausted = true;
          player._waitingForPlaylist = false;
          player._waitingForPlaylistUserSkip = false;
          player._waitingForUnavailableSong = false;
          if (player._musicHandoff?.to == null) {
            player._clearMusicHandoff(endAudioWait: true);
          }
          player.playlistLoadingRevision.value++;
        } else {
          player._onQueuePageChanged(complete: complete, error: error);
          if (appended) schedule();
        }
      }
    }
  }
}
