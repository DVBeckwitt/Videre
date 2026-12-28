import 'dart:async';
import 'dart:convert';

import 'package:clipious/music/models/music_artist.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/offline_subscriptions/models/offline_subscription.dart';
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/settings/models/db/app_logs.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/settings/models/db/video_filter.dart';
import 'package:clipious/utils/interfaces/db.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const sample = Video(
    videoId: 'abcdefghijk',
    title: 'A recording',
    author: 'Creator',
    authorId: 'UCabcdefghijklmnopqrstuv',
    lengthSeconds: 200);

class _CountedTrack extends MusicTrack {
  _CountedTrack()
      : super(videoId: 'abcdefghijk', title: 'Song', artists: ['Artist']);

  int conversions = 0;

  @override
  Video toVideo() {
    conversions++;
    return super.toVideo();
  }
}

class _RecommendationDatabase extends Fake implements IDbClient {
  _RecommendationDatabase(this.database, {this.failFirstWrite = false});

  final IDbClient database;
  final bool failFirstWrite;
  Future<void> Function()? beforeSave;
  var filterReads = 0;
  var attempts = 0;

  @override
  String get profileId => database.profileId;

  @override
  IDbClient forProfile(String id) => this;

  @override
  SettingsValue? getSettings(String name) => database.getSettings(name);

  @override
  List<VideoFilter> getAllFilters() {
    filterReads++;
    return database.getAllFilters();
  }

  @override
  Future<void> upsertServer(Server server) async =>
      await database.upsertServer(server);

  @override
  Future<void> insertLogs(AppLog log) async => await database.insertLogs(log);

  @override
  Future<void> saveSetting(SettingsValue setting) async {
    if (++attempts == 1 && failFirstWrite) {
      throw StateError('Temporary disk failure');
    }
    if (beforeSave case final wait?) await wait();
    await database.saveSetting(setting);
  }
}

Map<String, dynamic> evaluate(Map<String, Object?> request) {
  final state = Map<String, dynamic>.from(request['state']! as Map);
  final events = request['events']! as List;
  final countKey =
      request['domain'] == 'music' ? 'totalPlays' : 'totalInteractions';
  return {
    'state': {
      ...state,
      'schemaVersion': 1,
      'domain': request['domain'],
      countKey: ((state[countKey] as num?) ?? 0) + events.length,
    },
    'ranked': [
      for (final candidate in request['candidates']! as List)
        {'id': (candidate as Map)['id'], 'score': 1.0, 'reason': 'Local taste'},
    ],
    'summary': <String, dynamic>{},
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SembastSqfDb database;
  late RecommendationService service;
  late List<Map<String, Object?>> calls;

  RecommendationSnapshot snapshot(RecommendationDomain domain) =>
      RecommendationSnapshot.tryParse(
          database.getSettings(recommendationSettingName(domain))?.value)!;

  Future<void> play(String id,
          {RecommendationDomain domain = RecommendationDomain.video,
          int? token}) =>
      service.recordPlayback(sample,
          domain: domain,
          played: const Duration(seconds: 80),
          duration: const Duration(seconds: 200),
          sessionId: id,
          expectedGeneration: token);

  setUp(() async {
    database = await SembastSqfDb.createInMemory();
    calls = [];
    service =
        RecommendationService.forTesting(database, bridge: (request) async {
      calls.add(request);
      return evaluate(request);
    });
  });

  tearDown(() async {
    await RecommendationService.flushPending();
    service.dispose();
    await database.close();
  });

  test(
      'reuses validated interests only for the same stored snapshot and session',
      () async {
    const video = RecommendationDomain.video;
    const music = RecommendationDomain.music;
    final name = recommendationSettingName(video);
    final original = const RecommendationSnapshot(
        explicitInterests: ['Space'], blockedIds: {'abcdefghijk'}).encode();
    await database.saveSetting(SettingsValue(name, original));
    final interests = service.explicitInterests(video);
    expect(interests, ['Space']);
    expect(() => interests.clear(), throwsUnsupportedError);
    expect(() => interests[0] = 'Edited', throwsUnsupportedError);
    expect(service.eligibleVideos([sample]), isEmpty);
    expect(service.explicitInterests(music), isEmpty);
    expect(service.explicitInterests(video), same(interests));

    await database.saveSetting(SettingsValue(name,
        const RecommendationSnapshot(explicitInterests: ['Art']).encode()));
    expect(service.explicitInterests(video), ['Art']);
    expect(service.eligibleVideos([sample]), [sample]);
    await database.saveSetting(SettingsValue(name, '{'));
    expect(service.learningEnabled(video), isFalse);
    expect(service.explicitInterests(video), isEmpty);
    await database.saveSetting(SettingsValue(name, original));
    final restored = service.explicitInterests(video);
    RecommendationService.invalidateSession();
    expect(service.explicitInterests(video), isNot(same(restored)));
    await database.deleteSetting(name);
    expect(service.learningEnabled(video), isTrue);
    expect(service.eligibleVideos([sample]), [sample]);
  });

  test('editing the returned ignored list cannot change Music eligibility',
      () async {
    await database.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.music),
        RecommendationSnapshot(
            ignoredMusicSongs: [IgnoredMusicSong.of(sample, 1)]).encode()));
    expect(service.ignoredMusicSongs, hasLength(1));
    service.ignoredMusicSongs.clear();
    expect(service.isMusicSongIgnored(sample), isTrue);
    expect(service.ignoredMusicSongs, hasLength(1));
  });

  test('a creator block covers an incomplete copy of its exact recording',
      () async {
    const uploader = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const track = MusicTrack(
        videoId: 'bbbbbbbbbbb',
        title: 'New Song',
        artists: ['Neon Paper'],
        uploaderChannelId: uploader);
    const incomplete = MusicTrack(
        videoId: 'bbbbbbbbbbb', title: 'New Song', artists: ['Neon Paper']);
    const other = MusicTrack(
        videoId: 'ccccccccccc', title: 'Other Song', artists: ['Neon Paper']);
    const conflict = MusicTrack(
        videoId: 'bbbbbbbbbbb',
        title: 'New Song',
        artists: ['Neon Paper'],
        uploaderChannelId: 'UCbbbbbbbbbbbbbbbbbbbbbb');
    final fallback = RecommendationService.forTesting(database,
        bridge: (_) async => throw MissingPluginException());
    addTearDown(fallback.dispose);
    final undo = await fallback.dismissMusicRecommendation(
        track, RecommendationFeedback.block);
    expect(fallback.eligibleMusic([incomplete, other, conflict]),
        [other, conflict]);
    expect(await undo!(), isTrue);
    expect(fallback.eligibleMusic([incomplete]), [incomplete]);

    await fallback.dismissMusicRecommendation(
        track, RecommendationFeedback.block);
    await fallback.unblockCreator(
        RecommendationDomain.music, 'uploader:$uploader');
    expect(fallback.eligibleMusic([incomplete]), [incomplete]);
  });

  test(
      'a blocked uploader is recovered from native history for the same recording',
      () async {
    const uploader = 'uploader:UCaaaaaaaaaaaaaaaaaaaaaa';
    const song = MusicTrack(
        videoId: 'bbbbbbbbbbb', title: 'New Song', artists: ['Neon Paper']);
    const other = MusicTrack(
        videoId: 'ccccccccccc', title: 'Other Song', artists: ['Neon Paper']);
    await database.saveSetting(SettingsValue(
      recommendationSettingName(RecommendationDomain.music),
      const RecommendationSnapshot(state: {
        'schemaVersion': 1,
        'domain': 'music',
        'blockedArtists': [uploader],
        'trackMeta': {
          'bbbbbbbbbbb': {
            'artistKey': uploader,
            'artist': 'Neon Paper',
            'title': 'New Song',
          },
        },
      }).encode(),
    ));
    expect(service.eligibleMusic([song, other]), [other]);
    final ranked = await service.rankMusic([song, other]);
    expect(ranked.items.map((item) => item.item), [other]);
  });

  test('ranking keeps performer identity and applies separate uploader blocks',
      () async {
    const music = RecommendationDomain.music;
    const label = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const firstArtist = 'UCbbbbbbbbbbbbbbbbbbbbbb';
    const secondArtist = 'UCcccccccccccccccccccccc';
    const releases = [
      MusicTrack(
          videoId: 'firstsong01',
          title: 'First Song',
          uploaderChannelId: label,
          artistCredits: [MusicArtistCredit(name: 'First', id: firstArtist)]),
      MusicTrack(
          videoId: 'secondsong2',
          title: 'Second Song',
          uploaderChannelId: label,
          artistCredits: [MusicArtistCredit(name: 'Second', id: secondArtist)]),
      MusicTrack(
          videoId: 'directsong3',
          title: 'Direct Song',
          uploaderChannelId: firstArtist,
          artistCredits: [MusicArtistCredit(name: 'First', id: firstArtist)]),
      MusicTrack(
          videoId: 'historyonly',
          title: 'History Song',
          artistCredits: [MusicArtistCredit(name: 'Second', id: secondArtist)]),
    ];
    await service.rankMusic(releases);
    final candidates = (calls.last['candidates'] as List).cast<Map>();
    expect(candidates.map((candidate) => candidate['artistKey']), [
      'artist:$firstArtist',
      'artist:$secondArtist',
      'artist:$firstArtist',
      'artist:$secondArtist',
    ]);
    expect(candidates.map((candidate) => candidate['authorId']),
        [label, label, firstArtist, '']);

    await database.saveSetting(SettingsValue(
        recommendationSettingName(music),
        RecommendationSnapshot(blockedCreators: const {
          'uploader:$label'
        }, state: {
          'schemaVersion': 1,
          'domain': 'music',
          'trackMeta': {
            releases.last.videoId: {
              'artistKey': 'artist:$secondArtist',
              'uploaderKey': 'uploader:$label',
            },
          },
        }).encode()));
    expect(service.eligibleMusic(releases), [releases[2]]);
    expect((await service.rankMusic(releases)).items.map((row) => row.item),
        [releases[2]]);
    await database.saveSetting(SettingsValue(
        recommendationSettingName(music),
        const RecommendationSnapshot(blockedCreators: {'artist:$firstArtist'})
            .encode()));
    expect(service.eligibleMusic(releases), [releases[1], releases.last]);
  });

  test('serial writes preserve concurrent events and deduplicate a session',
      () async {
    await Future.wait([play('one'), play('two'), play('one')]);
    expect(snapshot(RecommendationDomain.video).state['totalInteractions'], 2);
    expect(snapshot(RecommendationDomain.video).eventIds,
        ['play:one', 'play:two']);
    expect(calls, hasLength(2));
  });

  test('watching and listening never share learned state', () async {
    await play('one');
    await play('two', domain: RecommendationDomain.music);
    await play('three', domain: RecommendationDomain.music);
    expect(snapshot(RecommendationDomain.video).state['totalInteractions'], 1);
    expect(snapshot(RecommendationDomain.music).state['totalPlays'], 2);
    expect(calls.last['domain'], 'music');
    final candidate =
        ((calls.last['events']! as List).single as Map)['candidate'] as Map;
    expect(candidate['artistKey'], startsWith('uploader:'));
  });

  test(
      'ranking is metadata-only, bounded and does not notify learning listeners',
      () async {
    var notifications = 0;
    service.addListener(() => notifications++);
    final result = await service.rankVideos([
      sample.copyWith(dashUrl: 'https://secret.example/?token=private'),
      sample,
      sample.copyWith(videoId: 'hidden00000', filtered: true),
      for (var i = 0; i < 130; i++)
        sample.copyWith(videoId: 'v${i.toString().padLeft(10, '0')}'),
    ]);
    expect(result.available, isTrue);
    expect(result.items, hasLength(recommendationMaximumCandidates));
    expect(result.items.map((entry) => entry.item.videoId),
        isNot(contains('hidden00000')));
    expect(jsonEncode(calls.single), isNot(contains('secret.example')));
    expect(notifications, 0);
    expect(
        database
            .getSettings(recommendationSettingName(RecommendationDomain.video)),
        isNull);
  });

  test('video ranking passes the upload category and explicit Art Track flag',
      () async {
    final artTrack = const MusicTrack(
            videoId: 'arttrack001', title: 'Track 7', isArtTrack: true)
        .toVideo();
    final catalogResult =
        const MusicTrack(videoId: 'catalog0001', title: 'Remix explained')
            .toVideo()
            .copyWith(genre: 'Education');
    await service.rankVideos([artTrack, catalogResult, sample]);

    final candidates = (calls.single['candidates'] as List).cast<Map>();
    expect(candidates[0]['isMusic'], isTrue);
    expect(candidates[1]['isMusic'], isFalse);
    expect(candidates[1]['category'], 'Education');
    expect(candidates[2]['isMusic'], isFalse);
    expect(candidates[2]['category'], isEmpty);
  });

  test('Home rank receives subjects and only the admitted prefix', () async {
    final related = sample.copyWith(videoId: 'related0001');
    final hidden = sample.copyWith(videoId: 'hidden00000', filtered: true);
    await service.rankVideos([
      sample,
      related,
      hidden
    ], discoverySubjects: {
      sample.videoId: (query: 'spaceflight', relatedSeedId: null),
      related.videoId: (query: null, relatedSeedId: 'oldvideo001'),
      hidden.videoId: (query: 'hidden', relatedSeedId: null),
    }, homePrefix: [
      hidden,
      related,
      sample,
    ]);
    final request = calls.single;
    final candidates = (request['candidates'] as List).cast<Map>();
    expect(candidates, hasLength(2));
    expect(candidates.last['searchSubject'], 'spaceflight');
    expect(candidates.last.containsKey('relatedSubject'), isFalse);
    expect(candidates.first['relatedSubject'], 'oldvideo001');
    expect(request['homePrefixIds'], [related.videoId, sample.videoId]);
    expect(jsonEncode(request['state']), isNot(contains('spaceflight')));
  });

  test('a long Home feed supplies its actual visible tail to new candidates',
      () async {
    final previous = [
      for (var i = 0; i < 125; i++)
        sample.copyWith(videoId: 'v${i.toString().padLeft(10, '0')}'),
    ];
    // The next retrieval batch only overlaps the start of this long feed.
    await service
        .rankVideos([...previous.take(80), sample], homePrefix: previous);
    final request = calls.single;
    final tail = previous.skip(115).map((v) => v.videoId).toList();
    expect(request['homePrefixIds'], tail);
    expect((request['candidates'] as List).map((v) => v['id']),
        [...tail, sample.videoId]);
  });

  test('known local subscriptions reach the native scoring input', () async {
    await database.addOfflineSubscription(OfflineSubscription(
        channelId: sample.authorId!, channelName: sample.author!));
    await service.rankVideos([sample]);
    expect(((calls.single['candidates'] as List).single as Map)['isSubscribed'],
        isTrue);
  });

  test(
      'video interests are editable, durable, and isolated from learning events and Music',
      () async {
    const video = RecommendationDomain.video;
    await Future.wait([
      service.setInterests(RecommendationDomain.video,
          explicitInterests: [' Deep   sky ', 'deep sky', 'Astronomy']),
      service.setInterests(RecommendationDomain.video,
          subscriptionInterests: ['Planetary science']),
    ]);
    final saved = snapshot(video);
    expect(saved.explicitInterests, ['Deep sky', 'Astronomy']);
    expect(saved.subscriptionInterests, ['Planetary science']);
    expect(saved.eventIds, isEmpty);
    expect(saved.state, isEmpty);
    expect(service.videoInterestsRevision, 2);
    expect(service.videoFeedbackRevision, 2);

    await service.rankVideos([sample]);
    expect(calls.last['explicitInterests'], saved.explicitInterests);
    expect(calls.last['subscriptionInterests'], saved.subscriptionInterests);
    await service.rankMusic(const []);
    expect(calls.last.containsKey('explicitInterests'), isFalse);
    expect(calls.last.containsKey('subscriptionInterests'), isFalse);

    await service.setInterests(RecommendationDomain.video,
        explicitInterests: ['Galaxies']);
    await service
        .setInterests(RecommendationDomain.video, subscriptionInterests: []);
    expect(service.explicitInterests(RecommendationDomain.video), ['Galaxies']);
    expect(service.subscriptionInterests(RecommendationDomain.video), isEmpty);
    await service.rankVideos([sample]);
    expect(calls.last['explicitInterests'], ['Galaxies']);
    expect(calls.last.containsKey('subscriptionInterests'), isFalse);
  });

  test('paused video interests resume on consent and clear on reset', () async {
    const video = RecommendationDomain.video;
    await service.setLearningEnabled(video, false);
    await service.setInterests(RecommendationDomain.video,
        explicitInterests: ['Gardening'], subscriptionInterests: ['Plants']);
    await service.rankVideos([sample]);
    expect(calls.last.containsKey('explicitInterests'), isFalse);
    expect(calls.last.containsKey('subscriptionInterests'), isFalse);
    await service.setLearningEnabled(video, true);
    await service.rankVideos([sample]);
    expect(calls.last['explicitInterests'], ['Gardening']);
    expect(calls.last['subscriptionInterests'], ['Plants']);
    final token = service.generation(video);
    await service.reset(video);
    await expectLater(
        service.setInterests(RecommendationDomain.video,
            explicitInterests: ['Old'], expectedGeneration: token),
        throwsStateError);
    expect(service.explicitInterests(RecommendationDomain.video), isEmpty);
    expect(service.subscriptionInterests(RecommendationDomain.video), isEmpty);
  });

  test('music interests are applied independently and survive a video reset',
      () async {
    const music = RecommendationDomain.music;
    const video = RecommendationDomain.video;
    await service.setInterests(music,
        explicitInterests: ['Salsa'], subscriptionInterests: ['Son cubano']);
    await service.setInterests(video, explicitInterests: ['Ballroom dancing']);
    await service.rankMusic(const []);
    expect(calls.last['explicitInterests'], ['Salsa']);
    expect(calls.last['subscriptionInterests'], ['Son cubano']);
    await service.rankVideos([sample]);
    expect(calls.last['explicitInterests'], ['Ballroom dancing']);
    expect(calls.last.containsKey('subscriptionInterests'), isFalse);
    await service.reset(video);
    expect(snapshot(music).explicitInterests, ['Salsa']);
    await service.setLearningEnabled(music, false);
    await service.rankMusic(const []);
    expect(calls.last.containsKey('explicitInterests'), isFalse);
    await service.setLearningEnabled(music, true);
    await service.rankMusic(const []);
    expect(calls.last['subscriptionInterests'], ['Son cubano']);
    await service.reset(music);
    expect(service.explicitInterests(music), isEmpty);
    expect(service.subscriptionInterests(music), isEmpty);
  });

  test(
      'superseded learning changes keep discovery blocked until the last write',
      () async {
    const video = RecommendationDomain.video;
    const music = RecommendationDomain.music;
    final observed = _RecommendationDatabase(database);
    service.dispose();
    service = RecommendationService.forTesting(observed,
        bridge: (request) async => evaluate(request));
    await service.setInterests(video, explicitInterests: ['Gardening']);
    final oldGeneration = service.generation(video);
    final pauseEntered = Completer<void>();
    final releasePause = Completer<void>();
    final resumeEntered = Completer<void>();
    final releaseResume = Completer<void>();
    observed.beforeSave = () {
      if (!pauseEntered.isCompleted) {
        pauseEntered.complete();
        return releasePause.future;
      }
      resumeEntered.complete();
      return releaseResume.future;
    };

    final pause = service.setLearningEnabled(video, false);
    try {
      await pauseEntered.future.timeout(const Duration(seconds: 5));
      expect(service.generation(video), isNot(oldGeneration));
      expect(service.canDiscoverInterests(video), isFalse);
      expect(service.canDiscoverInterests(music), isTrue);
      final resume = service.setLearningEnabled(video, true);
      releasePause.complete();
      await pause;
      await resumeEntered.future.timeout(const Duration(seconds: 5));
      expect(service.canDiscoverInterests(video), isFalse);
      releaseResume.complete();
      await resume;
      expect(service.canDiscoverInterests(video), isTrue);
      expect(service.explicitInterests(video), ['Gardening']);
    } finally {
      if (!releasePause.isCompleted) releasePause.complete();
      if (!releaseResume.isCompleted) releaseResume.complete();
    }
  });

  test('a failed learning write releases the temporary discovery block',
      () async {
    const video = RecommendationDomain.video;
    final observed = _RecommendationDatabase(database, failFirstWrite: true);
    service.dispose();
    service = RecommendationService.forTesting(observed,
        bridge: (request) async => evaluate(request));
    final pause = service.setLearningEnabled(video, false);
    expect(service.canDiscoverInterests(video), isFalse);
    await expectLater(pause, throwsStateError);
    expect(service.canDiscoverInterests(video), isTrue);
  });

  test(
      'interest editing rejects stale profiles, competing saves, and oversized lists',
      () async {
    final revision = service.videoInterestsRevision;
    await service.setInterests(RecommendationDomain.video,
        explicitInterests: ['Crystals'], expectedInterestsRevision: revision);
    await expectLater(
        service.setInterests(RecommendationDomain.video,
            explicitInterests: ['Stale'], expectedInterestsRevision: revision),
        throwsStateError);
    await expectLater(
        service.setInterests(RecommendationDomain.video,
            explicitInterests: List.generate(33, (n) => 'topic $n')),
        throwsArgumentError);
    await expectLater(
        service.setInterests(RecommendationDomain.video,
            subscriptionInterests: ['a' * 81]),
        throwsArgumentError);
    expect(service.explicitInterests(RecommendationDomain.video), ['Crystals']);
    final person = await database.createProfile('Another viewer');
    await database.useProfile(person.id);
    await expectLater(
        service.setInterests(RecommendationDomain.video,
            explicitInterests: ['Old profile']),
        throwsStateError);
    expect(service.explicitInterests(RecommendationDomain.video), isEmpty);
    expect(snapshot(RecommendationDomain.video).explicitInterests, isEmpty);
  });

  test('only the first eligible copy takes a slot before and after ranking',
      () async {
    final videos = [
      sample.copyWith(filterHide: true),
      sample,
      sample.copyWith(title: 'Later copy'),
      sample.copyWith(videoId: 'lmnopqrstuv')
    ];
    expect(service.eligibleVideos(videos, limit: 1), [sample]);
    expect(service.eligibleVideos(videos, limit: 0), isEmpty);
    final result = await service.rankVideos(videos);
    expect(result.items.map((entry) => entry.item), [sample, videos.last]);
  });

  test('Music converts each candidate once per admission pass', () async {
    final track = _CountedTrack();
    expect(service.eligibleMusic([track]), [track]);
    expect(track.conversions, 1);
    track.conversions = 0;
    final result = await service.rankMusic([track]);
    expect(result.items.single.item, same(track));
    expect(track.conversions, 2);
  });

  test('ranking rechecks filters before returning and reads once per pass',
      () async {
    final observed = _RecommendationDatabase(database);
    final entered = Completer<void>();
    final release = Completer<void>();
    service.dispose();
    service = RecommendationService.forTesting(observed, bridge: (input) async {
      if (!entered.isCompleted) {
        entered.complete();
        await release.future;
      }
      return evaluate(input);
    });
    final videos = [
      for (var i = 0; i < 100; i++)
        sample.copyWith(videoId: 'v${i.toString().padLeft(10, '0')}'),
    ];
    expect(service.eligibleVideos(videos), hasLength(videos.length));
    final admissionReads = observed.filterReads;
    final channels = {sample.authorId!: 'Creator'};
    final first = service.rankVideos(videos, subscriptionChannels: channels);
    await entered.future;
    final firstRankReads = observed.filterReads - admissionReads;
    final next = service.rankVideos(videos, subscriptionChannels: channels);
    try {
      await database.saveFilter(VideoFilter(value: sample.title));
    } finally {
      release.complete();
    }
    expect((await first).items, isEmpty);
    expect((await next).items, isEmpty);
    expect([
      admissionReads,
      firstRankReads,
      observed.filterReads - admissionReads - firstRankReads,
    ], [
      1,
      1,
      2
    ]);
  });

  test('viewport batches admitted cards without changing the active ranking',
      () async {
    var notifications = 0;
    service.addListener(() => notifications++);
    await service.recordVideoImpressions([
      sample.copyWith(dashUrl: 'https://example.invalid/secret'),
      sample,
      sample.copyWith(videoId: 'hidden00000', filterHide: true),
    ]);
    final batch = (calls.single['events']! as List).cast<Map>();
    expect(batch, hasLength(1));
    expect(batch.single['type'], 'impression');
    expect(batch.single['candidate'], {'id': sample.videoId});
    expect(notifications, 0);

    await service.setLearningEnabled(RecommendationDomain.video, false);
    await service.recordVideoImpressions([sample]);
    expect(calls, hasLength(1));
  });

  test('leaving the viewport during native impression work discards it',
      () async {
    service.dispose();
    final entered = Completer<void>();
    final release = Completer<void>();
    service =
        RecommendationService.forTesting(database, bridge: (request) async {
      entered.complete();
      await release.future;
      return evaluate(request);
    });
    var current = true;
    final pending =
        service.recordVideoImpressions([sample], isCurrent: () => current);
    await entered.future;
    current = false;
    release.complete();
    await pending;
    expect(snapshot(RecommendationDomain.video).revision, 0);
  });

  test('a failed impression write preserves taste and the next batch can save',
      () async {
    const domain = RecommendationDomain.video;
    await play('previous');
    final original = snapshot(domain);
    final failing = _RecommendationDatabase(database, failFirstWrite: true);
    service.dispose();
    service =
        RecommendationService.forTesting(failing, bridge: (request) async {
      calls.add(request);
      return {
        ...evaluate(request),
        'summary': {'appliedEvents': 1}
      };
    });
    var notifications = 0;
    service.addListener(() => notifications++);

    await service.recordVideoImpressions([sample]);
    expect(failing.attempts, 1);
    expect(snapshot(domain).encode(), original.encode());

    await service.recordVideoImpressions([sample]);
    expect(failing.attempts, 2);
    expect(snapshot(domain).revision, original.revision + 1);
    expect(snapshot(domain).eventIds, original.eventIds);
    expect(notifications, 0);
  });

  test('ranking stays available when saving interest chips fails', () async {
    const domain = RecommendationDomain.video;
    final failing = _RecommendationDatabase(database, failFirstWrite: true);
    final chips = {
      'masses': {'music': 1},
      'computedAt': 10,
    };
    service.dispose();
    service =
        RecommendationService.forTesting(failing, bridge: (request) async {
      final result = evaluate(request);
      return {
        ...result,
        'state': {
          ...result['state'] as Map<String, dynamic>,
          'interestChips': chips
        },
      };
    });

    final result = await service.rankVideos([sample], subscriptionChannels: {});
    expect(failing.attempts, 1);
    expect(result.available, isTrue);
    expect(result.items.single.item, sample);
    expect(snapshot(domain).state, isEmpty);

    await service.rankVideos([sample], subscriptionChannels: {});
    expect(snapshot(domain).state['interestChips'], chips);
  });

  test('creator unblock preserves neighboring and other-mode blocks', () async {
    const video = RecommendationDomain.video;
    const music = RecommendationDomain.music;
    const neighbor = 'UCbbbbbbbbbbbbbbbbbbbbbb';
    await service.feedback(sample, video, RecommendationFeedback.block);
    expect(service.blockedCreators(video).single.label, sample.author);
    await database.saveSetting(SettingsValue(
        recommendationSettingName(video),
        snapshot(video).copyWith(state: {
          ...snapshot(video).state,
          'blockedChannels': [sample.authorId, neighbor],
          'suppressedChannels': {sample.authorId!: 10},
        }).encode()));
    await service.feedback(sample, music, RecommendationFeedback.block);

    await service.unblockCreator(video, sample.authorId!);
    expect(service.blockedCreators(video).single.key, neighbor);
    expect(service.blockedCreators(music).single.key,
        'uploader:${sample.authorId}');
    expect(snapshot(video).state['suppressedChannels'], {sample.authorId!: 10});
    expect(snapshot(video).blockedCreatorLabels, isEmpty);
  });

  test('missing native engine does not fabricate ranked results', () async {
    service.dispose();
    service = RecommendationService.forTesting(database,
        bridge: (_) => throw MissingPluginException());
    final result = await service.rankVideos([sample]);
    expect(result.available, isFalse);
    expect(result.items, isEmpty);
    await play('one');
    expect(snapshot(RecommendationDomain.video).state, isEmpty);
  });

  test('late snapshot cannot restore preferences after reset', () async {
    service.dispose();
    final entered = Completer<void>();
    final response = Completer<Map<String, dynamic>>();
    service = RecommendationService.forTesting(database, bridge: (request) {
      entered.complete();
      return response.future;
    });
    final oldToken = service.generation(RecommendationDomain.video);
    final pending = play('one');
    await entered.future;
    final reset = service.reset(RecommendationDomain.video);
    response.complete({
      'state': {'schemaVersion': 1, 'domain': 'video', 'totalInteractions': 99},
      'ranked': <Object?>[],
    });
    await Future.wait([pending, reset]);
    expect(snapshot(RecommendationDomain.video).state, isEmpty);
    expect(service.generation(RecommendationDomain.video), isNot(oldToken));
    await play('two', token: oldToken);
    expect(snapshot(RecommendationDomain.video).state, isEmpty);
  });

  test('pause invalidates old elapsed sessions, explicit feedback still works',
      () async {
    final oldToken = service.generation(RecommendationDomain.video);
    await service.setLearningEnabled(RecommendationDomain.video, false);
    await play('before-pause', token: oldToken);
    await play('during-pause');
    expect(calls, isEmpty);
    await service.feedback(
        sample, RecommendationDomain.video, RecommendationFeedback.like);
    expect(snapshot(RecommendationDomain.video).enabled, isFalse);
    expect(((calls.single['events'] as List).single as Map)['type'], 'like');
  });

  test('profile change rejects an in-flight rank', () async {
    service.dispose();
    final entered = Completer<void>();
    final response = Completer<Map<String, dynamic>>();
    service = RecommendationService.forTesting(database, bridge: (request) {
      entered.complete();
      return response.future;
    });
    final pending = service.rankVideos([sample]);
    await entered.future;
    final person = await database.createProfile('Another person');
    await database.useProfile(person.id);
    response.complete({
      'ranked': [
        {'id': sample.videoId, 'score': 1.0, 'reason': 'Old taste'}
      ]
    });
    expect((await pending).cancelled, isTrue);
  });

  test('profile deletion cannot recreate state from an in-flight event',
      () async {
    service.dispose();
    final original = database.profileId;
    final entered = Completer<void>();
    final response = Completer<Map<String, dynamic>>();
    service = RecommendationService.forTesting(database, bridge: (request) {
      entered.complete();
      return response.future;
    });
    final pending = play('one');
    await entered.future;
    final another = await database.createProfile('Another person');
    await database.useProfile(another.id);
    await database.deleteProfile(original);
    response.complete({
      'state': {'schemaVersion': 1, 'domain': 'video', 'totalInteractions': 99},
    });
    await pending;
    expect(database.profileExists(original), isFalse);
    expect(
        database
            .getSettings(recommendationSettingName(RecommendationDomain.video)),
        isNull);
  });

  test('external restored snapshot wins over pending native mutation',
      () async {
    service.dispose();
    final entered = Completer<void>();
    final response = Completer<Map<String, dynamic>>();
    service = RecommendationService.forTesting(database, bridge: (_) {
      entered.complete();
      return response.future;
    });
    final pending = play('one');
    await entered.future;
    await database.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.video),
        const RecommendationSnapshot(revision: 50, state: {
          'schemaVersion': 1,
          'domain': 'video',
          'totalInteractions': 12
        }).encode()));
    response.complete({
      'state': {'schemaVersion': 1, 'domain': 'video', 'totalInteractions': 99}
    });
    await pending;
    expect(snapshot(RecommendationDomain.video).state['totalInteractions'], 12);
  });

  test('explicit exclusion persists and cannot be returned by native ranking',
      () async {
    await service.feedback(sample, RecommendationDomain.video,
        RecommendationFeedback.notInterested);
    await service.feedback(sample, RecommendationDomain.video,
        RecommendationFeedback.notInterested);
    expect(calls, hasLength(1));
    expect(((calls.single['events'] as List).single as Map)['type'],
        'notInterested');
    final result = await service.rankVideos([sample]);
    expect(result.items, isEmpty);
    expect(calls.last['candidates'], isEmpty);
    expect(service.blockedCount(RecommendationDomain.video), 1);
  });

  test('manual video dismissal survives when learning is paused', () async {
    const video = RecommendationDomain.video;
    final other = sample.copyWith(videoId: 'zyxwvutsrqp');
    await service.setLearningEnabled(video, false);
    await service.feedback(sample, video, RecommendationFeedback.notInterested);
    expect(calls, isEmpty);
    expect(snapshot(video).blockedIds, {sample.videoId});
    expect(snapshot(video).state, isEmpty);
    expect(service.eligibleVideos([sample, other]), [other]);
    await service.setLearningEnabled(video, true);
    expect(
        (await service.rankVideos([sample, other])).items.single.item, other);
  });

  test('the newest manual video dismissal survives a full local history',
      () async {
    const video = RecommendationDomain.video;
    final existing = {
      for (var i = 0; i < recommendationMaximumLocalExclusions; i++)
        'd${i.toString().padLeft(10, '0')}',
    };
    await database.saveSetting(SettingsValue(recommendationSettingName(video),
        RecommendationSnapshot(blockedIds: existing).encode()));
    service.dispose();
    service = RecommendationService.forTesting(database,
        bridge: (_) async => throw MissingPluginException());
    await service.feedback(sample, video, RecommendationFeedback.notInterested);
    expect(snapshot(video).blockedIds, {
      ...existing.skip(1),
      sample.videoId,
    });

    service.dispose();
    service = RecommendationService.forTesting(database,
        bridge: (_) async => throw MissingPluginException());
    final sameChannel = sample.copyWith(videoId: 'zyxwvutsrqp');
    expect(service.eligibleVideos([sample, sameChannel]), [sameChannel]);
    final another = await database.createProfile('Other viewer');
    await database.useProfile(another.id);
    final otherService = RecommendationService.forTesting(database,
        bridge: (_) async => throw MissingPluginException());
    addTearDown(otherService.dispose);
    expect(otherService.eligibleVideos([sample, sameChannel]),
        [sample, sameChannel]);
  });

  test('native dismissal history excludes cached video and supports reversal',
      () async {
    const video = RecommendationDomain.video;
    final sameChannel = sample.copyWith(videoId: 'zyxwvutsrqp');
    await database.saveSetting(SettingsValue(
        recommendationSettingName(video),
        RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': 'video',
          'suppressedVideoIds': {sample.videoId: 1800000000000},
        }).encode()));
    expect(service.eligibleVideos([sample, sameChannel]), [sameChannel]);
    expect((await service.rankVideos([sample, sameChannel])).items.single.item,
        sameChannel);
    expect((calls.single['candidates'] as List).single,
        containsPair('id', sameChannel.videoId));
    expect(service.blockedCount(video), 1);

    service.dispose();
    service = RecommendationService.forTesting(database,
        bridge: (_) async => throw MissingPluginException());
    expect(service.eligibleVideos([sample, sameChannel]), [sameChannel]);
    await service.feedback(sample, video, RecommendationFeedback.like);
    expect(
        service.eligibleVideos([sample, sameChannel]), [sample, sameChannel]);
    expect(service.blockedCount(video), 0);
  });

  test('channel blocks follow canonical URLs when an ID is missing', () async {
    await service.feedback(
        sample, RecommendationDomain.video, RecommendationFeedback.block);
    final related = sample.copyWith(
        videoId: 'zyxwvutsrqp',
        authorId: null,
        authorUrl: '/channel/${sample.authorId}');
    final unrelated = related.copyWith(
        videoId: 'abcdefghij2',
        authorUrl: 'https://other.example/channel/${sample.authorId}');
    final entries = [related, unrelated];
    expect(service.eligibleVideos(entries), [unrelated]);
    expect(
        service.eligibleWatchQueue(sample.copyWith(recommendedVideos: entries)),
        [unrelated]);
    expect((await service.rankVideos(entries)).items.single.item, unrelated);
    await service.feedback(
        sample, RecommendationDomain.video, RecommendationFeedback.unblock);
    expect(service.eligibleVideos(entries), entries);
  });

  test('blocked creator applies to other videos and supports unblock',
      () async {
    await service.feedback(
        sample, RecommendationDomain.video, RecommendationFeedback.block);
    final other = sample.copyWith(videoId: 'zyxwvutsrqp');
    expect((await service.rankVideos([other])).items, isEmpty);
    await service.feedback(
        sample, RecommendationDomain.video, RecommendationFeedback.unblock);
    expect((await service.rankVideos([other])).items, hasLength(1));
  });

  test('music dismissal undo restores artist feedback and keeps newer choices',
      () async {
    const music = RecommendationDomain.music;
    const track = MusicTrack(
        videoId: 'abcdefghijk', title: 'Dismissed', artists: ['Artist']);
    const neighbor = MusicTrack(
        videoId: 'zyxwvutsrqp', title: 'Other', artists: ['Other artist']);
    const artist = 'name:artist';
    const otherArtist = 'name:other artist';
    const priorAffinity = {'score': 0.8, 'plays': 5, 'liked': true};
    await database.saveSetting(SettingsValue(
        recommendationSettingName(music),
        const RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': 'music',
          'artistAffinity': {artist: priorAffinity},
          'recentRotation': {artist: 0.5},
          'dislikedArtists': {artist: 123},
          'discoveryAppetite': 0.5,
        }).encode()));
    service.dispose();
    service = RecommendationService.forTesting(database, bridge: (request) {
      final state = request['state'] as Map;
      final event = (request['events'] as List).single as Map;
      final key = (event['candidate'] as Map)['artistKey'];
      return Future.value({
        'state': event['type'] == 'block'
            ? {
                ...state,
                'blockedArtists': [artist],
                'artistAffinity': {
                  artist: {...priorAffinity, 'score': 0.0, 'liked': false}
                },
                'recentRotation': <String, double>{},
                'dislikedArtists': <String, int>{},
              }
            : {
                ...state,
                'artistAffinity': {
                  ...state['artistAffinity'] as Map,
                  key: {'score': 0.9},
                },
                'discoveryAppetite': 0.6,
              },
      });
    });

    final undo = (await service.dismissMusicRecommendation(
        track, RecommendationFeedback.block))!;
    expect(service.eligibleMusic([track, neighbor]), [neighbor]);
    await service.feedback(
        neighbor.toVideo(), music, RecommendationFeedback.notInterested);
    final beforeUndo = snapshot(music);
    expect(await undo(), isTrue);
    final restored = snapshot(music);
    expect(service.eligibleMusic([track, neighbor]), [track]);
    expect(restored.state['artistAffinity'], {
      artist: priorAffinity,
      otherArtist: {'score': 0.9},
    });
    expect(restored.state['dislikedArtists'], {artist: 123});
    expect(restored.state['recentRotation'], {artist: 0.5});
    expect(restored.state['discoveryAppetite'], 0.6);
    expect(restored.state['blockedArtists'], isEmpty);
    expect(restored.eventIds, beforeUndo.eventIds);
    expect(await undo(), isFalse);
  });

  test('music undo belongs to the latest dismissal in its profile session',
      () async {
    const track = MusicTrack(videoId: 'abcdefghijk', title: 'First');
    const neighbor = MusicTrack(videoId: 'zyxwvutsrqp', title: 'Second');
    final firstUndo = (await service.dismissMusicRecommendation(
        track, RecommendationFeedback.notInterested))!;
    final secondUndo = (await service.dismissMusicRecommendation(
        neighbor, RecommendationFeedback.notInterested))!;
    expect(await firstUndo(), isFalse);
    final original = database.profileId;
    final member = await database.createProfile('Other listener');
    RecommendationService.invalidateSession();
    await database.useProfile(member.id);
    expect(await secondUndo(), isFalse);
    expect(
        database
            .getSettings(recommendationSettingName(RecommendationDomain.music)),
        isNull);
    await database.useProfile(original);
    expect(await secondUndo(), isFalse);
    expect(service.eligibleMusic([track, neighbor]), isEmpty);
  });

  for (final domain in RecommendationDomain.values) {
    test(
        '${domain.name} native creator blocks apply before ranking and locally',
        () async {
      final music = domain == RecommendationDomain.music;
      final creator = music ? 'uploader:${sample.authorId}' : sample.authorId!;
      final field = music ? 'blockedArtists' : 'blockedChannels';
      final other = sample.copyWith(
          videoId: 'zyxwvutsrqp', authorId: 'UCbbbbbbbbbbbbbbbbbbbbbb');
      final tracks = [
        for (final video in [sample, other])
          MusicTrack(
              videoId: video.videoId,
              title: video.title!,
              artists: [video.author!],
              uploaderChannelId: video.authorId),
      ];
      // MusicBrain can escalate repeated dislikes into a native artist block
      // without adding that artist to the host's explicit creator-block set.
      await database.saveSetting(SettingsValue(
          recommendationSettingName(domain),
          RecommendationSnapshot(state: {
            'schemaVersion': 1,
            'domain': domain.name,
            field: [creator],
          }).encode()));
      expect(snapshot(domain).blockedCreators, isEmpty);

      List<String> eligibleIds() => music
          ? service.eligibleMusic(tracks).map((track) => track.videoId).toList()
          : service
              .eligibleVideos([sample, other])
              .map((video) => video.videoId)
              .toList();
      expect(eligibleIds(), [other.videoId]);
      if (music) {
        expect(service.eligibleVideos([sample]), [sample]);
        await service.rankMusic(tracks);
      } else {
        expect(service.eligibleMusic([tracks.first]), [tracks.first]);
        await service.rankVideos([sample, other]);
      }
      expect(
          (calls.last['candidates']! as List).map((row) => (row as Map)['id']),
          [other.videoId]);

      await service.unblockCreator(domain, creator);
      expect(eligibleIds(), [sample.videoId, other.videoId]);
    });
  }

  test('search privacy setting prevents learning the query', () async {
    await database
        .saveSetting(SettingsValue(useSearchHistorySettingName, 'false'));
    await service.recordSearch('private query', RecommendationDomain.video);
    expect(calls, isEmpty);
    await database
        .saveSetting(SettingsValue(useSearchHistorySettingName, 'true'));
    await service.recordSearch('a public topic', RecommendationDomain.video);
    expect(((calls.single['events']! as List).single as Map)['query'],
        'a public topic');
  });

  test(
      'Music search consent excludes learned searches and clear preserves other signals',
      () async {
    const domain = RecommendationDomain.music;
    const song = MusicTrack(videoId: 'abcdefghijk', title: 'Song');
    final name = recommendationSettingName(domain);
    const saves = {
      'abcdefghijk': {'artistKey': 'artist', 'at': 200},
    };
    final searches = {
      'a' * 64: [100, 200]
    };
    await database.saveSetting(SettingsValue(
        name,
        RecommendationSnapshot(state: {
          'domain': 'music',
          'schemaVersion': 1,
          'savedTracks': saves,
          musicSearchEvidenceField: searches,
        }).encode()));

    // The separate visible Music Recents feature is off in this profile.
    await service.recordSearch('another artist', domain);
    expect((calls.single['events'] as List).single,
        containsPair('type', 'search'));
    await service.rankMusic([song]);
    expect(
        calls.last['state'], containsPair(musicSearchEvidenceField, searches));

    await database
        .saveSetting(SettingsValue(useSearchHistorySettingName, 'false'));
    await service.recordSearch('private Music query', domain);
    expect(calls, hasLength(2));
    await service.rankMusic([song]);
    expect(calls.last['state'], isNot(contains(musicSearchEvidenceField)));
    expect(calls.last['state'], containsPair('savedTracks', saves));

    await service.clearMusicSearchEvidence();
    await database
        .saveSetting(SettingsValue(useSearchHistorySettingName, 'true'));
    expect(snapshot(domain).state, isNot(contains(musicSearchEvidenceField)));
    expect(snapshot(domain).state, containsPair('savedTracks', saves));
    await service.reset(domain);
    expect(snapshot(domain).state, isEmpty);
  });

  test(
      'music session anchor stays live but is not persisted or reused on switch',
      () async {
    service.dispose();
    service =
        RecommendationService.forTesting(database, bridge: (request) async {
      calls.add(request);
      return {
        ...evaluate(request),
        'state': {
          'domain': 'music',
          'schemaVersion': 1,
          'sessionAnchor': {'artistKey': 'artist', 'atMs': 100}
        }
      };
    });
    await play('one', domain: RecommendationDomain.music);
    expect(snapshot(RecommendationDomain.music).state,
        isNot(contains('sessionAnchor')));
    await service
        .rankMusic([const MusicTrack(videoId: 'abcdefghijk', title: 'Song')]);
    expect(calls.last['state'], contains('sessionAnchor'));
    RecommendationService.invalidateSession();
    await service
        .rankMusic([const MusicTrack(videoId: 'abcdefghijk', title: 'Song')]);
    expect(calls.last['state'], isNot(contains('sessionAnchor')));
  });

  test('queued search rechecks consent after earlier learning finishes',
      () async {
    service.dispose();
    final entered = Completer<void>();
    final release = Completer<void>();
    service =
        RecommendationService.forTesting(database, bridge: (request) async {
      calls.add(request);
      entered.complete();
      await release.future;
      return evaluate(request);
    });
    final first = play('one');
    await entered.future;
    final search =
        service.recordSearch('private later', RecommendationDomain.video);
    await database
        .saveSetting(SettingsValue(useSearchHistorySettingName, 'false'));
    release.complete();
    await Future.wait([first, search]);
    expect(calls, hasLength(1));
  });

  test('rejected pre-restore reply cannot update ephemeral music context',
      () async {
    service.dispose();
    final entered = Completer<void>();
    final release = Completer<void>();
    var callCount = 0;
    service =
        RecommendationService.forTesting(database, bridge: (request) async {
      calls.add(request);
      if (callCount++ == 0) {
        entered.complete();
        await release.future;
      }
      return {
        ...evaluate(request),
        'state': {
          'schemaVersion': 1,
          'domain': 'music',
          'totalPlays': 99,
          'sessionAnchor': {'artistKey': 'old artist', 'atMs': 100},
        }
      };
    });
    final pending = play('one', domain: RecommendationDomain.music);
    await entered.future;
    await database.saveSetting(SettingsValue(
        recommendationSettingName(RecommendationDomain.music),
        const RecommendationSnapshot(state: {
          'schemaVersion': 1,
          'domain': 'music',
          'totalPlays': 4,
        }).encode()));
    release.complete();
    await pending;
    await service
        .rankMusic([const MusicTrack(videoId: 'abcdefghijk', title: 'Song')]);
    expect(calls.last['state'], isNot(contains('sessionAnchor')));
    expect(snapshot(RecommendationDomain.music).state['totalPlays'], 4);
  });

  test('malformed returned state never replaces durable learning data',
      () async {
    await play('one');
    service.dispose();
    service = RecommendationService.forTesting(database,
        bridge: (_) async => {
              'state': {'authToken': 'must not persist'},
            });
    await play('two');
    expect(snapshot(RecommendationDomain.video).state['totalInteractions'], 1);
    expect(snapshot(RecommendationDomain.video).eventIds, ['play:one']);
  });
}
