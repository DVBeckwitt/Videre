import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

import '../../utils/interfaces/db.dart';
import '../models/podcast.dart';
import 'podcast_feed_service.dart';
import 'podcast_http.dart';

const podcastLibrarySettingName = 'podcast-library-v1';
const podcastLibraryMaximumBytes = 10 * 1024 * 1024;
const podcastLibraryMaximumFeeds = 100;

typedef PodcastFeedEntry = ({
  String profileId,
  PodcastFeed feed,
  PodcastEpisode episode,
});

class _PodcastChanges extends ChangeNotifier {
  final pendingAdds = <String, Object>{};
  String? stored;
  List<PodcastFeed> feeds = const [];
  List<PodcastFeed>? routedFrom;
  final routed = <bool, List<PodcastFeedEntry>>{};

  void changed() => notifyListeners();
}

/// Subscriptions and cached episode descriptions belong only to this person.
/// Reading a library is local. Fetches are explicit or claimed by its scheduler.
class PodcastLibraryService {
  static final _owners = Expando<Map<String, _PodcastChanges>>();
  static Future<void> Function()? scheduleChanged;
  final IDbClient _database;
  final _PodcastChanges _changes;
  final PodcastFeedService _feedService;
  final DateTime Function() _clock;

  PodcastLibraryService.forProfile(IDbClient database, String profileId,
      {PodcastFeedService? feedService, DateTime Function()? clock})
      : _database = database.forProfile(profileId),
        _changes = (_owners[database] ??= {})
            .putIfAbsent(profileId, _PodcastChanges.new),
        _feedService = feedService ?? PodcastFeedService(),
        _clock = clock ?? DateTime.now;

  String get profileId => _database.profileId;
  Listenable get changes => _changes;

  List<PodcastFeed> get feeds =>
      _feedsFor(_database.getSettings(podcastLibrarySettingName)?.value);

  List<PodcastFeed> _feedsFor(String? stored) {
    if (_changes.stored == stored) return _changes.feeds;
    _changes.stored = stored;
    return _changes.feeds = _decode(stored);
  }

  /// Cold scheduling can run just after the first frame. Validate a large
  /// snapshot off the UI isolate and share the same decoded feeds with the UI.
  Future<bool> hasAutomaticRefresh() async {
    while (true) {
      final stored = _database.getSettings(podcastLibrarySettingName)?.value;
      if (_changes.stored == stored ||
          stored == null ||
          stored.length < 128 * 1024 ||
          stored.length > podcastLibraryMaximumBytes) {
        return _feedsFor(stored).any((feed) => feed.refreshIntervalMinutes > 0);
      }
      final decoded = await compute(_decode, stored);
      // A manual edit or profile deletion may have committed while decoding.
      if (_database.getSettings(podcastLibrarySettingName)?.value != stored) {
        continue;
      }
      if (_changes.stored != stored) {
        _changes.stored = stored;
        _changes.feeds = decoded;
      }
      return _changes.feeds.any((feed) => feed.refreshIntervalMinutes > 0);
    }
  }

  Future<void> reload() async {
    final previous = _changes.stored;
    await _database.reloadExternalChanges();
    if (_database.getSettings(podcastLibrarySettingName)?.value != previous) {
      _changes.changed();
    }
  }

  static List<PodcastFeed> _decode(String? stored) {
    if (stored == null || stored.length > podcastLibraryMaximumBytes) {
      return const [];
    }
    try {
      final data = jsonDecode(stored);
      if (data is! Map || data['version'] != 1 || data['feeds'] is! List) {
        return const [];
      }
      final unique = <String, PodcastFeed>{};
      for (final row
          in (data['feeds'] as List).take(podcastLibraryMaximumFeeds)) {
        final feed = PodcastFeed.tryParse(row);
        if (feed != null) unique.putIfAbsent(feed.id, () => feed);
      }
      return List.unmodifiable(unique.values);
    } catch (_) {
      // Damaged metadata never schedules a publisher request or hides the UI.
    }
    return const [];
  }

  Future<PodcastFeed> subscribe(String link,
      {bool Function()? isCurrent}) async {
    _requireCurrent(isCurrent);
    final url = PodcastUrlPolicy.parse(link).toString();
    final existing = feeds.where((feed) => feed.feedUrl == url).firstOrNull;
    if (existing != null) return existing;
    final operation = Object();
    _changes.pendingAdds[url] = operation;
    try {
      final fresh = await _feedService.fetch(url);
      final added = fresh.withRefreshSchedule(
          minutes: defaultPodcastRefreshMinutes,
          successfulAt: _clock().toUtc());
      final result = await _write((items) {
        _requireCurrent(isCurrent);
        if (!identical(_changes.pendingAdds[url], operation)) {
          throw StateError('The podcast operation was cancelled.');
        }
        final alreadySaved =
            items.where((item) => item.id == added.id).firstOrNull;
        if (alreadySaved != null) return alreadySaved;
        items.add(added);
        return added;
      });
      await reconcileRefreshSchedule();
      return result;
    } finally {
      if (identical(_changes.pendingAdds[url], operation)) {
        _changes.pendingAdds.remove(url);
      }
    }
  }

  /// A local view of the same subscriptions shown in the RSS library.
  List<PodcastFeedEntry> episodesByMediaType({required bool video}) {
    final current = feeds;
    if (!identical(_changes.routedFrom, current)) {
      _changes.routedFrom = current;
      _changes.routed.clear();
    }
    return _changes.routed.putIfAbsent(video, () {
      final entries = [
        for (final feed in current)
          for (final episode in feed.episodes)
            if (episode.isVideo == video)
              (profileId: profileId, feed: feed, episode: episode),
      ];
      // Stable sorting preserves the publisher's order for ties and undated
      // episodes. Undated entries follow the dated timeline.
      mergeSort(entries, compare: (a, b) {
        final left = a.episode.publishedAt;
        final right = b.episode.publishedAt;
        if (left == null) return right == null ? 0 : 1;
        if (right == null) return -1;
        return right.compareTo(left);
      });
      return List.unmodifiable(entries);
    });
  }

  Future<PodcastFeed> refresh(String id, {bool Function()? isCurrent}) async =>
      await _refresh(id, scheduled: false, isCurrent: isCurrent) ??
      (throw StateError('The podcast operation was cancelled.'));

  Future<bool> refreshIfDue(String id, {bool Function()? isCurrent}) async =>
      await _refresh(id, scheduled: true, isCurrent: isCurrent) != null;

  Future<void> setRefreshInterval(String id, int minutes,
      {bool Function()? isCurrent}) async {
    if (!podcastRefreshIntervals.contains(minutes)) {
      throw ArgumentError.value(minutes, 'minutes');
    }
    _requireCurrent(isCurrent);
    final changed = await _write((items) {
      _requireCurrent(isCurrent);
      final i = items.indexWhere((f) => f.id == id);
      if (i < 0) throw StateError('The podcast subscription was removed.');
      if (items[i].refreshIntervalMinutes == minutes) return false;
      items[i] = items[i].withRefreshSchedule(minutes: minutes);
      return true;
    }, scheduleOnly: true);
    if (changed) await reconcileRefreshSchedule();
  }

  Future<PodcastFeed?> _refresh(String id,
      {required bool scheduled, bool Function()? isCurrent}) async {
    _requireCurrent(isCurrent);
    final token = const Uuid().v4();
    final feed = await _write<PodcastFeed?>((items) {
      _requireCurrent(isCurrent);
      final i = items.indexWhere((f) => f.id == id);
      if (i < 0) return null;
      final current = items[i];
      final now = _clock().toUtc();
      final due = current.nextRefreshAt;
      if (scheduled && (due == null || due.isAfter(now))) return null;
      // A killed engine relinquishes its claim without delaying the next run
      // for an entire long refresh interval.
      items[i] = current.withRefreshSchedule(
          minutes: current.refreshIntervalMinutes,
          retryAfter: now.add(const Duration(minutes: 5)),
          failures: current.refreshFailures,
          token: token);
      return current;
    }, scheduleOnly: true);
    if (feed == null) return null;
    late PodcastFeed fresh;
    try {
      _requireCurrent(isCurrent);
      fresh = await _feedService.fetch(feed.feedUrl);
      if (fresh.id != id || fresh.feedUrl != feed.feedUrl) {
        throw const FormatException('Invalid podcast subscription.');
      }
    } catch (_) {
      if (isCurrent == null || isCurrent()) {
        await _write((items) {
          if (isCurrent != null && !isCurrent()) return;
          final i =
              items.indexWhere((f) => f.id == id && f.refreshToken == token);
          if (i < 0) return;
          final current = items[i];
          final failures = math.min(current.refreshFailures + 1, 8);
          final minutes = math.min(
              current.refreshIntervalMinutes, 15 * (1 << (failures - 1)));
          items[i] = current.withRefreshSchedule(
              minutes: current.refreshIntervalMinutes,
              failures: minutes == 0 ? 0 : failures,
              retryAfter: minutes == 0
                  ? null
                  : _clock().toUtc().add(Duration(minutes: minutes)));
        }, scheduleOnly: true);
      }
      rethrow;
    }
    return _write((items) {
      _requireCurrent(isCurrent);
      final i = items.indexWhere((f) => f.id == id && f.refreshToken == token);
      if (i < 0) return null;
      final result = fresh.withRefreshSchedule(
          minutes: items[i].refreshIntervalMinutes,
          successfulAt: _clock().toUtc());
      items[i] = result;
      return result;
    });
  }

  Future<void> remove(String id) async {
    final feed = feeds.where((feed) => feed.id == id).firstOrNull;
    if (feed != null) _changes.pendingAdds.remove(feed.feedUrl);
    await _write((items) => items.removeWhere((item) => item.id == id));
    await reconcileRefreshSchedule();
  }

  /// Reconcile background work after changing the library or profile registry.
  static Future<void> reconcileRefreshSchedule() async {
    try {
      await scheduleChanged?.call();
    } catch (error) {
      Logger('PodcastLibrary')
          .warning('Could not reschedule RSS refresh (${error.runtimeType}).');
    }
  }

  static void _requireCurrent(bool Function()? isCurrent) {
    if (isCurrent != null && !isCurrent()) {
      throw StateError(
          'The active profile changed. Try again in the intended profile.');
    }
  }

  Future<T> _write<T>(T Function(List<PodcastFeed>) change,
      {bool scheduleOnly = false}) async {
    final (result, committed, snapshot) = await _database
        .updateSettingAtomically<(T, String?, List<PodcastFeed>)>(
            podcastLibrarySettingName, (stored) {
      final previous =
          _changes.stored == stored ? _changes.feeds : _decode(stored);
      final items = List.of(previous);
      final result = change(items);
      if (listEquals(items, previous)) return (stored, (result, null, items));
      final value = jsonEncode({
        'version': 1,
        'feeds': items.map((feed) => feed.toJson()).toList(),
      });
      if (items.length > podcastLibraryMaximumFeeds ||
          utf8.encode(value).length > podcastLibraryMaximumBytes) {
        throw StateError(
            'The podcast library is full. Remove a subscription first.');
      }
      return (value, (result, value, items));
    });
    if (committed != null) {
      // Schedule changes keep every previously validated episode. Reuse them
      // only after commit and only if another writer hasn't superseded it.
      if (scheduleOnly &&
          _database.getSettings(podcastLibrarySettingName)?.value ==
              committed) {
        _changes.stored = committed;
        _changes.feeds = List.unmodifiable(snapshot);
      }
      _changes.changed();
    }
    return result;
  }
}
