import 'dart:convert';
import 'dart:io';

import 'package:clipious/globals.dart' as globals;
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/network/direct_http_client.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/audio_stream_sources.dart';
import 'package:clipious/player/models/music_audio_quality.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Auto adapts to slowness without overriding the chosen quality', () {
    final audio = {
      for (final (tag, bitrate) in [
        ('251', 160000),
        ('140', 128000),
        ('250', 68000),
        ('249', 52000),
        ('untagged', 0),
      ])
        tag: AdaptiveFormat.fromJson({
          'itag': tag,
          'type': 'audio/mp4',
          'bitrate': bitrate,
          'url': 'https://music.example/videoplayback/$tag',
        }),
    };
    const slow = (slow: true, verified: null);
    final exact = (slow: true, verified: musicAudioQualityOf(audio['140']!));
    Set<String> order(MusicStreamingQuality quality,
            {MusicOpeningAdvice? advice, String? selected}) =>
        musicAudioOrder(audio,
            quality: quality,
            advice: advice,
            selected: selected == null
                ? null
                : musicAudioQualityOf(audio[selected]!));
    expect(order(MusicStreamingQuality.auto), orderedEquals(audio.keys));
    expect(order(MusicStreamingQuality.auto, advice: slow),
        orderedEquals(['250', '251', '140', '249', 'untagged']));
    expect(order(MusicStreamingQuality.auto, advice: exact).first, '140');
    expect(
        order(MusicStreamingQuality.auto, advice: exact, selected: '249').first,
        '249');
    expect(order(MusicStreamingQuality.highest, advice: exact).first, '251');
    expect(order(MusicStreamingQuality.dataSaver, advice: exact).first, '249');
    audio.remove('140');
    expect(order(MusicStreamingQuality.auto, advice: exact).first, '250');
  });

  test('a conflicting genre removes the preview without an audio failure',
      () async {
    const primary = Server(url: 'https://music.example', inUse: true);
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    await database.upsertServer(primary);
    globals.db = database;
    const song = Video(
        videoId: 'abcdefghijk',
        title: 'Song (Official Audio)',
        isListed: true,
        musicMetadata: MusicMetadata(title: 'Song', artist: 'Artist'));
    final metadata = MockClient((request) async => http.Response(
        jsonEncode({
          'videoId': song.videoId,
          'title': song.title,
          'isListed': true,
          'genre': 'Gaming',
        }),
        200,
        request: request));
    final original = globals.service;
    globals.service = Service(httpClient: metadata);
    addTearDown(() {
      globals.service.clearSessionCaches();
      globals.service = original;
      metadata.close();
    });
    final policy =
        MusicRecommendationPlayability.forProfile(database, database.profileId);
    expect(policy.canPreviewDiscovery(song, primary), isTrue);
    expect(await policy.filter([song], toVideo: (row) => row, discovery: true),
        isEmpty);
    expect(policy.excludedFromDiscovery(song), isTrue);
    expect(policy.canPreviewDiscovery(song, primary), isFalse);
    expect(policy.isKnownUnplayable(song), isFalse);
    expect(policy.isKnownPlayable(song), isFalse);
  });

  test('a rate-limited audio opening pauses checks across refreshes', () async {
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => host.close(force: true));
    final primary = Server(url: 'http://127.0.0.1:${host.port}', inUse: true);
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    await database.upsertServer(primary);
    globals.db = database;
    var openings = 0;
    host.listen((request) async {
      openings++;
      request.response
        ..statusCode = HttpStatus.tooManyRequests
        ..headers.set('retry-after', '60');
      await request.response.close();
    });
    var lookups = 0;
    final metadata = MockClient((request) async {
      lookups++;
      return http.Response(
          jsonEncode({
            'videoId': request.url.pathSegments.last,
            'title': 'Song',
            'isListed': true,
            'adaptiveFormats': [
              {
                'itag': 140,
                'bitrate': 128000,
                'type': 'audio/mp4',
                'url': '${primary.url}/videoplayback/audio',
              },
            ],
          }),
          200,
          request: request);
    });
    final original = globals.service;
    globals.service = Service(httpClient: metadata);
    addTearDown(() {
      globals.service.clearSessionCaches();
      globals.service = original;
      metadata.close();
    });
    final policy =
        MusicRecommendationPlayability.forProfile(database, database.profileId);
    await HttpOverrides.runZoned(() async {
      for (final id in ['abcdefghijk', 'bcdefghijkl']) {
        final song = Video(
            videoId: id,
            title: 'Song',
            isListed: true,
            musicMetadata:
                const MusicMetadata(title: 'Song', artist: 'Artist'));
        expect(await policy.filter([song], toVideo: (row) => row), isEmpty);
        expect(policy.isKnownUnplayable(song), isFalse);
        if (id == 'abcdefghijk') {
          expect(policy.routeFailureRateLimited, isTrue);
        }
      }
    }, createHttpClient: (_) => createDirectHttpClient());
    expect(lookups, 1);
    expect(openings, 1);
    expect(globals.service.musicSpeculationCooldown(primary)!.inSeconds,
        inInclusiveRange(50, 60));
  });

  test(
      'Auto reuses a verified fallback format on fresh playback URLs only in its session',
      () async {
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => host.close(force: true));
    final primary = Server(url: 'http://127.0.0.1:${host.port}', inUse: true);
    final database = await SembastSqfDb.createInMemory();
    addTearDown(database.close);
    await database.upsertServer(primary);
    globals.db = database;
    final attempts = <String>[];
    final audio =
        File('test/fixtures/music_playability/tone.m4a').readAsBytesSync();
    host.listen((request) async {
      attempts.add(request.uri.pathSegments.last);
      expect(request.headers.value('range'), 'bytes=0-65535');
      if (request.uri.path.endsWith('/251')) {
        request.response.statusCode = HttpStatus.gone;
      } else {
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.contentType = ContentType('audio', 'mp4')
          ..headers.set(
              'content-range', 'bytes 0-${audio.length - 1}/${audio.length}')
          ..contentLength = audio.length
          ..add(audio);
      }
      await request.response.close();
    });
    Map<String, Object?> detail(String generation) => {
          'videoId': 'abcdefghijk',
          'title': 'Song',
          'isListed': true,
          'adaptiveFormats': [
            for (final (tag, bitrate, type) in [
              (251, 160000, 'audio/webm'),
              (140, 128000, 'audio/mp4'),
            ])
              {
                'itag': tag,
                'bitrate': bitrate,
                'type': type,
                'url': '${primary.url}/videoplayback/$generation/$tag',
              },
          ],
        };
    final metadata = MockClient((request) async =>
        http.Response(jsonEncode(detail('probe')), 200, request: request));
    final original = globals.service;
    globals.service = Service(httpClient: metadata);
    addTearDown(() {
      globals.service.clearSessionCaches();
      globals.service = original;
      metadata.close();
    });
    final policy =
        MusicRecommendationPlayability.forProfile(database, database.profileId);
    final song = Video.fromJson(detail('play')).copyWith(
        musicMetadata: const MusicMetadata(title: 'Song', artist: 'Artist'));
    Future<List<String>> paths(Video video,
        {MusicAudioQuality? preference,
        MusicStreamingQuality? quality,
        String? prepared}) async {
      final plan = await resolveAudioPlaybackSources(
        video: video,
        offlineVideo: null,
        sessionId: 'playback',
        isCurrent: () => true,
        qualityPreference: preference,
        streamingQualityOverride: quality,
        preparedOpening: prepared,
      );
      return plan!.sources
          .cast<UriAudioSource>()
          .map((source) => source.uri.path)
          .toList();
    }

    const highestFirst = ['/videoplayback/play/251', '/videoplayback/play/140'];
    expect(await paths(song), highestFirst);
    final verified = await HttpOverrides.runZoned(
        () => policy.filter([song], toVideo: (row) => row),
        createHttpClient: (_) => createDirectHttpClient());
    expect(attempts, ['251', '140']);
    expect(verified, [song]);
    expect(await paths(song), highestFirst.reversed);
    expect(await paths(song, prepared: song.adaptiveFormats!.first.url),
        highestFirst);
    expect(
        await paths(song,
            preference: musicAudioQualityOf(song.adaptiveFormats!.first)!),
        highestFirst);
    expect(await paths(song, quality: MusicStreamingQuality.highest),
        highestFirst);
    expect(await paths(song.copyWith(videoId: 'bcdefghijkl')), highestFirst);
    globals.service.clearSessionCaches();
    expect(await paths(song), highestFirst);
    expect(attempts, ['251', '140']);
  });
}
