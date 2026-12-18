import 'dart:convert';

import 'package:clipious/globals.dart';
import 'package:clipious/music/models/music_alternate_upload.dart';
import 'package:clipious/music/models/music_version_origin.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/music_startup_priority.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _origin = 'https://music.example';
const _first = 'firstcopy01';
const _second = 'othercopy02';
const _third = 'thirdcopy03';
const _artist = 'UC0123456789012345678901';

Map<String, Object?> _audio(String id,
        {String title = 'Midnight (Official Audio)',
        String artist = 'Rivers',
        String channel = _artist}) =>
    {
      'type': 'video',
      'videoId': id,
      'title': title,
      'author': artist,
      'authorId': channel,
      'genre': 'Music',
      'lengthSeconds': 205,
      'adaptiveFormats': [
        {
          'type': 'audio/mp4',
          'itag': '140',
          'url': '$_origin/videoplayback?id=$id',
          'clen': '90',
          'lmt': '0',
          'projectionType': 'RECTANGULAR',
        },
      ],
    };

class _Unsupported extends MusicCatalogService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late InvidiousMusicCatalogService catalog;
  late Server server;
  late MockClient client;
  late Video song;
  final requests = <Uri>[];
  final rows = <Map<String, Object?>>[];
  final details = <String, Map<String, Object?>>{};
  var limited = false;
  var current = true;

  setUp(() async {
    db = await SembastSqfDb.createInMemory();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.upsertServer(const Server(url: _origin));
    server = await db.getCurrentlySelectedServer();
    song = Video(
        videoId: 'imported001',
        title: 'Midnight',
        musicMetadata: MusicMetadata(title: 'Midnight', artist: 'Rivers'));
    requests.clear();
    rows.clear();
    details.clear();
    limited = false;
    current = true;
    client = MockClient((request) async {
      final uri = request.url;
      requests.add(uri);
      expect(uri.origin, _origin);
      final search = uri.path == '/api/v1/search';
      if (!search && limited) {
        return http.Response('', 429,
            request: request, headers: {'retry-after': '80'});
      }
      final id = uri.pathSegments.last;
      final response = search
          ? rows
          : details[id] ?? rows.singleWhere((row) => row['videoId'] == id);
      return http.Response.bytes(utf8.encode(jsonEncode(response)), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    catalog = InvidiousMusicCatalogService(api: Service(httpClient: client));
  });

  tearDown(() async {
    client.close();
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    await db.close();
  });

  Future<MusicAlternateUploadResult> prepare([Video? original]) =>
      catalog.prepareSavedSong(original ?? song,
          expectedServer: server, isCurrent: () => current);

  test('thin import finds exact audio while a selected startup owns priority',
      () async {
    rows.addAll([
      _audio(_first, title: 'Midnight (Live)'),
      _audio(_second, title: 'Midnight', artist: 'Rivers - Topic'),
    ]);
    final budget = MusicStartupBudget();
    MusicStartupPriority.begin(catalog, budget);
    addTearDown(() => MusicStartupPriority.end(catalog, budget));
    final result = await MusicStartupPriority.runSelected(
        budget, () => budget.run(() => prepare()));
    expect(result.status, MusicAlternateUploadStatus.ready);
    expect(result.sameRecording, isTrue);
    expect(result.automatic?.videoId, _second);
    expect(result.automatic?.canRoutePublicly, isTrue);
    expect(result.automatic?.adaptiveFormats?.single.url,
        '$_origin/videoplayback?id=$_second');
    expect(result.remainingCandidates, isNull);
    expect(requests.map((r) => r.path),
        ['/api/v1/search', '/api/v1/videos/$_second']);
  });

  test('no covers, live takes, private uploads or manual choices', () async {
    rows.addAll([
      _audio(_first, title: 'Other - Midnight (Rivers Cover)', artist: 'Other'),
      _audio(_second, title: 'Midnight (Acoustic)'),
      {..._audio(_third), 'isListed': false},
      _audio('fanvideo001', title: 'Midnight', artist: 'Unknown'),
    ]);
    final result = await prepare(song.copyWith(isListed: true));
    expect(result.status, MusicAlternateUploadStatus.exhausted);
    expect(result.choices, isEmpty);
    expect(result.remainingCandidates?.hasNext, isTrue);
    expect(requests.where((uri) => uri.path.endsWith('/search')), hasLength(1));
  });

  test('only a later public failure can resume the first page for another take',
      () async {
    rows.addAll(
        [_audio(_first), _audio(_second, title: 'Midnight (Acoustic)')]);
    details[_first] = {..._audio(_first), 'adaptiveFormats': []};
    final result = await prepare(
        song.copyWith(author: 'Rivers', authorId: _artist, isListed: true));
    expect(result.status, MusicAlternateUploadStatus.exhausted);
    expect(requests.map((r) => r.path),
        ['/api/v1/search', '/api/v1/videos/$_first']);
    final cursor = result.remainingCandidates!;
    current = false;
    final fallback = await cursor.next(() => true);
    expect(fallback.automatic?.videoId, _second);
    expect(fallback.sameRecording, isFalse);
    expect(cursor.hasNext, isFalse);
    expect(requests.map((r) => r.path), [
      '/api/v1/search',
      '/api/v1/videos/$_first',
      '/api/v1/videos/$_second',
    ]);
  });

  test('a saved page cannot outlive the playback account', () async {
    rows.add(_audio(_second, title: 'Midnight (Acoustic)'));
    final result = await prepare(
        song.copyWith(author: 'Rivers', authorId: _artist, isListed: true));
    await db.upsertServer(const Server(url: 'https://other.example'));
    await db.useServer(
        (await db.getServers()).singleWhere((s) => s.url != _origin));
    expect((await result.remainingCandidates!.next(() => true)).status,
        MusicAlternateUploadStatus.cancelled);
    expect(requests, hasLength(1));
  });

  test('a cursor stays on the ranked page under its own admission', () async {
    rows.addAll([_audio(_first), _audio(_second), _audio(_third)]);
    details[_second] = {..._audio(_second), 'adaptiveFormats': []};
    final result = await prepare();
    expect(result.automatic?.videoId, _first);
    expect(requests, hasLength(2));
    current = false;
    final cursor = result.remainingCandidates!;
    final next = await cursor.next(() => true);
    expect(next.automatic?.videoId, _third);
    expect(next.sameRecording, isTrue);
    expect(next.remainingCandidates, isNull);
    expect(cursor.hasNext, isFalse);
    expect(requests.map((uri) => uri.path), [
      '/api/v1/search',
      '/api/v1/videos/$_first',
      '/api/v1/videos/$_second',
      '/api/v1/videos/$_third',
    ]);
  });

  test('the three-detail limit survives incomplete or mismatched responses',
      () async {
    rows.addAll([
      _audio(_first),
      _audio(_second),
      _audio(_third),
      _audio('fourthcopy4')
    ]);
    details[_first] = {..._audio(_first), 'lengthSeconds': null};
    details[_second] = {..._audio(_second), 'isListed': false};
    details[_third] = _audio(_third, title: 'Midnight (Remix)');
    final result = await prepare();
    expect(result.status, MusicAlternateUploadStatus.exhausted);
    expect(requests, hasLength(4));
    expect(result.remainingCandidates, isNull);
  });

  test('a blocked audio host cannot supply the saved track', () async {
    rows.add(_audio(_first));
    final response = _audio(_first);
    final stream = (response['adaptiveFormats'] as List).single as Map;
    stream['url'] = 'https://other.example/videoplayback?id=$_first';
    details[_first] = response;
    final result = await prepare(song.copyWith(isListed: true));
    expect(result.automatic, isNull);
    expect(result.remainingCandidates, isNull);
    expect(result.status, MusicAlternateUploadStatus.blockedOrigin);
    expect(requests, hasLength(2));
  });

  test('a failed original can still use a stronger played upload', () async {
    song = song.copyWith(
        author: 'Rivers - Topic',
        authorId: _artist,
        lengthSeconds: 205,
        isListed: true);
    rows.addAll([_audio(_first), _audio(_second), _audio(_third)]);
    final feedback =
        MusicRecommendationPlayability.forProfile(db, db.profileId);
    final route = BackendPlayback(server);
    feedback.recordPlayback(song, route, MusicPlayabilityOutcome.unavailable);
    feedback.recordPlayback(Video.fromJson(rows.first), route,
        MusicPlayabilityOutcome.decoderFailure);
    feedback.recordPlayback(
        Video.fromJson(rows.last), route, MusicPlayabilityOutcome.played);
    final result = await prepare();
    expect(result.automatic?.videoId, _third);
    expect(result.sameRecording, isTrue);
    expect(requests.last.pathSegments.last, _third);
    final next = await result.remainingCandidates!.next(() => true);
    expect(next.automatic?.videoId, _second);
    expect(next.remainingCandidates, isNull);
  });

  test('a missing original duration still respects played-copy evidence',
      () async {
    rows.addAll([_audio(_first), _audio(_second)]);
    MusicRecommendationPlayability.forProfile(db, db.profileId).recordPlayback(
        Video.fromJson(rows.last),
        BackendPlayback(server),
        MusicPlayabilityOutcome.played);
    final result = await prepare();
    expect(result.automatic?.videoId, _second);
    expect(requests, hasLength(2));
  });

  test('explicit selections, local sources and stale accounts stay untouched',
      () async {
    for (final entry in [
      song.copyWith(isListed: false),
      song.copyWith(downloadPlaybackOnly: true),
      song.copyWith(explicitMusicDownload: 'pinned'),
      song.copyWith(
          musicMetadata: song.musicMetadata!
              .withVersionOrigin(const MusicVersionOrigin.manual())),
    ]) {
      expect(
          (await prepare(entry)).status, MusicAlternateUploadStatus.exhausted);
    }
    expect(
        (await _Unsupported().prepareSavedSong(song,
                expectedServer: server, isCurrent: () => true))
            .status,
        MusicAlternateUploadStatus.exhausted);
    final wrong = await catalog.prepareSavedSong(song,
        expectedServer: const Server(url: 'https://other.example'),
        isCurrent: () => true);
    expect(wrong.status, MusicAlternateUploadStatus.cancelled);
    current = false;
    expect((await prepare()).status, MusicAlternateUploadStatus.cancelled);
    expect(requests, isEmpty);
  });

  test('a detail rate limit stops the page and suppresses another search',
      () async {
    rows.addAll([_audio(_first), _audio(_second)]);
    limited = true;
    expect((await prepare()).status, MusicAlternateUploadStatus.rateLimited);
    expect((await prepare()).status, MusicAlternateUploadStatus.rateLimited);
    expect(requests, hasLength(2));
  });
}
