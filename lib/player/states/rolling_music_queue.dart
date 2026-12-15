part of 'player.dart';

/// Verify one page and at most one refill to cover the queue's lookahead.
Future<List<T>> _verifyMusicQueueCandidates<T>(
    MusicRecommendationPlayability playability, List<T> candidates,
    {required Video Function(T) toVideo,
    required bool Function() isCurrent}) async {
  final admitted = await playability.filter(candidates,
      toVideo: toVideo, isCurrent: isCurrent, preferEquivalentVersions: true);
  if (!isCurrent() ||
      candidates.every(
          (candidate) => playability.isKnownPlayable(toVideo(candidate))) ||
      playability.waitingForSelectedPlayback) {
    return admitted;
  }
  return playability.filter(candidates,
      toVideo: toVideo, isCurrent: isCurrent, preferEquivalentVersions: true);
}

class _RollingMusicPage {
  const _RollingMusicPage(this.videos, {required this.hasMore, this.error});

  final List<Video> videos;
  final bool hasMore;
  final Object? error;
}

/// Keeps a generated queue supplied while its playback session owns it.
/// Source pages can arrive after the user has advanced, paused or edited the
/// queue. Admission always uses the live queue and preserves its order.
abstract class _RollingMusicQueue {
  _RollingMusicQueue(this.player, this.scope)
      : _database = db,
        _profile = db.profileId,
        _serviceRevision = service.sessionRevision,
        _proxyRevision = NetworkProxy.instance.revision,
        _routeRevision = InstanceActivityPreferences.revision.value;

  static const upcomingTarget = 10;
  static const _pagesPerRefill = 3;
  static const _refillBreather = Duration(milliseconds: 350);
  static const _connectionBackoff = Duration(seconds: 1);
  static const _pageInactivity = Duration(seconds: 20);
  static const _pageCeiling = Duration(seconds: 60);
  final PlayerCubit player;
  final Object scope;
  final IDbClient _database;
  final String _profile;
  final _service = service;
  final int _serviceRevision;
  final int _proxyRevision;
  final int _routeRevision;
  final _seen = <String>{};
  final _generatedRecordings = <String>{};
  final _buffer = Queue<Video>();
  HttpRequestCancellation? _request;
  Timer? _continuation;
  DateTime? _retryNotBefore;
  bool _disposed = false;
  bool _installed = false;
  bool _scheduled = false;
  bool _refilling = false;
  bool _sourceComplete = false;
  bool _retriedConnection = false;
  Object? error;

  bool get attached => identical(player._rollingMusicQueue, this);
  bool get sourceCurrent => true;
  bool get loading =>
      !complete && (_scheduled || _refilling || _continuation != null);
  bool get complete =>
      !_ownsScope || (_sourceComplete && _buffer.isEmpty && error == null);

  bool get _ownsScope =>
      !_disposed &&
      scope == player._playbackSessionScope &&
      identical(db, _database) &&
      db.profileId == _profile &&
      identical(service, _service) &&
      _serviceRevision == service.sessionRevision &&
      !NetworkProxy.instance.isChanging &&
      _proxyRevision == NetworkProxy.instance.revision &&
      _routeRevision == InstanceActivityPreferences.revision.value &&
      sourceCurrent;

  bool get _current =>
      attached &&
      _ownsScope &&
      !player.isClosed &&
      !player._isDisposing &&
      !player._switchingProfile &&
      (PlayerCubit._sessionOwner == null ||
          PlayerCubit._sessionOwner == player) &&
      player.activePodcast == null &&
      !player.state.isClosing &&
      !player.state.isHidden &&
      player.state.isAudio;

  bool acceptsSnapshot(PlayerState snapshot);

  /// Set hasMore when a fresh page can still produce results, including retry
  /// after an error. A source returning empty pages must advance its cursor.
  FutureOr<_RollingMusicPage> loadPage({
    required int limit,
    required Set<String> excluded,
    required bool Function() isCurrent,
    required void Function(List<Video>) onPartialResults,
    required VoidCallback onProgress,
  });

  static bool canAdmit(Video video, IDbClient database) =>
      canUseOnlineMusicSong(video) &&
      automaticMusicCandidate(video) &&
      _available(video, database);

  bool admits(Video video) => canAdmit(video, _database);

  late final MusicRecommendationPlayability playability =
      MusicRecommendationPlayability.forProfile(_database, _profile);

  void append(List<Video> additions) => player._appendGeneratedMusic(additions);

  static bool _available(Video video, IDbClient database) {
    if (!musicVideoAllowed(video)) return false;
    final source = video.watchSource;
    if (source == null) return true;
    final account = source.resolve(database);
    return account != null &&
        !MusicAvailabilityHistory.forConnection(database, account)
            .recentlyMissing(video.videoId);
  }

  int _deficit(PlayerState snapshot) {
    final seen = {
      snapshot.currentlyPlaying?.videoId,
      snapshot.offlineCurrentlyPlaying?.videoId
    };
    final upcoming = snapshot.playQueue.toSet();
    final entries =
        snapshot.videos.isNotEmpty ? snapshot.videos : snapshot.offlineVideos;
    var remaining = upcomingTarget;
    // Refills append to the timeline. Traverse that end to avoid searching
    // through already played entries separately for every upcoming ID.
    for (final entry in entries.reversed) {
      if (upcoming.isEmpty) break;
      final id = playbackQueueId(entry);
      if (!upcoming.remove(id) ||
          seen.contains(entry.videoId) ||
          !player._isMusicEntry(entry) ||
          player._skipUnavailableId(id, true) ||
          !player._canOpenQueueEntry(entry) ||
          (entry is Video &&
              entry.explicitMusicDownload == null &&
              !entry.downloadPlaybackOnly &&
              !isLocalMusicPlaybackId(entry.videoId) &&
              (entry.lengthSeconds == 0 || !_available(entry, _database)))) {
        continue;
      }
      seen.add(entry.videoId);
      if (--remaining == 0) break;
    }
    return remaining;
  }

  void observe(PlayerState snapshot) {
    if (!_installed) {
      // A cold start binds before the new queue has been published.
      if (!acceptsSnapshot(snapshot)) return;
      _installed = true;
    }
    _seen.addAll(snapshot.videos.map((video) => video.videoId));
    _seen.addAll(snapshot.offlineVideos.map((video) => video.videoId));
    player._wakePlaylistWait(snapshot, () => _current);
    if (_deficit(snapshot) > 0) schedule();
  }

  void retry() {
    if (error == null || !_current) return;
    final retryAt = _retryNotBefore;
    if (retryAt != null && DateTime.now().isBefore(retryAt)) return;
    error = null;
    _retryNotBefore = null;
    _retriedConnection = false;
    // Some coverage may have been restored by a manual enqueue. Clear the
    // visible error even if nothing needs fetching until the next advance.
    player.playlistLoadingRevision.value++;
    schedule();
  }

  void schedule() {
    if (!_installed ||
        loading ||
        complete ||
        (error != null && _buffer.isEmpty)) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      _continueIfNeeded();
    });
  }

  void _continueIfNeeded() {
    if (!attached || player.isClosed || player._isDisposing) return;
    if (!_current) {
      _releaseWait();
    } else if (_deficit(player.state) > 0) {
      unawaited(_refill());
    } else {
      player.playlistLoadingRevision.value++;
    }
  }

  void _releaseWait() {
    player._waitingForPlaylist = false;
    player._waitingForPlaylistUserSkip = false;
    player._waitingForUnavailableSong = null;
    if (player._musicHandoff?.to == null) {
      player._clearMusicHandoff(endAudioWait: true);
    }
    player.playlistLoadingRevision.value++;
  }

  void dispose() {
    _disposed = true;
    _continuation?.cancel();
    _request?.cancel();
    _buffer.clear();
  }

  Future<void> _publish(int limit) async {
    if (limit <= 0 || _buffer.isEmpty) return;
    // A partial batch may sit behind a full queue until its evidence expires.
    // Recheck one bounded window before retiring those buffered entries.
    final windowSize = math.min(limit + 8, _buffer.length);
    bool candidate(Video video) =>
        !_seen.contains(video.videoId) && admits(video);
    final window = _buffer.take(windowSize).where(candidate).toList();
    if (window.any((video) =>
        !playability.isKnownPlayable(video) &&
        !playability.isKnownUnplayable(video))) {
      if (playability.waitingForSelectedPlayback) return;
      await _verifyMusicQueueCandidates(playability, window,
          toVideo: (video) => video, isCurrent: () => _current);
      if (playability.waitingForSelectedPlayback) return;
    }
    if (!_current) return;
    final preferred = playability.preferKnownCopies(window.where(candidate),
        toVideo: (video) => video);
    // Keep unconsumed rows in the buffer for the next refill, including
    // unrelated recordings whose evidence still needs checking.
    for (var index = 0; index < windowSize; index++) {
      _buffer.removeFirst();
    }
    for (final video in preferred.reversed) {
      _buffer.addFirst(video);
    }
    final additions = <Video>[];
    for (var checked = 0;
        checked < preferred.length && additions.length < limit;
        checked++) {
      final video = _buffer.removeFirst();
      if (!_seen.contains(video.videoId) &&
          admits(video) &&
          playability.isKnownPlayable(video)) {
        _seen.add(video.videoId);
        additions.add(video);
      }
    }
    _appendReady(additions);
  }

  void _appendReady(List<Video> additions) {
    if (additions.isEmpty) return;
    _generatedRecordings.addAll(additions.map((video) => video.videoId));
    append(additions);
    player._onQueuePageChanged(complete: complete, error: error);
  }

  // Partial results already have current-route audio evidence. Publish those
  // without waiting behind expired evidence in the older buffered window.
  void _publishAvailable() {
    if (playability.waitingForSelectedPlayback) return;
    final room = _deficit(player.state);
    final candidates = math.min(room + 8, _buffer.length);
    final deferred = <Video>[];
    final additions = <Video>[];
    for (var index = 0;
        index < candidates && additions.length < room;
        index++) {
      final video = _buffer.removeFirst();
      if (_seen.contains(video.videoId) || !admits(video)) continue;
      if (!playability.isKnownPlayable(video)) {
        deferred.add(video);
        continue;
      }
      _seen.add(video.videoId);
      additions.add(video);
    }
    for (final video in deferred.reversed) {
      _buffer.addFirst(video);
    }
    _appendReady(additions);
  }

  void _recordFailure(Object failure) {
    error = failure;
    final backoff = switch (failure) {
      final InvidiousServiceError error => error.retryAfter ??
          (error.isRateLimited || error.retryAfterIsInvalid
              ? const Duration(seconds: 30)
              : null),
      final NerdVpnAccessRequired error =>
        error.retryAt?.difference(DateTime.now()),
      _ => null,
    };
    if (backoff != null && backoff > Duration.zero) {
      _retryNotBefore = DateTime.now().add(backoff);
    }
  }

  Future<_RollingMusicPage> _readPage(int limit) async {
    final request = _request = HttpRequestCancellation();
    final stopped = Completer<_RollingMusicPage>();
    final foreground = MusicStartupPriority.active;
    final queueZone = Zone.current;
    final idle = Stopwatch();
    final reported = <String>{};
    var finished = false;
    bool current() => !finished && _current && !request.isCancelled;
    Timer? inactivity;
    void timeout(Duration duration) {
      if (stopped.isCompleted) return;
      stopped.completeError(
          TimeoutException('Loading more music timed out.', duration));
      request.cancel();
    }

    final ceiling = Timer(_pageCeiling, () => timeout(_pageCeiling));
    void updateDeadline() {
      inactivity?.cancel();
      if (foreground.value) {
        idle.stop();
        return;
      }
      idle.start();
      inactivity =
          Timer(_pageInactivity - idle.elapsed, () => timeout(_pageInactivity));
    }

    void progress() {
      if (!current()) return;
      idle.reset();
      updateDeadline();
    }

    void foregroundChanged() {
      updateDeadline();
      if (current() && reported.isNotEmpty) {
        queueZone.run(_publishAvailable);
      }
    }

    void partial(List<Video> videos) {
      // Publication may wake a selected track at EOF. Its startup must
      // remain outside the page's speculative budget and cancellation zone.
      queueZone.run(() {
        if (!current()) return;
        _buffer.addAll(videos.where((video) =>
            !_seen.contains(video.videoId) &&
            admits(video) &&
            playability.isKnownPlayable(video) &&
            reported.add(video.videoId)));
        _publishAvailable();
      });
    }

    final scopeChanges = [
      NetworkProxy.instance.changes,
      InstanceActivityPreferences.revision
    ];
    void scopeChanged() {
      if (!_current) request.cancel();
    }

    final detach = request.onCancel(() {
      if (!stopped.isCompleted) {
        stopped.completeError(const HttpRequestCancelled());
      }
    });
    try {
      foreground.addListener(foregroundChanged);
      for (final changes in scopeChanges) {
        changes.addListener(scopeChanged);
      }
      updateDeadline();
      final page = await Future.any<_RollingMusicPage>([
        stopped.future,
        // Foreground startup pauses inactivity, while the page keeps its
        // separate hard ceiling and never borrows the selected song's budget.
        MusicStartupBudget.speculate(() => MusicStartupPriority.runUnselected(
            () => request.run(() async => loadPage(
                limit: limit,
                excluded: Set.of(_seen),
                isCurrent: current,
                onPartialResults: partial,
                onProgress: progress)))),
      ]);
      return _RollingMusicPage(
          page.videos
              .where((video) => !reported.contains(video.videoId))
              .toList(),
          hasMore: page.hasMore,
          error: page.error);
    } finally {
      finished = true;
      detach();
      request.cancel();
      foreground.removeListener(foregroundChanged);
      for (final changes in scopeChanges) {
        changes.removeListener(scopeChanged);
      }
      ceiling.cancel();
      inactivity?.cancel();
      _request = null;
    }
  }

  Future<void> _refill() async {
    _refilling = true;
    player.playlistLoadingRevision.value++;
    Duration? delay;
    try {
      await _publish(_deficit(player.state));
      for (var pages = 0;
          _current &&
              error == null &&
              !_sourceComplete &&
              pages < _pagesPerRefill;
          pages++) {
        final limit = _deficit(player.state);
        if (limit == 0) break;
        final page = await _readPage(limit);
        if (!_current) return;
        _sourceComplete = !page.hasMore;
        _buffer.addAll(page.videos);
        if (page.error case final failure?) {
          _recordFailure(failure);
        }
        await _publish(_deficit(player.state));
        _retriedConnection = false;
        if (page.videos.isEmpty && playability.waitingForSelectedPlayback) {
          break;
        }
      }
      if (_current &&
          !complete &&
          error == null &&
          _deficit(player.state) > 0) {
        delay = _refillBreather;
      }
    } catch (failure) {
      if (!_current) return;
      if (!_retriedConnection &&
          !musicDiscoveryMustStop(failure) &&
          !isMusicGatewayAccessFailure(failure) &&
          isMusicBrowseConnectionFailure(failure)) {
        _retriedConnection = true;
        delay = _connectionBackoff;
      } else {
        _recordFailure(failure);
      }
    } finally {
      _refilling = false;
      if (attached && !player.isClosed && !player._isDisposing) {
        if (!_current) {
          _releaseWait();
        } else {
          if (delay != null) {
            _continuation = Timer(delay, () {
              _continuation = null;
              _continueIfNeeded();
            });
          }
          player._onQueuePageChanged(complete: complete, error: error);
        }
      }
    }
  }
}
