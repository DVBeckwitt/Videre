import 'dart:async';
import 'dart:convert';

import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_feed_service.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sembast/sembast_memory.dart';

class _Feeds extends PodcastFeedService {
  int requests = 0;
  Future<PodcastFeed> Function(String)? response;
  @override
  Future<PodcastFeed> fetch(String link) async {
    requests++;
    if (response != null) return await response!(link);
    return _feed(link);
  }
}

PodcastFeed _feed(String url, {String title = 'Publisher'}) =>
    PodcastFeedParser.parse(
        '<rss><channel><title>$title</title><item>'
        '<title>Episode</title><guid>one</guid>'
        '<enclosure url="https://media.example/one.mp3" type="audio/mpeg"/>'
        '</item></channel></rss>',
        feedUrl: Uri.parse(url));

void main() {
  late SembastSqfDb database;
  late _Feeds source;
  late PodcastLibraryService library;
  late DateTime now;
  const url = 'https://publisher.example/feed';

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    source = _Feeds();
    now = DateTime.utc(2026, 12, 10, 12);
    library = PodcastLibraryService.forProfile(database, database.profileId,
        feedService: source, clock: () => now);
  });
  tearDown(() async => database.close());

  test(
      'subscriptions survive database reopen with cached episodes and no network',
      () async {
    final factory = newDatabaseFactoryMemory();
    var connection = await factory.openDatabase('podcasts');
    var store = SembastSqfDb(connection);
    await store.getProfiles();
    var saved = PodcastLibraryService.forProfile(store, store.profileId,
        feedService: source);
    await saved.subscribe(url);
    await store.close();
    connection = await factory.openDatabase('podcasts');
    store = SembastSqfDb(connection);
    await store.getProfiles();
    saved = PodcastLibraryService.forProfile(store, store.profileId,
        feedService: source);
    expect(saved.feeds.single.title, 'Publisher');
    expect(saved.feeds.single.episodes.single.title, 'Episode');
    expect(source.requests, 1);
    await store.close();
  });

  test(
      'refresh discovers video in an existing subscription and keeps its episode ID',
      () async {
    final original = await library.subscribe(url);
    final saved = library.feeds.single.episodes.single;
    expect(saved.isVideo, isFalse);
    source.response = (link) async => PodcastFeedParser.parse(
        '<rss><channel><title>Publisher</title><item><guid>one</guid>'
        '<enclosure url="/one.mp3" type="audio/mpeg"/>'
        '<enclosure url="/one.mp4" type="video/mp4"/>'
        '</item></channel></rss>',
        feedUrl: Uri.parse(link));
    await library.refresh(original.id);
    final current = library.feeds.single.episodes.single;
    expect(current.id, saved.id);
    expect(current.isVideo, isTrue);
    expect(current.mediaUrl, 'https://publisher.example/one.mp4');
    expect(source.requests, 2);
  });

  test(
      'duplicate subscribe is local and distinct concurrent subscriptions both persist',
      () async {
    await library.subscribe(url);
    await library.subscribe(url);
    expect(source.requests, 1);
    await Future.wait([
      library.subscribe('https://second.example/rss'),
      library.subscribe('https://third.example/rss')
    ]);
    expect(library.feeds, hasLength(3));
  });

  test('an older foreground add cannot restore a later removed subscription',
      () async {
    final sameProfile = PodcastLibraryService.forProfile(
        database, database.profileId,
        feedService: source, clock: () => now);
    final firstFetch = Completer<PodcastFeed>();
    source.response = (_) => firstFetch.future;
    final obsolete = expectLater(library.subscribe(url), throwsStateError);
    source.response = (link) async => _feed(link);
    final added = await sameProfile.subscribe(url);
    await sameProfile.remove(added.id);
    firstFetch.complete(_feed(url, title: 'Late'));
    await obsolete;
    expect(library.feeds, isEmpty);
  });

  test(
      'manual refresh supersedes a running worker and schedules from completion',
      () async {
    final worker = PodcastLibraryService.forProfile(
        database.forProfile(database.profileId), database.profileId,
        feedService: source, clock: () => now);
    final first = await library.subscribe(url);
    now = now.add(const Duration(hours: 2));
    final started = Completer<void>();
    final oldResponse = Completer<PodcastFeed>();
    source.response = (_) {
      started.complete();
      return oldResponse.future;
    };
    final background = worker.refreshIfDue(first.id);
    await started.future;
    final manualStarted = Completer<void>();
    final newResponse = Completer<PodcastFeed>();
    source.response = (_) {
      manualStarted.complete();
      return newResponse.future;
    };
    final manual = library.refresh(first.id);
    await manualStarted.future;
    now = now.add(const Duration(minutes: 2));
    newResponse.complete(_feed(url, title: 'Manual'));
    await manual;
    oldResponse.complete(_feed(url, title: 'Obsolete'));
    expect(await background, isFalse);
    final stored = library.feeds.single;
    expect(stored.title, 'Manual');
    expect(stored.updatedAt, now);
    expect(stored.nextRefreshAt, now.add(const Duration(hours: 1)));
  });

  test(
      'refresh updates metadata and removing during refresh cannot resurrect a feed',
      () async {
    final first = await library.subscribe(url);
    source.response = (link) async => _feed(link, title: 'Updated');
    await library.refresh(first.id);
    expect(library.feeds.single.title, 'Updated');
    final pending = Completer<PodcastFeed>();
    source.response = (_) => pending.future;
    final refresh = library.refresh(first.id);
    final expectation = expectLater(refresh, throwsStateError);
    await library.remove(first.id);
    pending.complete(_feed(url, title: 'Late'));
    await expectation;
    expect(library.feeds, isEmpty);
  });

  test('profile switch before completion cancels subscription without writes',
      () async {
    final pending = Completer<PodcastFeed>();
    source.response = (_) => pending.future;
    var current = true;
    final add = library.subscribe(url, isCurrent: () => current);
    final expectation = expectLater(add, throwsStateError);
    current = false;
    pending.complete(_feed(url));
    await expectation;
    expect(library.feeds, isEmpty);
    expect(database.getSettings(podcastLibrarySettingName), isNull);
  });

  test('fixed owner writes and notifications never change another profile',
      () async {
    var notices = 0;
    library.changes.addListener(() => notices++);
    final second = await database.createProfile('Other');
    final other = PodcastLibraryService.forProfile(database, second.id,
        feedService: source);
    await database.useProfile(second.id);
    await library.subscribe(url);
    expect(library.feeds.single.feedUrl, url);
    expect(other.feeds, isEmpty);
    expect(notices, 1);
    await other.subscribe('https://other.example/rss');
    await library.remove(library.feeds.single.id);
    expect(other.feeds.single.feedUrl, 'https://other.example/rss');
  });

  test('refresh bookkeeping reuses validated episodes until a feed changes',
      () async {
    final items = List.generate(
        500,
        (index) =>
            '<item><guid>$index</guid><enclosure type="audio/mpeg" url="/$index.mp3"/></item>');
    source.response = (link) async => PodcastFeedParser.parse(
        '<rss><channel><title>Show</title>${items.join()}</channel></rss>',
        feedUrl: Uri.parse(link));
    final original = await library.subscribe(url);
    var episodes = library.feeds.single.episodes.toSet();
    expect(episodes, hasLength(500));
    final recreated = <int>[];
    void readLibrary() {
      final current = library.feeds.single.episodes;
      recreated
          .add(current.where((episode) => !episodes.contains(episode)).length);
      episodes = current.toSet();
    }

    library.changes.addListener(readLibrary);
    source.response = (_) async => throw const FormatException('Offline');
    await expectLater(library.refresh(original.id), throwsFormatException);
    await library.setRefreshInterval(original.id, 0);
    library.changes.removeListener(readLibrary);
    expect(recreated, [0, 0, 0]);
    expect(library.feeds.single.refreshIntervalMinutes, 0);

    source.response = null;
    await library.refresh(original.id);
    expect(library.feeds.single.episodes.single.title, 'Episode');
  });

  test(
      'feed errors preserve cached metadata and rejected writes do not poison later work',
      () async {
    final first = await library.subscribe(url);
    source.response =
        (_) async => throw const FormatException('Publisher unavailable');
    await expectLater(library.refresh(first.id), throwsFormatException);
    final retained = library.feeds.single;
    expect(retained.episodes.single.toJson(), first.episodes.single.toJson());
    expect(retained.updatedAt, first.updatedAt);
    expect(retained.refreshFailures, 1);
    expect(retained.refreshToken, isNull);
    expect(retained.retryAfter, now.add(const Duration(minutes: 15)));
    await expectLater(
        library.subscribe('https://youtube.com/rss'), throwsFormatException);
    source.response = null;
    await library.subscribe('https://second.example/rss');
    expect(library.feeds, hasLength(2));
  });

  test(
      'an incomplete publisher response keeps cached podcast episodes until recovery',
      () async {
    String item(String title, String media) =>
        '<item><title>$title</title><guid>episode</guid>'
        '<enclosure type="audio/mpeg" url="$media"/></item>';
    var entries = item('Available offline', 'audio.mp3');
    final publisher = PodcastFeedService(
        createClient: () => MockClient((request) async => http.Response(
            '<rss><channel><title>Show</title>$entries</channel></rss>', 200,
            request: request)));
    final saved = PodcastLibraryService.forProfile(database, database.profileId,
        feedService: publisher, clock: () => now);
    final original = await saved.subscribe(url);
    final id = original.episodes.single.id;
    now = now.add(const Duration(hours: 1));
    entries = item('Unavailable link', '');
    await expectLater(saved.refreshIfDue(original.id), throwsFormatException);
    final retained = saved.feeds.single;
    expect(retained.updatedAt, original.updatedAt);
    expect(retained.refreshFailures, 1);
    expect(saved.episodesByMediaType(video: false).single.episode.title,
        'Available offline');
    entries = item('Invalid link', 'https:///audio.mp3');
    await expectLater(saved.refresh(original.id), throwsFormatException);
    expect(saved.feeds.single.episodes.single.id, id);
    expect(saved.feeds.single.refreshFailures, 2);
    entries = item('Recovered episode', 'updated.mp3');
    final recovered = await saved.refresh(original.id);
    expect(recovered.episodes.single.id, id);
    expect(recovered.episodes.single.title, 'Recovered episode');
    expect(recovered.refreshFailures, 0);
    entries = '';
    expect((await saved.refresh(original.id)).episodes, isEmpty);
  });

  test(
      'old saved subscriptions default to hourly, settings persist and manual still refreshes',
      () async {
    final old = _feed(url).toJson()..remove('refreshIntervalMinutes');
    old['updatedAt'] = now.toIso8601String();
    await database.saveSetting(SettingsValue(
        podcastLibrarySettingName,
        jsonEncode({
          'version': 1,
          'feeds': [old]
        })));
    final id = library.feeds.single.id;
    expect(library.feeds.single.refreshIntervalMinutes, 60);
    now = now.add(const Duration(minutes: 59));
    expect(await library.refreshIfDue(id), isFalse);
    expect(source.requests, 0);
    now = now.add(const Duration(minutes: 1));
    expect(await library.refreshIfDue(id), isTrue);
    expect(source.requests, 1);
    expect(library.feeds.single.updatedAt, now);
    await library.setRefreshInterval(id, 180);
    expect(
        library.feeds.single.nextRefreshAt, now.add(const Duration(hours: 3)));
    await library.refresh(id);
    expect(library.feeds.single.refreshIntervalMinutes, 180);
    await library.setRefreshInterval(id, 0);
    now = now.add(const Duration(days: 9));
    expect(library.feeds.single.nextRefreshAt, isNull);
    expect(await library.refreshIfDue(id), isFalse);
    await library.refresh(id);
    expect(library.feeds.single.refreshIntervalMinutes, 0);
    expect(source.requests, 3);
    await expectLater(library.setRefreshInterval(id, -1), throwsArgumentError);
  });

  test(
      'concurrent readers claim a due feed once and respect interval changes and resubscriptions',
      () async {
    final separate = PodcastLibraryService.forProfile(
        database.forProfile(database.profileId), database.profileId,
        feedService: source, clock: () => now);
    final id = (await library.subscribe(url)).id;
    now = now.add(const Duration(hours: 1));
    final started = Completer<void>();
    final pending = Completer<PodcastFeed>();
    source.response = (_) {
      started.complete();
      return pending.future;
    };
    final oldJob = separate.refreshIfDue(id);
    await started.future;
    expect(await library.refreshIfDue(id), isFalse);
    await library.setRefreshInterval(id, 30);
    pending.complete(_feed(url, title: 'Late'));
    expect(await oldJob, isFalse);
    expect(library.feeds.single.title, 'Publisher');
    expect(library.feeds.single.refreshIntervalMinutes, 30);
    final secondStarted = Completer<void>();
    final pendingSecond = Completer<PodcastFeed>();
    source.response = (_) {
      secondStarted.complete();
      return pendingSecond.future;
    };
    final secondJob = separate.refreshIfDue(id);
    await secondStarted.future;
    await library.remove(id);
    source.response = (link) async => _feed(link, title: 'Resubscribed');
    await library.subscribe(url);
    pendingSecond.complete(_feed(url, title: 'Removed'));
    expect(await secondJob, isFalse);
    expect(library.feeds.single.title, 'Resubscribed');
    expect(library.feeds.single.refreshIntervalMinutes, 60);
  });

  test(
      'failures back off per feed, leave other subscriptions eligible and recover',
      () async {
    final first = await library.subscribe(url);
    final other = await library.subscribe('https://other.example/rss');
    now = now.add(const Duration(hours: 1));
    source.response = (link) async {
      if (link == url) throw const FormatException('Unavailable');
      return _feed(link);
    };
    for (final minutes in [15, 30, 60, 60]) {
      await expectLater(library.refreshIfDue(first.id), throwsFormatException);
      final feed = library.feeds.first;
      expect(feed.updatedAt, first.updatedAt);
      expect(feed.nextRefreshAt, now.add(Duration(minutes: minutes)));
      expect(await library.refreshIfDue(first.id), isFalse);
      now = feed.nextRefreshAt!;
    }
    expect(await library.refreshIfDue(other.id), isTrue);
    source.response = null;
    expect(await library.refreshIfDue(first.id), isTrue);
    expect(library.feeds.first.refreshFailures, 0);
    expect(library.feeds.first.retryAfter, isNull);
    expect(
        library.feeds.first.nextRefreshAt, now.add(const Duration(hours: 1)));
  });
}
