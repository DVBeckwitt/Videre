part of 'player.dart';

class _RollingMusicMix extends _RollingMusicQueue {
  _RollingMusicMix(
    super.player,
    super.scope, {
    required this.anchor,
    required this.musicMix,
    required Iterable<MusicTrack> initialTracks,
    required this.catalog,
    this.loadInitial,
  }) : _mixTrackIds = {anchor.videoId, ...initialTracks.map((t) => t.videoId)};

  final Video anchor;
  final MusicCatalogService? catalog;
  Future<List<MusicTrack>> Function(bool Function() isCurrent)? loadInitial;
  MusicMix musicMix;
  final Set<String> _mixTrackIds;
  final _queriedSongs = <String>{};
  final _queriedArtists = <String>{};

  @override
  bool acceptsSnapshot(PlayerState snapshot) =>
      snapshot.currentlyPlaying?.videoId == anchor.videoId &&
      snapshot.videos.firstOrNull?.videoId == anchor.videoId;

  void recordGenerated(Iterable<String> ids) => _mixTrackIds.addAll(ids);

  void recycleDisplaced(Iterable<Video> entries) {
    // Steering can swap in a reserve track. The unheard track it displaces
    // can fill a later slot from the same candidate pool.
    for (final entry in entries) {
      _seen.remove(entry.videoId);
      if (admits(entry)) _sourceComplete = false;
    }
  }

  bool canQueue(MusicTrack track) {
    final video = track.toVideo();
    return super.admits(video) && playability.isKnownPlayable(video);
  }

  @override
  bool admits(Video video) {
    final track = musicMix.candidates
        .where((track) => track.videoId == video.videoId)
        .firstOrNull;
    return track != null &&
        !player._musicMixRemoved.containsKey(video.videoId) &&
        super.admits(video) &&
        player._musicMixRecommendations.eligibleMusic([track]).isNotEmpty;
  }

  @override
  void append(List<Video> additions) {
    final ids = additions.map(playbackQueueId).toList();
    recordGenerated(ids);
    player._musicMixGenerated.addAll(ids);
    super.append(additions);
  }

  Iterable<Video> _songAnchors() sync* {
    final current = player.state.currentlyPlaying;
    // Stay with the selected artist identity when multiple anchors are
    // available. Related results still contribute in catalog order.
    if (current != null && musicMix.artistSeedIds.isEmpty) yield current;
    yield anchor;
    for (final track in musicMix.candidates) {
      if (musicMix.isSeedTrack(track)) yield track.toVideo();
    }
    if (current != null) yield current;
    yield* player.state.videos.reversed;
    yield* musicMix.candidates.map((track) => track.toVideo());
  }

  Video? _nextSong(Set<String> prospectiveIds) => _songAnchors()
      .where((video) =>
          (_mixTrackIds.contains(video.videoId) ||
              prospectiveIds.contains(video.videoId)) &&
          !_queriedSongs.contains(video.videoId) &&
          !player._musicMixRemoved.containsKey(video.videoId) &&
          !player.isMusicQueueOccurrenceUnavailable(playbackQueueId(video)) &&
          super.admits(video))
      .firstOrNull;

  late final _artistAnchors = musicMix.artistSeedIds.isNotEmpty
      ? musicMix.artistSeedIds
      : {
          for (final credit in anchor.musicMetadata!.artistCredits)
            if (normalizeChannelId(credit.id) case final id?) id,
        };

  String? get _nextArtist =>
      _artistAnchors.where((id) => !_queriedArtists.contains(id)).firstOrNull;

  @override
  Future<_RollingMusicPage> loadPage({
    required int limit,
    required Set<String> excluded,
    required bool Function() isCurrent,
    required void Function(List<Video>) onPartialResults,
    required VoidCallback onProgress,
  }) async {
    final recommendations = player._musicMixRecommendations;
    final generation = recommendations.generation(RecommendationDomain.music);
    bool current() =>
        isCurrent() &&
        recommendations.generation(RecommendationDomain.music) == generation;
    const retry = _RollingMusicPage([], hasMore: true);
    Future<List<MusicTrack>> eligible() {
      final unavailable = {
        // A catalog read can overlap steering. Use the live seen set when
        // picking which candidates to queue.
        ..._seen,
        ...player._musicMixRemoved.keys,
        ...player.state.videos.map((video) => video.videoId),
      };
      final candidates = recommendations.eligibleMusic(musicMix.candidates
          .where((track) =>
              !unavailable.contains(track.videoId) &&
              super.admits(track.toVideo())));
      return _verifyMusicQueueCandidates(
          playability, player._orderMusicMix(musicMix, candidates),
          toVideo: (track) => track.toVideo(), isCurrent: current);
    }

    var ordered = await eligible();
    if (!current()) return retry;
    if (ordered.isEmpty && playability.waitingForSelectedPlayback) return retry;
    Object? error;
    if (ordered.isEmpty) {
      final initial = loadInitial;
      final artist = _nextArtist;
      final song = _nextSong(const {});
      final source = catalog;
      var instanceRejected = false;
      void rejected() => instanceRejected = true;
      try {
        final List<MusicTrack> tracks;
        if (initial != null) {
          tracks = await initial(current);
        } else if (source != null && artist != null) {
          tracks = await source.getSongRadioArtistSongs(artist,
              seed: anchor,
              excludeVideoIds: excluded,
              isCurrent: current,
              onInstanceFailure: rejected);
        } else if (source != null && song != null) {
          tracks = await source.getRelatedToSong(song,
              includePlaybackWindow: true,
              excludeVideoIds: excluded,
              isCurrent: current,
              onInstanceFailure: rejected);
        } else {
          return const _RollingMusicPage([], hasMore: false);
        }
        if (!current()) return retry;
        if (instanceRejected) {
          error = const MusicCatalogException(
              'The selected instance declined the mix request.');
        } else if (initial != null) {
          loadInitial = null;
          _queriedSongs.add(anchor.videoId);
        } else if (artist != null) {
          _queriedArtists.add(artist);
        } else if (song != null) {
          _queriedSongs.add(song.videoId);
        }
        final byId = {
          for (final track in musicMix.candidates) track.videoId: track,
        };
        for (final track in tracks) {
          if (track.videoId == anchor.videoId) continue;
          final previous = byId[track.videoId];
          if (previous == null ||
              (musicMix.artistSeedIds.isNotEmpty &&
                  !musicMix.isSeedTrack(previous) &&
                  musicMix.isSeedTrack(track))) {
            byId[track.videoId] = track;
          }
        }
        musicMix = musicMix.withCandidates(byId.values);
        ordered = await eligible();
      } catch (_) {
        if (!current()) return retry;
        rethrow;
      }
    }
    if (!current()) return retry;
    if (ordered.isEmpty && playability.waitingForSelectedPlayback) return retry;
    final selected = ordered.take(limit).toList();
    final hasMore = ordered.length > selected.length ||
        loadInitial != null ||
        (catalog != null &&
            (_nextArtist != null ||
                _nextSong(selected.map((t) => t.videoId).toSet()) != null));
    return _RollingMusicPage(
      selected.map((track) => track.toVideo()).toList(),
      hasMore: hasMore,
      error: error,
    );
  }
}
