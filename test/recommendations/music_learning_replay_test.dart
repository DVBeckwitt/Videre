import 'dart:async';

import 'package:clipious/recommendations/music_learning_replay.dart'
    show maximumMusicReplayEntries;
import 'package:clipious/recommendations/recommendation_service.dart';
import 'package:clipious/recommendations/recommendation_snapshot.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';

const _music = RecommendationDomain.music;
const _release = 'OLAK5uy_abcdefghijklmnop';
const _firstArtist = 'UCabcdefghijklmnopqrstuv';
const _secondArtist = 'UCzyxwvutsrqponmlkjihgfe';

Video _song(String id,
        {String title = 'Studio Song',
        String artist = 'Artist A',
        String channel = _firstArtist,
        bool official = true}) =>
    Video(
      videoId: id,
      title: title,
      authorId: channel,
      lengthSeconds: 180,
      musicMetadata: MusicMetadata(
          title: title,
          artist: artist,
          albumPlaylistId: _release,
          isArtTrack: official),
    );

/// Stateful, order-sensitive bridge fixture. Native score behavior has its own
/// MusicEvaluator fixtures. Here the boundary checks the exact inputs and
/// context supplied by the Dart replay owner.
Map<String, dynamic> _evaluate(Map<String, Object?> request) {
  final state = Map<String, dynamic>.from(request['state']! as Map);
  final now = request['nowMs']! as int;
  final plays = Map<String, dynamic>.from(state['trackPlays'] as Map? ?? {});
  final cooccurrences =
      Map<String, dynamic>.from(state['artistCooc'] as Map? ?? {});
  final artists =
      Map<String, dynamic>.from(state['artistAffinity'] as Map? ?? {});
  var count = state['totalPlays'] as int? ?? 0;
  var anchor = state['sessionAnchor'] as Map?;
  for (final event in (request['events']! as List).cast<Map>()) {
    if (!const {'listen', 'like'}.contains(event['type'])) continue;
    final song = event['candidate'] as Map;
    final artist = song['artistKey'] as String;
    final id = song['id'] as String;
    if (anchor?['artistKey'] != null && anchor?['artistKey'] != artist) {
      final edge = '${anchor!['artistKey']}|$artist';
      cooccurrences[edge] = (cooccurrences[edge] as int? ?? 0) + count + 1;
    }
    final previous = artists[artist] as Map?;
    final score = previous?['score'] as num? ?? 0;
    artists[artist] = {
      'score': (1 + score) / 2,
      'plays': (previous?['plays'] as int? ?? 0) + 1,
      'liked': event['type'] == 'like' || previous?['liked'] == true,
    };
    plays[id] = [
      ...(plays[id] as List? ?? []).reversed.take(7).toList().reversed,
      now
    ];
    anchor = {'artistKey': artist, 'atMs': now};
    count++;
  }
  return {
    'state': {
      ...state,
      'schemaVersion': 1,
      'domain': 'music',
      'totalPlays': count,
      'trackPlays': plays,
      'artistAffinity': artists,
      'artistCooc': cooccurrences,
      if (anchor != null) 'sessionAnchor': anchor,
    },
    'ranked': const [],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final song = _song('aaaaaaaaaaa');
  final equivalent = _song('bbbbbbbbbbb');
  final live = _song('ccccccccccc', title: 'Studio Song (Live)');
  final cover = _song('ddddddddddd', official: false);
  final other = _song('eeeeeeeeeee',
      title: 'Another Song', artist: 'Artist B', channel: _secondArtist);
  final settings = recommendationSettingName(_music);
  late SembastSqfDb database;
  late RecommendationService service;
  late DateTime clock;
  Future<Map<String, dynamic>> Function(Map<String, Object?>)? bridgeOverride;

  RecommendationSnapshot snapshot() =>
      RecommendationSnapshot.tryParse(database.getSettings(settings)?.value,
          domain: _music)!;

  RecommendationService startService() =>
      RecommendationService.forTesting(database,
          clock: () => clock,
          bridge: (request) async {
            final callback = bridgeOverride;
            return callback == null
                ? _evaluate(request)
                : await callback(request);
          });

  Future<void> play(Video song, String id, {String? playlistKey}) =>
      service.recordPlayback(song,
          domain: _music,
          played: const Duration(minutes: 2),
          duration: const Duration(minutes: 3),
          sessionId: id,
          playlistKey: playlistKey,
          musicSource: MusicPlaybackSource.selected);

  setUp(() async {
    database =
        SembastSqfDb(await newDatabaseFactoryMemory().openDatabase('replay'));
    await database.getProfiles();
    clock = DateTime.utc(2026, 12, 1);
    bridgeOverride = null;
    service = startService();
  });

  tearDown(() async {
    service.dispose();
    await database.close();
  });

  test('omit equivalent uploads and replay ratings, editions and order',
      () async {
    final initialClock = clock;
    final playlistKey = List.filled(64, 'c').join();
    Future<void> sequence({required bool includeSong}) async {
      if (includeSong) await play(song, 'one', playlistKey: playlistKey);
      clock = initialClock.add(const Duration(seconds: 10));
      await play(other, 'two');
      clock = initialClock.add(const Duration(seconds: 20));
      if (includeSong) await play(equivalent, 'three');
      clock = initialClock.add(const Duration(seconds: 30));
      await service.feedback(song, _music, RecommendationFeedback.like);
      clock = initialClock.add(const Duration(seconds: 40));
      await play(live, 'four');
      clock = initialClock.add(const Duration(seconds: 50));
      await play(cover, 'five');
    }

    await service.setInterests(_music, explicitInterests: ['Indie']);
    await sequence(includeSong: true);
    final before = snapshot();
    expect(before.musicReplay!.steps.first.playlistKey, playlistKey);
    expect(before.musicReplay!.steps.first.event['source'], 'selected');
    expect(service.exactMusicUndoSince!.toUtc(), initialClock);

    final undo = (await service.ignoreMusicSong(equivalent))!;
    final ignoredState = snapshot().state;
    expect(service.isMusicSongIgnored(song), isTrue);
    expect(service.isMusicSongIgnored(live), isFalse);
    expect(service.isMusicSongIgnored(cover), isFalse);
    expect(snapshot().explicitInterests, ['Indie']);
    expect(
        snapshot().state['artistAffinity']['uploader:$_firstArtist']['liked'],
        isTrue);
    expect(await undo(), isTrue);
    expect(snapshot().state, before.state);

    await service.reset(_music);
    expect(snapshot().musicReplay, isNull);
    await sequence(includeSong: false);
    expect(ignoredState, snapshot().state);
  });

  test('bounds replay and keeps legacy and expired aggregate learning',
      () async {
    await database.saveSetting(SettingsValue(
        settings,
        const RecommendationSnapshot(
          state: {'schemaVersion': 1, 'domain': 'music', 'totalPlays': 12},
        ).encode()));
    final start = clock;
    for (var i = 0; i <= maximumMusicReplayEntries; i++) {
      await play(song, 'occurrence-$i');
      clock = clock.add(const Duration(seconds: 1));
    }
    expect(snapshot().musicReplay!.steps.length, maximumMusicReplayEntries);
    expect(service.exactMusicUndoSince!.toUtc(),
        start.add(const Duration(seconds: 1)));
    final undo = (await service.ignoreMusicSong(song))!;
    expect(snapshot().state['totalPlays'], 13);
    expect(await undo(), isTrue);
    expect(snapshot().state['totalPlays'], maximumMusicReplayEntries + 13);
  });

  test('retires checkpoints and omits an already running native listen',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    bridgeOverride = (call) async {
      if (!entered.isCompleted) {
        entered.complete();
        await release.future;
      }
      return _evaluate(call);
    };
    await service.checkpointPlayback(equivalent,
        domain: _music,
        played: const Duration(seconds: 70),
        duration: const Duration(minutes: 3),
        sessionId: 'other-checkpoint',
        expectedGeneration: service.generation(_music));
    final pending = play(song, 'in-flight');
    await entered.future;
    final ignore = service.ignoreMusicSong(equivalent);
    release.complete();
    await pending;
    expect(await ignore, isNotNull);
    expect(snapshot().state, isEmpty);
    expect(snapshot().pendingPlayback, isEmpty);
    await service.recoverPlayback();
    await play(song, 'ignored-after-turn');
    expect(snapshot().state, isEmpty);
  });

  test('ignore is profile-local and does not enable disabled learning',
      () async {
    final original = database.profileId;
    final otherProfile = await database.createProfile('Second listener');
    await service.setLearningEnabled(_music, false);
    final undo = (await service.ignoreMusicSong(song))!;
    await play(song, 'paused');
    expect(snapshot().state, isEmpty);
    expect(snapshot().enabled, isFalse);

    RecommendationService.invalidateSession();
    await database.useProfile(otherProfile.id);
    expect(await undo(), isFalse);
    service.dispose();
    service = startService();
    expect(service.ignoredMusicSongs, isEmpty);
    await play(equivalent, 'second');
    expect(snapshot().state['totalPlays'], 1);

    await database.useProfile(original);
    service.dispose();
    service = startService();
    expect(service.isMusicSongIgnored(equivalent), isTrue);
    expect(snapshot().enabled, isFalse);
  });
}
