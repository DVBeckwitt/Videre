import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/network/origin_scoped_http_client.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/db/progress.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:clipious/videos/models/watch_video_selection.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late SembastSqfDb database;

  setUp(() async {
    db = database = await SembastSqfDb.createInMemory();
  });

  tearDown(() async {
    service = Service();
    await database.close();
  });

  test('pending history metadata stays in the originating profile', () async {
    const origin = Server(
      url: 'https://instance.example',
      id: 'first-account',
      customHeaders: {'X-Person': 'first'},
    );
    await database.upsertServer(origin);
    final owner = database.forProfile(database.profileId);
    final other = await database.createProfile('Second person');
    final otherOwner = database.forProfile(other.id);
    await otherOwner.upsertServer(Server(
      url: origin.url,
      id: 'second-account',
      profileId: other.id,
      customHeaders: const {'X-Person': 'second'},
    ));

    final requested = Completer<void>();
    final response = Completer<http.Response>();
    final client = MockClient((request) async {
      expect(request.url.path, '/api/v1/videos/first-video');
      expect(request.headers['X-Person'], 'first');
      requested.complete();
      return response.future;
    });
    addTearDown(client.close);
    service = Service(httpClient: client);

    final pending = HistoryVideoCache.fromVideoIdToVideo('first-video');
    await requested.future;
    await database.useProfile(other.id);
    response.complete(http.Response(
        jsonEncode({
          'videoId': 'first-video',
          'title': 'First person history',
          'author': 'A channel',
          'lengthSeconds': 240,
          'videoThumbnails': [
            {
              'quality': 'high',
              'url': 'https://instance.example/thumbnail.jpg',
              'width': 1280,
              'height': 720,
            }
          ],
        }),
        200));

    final loaded = await pending;
    expect(loaded.title, 'First person history');
    expect(owner.getLocalHistory().single.videoId, 'first-video');
    expect(otherOwner.getLocalHistory(), isEmpty);
    expect(database.profileId, other.id);
  });

  test('cached history needs neither an account nor a network request',
      () async {
    final cached = HistoryVideoCache('cached', 'Local video', 'Channel', '');
    await database.upsertHistoryVideo(cached);
    final client = MockClient((_) async {
      fail('Cached history must not make a network request');
    });
    addTearDown(client.close);
    service = Service(httpClient: client);

    final loaded = await HistoryVideoCache.fromVideoIdToVideo('cached');

    expect(loaded.toJson(), cached.toJson());
    expect(database.getLocalHistory().length, 1);
  });

  test('server history applies DeArrow only to verified public recordings',
      () async {
    const account =
        Server(url: 'https://instance.example', authToken: 'fixture-grant');
    await database.upsertServer(account);
    await database.useServer(account);
    await database.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    final selected = await database.getCurrentlySelectedServer();
    final records = {
      'public00001': {'isListed': true},
      'private0001': {'isListed': false},
      'unknown0001': <String, bool>{},
      'premium0001': {'isListed': true, 'premium': true},
    };
    final lookups = <http.Request>[];
    final client = MockClient((request) async {
      if (request.url.host == 'instance.example') {
        final id = request.url.pathSegments.last;
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Original',
              ...records[id]!,
            }),
            200);
      }
      lookups.add(request);
      return http.Response(
          jsonEncode({
            'titles': [
              {'title': 'Community'}
            ],
            'thumbnails': []
          }),
          200);
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    for (final id in records.keys) {
      final video = await service.getServerHistoryVideo(id, selected);
      expect(video.title, id == 'public00001' ? 'Community' : 'Original');
    }
    expect(lookups.map((request) => request.url.queryParameters['videoID']),
        ['public00001']);
    expect(lookups.single.headers.containsKey('Authorization'), isFalse);
    expect(database.getLocalHistory(), isEmpty);
  });

  test('server history discards a public title completed after reauthorization',
      () async {
    const account =
        Server(url: 'https://instance.example', authToken: 'first-grant');
    await database.upsertServer(account);
    await database.useServer(account);
    await database.saveSetting(SettingsValue(dearrowSettingName, 'true'));
    final selected = await database.getCurrentlySelectedServer();
    final decorating = Completer<void>();
    final response = Completer<http.Response>();
    final client = MockClient((request) async {
      if (request.url.host == 'instance.example') {
        return http.Response(
            jsonEncode({
              'videoId': 'public00001',
              'title': 'Original',
              'isListed': true,
            }),
            200);
      }
      decorating.complete();
      return response.future;
    });
    addTearDown(client.close);
    service = Service(httpClient: client);
    final pending = service.getServerHistoryVideo('public00001', selected);
    await decorating.future.timeout(const Duration(seconds: 2));
    await database.upsertServer(selected.copyWith(authToken: 'second-grant'));
    response.complete(http.Response('{"titles":[],"thumbnails":[]}', 200));
    await expectLater(pending, throwsStateError);
    expect(database.getLocalHistory(), isEmpty);
  });

  for (final sameSlot in [false, true]) {
    test(
        'server history hydrates a private raw ID with the current grant, same slot: $sameSlot',
        () async {
      const a =
          Server(url: 'https://a.example', id: 'a', authToken: 'fixture-a');
      final b = sameSlot
          ? a.copyWith(authToken: 'fixture-b')
          : const Server(
              url: 'https://b.example', id: 'b', authToken: 'fixture-b');
      await database.upsertServer(a);
      await database.upsertServer(b);
      const id = 'abcdefghijk';
      final local = HistoryVideoCache(id, 'Private title on A', 'A', '')
        ..rememberPlaybackSource(
            WatchVideoSelection.bind(const Video(videoId: id), a),
            profileId: database.profileId);
      await database.upsertHistoryVideo(local);
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        expect(request.url.host, Uri.parse(b.url).host);
        expect(request.headers['Authorization'], 'Bearer fixture-b');
        if (request.url.path == '/api/v1/auth/history') {
          return http.Response(jsonEncode([id]), 200);
        }
        expect(request.url.path, '/api/v1/videos/$id');
        return http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'History on B',
              'videoThumbnails': [],
              'author': 'B',
              'lengthSeconds': 100
            }),
            200);
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      await database.useServer(b);
      final account = await database.getCurrentlySelectedServer();
      final ids = await service.getServerHistoryPage(account, 1, 20);
      final loaded = await HistoryVideoCache.fromVideoIdToVideo(ids.single,
          historyAccount: account);
      expect(loaded.title, 'History on B');
      expect(requests.map((uri) => uri.path),
          ['/api/v1/auth/history', '/api/v1/videos/$id']);
      expect(database.getLocalHistory().single.title, 'Private title on A');
    });
  }

  for (final rotate in [false, true]) {
    test(
        'server history refuses ${rotate ? "a response after grant rotation" : "a cross-origin redirect"}',
        () async {
      const account =
          Server(url: 'https://instance.example', authToken: 'first-grant');
      await database.upsertServer(account);
      await database.useServer(account);
      final selected = await database.getCurrentlySelectedServer();
      final requested = Completer<void>();
      final response = Completer<http.Response>();
      final client = MockClient((request) {
        expect(request.url.origin, account.url);
        expect(request.headers['Authorization'], 'Bearer first-grant');
        requested.complete();
        return response.future;
      });
      addTearDown(client.close);
      service = Service(httpClient: client);
      final pending = HistoryVideoCache.fromVideoIdToVideo('private-id',
          historyAccount: selected);
      await requested.future;
      if (rotate) {
        await database.upsertServer(selected.copyWith(authToken: 'next-grant'));
        response.complete(http.Response(
            jsonEncode({'videoId': 'private-id', 'title': 'Old private title'}),
            200));
        await expectLater(pending, throwsStateError);
      } else {
        response.complete(http.Response('', 302,
            headers: {'location': 'https://other.example/private-id'}));
        await expectLater(pending, throwsA(isA<InstanceRedirectRefused>()));
      }
      expect(database.getLocalHistory(), isEmpty);
    });
  }

  test('a retired grant cannot reveal a server row from public cache',
      () async {
    const original =
        Server(url: 'https://instance.example', authToken: 'first');
    await database.upsertServer(original);
    await database.useServer(original);
    final captured = await database.getCurrentlySelectedServer();
    final local = HistoryVideoCache('public-only', 'A public title', '', '')
      ..rememberPlaybackSource(
          const Video(videoId: 'public-only', isListed: true),
          profileId: database.profileId);
    await database.upsertHistoryVideo(local);
    expect(
        (await HistoryVideoCache.fromVideoIdToVideo('public-only',
                historyAccount: captured))
            .title,
        local.title);
    await database.upsertServer(captured.copyWith(authToken: 'second'));
    await expectLater(
        HistoryVideoCache.fromVideoIdToVideo('public-only',
            historyAccount: captured),
        throwsStateError);
  });

  test('device history protects private provenance without exporting it',
      () async {
    const first = Server(url: 'https://same.example', id: 'one');
    const second = Server(url: 'https://same.example', id: 'two');
    await database.upsertServer(first);
    await database.upsertServer(second);
    const public = Video(videoId: 'ABCDEFGHIJK', isListed: true);
    const restricted = Video(videoId: 'LMNOPQRSTUV', isListed: true);
    final privateEntry =
        HistoryVideoCache(restricted.videoId, 'Private', null, '')
          ..rememberPlaybackSource(WatchVideoSelection.bind(restricted, first),
              profileId: database.profileId);
    final publicEntry = HistoryVideoCache(public.videoId, 'Public', null, '')
      ..rememberPlaybackSource(public, profileId: database.profileId);
    const section = PlaybackHistoryOrigin.video;
    await database.recordPlaybackHistory(section, privateEntry);
    await database.recordPlaybackHistory(section, publicEntry);
    await database.useServer(second);

    final original = database
        .getPlaybackHistoryVideo(section, restricted.videoId)!
        .toVideo();
    expect(original.canRoutePublicly, isFalse);
    expect(original.watchSource?.resolve(database)?.accountId, 'one');
    final publicReplay =
        database.getPlaybackHistoryVideo(section, public.videoId)!.toVideo();
    expect(publicReplay.canRoutePublicly, isTrue);
    final export = await database.exportBackup();
    for (final entry in export.sections['videoHistory']!) {
      expect(entry, isNot(contains('watchSource')));
      expect(entry, isNot(contains('publicRecording')));
    }
  });

  test(
      'scoped history keeps each section, profile, and legacy rows independent',
      () async {
    const music = PlaybackHistoryOrigin.music;
    const video = PlaybackHistoryOrigin.video;
    final older = HistoryVideoCache('same', 'Video title', null, '')
      ..created = DateTime.utc(2026, 1);
    final latest = HistoryVideoCache('same', 'Music title', null, '')
      ..created = DateTime.utc(2026, 3);
    final legacy = HistoryVideoCache('legacy', 'Legacy', null, '')
      ..created = DateTime.utc(2026, 2);
    await database.recordPlaybackHistory(video, older);
    await database.recordPlaybackHistory(music, latest);
    await database.upsertHistoryVideo(legacy);
    await database.saveProgress(Progress(.4, 'same'));
    expect(database.getLocalHistory().map((v) => v.title),
        ['Music title', 'Legacy']);
    expect(database.getPlaybackHistory(video).single.title, 'Video title');
    expect(database.getPlaybackHistory(music).single.title, 'Music title');
    final other =
        database.forProfile((await database.createProfile('Second')).id);
    expect(other.getLocalHistory(), isEmpty);
    await other.recordPlaybackHistory(music, latest);
    await database.clearPlaybackHistory(music);
    expect(database.getPlaybackHistory(music), isEmpty);
    expect(database.getLocalHistory().map((v) => v.title),
        ['Legacy', 'Video title']);
    expect(database.getVideoProgress('same'), .4);
    expect(other.getPlaybackHistory(music).single.title, 'Music title');
    await database.deletePlaybackHistory(video, 'same');
    expect(database.getLocalHistory().single.videoId, 'legacy');
    expect(database.getVideoProgress('same'), .4);
    await database.recordPlaybackHistory(video, older);
    await database.deleteLocalHistory('same');
    expect(database.getPlaybackHistory(video), isEmpty);
    expect(database.getVideoProgress('same'), 0);
    await database.recordPlaybackHistory(music, latest);
    await database.clearLocalHistory();
    expect(database.getLocalHistory(), isEmpty);
    expect(other.getPlaybackHistory(music).single.title, 'Music title');
  });

  test('scoped and combined histories order timestamp instants consistently',
      () async {
    const music = PlaybackHistoryOrigin.music;
    final instant = DateTime.utc(2026, 11, 20);
    for (final entry in [
      HistoryVideoCache('earlier', 'Earlier', null, '')..created = instant,
      HistoryVideoCache('later', 'Later', null, '')
        ..created = instant.add(const Duration(microseconds: 1)),
    ]) {
      await database.recordPlaybackHistory(music, entry);
    }
    for (final history in [
      database.getPlaybackHistory(music),
      database.getLocalHistory(),
    ]) {
      expect(history.map((entry) => entry.videoId), ['later', 'earlier']);
    }
  });

  for (final combined in [false, true]) {
    for (final clear in [false, true]) {
      test(
          'pending playback obeys history edits (combined=$combined, clear=$clear)',
          () async {
        const music = PlaybackHistoryOrigin.music;
        const video = PlaybackHistoryOrigin.video;
        final same = HistoryVideoCache('same', 'First', null, '');
        final another = HistoryVideoCache('another', 'Second', null, '');
        final selected = database.forProfile(database.profileId);
        final other =
            database.forProfile((await database.createProfile('Second')).id);
        final pending = selected.beginPlaybackHistory(music, same.videoId);
        final otherId = selected.beginPlaybackHistory(music, another.videoId);
        final otherSection = selected.beginPlaybackHistory(video, same.videoId);
        final otherPerson = other.beginPlaybackHistory(music, same.videoId);
        if (combined) {
          await (clear
              ? database.clearLocalHistory()
              : database.deleteLocalHistory(same.videoId));
        } else {
          await (clear
              ? database.clearPlaybackHistory(music)
              : database.deletePlaybackHistory(music, same.videoId));
        }
        await pending.record(same);
        await otherId.record(another);
        await otherSection.record(same);
        await otherPerson.record(same);
        expect(selected.getPlaybackHistoryVideo(music, same.videoId), isNull);
        expect(selected.getPlaybackHistoryVideo(music, another.videoId),
            clear ? isNull : isNotNull);
        expect(selected.getPlaybackHistoryVideo(video, same.videoId),
            combined ? isNull : isNotNull);
        expect(other.getPlaybackHistory(music).single.videoId, same.videoId);
        await selected.beginPlaybackHistory(music, same.videoId).record(same);
        expect(
            selected.getPlaybackHistoryVideo(music, same.videoId), isNotNull);
      });
    }
  }

  test('cancelling a history write already waiting for the database drops it',
      () async {
    const music = PlaybackHistoryOrigin.music;
    final release = Completer<void>();
    final entered = Completer<void>();
    final locked = database.db.transaction((_) async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final pending = database.beginPlaybackHistory(music, 'waiting');
    final writing = pending.record(HistoryVideoCache('waiting', '', null, ''));
    pending.cancel();
    release.complete();
    await Future.wait([locked, writing]);
    expect(database.getPlaybackHistory(music), isEmpty);
  });

  test('cached Music history retains catalog artwork and song metadata',
      () async {
    const cover = 'https://lh3.googleusercontent.com/album=w512-h512';
    final stored = HistoryVideoCache.fromJson({
      'videoId': 'song',
      'title': 'Song',
      'author': 'Artist',
      'thumbnail': cover,
      'lengthSeconds': 185,
      'created': '2026-11-01T00:00:00.000',
      'musicMetadata': {
        'title': 'Song',
        'artist': 'Artist',
        'album': 'Album',
        'thumbnails': [
          {'url': cover, 'width': 512, 'height': 512}
        ],
      },
    });
    await database.upsertHistoryVideo(stored);
    final restored = HistoryVideoCache.fromJson(jsonDecode(
        jsonEncode(database.getHistoryVideoByVideoId('song')!.toJson())));
    final video = restored.toVideo();

    expect(video.musicMetadata?.title, 'Song');
    expect(video.musicMetadata?.artist, 'Artist');
    expect(video.musicMetadata?.album, 'Album');
    expect(video.musicMetadata?.thumbnails.single.url, cover);
    expect(video.musicMetadata?.thumbnails.single.width, 512);
    expect(video.videoThumbnails.single.url, cover);
    expect(video.lengthSeconds, 185);
  });

  test('legacy history remains an ordinary video without Music metadata', () {
    final stored = HistoryVideoCache.fromJson({
      'videoId': 'video',
      'title': 'Video',
      'author': 'Channel',
      'thumbnail': '/vi/video/hqdefault.jpg',
      'created': '2026-11-01T00:00:00.000',
    });
    final video = stored.toVideo();

    expect(video.musicMetadata, isNull);
    expect(video.videoThumbnails.single.url, '/vi/video/hqdefault.jpg');
    expect(video.lengthSeconds, isNull);
  });
}
