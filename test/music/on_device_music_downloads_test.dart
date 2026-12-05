import 'dart:async';

import 'package:clipious/downloads/models/downloaded_video.dart';
import 'package:clipious/downloads/services/download_storage.dart';
import 'package:clipious/music/models/local_music_browse.dart';
import 'package:clipious/music/services/local_music_library.dart';
import 'package:clipious/music/services/on_device_music_downloads.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';

class _ProbedStorage extends DownloadStorage {
  final Map<String, Future<List<MusicFileProbe>>> replies = {};

  @override
  Future<List<MusicFileProbe>> probeMusicFiles(
      String profileId, Iterable<DownloadedVideo> downloads,
      {bool includeFileDates = false}) {
    expect(includeFileDates, isTrue);
    return replies[profileId]!;
  }
}

class _DetailStorage extends DownloadStorage {
  _DetailStorage(this.lookup);

  final List<MusicFileProbe> Function(List<DownloadedVideo>, bool) lookup;

  @override
  Future<List<MusicFileProbe>> probeMusicFiles(
          String profileId, Iterable<DownloadedVideo> downloads,
          {bool includeFileDates = false}) async =>
      lookup(downloads.toList(), includeFileDates);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const local = MethodChannel('com.github.dvbeckwitt.videre/local_music');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const tree = 'content://documents/tree/primary%3AMusic';
  const shared = '$tree/document/primary%3AMusic%2Fshared.flac';
  const copy = '$tree/document/primary%3AMusic%2Fcopy.flac';
  const downloaded = DownloadedVideo(
    videoId: 'shared',
    title: 'Same title',
    lengthSeconds: 20,
    quality: 'audio',
    musicMetadata: MusicMetadata(title: 'Same title', artist: 'Band'),
    audioOnly: true,
    downloadComplete: true,
    storageUri: shared,
    folderUri: tree,
  );
  final proof = 'a' * 64;
  MusicFileProbe probe(DownloadedVideo file, String identity,
          {DateTime? added, DateTime? modified}) =>
      (
        download: file,
        uri: file.storageUri ?? 'file:///data/app/${file.videoId}.flac',
        identity: identity,
        byteLength: 777,
        dateAdded: added,
        dateModified: modified,
      );

  tearDown(() => messenger.setMockMethodCallHandler(local, null));

  for (final change in ['deleted', 'redownloaded', 'legacy redownloaded']) {
    test('late File details do not date a $change download', () async {
      final database = await SembastSqfDb.createInMemory();
      addTearDown(database.close);
      final originalDate = DateTime.utc(2023);
      final original = change == 'legacy redownloaded'
          ? downloaded.copyWith(estimatedAddedAt: originalDate)
          : downloaded.copyWith(completedAt: originalDate);
      await database.upsertDownload(original);
      final lateProbe = probe(original, proof, modified: DateTime.utc(2025));
      final stillPresent = await resolveMusicDownloadEntry(database, lateProbe);
      expect(stillPresent?.dateAdded, originalDate);

      await database.deleteDownload(original);
      if (change != 'deleted') {
        await database.upsertDownload(
            downloaded.copyWith(completedAt: DateTime.utc(2024)));
      }
      expect(await resolveMusicDownloadEntry(database, lateProbe), isNull);
    });
  }

  test(
      'mixed dates keep exact and estimated additions, with undated songs last',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final library = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(library.dispose);
    messenger.setMockMethodCallHandler(
        local,
        (call) async => switch (call.method) {
              'getFolder' => {'uri': tree, 'name': 'Music'},
              'listTracks' => [
                  {
                    'uri': copy,
                    'title': 'Imported',
                    'addedMs': 3000,
                    'modifiedMs': 1000,
                    'firstSeen': true
                  },
                ],
              'matchDownloadTracks' => {},
              _ => null,
            });
    await library.refresh();
    DateTime date(int ms) =>
        DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    DownloadedVideo private(String name) => downloaded.copyWith(
        videoId: name,
        musicMetadata: MusicMetadata(title: name, artist: 'Band'),
        storageUri: null,
        folderUri: null);
    final done = private('Done').copyWith(completedAt: date(5000));
    final legacy = private('Legacy');
    final unknown = private('Unknown');
    final incomplete = private('Incomplete').copyWith(downloadComplete: false);
    final missing = private('Missing');
    final managed = [done, legacy, unknown, incomplete, missing];
    for (final file in managed) {
      await database.upsertDownload(file);
    }
    final storage = _ProbedStorage();
    final downloads = OnDeviceMusicDownloads(storage: storage);
    addTearDown(downloads.dispose);
    Future<void> refresh(int modified) async {
      storage.replies[database.profileId] = Future.value([
        probe(done, 'a' * 64, added: date(99000), modified: date(1500)),
        probe(legacy, 'b' * 64, modified: date(modified)),
        probe(unknown, 'c' * 64),
      ]);
      await downloads.refresh(library, database.profileId, managed,
          database: database);
    }

    await refresh(2000);
    await refresh(6000);
    final rows = downloads.entries(library, database.profileId);
    List<String> order(LocalMusicTrackSortField field, bool descending) =>
        LocalMusicTrackSort(field, descending)
            .order(rows)
            .map((r) => r.title)
            .toList();
    expect(order(LocalMusicTrackSortField.dateAdded, true),
        ['Done', 'Imported', 'Legacy', 'Unknown']);
    expect(order(LocalMusicTrackSortField.dateAdded, false),
        ['Legacy', 'Imported', 'Done', 'Unknown']);
    expect(order(LocalMusicTrackSortField.dateModified, true),
        ['Legacy', 'Done', 'Imported', 'Unknown']);
    final imported = rows.singleWhere((row) => row.title == 'Imported');
    expect(imported.firstSeen, isTrue);
    expect(imported.dateAddedEstimated, isFalse);
    final estimated = rows.singleWhere((row) => row.title == 'Legacy');
    expect(estimated.firstSeen, isFalse);
    expect(estimated.dateAddedEstimated, isTrue);
    expect(estimated.dateAdded, date(2000));
    expect(estimated.dateModified, date(6000));
    expect(
        database.getDownloadByVideoId('Legacy')?.estimatedAddedAt, date(2000));
    expect(rows.singleWhere((row) => row.title == 'Unknown').dateAdded, isNull);
  });

  test(
      'verified alias enriches legacy dates and survives loss of folder access',
      () async {
    var authorized = true;
    var firstSeen = true;
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final early = DateTime.utc(2023);
    final actual = DateTime.utc(2022);
    final changed = DateTime.utc(2024);
    final legacy = downloaded.copyWith(estimatedAddedAt: early);
    await database.upsertDownload(legacy);
    messenger.setMockMethodCallHandler(
        local,
        (call) async => switch (call.method) {
              'getFolder' => authorized ? {'uri': tree, 'name': 'Music'} : null,
              'listTracks' => [
                  {
                    'uri': shared,
                    'title': 'Indexed version',
                    'addedMs': actual.millisecondsSinceEpoch,
                    'firstSeen': firstSeen,
                    'modifiedMs': changed.millisecondsSinceEpoch
                  },
                ],
              'matchDownloadTracks' => {
                  'shared': [shared]
                },
              _ => null,
            });
    final library = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(library.dispose);
    await library.refresh();
    final storage = _ProbedStorage();
    storage.replies[database.profileId] = Future.value([probe(legacy, proof)]);
    final downloads = OnDeviceMusicDownloads(storage: storage);
    addTearDown(downloads.dispose);
    await downloads.refresh(library, database.profileId, [legacy],
        database: database);
    final firstScan = downloads.entries(library, database.profileId).single;
    expect(firstScan.dateAdded, early);
    expect(firstScan.dateAddedEstimated, isTrue);
    expect(firstScan.firstSeen, isFalse);
    firstSeen = false;
    await library.refresh(force: true);
    await downloads.refresh(library, database.profileId, [legacy],
        database: database);
    final alias = downloads.entries(library, database.profileId).single;
    expect(alias.deviceTrack?.uri, shared);
    expect(alias.download, isNull);
    expect(alias.dateAdded?.toUtc(), actual);
    expect(alias.dateAddedEstimated, isFalse);
    expect(alias.dateModified?.toUtc(), changed);
    expect(database.getDownloadByVideoId('shared')?.providerAddedAt, actual);
    authorized = false;
    final detached = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(detached.dispose);
    await detached.initialize();
    await downloads.refresh(detached, database.profileId, [legacy],
        database: database);
    final managed = downloads.entries(detached, database.profileId).single;
    expect(managed.download?.videoId, 'shared');
    expect(managed.dateAdded?.toUtc(), actual);
    expect(managed.dateAddedEstimated, isFalse);
    expect(managed.dateModified, isNull);
  });

  test('an unreachable provider does not hide a confirmed shared download',
      () async {
    messenger.setMockMethodCallHandler(local, (call) async {
      return switch (call.method) {
        'getFolder' => {
            'uri': tree,
            'name': 'Music',
            'isDocumentProvider': true
          },
        'listTracks' => throw PlatformException(code: 'SCAN_UNAVAILABLE'),
        _ => throw MissingPluginException(),
      };
    });
    final library = LocalMusicLibrary();
    addTearDown(library.dispose);
    await library.refresh();
    expect(library.isProviderUnreachable(library.roots.single), isTrue);

    final storage = _ProbedStorage()
      ..replies[downloaded.profileId] =
          Future.value([probe(downloaded, proof)]);
    final downloads = OnDeviceMusicDownloads(storage: storage);
    addTearDown(downloads.dispose);
    await downloads.refresh(library, downloaded.profileId, [downloaded]);
    expect(downloads.entries(library, downloaded.profileId).single.download,
        downloaded);
  });

  test('indexed File details only requests dates for a matched shared file',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final unrelated =
        downloaded.copyWith(videoId: 'unrelated', storageUri: copy);
    final private = downloaded.copyWith(
        videoId: 'private', storageUri: null, folderUri: null);
    for (final file in [downloaded, unrelated, private]) {
      await database.upsertDownload(file);
    }
    messenger.setMockMethodCallHandler(
        local,
        (call) async => switch (call.method) {
              'getFolder' => {'uri': tree, 'name': 'Music'},
              'listTracks' => [
                  {'uri': shared, 'title': 'Same title'},
                  {'uri': copy, 'title': 'Same title'},
                ],
              'matchDownloadTracks' => {
                  'shared': [shared]
                },
              _ => null,
            });
    final library = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(library.dispose);
    await library.refresh();
    final track = library.tracks.firstWhere((track) => track.uri == shared);
    final otherTrack = library.tracks.firstWhere((track) => track.uri == copy);
    var current = true;
    var cancel = false;
    final requests = <(bool, List<String>)>[];
    final modified = DateTime.utc(2022);
    final storage = _DetailStorage((files, dates) {
      requests.add((dates, files.map((file) => file.videoId).toList()));
      if (cancel) current = false;
      return [
        for (final file in files)
          probe(file, file.videoId == 'shared' ? proof : 'b' * 64,
              modified: dates ? modified : null)
      ];
    });
    final cold = await resolveIndexedMusicDetails(library, database, track,
        isCurrent: () => current, storage: storage);
    expect(cold?.deviceTrack, same(track));
    expect(cold?.dateAddedEstimated, isTrue);
    expect(cold?.dateAdded, modified);
    expect(requests.map((request) => request.$1), [false, true]);
    expect(requests.first.$2, unorderedEquals(['shared', 'unrelated']));
    expect(requests.last.$2, ['shared']);
    requests.clear();
    final warm = await resolveIndexedMusicDetails(library, database, track,
        isCurrent: () => current, storage: storage);
    expect(warm?.dateAdded, modified);
    expect(requests.single.$1, isTrue);
    expect(requests.single.$2, ['shared']);
    requests.clear();
    cancel = true;
    expect(
        await resolveIndexedMusicDetails(library, database, otherTrack,
            isCurrent: () => current, storage: storage),
        isNull);
    expect(requests.single.$1, isFalse);
  });

  test('remember a proven hidden shared copy when source access goes away',
      () async {
    var authorized = true;
    messenger.setMockMethodCallHandler(local, (call) async {
      return switch (call.method) {
        'getFolder' => authorized ? {'uri': tree, 'name': 'Music'} : null,
        'listTracks' => [
            {'uri': shared, 'title': 'Same title', 'visibilityKey': 'b' * 64},
            {'uri': copy, 'title': 'Same title', 'visibilityKey': 'c' * 64},
          ],
        'matchDownloadTracks' => {
            'shared': [shared]
          },
        _ => throw MissingPluginException(),
      };
    });
    final database = SembastSqfDb(
        await newDatabaseFactoryMemory().openDatabase('download-alias'));
    addTearDown(database.close);
    await database.getProfiles();
    final library = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(library.dispose);
    await library.refresh();
    final original = library.tracks.first;
    await library.hideTrack(original);

    final independent = downloaded.copyWith(
        videoId: 'private', storageUri: null, folderUri: null);
    final storage = _ProbedStorage();
    storage.replies[database.profileId] = Future.value([
      probe(downloaded, proof),
      probe(independent, 'd' * 64),
    ]);
    final downloads = OnDeviceMusicDownloads(storage: storage);
    addTearDown(downloads.dispose);
    await downloads
        .refresh(library, database.profileId, [downloaded, independent]);
    final visible = downloads.entries(library, database.profileId);
    expect(
        visible
            .where((entry) => entry.deviceTrack != null)
            .single
            .deviceTrack!
            .uri,
        copy);
    expect(visible.where((entry) => entry.download != null).single.download,
        independent);
    expect(library.hiddenDownloadProofs, {proof});

    authorized = false;
    final reopened = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    await downloads
        .refresh(reopened, database.profileId, [downloaded, independent]);
    expect(downloads.entries(reopened, database.profileId).single.download,
        independent);

    await reopened.restoreTrack(reopened.hiddenTracks.single);
    expect(
        downloads
            .entries(reopened, database.profileId)
            .map((row) => row.download),
        [downloaded, independent]);
  });

  test('a folder rule suppresses only the currently verified download alias',
      () async {
    var authorized = true;
    messenger.setMockMethodCallHandler(local, (call) async {
      return switch (call.method) {
        'getFolder' => authorized ? {'uri': tree, 'name': 'Music'} : null,
        'listTracks' => [
            {
              'uri': shared,
              'title': 'Same title',
              'visibilityKey': 'b' * 64,
              'folderLocations': [
                {'key': 'c' * 64, 'label': 'Music / Drafts'},
              ],
            },
            {'uri': copy, 'title': 'Same title', 'visibilityKey': 'd' * 64},
          ],
        'matchDownloadTracks' => {
            'shared': [shared]
          },
        _ => throw MissingPluginException(),
      };
    });
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final library = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(library.dispose);
    await library.refresh();
    final original = library.tracks.first;

    final independent = downloaded.copyWith(
      videoId: 'separate',
      storageUri: '$tree/document/opaque-separate',
    );
    final private = downloaded.copyWith(
        videoId: 'private', storageUri: null, folderUri: null);
    for (final file in [downloaded, independent, private]) {
      await database.upsertDownload(file);
    }
    final storage = _ProbedStorage();
    storage.replies[database.profileId] = Future.value([
      probe(downloaded, proof),
      probe(independent, 'e' * 64),
      probe(private, 'f' * 64),
    ]);
    final downloads = OnDeviceMusicDownloads(storage: storage);
    addTearDown(downloads.dispose);
    final managed = [downloaded, independent, private];
    List<String> visible(LocalMusicLibrary source) => downloads
        .entries(source, database.profileId)
        .map((entry) => entry.deviceTrack?.uri ?? entry.download!.videoId)
        .toList();

    await downloads.refresh(library, database.profileId, managed);
    expect(visible(library), [shared, copy, 'separate', 'private']);
    await library.setFolderExcluded(original.folderLocations.single, true);
    expect(visible(library), [copy, 'separate', 'private']);
    expect(library.hiddenDownloadProofs, isEmpty);
    expect(
        database.getDownloadByVideoId(downloaded.videoId)?.storageUri, shared);

    await library.setExclusionOverride(original, true);
    expect(visible(library), [shared, copy, 'separate', 'private']);
    await library.setExclusionOverride(original, false);
    expect(visible(library), [copy, 'separate', 'private']);

    authorized = false;
    final detached = LocalMusicLibrary(visibilityDatabase: () => database);
    addTearDown(detached.dispose);
    await detached.initialize();
    await downloads.refresh(detached, database.profileId, managed);
    expect(visible(detached), ['shared', 'separate', 'private']);
  });

  test('late probe cannot publish an earlier profile’s downloads', () async {
    messenger.setMockMethodCallHandler(local, (call) async => null);
    final library = LocalMusicLibrary();
    addTearDown(library.dispose);
    final first = Completer<List<MusicFileProbe>>();
    final second = downloaded.copyWith(profileId: 'other', videoId: 'other');
    final storage = _ProbedStorage()
      ..replies['default'] = first.future
      ..replies['other'] = Future.value([probe(second, proof)]);
    final downloads = OnDeviceMusicDownloads(storage: storage);
    addTearDown(downloads.dispose);

    final stale = downloads.refresh(library, 'default', [downloaded]);
    await downloads.refresh(library, 'other', [downloaded, second]);
    first.complete([probe(downloaded, proof)]);
    await stale;
    expect(downloads.entries(library, 'default'), isEmpty);
    expect(downloads.entries(library, 'other').single.download, second);
  });

  test('deleted profile cannot publish late probes or file details', () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final person = await database.createProfile('Music');
    final owner = database.forProfile(person.id);
    final file = downloaded.copyWith(profileId: person.id);
    await owner.upsertDownload(file);
    final pending = Completer<List<MusicFileProbe>>();
    final storage = _ProbedStorage()..replies[person.id] = pending.future;
    final downloads = OnDeviceMusicDownloads(storage: storage);
    final library = LocalMusicLibrary();
    addTearDown(downloads.dispose);
    addTearDown(library.dispose);
    final reading =
        downloads.refresh(library, person.id, [file], database: owner);
    final proofBeforeDeletion =
        probe(file, proof, modified: DateTime.utc(2023));
    await database.deleteProfile(person.id);
    pending.complete([proofBeforeDeletion]);
    await reading;
    expect(downloads.entries(library, person.id), isEmpty);
    expect(await resolveMusicDownloadEntry(owner, proofBeforeDeletion), isNull);
    expect(database.getDownloadByVideoId(file.videoId), isNull);
  });

  test('file details discard a date write queued after its owner is deleted',
      () async {
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    final person = await database.createProfile('Music');
    final owner = database.forProfile(person.id);
    final file = downloaded.copyWith(profileId: person.id);
    await owner.upsertDownload(file);
    final entered = Completer<void>();
    final resume = Completer<void>();
    final held = database.db.transaction((txn) async {
      entered.complete();
      await resume.future;
    });
    await entered.future;
    final deleting = database.deleteProfile(person.id);
    final resolving = resolveMusicDownloadEntry(
        owner, probe(file, proof, modified: DateTime.utc(2023)));
    resume.complete();
    await held;
    await deleting;
    expect(await resolving, isNull);
    expect(database.getDownloadByVideoId(file.videoId), isNull);
  });
}
