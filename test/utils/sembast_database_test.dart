import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/explicit_music_download.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast.dart';

import '../support/media_companion_transport.dart';

void main() {
  late SembastSqfDb database;

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
  });

  tearDown(() => database.close());

  const song = DownloadedVideo(
      videoId: 'song',
      title: 'Song',
      author: 'Artist',
      musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'),
      audioOnly: true,
      downloadComplete: true,
      lengthSeconds: 90,
      quality: 'audio');

  test('legacy Music dates remain unknown until a matching file supplies one',
      () async {
    final raw = song.toJson()
      ..remove('completedAt')
      ..remove('estimatedAddedAt')
      ..remove('providerAddedAt');
    await database.downloadedVideosStore
        .record(song.videoId)
        .put(database.db, raw);
    final legacy = database.getDownloadByVideoId(song.videoId)!;
    await database.upsertDownload(legacy.copyWith(title: 'Refreshed'));
    expect(database.getDownloadByVideoId(song.videoId)!.completedAt, isNull);
    final first = DateTime.utc(2022, 3, 2);
    final later = DateTime.utc(2025, 5, 6);
    expect(await database.backfillMusicDownloadDate(legacy, first), first);
    expect(await database.backfillMusicDownloadDate(legacy, later), first);
    expect(
        await database.backfillMusicDownloadDate(
            legacy.copyWith(storageUri: 'another-file'), later,
            fromProvider: true),
        isNull);
    expect(
        await database.backfillMusicDownloadDate(legacy, later,
            fromProvider: true),
        later);
    expect(
        await database.backfillMusicDownloadDate(legacy, first,
            fromProvider: true),
        later);
    await database.upsertDownload(legacy.copyWith(author: 'Updated artist'));
    final saved = database.getDownloadByVideoId(song.videoId)!;
    expect(saved.completedAt, isNull);
    expect(saved.estimatedAddedAt, first);
    expect(saved.providerAddedAt, later);
    expect(saved.providerAddedAt!.isUtc, isTrue);
    expect(musicDownloadFingerprint(saved), musicDownloadFingerprint(legacy));
    expect(
        saved.hasSameSavedData(
            saved.copyWith(providerAddedAt: null, estimatedAddedAt: null)),
        isTrue);
    await database.deleteDownload(saved);
    expect(await database.backfillMusicDownloadDate(legacy, first), isNull);
    expect(database.getDownloadByVideoId(song.videoId), isNull);
  });

  test(
      'Music completion survives stale metadata, and redownload gets a new date',
      () async {
    final first = DateTime.utc(2024, 5, 9);
    final second = DateTime.utc(2025, 1, 1);
    await database.upsertDownload(song.copyWith(completedAt: first));
    await database.upsertDownload(song.copyWith(title: 'Updated song'));
    final saved = database.getDownloadByVideoId(song.videoId)!;
    expect(saved.completedAt, first);
    expect(saved.completedAt!.isUtc, isTrue);
    expect(
        await database.backfillMusicDownloadDate(saved, second,
            fromProvider: true),
        isNull);
    await database.deleteDownload(saved);
    await database.upsertDownload(song.copyWith(downloadComplete: false));
    expect(database.getDownloadByVideoId(song.videoId)!.completedAt, isNull);
    await database.upsertDownload(song.copyWith(completedAt: second));
    await database.upsertDownload(saved);
    final redownloaded = database.getDownloadByVideoId(song.videoId)!;
    expect(redownloaded.completedAt, second);
    expect(redownloaded.estimatedAddedAt, isNull);
    expect(redownloaded.providerAddedAt, isNull);
  });

  test('concurrent server selections leave exactly one selected server',
      () async {
    const first = Server(url: 'https://first.example');
    const second = Server(url: 'https://second.example');
    await database.upsertServer(first);
    await database.upsertServer(second);

    await Future.wait([
      database.useServer(first),
      database.useServer(second),
    ]);

    final servers = await database.getServers();
    expect(servers.where((server) => server.inUse).map((server) => server.url),
        [second.url]);
  });

  test('concurrent server deletions preserve a selected survivor', () async {
    const first = Server(url: 'https://first.example', authToken: 'first');
    const second = Server(url: 'https://second.example', authToken: 'second');
    await database.upsertServer(first);
    await database.upsertServer(second);
    await Future.wait(
        [database.deleteServer(first), database.deleteServer(second)]);

    final survivor = (await database.getServers()).single;
    expect(survivor.inUse, isTrue);
    expect(survivor.authToken, survivor.url == first.url ? 'first' : 'second');
  });

  test(
      'deleting a selected account from an older snapshot commits its fallback',
      () async {
    const first = Server(url: 'https://first.example');
    const second = Server(url: 'https://second.example');
    await database.upsertServer(first);
    await database.upsertServer(second);
    await database.deleteServer(first);
    expect(database.getAccount(second.accountId)?.inUse, isTrue);
    await database.deleteServerById(second);
    expect(await database.getServers(), isEmpty);
  });

  test('guarded account deletion rolls back if native revocation fails',
      () async {
    final platform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = platform);
    const first = Server(url: 'https://first.example');
    const second = Server(url: 'https://second.example');
    const origin = 'https://media.example';
    var revocations = 0;
    mockMediaCompanionTransport(onSetOrigins: (call) async {
      if ((call.arguments['origins'] as List?)?.isEmpty == true) {
        revocations++;
        throw PlatformException(code: 'UNAVAILABLE');
      }
    });
    await database.upsertServer(first);
    await database.setMediaCompanionOrigin(first, origin, enabled: true);
    await database.deleteServer(first);
    expect(revocations, 0);
    await database.upsertServer(second);
    await expectLater(
        database.deleteServer(first), throwsA(isA<PlatformException>()));
    expect(revocations, 1);
    expect(
        database.getAccount(first.accountId)?.mediaCompanionOrigins, [origin]);
    expect(database.getAccount(first.accountId)?.inUse, isTrue);
    expect(database.getAccount(second.accountId)?.inUse, isFalse);
  });

  test('log cleanup keeps the newest entries independent of record order',
      () async {
    await database.db.transaction((txn) async {
      for (var index = maxLogs + 1; index >= 0; index--) {
        await database.appLogsStore.record('log-$index').put(
            txn,
            AppLog(
                    level: 'INFO',
                    logger: 'test',
                    time: DateTime.utc(2026).add(Duration(seconds: index)),
                    message: '$index')
                .toJson());
      }
    });

    await Future.wait([database.cleanOldLogs(), database.cleanOldLogs()]);

    expect(database.getAppLogs(), hasLength(maxLogs));
    expect(database.getAppLogs().map((log) => log.message),
        isNot(anyOf(contains('0'), contains('1'))));
    await database.cleanOldLogs();
    expect(database.getAppLogs(), hasLength(maxLogs));
  });
}
