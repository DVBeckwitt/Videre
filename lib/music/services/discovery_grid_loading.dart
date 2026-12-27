part of 'invidious_music_catalog_service.dart';

extension on InvidiousMusicCatalogService {
  Map<String, (MusicTrack, Video)> _discoveryListings(
      List<Video> rows,
      Map<String, String> publishers,
      Server server,
      Map<String, List<ImageObject>> covers) {
    final availability = MusicAvailabilityHistory.forConnection(db, server);
    final verified = publishers.keys.toSet();
    final selected = <String, (MusicTrack, Video)>{};
    for (final video in rows) {
      final category = video.genre?.trim().toLowerCase();
      if (video.isListed == false ||
          video.title?.trim().isNotEmpty != true ||
          (video.lengthSeconds ?? 0) <= 0 ||
          (category != null && category.isNotEmpty && category != 'music') ||
          availability.recentlyMissing(video.videoId) ||
          discoverySourcePriority(video, verifiedPublishers: verified) < 2 ||
          selected.values.any((other) => sameDiscoveryRecording(other.$2, video,
              verifiedPublishers: verified))) {
        continue;
      }
      selected[video.videoId] = (
        _track(video, covers, server,
            knownPublic: true, discoveryPreview: true),
        video
      );
    }
    return selected;
  }
}

typedef _DiscoveryInspection = ({
  (MusicTrack, Video)? verified,
  bool failed,
  bool connectionFailed,
  bool timedOut,
  Object? rejection,
});

typedef _GridResult = ({
  int index,
  Duration elapsed,
  _DiscoveryInspection item
});

/// Consume the already ranked rows of one search response. The grid owns
/// visibility and excludes known unavailable songs as details arrive. Other
/// recommendation surfaces keep their fixed verification budget.
Future<List<MusicTrack>> _loadDiscoveryGrid({
  required List<String> candidates,
  required Map<String, (MusicTrack, Video)> previews,
  required Set<String> verifiedPublishers,
  required Future<_DiscoveryInspection> Function(String) inspect,
  required Future<void> Function() check,
  required bool serial,
  required MusicDiscoveryPacing pacing,
  required MusicMetadataFailures? incompleteMetadata,
  required int Function(List<MusicTrack>) slotsNeeded,
  required void Function(List<MusicTrack>)? onPartialResults,
  required void Function(InvidiousServiceError)? onInstanceFailure,
}) async {
  final reads = <int, ({Stopwatch clock, Future<_GridResult> done})>{};
  final request = HttpRequestCancellation();
  final detach = HttpRequestCancellation.current?.onCancel(request.cancel);
  final results = [for (final id in candidates) previews[id]];
  List<MusicTrack> tracks() =>
      List<MusicTrack>.unmodifiable(results.nonNulls.map((row) => row.$1));
  var snapshot = tracks();
  var next = 0;
  var failed = false;
  var connectionFailed = false;

  void start(int index) {
    final clock = Stopwatch()..start();
    final done = request.run(() async {
      final item = await inspect(candidates[index]);
      return (index: index, elapsed: clock.elapsed, item: item);
    });
    reads[index] = (clock: clock, done: done);
  }

  try {
    if (snapshot.isNotEmpty) {
      await check();
      request.throwIfCancelled();
      onPartialResults?.call(snapshot);
    }
    while (true) {
      await check();
      request.throwIfCancelled();
      if (previews.length >= 9) break;
      final pause = pacing.retryAfter;
      if (pause > Duration.zero) {
        final error = MusicDiscoveryBackoff(pause);
        onInstanceFailure?.call(error);
        if (snapshot.isEmpty) throw error;
        break;
      }
      // Fill one visible grid from mixed results. Leave lookahead to the
      // next search page, where a single response may supply many previews.
      final lookahead =
          previews.isEmpty ? 0 : max(0, slotsNeeded(const []) - 9);
      final needed = slotsNeeded(snapshot) - lookahead;
      if (needed <= 0) break;
      final slow = reads.values
          .where(
              (read) => read.clock.elapsed >= MusicDiscoveryPacing.softDeadline)
          .length;
      final capacity = min(needed, incompleteMetadata?.remaining ?? needed);
      final width =
          min(capacity, pacing.concurrency(serial: serial, slowInFlight: slow));
      while (next < candidates.length && reads.length < width) {
        if (!previews.containsKey(candidates[next])) start(next);
        next++;
      }
      if (reads.isEmpty) break;
      // Wake once if a pair is slow enough to borrow a worker. Keep both
      // genuine reads alive, and never exceed the route's hard limit.
      Timer? timer;
      final wake = Completer<_GridResult?>();
      if (!serial &&
          slow == 0 &&
          width == 2 &&
          capacity > 2 &&
          reads.length == 2 &&
          next < candidates.length) {
        final left = MusicDiscoveryPacing.softDeadline -
            reads.values.first.clock.elapsed;
        timer = Timer(left, () => wake.complete(null));
      }
      final _GridResult? result;
      try {
        result = await Future.any<_GridResult?>([
          for (final read in reads.values) read.done,
          if (timer != null) wake.future,
        ]);
      } finally {
        timer?.cancel();
      }
      if (result == null) continue;
      reads.remove(result.index);
      await check();
      request.throwIfCancelled();
      final item = result.item;
      if (item.rejection case final error?) {
        if (error is InvidiousServiceError) onInstanceFailure?.call(error);
        if (snapshot.isEmpty || error is! InvidiousServiceError) throw error;
        break;
      }
      pacing.record(result.elapsed,
          success: !item.failed, timedOut: item.timedOut);
      failed = failed || item.failed;
      connectionFailed = connectionFailed || item.connectionFailed;
      if (item.verified case (final track, final video)) {
        // Details can supply album credits missing from the search snippet.
        // Resolve equivalent editions in their original slot regardless of
        // which detail returned first. A filtered copy cannot displace one
        // the listener can see.
        final duplicate = results.indexWhere((row) =>
            row != null &&
            sameDiscoveryRecording(row.$2, video,
                verifiedPublishers: verifiedPublishers));
        if (duplicate < 0) {
          results[result.index] = (track, video);
        } else {
          final existing = results[duplicate]!;
          final incoming = discoverySourcePriority(video,
              verifiedPublishers: verifiedPublishers);
          final previous = discoverySourcePriority(existing.$2,
              verifiedPublishers: verifiedPublishers);
          final visibility = slotsNeeded([existing.$1]) - slotsNeeded([track]);
          final prefer = visibility > 0 ||
              visibility == 0 &&
                  (incoming > previous ||
                      incoming == previous && result.index < duplicate);
          results[duplicate] = null;
          results[min(result.index, duplicate)] =
              prefer ? (track, video) : existing;
        }
        snapshot = tracks();
        onPartialResults?.call(snapshot);
      }
    }
  } finally {
    // Cancel only the outstanding catalog reads. Opening checks started by
    // the caller still belong to its visible grid, as does selected playback.
    request.cancel();
    detach?.call();
  }
  if (snapshot.isEmpty && failed) {
    const message =
        'Music discovery could not verify any tracks. Retry the request.';
    throw connectionFailed
        ? const MusicCatalogConnectionFailure(message)
        : const MusicCatalogException(message);
  }
  return snapshot;
}
