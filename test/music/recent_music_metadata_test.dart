import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const a = 'topicSong01';
  const b = 'topicSong02';
  const primary = Server(url: 'https://inv.example', inUse: true);
  final start = DateTime.utc(2026);
  late DateTime now;
  late Service api;
  late List<String> requests;
  late Map<String, String> headers;
  late String audio;
  late bool listed;
  Future<void> Function()? holdResponse;

  Future<Video> select(String id, {bool reuse = true}) async {
    final route = await ActivityInstanceRoute.resolve(
        db, InstanceActivity.music,
        publicContent: true);
    return MusicPlaybackTrace.withRole(
        MusicRequestRole.selected,
        () => api.getActivityVideo(id, route,
            loadObserver: VideoLoadObserver(
                isCurrent: () => true,
                onRetry: () => fail('unexpected retry'),
                usePreparedMusic: reuse,
                useRecentMusic: reuse)));
  }

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(primary);
    now = start;
    requests = [];
    headers = {'cache-control': 'public, max-age=300'};
    audio = '/videoplayback?sig=test&part=2&part=1';
    listed = true;
    holdResponse = null;
    final httpClient = MockClient((request) async {
      final id = request.url.pathSegments.last;
      requests.add(id);
      await holdResponse?.call();
      return http.Response(
          jsonEncode({
            'videoId': id,
            'title': 'Song',
            'isListed': listed,
            'adaptiveFormats': [
              {'itag': 140, 'url': audio, 'type': 'audio/mp4'}
            ]
          }),
          200,
          headers: headers,
          request: request);
    });
    api = Service(httpClient: httpClient, now: () => now);
    addTearDown(() async {
      api.clearSessionCaches();
      httpClient.close();
      await db.close();
    });
  });

  test('A to B to A reuses only confirmed audio with fresh route admission',
      () async {
    final unconfirmed = await select(a);
    final played = await select(a);
    expect(played.playbackSourceId, isNot(isA<RecentMusicSource>()));
    api.confirmRecentMusicMetadata(unconfirmed);
    api.confirmRecentMusicMetadata(played);
    api.confirmRecentMusicMetadata(await select(b));

    now = start.add(const Duration(seconds: 45));
    await api.preloadMusicMetadata(
        const Video(
            videoId: a,
            title: 'Song A',
            isListed: true,
            musicMetadata: MusicMetadata(title: 'Song A', artist: 'Artist')),
        isCurrent: () => true);
    final replayed = await select(a);
    expect(replayed.playbackSourceId, isA<RecentMusicSource>());
    expect(replayed.adaptiveFormats?.single.url, audio);
    expect(replayed.playbackConnection?.isAdmitted(db), isTrue);
    expect(replayed.playbackConnection, isNot(same(played.playbackConnection)));
    expect(requests, [a, a, b]);

    api.confirmRecentMusicMetadata(replayed);
    now = start.add(const Duration(minutes: 2));
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a, b, a]);
  });

  test('missing explicit freshness limits reuse to 30 seconds', () async {
    headers = {};
    api.confirmRecentMusicMetadata(await select(a));
    now = start.add(const Duration(seconds: 29));
    expect((await select(a)).playbackSourceId, isA<RecentMusicSource>());
    now = start.add(const Duration(seconds: 30));
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a]);
  });

  test('the earliest signed expiry takes precedence with a five-second margin',
      () async {
    final seconds = start.millisecondsSinceEpoch ~/ 1000;
    final later = seconds + 90;
    final earlier = seconds + 60;
    audio = '/videoplayback?expire=$later&expire=$earlier&sig=test';
    api.confirmRecentMusicMetadata(await select(a));
    now = start.add(const Duration(seconds: 54));
    final replayed = await select(a);
    expect(replayed.playbackSourceId, isA<RecentMusicSource>());
    expect(replayed.adaptiveFormats?.single.url, audio);
    now = start.add(const Duration(seconds: 55));
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a]);
  });

  test('server cache freshness accounts for prior age', () async {
    headers = {'cache-control': 'max-age=90', 'age': '50'};
    api.confirmRecentMusicMetadata(await select(a));
    now = start.add(const Duration(seconds: 39));
    expect((await select(a)).playbackSourceId, isA<RecentMusicSource>());
    now = start.add(const Duration(seconds: 40));
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
  });

  test('private, no-store and malformed signed responses stay fresh', () async {
    for (final (control, publiclyListed, stream) in [
      ('no-store, max-age=300', true, '/videoplayback?sig=test'),
      ('private, max-age=300', true, '/videoplayback?sig=test'),
      ('public, max-age=300', false, '/videoplayback?sig=test'),
      ('public, max-age=300', true, '/videoplayback?expire=&sig=test'),
      ('public, max-age=300', true, '/videoplayback?expire=%ff&sig=test'),
    ]) {
      headers = {'cache-control': control};
      listed = publiclyListed;
      audio = stream;
      api.confirmRecentMusicMetadata(await select(a));
      expect(
          (await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    }
    expect(requests, hasLength(10));
  });

  test('pausing recording clears eligible entries through resume', () async {
    api.confirmRecentMusicMetadata(await select(a));
    await db.setMusicHistoryRecordingPaused(true);
    api.confirmRecentMusicMetadata(await select(a));
    await db.setMusicHistoryRecordingPaused(false);
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a, a]);
  });

  test('pausing recording retires a pending fetch even after resume', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    holdResponse = () {
      started.complete();
      return release.future;
    };
    final pending = select(a);
    await started.future;
    await db.setMusicHistoryRecordingPaused(true);
    await db.setMusicHistoryRecordingPaused(false);
    holdResponse = null;
    release.complete();
    api.confirmRecentMusicMetadata(await pending);
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a]);
  });

  test('a saved connection change prevents reuse', () async {
    api.confirmRecentMusicMetadata(await select(a));
    await db.upsertServer(primary.copyWith(customHeaders: {'example': 'next'}));
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a]);
  });

  test('a failed old source cannot retire a newer replay', () async {
    final first = await select(a);
    api.confirmRecentMusicMetadata(first);
    final replayed = await select(a);
    api.discardPreparedMusic(first);
    final newest = await select(a);
    expect(replayed.playbackSourceId, isA<RecentMusicSource>());
    expect(newest.playbackSourceId, isA<RecentMusicSource>());
    api.discardPreparedMusic(newest);
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a]);
  });

  test('explicit fresh reads and source refresh do not reuse metadata',
      () async {
    final played = await select(a);
    api.confirmRecentMusicMetadata(played);
    expect((await select(a, reuse: false)).playbackSourceId,
        isNot(isA<RecentMusicSource>()));
    final refreshed =
        await api.refreshPlaybackVideo(played, isCurrent: () => true);
    expect(refreshed.playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect((await select(a)).playbackSourceId, isNot(isA<RecentMusicSource>()));
    expect(requests, [a, a, a, a]);
  });
}
