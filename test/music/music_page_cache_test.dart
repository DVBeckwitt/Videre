import 'dart:async';
import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_catalog_search.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/search/models/search_type.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/db/settings.dart';
import 'package:clipious/utils/models/image_object.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const id = 'topicSong01';
  const primary = Server(url: 'https://inv.example', inUse: true);
  final start = DateTime.utc(2026);
  late DateTime now;
  late Service api;
  late InvidiousMusicCatalogService catalog;
  late List<Uri> requests;
  late Future<http.Response> Function(http.Request) responder;
  late List<(MusicCatalogSearchPage, Duration)> previews;

  http.Response rows(http.Request request, String title,
          {Map<String, String> headers = const {}}) =>
      http.Response(
          jsonEncode([
            {
              'type': 'video',
              'videoId': id,
              'title': title,
              'author': 'Artist',
              'isListed': true,
            }
          ]),
          200,
          request: request,
          headers: headers);

  Future<MusicCatalogSearchPage> search(
          {String text = 'topic', bool verify = false}) =>
      catalog.searchPageProgressively(text, MusicCatalogSearchType.songs, 1,
          verifySongs: verify,
          onProgress: (_) {},
          onCached: (page, ttl) => previews.add((page, ttl)));

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await db.upsertServer(primary);
    now = start;
    requests = [];
    previews = [];
    responder = (request) async => rows(request, 'Initial');
    final client = MockClient((request) {
      requests.add(request.url);
      return responder(request);
    });
    api = Service(httpClient: client, now: () => now);
    catalog = InvidiousMusicCatalogService(api: api);
    addTearDown(() async {
      api.clearSessionCaches();
      client.close();
      await db.close();
    });
  });

  test('return previews a fresh snapshot and still sends one live search',
      () async {
    await search();
    expect(previews, isEmpty);
    now = start.add(const Duration(seconds: 12));
    final started = Completer<void>();
    final reply = Completer<http.Response>();
    responder = (request) {
      started.complete();
      return reply.future;
    };
    final pending = search();
    await started.future;
    expect(requests, hasLength(2));
    final (page, ttl) = previews.single;
    expect(ttl, const Duration(seconds: 18));
    expect((page.hits.single as MusicCatalogSongHit).track.title, 'Initial');
    reply.complete(rows(http.Request('GET', requests.last), 'Fresh'));
    final live = await pending;
    expect((live.hits.single as MusicCatalogSongHit).track.title, 'Fresh');
  });

  test('Music refresh bypasses an eligible typed browse response', () async {
    await api.searchMusic('topic', SearchType.video, primary, () async {});
    responder = (request) async => rows(request, 'Refreshed');
    final page = await search();
    expect(requests, hasLength(2));
    expect((page.hits.single as MusicCatalogSongHit).track.title, 'Refreshed');
  });

  for (final disallowed in [
    {'cache-control': 'no-store'},
    {'cache-control': 'private, max-age=600'},
    {'cache-control': 'no-cache'},
    {'cache-control': 'max-age=2', 'age': '2'},
    {'expires': 'Sun, 01'},
    {'pragma': 'no-cache'},
    {'vary': '*'},
  ]) {
    test('response policy forbids a preview for $disallowed', () async {
      responder =
          (request) async => rows(request, 'No reuse', headers: disallowed);
      await search();
      await search();
      expect(previews, isEmpty);
      expect(requests, hasLength(2));
    });
  }

  for (final sparse in [false, true]) {
    test('verified song taps survive a full search page (sparse: $sparse)',
        () async {
      final ids = [
        for (var i = 1; i <= 20; i++) 'topicSong${i.toString().padLeft(2, '0')}'
      ];
      final exact = sparse ? [id] : ids.skip(15);
      Map<String, Object?> row(String key) => {
            'type': 'video',
            'videoId': key,
            'title': exact.contains(key) ? 'Target' : 'Recording $key',
            'isListed': true,
          };
      responder = (request) async {
        final key = request.url.pathSegments.last;
        final body = key == 'search'
            ? ids.map(row).toList()
            : {
                ...row(key),
                'genre': sparse && key != id ? 'Entertainment' : 'Music',
                'adaptiveFormats': [
                  {
                    'itag': 140,
                    'type': 'audio/mp4',
                    'url': '/videoplayback?id=$key'
                  }
                ],
              };
        return http.Response(jsonEncode(body), 200, request: request);
      };
      final page = await search(text: 'Target', verify: true);
      expect(page.hits.map((hit) => hit.id), sparse ? [id] : ids);
      expect(requests, hasLength(21));
      final tap = VideoLoadObserver(
          isCurrent: () => true, onRetry: () {}, usePreparedMusic: true);
      for (final key in [id, if (!sparse) exact.first]) {
        final video = await api.getMusicVideo(key, loadObserver: tap);
        expect(video.playbackSourceId, isA<PreparedMusicSource>());
      }
      expect(requests, hasLength(21));
      await api.getMusicVideo(id, loadObserver: tap);
      expect(requests, hasLength(22));
      expect(requests.last.pathSegments.last, id);
    });
  }

  test('verified search expiry intersects its detail response', () async {
    responder = (request) async => request.url.path.endsWith('/search')
        ? rows(request, 'Search row', headers: {'cache-control': 'max-age=60'})
        : http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Verified',
              'genre': 'Music',
              'isListed': true,
            }),
            200,
            request: request,
            headers: {'cache-control': 'max-age=8', 'age': '2'});
    expect((await search(verify: true)).hits, hasLength(1));
    now = start.add(const Duration(seconds: 5));
    await search(verify: true);
    expect(previews.single.$2, const Duration(seconds: 1));
    now = start.add(const Duration(seconds: 11));
    previews.clear();
    await search(verify: true);
    expect(previews, isEmpty);
    expect(requests, hasLength(6));
  });

  test('a no-store dependency excludes its verified snapshot', () async {
    responder = (request) async => request.url.path.endsWith('/search')
        ? rows(request, 'Visible')
        : http.Response(
            jsonEncode({
              'videoId': id,
              'title': 'Verified',
              'genre': 'Music',
              'isListed': true,
            }),
            200,
            request: request,
            headers: {'cache-control': 'no-store'});
    expect((await search(verify: true)).hits, hasLength(1));
    await search(verify: true);
    expect(previews, isEmpty);
    expect(requests, hasLength(4));
  });

  test('cache does not copy playback URLs, grants or private result identities',
      () async {
    final original = MusicCatalogSearchPage(hits: [
      MusicCatalogSongHit(MusicTrack(
          videoId: id,
          title: 'Public',
          isListed: true,
          uploaderChannelUrl: 'https://www.youtube.com/@MusicArtist?token=mock',
          videoThumbnails: [
            ImageObject(null, '/vi/topicSong01/hqdefault.jpg', 100, 100),
            ImageObject(null, '/videoplayback?token=mock', 200, 200),
          ],
          playbackVideo: Video(videoId: id, adaptiveFormats: [
            AdaptiveFormat.fromJson({
              'itag': 140,
              'url': '/videoplayback?sig=mock',
              'type': 'audio/mp4'
            })
          ]))),
      const MusicCatalogSongHit(MusicTrack(
          videoId: 'topicSong02', title: 'Private', isListed: false)),
    ], rawKeys: const [
      'songs:topicSong01',
      'songs:topicSong02'
    ]);
    Future<MusicCatalogSearchPage> load() => api.musicPages.search(
        query: 'projection',
        type: MusicCatalogSearchType.songs,
        verifySongs: false,
        server: primary,
        checkCurrent: () async {},
        fetch: () async {
          await api.searchMusicPage('projection', SearchType.video, 1,
              server: primary, beforeRequest: () async {});
          return original;
        },
        onCached: (page, ttl) => previews.add((page, ttl)));
    await load();
    await load();
    final page = previews.single.$1;
    final projected = (page.hits.single as MusicCatalogSongHit).track;
    expect(projected.playbackVideo, isNull);
    expect(projected.watchSource, isNull);
    expect(projected.uploaderChannelUrl, '/@musicartist');
    expect(
        projected.videoThumbnails.single.url, '/vi/topicSong01/hqdefault.jpg');
    expect(page.rawKeys, ['songs:$id']);
  });

  test('scope changes and pauses prevent reuse', () async {
    await search();
    await db.saveSetting(SettingsValue(browsingCountry, 'FR'));
    await search();
    expect(previews, isEmpty);
    await db.setMusicHistoryRecordingPaused(true);
    await db.setMusicHistoryRecordingPaused(false);
    await search();
    expect(previews, isEmpty);
    await db.upsertServer(primary.copyWith(customHeaders: {'example': 'new'}));
    await search();
    expect(previews, isEmpty);
    final profile = await db.createProfile('Second');
    await db
        .forProfile(profile.id)
        .upsertServer(primary.copyWith(profileId: profile.id));
    await db.useProfile(profile.id);
    await search();
    expect(previews, isEmpty);
    expect(requests, hasLength(5));
  });

  test('a superseded refresh cannot replace newer catalog data', () async {
    final oldStarted = Completer<http.Request>();
    final oldReply = Completer<http.Response>();
    responder = (request) async {
      if (requests.length == 1) {
        oldStarted.complete(request);
        return oldReply.future;
      }
      return rows(request, 'New');
    };
    final old = search();
    final first = await oldStarted.future;
    await search();
    oldReply.complete(rows(first, 'Old'));
    await old;
    await search();
    final previous = previews.single.$1;
    expect((previous.hits.single as MusicCatalogSongHit).track.title, 'New');
  });

  test('delayed gateway proof neither delays live data nor needs its UI ticket',
      () async {
    await db.upsertServer(primary.copyWith(gatewayEnabled: true));
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('videre/gateway_sessions');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final afterStarted = Completer<void>();
    final afterProof = Completer<Map<String, Object?>>();
    const proof = {'enabled': true, 'needsSignIn': false, 'revision': 1};
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'resolve');
      expect((call.arguments as Map)['readOnly'], isTrue);
      if (++reads == 2) {
        afterStarted.complete();
        return afterProof.future;
      }
      return proof;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    var pending = true;
    Future<MusicCatalogSearchPage> load(
            void Function(MusicCatalogSearchPage, Duration) onCached) =>
        catalog.searchPageProgressively(
            'protected', MusicCatalogSearchType.songs, 1,
            isCurrent: () => pending, onProgress: (_) {}, onCached: onCached);
    final first = await load((_, __) => fail('no earlier page'));
    expect(first.hits, hasLength(1));
    pending = false;
    await afterStarted.future.timeout(const Duration(seconds: 1));
    afterProof.complete(proof);
    await Future<void>.delayed(Duration.zero);

    final network = Completer<http.Request>();
    final reply = Completer<http.Response>();
    responder = (request) async {
      network.complete(request);
      return reply.future;
    };
    pending = true;
    final preview = Completer<MusicCatalogSearchPage>();
    final reopened = load((page, _) => preview.complete(page));
    final secondRequest = await network.future;
    expect((await preview.future.timeout(const Duration(seconds: 1))).hits,
        hasLength(1));
    reply.complete(rows(secondRequest, 'Fresh'));
    await reopened;
    expect(requests, hasLength(2));
  });
}
