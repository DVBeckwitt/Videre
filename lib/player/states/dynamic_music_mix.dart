part of 'player.dart';

/// Extend a live Invidious mix from its original order, even if playback is
/// shuffled. Only an eligible, unseen recording can advance the cursor.
class _DynamicMusicMix extends _RollingMusicQueue {
  _DynamicMusicMix(super.player, super.scope,
      {required this.reference,
      required this.generation,
      required this.continueMix,
      required this.initialEntries,
      required Iterable<Video> initialQueue})
      : _initialIds = initialQueue.map(playbackQueueId).toSet();

  final PlaylistReference reference;
  final int generation;
  final MusicMixContinuation continueMix;
  final List<Video> initialEntries;
  final Set<String> _initialIds;
  late final _visibility = MusicVisibility.forProfile(db, reference.profileId);
  String? _tail;
  int _unverifiedPages = 0;

  @override
  bool acceptsSnapshot(PlayerState snapshot) =>
      _initialIds.contains(snapshot.currentQueueId) &&
      snapshot.videos.length == _initialIds.length &&
      snapshot.videos
          .every((video) => _initialIds.contains(playbackQueueId(video)));

  @override
  bool admits(Video video) =>
      super.admits(video) &&
      !_visibility.isHiddenInPlaylist(reference, video.videoId);

  @override
  Future<_RollingMusicPage> loadPage({
    required int limit,
    required Set<String> excluded,
    required bool Function() isCurrent,
    required void Function(List<Video>) onPartialResults,
    required VoidCallback onProgress,
  }) async {
    final tail =
        _tail ?? initialEntries.reversed.where(admits).firstOrNull?.videoId;
    if (tail == null) return const _RollingMusicPage([], hasMore: false);

    final page = await continueMix(tail, isCurrent: isCurrent);
    if (!isCurrent()) return const _RollingMusicPage([], hasMore: false);
    final seen = {
      ...excluded,
      ...initialEntries.map((video) => video.videoId),
      tail
    };
    final fresh = [
      for (final video in page)
        if (admits(video) && seen.add(video.videoId)) video,
    ];
    if (fresh.isEmpty) return const _RollingMusicPage([], hasMore: false);
    final admitted = await _verifyMusicQueueCandidates(playability, fresh,
        toVideo: (video) => video, isCurrent: isCurrent);
    if (!isCurrent()) return const _RollingMusicPage([], hasMore: false);
    if (admitted.isEmpty && playability.waitingForSelectedPlayback) {
      return const _RollingMusicPage([], hasMore: true);
    }
    _tail = fresh.last.videoId;
    _unverifiedPages = admitted.isEmpty ? _unverifiedPages + 1 : 0;
    return _RollingMusicPage(admitted, hasMore: _unverifiedPages < 2);
  }

  @override
  void append(List<Video> additions) {
    player.appendPlaylistVideos(assignPlaylistEntryIds(additions),
        reference: reference, generation: generation);
  }
}
