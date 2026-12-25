part of 'player.dart';

/// Related radio uses only its seed and the recordings it admitted as lookup
/// anchors. User additions keep their place without steering the radio.
class _MusicSongRadio extends _RollingMusicQueue {
  _MusicSongRadio(super.player, this.seed, super.scope, this.catalog)
      : _radioIds = {seed.videoId};

  final Video seed;
  final MusicCatalogService? catalog;
  final Set<String> _radioIds;
  final _queried = <String>{};
  final _similarRevisions = <String, int>{};
  final _failedDecodes = <String>{};

  // Flow's MusicRadioPlanner.blendSimilar inserts a suggestion after three
  // regular recordings and puts a remaining suggestion at the end of a short refill.
  static const _regularPerSuggestion = 3;
  VoidCallback? _releaseIfLow;

  @override
  void schedule() {
    super.schedule();
    // Queue edits are observed just before the new state is installed.
    // An in-flight refill can already have enough verified songs to help.
    final release = _releaseIfLow;
    if (release != null) scheduleMicrotask(release);
  }

  @override
  bool acceptsSnapshot(PlayerState snapshot) =>
      snapshot.videos.singleOrNull?.videoId == seed.videoId;

  RecommendationService get _recommendations =>
      RecommendationService.forProfile(db, player._profileDatabase.profileId);

  @override
  bool admits(Video video) =>
      super.admits(video) &&
      !_failedDecodes.contains(video.videoId) &&
      (_similarRevisions[video.videoId] == null ||
          _similarRevisions[video.videoId] ==
                  MusicSimilarRadioPreferences.revision.value &&
              MusicSimilarRadioPreferences.enabled(_database)) &&
      _recommendations.eligibleMusicVideos([video]).isNotEmpty;

  Iterable<Video> _anchors(PlayerState snapshot) sync* {
    yield seed;
    if (snapshot.currentlyPlaying case final mounted?) yield mounted;
    yield* snapshot.videos.reversed;
  }

  Video? get _nextAnchor {
    // A stalled stream can leave usable related-song metadata for its ID.
    return _anchors(player.state)
        .where((video) =>
            _radioIds.contains(video.videoId) &&
            !_queried.contains(video.videoId) &&
            _RollingMusicQueue.canAdmit(video, db))
        .firstOrNull;
  }

  @override
  void append(List<Video> additions) {
    _radioIds.addAll(additions.map((video) => video.videoId));
    super.append(additions);
  }

  @override
  Future<_RollingMusicPage> loadPage({
    required int limit,
    required Set<String> excluded,
    required bool Function() isCurrent,
    required void Function(List<Video>) onPartialResults,
    required VoidCallback onProgress,
  }) async {
    final anchor = _nextAnchor;
    if (anchor == null) return const _RollingMusicPage([], hasMore: false);
    Object? rejection;
    final revision = MusicSimilarRadioPreferences.revision.value;
    bool mixEnabled() =>
        MusicSimilarRadioPreferences.revision.value == revision &&
        MusicSimilarRadioPreferences.enabled(_database);
    final mix =
        seed.canRoutePublicly && anchor.canRoutePublicly && mixEnabled();
    var reported = 0;
    final deferred = <Video>[];
    void releaseIfLow() {
      if (!isCurrent() || deferred.isEmpty) return;
      final upcoming =
          _RollingMusicQueue.upcomingTarget - _deficit(player.state);
      if (upcoming >= _regularPerSuggestion) return;
      // A late suggestion can still append. The page deduplicates its regular
      // songs against these already published recordings.
      onPartialResults(deferred);
      deferred.clear();
    }

    void ordinary(List<Video> songs) {
      if (!mix || !mixEnabled()) {
        onPartialResults([...deferred, ...songs]);
        deferred.clear();
        return;
      }
      // The first ordinary recordings can play while the optional source loads.
      final head = songs.take(_regularPerSuggestion - reported).toList();
      reported += head.length;
      if (head.isNotEmpty) onPartialResults(head);
      deferred.addAll(songs.skip(head.length));
      if (deferred.isNotEmpty) {
        _releaseIfLow = releaseIfLow;
        releaseIfLow();
      }
    }

    try {
      final ranked = await loadMusicSongRadioCandidates(anchor,
          excludeVideoIds: excluded,
          isCurrent: isCurrent,
          eligible: _recommendations.eligibleMusic,
          catalog: catalog,
          onPartialResults: ordinary,
          onProgress: onProgress,
          onInstanceFailure: () => rejection ??= const MusicCatalogException(
              'The selected instance declined the radio request.'),
          onInstanceError: (error) => rejection = error);
      if (!isCurrent()) return const _RollingMusicPage([], hasMore: false);
      if (ranked.isEmpty &&
          rejection == null &&
          playability.waitingForSelectedPlayback) {
        return const _RollingMusicPage([], hasMore: true);
      }
      if (rejection == null) _queried.add(anchor.videoId);
      final page = mix && rejection == null && mixEnabled()
          ? await _blendSimilar(anchor, ranked, excluded, revision,
              () => isCurrent() && mixEnabled(), onPartialResults, onProgress)
          : ranked;
      // Accepted rows may open a new lane after this response is admitted. Let
      // the next pass inspect the live queue if duplicates raced the response.
      return _RollingMusicPage(page,
          hasMore: rejection != null || page.isNotEmpty || _nextAnchor != null,
          error: rejection);
    } catch (_) {
      if (isCurrent() && deferred.isNotEmpty) onPartialResults(deferred);
      rethrow;
    } finally {
      if (_releaseIfLow == releaseIfLow) _releaseIfLow = null;
    }
  }

  Future<List<Video>> _blendSimilar(
      Video anchor,
      List<Video> ranked,
      Set<String> excluded,
      int revision,
      bool Function() isCurrent,
      void Function(List<Video>) publish,
      VoidCallback progress) async {
    if (!isCurrent()) return ranked;
    final known = [...player.state.videos, ..._buffer, ...ranked];
    final unavailable = {
      ...excluded,
      ..._failedDecodes,
      ..._similarRevisions.keys,
      for (final song in known) song.videoId
    };
    final accepted = <Video>[];
    // The ordinary page size is six. Allow a short (including empty) refill
    // to use one match, preserving the regular source's order in all cases.
    final slots = math.max(1, ranked.length ~/ _regularPerSuggestion);
    var active = true;
    bool current() => active && isCurrent();
    final done = Completer<void>();
    void settingChanged() {
      if (!current() && !done.isCompleted) done.complete();
    }

    Future<void> admit(List<Video> matches) async {
      if (!current()) return;
      progress();
      for (final video in matches) {
        if (!current() || accepted.length >= slots) break;
        final route = video.playbackConnection ?? video.backendPlayback;
        // A recovery wrapper can play a different upload under the logical
        // row's ID. The suggested recording must be the exact verified upload.
        if (musicTimelineId(video) != video.videoId ||
            route == null ||
            !route.isAdmitted(_database) ||
            !video.canRoutePublicly ||
            !unavailable.add(video.videoId) ||
            _seen.contains(video.videoId) ||
            !admits(video)) {
          continue;
        }
        final decoded = await playability.prepareDecodedOpening(video, route,
            isCurrent: current);
        if (!current()) return;
        progress();
        if (decoded == null) {
          if (playability.isKnownUnplayable(video)) {
            _failedDecodes.add(video.videoId);
          }
          continue;
        }
        if (!playability.isKnownPlayable(decoded)) {
          // Establish the primary for a station with an empty ordinary lane.
          // The successful decoded opening is already recorded on its route.
          await playability
              .filter([decoded], toVideo: (song) => song, isCurrent: current);
        }
        if (!current() ||
            !playability.isKnownPlayable(decoded) ||
            _seen.contains(video.videoId) ||
            !admits(decoded)) {
          continue;
        }
        _similarRevisions[video.videoId] = revision;
        final suggestion = decoded.copyWith(queueEntryId: null);
        accepted.add(suggestion);
        final next = accepted.length * _regularPerSuggestion;
        publish([suggestion, ...ranked.skip(next).take(_regularPerSuggestion)]);
        if (accepted.length == slots && !done.isCompleted) done.complete();
      }
    }

    Future<void> fetch() async {
      var pending = Future<void>.value();
      void receive(List<Video> snapshot) {
        if (!current() || accepted.length == slots) return;
        // Catalog snapshots may arrive while an earlier one is being checked.
        pending =
            pending.then((_) => admit(snapshot)).catchError((Object _) {});
      }

      try {
        final matches = await (catalog ?? musicCatalogService)
            .findSimilarRadioSongs(anchor,
                known: known,
                excludeVideoIds: unavailable,
                isCurrent: current,
                onPartialResults: receive);
        receive(matches);
      } finally {
        await pending;
      }
    }

    publish(ranked.take(_regularPerSuggestion).toList());
    MusicSimilarRadioPreferences.revision.addListener(settingChanged);
    try {
      // Leave room under the rolling page's 20-second inactivity deadline.
      // A slow optional provider must not turn a successful ordinary refill into an error.
      await Future.any([fetch(), done.future])
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      // The ordinary radio lane remains available on provider or decode failure.
    } finally {
      active = false;
      MusicSimilarRadioPreferences.revision.removeListener(settingChanged);
    }
    if (accepted.isEmpty || !isCurrent()) return ranked;
    var next = 0;
    return [
      for (var index = 0; index < ranked.length; index++) ...[
        ranked[index],
        if ((index + 1) % _regularPerSuggestion == 0 && next < accepted.length)
          accepted[next++],
      ],
      ...accepted.skip(next),
    ];
  }
}
