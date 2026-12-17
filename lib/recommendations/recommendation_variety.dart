part of 'recommendation_service.dart';

const _recentWindow = Duration(hours: 48);
const _impressionInterval = Duration(minutes: 30);

Map<String, int>? _musicExposureHistory(
    RecommendationSnapshot snapshot, Iterable<MusicTrack> tracks, int now) {
  final history = {...snapshot.musicImpressions}..removeWhere(
      (_, time) => time > now || now - time >= _recentWindow.inMilliseconds);
  var changed = false;
  for (final track in tracks) {
    final id = track.videoId;
    final last = history[id];
    if (last != null && now - last < _impressionInterval.inMilliseconds) {
      continue;
    }
    history.remove(id);
    history[id] = now;
    changed = true;
  }
  if (!changed) return null;
  while (history.length > recommendationMaximumMusicImpressions) {
    history.remove(history.keys.first);
  }
  return history;
}

extension _DiscoveryOrdering on RecommendationService {
  Map<Object?, Object?> _recentImpressions(
      RecommendationDomain domain, RecommendationSnapshot snapshot) {
    if (!snapshot.enabled) return const {};
    if (domain == RecommendationDomain.music) {
      if (snapshot.musicImpressions.isEmpty ||
          _database.musicHistoryRecordingPaused) {
        return const {};
      }
      return snapshot.musicImpressions;
    }
    final history = snapshot.state['feedHistory'];
    return history is Map ? history : const {};
  }

  /// Only reorder already ranked candidates. A sparse shelf can still show a
  /// familiar recording when nothing newer passed the current filters.
  List<RecommendedItem<T>> _discoveryOrder<T>(
      List<RecommendedItem<T>> ranked,
      String Function(T) itemId,
      List<Map<String, Object?>> candidates,
      RecommendationDomain domain,
      RecommendationSnapshot snapshot,
      Map<String, String> channels,
      Set<String> recentIds,
      int now,
      {Object? hiddenArtists}) {
    if (ranked.length < 2) return ranked;
    final history = _recentImpressions(domain, snapshot);
    final variety = snapshot.musicDiscoveryVariety;
    if (history.isEmpty &&
        recentIds.isEmpty &&
        variety == MusicDiscoveryVariety.balanced) {
      return ranked;
    }
    // The native ranker keeps artists in a dislike cooldown at the end.
    // A new recording or a variety choice must not promote them.
    final suppressed = <String>{};
    if (domain == RecommendationDomain.music &&
        hiddenArtists is List &&
        hiddenArtists.isNotEmpty) {
      final hidden = hiddenArtists.whereType<String>().toSet();
      for (final candidate in candidates) {
        if (_isBlockedCreator(domain, snapshot, hidden, candidate)) {
          suppressed.add(candidate['id'] as String);
        }
      }
    }
    final preferred = <String>{};
    if (variety != MusicDiscoveryVariety.balanced) {
      final seenArtists = snapshot.state['seenArtists'];
      final affinity = snapshot.state['artistAffinity'];
      final familiar = <String>{
        if (seenArtists is List) ...seenArtists.whereType<String>(),
        if (affinity is Map) ...affinity.keys.whereType<String>(),
        for (final channel in channels.keys) ...[
          'uploader:$channel',
          'artist:$channel'
        ],
      };
      for (final candidate in candidates) {
        if (familiar.contains(candidate['artistKey']) ==
            (variety == MusicDiscoveryVariety.familiar)) {
          preferred.add(candidate['id'] as String);
        }
      }
    }

    // Keep the native ranker's order within each group. An explicit refresh
    // gives unseen alternatives priority even before the dwell timer has fired.
    final fresh = <RecommendedItem<T>>[];
    final seen = <RecommendedItem<T>>[];
    final current = <RecommendedItem<T>>[];
    final deferred = <RecommendedItem<T>>[];
    for (final row in ranked) {
      final id = itemId(row.item);
      if (suppressed.contains(id)) {
        deferred.add(row);
        continue;
      }
      if (recentIds.contains(id)) {
        current.add(row);
        continue;
      }
      final entry = history[id];
      final last = entry is Map ? entry['lastShown'] : entry;
      final recent = last is int &&
          last <= now &&
          now - last < _recentWindow.inMilliseconds;
      (recent ? seen : fresh).add(row);
    }
    if (preferred.isEmpty || preferred.length == candidates.length) {
      return [...fresh, ...seen, ...current, ...deferred];
    }
    // Give two of every three positions to the requested group where possible.
    // Keep room for the other artists and leave native scores/reasons intact.
    final result = <RecommendedItem<T>>[];
    for (final group in [fresh, seen, current]) {
      final first = <RecommendedItem<T>>[];
      final second = <RecommendedItem<T>>[];
      for (final row in group) {
        (preferred.contains(itemId(row.item)) ? first : second).add(row);
      }
      var a = 0;
      var b = 0;
      for (var slot = 0; slot < group.length; slot++) {
        final favor = b == second.length || (a < first.length && slot % 3 != 2);
        result.add(favor ? first[a++] : second[b++]);
      }
    }
    return result..addAll(deferred);
  }
}
