import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auto_route/auto_route.dart';
import 'package:clipious/globals.dart' as globals;
import 'package:clipious/l10n/generated/app_localizations.dart';
import 'package:clipious/music/models/ranked_music_chart.dart';
import 'package:clipious/music/models/music_track.dart';
import 'package:clipious/music/services/music_catalog_service.dart';
import 'package:clipious/music/services/music_discovery_sources.dart';
import 'package:clipious/music/services/music_genre_recording.dart';
import 'package:clipious/music/services/music_recommendation_playability.dart';
import 'package:clipious/music/services/music_recording_matcher.dart';
import 'package:clipious/music/services/invidious_music_catalog_service.dart';
import 'package:clipious/music/services/music_chart_playback.dart';
import 'package:clipious/music/views/components/music_ranked_chart.dart';
import 'package:clipious/network/activity_instance_route.dart';
import 'package:clipious/network/direct_http_client.dart';
import 'package:clipious/network/http_request_cancellation.dart';
import 'package:clipious/network/network_proxy.dart';
import 'package:clipious/player/audio_playback_sources.dart';
import 'package:clipious/player/models/backend_playback.dart';
import 'package:clipious/player/models/music_playback_trace.dart';
import 'package:clipious/player/models/music_startup_budget.dart';
import 'package:clipious/player/models/playback_instance_fallback.dart';
import 'package:clipious/router.dart';
import 'package:clipious/settings/models/backend_selector.dart';
import 'package:clipious/service.dart';
import 'package:clipious/settings/models/db/server.dart';
import 'package:clipious/settings/models/errors/invidious_service_error.dart';
import 'package:clipious/utils/request_cookies.dart';
import 'package:clipious/utils/sembast_sqflite_database.dart';
import 'package:clipious/videos/models/adaptive_format.dart';
import 'package:clipious/videos/models/db/history_video_cache.dart';
import 'package:clipious/videos/models/music_metadata.dart';
import 'package:clipious/videos/models/video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' show ProgressiveAudioSource;

const _removed = 'leftthelist';
const _badMedia = 'invalidbody';
const _playable = 'workingcopy';
const _live = 'livedistrac';
const _title = 'Reference recording';
const _artist = 'Reference artist';
const _album = 'Debut album';

class _ChartRouter extends AppRouter {
  _ChartRouter() : super(hasServer: true);

  PageRouteInfo? pushed;
  @override
  Future<T?> push<T extends Object?>(PageRouteInfo route,
      {OnNavigationFailure? onFailure}) async {
    pushed = route;
    return null;
  }
}

Map<String, Object?> _row(String id) => {
      'type': 'video',
      'videoId': id,
      'title': id == _live ? '$_title (Live)' : _title,
      'author': '$_artist - Topic',
      'authorId': 'UC0123456789012345678901',
      'lengthSeconds': 212,
      'isListed': true,
    };

enum _ChartCase {
  playableCopy,
  disguisedSet,
  missingFormat,
  deletedCopies,
  oversized,
  unauthorized,
  rateLimited,
  mediaTemporary,
  metadataPartial,
  metadataEarly,
  metadataSibling,
  stalledSibling,
  metadataRateLimited,
  metadataRefused,
  metadataHtml,
  metadataRetryAfter,
  metadataUnknown,
  metadataScope,
  cover
}

class _ControlledChartCatalog extends MusicCatalogService {
  final searches = <String>[];
  final retries = <bool>[];
  final started = Completer<void>();
  final release = Completer<void>();
  var active = 0;
  var maximumActive = 0;
  bool cancelled = false;

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
      String query, bool Function() isCurrent,
      {required bool Function(MusicTrack) isPlausible,
      MusicChartSearchPage? listings,
      bool Function(MusicTrack)? isPreferred,
      required Comparator<MusicTrack> compare}) async {
    searches.add(query);
    retries.add(listings?.retry ?? false);
    active++;
    if (active > maximumActive) maximumActive = active;
    try {
      if (searches.length == 1) {
        started.complete();
        HttpRequestCancellation.current?.onCancel(() => cancelled = true);
        await release.future;
      }
      if (!isCurrent()) return [];
      final title = query.split(' by ')[0];
      return [
        MusicTrack(
            videoId: title == 'Selected' ? 'song0000001' : 'song0000002',
            title: title,
            artists: ['by Artist'],
            isArtTrack: true,
            isListed: true),
      ].where(isPlausible).toList();
    } finally {
      active--;
    }
  }
}

class _FirstPassCatalog extends MusicCatalogService {
  _FirstPassCatalog(this.listings, this.studio);

  final List<MusicTrack> listings;
  final MusicTrack studio;
  final inspected = <List<String>>[];

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
      String query, bool Function() isCurrent,
      {required bool Function(MusicTrack) isPlausible,
      MusicChartSearchPage? listings,
      bool Function(MusicTrack)? isPreferred,
      required Comparator<MusicTrack> compare}) async {
    final candidates = [...this.listings, if (query.endsWith(' Topic')) studio]
        .where(isPlausible)
        .toList()
      ..sort(compare);
    inspected.add(candidates.map((track) => track.videoId).toList());
    return candidates;
  }
}

class _ProbeBudgetCatalog extends MusicCatalogService {
  final admitted = <List<String>>[];
  int get queries => admitted.length;

  static MusicTrack copy(int query, int index) => MusicTrack(
        videoId:
            'probe${query.toString().padLeft(3, '0')}${index.toString().padLeft(3, '0')}',
        title: _title,
        artists: const [_artist],
        isArtTrack: true,
        isListed: true,
      );

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
      String query, bool Function() isCurrent,
      {required bool Function(MusicTrack) isPlausible,
      MusicChartSearchPage? listings,
      bool Function(MusicTrack)? isPreferred,
      required Comparator<MusicTrack> compare}) async {
    final tracks = [
      for (var index = 0; index < 6; index++) copy(queries + 1, index),
    ].where(isPlausible).toList();
    admitted.add([for (final track in tracks) track.videoId]);
    return tracks;
  }
}

class _StudioRemasterCatalog extends MusicCatalogService {
  final List<MusicTrack> tracks;
  int queries = 0;
  Object? error;

  _StudioRemasterCatalog(this.tracks);

  @override
  Future<List<MusicTrack>> searchRankedChartCandidates(
      String query, bool Function() isCurrent,
      {required bool Function(MusicTrack) isPlausible,
      MusicChartSearchPage? listings,
      bool Function(MusicTrack)? isPreferred,
      required Comparator<MusicTrack> compare}) async {
    queries++;
    if (error case final failure?) throw failure;
    return tracks.where(isPlausible).toList()..sort(compare);
  }
}

MusicTrack _remaster(
        {String title = 'Last Christmas (Remastered)',
        String artist = 'Wham!',
        String? album = 'Last Christmas',
        int? duration = 266}) =>
    MusicTrack(
        videoId: 'T0T9GyM28tg',
        title: title,
        artists: [artist],
        albumTitle: album,
        durationSeconds: duration,
        uploaderName: 'Wham! - Topic',
        isArtTrack: true,
        isListed: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<SembastSqfDb> openChartDatabase() async {
    final database = await SembastSqfDb.createInMemory();
    globals.db = database;
    addTearDown(database.close);
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    return database;
  }

  test('chart search uses only the song and primary performer', () {
    for (final (title, credit, query) in [
      ('VOGUE (feat. One & Two)', 'Lead,\u00a0One,\u00a0Two', 'VOGUE Lead'),
      ('VOGUE [ft. Three]', 'Lead & Three', 'VOGUE Lead'),
      ('VOGUE (with One)', 'Lead featuring One', 'VOGUE Lead'),
      ('VOGUE (feat. One) (Remix)', 'Lead, One', 'VOGUE (Remix) Lead'),
      ('Song (Live)', 'A&B', 'Song (Live) A&B'),
      ('Song', 'Lead & Guest, Second', 'Song Lead'),
      ('Song', 'Lead feat. Guest, Second', 'Song Lead'),
      ('Song', 'Lead × Guest', 'Song Lead'),
      ('Song', 'North & South,\u00a0Guest', 'Song North & South'),
      ('Song', 'Earth, Wind & Fire,\u00a0Guest', 'Song Earth, Wind & Fire'),
    ]) {
      final entry = MusicChartEntry(title: title, artist: credit, rank: 1);
      expect(musicChartCatalogQuery(entry), query, reason: credit);
      expect(entry.artist, credit);
      expect(entry.title, title);
    }
  });

  for (final (label, uploader) in [
    ('Lead - VOGUE (Official Audio) ft. One, Two', 'Lead'),
    ('VOGUE (feat. Someone Else)', 'Lead - Topic'),
    ('Lead - VOGUE (Official Lyric Video)', 'Lead'),
    ('Lead & One - VOGUE (Lyric Video)', 'Lead Official'),
    ('Lead - VOGUE [Official Visualizer]', 'Lead'),
    ('Lead - VOGUE (Official Video)', 'Lead and One'),
    ('Lead - VOGUE (Audio)', 'Lead'),
    ('Lead - VOGUE', 'Lead'),
  ]) {
    test('a verified chart ID reaches the player without a byte probe: $label',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final probes = <String>[];
      final policy = MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        probes.add(video.videoId);
        return null;
      });
      final row = {
        ..._row(_playable),
        'title': label,
        'author': uploader,
        'authorVerified': true,
        'lengthSeconds': 142,
      };
      final paths = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        paths.add(path == '/api/v1/search'
            ? request.url.queryParameters['q']!
            : path);
        final body = path == '/api/v1/search'
            ? [row]
            : {
                ...row,
                'genre': '',
                'adaptiveFormats': [
                  {
                    'url': 'https://charts.invalid/videoplayback/$_playable',
                    'itag': '140',
                    'type': 'audio/mp4',
                    'bitrate': '128000',
                  }
                ],
              };
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      addTearDown(api.clearSessionCaches);
      final catalog = InvidiousMusicCatalogService(api: api);
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      const apple = MusicChartEntry(
          title: 'VOGUE (feat. One & Two)', artist: 'Lead', rank: 5);
      const spotify = MusicChartEntry(
          title: 'VOGUE',
          artist: 'Lead,\u00a0Three',
          durationSeconds: 312,
          rank: 12);
      final result = await preparation.warm(apple, isCurrent: () => true);
      expect(result?.preferred?.videoId, _playable);
      final issued =
          await preparation.playbackCandidates(spotify, isCurrent: () => true);
      expect(issued.single.videoId, _playable);
      expect(issued.single.adaptiveFormats, anyOf(isNull, isEmpty));
      expect(policy.isKnownPlayable(issued.single), isFalse);
      final route = await ActivityInstanceRoute.resolve(
          database, InstanceActivity.music,
          publicContent: true, allowSharedBackups: false);
      final resolved = await MusicPlaybackTrace.withRole(
          MusicRequestRole.selected,
          () => api.getActivityVideo(issued.single.videoId, route,
              loadObserver: VideoLoadObserver(
                  isCurrent: () => true,
                  onRetry: () => fail('Prepared details should need no retry'),
                  usePreparedMusic: true,
                  useRecentMusic: issued.single.musicMetadata != null)));
      expect(resolved.playbackSourceId, isA<PreparedMusicSource>());
      expect(resolved.adaptiveFormats?.single.itag, '140');
      expect(probes, isEmpty);
      expect(paths, ['VOGUE Lead', '/api/v1/videos/$_playable']);
    });
  }

  for (final (scenario, tapFirst) in [
    for (final scenario in [
      'official audio',
      'hold then tap',
      'verified topic',
      'warm official audio',
      'Music genre',
      'missing DASH',
      'Sports genre',
      'plain upload',
      'reaction',
      'wrong title',
      'wrong artist',
      'unverified publisher',
      'invalid channel',
      'not listed',
      'upcoming',
    ])
      (scenario, false),
    ('Music genre', true),
    ('missing DASH', true),
    ('unverified publisher', true),
  ]) {
    final label = tapFirst ? 'tap then hold, $scenario' : scenario;
    test('chart menu with incomplete Invidious details: $label', () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final probes = <String>[];
      final proof = MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        probes.add(video.videoId);
        return null;
      });
      const entry =
          MusicChartEntry(title: 'First song', artist: 'Lead', rank: 5);
      final topic = scenario == 'verified topic';
      final listing = {
        ..._row(_playable),
        'title': topic ? entry.title : 'Lead - First song (Official Audio)',
        'author': topic ? 'Lead - Topic' : 'Lead',
        'authorVerified': true,
      };
      final details = {
        ...listing,
        'genre': switch (scenario) {
          'Music genre' => 'Music',
          'Sports genre' => 'Sports',
          _ => '',
        },
        'lengthSeconds': 0,
        'formatStreams': [],
        'adaptiveFormats': [],
        if (scenario != 'missing DASH')
          'dashUrl': '${server.url}/api/manifest/dash/id/$_playable',
        if (scenario == 'plain upload') 'title': 'Lead - First song',
        if (scenario == 'reaction')
          'title': 'Lead - First song (Official Audio) Reaction',
        if (scenario == 'wrong title')
          'title': 'Lead - Next song (Official Audio)',
        if (scenario == 'wrong artist') 'author': 'Another performer',
        if (scenario == 'unverified publisher') 'authorVerified': false,
        if (scenario == 'invalid channel') 'authorId': 'not-a-channel',
        if (scenario == 'not listed') 'isListed': false,
        if (scenario == 'upcoming') 'isUpcoming': true,
      };
      final paths = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        paths.add(path);
        final body = path == '/api/v1/search' ? [listing] : details;
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      addTearDown(api.clearSessionCaches);
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, InvidiousMusicCatalogService(api: api));
      if (scenario == 'warm official audio') {
        final warm = await preparation.warm(entry, isCurrent: () => true);
        expect(warm?.preferred, isNull);
      }
      if (tapFirst) {
        final tap = await preparation.prepare(entry, isCurrent: () => true);
        expect(tap?.preferred, isNull);
        expect(tap?.directRecordingIds, isEmpty);
        expect(
            await preparation.playbackCandidates(entry, isCurrent: () => true),
            isEmpty);
      }
      final result = await preparation.prepare(entry,
          isCurrent: () => true,
          forMenu: true,
          retry: tapFirst &&
              preparation.resultFor(entry)?.routeUnavailable == true);
      expect(paths, contains('/api/v1/videos/$_playable'));
      expect(result?.preferred, isNull);
      expect(result?.directRecordingIds, isEmpty);
      final admitted = const {
        'official audio',
        'hold then tap',
        'verified topic',
        'warm official audio',
        'Music genre',
        'missing DASH',
      }.contains(scenario);
      if (admitted) {
        final recording = result!.menuRecording;
        expect(recording?.videoId, _playable);
        expect(recording?.canRoutePublicly, isTrue);
        expect(recording?.musicMetadata, isNotNull);
        expect(proof.isKnownPlayable(recording!), isFalse);
        expect(preparation.allowsSongMenu(recording), isTrue);
        expect(result.equivalents, isEmpty);
        if (scenario != 'hold then tap') {
          expect(
              await preparation.playbackCandidates(entry,
                  isCurrent: () => true),
              isEmpty);
        }
      } else {
        expect(result?.menuRecording, isNull);
      }
      if (scenario == 'hold then tap') {
        final beforeTap = paths.length;
        details['lengthSeconds'] = 212;
        details['adaptiveFormats'] = [
          {
            'url': '${server.url}/videoplayback/$_playable',
            'itag': '140',
            'type': 'audio/mp4',
            'bitrate': '128000',
          }
        ];
        final tap = await preparation.prepare(entry, isCurrent: () => true);
        expect(paths.skip(beforeTap), contains('/api/v1/videos/$_playable'));
        expect(tap?.preferred?.videoId, _playable);
        expect(tap?.directRecordingIds, {_playable});
        final candidates =
            await preparation.playbackCandidates(entry, isCurrent: () => true);
        expect(candidates.single.videoId, _playable);
      }
      expect(probes, isEmpty);
      expect(paths.toSet(), {'/api/v1/search', '/api/v1/videos/$_playable'});
    });
  }

  testWidgets(
      'chart menu with incomplete Invidious details: does not wait for a stalled peer',
      (tester) async {
    final database = (await tester.runAsync(openChartDatabase))!;
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await tester.runAsync(() => database.upsertServer(server));
    MusicChartPreparation.installClockForTesting(
        database, tester.binding.clock.now);
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database, primary: server,
        preflight: (candidate, _, __) async {
      probes.add(candidate.videoId);
      return null;
    });
    const entry = MusicChartEntry(title: 'First song', artist: 'Lead', rank: 5);
    Map<String, Object?> listing(String id) => {
          ..._row(id),
          'title': 'Lead - First song (Official Audio)',
          'author': 'Lead',
          'authorVerified': true,
        };
    final details = <String>[];
    final first = Completer<void>();
    final slow = Completer<void>();
    final client = MockClient((request) async {
      final id = request.url.pathSegments.last;
      final Object body;
      if (id == 'search') {
        body = [listing(_playable), listing(_badMedia)];
      } else {
        details.add(id);
        await (id == _playable ? first : slow).future;
        body = {
          ...listing(id),
          'genre': '',
          'lengthSeconds': 0,
          'adaptiveFormats': [],
          'formatStreams': [],
          'dashUrl': '${server.url}/api/manifest/dash/id/$id',
        };
      }
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final preparation = MusicChartPreparation.forProfile(
        database, database.profileId, InvidiousMusicCatalogService(api: api));
    MusicChartPreparationResult? result;
    final pending = preparation
        .prepare(entry, isCurrent: () => true, forMenu: true)
        .then((value) => result = value);
    await tester.pump();
    first.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));
    final beforePeer = result;
    slow.complete();
    await tester.pump();
    api.clearSessionCaches();
    expect(details, unorderedEquals([_playable, _badMedia]));
    expect(beforePeer?.menuRecording?.videoId, _playable);
    expect(beforePeer?.preferred, isNull);
    expect(beforePeer?.directRecordingIds, isEmpty);
    expect(await pending, same(beforePeer));
    expect(probes, isEmpty);
  });

  for (final mode in [
    'recovers',
    'still empty',
    'another song',
    'unverified',
    'another artist',
    'warm',
    'refusal',
    'other match',
    'two incomplete',
    'three incomplete',
  ]) {
    test('one selected recheck of an incomplete official upload: $mode',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      MusicRecommendationPlayability.installForTesting(database,
          primary: server,
          preflight: (_, __, ___) async => fail('Do not probe empty metadata'));
      const entry = MusicChartEntry(
          title: "Choosin' Texas", artist: 'Ella Langley', rank: 1);
      Map<String, Object?> listing(String id) => {
            ..._row(id),
            'title': "Ella Langley - Choosin' Texas (Official Lyric Video)",
            'author': 'Ella Langley',
            'authorVerified': true,
          };
      final details = <String>[];
      final queries = <String>[];
      final client = MockClient((request) async {
        final id = request.url.pathSegments.last;
        final Object body;
        if (id == 'search') {
          final q = request.url.queryParameters['q']!;
          queries.add(q);
          body = [
            listing(_playable),
            if (mode == 'other match' || mode.endsWith(' incomplete'))
              listing(_badMedia),
            if (mode == 'three incomplete') listing(_removed),
          ];
        } else {
          final refreshed = details.contains(id) ||
              (mode == 'other match' && id == _badMedia);
          details.add(id);
          if (mode == 'refusal' && refreshed) {
            return http.Response('', 429,
                request: request, headers: {'retry-after': '60'});
          }
          body = {
            ...listing(id),
            if (mode == 'another artist') 'author': 'Unrelated publisher',
            if (mode == 'unverified') 'authorVerified': false,
            if (!refreshed || mode == 'still empty') ...{
              'genre': '',
              'lengthSeconds': 0,
              'adaptiveFormats': [],
              'formatStreams': [],
              'dashUrl': '${server.url}/api/manifest/dash/id/$id',
            } else ...{
              'genre': 'Music',
              if (mode == 'another song')
                'title': 'Ella Langley - Another Song (Official Video)',
              'adaptiveFormats': [
                {
                  'url': '${server.url}/videoplayback/$id',
                  'itag': '140',
                  'type': 'audio/mp4',
                  'bitrate': '128000',
                }
              ],
            },
          };
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, InvidiousMusicCatalogService(api: api));
      final result = await (mode == 'warm'
          ? preparation.warm(entry, isCurrent: () => true)!
          : preparation.prepare(entry, isCurrent: () => true));
      if (mode.endsWith(' incomplete')) {
        expect(details, hasLength(3));
        expect(
            details.toSet(),
            mode == 'two incomplete'
                ? {_playable, _badMedia}
                : {_playable, _badMedia, _removed});
        expect(queries, hasLength(1));
        expect(result?.incompleteMetadata, mode == 'three incomplete');
      } else {
        final once = const {
          'unverified',
          'another artist',
          'warm',
          'other match'
        }.contains(mode);
        expect(details.where((id) => id == _playable), hasLength(once ? 1 : 2));
      }
      final expected = switch (mode) {
        'recovers' => _playable,
        'other match' => _badMedia,
        'two incomplete' => details.last,
        _ => null,
      };
      expect(result?.preferred?.videoId, expected);
      expect(
          result?.directRecordingIds, expected == null ? isEmpty : {expected});
      if (expected != null || mode == 'refusal') expect(queries, hasLength(1));
      if (mode == 'refusal') expect(result?.instanceUnavailable, isTrue);
      api.clearSessionCaches();
    });
  }

  for (final mode in [
    'incomplete',
    'slow first',
    'slow second',
    'empty alternate',
    'retry tap',
    'disabled',
    'no retries',
    'revoked',
    'cooldown',
  ]) {
    testWidgets('selected chart backend recovery: $mode', (tester) async {
      final database = (await tester.runAsync(openChartDatabase))!;
      final selector = BackendSelector(
          'COMPANION_ID',
          const [
            BackendOption('1', 'First'),
            BackendOption('2', 'Second'),
          ],
          automaticFallback: mode != 'disabled');
      final account = selector.withSelection(
          Server(
              url: 'https://charts.invalid',
              inUse: true,
              backendSelector: selector),
          '1');
      await tester.runAsync(() async {
        await database.upsertServer(account);
        await database.useServer(account);
        if (mode == 'no retries') {
          await PlaybackInstanceFallback.saveBackendRetries(database, 0);
        }
      });
      MusicChartPreparation.installClockForTesting(
          database, tester.binding.clock.now);
      MusicRecommendationPlayability.installForTesting(database,
          primary: account,
          preflight: (_, __, ___) async =>
              fail('Do not probe an incomplete listing'));
      const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
      Map<String, Object?> listed(String id) => {
            ..._row(id),
            'authorVerified': true,
            'author': _artist,
            'title': '$_artist - $_title (Official Video)'
          };
      final backends = <String?>[];
      final origins = <String>{};
      final queries = <String>[];
      final stall = Completer<void>();
      var active = true;
      final client = MockClient((request) async {
        origins.add(request.url.origin);
        final id = request.url.pathSegments.last;
        final Object body;
        if (id == 'search') {
          final q = request.url.queryParameters['q']!;
          queries.add(q);
          body = [
            listed(q.endsWith(' Topic') && mode == 'slow second'
                ? _badMedia
                : _playable)
          ];
        } else {
          final backend = requestCookieValue(request.headers, 'COMPANION_ID');
          backends.add(backend);
          if (mode == 'cooldown') {
            return http.Response('', 429,
                request: request, headers: {'retry-after': '60'});
          }
          if (mode == 'revoked') active = false;
          if ((mode == 'slow first' || mode == 'empty alternate') &&
                  backends.length == 1 ||
              mode == 'slow second' && backends.length == 2) {
            await stall.future;
          }
          final full =
              backend == '2' && mode != 'empty alternate' || id == _badMedia;
          body = {
            ...listed(id),
            if (!full) ...{
              'lengthSeconds': 0,
              'genre': '',
              'formatStreams': [],
              'adaptiveFormats': [],
              'dashUrl': '${account.url}/api/manifest/dash/id/$id',
            } else ...{
              'genre': 'Music',
              'adaptiveFormats': [
                {
                  'url': '${account.url}/videoplayback/$id',
                  'itag': '140',
                  'type': 'audio/mp4',
                  'bitrate': '128000',
                }
              ],
            }
          };
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      final prep = MusicChartPreparation.forProfile(
          database, database.profileId, InvidiousMusicCatalogService(api: api));
      final loading = prep.prepare(entry,
          isCurrent: () => active, retry: mode == 'retry tap');
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      final withinBudget = List.of(backends);
      await tester.pump(const Duration(seconds: 4));
      stall.complete();
      await tester.pump();
      final result = await loading;
      expect(origins, {account.url});
      expect(
          selector.selectedValue(database.getAccount(account.accountId)!), '1');
      if (mode == 'revoked' || mode == 'cooldown') {
        expect(backends, ['1']);
        expect(queries, hasLength(1));
        if (mode == 'revoked') expect(result, isNull);
        if (mode == 'cooldown') expect(result?.instanceUnavailable, isTrue);
      } else if (mode == 'empty alternate') {
        expect(backends, ['1', '2']);
        expect(result?.preferred, isNull);
      } else if (mode == 'disabled' || mode == 'no retries') {
        expect(backends, everyElement('1'));
        expect(result?.preferred, isNull);
      } else {
        final topic = mode == 'slow second';
        expect(withinBudget, ['1', '2', if (topic) '1']);
        expect(result?.preferred?.videoId, topic ? _badMedia : _playable);
        expect(queries, hasLength(topic ? 2 : 1));
        if (!topic) {
          expect(api.preparedChartRecording(_playable, account), isNull);
        }
      }
      api.clearSessionCaches();
    });
  }

  for (final mode in [
    'three missing',
    'faster alternate',
    'paused timing',
    'second alternate',
    'delayed alternate',
    'stalled alternate',
    'all empty',
    'mixed batch',
    'slow peer',
    'late empty peer',
    'expired peers',
    'late primary',
    'primary wins race',
    'late refusal',
    'backup unavailable',
    'backup refusal',
    'late tap',
    'very late tap',
    'slow warm',
    'history',
    'only backend',
    'bad peer',
    'lost tap',
    'warm only',
    'disabled',
    'retry limit',
    'refusal',
    'revoked',
    'wrong title',
    'wrong artist',
    'unlisted',
    'unverified',
  ]) {
    testWidgets('selected chart recovers incomplete batch: $mode',
        (tester) async {
      final database = (await tester.runAsync(openChartDatabase))!;
      final selector = BackendSelector(
          'COMPANION_ID',
          [
            const BackendOption('1', 'First'),
            if (mode != 'only backend') ...const [
              BackendOption('2', 'Second'),
              BackendOption('3', 'Third'),
            ]
          ],
          automaticFallback: mode != 'disabled');
      final account = selector.withSelection(
          Server(
              url: 'https://charts.invalid',
              inUse: true,
              backendSelector: selector),
          '1');
      await tester.runAsync(() async {
        await database.upsertServer(account);
        await database.useServer(account);
        await PlaybackInstanceFallback.saveBackendRetries(
            database, mode == 'retry limit' ? 1 : 2);
      });
      MusicChartPreparation.installClockForTesting(
          database, tester.binding.clock.now);
      final proof = MusicRecommendationPlayability.installForTesting(database,
          primary: account,
          preflight: (_, __, ___) async => fail('Never probe a listing'));
      const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
      Map<String, Object?> listing(String id) => {
            ..._row(id),
            'author': _artist,
            'authorVerified': mode != 'unverified',
            'title': '$_artist - $_title (Official Audio)',
          };
      if (mode == 'bad peer') {
        final failed = Video.fromJson(listing(_badMedia));
        proof.recordPlayback(failed, BackendPlayback(account),
            MusicPlayabilityOutcome.unavailable);
        expect(proof.isKnownUnplayable(failed), isTrue);
      }
      final delayedPeer = const {
        'only backend',
        'late primary',
        'primary wins race',
        'late refusal',
        'backup unavailable',
        'backup refusal'
      }.contains(mode);
      final primaryWon = mode == 'primary wins race' || mode == 'late refusal';
      final refused = mode == 'refusal' ||
          mode == 'backup refusal' ||
          mode == 'late refusal';
      final promoted = mode == 'late tap' || mode == 'very late tap';
      final earlyWarm = promoted || mode == 'slow warm';
      if (mode == 'history') {
        final played = HistoryVideoCache(
            _playable, _title, '$_artist - Topic', '',
            lengthSeconds: 212,
            musicMetadata: const MusicMetadata(
                title: _title, artist: _artist, isArtTrack: true))
          ..rememberPlaybackSource(Video.fromJson(_row(_playable)),
              profileId: database.profileId);
        await tester.runAsync(
            () => database.beginMusicListening(_playable)!.record(played));
      }
      final requests = <(String?, String)>[];
      final visitedOrigins = <String>{};
      final queries = <String?>[];
      var current = true;
      final stalled = Completer<void>();
      final client = MockClient((request) async {
        visitedOrigins.add(request.url.origin);
        final id = request.url.pathSegments.last;
        final Object body;
        if (id == 'search') {
          queries.add(request.url.queryParameters['q']);
          body = [
            listing(_playable),
            if (mode != 'history') ...[listing(_badMedia), listing(_removed)],
            if (mode == 'bad peer') listing('moremissing')
          ];
        } else {
          final backend = requestCookieValue(request.headers, 'COMPANION_ID');
          requests.add((backend, id));
          if (mode == 'late empty peer' || mode == 'expired peers') {
            if (backend == '1' && id == _playable) {
              await Future<void>.delayed(const Duration(seconds: 5));
            } else if (backend == '1' || mode == 'expired peers') {
              await stalled.future;
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 1500));
            }
          }
          if (backend == '1' &&
              (mode == 'slow peer' || earlyWarm) &&
              id != _playable) {
            await stalled.future;
          }
          if (backend == '2' && mode == 'backup unavailable') {
            return http.Response(
                jsonEncode({
                  'error':
                      'This backend is still starting and not yet available. Please wait for a short time or use another backend.'
                }),
                500,
                request: request,
                headers: {'content-type': 'application/json'});
          }
          if (backend == '2' && primaryWon) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
          if (backend == '2' && refused) {
            return http.Response('', 429,
                request: request, headers: {'retry-after': '60'});
          }
          if (backend == '2' && (mode == 'revoked' || mode == 'lost tap')) {
            current = false;
          }
          if (backend == '1' && delayedPeer && id == _badMedia) {
            await Future<void>.delayed(Duration(seconds: primaryWon ? 1 : 6));
          }
          if (backend == '1' && primaryWon && id == _removed) {
            await stalled.future;
          }
          if (backend == '2' && mode == 'delayed alternate') {
            await Future<void>.delayed(const Duration(seconds: 3));
          }
          if (backend == '2' && mode == 'stalled alternate') {
            await stalled.future;
          }
          final unrelated = mode == 'mixed batch' && id == _badMedia;
          final usablePeer =
              id == _badMedia && (delayedPeer || mode == 'bad peer');
          final incomplete = backend == '1' && !unrelated && !usablePeer ||
              mode == 'all empty' ||
              mode == 'late primary' && backend != '1' ||
              backend == '2' &&
                  const {
                    'second alternate',
                    'primary wins race',
                    'retry limit',
                    'revoked',
                    'lost tap'
                  }.contains(mode);
          body = {
            ...listing(id),
            if (incomplete) ...{
              'lengthSeconds': 0,
              'genre': '',
              'formatStreams': [],
              'adaptiveFormats': [],
              'dashUrl': '${account.url}/api/manifest/dash/id/$id',
            } else ...{
              if (mode == 'wrong title' || unrelated)
                'title': '$_artist - Different song (Official Audio)',
              if (mode == 'wrong artist') 'author': 'Impostor',
              if (mode == 'unlisted') 'isListed': false,
              'genre': 'Music',
              'adaptiveFormats': [
                {
                  'url': '${account.url}/videoplayback/$id',
                  'itag': '140',
                  'type': 'audio/mp4',
                  'bitrate': '128000'
                },
              ],
            },
          };
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      final api = Service(httpClient: client);
      if (mode == 'faster alternate' || mode == 'paused timing') {
        for (var sample = 0; sample < 3; sample++) {
          final primary = BackendPlayback(account,
              health: api.backendHealth,
              reliabilityOwner: database,
              metadataActivity: InstanceActivity.music,
              backendRetries: 2);
          final first = primary.next()!;
          final second = first.next()!;
          for (final attempt in [first, second]) {
            attempt.recordSuccess(
                metadataLatency: Duration(
                    milliseconds: attempt.label == 'Third' ? 300 : 1200));
          }
        }
        if (mode == 'paused timing') {
          await tester
              .runAsync(() => database.setMusicHistoryRecordingPaused(true));
        }
      }
      final prep = MusicChartPreparation.forProfile(
          database, database.profileId, InvidiousMusicCatalogService(api: api));
      final loading = mode == 'warm only' || earlyWarm
          ? prep.warm(entry, isCurrent: () => current)!
          : prep.prepare(entry, isCurrent: () => current);
      if (mode == 'lost tap') {
        expect(prep.warm(entry, isCurrent: () => true), isNotNull);
      }
      await tester.pump();
      final join = mode == 'very late tap' ? 6 : 1;
      await tester.pump(Duration(seconds: join));
      final selected =
          promoted ? prep.prepare(entry, isCurrent: () => current) : loading;
      await tester.pump(Duration(seconds: 7 - join));
      final early = List.of(requests);
      await tester.pump(const Duration(seconds: 3));
      stalled.complete();
      await tester.pump();
      final result = await selected;
      expect(queries, [musicChartCatalogQuery(entry)]);
      expect(visitedOrigins, {account.url});
      final original = requests.where((r) => r.$1 == '1').toList();
      if (mode == 'history') {
        expect(original, [('1', _playable), ('1', _playable)]);
      } else {
        expect(original.map((r) => r.$2).toSet().length, original.length);
        expect(original, hasLength(mode == 'bad peer' ? 4 : 3));
      }
      final recovery = requests.where((r) => r.$1 != '1').toList();
      final canRecover = !const {
        'disabled',
        'only backend',
        'warm only',
        'slow warm',
        'unverified'
      }.contains(mode);
      expect(recovery.map((r) => r.$1), [
        if (canRecover) mode == 'faster alternate' ? '3' : '2',
        if (const {
          'second alternate',
          'stalled alternate',
          'expired peers',
          'all empty',
          'late primary'
        }.contains(mode))
          '3'
      ]);
      if (canRecover) {
        if (mode == 'expired peers') {
          expect(result?.incompleteMetadata, isTrue);
          expect(result?.recordingUnavailable, isTrue);
          expect(result?.instanceUnavailable, isFalse);
          expect(early, contains(('2', _playable)));
        } else {
          expect(early, containsAll(recovery));
        }
        expect(recovery.map((r) => r.$2).toSet(), {_playable});
      }
      expect(
          selector.selectedValue(database.getAccount(account.accountId)!), '1');
      expect(api.preparedChartRecording(_playable, account), isNull);
      if (const {
        'three missing',
        'faster alternate',
        'paused timing',
        'second alternate',
        'slow peer',
        'late empty peer',
        'late primary',
        'primary wins race',
        'backup unavailable',
        'late tap',
        'very late tap',
        'history',
        'only backend',
        'bad peer',
        'delayed alternate',
        'stalled alternate',
        'mixed batch'
      }.contains(mode)) {
        final expected = delayedPeer ? _badMedia : _playable;
        expect(result?.preferred?.videoId, expected);
        expect(result?.directRecordingIds, {expected});
        expect(result?.incompleteMetadata, isFalse);
        expect(
            (await prep.playbackCandidates(entry, isCurrent: () => current))
                .single
                .videoId,
            expected);
      } else {
        expect(result?.preferred, isNull);
        if (refused) expect(result?.instanceUnavailable, isTrue);
        if (mode == 'revoked' || mode == 'lost tap') expect(result, isNull);
        if (mode == 'retry limit' || mode == 'all empty') {
          expect(result?.incompleteMetadata, isTrue);
        }
      }
      api.clearSessionCaches();
    });
  }

  testWidgets('a late verified chart upload survives a stalled second choice',
      (tester) async {
    const server = Server(url: 'https://charts.invalid', inUse: true);
    final database = (await tester.runAsync(openChartDatabase))!;
    await tester.runAsync(() => database.upsertServer(server));
    MusicChartPreparation.installClockForTesting(
        database, tester.binding.clock.now);
    MusicRecommendationPlayability.installForTesting(database,
        primary: server,
        preflight: (_, __, ___) async => fail('No audio probe needed'));
    const entry = MusicChartEntry(
        title: "Choosin' Texas", artist: 'Ella Langley', rank: 1);
    final video = {
      ..._row(_playable),
      'title': "Ella Langley - Choosin' Texas (Official Video)",
      'author': 'EllaLangleyVEVO',
      'authorVerified': true,
      'lengthSeconds': 422,
    };
    final studio = {
      ..._row(_badMedia),
      'title': entry.title,
      'author': 'Ella Langley - Topic',
      'authorVerified': true,
    };
    final slow = Completer<void>();
    final first = Completer<void>();
    final details = <String>[];
    final client = MockClient((request) async {
      final id = request.url.pathSegments.last;
      final Object body;
      if (id == 'search') {
        body = [studio, video];
      } else {
        details.add(id);
        await (id == _playable ? first : slow).future;
        body = {
          ...(id == _playable ? video : studio),
          'genre': 'Music',
          'adaptiveFormats': [
            {
              'url': 'https://charts.invalid/videoplayback/$id',
              'itag': '140',
              'type': 'audio/mp4',
              'bitrate': '128000'
            }
          ],
        };
      }
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    final preparation = MusicChartPreparation.forProfile(
        database, database.profileId, InvidiousMusicCatalogService(api: api));
    final pending = preparation.prepare(entry, isCurrent: () => true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 9400));
    first.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    slow.complete();
    await tester.pump();
    api.clearSessionCaches();
    expect(details, unorderedEquals([_playable, _badMedia]));
    final result = await pending;
    expect(result?.preferred?.videoId, _playable);
    expect(result?.directRecordingIds, {_playable});
    expect(result?.recordingUnavailable, isFalse);
  });

  for (final condition in [
    'official',
    'official video',
    'unverified',
    'unrelated',
    'reaction',
    'sports',
    'empty'
  ]) {
    test('ranked artist video categorized as People & Blogs: $condition',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (_, __, ___) async => null);
      final listed = {
        ..._row(_playable),
        'title': condition == 'official video'
            ? 'Alex Warren - Ordinary (Official Video)'
            : 'Alex Warren - Ordinary (Official Lyric Video)',
        'author': 'Alex Warren',
        'authorVerified': condition != 'unverified',
      };
      final client = MockClient((request) async {
        final Object body = request.url.path == '/api/v1/search'
            ? [listed]
            : {
                ...listed,
                if (condition == 'unrelated')
                  'author': 'Unaffiliated publisher',
                if (condition == 'reaction')
                  'title':
                      'Alex Warren - Ordinary (Official Lyric Video) reaction',
                'genre': condition == 'sports' ? 'Sports' : 'People & Blogs',
                'adaptiveFormats': [
                  if (condition != 'empty')
                    {
                      'url': 'https://charts.invalid/videoplayback/$_playable',
                      'itag': '140',
                      'type': 'audio/mp4',
                      'bitrate': '128000',
                    }
                ]
              };
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            request: request, headers: {'content-type': 'application/json'});
      });
      addTearDown(client.close);
      final preparation = MusicChartPreparation.forProfile(
          database,
          database.profileId,
          InvidiousMusicCatalogService(api: Service(httpClient: client)));
      const entry =
          MusicChartEntry(title: 'Ordinary', artist: 'Alex Warren', rank: 2);
      final result = await preparation.prepare(entry, isCurrent: () => true);
      final ownRelease =
          condition == 'official' || condition == 'official video';
      expect(result?.preferred?.videoId, ownRelease ? _playable : null);
      expect(result?.directRecordingIds, ownRelease ? {_playable} : isEmpty);
    });
  }

  for (final condition in [
    'verified joint upload',
    'different channel ID',
    'unverified joint upload',
    'not credited first',
    'changed owner',
    'wrong recording',
    'remix',
    'non-music',
    'unlisted',
    'paid',
    'unknown media',
    'untrusted media',
  ]) {
    test('chart recording admission checks the full response: $condition',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final checked = <String>[];
      MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        checked.add(video.videoId);
        return null;
      });
      final listing = {
        ..._row(_playable),
        'title': 'Lead - $_title (feat. Guest) (Official Audio)',
        'author': condition == 'not credited first'
            ? 'Guest and Lead'
            : 'Lead and Guest',
        'authorId': condition == 'different channel ID'
            ? 'UC9876543210987654321098'
            : '',
        'authorVerified': condition != 'unverified joint upload',
      };
      final client = MockClient((request) async {
        final full = {
          ...listing,
          'authorId': 'UC0123456789012345678901',
          'author': condition == 'changed owner' ? 'Another' : 'LeadVEVO',
          'authorVerified': false,
          if (condition == 'wrong recording') 'title': 'Lead - Different',
          if (condition == 'remix') 'title': 'Lead - $_title (Remix)',
          'isListed': condition != 'unlisted',
          'paid': condition == 'paid',
          'genre': condition == 'non-music' ? 'Sports' : '',
          'adaptiveFormats': [
            if (condition != 'unknown media')
              {
                'url': condition == 'untrusted media'
                    ? 'https://unrelated.invalid/videoplayback/$_playable'
                    : 'https://charts.invalid/videoplayback/$_playable',
                'itag': '140',
                'type': 'audio/mp4',
                'bitrate': '128000',
              }
          ],
        };
        final Object body =
            request.url.path == '/api/v1/search' ? [listing] : full;
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(client.close);
      final preparation = MusicChartPreparation.forProfile(
          database,
          database.profileId,
          InvidiousMusicCatalogService(api: Service(httpClient: client)));
      const entry =
          MusicChartEntry(title: _title, artist: 'Lead & Other', rank: 1);
      final songs =
          await preparation.playbackCandidates(entry, isCurrent: () => true);
      if (condition == 'verified joint upload') {
        expect(songs.single.videoId, _playable);
        expect(checked, isEmpty);
      } else {
        expect(songs, isEmpty);
        if (condition == 'unknown media' || condition == 'untrusted media') {
          expect(checked, [_playable]);
        } else {
          expect(checked, isEmpty);
        }
      }
    });
  }

  test('chart titles can hide the last letter of an already masked word', () {
    bool matches(String title, String expected) => matchesMusicRecording(
        MusicTrack(
          videoId: _playable,
          title: 'Lead - $title (Official Audio)',
          artists: const ['Lead'],
          uploaderName: 'Lead',
          verifiedRecordingPublisher: true,
          isListed: true,
        ),
        title: expected,
        artist: 'Lead',
        rankedChart: true);
    expect(matches('A T****', 'A T***e'), isTrue);
    expect(matches('A T***e', 'A T****'), isTrue);
    expect(matches('A T***e', 'A T***s'), isFalse);
    expect(matches('A T****', 'A T***'), isFalse);
    expect(matches('A T****', 'A B***e'), isFalse);
    expect(matches('A T**** (Live)', 'A T***e'), isFalse);
    expect(matches('A T****', 'A Title'), isFalse);
  });

  test('ranked titles retain performance qualifiers and artist boundaries', () {
    bool matches(String title, String uploader, {String artist = 'Lead'}) =>
        matchesMusicRecording(
            MusicTrack(
              videoId: _playable,
              title: title,
              uploaderName: uploader,
              artists: [uploader],
              verifiedRecordingPublisher: true,
              isListed: true,
            ),
            title: _title,
            artist: artist,
            rankedChart: true);
    for (final title in [
      'Lead - $_title (Live) ft. Guest',
      'Lead - $_title (feat. Guest) [Remix]',
      'Lead - $_title (with Guest) (Acoustic)',
      'Lead - $_title (Cover) [Official Video]',
      'Lead - $_title ft. Guest (Live)',
      'Lead - $_title ft. Guest - Live',
      'Lead - $_title [Instrumental] (Audio)',
      'Someone else - $_title (Official Video)',
    ]) {
      expect(matches(title, 'Lead'), isFalse, reason: title);
    }
    expect(matches('Lead "$_title"', 'Lead'), isTrue);
    expect(matches('Lead - $_title (Official Video)', 'Official Lead'), isTrue);
    expect(matches('Lead - $_title', 'Lead tribute'), isFalse);
    expect(
        matches('AB C - $_title (Official Video)', 'ABCVEVO', artist: 'A BC'),
        isFalse);
    expect(matches('Guest & Lead - $_title (Lyrics)', 'Lead'), isFalse);
    expect(matches('Lead - $_title (Lyrics)', 'First and Lead'), isFalse);
  });

  test('an empty visible row defers deeper searches until it is selected',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    const artistRelease = MusicTrack(
        videoId: _playable,
        title: _title,
        uploaderName: '$_artist - Topic',
        artists: [_artist],
        isListed: true,
        isArtTrack: true);
    final catalog = _FirstPassCatalog([], artistRelease);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    await preparation.warm(entry, isCurrent: () => true);
    expect(catalog.inspected, [isEmpty]);
    expect(preparation.resultFor(entry)?.needsSelectedLookup, isTrue);
    final songs =
        await preparation.playbackCandidates(entry, isCurrent: () => true);
    expect(songs.single.videoId, _playable);
    expect(catalog.inspected.last, [_playable]);
  });

  MusicTrack verifiedChartUpload(String id, String label, String author) =>
      MusicTrack(
          videoId: id,
          title: label,
          artists: [_artist],
          uploaderName: author,
          isListed: true,
          hasChartAudioSource: true,
          verifiedRecordingPublisher: true);

  test(
      'only a chart selection with a current backup can skip missing-URL retries',
      () async {
    final database = await openChartDatabase();
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await database.upsertServer(server);
    var now = DateTime(2026);
    MusicChartPreparation.installClockForTesting(database, () => now);
    final policy = MusicRecommendationPlayability.installForTesting(database,
        primary: server,
        preflight: (_, __, ___) async => fail('Unexpected probe'));
    final topic = verifiedChartUpload(_playable, _title, '$_artist - Topic');
    final artist = verifiedChartUpload(
        _badMedia, '$_artist - $_title (Official Audio)', _artist);
    final remixed =
        verifiedChartUpload(_live, '$_artist - $_title (Remix)', _artist);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 3);
    Future<Video> select(List<MusicTrack> tracks) async {
      final catalog = _StudioRemasterCatalog(tracks);
      final chart = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      final songs =
          await chart.playbackCandidates(entry, isCurrent: () => true);
      expect(songs.first.videoId, topic.videoId);
      expect(policy.isKnownPlayable(songs.first), isFalse);
      return songs.first;
    }

    Future<bool> skipsRetries(Video video) async {
      final item = video.copyWith(lengthSeconds: 180, adaptiveFormats: [
        AdaptiveFormat(
            null,
            '128000',
            null,
            'https://charts.invalid/videoplayback/$_playable',
            '251',
            'audio/webm',
            '10000',
            '1700000000000',
            'RECTANGULAR',
            'webm',
            'opus',
            null,
            null)
      ]);
      final plan = await resolveAudioPlaybackSources(
          video: item,
          offlineVideo: null,
          isCurrent: () => true,
          sessionId: 'chart-test');
      final source = plan!.sources.first as ProgressiveAudioSource;
      return source.playbackCache?['hasChartBackup'] == true;
    }

    final single = await select([topic, remixed]);
    expect(await skipsRetries(single), isFalse);
    final pair = await select([artist, remixed, topic]);
    expect(await skipsRetries(pair), isTrue);
    expect(await skipsRetries(topic.toVideo()), isFalse);
    expect(await skipsRetries(pair.copyWith(queueEntryId: 'music-chart:stale')),
        isFalse);
    expect(
        await skipsRetries(
            artist.toVideo().copyWith(queueEntryId: pair.queueEntryId)),
        isFalse);
    now = now.add(const Duration(minutes: 3));
    expect(await skipsRetries(pair), isFalse);
  });

  test('a failed chart ID does not force a byte probe of its verified backup',
      () async {
    final database = await openChartDatabase();
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await database.upsertServer(server);
    final probes = <String>[];
    final policy = MusicRecommendationPlayability.installForTesting(database,
        primary: server, preflight: (video, _, __) async {
      probes.add(video.videoId);
      return null;
    });
    final catalog = _StudioRemasterCatalog([
      verifiedChartUpload(_badMedia, _title, '$_artist - Topic'),
      verifiedChartUpload(
          _playable, '$_artist - $_title (Official Audio)', _artist),
    ]);
    final chart =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 3);
    final first = await chart.playbackCandidates(entry, isCurrent: () => true);
    expect(first.map((video) => video.videoId), [_badMedia, _playable]);
    policy.recordPlayback(first.first, BackendPlayback(server),
        MusicPlayabilityOutcome.unavailable);
    expect(policy.isKnownUnplayable(first.first), isTrue);
    final next = await chart.playbackCandidates(entry, isCurrent: () => true);
    expect(next.map((video) => video.videoId), [_playable]);
    expect(chart.recoveryEquivalents(next.single), isEmpty);
    expect(probes, isEmpty);
  });

  test('repeat chart taps prefer confirmed playback and respect manual choice',
      () async {
    final database = await openChartDatabase();
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await database.upsertServer(server);
    final probes = <String>[];
    final policy = MusicRecommendationPlayability.installForTesting(database,
        primary: server, preflight: (video, _, __) async {
      probes.add(video.videoId);
      return true;
    });
    final studio = verifiedChartUpload(_badMedia, _title, '$_artist - Topic');
    final backup = verifiedChartUpload(
        _playable, '$_artist - $_title (Official Audio)', _artist);
    final catalog = _StudioRemasterCatalog([studio, backup]);
    final chart =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 3);
    Future<List<Video>> select({Video? preferred}) => chart
        .playbackCandidates(entry, isCurrent: () => true, preferred: preferred);
    await policy.filter([backup], toVideo: (track) => track.toVideo());
    expect((await select()).first.videoId, _badMedia);
    policy.recordPlayback(backup.toVideo(), BackendPlayback(server),
        MusicPlayabilityOutcome.played);
    final replay = await select();
    expect(replay.map((v) => v.videoId), [_playable, _badMedia]);
    expect(chart.recoveryEquivalents(replay.first)!.single.videoId, _badMedia);
    expect(
        (await select(preferred: studio.toVideo())).first.videoId, _badMedia);
    await database.setMusicHistoryRecordingPaused(true);
    expect((await select()).first.videoId, _badMedia);
    expect(probes, [_playable]);
  });

  group('chart collection evidence', () {
    const server = Server(url: 'https://charts.invalid', inUse: true);
    const namedMix = 'Harbor (Riva Mix)';
    const entry = MusicChartEntry(
        title: namedMix, artist: _artist, rank: 1, id: _badMedia);
    MusicTrack copy(String id) => MusicTrack(
        videoId: id,
        title: namedMix,
        isArtTrack: true,
        isListed: true,
        artists: const [_artist]);
    final disguised = copy(_badMedia);
    final single = copy(_playable);
    late SembastSqfDb database;
    late MusicRecommendationPlayability proof;
    late _StudioRemasterCatalog catalog;
    late MusicChartPreparation chart;
    bool classifyDuringOpening = false;

    void identifySet() => proof.recordPlayback(
        disguised.toVideo().copyWith(
            lengthSeconds: 3900,
            description: 'Tracklist:\n0:00 North\n4:15 West'),
        BackendPlayback(server),
        MusicPlayabilityOutcome.played);

    setUp(() async {
      database = await SembastSqfDb.createInMemory();
      globals.db = database;
      await database.upsertServer(server);
      addTearDown(database.close);
      await NetworkProxy.instance
          .initialize(saved: '{}', configureNative: false);
      classifyDuringOpening = false;
      proof = MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        if (classifyDuringOpening && video.videoId == disguised.videoId) {
          identifySet();
        }
        return true;
      });
      catalog = _StudioRemasterCatalog([disguised, single]);
      chart = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
    });

    for (final duringOpening in [false, true]) {
      test(
          'search keeps the single (classified during opening: $duringOpening)',
          () async {
        classifyDuringOpening = duringOpening;
        if (!duringOpening) identifySet();
        final prepared = await chart.prepare(entry, isCurrent: () => true);
        expect(proof.isCollectionUpload(disguised.toVideo()), isTrue);
        expect(prepared?.equivalents.map((v) => v.videoId), [single.videoId]);
      });
    }

    test('reopens a warmed chart lookup when its only ready upload is a set',
        () async {
      await proof.filter([disguised], toVideo: (t) => t.toVideo());
      expect(
          (await chart.prepare(entry, isCurrent: () => true))
              ?.equivalents
              .map((v) => v.videoId),
          [disguised.videoId]);
      identifySet();
      expect(
          (await chart.playbackCandidates(entry, isCurrent: () => true))
              .map((v) => v.videoId),
          [single.videoId]);
    });

    test('rechecks prepared defaults and issued recovery copies', () async {
      for (final track in [disguised, single]) {
        await proof.filter([track], toVideo: (t) => t.toVideo());
      }
      final initial = await chart.playbackCandidates(entry,
          preferred: single.toVideo(), isCurrent: () => true);
      expect(
          initial.map((v) => v.videoId), [single.videoId, disguised.videoId]);
      identifySet();
      expect(chart.recoveryEquivalents(initial.first), isEmpty);
      expect(chart.resultFor(entry)?.preferred?.videoId, single.videoId);
      expect(
          (await chart.playbackCandidates(entry, isCurrent: () => true))
              .map((v) => v.videoId),
          [single.videoId]);
      expect(
          await chart.playbackCandidates(entry,
              preferred: disguised.toVideo(), isCurrent: () => true),
          isEmpty);
      expect(proof.isKnownPlayable(disguised.toVideo()), isTrue);
    });

    testWidgets('a direct chart tap rechecks the selected upload',
        (tester) async {
      final router = _ChartRouter();
      addTearDown(router.dispose);
      final saved = musicCatalogService;
      musicCatalogService = catalog;
      addTearDown(() => musicCatalogService = saved);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) =>
            StackRouterScope(controller: router, stateHash: 0, child: child!),
        home: Scaffold(
            body: MusicRankedChartRows(
          entries: const [entry],
          database: database,
          profileId: database.profileId,
          chartId: 'YouTube',
          title: 'Chart',
          isCurrent: () => true,
          catalogRecordings: {_badMedia: disguised.toVideo()},
        )),
      ));
      final row = find.byKey(const ValueKey('music-ranked-chart-1'));
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(router.pushed, isA<MusicRoute>());
      router.pushed = null;
      identifySet();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(router.pushed, isNull);
      expect(find.text('Search Music catalog'), findsOneWidget);
      expect(catalog.queries, 0);
    });
  });

  test('chart replay rechecks confirmed public history before searching',
      () async {
    final database = await openChartDatabase();
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await database.upsertServer(server);
    const entry = MusicChartEntry(
        title: _title, artist: _artist, durationSeconds: 212, rank: 2);
    final paths = <String>[];
    var now = DateTime.utc(2026, 12, 29);
    MusicChartPreparation.installClockForTesting(database, () => now);
    var changed = false;
    var failure = 0;
    Completer<void>? started;
    Completer<void>? resume;
    final client = MockClient((request) async {
      final path = request.url.path;
      paths.add(path);
      final id = request.url.pathSegments.last;
      if (id == _playable && started != null) {
        started.complete();
        await resume!.future;
      }
      if (failure != 0 && id == _playable) {
        return http.Response('{"error":"Temporary metadata failure"}', failure,
            headers: {'content-type': 'application/json'}, request: request);
      }
      final title = changed && id == _playable ? '$_title (Live)' : _title;
      final body = path == '/api/v1/search'
          ? [_row(_badMedia)]
          : {
              ..._row(id),
              'title': title,
              'genre': 'Music',
              'description': 'Provided to YouTube by Example\n\n'
                  '$title · $_artist\n\n$_album\n\n℗ 2026 Example\n\n'
                  'Auto-generated by YouTube.',
            };
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
          headers: {'content-type': 'application/json'}, request: request);
    });
    addTearDown(client.close);
    late MusicChartPreparation preparation;
    Future<String?> lookup({bool reuse = false}) async {
      paths.clear();
      if (!reuse) {
        MusicRecommendationPlayability.installForTesting(database,
            primary: server, preflight: (_, __, ___) async => true);
        final catalog =
            InvidiousMusicCatalogService(api: Service(httpClient: client));
        preparation = MusicChartPreparation.forProfile(
            database, database.profileId, catalog);
      }
      return (await preparation.prepare(entry, isCurrent: () => true))
          ?.preferred
          ?.videoId;
    }

    expect(await lookup(), _badMedia);
    expect(paths.first, '/api/v1/search');
    expect(await lookup(), _badMedia);
    expect(paths.first, '/api/v1/search',
        reason: 'Preparing a row is not a playback start');
    final played = HistoryVideoCache(_playable, _title, '$_artist - Topic', '',
        lengthSeconds: 212,
        musicMetadata: const MusicMetadata(
            title: _title, artist: _artist, isArtTrack: true))
      ..rememberPlaybackSource(Video.fromJson(_row(_playable)),
          profileId: database.profileId);
    expect(played.publicRecording, isTrue);
    preparation.selectVersion(entry, preparation.resultFor(entry)!.preferred!);
    await database.beginMusicListening(_playable)!.record(played);
    now = now.add(const Duration(minutes: 3));
    expect(await lookup(reuse: true), _badMedia);
    expect(
        preparation.resultFor(entry)!.equivalents.map((video) => video.videoId),
        [_badMedia, _playable]);
    await database.setMusicHistoryRecordingPaused(true);
    expect(preparation.resultFor(entry), isNull);
    await database.setMusicHistoryRecordingPaused(false);
    expect(await lookup(), _playable);
    expect(paths, ['/api/v1/videos/$_playable']);
    changed = true;
    expect(await lookup(), _badMedia);
    expect(paths, [
      '/api/v1/videos/$_playable',
      '/api/v1/search',
      '/api/v1/videos/$_badMedia'
    ]);
    changed = false;
    failure = 500;
    expect(await lookup(), _badMedia);
    expect(paths, [
      '/api/v1/videos/$_playable',
      '/api/v1/search',
      '/api/v1/videos/$_badMedia'
    ]);
    failure = 403;
    expect(await lookup(), isNull);
    expect(paths, ['/api/v1/videos/$_playable']);
    failure = 0;
    expect(await lookup(), _playable);
    expect(await lookup(reuse: true), _playable);
    expect(paths, isEmpty);
    await database.setMusicHistoryRecordingPaused(true);
    expect(await lookup(reuse: true), _badMedia);
    expect(paths.first, '/api/v1/search');
    await database.setMusicHistoryRecordingPaused(false);
    expect(await lookup(), _playable);
    await database.removeMusicListeningTracks({_playable});
    expect(await lookup(reuse: true), _badMedia);
    expect(paths.first, '/api/v1/search');
    await database.beginMusicListening(_playable)!.record(played);
    started = Completer<void>();
    resume = Completer<void>();
    final pending = lookup();
    await started.future;
    await database.removeMusicListeningTracks(null);
    resume.complete();
    expect(await pending, isNull);
    expect(preparation.resultFor(entry), isNull);
    expect(await lookup(reuse: true), _badMedia);
    expect(paths.first, '/api/v1/search');
  });

  test('ranked song details retain same-upload artwork from the search result',
      () async {
    final database = await openChartDatabase();
    await database
        .upsertServer(const Server(url: 'https://charts.invalid', inUse: true));
    final client = MockClient((request) async {
      final search = request.url.path == '/api/v1/search';
      final row = {
        ..._row(_playable),
        'genre': 'Music',
        'videoThumbnails': [
          {
            'url': search
                ? 'https://old.invalid/vi/$_playable/hqdefault.jpg?stale=1'
                : '/vi/$_playable/maxresdefault.jpg',
            'quality': 'high',
            'width': 480,
            'height': 360
          },
          if (search)
            {
              'url': '/vi/$_badMedia/hqdefault.jpg',
              'quality': 'high',
              'width': 480,
              'height': 360
            },
        ]
      };
      return http.Response(jsonEncode(search ? [row] : row), 200,
          request: request, headers: {'content-type': 'application/json'});
    });
    addTearDown(client.close);
    final api = Service(httpClient: client);
    addTearDown(api.clearSessionCaches);
    final catalog = InvidiousMusicCatalogService(api: api);
    final match = (await catalog.searchRankedChartCandidates(_title, () => true,
            listings: MusicChartSearchPage(_title, retry: false),
            isPlausible: (_) => true,
            compare: (_, __) => 0))
        .single;
    expect(match.toVideo().videoThumbnails.map((image) => image.url),
        ['/vi/$_playable/maxresdefault.jpg', '/vi/$_playable/hqdefault.jpg']);
  });

  test('chart Retry repeats an inconclusive opening for the selected song',
      () async {
    final database = await openChartDatabase();
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return probes.length == 1 ? null : true;
    });
    final catalog = _StudioRemasterCatalog(const [
      MusicTrack(
          videoId: _playable,
          title: _title,
          artists: [_artist],
          isArtTrack: true,
          isListed: true),
    ]);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    final warm = await preparation.warm(entry, isCurrent: () => true)!;
    expect(warm?.preferred, isNull);
    expect(warm?.recordingUnavailable, isTrue);
    expect(await preparation.warm(entry, isCurrent: () => true)!, same(warm));
    expect(probes, [_playable]);
    final retry =
        await preparation.prepare(entry, isCurrent: () => true, retry: true);
    expect(probes, [_playable, _playable]);
    expect(retry?.preferred?.videoId, _playable);
    expect(
        (await preparation.playbackCandidates(entry, isCurrent: () => true))
            .single
            .videoId,
        _playable);
    expect(probes, hasLength(2));
  });

  for (final scenario in [
    'artist',
    'VEVO',
    'chart length',
    'missing length',
    'longer',
    'unverified',
    'later verification',
    'publisher mismatch',
    'other artist',
    'wrong genre',
    'live',
  ]) {
    test(
        'ranked visualizer needs a verified artist regardless of length: $scenario',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final probes = <String>[];
      MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        probes.add(video.videoId);
        return video.videoId == _playable ? true : null;
      });
      const title = '$_title (feat. One & Two)';
      final audio = {
        ..._row(_badMedia),
        'title': title,
        'authorVerified': true,
      };
      final hasReference = !const {
        'chart length',
        'missing length',
        'later verification',
        'publisher mismatch',
      }.contains(scenario);
      final visualizer = {
        ..._row(_playable),
        'title':
            '$_artist - $title${scenario == 'live' ? ' (Live)' : ''} [Official Visualizer]',
        'author': switch (scenario) {
          'VEVO' => 'ReferenceArtistVEVO',
          'other artist' => 'Another channel',
          _ => _artist,
        },
        'authorVerified': !const {
          'unverified',
          'later verification',
          'publisher mismatch'
        }.contains(scenario),
        'lengthSeconds': scenario == 'longer' ? 245 : 212,
      };
      final queries = <String>[];
      final details = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        final Object body;
        if (path == '/api/v1/search') {
          queries.add(request.url.queryParameters['q']!);
          body = [
            if (hasReference) audio,
            {
              ...visualizer,
              if (scenario == 'later verification' && queries.length > 1)
                'authorVerified': true,
              if (scenario == 'publisher mismatch') ...{
                'authorId': 'UC9876543210987654321098',
                'authorVerified': true,
              },
            },
          ];
        } else {
          final id = request.url.pathSegments.last;
          details.add(id);
          body = {
            ...id == _badMedia ? audio : visualizer,
            'genre':
                id == _playable && scenario == 'wrong genre' ? 'Sports' : '',
          };
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(client.close);
      final catalog =
          InvidiousMusicCatalogService(api: Service(httpClient: client));
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      final entry = MusicChartEntry(
          title: title,
          artist: _artist,
          rank: 5,
          durationSeconds:
              !hasReference && scenario != 'missing length' ? 212 : null);
      final result = await preparation.prepare(entry, isCurrent: () => true);
      final reverified = scenario == 'later verification';
      if (reverified ||
          const {'artist', 'VEVO', 'chart length', 'missing length', 'longer'}
              .contains(scenario)) {
        expect(result?.preferred?.videoId, _playable);
        expect(probes, contains(_playable));
        final query = musicChartCatalogQuery(entry);
        expect(queries, [query, if (reverified) '$query Topic']);
      } else {
        expect(result?.preferred, isNull);
      }
      final checks = details.where((id) => id == _playable).length;
      expect(checks, reverified ? equals(2) : lessThanOrEqualTo(1));
      expect(probes.length, lessThanOrEqualTo(2));
    });
  }

  test('studio copies retain priority over a visualizer regardless of length',
      () async {
    final database = await openChartDatabase();
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return video.videoId != _badMedia;
    });
    const entry = MusicChartEntry(
        title: _title, artist: _artist, rank: 5, durationSeconds: 212);
    final catalog = _StudioRemasterCatalog(const [
      MusicTrack(
          videoId: _playable,
          title: '$_title (Official Visualiser)',
          artists: [_artist],
          verifiedRecordingPublisher: true,
          durationSeconds: 212,
          isListed: true),
      MusicTrack(
          videoId: _badMedia,
          title: _title,
          artists: [_artist],
          isArtTrack: true,
          durationSeconds: 212,
          isListed: true),
      MusicTrack(
          videoId: _removed,
          title: _title,
          artists: [_artist],
          isArtTrack: true,
          durationSeconds: 242,
          isListed: true),
    ]);
    final result = await MusicChartPreparation.forProfile(
            database, database.profileId, catalog)
        .prepare(entry, isCurrent: () => true);
    expect(result?.preferred?.videoId, _removed);
    expect(probes, [_badMedia, _removed]);
  });

  test(
      'chart ignores guest order and recording length but requires the primary artist',
      () async {
    final database = await openChartDatabase();
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return true;
    });
    const lead = 'North & South';
    const guests = 'Birch, Cedar & Oak, Rain';
    const entry = MusicChartEntry(
        title: _title,
        artist: '$lead, $guests',
        primaryArtist: lead,
        rank: 1,
        durationSeconds: 221);
    expect(musicChartCatalogQuery(entry), '$_title $lead');
    MusicTrack upload(String id,
            {String artist = lead,
            String title = _title,
            String featured = 'Rain, Birch, Cedar & Oak',
            bool verified = true,
            int seconds = 222}) =>
        MusicTrack(
            videoId: id,
            title: '$title (feat. $featured)',
            artists: [artist],
            uploaderName: '$artist - Topic',
            verifiedRecordingPublisher: verified,
            durationSeconds: seconds,
            isListed: true);
    for (final copy in [
      upload('wrongtime01', seconds: 228),
      upload('diffguest01', featured: 'Cedar, Oak, Rain, Birch'),
      upload('missguest01', featured: 'Birch, Rain'),
      upload('plusguest01', featured: '$guests, Oak'),
      upload(_playable),
    ]) {
      final catalog = _StudioRemasterCatalog([
        upload(_badMedia,
            artist: 'Rain', featured: '$lead, Birch, Cedar & Oak'),
        upload('onlynorth01', artist: 'North'),
        upload(_live, title: '$_title (Live)'),
        upload(_removed, verified: false),
        copy,
      ]);
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      final result = await preparation.prepare(entry, isCurrent: () => true);
      expect(result?.preferred?.videoId, copy.videoId);
      expect(result?.alternatives, isEmpty);
      final queue =
          await preparation.playbackCandidates(entry, isCurrent: () => true);
      expect(queue.single.musicMetadata!.artist, lead);
      expect(queue.single.videoId, copy.videoId);
    }
    expect(probes, [
      'wrongtime01',
      'diffguest01',
      'missguest01',
      'plusguest01',
      _playable
    ]);
  });

  test('chart matching shares fresh Discover details and rechecks on Retry',
      () async {
    final database = await openChartDatabase();
    await database
        .upsertServer(const Server(url: 'https://charts.invalid', inUse: true));
    final primary = await database.getCurrentlySelectedServer();
    var now = DateTime.utc(2026);
    var details = 0;
    var cacheable = true;
    final client = MockClient((request) async {
      final search = request.url.path == '/api/v1/search';
      if (!search) {
        expect(request.url.path, '/api/v1/videos/$_playable');
        details++;
      }
      final row = _row(_playable);
      return http.Response(
          jsonEncode(search
              ? [row]
              : {
                  ...row,
                  'genre': 'Music',
                  'authorVerified': details == 1,
                  'adaptiveFormats': [
                    {'itag': 140, 'url': '/videoplayback', 'type': 'audio/mp4'}
                  ],
                }),
          200,
          request: request,
          headers: {
            'content-type': 'application/json',
            'cache-control': cacheable ? 'max-age=8' : 'no-store',
          });
    });
    addTearDown(client.close);
    final api = Service(httpClient: client, now: () => now);
    addTearDown(api.clearSessionCaches);
    final catalog = InvidiousMusicCatalogService(api: api);
    Future<MusicTrack> match({bool retry = false}) async =>
        (await catalog.searchRankedChartCandidates(_title, () => true,
                listings: MusicChartSearchPage(_title, retry: retry),
                isPlausible: (_) => true,
                compare: (_, __) => 0))
            .single;

    await api.getDiscoveryVideoMetadata(_playable, serverOverride: primary);
    await api.getMusicRecommendationMetadata(_playable,
        serverOverride: primary, isCurrent: () => true);
    expect(details, 1);
    expect((await match()).verifiedRecordingPublisher, isTrue);
    expect(details, 1);
    expect((await match(retry: true)).verifiedRecordingPublisher, isFalse);
    expect(details, 2);
    now = now.add(const Duration(seconds: 9));
    cacheable = false;
    await match();
    expect(details, 3);
    await match();
    expect(details, 4);

    cacheable = true;
    await api.getDiscoveryVideoMetadata(_playable, serverOverride: primary);
    await match();
    final tap = VideoLoadObserver(
        isCurrent: () => true, onRetry: () {}, usePreparedMusic: true);
    final first = await api.getMusicVideo(_playable, loadObserver: tap);
    expect(first.playbackSourceId, isA<PreparedMusicSource>());
    expect(details, 5);
    await api.getMusicVideo(_playable, loadObserver: tap);
    expect(details, 6);
  });

  test('chart rechecks missing uploads on a new connection or preparation',
      () async {
    final database = await openChartDatabase();
    const first = Server(url: 'https://first.invalid');
    const second = Server(url: 'https://second.invalid');
    await database.upsertServer(first);
    await database.upsertServer(second);
    await database.useServer(first);
    final detailHosts = <String>[];
    final client = MockClient((request) async {
      Object body = [_row(_playable)];
      var status = 200;
      if (request.url.path == '/api/v1/videos/$_playable') {
        detailHosts.add(request.url.host);
        if (detailHosts.length == 1) {
          body = {'error': 'Video unavailable'};
          status = 410;
        } else {
          body = {..._row(_playable), 'genre': 'Music'};
        }
      }
      return http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'}, request: request);
    });
    addTearDown(client.close);
    final catalog =
        InvidiousMusicCatalogService(api: Service(httpClient: client));
    final page = MusicChartSearchPage(_title);
    Future<List<MusicTrack>> search(MusicChartSearchPage preparation) =>
        catalog.searchRankedChartCandidates(_title, () => true,
            listings: preparation,
            isPlausible: (_) => true,
            compare: (_, __) => 0);

    expect(await search(page), isEmpty);
    expect(await search(page), isEmpty);
    expect(
        (await search(MusicChartSearchPage(_title))).single.videoId, _playable);
    await database.useServer(second);
    expect((await search(page)).single.videoId, _playable);
    expect(detailHosts, ['first.invalid', 'first.invalid', 'second.invalid']);
  });

  for (final (label, publisher) in [
    ('Audio', false),
    ('Lyric Video', false),
    ('Official Lyric Video', false),
    ('Lyrics', false),
    ('Lyrics', true),
  ]) {
    test(
        'ranked chart verifies the $label uploader (publisher: $publisher) from full metadata',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final probes = <String>[];
      MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        probes.add(video.videoId);
        return true;
      });
      final row = {
        ..._row(_playable),
        'title': '$_artist - $_title ($label)',
        'author': publisher ? 'Music publisher' : _artist,
      };
      final paths = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        paths.add(path);
        final body = path == '/api/v1/search'
            ? [row]
            : {
                ...row,
                'author': publisher ? 'Music publisher' : 'ReferenceArtistVEVO',
                'genre': 'Music',
                'authorVerified': true,
              };
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(client.close);
      final catalog =
          InvidiousMusicCatalogService(api: Service(httpClient: client));
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      final entry = MusicChartEntry(
          title: _title,
          artist: _artist,
          rank: 1,
          durationSeconds: publisher ? 212 : null);
      final result = await preparation.prepare(entry, isCurrent: () => true);
      if (publisher) {
        expect(result?.preferred, isNull);
        final video = result!.alternatives.single;
        expect(video.videoId, _playable);
        expect(video.author, 'Music publisher');
        expect(video.musicMetadata!.artist, _artist);
        final performer = video.musicMetadata!.artistNavigationCredits.single;
        expect(performer.name, _artist);
        expect(performer.id, isNull);
      } else {
        expect(result?.preferred?.videoId, _playable);
        expect(paths, ['/api/v1/search', '/api/v1/videos/$_playable']);
        final video = result!.preferred!;
        expect(video.author, 'ReferenceArtistVEVO');
        expect(video.musicMetadata!.artist, _artist);
        expect(video.musicMetadata!.artistNavigationCredits.single.id, isNull);
        final played = HistoryVideoCache(
            video.videoId, video.title!, video.author!, '',
            lengthSeconds: 212, musicMetadata: video.musicMetadata)
          ..rememberPlaybackSource(video, profileId: database.profileId);
        await database.beginMusicListening(video.videoId)!.record(played);
        paths.clear();
        final replay = MusicChartPreparation.forProfile(
            database,
            database.profileId,
            InvidiousMusicCatalogService(api: Service(httpClient: client)));
        expect(
            (await replay.prepare(entry, isCurrent: () => true))
                ?.preferred
                ?.videoId,
            _playable);
        expect(paths, ['/api/v1/videos/$_playable']);
      }
      expect(probes, [_playable]);
    });
  }

  test('a chart audio label alone cannot prove the artist or the edition', () {
    bool matches(String author, String title,
            {bool verified = true, int? length}) =>
        matchesMusicRecording(
            MusicTrack(
                videoId: _playable,
                title: '$_artist - $title (Lyric Video)',
                artists: [author],
                uploaderName: author,
                verifiedRecordingPublisher: verified,
                durationSeconds: 212),
            title: _title,
            artist: _artist,
            rankedChart: true,
            durationSeconds: length);
    expect(matches(_artist, _title), isTrue);
    expect(matches(_artist, _title, verified: false), isFalse);
    expect(matches('Lyrics channel', _title), isFalse);
    expect(matches(_artist, '$_title (Live)'), isFalse);
    expect(matches(_artist, _title, length: 200), isTrue);
    const labelled = MusicTrack(
        videoId: _playable,
        title: '$_title (Audio)',
        artists: [_artist],
        isArtTrack: true);
    expect(matchesMusicRecording(labelled, title: _title, artist: _artist),
        isFalse);
    expect(plausibleMusicRecordingTitle(labelled, _title), isFalse);
  });

  for (final (label, uploader, verified, duration) in [
    ('Lyrics', 'Music publisher', true, 212),
    ('From Example: The Album', 'Record label and $_artist', false, null),
  ]) {
    test('chart offers a credited $label upload only through Versions',
        () async {
      final database = await openChartDatabase();
      final probes = <String>[];
      MusicRecommendationPlayability.installForTesting(database,
          preflight: (video, _, __) async {
        probes.add(video.videoId);
        return true;
      });
      MusicTrack upload(String id, String artist, String song,
              {int seconds = 212, bool publisher = false}) =>
          MusicTrack(
              videoId: id,
              title: '$artist – $song ($label)',
              artists: [uploader],
              uploaderName: uploader,
              verifiedRecordingPublisher: publisher,
              durationSeconds: seconds,
              isListed: true);
      final catalog = _StudioRemasterCatalog([
        upload(_removed, 'Other artist', _title, publisher: verified),
        upload(_live, _artist, '$_title (Live)', publisher: verified),
        if (verified) ...[
          upload(_badMedia, _artist, _title),
          upload('wronglength', _artist, _title, seconds: 244, publisher: true),
        ],
        upload(_playable, _artist, _title, publisher: verified),
      ]);
      final entry = MusicChartEntry(
          title: _title, artist: _artist, durationSeconds: duration, rank: 1);
      final result = await MusicChartPreparation.forProfile(
              database, database.profileId, catalog)
          .prepare(entry, isCurrent: () => true);
      expect(result?.preferred, isNull);
      expect(result?.alternatives.map((v) => v.videoId),
          [if (verified) 'wronglength', _playable]);
      final alternative = result!.alternatives.last;
      expect(alternative.author, uploader);
      expect(alternative.musicMetadata!.artist, _artist);
      expect(
          alternative.musicMetadata!.artistNavigationCredits.single.id, isNull);
      final queue = await MusicChartPreparation.forProfile(
              database, database.profileId, catalog)
          .playbackCandidates(entry,
              isCurrent: () => true, preferred: alternative);
      expect(queue.single.author, uploader);
      expect(queue.single.videoId, _playable);
      expect(queue.single.musicMetadata!.artist, _artist);
      expect(probes, [if (verified) 'wronglength', _playable]);
    });
  }

  test('a chart verifies only the first performer on a Topic recording',
      () async {
    final database = await openChartDatabase();
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await database.upsertServer(server);
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database, primary: server,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return true;
    });
    var credits = '$_artist · Guest';
    final paths = <String>[];
    final row = _row(_playable);
    final client = MockClient((request) async {
      final path = request.url.path;
      paths.add(path);
      final body = path == '/api/v1/search'
          ? [row]
          : {
              ...row,
              'genre': 'Music',
              'description': 'Provided to YouTube by Example\n\n'
                  '$_title · $credits\n\n$_album\n\n℗ 2026 Example\n\n'
                  'Auto-generated by YouTube.',
            };
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
          headers: {'content-type': 'application/json'}, request: request);
    });
    addTearDown(client.close);
    final catalog =
        InvidiousMusicCatalogService(api: Service(httpClient: client));
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(
        title: _title,
        artist: '$_artist, Guest',
        durationSeconds: 212,
        rank: 1);
    final result = await preparation.prepare(entry, isCurrent: () => true);
    expect(result?.preferred?.videoId, _playable);
    expect(paths, ['/api/v1/search', '/api/v1/videos/$_playable']);
    expect(probes, [_playable]);

    for (final other in [
      _artist,
      'Guest · $_artist',
      '$_artist · Guest · DJ'
    ]) {
      credits = other;
      final retry =
          await preparation.prepare(entry, isCurrent: () => true, retry: true);
      if (other.startsWith('Guest')) {
        expect(retry?.equivalents, isEmpty, reason: other);
      } else {
        expect(retry?.equivalents.single.videoId, _playable, reason: other);
      }
    }
  });

  for (final scenario in [
    'missing',
    'Topic',
    'blank',
    'mixed',
    'fourth',
    'later Topic',
    'remaster',
    'nonmusic',
    'unlisted',
    'paid',
    'upcoming',
  ]) {
    test('ranked chart reads incomplete details once per lookup ($scenario)',
        () async {
      final rejected =
          const {'nonmusic', 'unlisted', 'paid', 'upcoming'}.contains(scenario);
      final many = !rejected && !const {'missing', 'Topic'}.contains(scenario);
      final later = scenario == 'fourth' || scenario == 'later Topic';
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final probes = <String>[];
      final proof = MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        probes.add(video.videoId);
        return true;
      });
      var repaired = false;
      final details = <String>[];
      final queries = <String>[];
      final client = MockClient((request) async {
        final Object body;
        if (request.url.path == '/api/v1/search') {
          final query = request.url.queryParameters['q']!;
          queries.add(query);
          body = [
            _row(_badMedia),
            if (many && !repaired) _row('missing0001'),
            if (later) _row('missing0002'),
            if (scenario.endsWith('Topic') && query.endsWith(' Topic') ||
                scenario == 'mixed' ||
                scenario == 'remaster' ||
                scenario == 'fourth')
              _row(_playable),
            if (many && !repaired && !later)
              for (var i = 2; i <= 6; i++) _row('missing000$i'),
          ];
        } else {
          final id = request.url.pathSegments.last;
          expect(request.url.path, '/api/v1/videos/$id');
          details.add(id);
          final title =
              scenario == 'remaster' ? '$_title (Remastered)' : _title;
          body = {
            ..._row(id),
            'title': title,
            if (rejected && !repaired) ...{
              'genre': scenario == 'nonmusic' ? 'Gaming' : 'Music',
              if (scenario == 'unlisted') 'isListed': false,
              if (scenario == 'paid') 'paid': true,
              if (scenario == 'upcoming') 'isUpcoming': true,
            } else if (id != _playable && !repaired) ...{
              'genre': '',
              'lengthSeconds': 0,
              'formatStreams': [],
              'adaptiveFormats': [],
              'dashUrl': '${server.url}/api/manifest/dash/id/$id',
            } else ...{
              'genre': 'Music',
              'description': 'Provided to YouTube by Example\n\n'
                  '$title · $_artist\n\n$_album\n\n℗ 2026 Example\n\n'
                  'Auto-generated by YouTube.',
            },
          };
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
            headers: {'content-type': 'application/json'}, request: request);
      });
      addTearDown(client.close);
      final catalog =
          InvidiousMusicCatalogService(api: Service(httpClient: client));
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      const entry = MusicChartEntry(
          title: _title, artist: _artist, durationSeconds: 212, rank: 1);
      final result = await preparation.prepare(entry, isCurrent: () => true);
      expect(details.where((id) => id == _badMedia), hasLength(1));
      expect(proof.isKnownUnplayable(Video.fromJson(_row(_badMedia))), isFalse);
      if (scenario == 'Topic' ||
          scenario == 'mixed' ||
          scenario == 'remaster') {
        expect(result?.preferred?.videoId, _playable);
        expect(probes, [_playable]);
      } else {
        expect(result?.recordingUnavailable, !rejected);
        expect(result?.preferred, isNull);
        expect(result?.instanceUnavailable, isFalse);
        expect(probes, isEmpty);
        expect(result?.incompleteMetadata, many);
        if (many) {
          expect(queries, hasLength(1));
          expect(details, hasLength(3));
        }
        repaired = !later;
        details.clear();
        final retry = await preparation.prepare(entry,
            isCurrent: () => true, retry: true);
        final expected = later ? _playable : _badMedia;
        expect(retry?.preferred?.videoId, expected);
        expect(
            details,
            later
                ? [_badMedia, 'missing0001', 'missing0002', _playable]
                : [_badMedia]);
        expect(probes, [expected]);
      }
    });
  }

  testWidgets('repeated blank chart details pause warm checks but allow a tap',
      (tester) async {
    const server = Server(url: 'https://charts.invalid', inUse: true);
    final database = (await tester.runAsync(openChartDatabase))!;
    await tester.runAsync(() => database.upsertServer(server));
    MusicChartPreparation.installClockForTesting(
        database, tester.binding.clock.now);
    MusicRecommendationPlayability.installForTesting(database,
        primary: server,
        preflight: (_, __, ___) async => fail('Unverified audio'));
    final searches = <String>[];
    final client = MockClient((request) async {
      final Object body;
      if (request.url.path == '/api/v1/search') {
        searches.add(request.url.queryParameters['q']!);
        body = [for (var i = 0; i < 5; i++) _row('missing000$i')];
      } else {
        final id = request.url.pathSegments.last;
        body = {
          ..._row(id),
          'lengthSeconds': 0,
          'genre': '',
          'formatStreams': [],
          'adaptiveFormats': [],
          'dashUrl': '${server.url}/api/manifest/dash/id/$id'
        };
      }
      return http.Response.bytes(utf8.encode(jsonEncode(body)), 200,
          headers: {'content-type': 'application/json'}, request: request);
    });
    addTearDown(client.close);
    final saved = musicCatalogService;
    final api = Service(httpClient: client);
    musicCatalogService = InvidiousMusicCatalogService(api: api);
    addTearDown(() => musicCatalogService = saved);
    const first = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    const next = MusicChartEntry(title: 'Next song', artist: _artist, rank: 2);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: MusicRankedChartRows(
        entries: const [first, next],
        database: database,
        profileId: database.profileId,
        chartId: 'spotify:US',
        title: 'Spotify',
        scrollable: true,
        isCurrent: () => true,
      )),
    ));
    final row = find.byKey(const ValueKey('music-ranked-chart-1'));
    await tester.tap(row);
    await tester.pumpAndSettle();
    final query = musicChartCatalogQuery(first);
    expect(searches, [query]);
    expect(find.textContaining('incomplete song details'), findsOneWidget);
    expect(find.textContaining('paused audio checks'), findsNothing);
    expect(find.text('Instances'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    expect(searches, [query]);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(searches, [query, query, '$query Topic', '$query cover']);
    expect(find.textContaining('incomplete song details'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    api.clearSessionCaches();
  });

  test('chart detail distinguishes a two-song tracklist from song sections',
      () {
    final upload = Video.fromJson(_row(_playable));
    expect(
        isGenreRecordingCollection(upload.copyWith(
            description: 'Tracklist:\n00:00 Opening Song\n01:53 Another Song')),
        isTrue);
    expect(
        isGenreRecordingCollection(upload.copyWith(
            description: 'Timestamps:\n00:00 Intro\n01:53 Guitar Solo')),
        isFalse);
  });

  test('chart rows distinguish a complete EP upload from a song on an EP', () {
    expect(
        hasGenreCollectionLabel('After Dawn [Full EP]', _artist, 980), isTrue);
    expect(
        hasGenreCollectionLabel(
            'After Dawn (from the After Dawn EP)', _artist, 212),
        isFalse);
  });

  test('chart artist punctuation preserves complete, ordered credits', () {
    const song = MusicTrack(
        videoId: _playable,
        title: _title,
        artists: ['A & B', 'C', 'D'],
        durationSeconds: 212,
        isArtTrack: true,
        isListed: true);
    bool matches(String artist, {int duration = 212, String title = _title}) =>
        matchesMusicRecording(song,
            title: title, artist: artist, durationSeconds: duration);
    expect(matches('A & B, C & D'), isTrue);
    expect(matches('A & B, C and D'), isTrue);
    expect(matches('A & B, C, and D'), isTrue);
    expect(matches('A & B, C, D'), isTrue);
    expect(matches('A & B, D & C'), isFalse);
    expect(matches('A & B, D'), isFalse);
    expect(matches('A, B, C & D'), isFalse);
    expect(matches('A & B, C, D & E'), isFalse);
    expect(matches('A & B, C & D', duration: 220), isFalse);
    expect(matches('A & B, C & D', title: '$_title (Live)'), isFalse);
  });

  test('verified VEVO discovery keeps the artist spelling from the title', () {
    final audio = Video.fromJson({
      ..._row(_playable),
      'title': 'A BC - Echo (Official Audio)',
      'author': 'A BC',
    });
    final video = audio.copyWith(videoId: _badMedia, author: 'ABCVEVO');
    bool same(String performer) => sameDiscoveryRecording(
        audio, video.copyWith(title: '$performer - Echo (Official Video)'),
        verifiedPublishers: {audio.videoId, video.videoId});
    expect(same('A BC'), isTrue);
    expect(same('AB C'), isFalse);
  });

  test('chart preparation recognizes a verified pipe-labeled official audio',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    MusicTrack audio(String id, String title) => MusicTrack(
        videoId: id,
        title: '$_artist - $title | Official Audio',
        artists: const [_artist],
        uploaderName: _artist,
        verifiedRecordingPublisher: true,
        isListed: true);
    final catalog = _StudioRemasterCatalog([
      audio(_live, '$_title (Live)'),
      audio(_playable, _title),
    ]);
    final prepared = await MusicChartPreparation.forProfile(
            database, database.profileId, catalog)
        .prepare(const MusicChartEntry(title: _title, artist: _artist, rank: 1),
            isCurrent: () => true);
    expect(prepared?.equivalents.map((video) => video.videoId), [_playable]);
    expect(catalog.queries, 1);
  });

  test(
      'release groups require compatible durations, album IDs and Art Track album labels',
      () {
    const release = 'OLAK5uy_original';
    MusicTrack copy(String upload,
            {String? id = release,
            String? album = 'Échos',
            int? seconds = 120,
            bool art = true}) =>
        MusicTrack(
            videoId: upload,
            title: 'Echo',
            albumPlaylistId: id,
            albumTitle: album,
            durationSeconds: seconds,
            isArtTrack: art);
    final first = copy('first');
    final unlinked =
        copy('unlinked', id: null, album: ' E\u0301CHOS ', seconds: 123);
    final ordinary = copy('ordinary', art: false, album: null);
    final unknown = copy('unknown', seconds: null);
    expect(shareMusicRecordingRelease([unknown]), isTrue);
    expect(shareMusicRecordingRelease([first, unknown]), isFalse);
    expect(shareMusicRecordingRelease([first, ordinary]), isTrue);
    expect(
        shareMusicRecordingRelease([first, unlinked, copy('third')]), isTrue);
    expect(shareMusicRecordingRelease([first, unlinked, ordinary]), isFalse);
    expect(
        shareMusicRecordingRelease(
            [first, unlinked, copy('third', id: 'OLAK5uy_other')]),
        isFalse);
    expect(
        shareMusicRecordingRelease(
            [first, unlinked, copy('third', album: 'Another album')]),
        isFalse);
    expect(
        shareMusicRecordingRelease(
            [first, unlinked, copy('third', seconds: 119)]),
        isFalse);
    expect(
        shareMusicRecordingRelease(
            [copy('one', id: null, album: ''), copy('two', album: '')]),
        isFalse);
    expect(
        sameMusicRecordingRelease(unknown, copy('unknown', id: null)), isTrue);
  });

  test('studio recordings reject explicit album versions in either direction',
      () {
    bool matches(String? album, String? uploadAlbum) => matchesMusicRecording(
        _remaster(title: 'Echo', album: uploadAlbum, duration: 180),
        title: 'Echo',
        artist: 'Wham!',
        album: album,
        durationSeconds: 180,
        requireAlbumEditionProof: true);
    for (final release in [
      'Night (Instrumentals)',
      'Night [Remixes]',
      'Night - Demos',
      'Night (Demo)',
      'Night (En vivo)',
      'Night（ライブ盤）',
      'Night（Instrumental）',
      'Night［Clean］',
      'Night (Live) [Deluxe Edition]',
      'Night (Marble Remix) [Deluxe Edition]',
      'Night (Marble Remix) （Deluxe Edition）',
      'Night（Instrumental）［Deluxe Edition］',
      'Night（Marble Remix）',
      'Night (M&A Remix)',
      'Night [Remastered 2019] (Deluxe Edition)',
      'Night (Live 1998) [Deluxe Edition]',
      'Night (2019 Remaster) [Deluxe Edition]',
      'Night [Instrumentals] (Deluxe Edition)',
      'Instrumentals',
      'En vivo',
    ]) {
      expect(matches('Night', release), isFalse, reason: release);
      expect(matches(release, 'Night'), isFalse, reason: release);
      expect(matches(null, release), isFalse, reason: release);
      expect(matches(release, null), isFalse, reason: release);
      expect(matches(release, release), isTrue, reason: release);
    }
    expect(matches('Night (Demos)', 'Night - Demos'), isTrue);
    expect(matches('Night (Demos)', 'Night (Remixes)'), isFalse);
    expect(matches('Night（ライブ盤）', 'Night (ライブ盤)'), isTrue);
    expect(matches('Night（Instrumental）', 'Night (Instrumental)'), isTrue);
    for (final album in [
      'Collected Singles',
      'Night (Deluxe Edition)',
      'Live Forever [Deluxe Edition]',
      'Night (Live Forever) [Deluxe Edition]',
      'Night（Live Forever）',
      'Night（Live Forever）［Deluxe Edition］',
      'Night［Deluxe Edition］',
      'The Story of a Remix',
      'Night (& Remix)',
      'Night (Marble Remix Forever)',
      'Night (Live 1998 Ways) [Deluxe Edition]',
      'Demo Day',
      'En vivo para ti',
      'The Night of Demos',
    ]) {
      expect(matches('Night', album), isTrue, reason: album);
    }
  });

  test('recording identity requires compatible declared editions', () {
    bool matches(String title, String upload,
            {String? album, String? uploadAlbum, int? duration = 180}) =>
        matchesMusicRecording(
            _remaster(title: upload, album: uploadAlbum, duration: 180),
            title: title,
            artist: 'Wham!',
            album: album,
            durationSeconds: duration,
            requireAlbumEditionProof: true);
    expect(
        matches('Echo', 'Echo',
            album: 'Night (Explicit)', uploadAlbum: 'Night (Clean)'),
        isFalse);
    expect(matches('Echo', 'Echo', album: 'Night (Clean)'), isFalse);
    expect(matches('Echo', 'Echo', album: 'Night', uploadAlbum: 'Unplugged'),
        isFalse);
    expect(matches('Echo', 'Echo', uploadAlbum: 'Live Forever'), isTrue);
    expect(
        matches('Echo', 'Echo',
            album: 'Night (Clean)', uploadAlbum: 'Night - Clean'),
        isTrue);
    expect(
        matches('Echo', 'Echo',
            album: 'Night (Clean)',
            uploadAlbum: 'Night - Clean',
            duration: null),
        isFalse);
    expect(
        matches('Echo', 'Echo', album: 'Night', uploadAlbum: 'MTV Unplugged'),
        isFalse);
    expect(
        matches('Echo (Live)', 'Echo (Live)', uploadAlbum: 'Night (Karaoke)'),
        isFalse);
    expect(matches('Live Forever', 'Live Forever', uploadAlbum: 'Night (Live)'),
        isFalse);
    expect(matches('Echo (Live at Dawn)', 'Echo - Live at Dawn'), isTrue);
    expect(matches('Echo (Live at Dawn)', 'Echo - Live at Dusk'), isFalse);
    expect(matches('Echo - Marble Remix', 'Echo [Marble Remix]'), isTrue);
    expect(matches('Echo - M&A Remix', 'Echo (M&A Remix)'), isTrue);
    expect(matches('Echo - M&A Remix', 'Echo (M & A Remix)'), isFalse);
    expect(
        matches('Echo - Marble Remix', 'Echo (Marble Remix)', duration: null),
        isFalse);
    expect(matches('Echo', 'Echo (Marble Remix)'), isFalse);
    expect(matches('Echo - Márble Remix', 'Echo (Marble Remix)'), isFalse);
    expect(
        matches('Echo - Marble Remix Forever', 'Echo (Marble Remix)'), isFalse);
    expect(matches('Remix the Sky', 'Remix the Sky'), isTrue);
    expect(matches('Echo - Marble Remix', 'Echo [Marble Remix)'), isFalse);
    expect(
        matches('Echo (Live at Dawn)', 'Echo - Live at Dawn', duration: null),
        isFalse);
    expect(
        matches('Echo (Live at Dawn)', 'Echo - Live at Dawn',
            duration: null, album: 'Night', uploadAlbum: 'Night'),
        isTrue);
  });

  test(
      'recording identity retains word boundaries and ordered featured artists',
      () {
    bool verified(String artist, String uploader, String title) =>
        matchesMusicRecording(
            MusicTrack(
                videoId: _playable,
                title: title,
                uploaderName: uploader,
                verifiedRecordingPublisher: true,
                durationSeconds: 180),
            title: 'Echo',
            artist: artist,
            durationSeconds: 180);
    expect(verified('A BC', 'AB C', 'AB C - Echo (Official Audio)'), isFalse);
    expect(
        verified('A BC', 'ABCVEVO', 'AB C - Echo (Official Video)'), isFalse);
    expect(verified('A BC', 'ABCVEVO', 'A BC - Echo (Official Video)'), isTrue);
    const track = MusicTrack(
        videoId: _playable,
        title: 'Echo',
        artists: ['Ada & Co', 'Birch'],
        isArtTrack: true);
    bool credits(String artist) =>
        matchesMusicRecording(track, title: 'Echo', artist: artist);
    expect(credits('Ada & Co feat. Birch'), isTrue);
    expect(credits('Ada & Co featuring Birch'), isTrue);
    expect(credits('Birch feat. Ada & Co'), isFalse);
    expect(credits('Ada & Co'), isFalse);
  });

  test(
      'A Topic search can precede unrelated details without losing fallback rows',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    const upload = MusicTrack(
        videoId: _live,
        title: '$_artist - $_title (Official Video)',
        uploaderName: _artist,
        artists: [_artist],
        verifiedRecordingPublisher: true,
        durationSeconds: 225,
        isListed: true);
    const thirdParty = MusicTrack(
        videoId: _removed,
        title: _title,
        artists: ['Compilation channel'],
        isListed: true);
    const studio = MusicTrack(
        videoId: _playable,
        title: _title,
        artists: [_artist],
        uploaderName: '$_artist - Topic',
        durationSeconds: 212,
        isListed: true,
        isArtTrack: true);
    expect(likelyChartRelease(upload, _artist), isTrue);
    expect(likelyChartRelease(thirdParty, _artist), isFalse);
    expect(plausibleMusicRecordingAlternate(thirdParty, _title), isTrue);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    final catalog = _FirstPassCatalog([thirdParty], studio);
    final result = await MusicChartPreparation.forProfile(
            database, database.profileId, catalog)
        .prepare(entry, isCurrent: () => true);
    expect(result?.preferred?.videoId, _playable);
    expect(catalog.inspected, hasLength(2));
    expect(catalog.inspected.first, isEmpty);
    expect(catalog.inspected.last.first, _playable);
    expect(catalog.inspected.last, [_playable, _removed]);
    final artistCatalog = _FirstPassCatalog([upload, thirdParty], studio);
    final verified = await MusicChartPreparation.forProfile(
            database, database.profileId, artistCatalog)
        .prepare(entry, isCurrent: () => true);
    expect(verified?.preferred?.videoId, _live);
    expect(artistCatalog.inspected, [
      [_live]
    ]);
  });

  for (final (shared, duration, copyDuration) in [
    (false, null, null),
    (true, null, null),
    (false, 212, 213),
    (true, 212, 213),
  ]) {
    test(
        'a playable chart copy does not wait for a stalled '
        '${shared ? 'shared' : 'chart'} probe (duration: $copyDuration)',
        () async {
      final database = await openChartDatabase();
      final started = Completer<void>();
      final release = Completer<void>();
      var cancelled = false;
      final probes = <String>[];
      final policy = MusicRecommendationPlayability.installForTesting(database,
          preflight: (video, _, current) async {
        probes.add(video.videoId);
        if (video.videoId == _badMedia) {
          started.complete();
          HttpRequestCancellation.current!.onCancel(() => cancelled = true);
          await release.future;
          return current();
        }
        await started.future;
        return true;
      });
      MusicTrack copy(String id) => MusicTrack(
          videoId: id,
          title: _title,
          artists: const [_artist],
          durationSeconds: id == _badMedia ? duration : copyDuration,
          isArtTrack: true,
          isListed: true);
      final stalled = copy(_badMedia);
      final pending = shared
          ? policy.filter([stalled], toVideo: (track) => track.toVideo())
          : null;
      if (shared) await started.future;
      final catalog = _StudioRemasterCatalog([stalled, copy(_playable)]);
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      final entry = MusicChartEntry(
          title: _title, artist: _artist, rank: 1, durationSeconds: duration);
      try {
        final result = await preparation
            .prepare(entry, isCurrent: () => true)
            .timeout(const Duration(seconds: 2));
        expect(result?.equivalents.single.videoId, _playable);
        expect(result?.routeUnavailable, isFalse);
        expect(probes, [_badMedia, _playable]);
        expect(cancelled, !shared);
      } finally {
        release.complete();
        final other = await pending;
        if (shared) expect(other, [stalled]);
      }
    });
  }

  test('a later caller can finish a chart probe after the chart has opened',
      () async {
    final database = await openChartDatabase();
    final started = Completer<void>();
    final joined = Completer<void>();
    final ready = Completer<void>();
    final release = Completer<void>();
    final probes = <String>[];
    final policy = MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, current) async {
      probes.add(video.videoId);
      if (probes.length == 2) started.complete();
      await (video.videoId == _playable ? ready.future : release.future);
      return current();
    });
    MusicTrack copy(String id) => MusicTrack(
        videoId: id,
        title: _title,
        artists: const [_artist],
        isArtTrack: true,
        isListed: true);
    final backup = copy('chartcopy02');
    final catalog = _StudioRemasterCatalog([copy(_playable), backup]);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    final preparing = preparation.prepare(entry, isCurrent: () => true);
    await started.future;
    final other = policy.filter([backup],
        toVideo: (track) => track.toVideo(),
        onProbeConsidered: (id) {
          expect(id, backup.videoId);
          joined.complete();
        });
    await joined.future;
    ready.complete();
    try {
      final result = await preparing.timeout(const Duration(seconds: 2));
      expect(result?.equivalents.single.videoId, _playable);
    } finally {
      release.complete();
    }
    expect(await other, [backup]);
    expect(probes, [_playable, backup.videoId]);
  });

  test('a verified chart copy only probes its backup on explicit Versions',
      () async {
    final database = await openChartDatabase();
    final probes = <String>[];
    final policy = MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return true;
    });
    MusicTrack copy(String id) => MusicTrack(
        videoId: id,
        title: _title,
        artists: const ['A', 'B', 'C'],
        isArtTrack: true,
        isListed: true);
    final cached = copy(_playable);
    await policy.filter([cached], toVideo: (track) => track.toVideo());
    final catalog = _StudioRemasterCatalog([copy(_badMedia), cached]);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: 'A, B & C', rank: 1);
    final result = await preparation.prepare(entry, isCurrent: () => true);
    expect(result?.equivalents.single.videoId, _playable);
    expect(catalog.queries, 1);
    expect(probes, [_playable]);
    final versions = await preparation.versions(entry, isCurrent: () => true);
    expect(versions?.equivalents.map((video) => video.videoId),
        [_playable, _badMedia]);
    expect(probes, [_playable, _badMedia]);
  });

  for (final scenario in [
    'warm primary',
    'explicit backup',
    'failed primary',
    'late set',
    'cancelled tap'
  ]) {
    test('ranked chart tap with an expired recovery copy: $scenario', () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      var now = DateTime.utc(2026);
      final probing = Completer<bool>();
      final release = Completer<bool>();
      var rechecking = false;
      final policy = MusicRecommendationPlayability.installForTesting(database,
          primary: server,
          clock: () => now,
          preflight: (video, _, __) async {
            if (!rechecking) return true;
            expect(video.videoId, _badMedia);
            probing.complete(false);
            return release.future;
          });
      MusicChartPreparation.installClockForTesting(database, () => now);
      MusicTrack copy(String id) => MusicTrack(
          videoId: id,
          title: _title,
          artists: const [_artist],
          isArtTrack: true,
          isListed: true);
      final primary = copy(_playable), backup = copy(_badMedia);
      await policy.filter([backup], toVideo: (track) => track.toVideo());
      now = now.add(const Duration(minutes: 7, seconds: 45));
      await policy.filter([primary], toVideo: (track) => track.toVideo());
      final catalog = _StudioRemasterCatalog([primary, backup]);
      final chart = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
      final prepared = await chart.warm(entry, isCurrent: () => true);
      expect(
          prepared?.equivalents.map((v) => v.videoId), [_playable, _badMedia]);
      now = now.add(const Duration(seconds: 30));
      expect(policy.isKnownPlayable(primary.toVideo()), isTrue);
      expect(policy.isKnownPlayable(backup.toVideo()), isFalse);
      rechecking = true;
      if (scenario == 'failed primary') {
        policy.recordPlayback(primary.toVideo(), BackendPlayback(server),
            MusicPlayabilityOutcome.unavailable);
      }
      final chooseBackup =
          scenario == 'explicit backup' || scenario == 'cancelled tap';
      if (chooseBackup) chart.selectVersion(entry, backup.toVideo());
      var current = true;
      final opening = chart.playbackCandidates(entry, isCurrent: () => current);
      if (scenario == 'late set') {
        // The cached chart response is already captured by this tap.
        policy.recordPlayback(
            primary.toVideo().copyWith(
                lengthSeconds: 4200,
                description: 'Tracklist:\n0:00 North\n4:00 West'),
            BackendPlayback(server),
            MusicPlayabilityOutcome.played);
      }
      try {
        expect(await Future.any([opening.then((_) => true), probing.future]),
            scenario == 'warm primary');
        if (scenario == 'cancelled tap') current = false;
      } finally {
        release.complete(true);
        await opening;
      }
      final launched = await opening;
      expect(catalog.queries, 1);
      if (scenario == 'warm primary') {
        expect(launched.map((v) => v.videoId), [_playable]);
        expect(chart.recoveryEquivalents(launched.first)?.map((v) => v.videoId),
            [_badMedia]);
        policy.recordPlayback(backup.toVideo(), BackendPlayback(server),
            MusicPlayabilityOutcome.unavailable);
        expect(chart.recoveryEquivalents(launched.first), isEmpty);
      } else if (scenario == 'cancelled tap') {
        expect(launched, isEmpty);
      } else {
        expect(launched.first.videoId, _badMedia);
      }
    });
  }

  test('alternative-only chart results check both choices', () async {
    final database = await openChartDatabase();
    final policy = MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    MusicTrack live(String id) => MusicTrack(
        videoId: id,
        title: '$_title (Live)',
        artists: const [_artist],
        isArtTrack: true,
        isListed: true);
    final cached = live(_live);
    await policy.filter([cached], toVideo: (track) => track.toVideo());
    final catalog = _StudioRemasterCatalog([cached, live(_playable)]);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    final result = await preparation.prepare(entry, isCurrent: () => true);
    expect(result?.preferred, isNull);
    expect(
        result?.alternatives.map((video) => video.videoId), [_live, _playable]);
  });

  for (final repeated in [false, true]) {
    test(
        'ranked chart checks another copy after a broken detail (repeated: $repeated)',
        () async {
      final database = await openChartDatabase();
      const server = Server(url: 'https://charts.invalid', inUse: true);
      await database.upsertServer(server);
      final probes = <String>[];
      MusicRecommendationPlayability.installForTesting(database,
          primary: server, preflight: (video, _, __) async {
        probes.add(video.videoId);
        return true;
      });
      var searches = 0;
      final details = <String>[];
      final stalled = Completer<void>();
      final client = MockClient((request) async {
        http.Response json(Object body, [int status = 200]) =>
            http.Response.bytes(utf8.encode(jsonEncode(body)), status,
                headers: {'content-type': 'application/json'},
                request: request);
        if (request.url.path == '/api/v1/search') {
          searches++;
          return json([
            _row(_badMedia),
            _row(_removed),
            _row(_playable),
            _row('another0001'),
          ]);
        }
        final id = request.url.pathSegments.last;
        expect(request.url.path, '/api/v1/videos/$id');
        details.add(id);
        if (id == _removed) await stalled.future;
        if (id == _badMedia || repeated && id == _playable) {
          return json({'error': 'Temporary metadata failure'}, 500);
        }
        return json({
          ..._row(id),
          'genre': 'Music',
          'description': 'Provided to YouTube by Example\n\n'
              '$_title · $_artist\n\n$_album\n\n℗ 2026 Example\n\n'
              'Auto-generated by YouTube.',
        });
      });
      addTearDown(() {
        stalled.complete();
        client.close();
      });
      final catalog =
          InvidiousMusicCatalogService(api: Service(httpClient: client));
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      const entry = MusicChartEntry(
          title: _title, artist: _artist, durationSeconds: 212, rank: 1);
      final result = await preparation
          .prepare(entry, isCurrent: () => true)
          .timeout(const Duration(seconds: 3));
      expect(searches, 1);
      expect(details, [_badMedia, _removed, _playable]);
      expect(result?.recordingUnavailable, repeated);
      expect(result?.preferred?.videoId, repeated ? null : _playable);
      expect(probes, [if (!repeated) _playable]);
    });
  }

  test('one incomplete recording does not block the next chart row', () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    const first = MusicChartEntry(title: 'First', artist: _artist, rank: 1);
    const next = MusicChartEntry(title: _title, artist: _artist, rank: 2);
    final catalog = _StudioRemasterCatalog([
      MusicTrack(
          videoId: _playable,
          title: _title,
          artists: const [_artist],
          isArtTrack: true,
          isListed: true)
    ])
      ..error = MusicChartCandidatesIncomplete(const []);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    final missing = await preparation.prepare(first, isCurrent: () => true);
    expect(missing?.preferred, isNull);
    expect(preparation.resultFor(next), isNull);
    catalog.error = null;
    final ready = await preparation.warm(next, isCurrent: () => true);
    expect(ready?.preferred?.videoId, _playable);
  });

  test('a new tap preempts the previous tap even when both rows remain visible',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    final catalog = _ControlledChartCatalog();
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const first = MusicChartEntry(title: 'Warm', artist: 'by Artist', rank: 1);
    const second =
        MusicChartEntry(title: 'Selected', artist: 'by Artist', rank: 2);
    var tapped = true;
    final warm = preparation.warm(first, isCurrent: () => true);
    await catalog.started.future;
    final old = preparation.prepare(first, isCurrent: () => tapped);
    tapped = false;
    final next = preparation.prepare(second, isCurrent: () => true);
    final cancelled = catalog.cancelled;
    catalog.release.complete();
    expect((await next)?.preferred?.videoId, 'song0000001');
    expect(cancelled, isTrue);
    expect(await warm, isNull);
    expect(await old, isNull);
    expect(catalog.maximumActive, 1);
  });

  for (final staggered in [false, true]) {
    testWidgets(
        'retiring chart rows cancels the active and queued lookups '
        '(staggered disposal: $staggered)', (tester) async {
      final database = (await tester.runAsync(SembastSqfDb.createInMemory))!;
      globals.db = database;
      addTearDown(database.close);
      await NetworkProxy.instance
          .initialize(saved: '{}', configureNative: false);
      MusicRecommendationPlayability.installForTesting(database,
          preflight: (_, __, ___) async => true);
      final catalog = _ControlledChartCatalog();
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      const first =
          MusicChartEntry(title: 'Warm', artist: 'by Artist', rank: 1);
      const next =
          MusicChartEntry(title: 'Queued', artist: 'by Artist', rank: 2);
      var firstVisible = true;
      var nextVisible = true;
      final running = preparation.warm(first, isCurrent: () => firstVisible);
      await catalog.started.future;
      final queued = preparation.warm(next, isCurrent: () => nextVisible);
      expect(queued, isNotNull);

      firstVisible = false;
      nextVisible = staggered;
      preparation.discardObsoleteRequests();
      expect(catalog.cancelled, isTrue);
      expect(await running, isNull);
      if (staggered) {
        // Flush microtasks so the worker schedules the handoff. Dispose the
        // second row before the next timer event can start its lookup.
        await tester.pump();
        expect(preparation.isPending(next), isTrue);
        nextVisible = false;
        preparation.discardObsoleteRequests();
      }
      expect(await queued, isNull);
      catalog.release.complete();
      expect(catalog.searches, ['Warm by Artist']);
      // Widget teardown verifies that cancellation left no scheduled timer.
    });
  }

  for (final retry in [false, true]) {
    test('a tap on a warming row restarts only on explicit Retry ($retry)',
        () async {
      final database = await openChartDatabase();
      MusicRecommendationPlayability.installForTesting(database,
          preflight: (_, __, ___) async => true);
      final catalog = _ControlledChartCatalog();
      final preparation = MusicChartPreparation.forProfile(
          database, database.profileId, catalog);
      const row = MusicChartEntry(title: 'Warm', artist: 'by Artist', rank: 1);
      final warming = preparation.warm(row, isCurrent: () => true);
      await catalog.started.future;
      final tap = preparation.prepare(row, isCurrent: () => true, retry: retry);
      final join =
          preparation.prepare(row, isCurrent: () => true, retry: retry);
      catalog.release.complete();
      final result = await tap;
      expect(result?.preferred?.videoId, 'song0000002');
      expect(await join, same(result));
      expect(catalog.retries, [false, if (retry) true]);
      expect(await warming, retry ? isNull : same(result));
      expect(catalog.maximumActive, 1);
    });
  }

  test('a selected chart song opens before cancelled metadata returns',
      () async {
    final database = await openChartDatabase();
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return true;
    });
    final catalog = _ControlledChartCatalog();
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const warm = MusicChartEntry(title: 'Warm', artist: 'by Artist', rank: 1);
    const selected =
        MusicChartEntry(title: 'Selected', artist: 'by Artist', rank: 2);
    final warming = preparation.warm(warm, isCurrent: () => true);
    await catalog.started.future;
    try {
      final candidates = await preparation
          .playbackCandidates(selected, isCurrent: () => true)
          .timeout(const Duration(seconds: 2));
      expect(candidates.single.videoId, 'song0000001');
      expect(catalog.cancelled, isTrue);
      expect(await warming, isNull);
    } finally {
      catalog.release.complete();
    }
    await Future<void>.delayed(Duration.zero);
    expect(catalog.active, 0);
    expect(catalog.searches, ['Warm by Artist', 'Selected by Artist']);
    expect(probes, ['song0000001']);
    expect(preparation.resultFor(warm), isNull);
    expect(preparation.resultFor(selected)?.preferred?.videoId, 'song0000001');
  });

  test('a stalled recording times out and releases the next chart request',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    final catalog = _ControlledChartCatalog();
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const first = MusicChartEntry(title: 'Warm', artist: 'by Artist', rank: 1);
    const next =
        MusicChartEntry(title: 'Selected', artist: 'by Artist', rank: 2);
    final pending = preparation.prepare(first, isCurrent: () => true);
    await catalog.started.future;
    try {
      final queued = preparation.warm(next, isCurrent: () => true);
      final failed = await pending.timeout(const Duration(seconds: 13));
      expect(failed?.recordingUnavailable, isTrue);
      expect(catalog.cancelled, isTrue);
      expect((await queued)?.preferred?.videoId, 'song0000001');
    } finally {
      catalog.release.complete();
    }
    expect(
        (await preparation.prepare(first, isCurrent: () => true, retry: true))
            ?.preferred
            ?.videoId,
        'song0000002');
  });

  test('explicit chart retry can recover a transient catalog failure',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    const other =
        MusicChartEntry(title: 'Another song', artist: _artist, rank: 2);
    final track = MusicTrack(
        videoId: _playable,
        title: _title,
        artists: const [_artist],
        isArtTrack: true,
        isListed: true);
    final catalog = _StudioRemasterCatalog([track])
      ..error = const SocketException('Connection lost');
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    final pending = preparation.prepare(entry, isCurrent: () => true);
    final queued = preparation.warm(other, isCurrent: () => true);
    final failed = await pending;
    expect(failed?.routeUnavailable, isTrue);
    expect((await queued)?.instanceUnavailable, isTrue);
    expect(preparation.resultFor(other), isNull);
    expect(preparation.warmRetryDelay, isNotNull);
    expect(preparation.canRetryRoute, isTrue);
    expect(preparation.warm(other, isCurrent: () => true), isNull);
    expect(catalog.queries, 1);

    catalog.error = null;
    final recovered =
        await preparation.prepare(entry, isCurrent: () => true, retry: true);
    expect(recovered?.preferred?.videoId, track.videoId);
    expect(preparation.warmRetryDelay, isNull);
    expect(catalog.queries, greaterThan(1));
    expect(preparation.resultFor(other), isNull);
  });

  test('visible rows get one prompt route probe before sustained backoff',
      () async {
    final database = await openChartDatabase();
    var now = DateTime.utc(2026, 12, 21);
    MusicChartPreparation.installClockForTesting(database, () => now);
    final catalog = _StudioRemasterCatalog([])
      ..error = const SocketException('Connection lost');
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    const other =
        MusicChartEntry(title: 'Another song', artist: _artist, rank: 2);
    await preparation.prepare(entry, isCurrent: () => true);
    expect(preparation.warmRetryDelay, const Duration(seconds: 2));
    now = now.add(const Duration(seconds: 2));
    expect(preparation.resultFor(entry), isNull);
    expect(
        (await preparation.warm(other, isCurrent: () => true))
            ?.instanceUnavailable,
        isTrue);
    expect(catalog.queries, 2);
    expect(preparation.warmRetryDelay, const Duration(seconds: 30));
    expect(preparation.canRetryRoute, isFalse);
    await preparation.prepare(entry, isCurrent: () => true, retry: true);
    expect(catalog.queries, 2);
  });

  test('explicit chart retry honors a catalog Retry-After', () async {
    final database = await openChartDatabase();
    var now = DateTime.utc(2026, 12, 21);
    MusicChartPreparation.installClockForTesting(database, () => now);
    final catalog = _StudioRemasterCatalog([])
      ..error = InvidiousServiceError('Rate limited',
          statusCode: 429, retryAfter: const Duration(minutes: 2));
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    expect(
        (await preparation.prepare(entry, isCurrent: () => true))
            ?.routeUnavailable,
        isTrue);
    now = now.add(const Duration(seconds: 31));
    expect(preparation.canRetryRoute, isFalse);
    expect(preparation.warmRetryDelay, const Duration(seconds: 89));
    expect(
        (await preparation.prepare(entry, isCurrent: () => true, retry: true))
            ?.routeUnavailable,
        isTrue);
    expect(catalog.queries, 1);
    now = now.add(const Duration(minutes: 2));
    expect(preparation.canRetryRoute, isTrue);
    expect(preparation.warmRetryDelay, isNull);
    await preparation.prepare(entry, isCurrent: () => true, retry: true);
    expect(catalog.queries, 2);
  });

  test(
      'selected chart preparation preempts stale warm work and stays single-flight',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    final catalog = _ControlledChartCatalog();
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const warm = MusicChartEntry(title: 'Warm', artist: 'by Artist', rank: 1);
    const queued =
        MusicChartEntry(title: 'Queued', artist: 'by Artist', rank: 2);
    const selected =
        MusicChartEntry(title: 'Selected', artist: 'by Artist', rank: 3);
    var warmCurrent = true;
    final warming = preparation.warm(warm, isCurrent: () => warmCurrent);
    expect(warming, isNotNull);
    await catalog.started.future;
    final queueing = preparation.warm(queued, isCurrent: () => true);
    expect(queueing, isNotNull);
    final choosing = preparation.prepare(selected, isCurrent: () => true);
    warmCurrent = false;
    catalog.release.complete();
    final ready = await choosing;
    expect(ready?.preferred?.videoId, 'song0000001');
    expect(await warming!, isNull);
    expect(preparation.resultFor(warm), isNull);
    final queuedResult = await queueing!;
    expect(queuedResult?.preferred, isNotNull);
    expect(await preparation.warm(queued, isCurrent: () => true)!,
        same(queuedResult));
    expect(catalog.searches,
        ['Warm by Artist', 'Selected by Artist', 'Queued by Artist']);
    expect(catalog.maximumActive, 1);
  });

  test('chart preparation shares two new opening probes across all passes',
      () async {
    final database = await openChartDatabase();
    final probes = <String>[];
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, __) async {
      probes.add(video.videoId);
      return false;
    });
    final catalog = _ProbeBudgetCatalog();
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    final result = await preparation.prepare(entry, isCurrent: () => true);
    expect(result?.preferred, isNull);
    expect(probes, hasLength(2));
    expect(catalog.queries, greaterThan(1));
    expect(catalog.admitted.map((ids) => ids.length), [6, 0, 0, 0]);
    expect(await preparation.playbackCandidates(entry, isCurrent: () => true),
        isEmpty);
    expect(probes, hasLength(2));
    // An explicit Versions request can check two additional uploads, sharing
    // its allowance across all alternate queries.
    expect(preparation.canCheckVersions(entry), isTrue);
    await preparation.versions(entry, isCurrent: () => true);
    expect(probes, hasLength(4));
    expect(catalog.admitted.map((ids) => ids.length), [6, 0, 0, 0, 6, 0]);
    expect(preparation.canCheckVersions(entry), isFalse);
  });

  test('chart preparation still admits a proven copy after both probes fail',
      () async {
    final database = await openChartDatabase();
    const server = Server(url: 'https://charts.invalid', inUse: true);
    await database.upsertServer(server);
    final probes = <String>[];
    final policy = MusicRecommendationPlayability.installForTesting(database,
        primary: server, preflight: (video, _, __) async {
      probes.add(video.videoId);
      return false;
    });
    final proven = _ProbeBudgetCatalog.copy(4, 5);
    policy.recordPlayback(proven.toVideo(), BackendPlayback(server),
        MusicPlayabilityOutcome.played);
    expect(policy.isKnownPlayable(proven.toVideo()), isTrue);
    final catalog = _ProbeBudgetCatalog();
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    final result = await preparation.prepare(entry, isCurrent: () => true);
    expect(result?.preferred?.videoId, proven.videoId);
    expect(catalog.admitted.map((ids) => ids.length), [6, 0, 0, 1]);
    expect(catalog.admitted.last, [proven.videoId]);
    expect(probes, hasLength(2));
    expect(probes, isNot(contains(proven.videoId)));
  });

  test(
      'an unspecified chart edition admits only a corroborated studio remaster',
      () {
    bool matches(MusicTrack track,
            {String title = 'Last Christmas', String? album}) =>
        matchesUnspecifiedChartStudioRemaster(track,
            title: title, artist: 'Wham!', album: album);
    expect(matches(_remaster()), isTrue);
    expect(
        matches(_remaster(album: 'Last Christmas (Remastered)'),
            album: 'Last Christmas'),
        isTrue);
    expect(matches(_remaster(artist: 'Someone else')), isFalse);
    expect(matches(_remaster(title: 'Last Christmas (Remix)')), isFalse);
    expect(matches(_remaster(title: 'Last Christmas (Live) (Remastered)')),
        isFalse);
    expect(
        matches(_remaster(title: 'Last Christmas (Re-recorded) (Remastered)')),
        isFalse);
    expect(matches(_remaster(title: 'Last Christmas (Cover) (Remastered)')),
        isFalse);
    expect(matches(_remaster(album: 'Live album')), isFalse);
    expect(
        matches(_remaster(album: 'Night (Demos) (2019 Remastered)')), isFalse);
    expect(
        matches(_remaster(album: 'Unrelated album'), album: 'Last Christmas'),
        isFalse);
    expect(matches(_remaster(duration: 300)), isTrue);
    expect(matches(_remaster(), title: 'Last Christmas (2019 Remastered)'),
        isFalse);
    expect(matches(_remaster(), album: 'Last Christmas (2019 Remastered)'),
        isFalse);
  });

  test(
      'Amazon missing album and duration prepares the studio remaster only after exact editions',
      () async {
    final database = await openChartDatabase();
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    const entry =
        MusicChartEntry(title: 'Last Christmas', artist: 'Wham!', rank: 1);
    final remaster = _remaster();
    final live = MusicTrack(
        videoId: 'livetrack01',
        title: 'Last Christmas (Live)',
        artists: const ['Wham!'],
        albumTitle: 'Live album',
        durationSeconds: 266,
        isArtTrack: true,
        isListed: true);
    final prepared = MusicChartPreparation.forProfile(
        database, database.profileId, _StudioRemasterCatalog([live, remaster]));
    final result = await prepared.prepare(entry, isCurrent: () => true);
    expect(result?.preferred?.videoId, remaster.videoId);
    expect(result?.alternatives.map((video) => video.videoId),
        contains(live.videoId));
    expect(
        (await prepared.playbackCandidates(entry, isCurrent: () => true))
            .map((video) => video.videoId),
        [remaster.videoId]);

    final exact = MusicTrack(
        videoId: 'exacttrack1',
        title: entry.title,
        artists: const ['Wham!'],
        isArtTrack: true,
        isListed: true);
    final withExact = MusicChartPreparation.forProfile(database,
        database.profileId, _StudioRemasterCatalog([remaster, exact]));
    final exactResult = await withExact.prepare(entry, isCurrent: () => true);
    expect(exactResult?.preferred?.videoId, exact.videoId);
  });

  test('a matched chart remaster does not wait for a stalled live edition',
      () async {
    final database = await openChartDatabase();
    final release = Completer<void>();
    var cancelled = false;
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (video, _, current) async {
      if (video.videoId == _live && !release.isCompleted) {
        HttpRequestCancellation.current!.onCancel(() => cancelled = true);
        await release.future;
      }
      return current();
    });
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    MusicTrack track(String id, String edition) => MusicTrack(
        videoId: id,
        title: '$_title ($edition)',
        artists: const [_artist],
        isArtTrack: true,
        isListed: true);
    final catalog = _StudioRemasterCatalog(
        [track(_live, 'Live'), track(_playable, 'Remastered')]);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    try {
      final candidates = await preparation
          .playbackCandidates(entry, isCurrent: () => true)
          .timeout(const Duration(seconds: 2));
      expect(candidates.single.videoId, _playable);
      expect(cancelled, isTrue);
    } finally {
      release.complete();
      await Future<void>.delayed(Duration.zero);
    }
    final versions = await preparation.versions(entry, isCurrent: () => true);
    expect(versions?.alternatives.single.videoId, _live);
  });

  test('chart playback recovery belongs to each issued queue occurrence',
      () async {
    final database = await SembastSqfDb.createInMemory();
    globals.db = database;
    final service = globals.service;
    addTearDown(() async {
      globals.service = service;
      await database.close();
    });
    await NetworkProxy.instance.initialize(saved: '{}', configureNative: false);
    MusicRecommendationPlayability.installForTesting(database,
        preflight: (_, __, ___) async => true);
    const entry = MusicChartEntry(title: _title, artist: _artist, rank: 1);
    MusicTrack track(String id) => MusicTrack(
        videoId: id,
        title: _title,
        artists: const [_artist],
        isArtTrack: true,
        isListed: true);
    final first = track('chartcopy01');
    final second = track('chartcopy02');
    final catalog = _StudioRemasterCatalog([first, second]);
    final preparation =
        MusicChartPreparation.forProfile(database, database.profileId, catalog);
    await preparation.prepare(entry, isCurrent: () => true);
    final firstSelection = (await preparation.playbackCandidates(entry,
            isCurrent: () => true, preferred: first.toVideo()))
        .first;
    final secondSelection = (await preparation.playbackCandidates(entry,
            isCurrent: () => true, preferred: second.toVideo()))
        .first;

    expect(firstSelection.videoId, first.videoId);
    expect(secondSelection.videoId, second.videoId);
    expect(firstSelection.queueEntryId, isNotNull);
    expect(secondSelection.queueEntryId, isNot(firstSelection.queueEntryId));
    expect(preparation.recoveryEquivalents(first.toVideo()), isNull);
    expect(
        preparation.recoveryEquivalents(
            first.toVideo().copyWith(queueEntryId: 'music-chart:arbitrary')),
        isNull);
    expect(
        preparation.recoveryEquivalents(first
            .toVideo()
            .copyWith(queueEntryId: secondSelection.queueEntryId)),
        isNull);
    expect(
        preparation
            .recoveryEquivalents(firstSelection)
            ?.map((video) => video.videoId),
        [second.videoId]);
    expect(
        preparation
            .recoveryEquivalents(secondSelection)
            ?.map((video) => video.videoId),
        [first.videoId]);
    expect(catalog.queries, 1);

    globals.service = Service();
    expect(preparation.recoveryEquivalents(firstSelection), isNull);
    expect(preparation.recoveryEquivalents(secondSelection), isNull);
  });

  for (final (scenario, description) in [
    (
      _ChartCase.playableCopy,
      'chart route admits AAC after removed details and an HTML media reply'
    ),
    (
      _ChartCase.missingFormat,
      'chart labels a live edition without replacing the requested recording'
    ),
    (
      _ChartCase.oversized,
      'chart ranks a large set of same-title uploads before verifying eight'
    ),
    (
      _ChartCase.deletedCopies,
      'chart frees slots for a playable copy after definitive missing details'
    ),
    (
      _ChartCase.disguisedSet,
      'chart skips a same-title set before probing the correct single'
    ),
    (_ChartCase.unauthorized, 'chart stops after authorization fails on media'),
    (_ChartCase.rateLimited, 'chart stops after a media cooldown'),
    (_ChartCase.mediaTemporary, 'chart can retry a transient media failure'),
    (
      _ChartCase.metadataPartial,
      'chart preserves verified details after a sibling JSON 500'
    ),
    (
      _ChartCase.metadataEarly,
      'chart can retry when a JSON 500 precedes verified details'
    ),
    (
      _ChartCase.metadataSibling,
      'chart admits a good in-flight sibling just after a per-video JSON 500'
    ),
    (
      _ChartCase.stalledSibling,
      'a verified chart match can open while another upload is stalled'
    ),
    (
      _ChartCase.metadataRateLimited,
      'chart discards partial details on a metadata 429'
    ),
    (
      _ChartCase.metadataRefused,
      'chart discards partial details on a metadata 403'
    ),
    (
      _ChartCase.metadataHtml,
      'chart discards partial details on a metadata HTML 500'
    ),
    (
      _ChartCase.metadataRetryAfter,
      'chart discards partial details on a metadata Retry-After'
    ),
    (
      _ChartCase.metadataUnknown,
      'chart discards partial details on an untyped metadata 500'
    ),
    (
      _ChartCase.metadataScope,
      'chart discards partial details on a metadata scope refusal'
    ),
    (
      _ChartCase.cover,
      'chart labels a credited cover without replacing the requested recording'
    ),
  ]) {
    test(description, () async {
      final database = await SembastSqfDb.createInMemory();
      globals.db = database;
      final originalApi = globals.service;
      addTearDown(() async {
        globals.service = originalApi;
        await database.close();
      });
      await NetworkProxy.instance
          .initialize(saved: '{}', configureNative: false);
      final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => listener.close(force: true));
      final address = 'http://127.0.0.1:${listener.port}';
      await database.upsertServer(const Server(url: 'https://backup.invalid'));
      await database.upsertServer(Server(url: address, inUse: true));
      final audio =
          await File('test/fixtures/music_playability/tone.m4a').readAsBytes();
      final requests = <String>[];
      final byteRanges = <String, String?>{};
      var recoveredRoute = false;
      const metadataFailures = {
        _ChartCase.metadataPartial,
        _ChartCase.metadataEarly,
        _ChartCase.metadataSibling,
        _ChartCase.metadataRateLimited,
        _ChartCase.metadataRefused,
        _ChartCase.metadataHtml,
        _ChartCase.metadataRetryAfter,
        _ChartCase.metadataUnknown,
        _ChartCase.metadataScope,
      };
      final siblingStarted = Completer<void>();
      final releaseSibling = Completer<void>();
      addTearDown(() {
        if (!releaseSibling.isCompleted) releaseSibling.complete();
      });
      final rows = switch (scenario) {
        _ChartCase.playableCopy =>
          [_removed, _badMedia, _live, _playable].map(_row).toList(),
        _ChartCase.deletedCopies => [
            for (var i = 0; i < 7; i++) _row('deleted000$i'),
            _row(_badMedia),
            _row(_playable),
          ],
        _ChartCase.oversized => [
            for (var i = 0; i < 12; i++)
              {
                ..._row(i.toString().padLeft(11, 'v')),
                'author': 'Someone else - Topic',
              },
            _row(_playable)
          ],
        _ChartCase.cover => [
            _row(_badMedia),
            {..._row(_live), 'title': _title, 'author': 'Someone else - Topic'},
            {
              ..._row(_playable),
              'title': '$_artist - $_title (Cover)',
              'author': 'Cover singer - Topic'
            }
          ],
        _ChartCase.disguisedSet ||
        _ChartCase.stalledSibling ||
        _ChartCase.metadataEarly ||
        _ChartCase.metadataSibling =>
          [_row(_badMedia), _row(_playable)],
        _ when metadataFailures.contains(scenario) => [
            _row(_playable),
            _row(_badMedia),
            _row(_removed)
          ],
        _ => [_row(_badMedia), _row(_live)],
      };
      listener.listen((request) async {
        final response = request.response;
        final path = request.uri.path;
        requests.add(path);
        final id = request.uri.pathSegments.last;
        if (path.startsWith('/videoplayback/')) {
          byteRanges[id] = request.headers.value(HttpHeaders.rangeHeader);
          if (id == _badMedia && scenario == _ChartCase.unauthorized) {
            response.statusCode = HttpStatus.forbidden;
          } else if (id == _badMedia && scenario == _ChartCase.rateLimited) {
            response
              ..statusCode = HttpStatus.tooManyRequests
              ..headers.set('retry-after', '10');
          } else if (id == _badMedia &&
              scenario == _ChartCase.mediaTemporary &&
              !recoveredRoute) {
            response.statusCode = HttpStatus.serviceUnavailable;
          } else if (id == _badMedia &&
              scenario != _ChartCase.mediaTemporary &&
              scenario != _ChartCase.disguisedSet) {
            response.headers.contentType = ContentType.html;
            response.write('<html>Expected a playable audio response</html>');
          } else if (id == _playable ||
              scenario == _ChartCase.disguisedSet && id == _badMedia ||
              id == _live ||
              recoveredRoute && id == _badMedia) {
            response
              ..statusCode = HttpStatus.partialContent
              ..headers.contentType = ContentType('audio', 'mp4')
              ..headers.set(HttpHeaders.contentRangeHeader,
                  'bytes 0-${audio.length - 1}/${audio.length}')
              ..contentLength = audio.length
              ..add(audio);
          } else {
            response.statusCode = HttpStatus.notFound;
          }
        } else {
          response.headers.contentType = ContentType.json;
          if (scenario == _ChartCase.stalledSibling && id == _badMedia) {
            await releaseSibling.future;
          }
          if (path.startsWith('/api/v1/videos/') &&
              id == _playable &&
              (scenario == _ChartCase.metadataEarly ||
                  scenario == _ChartCase.metadataSibling) &&
              !recoveredRoute) {
            siblingStarted.complete();
            // This official audio response would succeed if it were still
            // admitted by the original lookup when its sibling fails.
            if (scenario == _ChartCase.metadataSibling) {
              await Future<void>.delayed(const Duration(milliseconds: 80));
            } else {
              await releaseSibling.future;
            }
          }
          if (path == '/api/v1/search') {
            response.write(jsonEncode(rows));
          } else if (path.startsWith('/api/v1/videos/') &&
              id == _badMedia &&
              metadataFailures.contains(scenario) &&
              !recoveredRoute) {
            // For a late failure the first lane already verified _playable
            // before requesting _removed. An early failure instead races its
            // sibling, which remains in flight until this attempt has stopped.
            await siblingStarted.future.timeout(const Duration(seconds: 5));
            response.statusCode = switch (scenario) {
              _ChartCase.metadataRateLimited => HttpStatus.tooManyRequests,
              _ChartCase.metadataRefused => HttpStatus.forbidden,
              _ => HttpStatus.internalServerError,
            };
            if (scenario == _ChartCase.metadataRetryAfter) {
              response.headers.set('retry-after', '60');
            }
            if (scenario == _ChartCase.metadataHtml) {
              response.headers.contentType = ContentType.html;
              response.write('<html>Instance failure</html>');
            } else if (scenario == _ChartCase.metadataUnknown) {
              response.headers.contentType = ContentType.text;
              response.write('Unknown server failure');
            } else {
              response.write(jsonEncode({
                'error': scenario == _ChartCase.metadataScope
                    ? 'Invalid scope'
                    : 'Temporary metadata failure',
              }));
            }
          } else if (scenario == _ChartCase.deletedCopies &&
              path.startsWith('/api/v1/videos/') &&
              id.startsWith('deleted000')) {
            final gone = id.endsWith('0');
            response
              ..statusCode =
                  gone ? HttpStatus.internalServerError : HttpStatus.notFound
              ..write(jsonEncode({
                'error':
                    gone ? 'This video is unavailable' : 'Video unavailable'
              }));
          } else if (path.startsWith('/api/v1/videos/') && id == _removed) {
            if (metadataFailures.contains(scenario)) siblingStarted.complete();
            response
              ..statusCode = HttpStatus.notFound
              ..write(jsonEncode({'error': 'Video unavailable'}));
          } else if (path.startsWith('/api/v1/videos/') &&
              rows.any((row) => row['videoId'] == id)) {
            final row = rows.firstWhere((row) => row['videoId'] == id);
            final title = row['title'];
            final artist =
                (row['author'] as String).replaceFirst(' - Topic', '');
            response.write(jsonEncode({
              ...row,
              if (scenario == _ChartCase.deletedCopies && id == _badMedia)
                'videoId': _removed,
              'genre': 'Music',
              if (scenario == _ChartCase.disguisedSet && id == _badMedia)
                'chapters': [
                  for (var n = 0; n < 3; n++)
                    {'title': 'Artist $n - Song $n', 'startTimeSeconds': n * 60}
                ],
              'description': 'Provided to YouTube by Reference Distributor\n\n'
                  '$title · $artist\n\n'
                  '$_album\n\n'
                  '℗ 2026 Reference Distributor\n\n'
                  'Auto-generated by YouTube.',
              if (id != _badMedia ||
                  !{_ChartCase.missingFormat, _ChartCase.cover}
                      .contains(scenario))
                'adaptiveFormats': [
                  {
                    'url': '$address/videoplayback/$id',
                    'itag': '140',
                    'bitrate': 128000,
                    'type': 'audio/mp4; codecs="mp4a.40.2"',
                  }
                ],
            }));
          } else {
            response.statusCode = HttpStatus.notFound;
          }
        }
        await response.close();
      });

      final result = await HttpOverrides.runZoned(() async {
        final api = globals.service = Service(wait: (_) async {});
        final preparation = MusicChartPreparation.forProfile(database,
            database.profileId, InvidiousMusicCatalogService(api: api));
        const entry = MusicChartEntry(
            title: _title,
            artist: _artist,
            album: _album,
            durationSeconds: 212,
            rank: 1);
        const duplicateRank = MusicChartEntry(
            title: _title,
            artist: _artist,
            album: _album,
            durationSeconds: 212,
            rank: 17);
        preparation.warm(entry, isCurrent: () => true);
        expect(preparation.isPending(duplicateRank), isTrue);
        final prepared =
            await preparation.prepare(duplicateRank, isCurrent: () => true);
        final beforeTap = requests.length;
        expect(preparation.resultFor(entry), same(prepared));
        final playback =
            await preparation.playbackCandidates(entry, isCurrent: () => true);
        expect(requests.length, beforeTap);
        expect(database.getMusicListeningEvents(), isEmpty);
        expect(playback.firstOrNull?.videoId, prepared?.preferred?.videoId);
        if (scenario == _ChartCase.unauthorized ||
            scenario == _ChartCase.rateLimited ||
            {
              _ChartCase.metadataRateLimited,
              _ChartCase.metadataRefused,
              _ChartCase.metadataHtml,
              _ChartCase.metadataRetryAfter,
              _ChartCase.metadataUnknown,
              _ChartCase.metadataScope,
            }.contains(scenario)) {
          expect(preparation.canRetryRoute, isFalse);
          await preparation.prepare(entry, isCurrent: () => true, retry: true);
          expect(requests.length, beforeTap);
        }
        if (scenario == _ChartCase.mediaTemporary) {
          expect(preparation.canRetryRoute, isTrue);
          recoveredRoute = true;
          final retried = await preparation.prepare(entry,
              isCurrent: () => true, retry: true);
          expect(retried?.preferred?.videoId, _badMedia);
          expect(requests.length, greaterThan(beforeTap));
        }
        if (scenario == _ChartCase.metadataEarly) {
          expect(prepared?.routeUnavailable, isTrue);
          expect(preparation.canRetryRoute, isTrue);
          expect(byteRanges, isEmpty);
          recoveredRoute = true;
          releaseSibling.complete();
          final retried = await preparation.prepare(entry,
              isCurrent: () => true, retry: true);
          expect(retried?.preferred?.videoId, _playable);
        }
        return prepared;
      }, createHttpClient: (_) => createDirectHttpClient());
      final chosen = result?.preferred;
      final searches = requests.where((path) => path == '/api/v1/search');
      final details =
          requests.where((path) => path.startsWith('/api/v1/videos/')).toSet();
      switch (scenario) {
        case _ChartCase.disguisedSet:
          expect(chosen?.videoId, _playable);
          expect(details, contains('/api/v1/videos/$_badMedia'));
          expect(byteRanges.keys, [_playable]);
        case _ChartCase.playableCopy:
          expect(chosen?.videoId, _playable);
          expect(details, contains('/api/v1/videos/$_removed'));
          expect(details, isNot(contains('/api/v1/videos/$_live')));
          expect(searches, hasLength(1));
          expect(byteRanges,
              {_badMedia: 'bytes=0-65535', _playable: 'bytes=0-65535'});
        case _ChartCase.missingFormat:
          expect(chosen, isNull);
          // The exact and alternate passes share the original search page.
          // Only the extra Topic query needs another network request.
          expect(searches, hasLength(2));
          expect(result?.alternatives.single.videoId, _live);
          expect(result?.alternatives.single.musicMetadata?.title,
              '$_title (Live)');
          expect(byteRanges.keys, [_live]);
        case _ChartCase.oversized:
          expect(chosen?.videoId, _playable);
          expect(searches, hasLength(1));
          expect(details, {'/api/v1/videos/$_playable'});
          expect(byteRanges.keys, [_playable]);
        case _ChartCase.deletedCopies:
          expect(requests.where((path) => path.contains('/videos/deleted000')),
              hasLength(7));
          expect(chosen?.videoId, _playable);
          expect(searches, hasLength(2));
          expect(requests.where((path) => path == '/api/v1/videos/$_badMedia'),
              hasLength(2),
              reason: 'Mismatched details remain retryable');
          expect(byteRanges.keys, [_playable]);
        case _ChartCase.unauthorized:
        case _ChartCase.rateLimited:
          expect(chosen, isNull);
          expect(result?.routeUnavailable, isTrue);
          expect(searches, hasLength(1));
          expect(details, isNot(contains('/api/v1/videos/$_live')));
          expect(byteRanges.keys, [_badMedia]);
        case _ChartCase.mediaTemporary:
          expect(chosen, isNull);
          expect(result?.routeUnavailable, isTrue);
          expect(searches, hasLength(2));
          expect(byteRanges.keys, [_badMedia]);
        case _ChartCase.metadataPartial:
          expect(chosen?.videoId, _playable);
          expect(result?.routeUnavailable, isFalse);
          expect(searches, hasLength(1));
          expect(requests.where((path) => path.startsWith('/api/v1/videos/')),
              hasLength(3));
          expect(byteRanges.keys, [_playable]);
        case _ChartCase.metadataEarly:
          expect(chosen, isNull);
          expect(searches, hasLength(2));
        case _ChartCase.metadataSibling:
        case _ChartCase.stalledSibling:
          expect(chosen?.videoId, _playable);
          expect(searches, hasLength(1));
          expect(details, hasLength(2));
          expect(byteRanges.keys, [_playable]);
        case _ChartCase.metadataRateLimited:
        case _ChartCase.metadataRefused:
        case _ChartCase.metadataHtml:
        case _ChartCase.metadataRetryAfter:
        case _ChartCase.metadataUnknown:
        case _ChartCase.metadataScope:
          expect(chosen, isNull);
          expect(result?.routeUnavailable, isTrue);
          expect(searches, hasLength(1));
          expect(byteRanges, isEmpty);
        case _ChartCase.cover:
          expect(chosen, isNull);
          expect(searches, hasLength(2));
          expect(result?.alternatives.single.videoId, _playable);
          expect(result?.alternatives.single.musicMetadata?.title,
              '$_artist - $_title (Cover)');
          expect(byteRanges.keys, [_playable]);
      }
    });
  }
}
