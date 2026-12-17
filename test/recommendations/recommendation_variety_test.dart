import 'dart:convert';

import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const music = RecommendationDomain.music;
  const video = RecommendationDomain.video;
  const songs = [
    MusicTrack(videoId: 'aaaaaaaaaaa', title: 'Song A', artists: ['One']),
    MusicTrack(videoId: 'bbbbbbbbbbb', title: 'Song B', artists: ['Two']),
    MusicTrack(videoId: 'ccccccccccc', title: 'Song C', artists: ['Three']),
    MusicTrack(videoId: 'ddddddddddd', title: 'Song D', artists: ['Four']),
    MusicTrack(videoId: 'eeeeeeeeeee', title: 'Song E', artists: ['Five']),
    MusicTrack(videoId: 'fffffffffff', title: 'Song F', artists: ['Six']),
  ];
  late SembastSqfDb db;
  late RecommendationService service;
  late DateTime now;
  late bool current;
  late List<String> hiddenArtists;

  RecommendationService open() => RecommendationService.forTesting(db,
      clock: () => now,
      isCurrent: () => current,
      bridge: (request) async => {
            'summary': {'hiddenArtists': hiddenArtists},
            'ranked': [
              for (final row in request['candidates']! as List)
                {'id': row['id'], 'score': 1, 'reason': 'Native ranking'},
            ],
          });

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    now = DateTime.utc(2026, 1, 1);
    current = true;
    hiddenArtists = [];
    service = open();
  });

  tearDown(() async {
    await RecommendationService.flushPending();
    service.dispose();
    await db.close();
  });

  Future<void> save(
          RecommendationDomain domain, RecommendationSnapshot value) =>
      db.saveSetting(
          SettingsValue(recommendationSettingName(domain), value.encode()));

  RecommendationSnapshot readMusic() => RecommendationSnapshot.tryParse(
      db.getSettings(recommendationSettingName(music))?.value,
      domain: music)!;

  Future<Iterable<MusicTrack>> rank(
      {Set<String> recentIds = const {}, String surface = 'discover'}) async {
    final result =
        await service.rankMusic(songs, surface: surface, recentIds: recentIds);
    expect(result.available, isTrue);
    expect(result.items.map((item) => item.reason),
        everyElement('Native ranking'));
    return result.items.map((item) => item.item);
  }

  test('Music artist choices persist and only influence discovery surfaces',
      () async {
    await save(
        music,
        const RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': 'music',
          'seenArtists': ['name:two', 'name:four', 'name:six'],
        }));
    expect(service.musicDiscoveryVariety, MusicDiscoveryVariety.balanced);
    expect(await rank(), songs);
    await service.setMusicDiscoveryVariety(MusicDiscoveryVariety.familiar);
    expect(service.interestsRevision(music), 1);
    expect(service.interestsRevision(video), 0);
    service.dispose();
    service = open();
    expect(service.musicDiscoveryVariety, MusicDiscoveryVariety.familiar);
    expect(await rank(),
        [songs[1], songs[3], songs[0], songs[5], songs[2], songs[4]]);
    expect(await rank(surface: 'other'), songs);
    await service.setMusicDiscoveryVariety(MusicDiscoveryVariety.newArtists);
    expect(await rank(surface: 'quick_picks'),
        [songs[0], songs[2], songs[1], songs[4], songs[3], songs[5]]);
    await service.recordMusicImpressions([songs.first]);
    expect((await rank()).last, songs.first);
    await service.reset(music);
    expect(service.musicDiscoveryVariety, MusicDiscoveryVariety.balanced);
    expect(readMusic().musicImpressions, isEmpty);
    expect(await rank(), songs);
  });

  test('artist variety and freshness respect feedback cooldowns', () async {
    hiddenArtists = ['name:six'];
    await save(
        music,
        const RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': 'music',
          'seenArtists': ['name:six'],
        }));
    await service.setMusicDiscoveryVariety(MusicDiscoveryVariety.familiar);
    expect(await rank(), songs);
    await service.recordMusicImpressions(songs.take(5));
    expect(await rank(), songs);
  });

  test('only actual views persist, without a shelf revision or rank-time write',
      () async {
    expect(await rank(), songs);
    expect(db.getSettings(recommendationSettingName(music)), isNull);
    var notifications = 0;
    service.addListener(() => notifications++);
    await service.recordMusicImpressions([songs.first, songs.first]);
    final snapshot = readMusic();
    expect(snapshot.musicImpressions,
        {songs.first.videoId: now.millisecondsSinceEpoch});
    expect(snapshot.encode(), isNot(contains('Song A')));
    expect(notifications, 0);
    expect(service.interestsRevision(music), 0);
    now = now.add(const Duration(minutes: 29));
    await service.recordMusicImpressions([songs.first]);
    expect(readMusic().revision, snapshot.revision);
    service.dispose();
    service = open();
    expect(await rank(), [...songs.skip(1), songs.first]);
    await db.setMusicHistoryRecordingPaused(true);
    expect(await rank(), songs);
    await db.setMusicHistoryRecordingPaused(false);
    expect(await rank(recentIds: {songs[1].videoId}),
        [...songs.skip(2), songs.first, songs[1]]);
    expect(readMusic().revision, snapshot.revision);
    now = now.add(const Duration(minutes: 1));
    await service.recordMusicImpressions([songs.first]);
    expect(readMusic().revision, snapshot.revision + 1);
    now = now.add(const Duration(hours: 48));
    expect(await rank(), songs);
    await service.recordMusicImpressions([songs.last]);
    expect(readMusic().musicImpressions.keys, [songs.last.videoId]);
  });

  test('ignoring a recording drops and suppresses its impression', () async {
    await service.recordMusicImpressions([songs.first, songs.last]);
    final undo = await service.ignoreMusicSong(songs.first.toVideo());
    expect(readMusic().musicImpressions.keys, [songs.last.videoId]);
    await service.recordMusicImpressions([songs.first]);
    expect(readMusic().musicImpressions.keys, [songs.last.videoId]);
    expect(await undo!(), isTrue);
    await service.recordMusicImpressions([songs.first]);
    expect(readMusic().musicImpressions.keys,
        [songs.last.videoId, songs.first.videoId]);
  });

  test('profile, viewport and privacy changes invalidate pending views',
      () async {
    await service.recordMusicImpressions(songs, isCurrent: () => false);
    current = false;
    await service.recordMusicImpressions(songs);
    current = true;
    await db.setMusicHistoryRecordingPaused(true);
    await service.recordMusicImpressions(songs);
    await db.setMusicHistoryRecordingPaused(false);
    expect(db.getSettings(recommendationSettingName(music)), isNull);
    final token = service.generation(music);
    await service.setLearningEnabled(music, false);
    await service.recordMusicImpressions(songs);
    await service.setLearningEnabled(music, true);
    await service.recordMusicImpressions(songs, expectedGeneration: token);
    expect(readMusic().musicImpressions, isEmpty);
    await service.recordMusicImpressions(songs);
    expect(readMusic().musicImpressions.length, songs.length);
  });

  test('Music display history is bounded and validated in its profile envelope',
      () async {
    final old = {
      for (var i = 0; i < recommendationMaximumMusicImpressions; i++)
        i.toString().padLeft(11, '0'): now.millisecondsSinceEpoch - 1000 + i,
    };
    await save(music, RecommendationSnapshot(musicImpressions: old));
    await service.recordMusicImpressions([songs.first]);
    final stored = readMusic();
    expect(stored.musicImpressions,
        hasLength(recommendationMaximumMusicImpressions));
    expect(stored.musicImpressions, isNot(contains(old.keys.first)));
    expect(stored.musicImpressions, contains(songs.first.videoId));
    expect(RecommendationSnapshot.tryParse(stored.encode(), domain: video),
        isNull);
    for (final bad in [
      {'musicDiscoveryVariety': 'unknown'},
      {
        'musicImpressions': {'invalid identifier': 1}
      },
      {
        'musicImpressions': {songs.first.videoId: -1}
      },
      {
        'musicImpressions': {...old, songs.first.videoId: 1}
      },
    ]) {
      expect(
          RecommendationSnapshot.tryParse(
              jsonEncode({...stored.toJson(), ...bad}),
              domain: music),
          isNull);
    }
  });

  test('Video reuses native impression history only for fresh home rankings',
      () async {
    final videos =
        songs.map((s) => Video(videoId: s.videoId, title: s.title)).toList();
    await save(
        video,
        RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': 'video',
          'feedHistory': {
            videos.first.videoId: {
              'lastShown': now.millisecondsSinceEpoch,
              'showCount': 1
            }
          }
        }));
    await db.saveSetting(SettingsValue(videoForYouCacheSettingName, 'cached'));
    Future<Iterable<Video>> home(
            {String surface = 'home',
            List<Video> prefix = const [],
            Set<String> recentIds = const {}}) async =>
        (await service.rankVideos(videos,
                surface: surface,
                subscriptionChannels: const {},
                homePrefix: prefix,
                recentIds: recentIds))
            .items
            .map((row) => row.item);
    expect(await home(), [...videos.skip(1), videos.first]);
    expect(await home(surface: 'home_topic', recentIds: {videos[1].videoId}),
        [...videos.skip(2), videos.first, videos[1]]);
    expect(await home(surface: 'related'), videos);
    expect(await home(prefix: [videos.first]), videos);
    await service.reset(music);
    expect(db.getSettings(videoForYouCacheSettingName), isNotNull);
    await service.reset(video);
    expect(db.getSettings(videoForYouCacheSettingName), isNull);
    expect(await home(), videos);
  });
}
