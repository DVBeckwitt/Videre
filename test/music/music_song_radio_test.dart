import 'dart:async';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_song_radio.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/settings/models/errors/no_server_selected.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

import 'music_recommendation_playability_fixture.dart';

const _artist = 'UC0123456789012345678901';
const _relatedArtist = 'UCabcdefghijklmnopqrstuv';

MusicTrack _track(int index, {String? artist}) => MusicTrack(
    videoId: index.toString().padLeft(11, 'r'),
    title: 'Song $index',
    artists: const ['Local display name'],
    uploaderChannelId: artist);

class _Catalog extends MusicCatalogService {
  final related = <MusicTrack>[];
  final artistSongs = <MusicTrack>[];
  final relatedRequests = <List<String>>[];
  final artistRequests = <List<String>>[];
  Object? relatedError;
  Object? artistError;
  Completer<void>? artistStarted;
  Completer<List<MusicTrack>>? pendingArtistSongs;
  bool Function()? artistRequestIsCurrent;

  @override
  Future<List<MusicTrack>> getRelatedSongs(Iterable<String> seedIds,
      {bool Function()? isCurrent}) async {
    relatedRequests.add(seedIds.toList());
    if (relatedError case final error?) throw error;
    return related;
  }

  @override
  Future<List<MusicTrack>> getArtistMixSongs(Iterable<String> artistIds,
      {bool Function()? isCurrent}) async {
    artistRequests.add(artistIds.toList());
    artistRequestIsCurrent = isCurrent;
    artistStarted?.complete();
    if (artistError case final error?) throw error;
    final pending = pendingArtistSongs;
    return pending == null ? artistSongs : await pending.future;
  }
}

class _ProgressiveCatalog extends _Catalog {
  final Future<void> releaseFinal;

  final Future<void>? nextSnapshot;

  _ProgressiveCatalog(this.releaseFinal, {this.nextSnapshot});

  @override
  Future<List<MusicTrack>> getRelatedToSong(Video seed,
      {required bool Function() isCurrent,
      bool includePlaybackWindow = false,
      Set<String> excludeVideoIds = const {},
      void Function()? onInstanceFailure,
      void Function(List<MusicTrack>)? onPartialResults,
      void Function()? onProgress}) async {
    if (nextSnapshot case final next?) {
      onPartialResults?.call(related.take(1).toList());
      await next;
    }
    onPartialResults?.call(related);
    await releaseFinal;
    return related;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Catalog catalog;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    usePlayableMusicFixtures(db);
    catalog = _Catalog();
  });
  tearDown(() async => db.close());

  Future<List<Video>> load({
    Video? seed,
    bool Function()? isCurrent,
    Iterable<MusicTrack> Function(Iterable<MusicTrack>)? eligible,
  }) =>
      loadMusicSongRadio(seed ?? _track(0, artist: _artist).toVideo(),
          catalog: catalog,
          isCurrent: isCurrent ?? () => true,
          eligible: eligible ?? (tracks) => tracks);

  List<String> ids(Iterable<Video> videos) =>
      videos.map((video) => video.videoId).toList();
  List<String> trackIds(Iterable<int> indices) =>
      [for (final index in indices) _track(index).videoId];

  Future<List<Video>> refill({
    Set<String> excluded = const {},
    Video? seed,
    Iterable<MusicTrack> Function(Iterable<MusicTrack>)? eligible,
    void Function()? onInstanceFailure,
    void Function(List<Video>)? onPartialResults,
    void Function()? onProgress,
  }) =>
      loadMusicSongRadioCandidates(seed ?? _track(0, artist: _artist).toVideo(),
          catalog: catalog,
          excludeVideoIds: excluded,
          isCurrent: () => true,
          eligible: eligible ?? (tracks) => tracks,
          onInstanceFailure: onInstanceFailure,
          onPartialResults: onPartialResults,
          onProgress: onProgress);

  test('a refill excludes the entire queue before its admission budget',
      () async {
    catalog.related.addAll([for (var i = 0; i <= 18; i++) _track(i)]);
    final excluded = trackIds(List.generate(10, (i) => i + 1)).toSet();
    final songs =
        await refill(excluded: excluded, eligible: (rows) => rows.take(6));
    expect(ids(songs), trackIds([11, 12, 13, 14, 15, 16]));
    expect(catalog.artistRequests, isEmpty);
  });

  test('upcoming and restricted rows cannot consume a limited radio lane',
      () async {
    const upcoming = MusicTrack(
        videoId: 'upcoming001',
        title: 'Upcoming',
        durationSeconds: 0,
        isUpcoming: true,
        premiereTimestamp: 1900000000);
    const private =
        MusicTrack(videoId: 'private0001', title: 'Private', isListed: false);
    const premium =
        MusicTrack(videoId: 'premium0001', title: 'Premium', premium: true);
    expect(upcoming.toVideo().isUpcoming, isTrue);
    expect(upcoming.toVideo().premiereTimestamp, upcoming.premiereTimestamp);
    expect(premium.toVideo().premium, isTrue);
    catalog.related
        .addAll([upcoming, private, premium, _track(1), _track(2), _track(3)]);
    expect(ids(await refill(eligible: (rows) => rows.take(3))),
        trackIds([1, 2, 3]));
    expect(catalog.artistRequests, isEmpty);
  });

  test('queued rows leave room for the artist fallback', () async {
    catalog.related.addAll([_track(1), _track(2), _track(3)]);
    catalog.artistSongs.addAll([_track(0), _track(1), _track(3), _track(4)]);
    expect(ids(await refill(excluded: trackIds([1, 2]).toSet())),
        trackIds([3, 4]));
    expect(catalog.artistRequests, [
      [_artist]
    ]);
  });

  test('metadata-only related songs leave room for verified substitutes',
      () async {
    usePlayableMusicFixtures(db,
        verify: (song) async => !trackIds([1, 2, 3]).contains(song.videoId));
    catalog.related.addAll([_track(1), _track(2), _track(3)]);
    catalog.artistSongs.addAll([_track(4), _track(5), _track(6)]);
    expect(ids(await refill()), trackIds([4, 5, 6]));
    expect(catalog.artistRequests, [
      [_artist]
    ]);
  });

  for (final separateSnapshots in [false, true]) {
    test(
        'radio publishes a ready song during a slower probe (separate snapshots: $separateSnapshots)',
        () async {
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<bool?>();
      final ready = Completer<void>();
      final releaseFinal = Completer<void>();
      catalog = _ProgressiveCatalog(releaseFinal.future,
          nextSnapshot: separateSnapshots ? firstStarted.future : null)
        ..related.addAll([_track(1), _track(2)]);
      final attempts = <String>[];
      usePlayableMusicFixtures(db, verify: (song) async {
        attempts.add(song.videoId);
        if (song.videoId == _track(1).videoId) {
          firstStarted.complete();
          return releaseFirst.future;
        }
        return true;
      });
      final published = <Video>[];
      final loading = refill(
          seed: _track(0).toVideo(),
          onPartialResults: (songs) {
            published.addAll(songs);
            if (!ready.isCompleted) ready.complete();
          });
      try {
        await ready.future.timeout(const Duration(seconds: 2));
        expect(ids(published), trackIds([2]));
      } finally {
        releaseFirst.complete(true);
        releaseFinal.complete();
      }
      expect(ids(await loading), trackIds([2, 1]));
      expect(ids(published), trackIds([2, 1]));
      expect(attempts, trackIds([1, 2]));
    });
  }

  test('the final radio phase probes songs skipped by a partial deadline',
      () async {
    final bothProbesStarted = Completer<void>();
    catalog = _ProgressiveCatalog(bothProbesStarted.future)
      ..related.addAll([_track(1), _track(2), _track(3)]);
    final stalled = Completer<bool?>();
    final attempts = <String>[];
    final offered = <Video>[];
    usePlayableMusicFixtures(db, verify: (song) {
      attempts.add(song.videoId);
      if (attempts.length == 2) bothProbesStarted.complete();
      return song.videoId == _track(3).videoId
          ? Future.value(true)
          : stalled.future;
    });

    // The cumulative final page is already waiting while both probe slots
    // stay occupied to the partial phase's production deadline.
    final finalRows = await refill(
        seed: _track(0).toVideo(), onPartialResults: offered.addAll);
    expect(ids(finalRows), trackIds([3]));
    expect(ids(offered), trackIds([3]));
    expect(attempts, trackIds([1, 2, 3]));
  });

  test('the final radio phase retries a probe preempted by selected playback',
      () async {
    final releaseFinal = Completer<void>();
    catalog = _ProgressiveCatalog(releaseFinal.future)
      ..related.addAll([_track(1), _track(2)]);
    final owner = Object();
    final request = Object();
    addTearDown(() => MusicStartupPriority.end(owner, request));
    var probeCount = 0;
    var cancelled = false;
    final offered = <Video>[];
    void resumeWhenReady() {
      if (cancelled && offered.isNotEmpty && !releaseFinal.isCompleted) {
        expect(ids(offered), trackIds([2]));
        expect(MusicStartupPriority.active.value, isTrue);
        releaseFinal.complete();
        scheduleMicrotask(() => MusicStartupPriority.end(owner, request));
      }
    }

    final policy = MusicRecommendationPlayability.installForTesting(db,
        preflight: (song, server, current) async {
      if (song.videoId == _track(2).videoId) return true;
      if (++probeCount > 1) {
        expect(MusicStartupPriority.active.value, isFalse);
        return true;
      }
      final aborted = Completer<bool?>();
      final detach = HttpRequestCancellation.current!.onCancel(() {
        cancelled = true;
        aborted.complete(null);
        resumeWhenReady();
      });
      try {
        MusicStartupPriority.begin(owner, request);
        return await aborted.future;
      } finally {
        detach();
      }
    });
    await policy.filter([_track(2).toVideo()], toVideo: (song) => song);

    final finalRows = await refill(
        seed: _track(0).toVideo(),
        onPartialResults: (rows) {
          offered.addAll(rows);
          resumeWhenReady();
        });
    expect(ids(finalRows), trackIds([2, 1]));
    expect(ids(offered), trackIds([2, 1]));
    expect(probeCount, 2);
  });

  test('repeated cumulative rows report settled cache evidence only once',
      () async {
    final releaseFinal = Completer<void>();
    catalog = _ProgressiveCatalog(releaseFinal.future)..related.add(_track(1));
    final policy = MusicRecommendationPlayability.forProfile(db, db.profileId);
    await policy.filter([_track(1).toVideo()], toVideo: (song) => song);
    var advances = 0;
    final finalRows = await refill(
        seed: _track(0).toVideo(),
        onPartialResults: (rows) => releaseFinal.complete(),
        onProgress: () => advances++);
    expect(ids(finalRows), trackIds([1]));
    // One cached recording and one completed catalog read. Its final
    // cumulative snapshot contains no new verification evidence.
    expect(advances, 2);
  });

  for (final filterSeed in [true, false]) {
    test(
        'a pending refill is retired on ${filterSeed ? 'seed filtering' : 'route change'}',
        () async {
      catalog.related.add(_track(1));
      final started = catalog.artistStarted = Completer<void>();
      final pending =
          catalog.pendingArtistSongs = Completer<List<MusicTrack>>();
      final request = refill();
      await started.future;
      if (filterSeed) {
        await db.saveFilter(VideoFilter(value: 'Song 0')..hideFromFeed = true);
      } else {
        PlaybackInstanceFallback.notifyChanged();
      }
      expect(catalog.artistRequestIsCurrent?.call(), isFalse);
      pending.complete([_track(2)]);
      expect(await request, isEmpty);
    });
  }

  test('hiding the related artist anchor cancels its pending supplement',
      () async {
    var admitted = true;
    catalog.related.addAll([_track(1, artist: _relatedArtist), _track(2)]);
    final started = catalog.artistStarted = Completer<void>();
    final pending = catalog.pendingArtistSongs = Completer<List<MusicTrack>>();
    final request = refill(
        seed: _track(0).toVideo(),
        eligible: (tracks) => tracks
            .where((row) => admitted || row.videoId != _track(1).videoId));
    await started.future;
    admitted = false;
    expect(catalog.artistRequestIsCurrent?.call(), isFalse);
    pending.complete([_track(3)]);
    expect(ids(await request), trackIds([2]));
  });

  test(
      'an instance refusal during supplementation keeps partial songs and signals the caller',
      () async {
    var refusals = 0;
    catalog.related.add(_track(1));
    catalog.artistError =
        InvidiousServiceError('Rate limited', statusCode: 429);
    expect(
        ids(await refill(onInstanceFailure: () => refusals++)), trackIds([1]));
    expect(refusals, 1);
  });

  test('a sparse radio adds one bounded batch of eligible artist tracks',
      () async {
    catalog.related.addAll([_track(0), _track(1), _track(1), _track(9)]);
    catalog.artistSongs.addAll([
      _track(1),
      _track(0),
      _track(9),
      for (var index = 2; index <= 8; index++) _track(index),
    ]);
    final songs = await load(
        eligible: (tracks) =>
            tracks.where((track) => track.videoId != _track(9).videoId));
    expect(ids(songs), trackIds([0, 1, 2, 3, 4, 5, 6]));
    expect(catalog.relatedRequests, [
      trackIds([0])
    ]);
    expect(catalog.artistRequests, [
      [_artist]
    ]);
  });

  test('at least three related rows skip the optional request', () async {
    catalog.related.addAll([_track(1), _track(2), _track(3)]);
    expect(ids(await load()), trackIds([0, 1, 2, 3]));
    expect(catalog.artistRequests, isEmpty);
  });

  test('the first eligible related artist can anchor the extra batch',
      () async {
    catalog.related.addAll(
        [_track(1, artist: _artist), _track(2, artist: _relatedArtist)]);
    catalog.artistSongs.add(_track(3));
    expect(
        ids(await load(
            seed: _track(0).toVideo(),
            eligible: (tracks) =>
                tracks.where((track) => track.videoId != _track(1).videoId))),
        trackIds([0, 2, 3]));
    expect(catalog.artistRequests, [
      [_relatedArtist]
    ]);
  });

  test('a display name alone does not authorize a broad fallback', () async {
    final seed = _track(0).toVideo();
    expect(await load(seed: seed), isEmpty);
    expect(catalog.artistRequests, isEmpty);
  });

  test('the optional batch can supply a tail, but never a seed-only queue',
      () async {
    catalog.artistSongs.addAll([_track(0), _track(0)]);
    expect(await load(), isEmpty);
    catalog.artistSongs.add(_track(1));
    expect(ids(await load()), trackIds([0, 1]));
  });

  test('optional failure keeps the available related rows', () async {
    catalog.related.add(_track(1));
    catalog.artistError = const MusicCatalogConnectionFailure('Unavailable');
    expect(ids(await load()), trackIds([0, 1]));
  });

  test('optional failure without any eligible rows remains unavailable',
      () async {
    catalog.artistError = const MusicCatalogConnectionFailure('Unavailable');
    await expectLater(load(), throwsA(same(catalog.artistError)));
  });

  for (final error in [
    NoServerSelected(),
    InvidiousServiceError('Rate limited', statusCode: 429),
  ]) {
    test('a primary ${error.runtimeType} never starts fallback', () async {
      catalog.relatedError = error;
      await expectLater(load(), throwsA(same(error)));
      expect(catalog.artistRequests, isEmpty);
    });
  }

  test('route cancellation discards the pending artist batch', () async {
    catalog.related.add(_track(1));
    final requested = catalog.artistStarted = Completer<void>();
    final pending = catalog.pendingArtistSongs = Completer<List<MusicTrack>>();
    var current = true;
    final result = load(isCurrent: () => current);
    await requested.future;
    current = false;
    expect(catalog.artistRequestIsCurrent?.call(), isFalse);
    pending.complete([_track(2)]);
    expect(await result, isEmpty);
  });
}
