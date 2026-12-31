import 'dart:convert';

import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/podcasts/models/podcast.dart';
import 'package:clipious/podcasts/services/podcast_background_refresh.dart';
import 'package:clipious/podcasts/services/podcast_feed_service.dart';
import 'package:clipious/podcasts/services/podcast_library_service.dart';
import 'package:clipious/utils/journal_sqlite_factory.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:workmanager/workmanager.dart';

class _Publisher extends PodcastFeedService {
  final calls = <String>[];
  final failing = <String>{};

  @override
  Future<PodcastFeed> fetch(String link) async {
    calls.add(link);
    if (failing.contains(link)) throw const FormatException('Offline');
    return PodcastFeedParser.parse(
        '<rss><channel><title>Version ${calls.length}</title></channel></rss>',
        feedUrl: Uri.parse(link));
  }
}

class _Scheduler extends WorkmanagerPlatform {
  final registered = <String>[];
  final cancelled = <String>[];
  int initializations = 0;

  @override
  Future<void> initialize(Function callbackDispatcher,
      {bool isInDebugMode = false}) async {
    initializations++;
  }

  @override
  Future<void> registerPeriodicTask(String uniqueName, String taskName,
      {Duration? frequency,
      Duration? flexInterval,
      Map<String, dynamic>? inputData,
      Duration? initialDelay,
      Constraints? constraints,
      ExistingPeriodicWorkPolicy? existingWorkPolicy,
      BackoffPolicy? backoffPolicy,
      Duration? backoffPolicyDelay,
      String? tag}) async {
    expect(taskName, podcastRefreshTaskName);
    expect(frequency, const Duration(minutes: 15));
    expect(constraints?.networkType, NetworkType.connected);
    expect(existingWorkPolicy, ExistingPeriodicWorkPolicy.keep);
    expect(inputData, isNull);
    registered.add(uniqueName);
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelled.add(uniqueName);
  }
}

class _SqliteFailure extends Fake implements sqflite.DatabaseException {
  _SqliteFailure(this.code);
  final int code;

  @override
  int getResultCode() => code;
}

class _Transaction extends Fake implements sqflite.Transaction {}

class _SqliteDatabase extends Fake implements sqflite.Database {
  _SqliteDatabase({this.firstBeginFailure});
  final _SqliteFailure? firstBeginFailure;
  int attempts = 0;

  @override
  Future<T> transaction<T>(Future<T> Function(sqflite.Transaction) action,
      {bool? exclusive}) async {
    attempts++;
    final failure = firstBeginFailure;
    if (attempts == 1 && failure != null) throw failure;
    return action(_Transaction());
  }
}

class _SqliteFactory extends Fake implements sqflite.DatabaseFactory {
  _SqliteFactory(this.database);
  final _SqliteDatabase database;
  sqflite.OpenDatabaseOptions? lastOptions;

  @override
  Future<sqflite.Database> openDatabase(String path,
      {sqflite.OpenDatabaseOptions? options}) async {
    lastOptions = options;
    return database;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late _Publisher publisher;

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    publisher = _Publisher();
  });
  tearDown(() => database.close());

  group('concurrent foreground and worker SQLite transactions', () {
    test('retries a busy BEGIN and executes the body once', () async {
      final raw = _SqliteDatabase(firstBeginFailure: _SqliteFailure(5));
      final db = await JournalSqliteFactory(_SqliteFactory(raw))
          .openDatabase('clipious.db');
      var writes = 0;
      final result = await db.transaction((_) async => ++writes);
      expect(result, 1);
      expect(writes, 1);
      expect(raw.attempts, 2);
    });

    test('propagates busy inside the body without replaying it', () async {
      final raw = _SqliteDatabase();
      final db = await JournalSqliteFactory(_SqliteFactory(raw))
          .openDatabase('clipious.db');
      final busy = _SqliteFailure(5);
      var writes = 0;
      await expectLater(db.transaction<void>((_) async {
        writes++;
        throw busy;
      }), throwsA(same(busy)));
      expect(writes, 1);
      expect(raw.attempts, 1);
    });

    test('propagates other BEGIN errors immediately', () async {
      final full = _SqliteFailure(13);
      final raw = _SqliteDatabase(firstBeginFailure: full);
      final db = await JournalSqliteFactory(_SqliteFactory(raw))
          .openDatabase('clipious.db');
      var writes = 0;
      await expectLater(
          db.transaction((_) async => ++writes), throwsA(same(full)));
      expect(writes, 0);
      expect(raw.attempts, 1);
    });

    test('only the worker requests a separate native handle', () async {
      for (final independent in [false, true]) {
        final delegate = _SqliteFactory(_SqliteDatabase());
        final factory =
            JournalSqliteFactory(delegate, independent: independent);
        await factory.openDatabase('clipious.db',
            options: sqflite.OpenDatabaseOptions(singleInstance: true));
        expect(delegate.lastOptions?.singleInstance, !independent);
      }
    });
  });

  _Scheduler mockScheduler() {
    // The first Workmanager() on Android installs the native implementation.
    // Initialize that singleton before swapping in the test scheduler.
    Workmanager();
    final original = WorkmanagerPlatform.instance;
    final scheduler = _Scheduler();
    WorkmanagerPlatform.instance = scheduler;
    addTearDown(() => WorkmanagerPlatform.instance = original);
    return scheduler;
  }

  test(
      'cold large RSS libraries apply the same validated schedule and profile ownership',
      () async {
    final scheduler = mockScheduler();
    final profile = await database.createProfile('Other');
    final owner = database.forProfile(profile.id);
    final library = PodcastLibraryService.forProfile(database, profile.id);
    final id = 'a' * 64;
    final manual = {
      'id': id,
      'title': 'Manual',
      'feedUrl': 'https://publisher.example/manual',
      'episodes': [],
      'refreshIntervalMinutes': 0,
    };
    final automatic = {...manual, 'refreshIntervalMinutes': 60};
    Future<void> save(List<Object> rows) => owner.saveSetting(SettingsValue(
        podcastLibrarySettingName,
        jsonEncode(
            {'version': 1, 'feeds': rows, 'padding': 'x' * (256 * 1024)})));

    // Duplicate IDs retain the first valid feed. A malformed feed with a
    // positive interval must never enable background refresh.
    await save([
      manual,
      automatic,
      {...automatic, 'id': 'invalid'}
    ]);
    await syncPodcastRefreshSchedule(database);
    expect(scheduler.cancelled, [podcastRefreshTaskName]);
    expect(library.feeds.single.refreshIntervalMinutes, 0);

    await save([automatic]);
    await syncPodcastRefreshSchedule(database);
    expect(scheduler.registered, [podcastRefreshTaskName]);
    expect(library.feeds.single.refreshIntervalMinutes, 60);

    // A just-started decode cannot publish an earlier setting over an edit.
    await save([
      {...automatic, 'title': 'Before edit'}
    ]);
    final pending = library.hasAutomaticRefresh();
    await save([manual]);
    await pending;
    expect(await library.hasAutomaticRefresh(), isFalse);
    expect(library.feeds.single.title, 'Manual');

    await save([automatic]);
    final retiring = library.hasAutomaticRefresh();
    await database.deleteProfile(profile.id);
    await retiring;
    await syncPodcastRefreshSchedule(database);
    expect(scheduler.registered, hasLength(1));
    expect(scheduler.cancelled, hasLength(2));
    expect(publisher.calls, isEmpty);
  });

  test('one RSS job covers enabled feeds in every local profile', () async {
    final scheduler = mockScheduler();
    final profile = await database.createProfile('Other');
    final library = PodcastLibraryService.forProfile(database, profile.id,
        feedService: publisher);
    await syncPodcastRefreshSchedule(database);
    final feed = await library.subscribe('https://publisher.example/rss');
    await syncPodcastRefreshSchedule(database);
    await library.setRefreshInterval(feed.id, 0);
    await syncPodcastRefreshSchedule(database);
    expect(scheduler.initializations, 1);
    expect(scheduler.registered, [podcastRefreshTaskName]);
    expect(
        scheduler.cancelled, [podcastRefreshTaskName, podcastRefreshTaskName]);
    expect(publisher.calls, hasLength(1));
  });

  test('Linux schedules and stops RSS without the Android worker', () async {
    final scheduler = mockScheduler();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final library = PodcastLibraryService.forProfile(
        database, database.profileId,
        feedService: publisher);
    final feed = await library.subscribe('https://publisher.example/rss');
    await syncPodcastRefreshSchedule(database);
    await library.setRefreshInterval(feed.id, 0);
    await syncPodcastRefreshSchedule(database);
    expect(scheduler.initializations, 0);
    expect(scheduler.registered, isEmpty);
    expect(scheduler.cancelled, isEmpty);
    expect(publisher.calls, [feed.feedUrl]);
  });

  test(
      'worker updates due feeds across profiles; manual, fresh and backed-off feeds stay local',
      () async {
    final profile = await database.createProfile('Other');
    final past = DateTime.now().toUtc().subtract(const Duration(hours: 2));
    final first = PodcastLibraryService.forProfile(database, database.profileId,
        feedService: publisher, clock: () => past);
    final other = PodcastLibraryService.forProfile(database, profile.id,
        feedService: publisher, clock: () => past);
    final failing = await first.subscribe('https://publisher.example/failing');
    final manual = await first.subscribe('https://publisher.example/manual');
    await first.setRefreshInterval(manual.id, 0);
    final hourly = await other.subscribe('https://other.example/hourly');
    final fresh = await other.subscribe('https://other.example/daily');
    await other.setRefreshInterval(fresh.id, 1440);
    publisher.calls.clear();
    publisher.failing.add(failing.feedUrl);
    await refreshDuePodcasts(database, feedService: publisher);
    expect(publisher.calls, unorderedEquals([failing.feedUrl, hourly.feedUrl]));
    expect(first.feeds.singleWhere((feed) => feed.id == failing.id).title,
        failing.title);
    expect(other.feeds.singleWhere((feed) => feed.id == hourly.id).updatedAt,
        isNot(hourly.updatedAt));
    await refreshDuePodcasts(database, feedService: publisher);
    expect(publisher.calls, hasLength(2));
  });
}
