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

  @override
  bool acceptsSnapshot(PlayerState snapshot) =>
      snapshot.videos.singleOrNull?.videoId == seed.videoId;

  RecommendationService get _recommendations =>
      RecommendationService.forProfile(db, player._profileDatabase.profileId);

  @override
  bool admits(Video video) =>
      super.admits(video) &&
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
    final page = await loadMusicSongRadioCandidates(anchor,
        excludeVideoIds: excluded,
        isCurrent: isCurrent,
        eligible: _recommendations.eligibleMusic,
        catalog: catalog,
        onPartialResults: onPartialResults,
        onProgress: onProgress,
        onInstanceFailure: () => rejection ??= const MusicCatalogException(
            'The selected instance declined the radio request.'),
        onInstanceError: (error) => rejection = error);
    if (!isCurrent()) return const _RollingMusicPage([], hasMore: false);
    if (page.isEmpty &&
        rejection == null &&
        playability.waitingForSelectedPlayback) {
      return const _RollingMusicPage([], hasMore: true);
    }
    if (rejection == null) _queried.add(anchor.videoId);
    // Accepted rows may open a new lane after this response is admitted. Let
    // the next pass inspect the live queue if duplicates raced the response.
    return _RollingMusicPage(page,
        hasMore: rejection != null || page.isNotEmpty || _nextAnchor != null,
        error: rejection);
  }
}
