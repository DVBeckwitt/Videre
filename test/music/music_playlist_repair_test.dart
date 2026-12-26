import 'dart:async';

import 'package:clipious/app/states/app.dart';
import 'package:clipious/globals.dart';
import 'package:clipious/home/models/db/home_layout.dart';
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_playlist_repair.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_visibility.dart';
import 'package:clipious/music/views/components/music_playlist_edit_actions.dart';
import 'package:clipious/music/views/components/music_playlist_repair.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/playlists/models/playlist.dart';
import 'package:clipious/playlists/models/playlist_reference.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';

const _server = Server(id: 'music', url: 'https://music.example', inUse: true);
const _song = Video(
    videoId: 'original001',
    title: 'First song',
    author: 'Artist',
    isListed: true,
    lengthSeconds: 142,
    musicMetadata: MusicMetadata(title: 'First song', artist: 'Artist'));
const _available = Video(
    videoId: 'available01',
    title: 'Another song',
    isListed: true,
    musicMetadata: MusicMetadata(title: 'Another song', artist: 'Artist'));
const _other = Video(videoId: 'videoonly01');
const _replacement = 'alternate01';

class _App extends AppCubit {
  _App() : super(AppState(0, _server, HomeLayout())) {
    intentDataStreamSubscription = const Stream.empty().listen((_) {});
  }

  @override
  onReady() {}

  @override
  initState() {}
}

class _DelayedRepair extends Service {
  final result = Completer<bool>();
  bool started = false;

  @override
  Future<bool> replaceLocalPlaylistMusicEntries(
    PlaylistReference source, {
    required Playlist expected,
    required Map<int, Video> replacements,
    required bool Function() isCurrent,
  }) {
    started = isCurrent();
    return result.future;
  }
}

class _Catalog extends MusicCatalogService {
  final checks = <String>[];
  final searches = <String>[];
  Object? failure;
  bool recovered = false;
  bool restricted = false;
  bool changed = false;
  MusicCollection? public;
  MusicAlternateUploadStatus status = MusicAlternateUploadStatus.ready;
  Completer<void>? wait;

  @override
  Future<MusicRecordingAvailability> checkRecordingSource(Video entry,
      {required bool Function() isCurrent}) async {
    checks.add(entry.videoId);
    if (wait != null) await wait!.future;
    if (failure case final error?) throw error;
    return entry.videoId == _song.videoId && !recovered
        ? MusicRecordingAvailability.missing
        : MusicRecordingAvailability.available;
  }

  @override
  Future<MusicAlternateUploadResult> findAlternateUploads(Video original,
      {required bool Function() isCurrent}) async {
    searches.add(original.videoId);
    final upload = original.copyWith(
        videoId: _replacement,
        isListed: restricted ? false : original.isListed,
        title: 'First song (Official Audio)',
        lengthSeconds: 142,
        playbackConnection: BackendPlayback(_server),
        dashUrl: 'https://music.example/temporary');
    return MusicAlternateUploadResult(status, automatic: upload);
  }

  @override
  Future<MusicCollection> getSavedPlaylistProgressively(String id,
      {required void Function(MusicCollection) onProgress,
      required bool Function() isCurrent,
      bool forceRefresh = false}) async {
    expect(forceRefresh, isTrue);
    final source = public!;
    return changed
        ? MusicCollection(
            id: source.id,
            title: source.title,
            isListed: true,
            tracks: source.tracks.reversed.toList())
        : source;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Catalog catalog;
  late _App app;
  late Playlist original;
  late PlaylistReference reference;
  late List<String> opened;
  late bool playable;
  late bool current;
  final before = musicCatalogService;
  late Service api;

  Playlist read() =>
      service.getLocalPlaylists().singleWhere((p) => p.title == 'Original');

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(_server);
    api = service;
    service = Service();
    app = _App();
    musicCatalogService = catalog = _Catalog();
    opened = [];
    playable = current = true;
    MusicRecommendationPlayability.installForTesting(db,
        primary: _server, respectStartupPriority: false,
        preflight: (candidate, server, active) async {
      opened.add(candidate.videoId);
      return playable;
    });
    await service.createLocalPlaylistWithEntries(
        'Original', [_song, _other, _available, _song]);
    original = read();
    reference = PlaylistReference.forPlaylist(original, db);
  });

  tearDown(() async {
    service = api;
    musicCatalogService = before;
    await app.close();
    await db.close();
  });

  MusicPlaylistRepair scanFor(List<Video> songs, {bool offline = false}) =>
      MusicPlaylistRepair(reference, songs,
          isCurrent: () => current, hasOfflineSource: (_, __) async => offline);

  test('only confirmed unavailable online songs are searched and probed',
      () async {
    final hidden = _song.copyWith(videoId: 'hidden00001');
    await MusicVisibility.forProfile(db, db.profileId)
        .setHiddenInPlaylist(reference, hidden.videoId, true);
    final scan = scanFor([
      ...original.videos,
      hidden,
      _song.copyWith(isListed: false),
      _song.copyWith(downloadPlaybackOnly: true),
      _song.copyWith(watchSource: WatchVideoAccount.fromServer(_server)),
      _song.copyWith(videoId: 'device:private')
    ]);
    final progress = <(int, int)>[];
    final results = await scan.scan((i, n) => progress.add((i, n)));
    expect(progress.last, (3, 3));
    expect(results.keys, [0, 3]);
    expect(results.values.map((video) => video?.videoId),
        [_replacement, _replacement]);
    expect(catalog.checks, [_song.videoId, _available.videoId]);
    expect(catalog.searches, [_song.videoId]);
    expect(opened, [_replacement]);
    expect(await scanFor([_song], offline: true).scan((_, __) {}), isEmpty);
    expect(catalog.searches, hasLength(1));
    playable = false;
    expect(await scanFor([_song]).scan((_, __) {}), {0: null});
  });

  test('rechecking rejects a restricted upload even when its old URL works',
      () async {
    final scan = scanFor([_song]);
    final results = await scan.scan((_, __) {});
    final approved = results[0]!;
    catalog.restricted = true;
    await expectLater(
        scan.recheck({0: approved}), throwsA(isA<MusicCatalogException>()));
    expect(opened, [_replacement]);
    expect(catalog.searches, [_song.videoId, _song.videoId]);
    expect(read().videos.first.videoId, _song.videoId);
  });

  test('outage, alternate failure, cooldown and revoked request stop a scan',
      () async {
    final songs = [_song, _available];
    Future<Map<int, Video?>> scan() => scanFor(songs).scan((_, __) {});
    catalog.failure =
        InvidiousServiceError('Temporary outage', statusCode: 500);
    await expectLater(scan(), throwsA(isA<InvidiousServiceError>()));
    expect(catalog.checks, [_song.videoId]);
    expect(catalog.searches, isEmpty);
    catalog.failure = null;
    catalog.status = MusicAlternateUploadStatus.rateLimited;
    await expectLater(scan(), throwsA(isA<MusicCatalogConnectionFailure>()));
    expect(catalog.checks, hasLength(2));
    catalog.wait = Completer();
    final pending = scan();
    await Future<void>.delayed(Duration.zero);
    current = false;
    catalog.wait!.complete();
    await expectLater(pending, throwsA(isA<MusicPlaylistAccessChanged>()));
    expect(catalog.searches, hasLength(1));
    current = true;
    final count = catalog.checks.length;
    service.rememberMusicMediaCooldown(_server, const Duration(minutes: 5));
    await expectLater(scan(), throwsA(isA<MusicCatalogConnectionFailure>()));
    expect(catalog.checks, hasLength(count));
  });

  test(
      'batch write is atomic when any occurrence is invalid, reordered, or locked',
      () async {
    final upload = _song.copyWith(videoId: _replacement);
    Future<bool> save(Playlist snapshot, {int second = 3}) =>
        service.replaceLocalPlaylistMusicEntries(reference,
            expected: snapshot,
            replacements: {0: upload, second: upload},
            isCurrent: () => true);
    expect(await save(original, second: 1), isFalse);
    expect(read().videos.first.videoId, _song.videoId);
    final order = original.videos.map((video) => video.indexId!).toList();
    final move = service.reorderLocalPlaylist(reference,
        expectedOrder: order,
        order: order.reversed.toList(),
        isCurrent: () => true);
    final write = save(original);
    expect(await move, isTrue);
    expect(await write, isFalse);
    final moved = read();
    await service.setLocalPlaylistEditLocked(reference,
        locked: true, isCurrent: () => true);
    expect(await save(moved), isFalse);
    expect(read().videos.map((v) => v.videoId),
        original.videos.reversed.map((v) => v.videoId));
  });

  Future<void> show(WidgetTester tester, Widget body) async {
    await tester.pumpWidget(BlocProvider<AppCubit>.value(
        value: app,
        child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: body))));
    await tester.pumpAndSettle();
  }

  final apply = find.byKey(const ValueKey('music-playlist-repair-apply'));
  Future<void> confirm(WidgetTester tester, {bool Function()? saved}) async {
    if (saved == null) {
      await tester.tap(apply);
    } else {
      await tester.runAsync(() async {
        await tester.tap(apply);
        await Future.doWhile(() async {
          if (saved()) return false;
          await Future<void>.delayed(const Duration(milliseconds: 1));
          return true;
        }).timeout(const Duration(seconds: 5));
      });
    }
    await tester.pumpAndSettle();
  }

  Future<void> selectRepair(WidgetTester tester) async {
    await show(tester,
        MusicPlaylistEditActions(playlist: original, reference: reference));
    expect(catalog.checks, isEmpty);
    await tester.tap(find.byKey(const ValueKey('music-playlist-edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Repair unavailable songs'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('music-playlist-repair-3')));
    await tester.pumpAndSettle();
    expect(read().videos.last.videoId, _song.videoId);
  }

  for (final retired in [false, true]) {
    testWidgets(
        'covered repair completes only its own dialog (session changed: $retired)',
        (tester) async {
      final backend = _DelayedRepair();
      service = backend;
      await selectRepair(tester);
      final page = tester.element(find.byType(MusicPlaylistEditActions));
      final repair = ModalRoute.of<int>(tester.element(apply))!;
      final navigator = Navigator.of(page);
      await tester.tap(apply);
      await tester.pump();
      expect(backend.started, isTrue);
      final newer = showDialog<int>(
          context: page,
          builder: (_) => const AlertDialog(title: Text('New dialog')));
      await tester.pump();
      if (retired) {
        app.setGlobalLoading(true);
        await tester.pump();
      }
      backend.result.complete(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('New dialog'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(await repair.popped, retired ? isNull : 1);
      // The session cancels its subscription to the app created in setUp.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      navigator.pop(42);
      await tester.pumpAndSettle();
      expect(await newer, 42);
      expect(navigator.canPop(), isFalse);
      expect(find.text('1 recording replaced.'),
          retired ? findsNothing : findsOneWidget);
    });
  }

  for (final recovers in [false, true]) {
    testWidgets(
        'edit menu repairs only checked occurrences after recheck (recovers: $recovers)',
        (tester) async {
      await selectRepair(tester);
      catalog.recovered = recovers;
      await confirm(tester,
          saved: recovers
              ? null
              : () => read().videos.last.videoId == _replacement);
      final saved = read();
      expect(saved.videos.map((v) => v.indexId),
          original.videos.map((v) => v.indexId));
      expect(saved.videos.map((v) => v.videoId), [
        _song.videoId,
        _other.videoId,
        _available.videoId,
        recovers ? _song.videoId : _replacement
      ]);
      expect(saved.videos.last.musicMetadata!.versionOrigin?.manual,
          recovers ? isNull : isTrue);
      expect(saved.videos.last.dashUrl, isNull);
      expect(
          catalog.checks, [_song.videoId, _available.videoId, _song.videoId]);
      expect(opened, [_replacement, if (!recovers) _replacement]);
    });
  }

  for (final changed in [false, true]) {
    testWidgets(
        'saved public playlist creates a local copy only for current membership (changed: $changed)',
        (tester) async {
      final source = WatchVideoSelection.bindProvisionalPlaylistMember(
          _song.copyWith(isListed: null), _server);
      final collection = catalog.public = MusicCollection(
          id: 'PLsaved',
          title: 'My playlist',
          isListed: true,
          tracks: [
            MusicTrack(
                videoId: source.videoId,
                title: 'First song',
                artists: const ['Artist'],
                durationSeconds: 142,
                watchSource: source.watchSource),
            MusicTrack(
                videoId: _available.videoId,
                title: 'Another song',
                artists: const ['Artist'],
                isListed: true),
          ]);
      final ref = PlaylistReference(
          kind: PlaylistSourceKind.public,
          profileId: db.profileId,
          playlistId: collection.id);
      await show(
          tester,
          Builder(
              builder: (context) => TextButton(
                  onPressed: () => showMusicPlaylistRepair(context,
                      reference: ref,
                      songs: collection.tracks.map((t) => t.toVideo()).toList(),
                      collection: collection,
                      isCurrent: () => true),
                  child: const Text('Scan'))));
      await tester.tap(find.text('Scan'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      catalog.changed = changed;
      await confirm(tester,
          saved: changed
              ? null
              : () => service
                  .getLocalPlaylists()
                  .any((p) => p.title == 'My playlist (repaired)'));
      final copy = service
          .getLocalPlaylists()
          .where((p) => p.title == 'My playlist (repaired)');
      if (changed) {
        expect(copy, isEmpty);
        expect(find.textContaining('Scan again'), findsOneWidget);
      } else {
        expect(copy.single.videos.map((v) => v.videoId),
            [_replacement, _available.videoId]);
        expect(copy.single.videos.first.watchSource, source.watchSource);
      }
      expect(collection.tracks.first.videoId, _song.videoId);
    });
  }
}
