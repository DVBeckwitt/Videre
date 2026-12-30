import 'dart:convert';

import 'package:clipious/music/models/music_charts.dart';
import 'package:clipious/music/models/music_collection.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_discover_cache.dart';
import 'package:clipious/music/services/music_availability_history.dart';
import 'package:clipious/music/services/music_listening_history.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/network/socks_proxy.dart';
import 'package:clipious/settings/models/db/person_profile.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late SembastSqfDb database;
  const profile = PersonProfile.defaultId;
  const source =
      Server(id: 'music', url: 'https://catalog.example', profileId: profile);
  const song = MusicTrack(
    videoId: 'discover001',
    title: 'Public recording',
    uploaderChannelId: 'UC1234567890123456789012',
    uploaderChannelUrl: '/@catalog-artist',
    uploaderName: 'Catalog Artist',
    isListed: true,
  );

  MusicDiscoverCache cache({
    IDbClient? owner,
    Server server = source,
    String country = 'US',
    String filters = '[]',
    SocksProxyConfig? proxy,
  }) =>
      MusicDiscoverCache.forProfile(owner ?? database, server.profileId,
          source: server,
          country: country,
          filters: filters,
          proxy: proxy ?? SocksProxyConfig());

  setUp(() async => database = await SembastSqfDb.createInMemory());
  tearDown(() async => database.close());

  test('Discover restores display metadata across cache owners in one scope',
      () async {
    await cache().writeSongs(null, [song], isCurrent: () => true);
    final restored =
        cache(owner: database.forProfile(profile)).readSongs(null)!.single;
    expect(restored.videoId, song.videoId);
    expect(restored.uploaderChannelId, song.uploaderChannelId);
    expect(restored.uploaderChannelUrl, song.uploaderChannelUrl);
    expect(restored.uploaderName, song.uploaderName);
    expect(cache().readSongs('Other artist'), isNull);

    expect(cache(server: source.copyWith(id: 'other')).readSongs(null), isNull);
    expect(
        cache(server: source.copyWith(url: 'https://other.example'))
            .readSongs(null),
        isNull);
    expect(cache(country: 'GB').readSongs(null), isNull);
    expect(cache(filters: '[["new"]] ').readSongs(null), isNull);
    expect(
        cache(proxy: SocksProxyConfig(enabled: true)).readSongs(null), isNull);

    final other = await database.createProfile('Other listener');
    expect(cache(server: source.copyWith(profileId: other.id)).readSongs(null),
        isNull);
  });

  test('search previews are never shared with another connection', () async {
    const preview = MusicTrack(
      videoId: 'discover001',
      title: 'Artist - Song (Official Audio)',
      uploaderChannelId: 'UC1234567890123456789012',
      uploaderName: 'Artist',
      isListed: true,
      discoveryPreview: true,
    );
    await cache().writeSongs(null, [preview],
        publicCandidates: [preview], isCurrent: () => true);
    expect(cache().readSongs(null)!.single.discoveryPreview, isTrue);
    expect(cache(server: source.copyWith(id: 'other')).readSongs(null), isNull);
  });

  test('only a full discovery snapshot is dated for the matching connection',
      () async {
    final shelf = cache();
    await shelf.writePartialSongs(null, [song], isCurrent: () => true);
    expect(shelf.readSongs(null), isNotEmpty);
    expect(shelf.songsUpdatedAt(null), isNull);
    final when = DateTime(2026, 12, 15, 20);
    await shelf.writeSongs(null, [song],
        isCurrent: () => true,
        publicCandidates: [song],
        updatedAt: when,
        rotation: 2);
    await shelf.writePartialSongs(null, [song], isCurrent: () => true);
    expect(
        cache(owner: database.forProfile(profile)).songsUpdatedAt(null), when);
    expect(shelf.songsUpdatedAt('Artist'), isNull);
    expect(cache(owner: database.forProfile(profile)).songRotation(null), 2);
    expect(cache(country: 'GB').songsUpdatedAt(null), isNull);
    final second = cache(server: source.copyWith(id: 'second'));
    expect(second.readSongs(null), isNotEmpty);
    expect(second.songsUpdatedAt(null), isNull);
    expect(second.songRotation(null), 0);
  });

  List<MusicTrack> grid(int count) => [
        for (var i = 0; i < count; i++)
          MusicTrack(
              videoId: 'cache${i.toString().padLeft(6, '0')}',
              title: 'Song $i',
              isListed: true),
      ];

  test('private song ages follow insertions across queued writes and reopen',
      () async {
    final rows = grid(5);
    final shelf = cache();
    await Future.wait([
      shelf.writeSongs(null, rows.take(2).toList(), isCurrent: () => true),
      shelf.writeSongs(null, [rows[2], rows[1], rows[0], rows[3]],
          publicCandidates: rows, isCurrent: () => true),
      shelf.writeSongs(null, [rows[3], rows[1], rows[4], rows[2]],
          isCurrent: () => true),
    ]);
    final ages = {
      rows[3].videoId: 2,
      rows[1].videoId: 1,
      rows[4].videoId: 3,
      rows[2].videoId: 2,
    };
    await shelf.writePartialSongs(null, rows, isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(profile));
    expect(reopened.songAges(null), ages);
    expect(reopened.songAges('Other artist'), isEmpty);
    expect(cache(country: 'GB').songAges(null), isEmpty);
    final other = cache(server: source.copyWith(id: 'another'));
    expect(other.readSongs(null), isNotEmpty);
    expect(other.songAges(null), isEmpty);
    final shared = database.getSettings(musicPublicDiscoverCacheSettingName)!;
    expect(shared.value, isNot(contains('songAge')));
  });

  test('valid ages survive legacy and malformed generation fields', () async {
    final rows = grid(5);
    final shelf = cache();
    await shelf.writeSongs(null, rows.take(4).toList(), isCurrent: () => true);
    final saved = database.getSettings(musicDiscoverCacheSettingName)!;
    final data = jsonDecode(saved.value) as Map;
    final snapshot = (data['snapshots'] as Map).values.single as List;
    (snapshot[0] as Map).remove('songAge');
    snapshot[1]['songAge'] = -1;
    snapshot[2]['songAge'] = 'invalid';
    snapshot[3]['songAge'] = 7;
    await database.saveSetting(
        SettingsValue(musicDiscoverCacheSettingName, jsonEncode(data)));
    final legacy = {
      rows[0].videoId: 0,
      rows[1].videoId: 0,
      rows[2].videoId: 0,
      rows[3].videoId: 7,
    };
    expect(shelf.songAges(null), legacy);
    await shelf.writeSongs(null, rows, isCurrent: () => true);
    expect(shelf.songAges(null), {...legacy, rows[4].videoId: 8});
  });

  test('age metadata respects the existing per-row storage limit', () async {
    final shelf = cache();
    MusicTrack largeSong(int padding) => MusicTrack(
            videoId: song.videoId,
            title: 'Song ${'a' * padding}',
            isListed: true,
            videoThumbnails: [
              for (var i = 0; i < 4; i++)
                ImageObject(
                    null, 'https://images.example/$i/${'b' * 1500}', 320, 320),
            ]);
    Future<void> save(int padding) =>
        shelf.writeSongs(null, [largeSong(padding)], isCurrent: () => true);
    Map row() {
      final saved = database.getSettings(musicDiscoverCacheSettingName)!;
      final data = jsonDecode(saved.value) as Map;
      return (data['snapshots'] as Map).values.single.single as Map;
    }

    await save(1);
    const limit = 7000;
    final padding = limit - jsonEncode(row()..remove('songAge')).length;
    await save(padding);
    expect(shelf.readOwnSongs(null)!.single.title, 'Song ${'a' * padding}');
    expect(jsonEncode(row()).length, lessThanOrEqualTo(limit));
    final savedAt = DateTime(2025);
    await shelf.writeSongs(null, [largeSong(padding + 100), ...grid(2)],
        updatedAt: savedAt, rotation: 3, nextPage: 6, isCurrent: () => true);
    expect(shelf.readOwnSongs(null), hasLength(2));
    expect(shelf.songsUpdatedAt(null), savedAt);
    expect(shelf.songRotation(null), 3);
    expect(shelf.songsNextPage(null), 6);
  });

  test('interest ties prefer the last successful save, ignoring future dates',
      () async {
    final shelf = cache();
    const terms = ['first', 'second', 'future'];
    final time = DateTime.utc(2025);
    for (final term in terms) {
      await shelf.writeSongs(null, [song],
          interest: term,
          updatedAt: term == 'future'
              ? DateTime.now().add(const Duration(days: 1))
              : time,
          isCurrent: () => true);
    }
    expect(shelf.latestInterest(terms), 'second');
    await shelf.writeSongs(null, [song],
        interest: 'first', updatedAt: time, isCurrent: () => true);
    expect(shelf.latestInterest(terms), 'first');
  });

  test('latest valid active interest restores its own ages and rotation',
      () async {
    final shelf = cache();
    final savedAt = DateTime.utc(2026, 1, 1);
    const interests = ['first term', 'second term'];
    for (final (i, term) in [...interests, 'removed term'].indexed) {
      if (i > 0) {
        await shelf.writeSongs(null, grid(1),
            interest: term, isCurrent: () => true);
      }
      await shelf.writeSongs(null, [song],
          interest: term,
          updatedAt: savedAt.add(Duration(minutes: i)),
          rotation: i + 2,
          isCurrent: () => true);
    }
    final reopened = cache(owner: database.forProfile(profile));
    expect(reopened.latestInterest(interests), interests.last);
    expect(reopened.latestInterest(interests.reversed), interests.last);
    expect(reopened.latestInterest(['unrelated']), isNull);
    expect(reopened.songRotation(null, interest: interests.last), 3);
    expect(
        reopened.songAges(null, interest: interests.last), {song.videoId: 2});
    expect(
        reopened.songAges(null, interest: interests.first), {song.videoId: 1});
    expect(reopened.songRotation(null), 0);
    expect(cache(filters: 'changed').latestInterest(interests), isNull);
    expect(
        cache(server: source.copyWith(id: 'elsewhere'))
            .latestInterest(interests),
        isNull);
    expect(database.getSettings(musicPublicDiscoverCacheSettingName), isNull);
    expect(database.getSettings(musicDiscoverCacheSettingName)!.value,
        isNot(contains('term')));

    await database.setMusicHistoryRecordingPaused(true);
    expect(reopened.latestInterest(interests), isNull);
    expect(reopened.readOwnSongs(null, interest: interests.last), isNull);
    expect(reopened.songsUpdatedAt(null, interest: interests.last), isNull);
    expect(reopened.songAges(null, interest: interests.last), isEmpty);
    expect(reopened.songRotation(null, interest: interests.last), 0);
    await reopened.writeSongs(null, grid(2),
        interest: interests.first, isCurrent: () => true);
    await database.setMusicHistoryRecordingPaused(false);
    expect(reopened.latestInterest(interests), interests.last);
  });

  test('latest interest skips incomplete, damaged and unavailable snapshots',
      () async {
    final shelf = cache();
    final rows = grid(4);
    const interests = ['one', 'two', 'three', 'four'];
    for (final (i, interest) in interests.indexed) {
      await shelf.writeSongs(null, [rows[i]],
          interest: interest,
          updatedAt: DateTime.utc(2026, 1, i + 1),
          isCurrent: () => true);
    }
    final saved = database.getSettings(musicDiscoverCacheSettingName)!;
    final data = jsonDecode(saved.value) as Map;
    final snapshots = data['snapshots'] as Map;
    data['partialSnapshots'] = [snapshots.keys.last];
    snapshots.values.elementAt(2)[0]['song'] = null;
    await database.saveSetting(
        SettingsValue(musicDiscoverCacheSettingName, jsonEncode(data)));
    expect(shelf.latestInterest(interests), 'two');
    shelf.availability.recordFailure(
        rows[1].videoId,
        InvidiousServiceError('missing',
            statusCode: 410, errorCode: 'Video unavailable'),
        check: shelf.availability.beginCheck());
    expect(shelf.latestInterest(interests), 'one');
  });

  test('the private grid retains all 45 in order without expanding previews',
      () async {
    final candidates = grid(45);
    final displayed = candidates.reversed.toList();
    final savedAt = DateTime(2026, 12, 17);
    await cache().writeSongs(null, displayed,
        updatedAt: savedAt,
        nextPage: 7,
        publicCandidates: candidates,
        isCurrent: () => true);
    await cache().writeGenre('Folk', candidates, isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(profile));
    expect(reopened.readOwnSongs(null)!.map((t) => t.videoId),
        displayed.map((t) => t.videoId));
    expect(reopened.readSongs(null), hasLength(45));
    expect(reopened.songsUpdatedAt(null), savedAt);
    expect(reopened.songsNextPage(null), 7);
    expect(reopened.readGenre('Folk'), hasLength(20));
    final other = await database.createProfile('Other listener');
    final destination = cache(
        server: source.copyWith(
            profileId: other.id, url: 'https://destination.example'));
    expect(destination.readOwnSongs(null), isNull);
    expect(destination.readSongs(null)!.map((t) => t.videoId),
        candidates.take(20).map((t) => t.videoId));
    expect(destination.songsUpdatedAt(null), isNull);
    expect(destination.songsNextPage(null), 2);
  });

  test('interests are connection-private and distinct from artist grids',
      () async {
    const query = 'personal discovery query';
    final tracks = grid(45);
    final savedAt = DateTime(2026, 12, 17);
    await cache().writeSongs(query, [song], isCurrent: () => true);
    await cache().writeSongs(null, tracks,
        interest: query,
        updatedAt: savedAt,
        nextPage: 6,
        publicCandidates: tracks,
        isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(profile));
    final rows = reopened.readOwnSongs(null, interest: query)!;
    expect(rows.map((t) => t.videoId), tracks.map((t) => t.videoId));
    expect(rows.every((t) => t.playbackVideo == null), isTrue);
    expect(reopened.songsUpdatedAt(null, interest: query), savedAt);
    expect(reopened.songsNextPage(null, interest: query), 6);
    expect(reopened.readOwnSongs(null, interest: 'other'), isNull);
    expect(reopened.readOwnSongs(query)!.single.videoId, song.videoId);
    expect(reopened.readSongs(null), isNull);
    expect(reopened.songsUpdatedAt(null), isNull);
    expect(reopened.songsNextPage(null), 2);
    final other = await database.createProfile('Other listener');
    for (final destination in [
      cache(server: source.copyWith(profileId: other.id)),
      cache(server: source.copyWith(id: 'other')),
      cache(server: source.copyWith(authToken: 'different')),
      cache(filters: 'changed'),
      cache(proxy: SocksProxyConfig(enabled: true)),
    ]) {
      expect(destination.readOwnSongs(null, interest: query), isNull);
      expect(destination.readSongs(null), isNull);
      expect(destination.songsUpdatedAt(null, interest: query), isNull);
      expect(destination.songsNextPage(null, interest: query), 2);
    }
    final saved = database.getSettings(musicDiscoverCacheSettingName)!.value;
    expect(saved, isNot(contains(query)));
    expect(database.getSettings(musicPublicDiscoverCacheSettingName), isNull);
  });

  test('a truncated Discover cache resumes on the partially saved page',
      () async {
    final tracks = grid(48);
    await cache().writeSongs(null, tracks, nextPage: 4, isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(profile));
    expect(reopened.readOwnSongs(null)!.map((t) => t.videoId),
        tracks.take(45).map((t) => t.videoId));
    expect(reopened.songsNextPage(null), 3);
  });

  test('Discover hides definitive misses only within their route and lifetime',
      () async {
    final shelf = cache();
    await shelf.writeSongs(null, [song],
        isCurrent: () => true, publicCandidates: [song]);
    final scoped = shelf.availability;
    final miss = InvidiousServiceError('missing',
        statusCode: 410, errorCode: 'Video unavailable');
    for (final error in [
      InvidiousServiceError('missing endpoint', statusCode: 404),
      InvidiousServiceError('gateway', statusCode: 403),
      InvidiousServiceError('unavailable', statusCode: 503),
      InvidiousServiceError('limited', statusCode: 429),
      InvidiousServiceError('cooldown',
          statusCode: 404,
          errorCode: 'Video unavailable',
          retryAfter: const Duration(seconds: 30)),
    ]) {
      scoped.recordFailure(song.videoId, error, check: scoped.beginCheck());
      expect(shelf.readSongs(null)?.single.videoId, song.videoId);
    }
    final older = scoped.beginCheck();
    scoped.recordFailure(song.videoId, miss, check: older);
    expect(shelf.readSongs(null), isNull);
    expect(shelf.songAges(null), isEmpty);
    expect(
        cache(server: source.copyWith(id: 'different'))
            .readSongs(null)
            ?.single
            .videoId,
        song.videoId);
    expect(
        MusicAvailabilityHistory.forConnection(
                database, source.copyWith(authToken: 'changed'))
            .recentlyMissing(song.videoId),
        isFalse);
    scoped.recordPlayed(song.videoId);
    scoped.recordFailure(song.videoId, miss, check: older);
    expect(shelf.readSongs(null)?.single.videoId, song.videoId);
    expect(scoped.recentlyPlayed(song.videoId), isTrue);
    var clock = DateTime.utc(2026);
    final timed = MusicAvailabilityHistory.forConnection(database, source,
        now: () => clock);
    timed.recordFailure(song.videoId, miss, check: timed.beginCheck());
    clock = clock.add(MusicAvailabilityHistory.failedLifetime);
    expect(timed.recentlyMissing(song.videoId), isFalse);
    for (var index = 0;
        index <= MusicAvailabilityHistory.maximumEntries;
        index++) {
      timed.recordPlayed(index.toString().padLeft(11, '0'));
    }
    expect(timed.recentlyPlayed('00000000000'), isFalse);
    expect(timed.recentlyPlayed('00000000001'), isTrue);
    final privacy = MusicListeningHistory.forProfile(database, profile);
    final pending = timed.beginCheck();
    await privacy.setRecordingPaused(true);
    timed.recordPlayed(song.videoId);
    expect(timed.recentlyPlayed('00000000001'), isFalse);
    await privacy.setRecordingPaused(false);
    timed.recordFailure(song.videoId, miss, check: pending);
    expect(timed.recentlyMissing(song.videoId), isFalse);
    expect(timed.recentlyPlayed('00000000001'), isFalse);
    expect(timed.recentlyPlayed(song.videoId), isFalse);
  });

  test('chart cache retains rank gaps without playlist entry identifiers',
      () async {
    final tracks = [
      for (final index in [0, 2, 4])
        MusicTrack(
            videoId: 'discover00$index',
            title: 'Ranked song $index',
            playlistIndex: index,
            playlistIndexId: 'private-slot-$index',
            isListed: true),
      song,
    ];
    await cache().writeChart('chart', tracks, isCurrent: () => true);
    for (final key in [
      musicDiscoverCacheSettingName,
      musicPublicDiscoverCacheSettingName
    ]) {
      expect(database.getSettings(key)!.value, isNot(contains('private-slot')));
    }
    for (final reader in [
      cache(owner: database.forProfile(profile)),
      cache(server: source.copyWith(id: 'other')),
    ]) {
      final restored = reader.readChart('chart')!;
      expect(restored.map((track) => track.videoId),
          tracks.map((track) => track.videoId));
      expect(restored.map((track) => track.playlistIndex), [0, 2, 4, null]);
      expect(
          restored.map((track) => track.playlistIndexId), everyElement(isNull));
    }
    await cache().writeSongs(null, tracks, isCurrent: () => true);
    expect(cache().readSongs(null)!.map((track) => track.playlistIndex),
        everyElement(isNull));
  });

  test('chart cache preserves only current bound entries with unknown listing',
      () async {
    final account = WatchVideoAccount.fromServer(source);
    final otherAccount = source.copyWith(id: 'other');
    final foreign = WatchVideoAccount.fromServer(otherAccount);
    final provisional = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: 'discover006'), source);
    final foreignMember = WatchVideoSelection.bindProvisionalPlaylistMember(
        const Video(videoId: 'discover007'), otherAccount);
    final rows = [
      song,
      MusicTrack(
        videoId: 'discover002',
        title: 'Account-bound chart recording',
        watchSource: account,
      ),
      MusicTrack(
        videoId: 'discover003',
        title: 'Foreign chart recording',
        watchSource: foreign,
      ),
      MusicTrack(
        videoId: 'discover004',
        title: 'Unlisted chart recording',
        isListed: false,
        watchSource: account,
      ),
      MusicTrack(
        videoId: provisional.videoId,
        title: 'Unverified chart member',
        watchSource: provisional.watchSource,
      ),
      MusicTrack(
        videoId: foreignMember.videoId,
        title: 'Foreign unverified chart member',
        watchSource: foreignMember.watchSource,
      ),
      const MusicTrack(
        videoId: 'discover005',
        title: 'Immediate playback only',
        isListed: true,
        playbackVideo: Video(videoId: 'discover005'),
      ),
    ];
    await cache().writeChart('chart', rows, isCurrent: () => true);
    await cache().writeGenre('Rock', rows, isCurrent: () => true);

    final restored = cache().readChart('chart')!;
    expect(restored.map((track) => track.videoId),
        ['discover001', 'discover002', 'discover006']);
    expect(restored[1].watchSource, account);
    expect(restored[1].isListed, isNull);
    expect(restored.last.watchSource, provisional.watchSource);
    expect(restored.last.isListed, isNull);
    expect(cache().readGenre('Rock')!.map((track) => track.videoId),
        ['discover001']);

    final other = await database.createProfile('Other listener');
    final destination = cache(
        server: source.copyWith(
            profileId: other.id, url: 'https://destination.example'));
    expect(destination.readChart('chart'), isNull);
    expect(destination.readGenre('Rock')!.map((track) => track.videoId),
        [song.videoId]);
  });

  test('For You shares verified candidates without another profile’s ranking',
      () async {
    final other = await database.createProfile('Other listener');
    final target = source.copyWith(
        profileId: other.id, id: 'other', url: 'https://destination.example');
    final origin = cache();
    final portable = MusicTrack(
      videoId: 'discover006',
      title: 'Verified candidate',
      isListed: true,
      thumbnails: [
        ImageObject(
            null, 'https://catalog.example/foreign-art?key=fixture', 320, 320),
      ],
      videoThumbnails: [
        ImageObject(null,
            'https://catalog.example/vi/discover006/hqdefault.jpg', 320, 180),
      ],
    );
    final candidates = [
      portable,
      MusicTrack(
        videoId: 'discover007',
        title: 'Account-bound candidate',
        watchSource: WatchVideoAccount.fromServer(source),
      ),
      const MusicTrack(
        videoId: 'discover008',
        title: 'Private candidate',
        isListed: false,
      ),
      const MusicTrack(
        videoId: 'discover009',
        title: 'Immediate playback candidate',
        isListed: true,
        playbackVideo: Video(videoId: 'discover009'),
      ),
    ];
    await origin.writeSongs(null, [song],
        publicCandidates: candidates, isCurrent: () => true);
    await origin.writeSongs(null, [song], nextPage: 4, isCurrent: () => true);
    expect(cache(owner: database.forProfile(profile)).songsNextPage(null), 4);
    await origin.writeSongs('Saved artist', [song],
        publicCandidates: candidates, isCurrent: () => true);

    final destination =
        cache(owner: database.forProfile(other.id), server: target);
    final restored = destination.readSongs(null)!.single;
    expect(destination.songsNextPage(null), 2);
    expect(origin.readSongs(null)!.single.videoId, song.videoId);
    expect(restored.videoId, portable.videoId);
    expect(restored.watchSource, isNull);
    expect(restored.playbackVideo, isNull);
    expect(restored.thumbnails, isEmpty);
    expect(restored.videoThumbnails.map((image) => image.url),
        ['/vi/discover006/hqdefault.jpg']);
    expect(destination.readSongs('Saved artist'), isNull);
    expect(cache(server: target, country: 'GB').readSongs(null), isNull);

    await destination.writeSongs(null, [song], isCurrent: () => true);
    expect(destination.readSongs(null)!.single.videoId, song.videoId);

    final targetDb = database.forProfile(other.id);
    await targetDb
        .saveFilter(VideoFilter(value: 'different')..hideFromFeed = true);
    final targetWithFilter = cache(
        server: target,
        filters: MusicDiscoverCache.filterFingerprint(targetDb));
    expect(targetWithFilter.readSongs(null), isNull);

    await database
        .saveFilter(VideoFilter(value: 'different')..hideFromFeed = true);
    await cache(filters: MusicDiscoverCache.filterFingerprint(database))
        .writeSongs(null, [song],
            publicCandidates: [portable], isCurrent: () => true);
    expect(targetWithFilter.readSongs(null)!.single.videoId, portable.videoId);
  });

  test(
      'a private chart stays hidden after cache eviction and another instance republishes',
      () async {
    final other = await database.createProfile('Other listener');
    final target = source.copyWith(
        profileId: other.id, id: 'other', url: 'https://destination.example');
    final origin = cache();
    final destination = cache(server: target);
    const fresh = MusicTrack(
      videoId: 'discover006',
      title: 'New chart recording',
      isListed: true,
    );

    await origin.writeChart('chart', [song], isCurrent: () => true);
    expect(destination.readChart('chart')!.single.videoId, song.videoId);
    await destination.invalidateChart('chart', isCurrent: () => true);
    expect(destination.readChart('chart'), isNull);
    expect(origin.readChart('chart')!.single.videoId, song.videoId);
    for (var index = 0; index < 34; index++) {
      await destination.writeSongs('Artist $index', [song],
          isCurrent: () => true);
    }
    await origin.writeChart('chart', [fresh], isCurrent: () => true);

    final reopened =
        cache(owner: database.forProfile(other.id), server: target);
    expect(reopened.readChart('chart'), isNull);
    await reopened.writeChart('chart', [fresh], isCurrent: () => true);
    expect(reopened.readChart('chart')!.single.videoId, fresh.videoId);
  });

  test('chart access denial applies across the account’s filters and regions',
      () async {
    final target = source.copyWith(id: 'other', url: 'https://other.example');
    final unfiltered = cache(server: target);
    final otherRegion = cache(server: target, country: 'GB');
    for (final connection in [unfiltered, otherRegion]) {
      await connection.writeChart('chart', [song], isCurrent: () => true);
      expect(connection.readChart('chart')!.single.videoId, song.videoId);
    }

    await database
        .saveFilter(VideoFilter(value: 'Example')..hideFromFeed = true);
    final filtered = cache(
        server: target,
        filters: MusicDiscoverCache.filterFingerprint(database));
    await filtered.invalidateChart('chart', isCurrent: () => true);
    expect(unfiltered.readChart('chart'), isNull);
    expect(otherRegion.readChart('chart'), isNull);
  });

  test('a failed chart denial write still hides the previous snapshot',
      () async {
    final owner = _CacheWriteFailure(database);
    final discover = cache(owner: owner);
    final other = await database.createProfile('Other listener');
    final otherServer = source.copyWith(
        profileId: other.id, id: 'other', url: 'https://other.example');
    final destination = cache(owner: owner, server: otherServer);
    await discover.writeChart('chart', [song], isCurrent: () => true);
    expect(discover.readChart('chart')!.single.videoId, song.videoId);
    expect(destination.readChart('chart')!.single.videoId, song.videoId);

    owner.failWrites = true;
    await discover.invalidateChart('chart', isCurrent: () => true);
    expect(cache(owner: owner).readChart('chart'), isNull);
    expect(destination.readChart('chart'), isNull);

    owner.failWrites = false;
    await destination.writeGenre('Pop', [song], isCurrent: () => true);
    final reopened =
        cache(owner: _CacheWriteFailure(database), server: otherServer);
    expect(reopened.readChart('chart'), isNull);
    expect(reopened.readGenre('Pop')!.single.videoId, song.videoId);

    const fresh = MusicTrack(
      videoId: 'discover006',
      title: 'New chart recording',
      isListed: true,
    );
    await discover.writeChart('chart', [fresh], isCurrent: () => true);
    expect(
        cache(owner: owner).readChart('chart')!.single.videoId, fresh.videoId);
    expect(destination.readChart('chart')!.single.videoId, fresh.videoId);
  });

  test('a failed release reset persists the destination’s empty result',
      () async {
    final owner = _CacheWriteFailure(database);
    final discover = cache(owner: owner);
    final target = source.copyWith(id: 'other', url: 'https://other.example');
    final destination = cache(owner: owner, server: target);
    const artist = 'UC1234567890123456789012';
    const release = MusicCollection(
        id: 'OLAK5uy_catalog', title: 'Public release', isListed: true);
    await discover.writeReleases(artist, [release], isCurrent: () => true);
    expect(destination.readReleases(artist)!.single.id, release.id);

    owner.failWrites = true;
    await destination.clearReleases(artist, isCurrent: () => true);
    owner.failWrites = false;
    await destination.writeGenre('Jazz', [song], isCurrent: () => true);
    await discover.writeReleases(artist, [release], isCurrent: () => true);

    final reopened = cache(owner: _CacheWriteFailure(database), server: target);
    expect(reopened.readReleases(artist), isEmpty);
  });

  test('failed settings reads leave existing cache rows on disk', () async {
    final owner = _CacheWriteFailure(database);
    final discover = cache(owner: owner);
    await discover.writeGenre('Jazz', [song], isCurrent: () => true);

    owner.failReads = true;
    await discover.writeGenre('Pop', [song], isCurrent: () => true);
    owner.failReads = false;

    final reopened = cache(owner: _CacheWriteFailure(database));
    expect(reopened.readGenre('Jazz')!.single.videoId, song.videoId);
    expect(reopened.readGenre('Pop'), isNull);
  });

  test('unavailable privacy settings disable interest reads and writes',
      () async {
    final owner = _CacheWriteFailure(database);
    final shelf = cache(owner: owner);
    await shelf.writeSongs(null, [song],
        interest: 'saved', isCurrent: () => true);
    owner.failPrivacy = true;
    expect(shelf.latestInterest(['saved']), isNull);
    expect(shelf.readOwnSongs(null, interest: 'saved'), isNull);
    await shelf.writeSongs(null, grid(2),
        interest: 'saved', isCurrent: () => true);
    owner.failPrivacy = false;
    expect(shelf.readOwnSongs(null, interest: 'saved')!.single.videoId,
        song.videoId);
  });

  test('a private chart hides only its bound tracks in the For You cache',
      () async {
    final discover = cache();
    final bound = MusicTrack(
      videoId: 'discover006',
      title: 'Recording from the chart fallback',
      watchSource: WatchVideoAccount.fromServer(source),
    );
    await discover.writeSongs(null, [song, bound], isCurrent: () => true);

    await discover.invalidateChart(musicCharts.last.playlistId,
        isCurrent: () => true);
    expect(discover.readSongs(null)!.map((track) => track.videoId),
        [song.videoId, bound.videoId]);

    await discover.invalidateChart(musicCharts.first.playlistId,
        isCurrent: () => true);
    expect(discover.readSongs(null)!.single.videoId, song.videoId);
    expect(discover.songAges(null), {song.videoId: 1});
  });

  test('partial grids keep the displayed order private to their profile',
      () async {
    final other = await database.createProfile('Other listener');
    final destination = cache(
        server: source.copyWith(
            profileId: other.id, url: 'https://destination.example'));
    const second = MusicTrack(
        videoId: 'discover007', title: 'Another song', isListed: true);
    final origin = cache();
    await origin.writePartialSongs(null, [second, song],
        publicCandidates: [song, second], isCurrent: () => true);
    expect(origin.readSongs(null)!.map((row) => row.videoId),
        [second.videoId, song.videoId]);
    expect(destination.readSongs(null)!.map((row) => row.videoId),
        [song.videoId, second.videoId]);
  });

  test('partial For You snapshots survive a switch and keep a complete batch',
      () async {
    final other = await database.createProfile('Other listener');
    final otherSource = source.copyWith(
        profileId: other.id, url: 'https://destination.example');
    final destination = cache(server: otherSource);
    final origin = cache();
    final bound = MusicTrack(
      videoId: 'discover006',
      title: 'Known chart recording with a bound source',
      watchSource: WatchVideoAccount.fromServer(source),
    );
    const nextSong = MusicTrack(
        videoId: 'discover007',
        title: 'Verified in the next batch',
        isListed: true);

    await origin.writePartialSongs(null, [song, bound], isCurrent: () => false);
    expect(origin.readSongs(null), isNull);
    await origin.writePartialSongs(null, [song, bound], isCurrent: () => true);
    expect(origin.readSongs(null)!.map((track) => track.videoId),
        [song.videoId, bound.videoId]);
    expect(destination.readSongs(null)!.single.videoId, song.videoId);
    await origin.writePartialSongs(null, [song, bound, nextSong],
        isCurrent: () => true);
    await origin.writePartialSongs(null, [song], isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(source.profileId));
    final reopenedDestination =
        cache(owner: database.forProfile(other.id), server: otherSource);
    expect(reopened.readSongs(null)!.map((track) => track.videoId),
        [song.videoId, bound.videoId, nextSong.videoId]);
    expect(reopenedDestination.readSongs(null)!.map((track) => track.videoId),
        [song.videoId, nextSong.videoId]);

    await origin.writeSongs(null, [song],
        publicCandidates: [song], isCurrent: () => true);
    await origin.writePartialSongs(null, [song, bound, nextSong],
        isCurrent: () => true);
    expect(origin.readSongs(null)!.single.videoId, song.videoId);
    expect(destination.readSongs(null)!.single.videoId, song.videoId);
  });

  test('one profile retains warmed Discover shelves for two instances',
      () async {
    final secondSource =
        source.copyWith(id: 'other', url: 'https://other.example');
    const secondSong = MusicTrack(
      videoId: 'discover006',
      title: 'Second instance recording',
      isListed: true,
    );
    for (final (server, track) in [
      (source, song),
      (secondSource, secondSong)
    ]) {
      final connection = cache(server: server);
      await connection.writeSongs(null, [track], isCurrent: () => true);
      for (var index = 0; index < 12; index++) {
        await connection.writeSongs('Artist $index', [track],
            isCurrent: () => true);
      }
    }

    final reopened = database.forProfile(profile);
    for (final (server, track) in [
      (source, song),
      (secondSource, secondSong)
    ]) {
      final connection = cache(owner: reopened, server: server);
      expect(connection.readSongs(null)!.single.videoId, track.videoId);
      expect(connection.readSongs('Artist 0')!.single.videoId, track.videoId);
      expect(connection.readSongs('Artist 11')!.single.videoId, track.videoId);
    }
  });

  test('only the latest complete main grid survives snapshot pressure',
      () async {
    final original = cache();
    await original.writeSongs(null, [song],
        updatedAt: DateTime.utc(2024), isCurrent: () => true);
    final selected = grid(3);
    await original.writeSongs(null, selected,
        updatedAt: DateTime.utc(2025),
        interest: 'active term',
        isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(profile));
    await reopened.writeSongs('Saved artist', [song], isCurrent: () => true);
    await reopened.writePartialSongs(null, grid(4), isCurrent: () => true);
    await reopened.writePartialSongs('Another artist', [song],
        isCurrent: () => true);
    for (var i = 0; i < 32; i++) {
      await reopened.writeGenre('genre $i', [song], isCurrent: () => true);
    }
    expect(
        reopened
            .readOwnSongs(null, interest: 'active term')!
            .map((t) => t.videoId),
        selected.map((t) => t.videoId));
    expect(reopened.readOwnSongs(null), isNull);
    expect(reopened.readOwnSongs('Saved artist'), isNull);
    expect(reopened.readOwnSongs('Another artist'), isNull);
    expect(reopened.readOwnGenre('genre 0'), isNull);
    expect(reopened.readOwnGenre('genre 1'), isNotEmpty);
    expect(reopened.readOwnGenre('genre 31'), isNotEmpty);
    final saved = database.getSettings(musicDiscoverCacheSettingName)!;
    expect((jsonDecode(saved.value) as Map)['snapshots'], hasLength(32));
    expect(saved.value, isNot(contains('active term')));

    await database.setMusicHistoryRecordingPaused(true);
    await reopened.writeGenre('extra genre', [song], isCurrent: () => true);
    await database.setMusicHistoryRecordingPaused(false);
    expect(reopened.readOwnSongs(null, interest: 'active term'), isNull);
    expect(reopened.readOwnGenre('extra genre'), isNotEmpty);
  });

  test('a large chart cannot displace the grid or exceed the cache limit',
      () async {
    final large = [
      for (final row in grid(100))
        MusicTrack(
          videoId: row.videoId,
          title: row.title,
          isListed: true,
          videoThumbnails: [
            for (var i = 0; i < 4; i++)
              ImageObject(
                  null, 'https://images.example/$i/${'b' * 1500}', 320, 320),
          ],
        ),
    ];
    final selected = large.take(45).toList();
    await cache().writeSongs(null, selected, isCurrent: () => true);
    final reopened = cache(owner: database.forProfile(profile));
    await reopened.writeChart('large', large, isCurrent: () => true);
    expect(reopened.readOwnSongs(null)!.map((t) => t.videoId),
        selected.map((t) => t.videoId));
    expect(reopened.readChart('large'), isNull);
    await reopened.writeChart('smaller', large.take(20).toList(),
        isCurrent: () => true);
    expect(reopened.readChart('smaller'), hasLength(20));
    expect(reopened.readOwnSongs(null), hasLength(45));
    expect(database.getSettings(musicDiscoverCacheSettingName)!.value.length,
        lessThanOrEqualTo(768 * 1024));

    await database
        .saveSetting(SettingsValue(musicDiscoverCacheSettingName, '{}'));
    await reopened.writeGenre('replacement', [song], isCurrent: () => true);
    expect(reopened.readOwnSongs(null), isNull);
    expect(reopened.readOwnGenre('replacement'), isNotEmpty);
  });

  test('release artwork is sanitized and latest successful snapshots survive',
      () async {
    final discover = cache();
    const artist = 'UC1234567890123456789012';
    final releases = [
      MusicCollection(
        id: 'OLAK5uy_catalog',
        title: 'Public release',
        artists: const ['Catalog Artist'],
        isListed: true,
        thumbnails: [
          ImageObject(
              null,
              'https://images.example/cover.png?signed=fixture-marker',
              320,
              320),
        ],
      ),
      MusicCollection(
        id: 'PL_Private',
        title: 'Restricted release',
        catalogAccount: WatchVideoAccount.fromServer(source),
      ),
    ];

    await Future.wait([
      discover.writeSongs(null, [song], isCurrent: () => true),
      discover.writeReleases(artist, releases, isCurrent: () => true),
    ]);
    await discover.writeSongs(null, const [], isCurrent: () => true);
    await discover.writeReleases(artist, const [], isCurrent: () => false);

    final restored = discover.readReleases(artist)!.single;
    expect(restored.title, 'Public release');
    expect(restored.thumbnails.single.url, 'https://images.example/cover.png');
    expect(discover.readSongs(null)!.single.title, song.title);
    final other = await database.createProfile('Other listener');
    final otherCache = cache(
        server: source.copyWith(
            profileId: other.id, url: 'https://second.example'));
    final shared = otherCache.readReleases(artist)!.single;
    expect(shared.title, restored.title);
    expect(shared.thumbnails, isEmpty);
    final saved = database.getSettings(musicDiscoverCacheSettingName)!.value;
    expect(saved, isNot(contains('fixture-marker')));
    expect(saved, isNot(contains('Restricted release')));
    expect(saved, isNot(contains('catalog.example')));

    await discover.clearReleases(artist, isCurrent: () => true);
    expect(otherCache.readReleases(artist), isNull);
    await otherCache.writeReleases(artist, releases, isCurrent: () => true);
    expect(discover.readReleases(artist), isEmpty);
  });

  test('credential changes revoke cached catalog connections', () async {
    final authenticated = source.copyWith(
      authToken: 'fictional-token',
      sidCookie: 'fictional-cookie',
      customHeaders: {
        'Z-Access': 'fictional-access',
        'A-Route': 'fictional-route'
      },
    );
    await cache(server: authenticated)
        .writeChart('chart', [song], isCurrent: () => true);
    expect(
        cache(
            server: authenticated.copyWith(
          customHeaders: {
            'A-Route': 'fictional-route',
            'Z-Access': 'fictional-access'
          },
        )).readChart('chart')!.single.videoId,
        song.videoId);
    expect(
        cache(server: authenticated.copyWith(sidCookie: null))
            .readChart('chart'),
        isNull);
    expect(
        cache(server: authenticated.copyWith(gatewayEnabled: true))
            .readChart('chart'),
        isNull);
    final saved = database.getSettings(musicDiscoverCacheSettingName)!.value;
    expect(saved, isNot(contains('fictional-')));
  });

  test('malformed snapshots are discarded and recovered by the next write',
      () async {
    final discover = cache();
    await database.saveSetting(
        SettingsValue(musicDiscoverCacheSettingName, '{"not valid'));
    expect(discover.readSongs(null), isNull);
    await discover.writeSongs(null, [song], isCurrent: () => true);
    expect(discover.readSongs(null)!.single.videoId, song.videoId);
  });
}

class _CacheWriteFailure extends IDbClient {
  _CacheWriteFailure(this.owner);

  final IDbClient owner;
  bool failWrites = false;
  bool failReads = false;
  bool failPrivacy = false;

  @override
  bool get musicHistoryRecordingPaused {
    if (failPrivacy) throw StateError('Profile unavailable');
    return owner.musicHistoryRecordingPaused;
  }

  @override
  IDbClient forProfile(String id) =>
      id == profileId ? this : owner.forProfile(id);

  @override
  SettingsValue? getSettings(String name) {
    if (failReads) throw StateError('Storage is unavailable');
    return owner.getSettings(name);
  }

  @override
  Future<void> saveSetting(SettingsValue setting) async {
    if (failWrites) throw StateError('Storage is read-only');
    await owner.saveSetting(setting);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
